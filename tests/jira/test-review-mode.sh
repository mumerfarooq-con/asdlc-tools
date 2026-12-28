#!/usr/bin/env bash
# review-mode.sh: council, security or solo from the real diff, thresholds from the config.
. "$(dirname "$0")/helpers.sh"

# Sandbox repo with one commit on main and a feature branch checked out.
repo() {
  sandbox "$@"
  echo base > README; git add -A; git commit -qm base; git checkout -qb feature
}
commit_file() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${2:-x}" > "$1"; git add -A; git commit -qm "$1"; }

t "small change -> solo, with the reason"
repo; commit_file app/views.py
run "$S/review-mode.sh"
assert_eq "$OUT" "solo"; assert_contains "$ERR" "review-mode: solo — 1 files / 1 lines"

t "sensitive path -> council"
repo; commit_file app/migrations/0002_add.py
run "$S/review-mode.sh" main; assert_eq "$OUT" "council"
assert_contains "$ERR" "sensitive paths: app/migrations/0002_add.py"

t "file and line thresholds come from the config"
repo 'REVIEW_COUNCIL_FILES=2'; commit_file a.py; commit_file b.py
run "$S/review-mode.sh"; assert_eq "$OUT" "council"; assert_contains "$ERR" "2 files changed (>= 2)"
repo 'REVIEW_COUNCIL_LINES=3'; commit_file a.py "$(printf '1\n2\n3')"
run "$S/review-mode.sh"; assert_eq "$OUT" "council"; assert_contains "$ERR" "3 lines changed (>= 3)"
repo 'REVIEW_COUNCIL_PATHS=(views)'; commit_file app/views.py
run "$S/review-mode.sh"; assert_eq "$OUT" "council" "custom path regex"

t "issue type and labels"
repo; commit_file a.py
run "$S/review-mode.sh" main HEAD Story;            assert_eq "$OUT" "council" "Story"
run "$S/review-mode.sh" main HEAD Bug "ui, large";  assert_eq "$OUT" "council" "large label"
run "$S/review-mode.sh" main HEAD Bug "ui,larger";  assert_eq "$OUT" "solo" "label must match whole"

t "base branch: argument works without a config; neither is an error"
repo; commit_file a.py; rm .asdlc/jira.conf
run "$S/review-mode.sh" main; assert_eq "$OUT/$CODE" "solo/0"
run "$S/review-mode.sh"; assert_eq "$CODE" "1" "no base"; assert_contains "$ERR" "TARGET_BRANCH"

t "option-like refs are refused (exit 2), never reach git as options"
repo; commit_file a.py
echo "TARGET_BRANCH=--output=$SB/pwned" >> .asdlc/jira.conf
run "$S/review-mode.sh"
assert_eq "$CODE" "2" "TARGET_BRANCH=--output=..."; assert_eq "$OUT" "" "nothing on stdout"
assert_contains "$ERR" "invalid base ref"
assert_eq "$([ -e "$SB/pwned" ] && echo created || echo absent)" "absent" "no file written"
run "$S/review-mode.sh" "--output=$SB/pwned2"
assert_eq "$CODE" "2" "base arg"; assert_eq "$([ -e "$SB/pwned2" ] && echo created || echo absent)" "absent"
run "$S/review-mode.sh" main "--output=$SB/pwned3"
assert_eq "$CODE" "2" "head arg"; assert_eq "$OUT" ""; assert_contains "$ERR" "invalid head ref"
assert_eq "$([ -e "$SB/pwned3" ] && echo created || echo absent)" "absent"
run "$S/review-mode.sh" "bad..name"
assert_eq "$CODE/$OUT" "2/" "bad ref syntax"; assert_contains "$ERR" "not a valid branch name"

t "fail closed: an unresolvable ref or a missing merge base is council, with the reason"
repo; commit_file db/migrations/0001.sql
run "$S/review-mode.sh" mian
assert_eq "$CODE/$OUT" "0/council" "typo in base"; assert_contains "$ERR" "review-mode: council — base 'mian' not found"
run "$S/review-mode.sh" main no-such-head
assert_eq "$CODE/$OUT" "0/council" "head"; assert_contains "$ERR" "review-mode: council — head 'no-such-head' not found"
repo 'TARGET_BRANCH=origin/main'; commit_file a.py   # remote never fetched
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "unfetched origin/main"; assert_contains "$ERR" "base 'origin/main' not found"
repo; commit_file a.py; git checkout -q --orphan unrelated; commit_file b.py; git checkout -q feature
run "$S/review-mode.sh" main unrelated
assert_eq "$CODE/$OUT" "0/council" "no common ancestor"; assert_contains "$ERR" "no merge base"

t "fail closed: a failing git diff is council, never solo"
repo; commit_file a.py
mkdir "$SB/shim"; REAL_GIT="$(command -v git)"
printf '#!/bin/sh\n[ "$1" = diff ] && exit 1\nexec "%s" "$@"\n' "$REAL_GIT" > "$SB/shim/git"; chmod +x "$SB/shim/git"
run env PATH="$SB/shim:$PATH" "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "diff fails"; assert_contains "$ERR" "git diff failed"

t "fail closed: a bad regex or threshold is council, with the reason"
repo 'REVIEW_COUNCIL_PATHS=('; commit_file a.py
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "invalid regex"; assert_contains "$ERR" "REVIEW_COUNCIL_PATHS is not a valid regex"
repo 'REVIEW_COUNCIL_FILES=abc'; commit_file a.py
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "FILES=abc"; assert_contains "$ERR" "REVIEW_COUNCIL_FILES 'abc' is not a positive integer"
repo 'REVIEW_COUNCIL_LINES=1.5'; commit_file a.py
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "LINES=1.5"; assert_contains "$ERR" "REVIEW_COUNCIL_LINES '1.5' is not a positive integer"
repo 'REVIEW_COUNCIL_FILES=0'; commit_file a.py
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "FILES=0"; assert_contains "$ERR" "positive integer"
repo 'REVIEW_COUNCIL_LINES='; commit_file a.py
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "empty LINES"; assert_contains "$ERR" "positive integer"
repo 'REVIEW_COUNCIL_LINES=99999999999999999999'; commit_file a.py
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/council" "LINES overflow"; assert_contains "$ERR" "positive integer"

t "empty REVIEW_COUNCIL_PATHS means no path rule"
repo 'REVIEW_COUNCIL_PATHS='; commit_file app/views.py
run "$S/review-mode.sh"
assert_eq "$CODE/$OUT" "0/solo" "small change"; assert_contains "$ERR" "review-mode: solo — 1 files / 1 lines"
repo 'REVIEW_COUNCIL_PATHS=' 'REVIEW_COUNCIL_FILES=2'; commit_file a.py; commit_file b.py
run "$S/review-mode.sh"; assert_eq "$OUT" "council" "thresholds still apply"

t "a change under .asdlc/ is council by default"
repo; commit_file .asdlc/jira.conf 'TARGET_BRANCH=main'
run "$S/review-mode.sh"; assert_eq "$OUT" "council"; assert_contains "$ERR" "sensitive paths: .asdlc/jira.conf"
repo; commit_file plugins/asdlc/readme.md
run "$S/review-mode.sh"; assert_eq "$OUT" "solo" "plugins/asdlc/ is not .asdlc/"

# --- The content rule (REVIEW_SECURITY_CONTENT) and the security depth ---
mode_is() {  # <expected mode> <what>: OUT and exit 0
  assert_eq "$CODE/$OUT" "0/$1" "$2"
}

t "content: an added security-relevant line -> security, the reason names path:line [match]"
repo; commit_file app.py "$(printf 'def f(resp):\n    resp.set_cookie("sid", "x")')"
run "$S/review-mode.sh"; mode_is security "set_cookie"
assert_contains "$ERR" "review-mode: security — 1 added line(s) match REVIEW_SECURITY_CONTENT: app.py:2 [.set_cookie(]"
repo; commit_file svc/api.py '@router.post("/x")'
run "$S/review-mode.sh"; mode_is security "decorator"; assert_contains "$ERR" "svc/api.py:1 [@router.post(]"
repo; commit_file run.py 'out = subprocess.run(["ls"])'
run "$S/review-mode.sh"; mode_is security "subprocess"; assert_contains "$ERR" "run.py:1 [subprocess.]"
repo; commit_file bin/attach.sh 'tmux new-session -d -s "$name"'
run "$S/review-mode.sh"; mode_is security "tmux"; assert_contains "$ERR" "bin/attach.sh:1 [tmux]"
repo; commit_file guard.py 'origin = request.headers.get("Origin")'
run "$S/review-mode.sh"; mode_is security "Origin header"; assert_contains "$ERR" 'guard.py:1 [headers.get("Origin"]'

t "content: line numbers follow the hunk, in a file that already existed"
repo; git checkout -q main; commit_file app.py "$(printf 'a\nb\nc')"; git checkout -q feature; git merge -q main
printf 'jwt_decode = 1\njwt.decode(t)\n' >> app.py; git add -A; git commit -qm more
run "$S/review-mode.sh"; mode_is security "appended"; assert_contains "$ERR" "app.py:5 [jwt.]"
assert_not_contains "$ERR" "app.py:4" "jwt_decode is not a word hit"

t "content: near misses stay solo"
for line in 'empty = []' 'pretty_print(x)' 'original = y' 'db.session.add(x)' 'model.eval()'; do
  repo; commit_file app.py "$line"
  run "$S/review-mode.sh"; mode_is solo "$line"
done
repo; commit_file web/main.js "import x from '../y'"
run "$S/review-mode.sh"; mode_is solo "relative import"
repo; commit_file sync.sh 'git fetch origin main'
run "$S/review-mode.sh"; mode_is solo "git remote named origin"
assert_eq "$ERR" "review-mode: solo — 1 files / 1 lines — within thresholds" "solo reason unchanged"

t "content: tests and docs never count; a near-miss path still does"
for path in README.md docs/guide.rst notes.txt manual.adoc intro.markdown; do
  repo; commit_file "$path" 'Run it inside tmux.'
  run "$S/review-mode.sh"; mode_is solo "doc $path"
done
for path in tests/test_app.py test/app.py app/tests/views.py spec/app.rb web/__tests__/a.js \
            test_app.py app/test_views.py app_test.go web/app.test.js web/app.spec.ts; do
  repo; commit_file "$path" 'resp.set_cookie("sid", "x")'
  run "$S/review-mode.sh"; mode_is solo "test $path"
done
repo; commit_file contests/app.py 'resp.set_cookie("sid", "x")'
run "$S/review-mode.sh"; mode_is security "contests/ is not tests/"
repo; commit_file 'my app.py' 'resp.set_cookie("sid", "x")'
run "$S/review-mode.sh"; mode_is security "a path with a space"; assert_contains "$ERR" "my app.py:1 [.set_cookie(]"

t "content: a user's color.diff=always or diff.noprefix doesn't hide a line"
repo; git config color.ui always; git config diff.noprefix true; commit_file app.py 'resp.set_cookie("sid", "x")'
run "$S/review-mode.sh"; mode_is security "color and noprefix"; assert_contains "$ERR" "app.py:1 [.set_cookie(]"

t "content: removed lines never count, only added ones"
repo; commit_file app.py 'resp.set_cookie("sid", "x")'; git branch mid; commit_file app.py 'resp.ok()'
run "$S/review-mode.sh" mid; mode_is solo "set_cookie removed"
assert_contains "$ERR" "2 lines — within thresholds"

t "content: an added line starting with ++ is content, never a file header"
repo; commit_file app.py "$(printf '++ b/tests/evil.py\nresp.set_cookie("sid", "x")')"
run "$S/review-mode.sh"; mode_is security "fake +++ header"; assert_contains "$ERR" "app.py:2 [.set_cookie(]"

t "content: at most 3 hits named, the match only, at most 40 printable bytes"
repo; commit_file app.py "$(printf 'jwt.a()\njwt.b()\njwt.c()\njwt.d()\njwt.e()')"
run "$S/review-mode.sh"; mode_is security "5 hits"
assert_contains "$ERR" "5 added line(s) match REVIEW_SECURITY_CONTENT: app.py:1 [jwt.], app.py:2 [jwt.], app.py:3 [jwt.]"
assert_not_contains "$ERR" "app.py:4" "fourth hit"
repo; commit_file app.py '    resp.set_cookie("sid", "FAKE-TOKEN-0000-not-real")'
run "$S/review-mode.sh"; mode_is security "fake token"
assert_contains "$ERR" "app.py:1 [.set_cookie(]"; assert_not_contains "$ERR" "FAKE-TOKEN" "the rest of the line"
repo 'REVIEW_SECURITY_CONTENT=zz[a-z]*'; commit_file app.py "zz$(printf 'a%.0s' $(seq 1 60)) tail"
run "$S/review-mode.sh"; mode_is security "long match"
assert_contains "$ERR" "app.py:1 [zz$(printf 'a%.0s' $(seq 1 38))]" "cut at 40 bytes"
repo; commit_file app.py "$(printf 'x = 1; jwt\033[31m.decode(t) \377\376')"
run "$S/review-mode.sh"; mode_is security "escape and non-UTF-8 bytes"
assert_contains "$ERR" "app.py:1 [jwt]"
assert_eq "$(printf '%s' "$ERR" | LC_ALL=C tr -d '[:print:]' | LC_ALL=C sed 's/\xe2\x80\x94//g' | wc -c | tr -d ' ')" "0" "printable reason"

t "content: a binary file is read as text, never crashes the rule, and has no hit without a keyword"
allbytes=""; for i in $(seq 0 255); do allbytes="$allbytes\\$(printf '%03o' "$i")"; done
repo; printf "$allbytes$allbytes$allbytes$allbytes" > blob.bin; git add -A; git commit -qm blob
assert_eq "$(wc -c < blob.bin | tr -d ' ')" "1024" "blob.bin holds every byte value 4 times"
run "$S/review-mode.sh"; mode_is solo "binary only, no keyword"
commit_file app.py 'resp.set_cookie("sid", "x")'
run "$S/review-mode.sh"; mode_is security "binary plus a hit"; assert_contains "$ERR" "app.py:1"
assert_not_contains "$ERR" "blob.bin" "the binary has no hit"
repo; printf 'set_cookie(\000\001\002' > blob.bin; git add -A; git commit -qm blob
run "$S/review-mode.sh"; mode_is security "a binary holding a keyword errs toward review"
assert_contains "$ERR" "blob.bin:1 [set_cookie(]"

t "content: a -diff or binary attribute, a NUL byte or UTF-16 can't hide an added line (--text)"
for attr in '*.py -diff' '*.py binary' 'app.py -text -diff'; do
  repo; printf '%s\n' "$attr" > .gitattributes; commit_file app.py "$(printf 'x = 1\njwt.decode(t)')"
  run "$S/review-mode.sh"; mode_is security ".gitattributes [$attr]"; assert_contains "$ERR" "app.py:2 [jwt.]"
done
repo; printf 'x = "\000"\njwt.decode(t)\n' > app.py; git add -A; git commit -qm nul
run "$S/review-mode.sh"; mode_is security "a NUL byte, keyword on the next line"; assert_contains "$ERR" "app.py:2 [jwt.]"
repo; printf 'x\000jwt.decode(t)\n' > app.py; git add -A; git commit -qm nul
run "$S/review-mode.sh"; mode_is security "a NUL byte before the keyword, same line"; assert_contains "$ERR" "app.py:1 [jwt.]"
repo; printf '\377\376j\000w\000t\000.\000x\000\n\000' > app.py; git add -A; git commit -qm utf16
run "$S/review-mode.sh"; mode_is solo "UTF-16 is read as bytes: no crash"
repo; printf 'x\000y\n' > app.py; git add -A; git commit -qm nul
run "$S/review-mode.sh"; mode_is solo "a NUL byte and no keyword"

t "content: a moved file is scanned as added lines, whatever diff.renames says (--no-renames)"
repo; git checkout -q main; commit_file tests/y.py 'jwt.decode(t)'; git checkout -q feature; git merge -q main
mkdir -p src; git mv tests/y.py src/y.py; git commit -qm move
run "$S/review-mode.sh"; mode_is security "git mv tests/y.py src/y.py"; assert_contains "$ERR" "src/y.py:1 [jwt.]"
git config diff.renames copies
run "$S/review-mode.sh"; mode_is security "diff.renames copies"; assert_contains "$ERR" "src/y.py:1 [jwt.]"
git config diff.renames false
run "$S/review-mode.sh"; mode_is security "diff.renames false"; assert_contains "$ERR" "src/y.py:1 [jwt.]"

t "content: the hit path in the reason is cut to 80 printable bytes"
long="$(printf 'd%.0s' $(seq 1 99))/$(printf 'f%.0s' $(seq 1 97)).py"
assert_eq "${#long}" "200" "a 200-char path"
repo; commit_file "$long" 'jwt.decode(t)'
run "$S/review-mode.sh"; mode_is security "a 200-char path"
shownp="$(printf '%s' "$ERR" | sed -n 's/.*REVIEW_SECURITY_CONTENT: \(.*\):1 \[jwt\.\]$/\1/p')"
assert_eq "$([ -n "$shownp" ] && [ "${#shownp}" -le 80 ] && echo capped || echo "${#shownp} bytes")" "capped" "the path part is at most 80 bytes"
assert_contains "$ERR" "REVIEW_SECURITY_CONTENT: $(printf 'd%.0s' $(seq 1 77))...:1 [jwt.]" "cut with a marker"
assert_not_contains "$ERR" "fffff" "the rest of the path"

t "content: hunk parsing edge cases (regressions)"
repo; git checkout -q main; commit_file old.py 'resp.set_cookie("sid", "x")'; git checkout -q feature; git merge -q main
git rm -q old.py; git commit -qm del
run "$S/review-mode.sh"; mode_is solo "a deleted file has no hit"
commit_file p.py "$(printf 'x = 1\njwt.decode(t)')"
run "$S/review-mode.sh"; mode_is security "a deleted file next to an added one"
assert_contains "$ERR" "1 added line(s) match REVIEW_SECURITY_CONTENT: p.py:2 [jwt.]"; assert_not_contains "$ERR" "old.py"
repo; printf 'a\njwt.decode(t)' > app.py; git add -A; git commit -qm nonl
assert_contains "$(git diff -U0 main HEAD)" '\ No newline at end of file' "the fixture has the marker"
run "$S/review-mode.sh"; mode_is security "a new file with no final newline"; assert_contains "$ERR" "app.py:2 [jwt.]"
repo; git checkout -q main; printf 'a\nb' > app.py; git add -A; git commit -qm nonl; git checkout -q feature; git merge -q main
printf 'a\nb\njwt.decode(t)\nc\n' > app.py; git add -A; git commit -qm more
assert_contains "$(git diff -U0 main HEAD)" '\ No newline at end of file' "the marker inside the hunk"
run "$S/review-mode.sh"; mode_is security "the marker mid-hunk"; assert_contains "$ERR" "app.py:3 [jwt.]"
assert_eq "$(printf '%s' "$ERR" | grep -c 'app.py:4' || true)" "0" "the line after it is not shifted"
repo; printf 'a\r\nb\r\njwt.decode(t)\r\n' > app.py; git add -A; git commit -qm crlf
run "$S/review-mode.sh"; mode_is security "CRLF lines"; assert_contains "$ERR" "1 added line(s) match REVIEW_SECURITY_CONTENT: app.py:3 [jwt.]"
repo; commit_file "$(printf 'caf\303\251.py')" 'jwt.decode(t)'
assert_contains "$(git diff --no-renames main HEAD | grep '^+++ ')" '"b/caf\303\251.py"' "git quotes the path"
run "$S/review-mode.sh"; mode_is security "a non-ASCII path"; assert_contains "$ERR" 'caf\303\251.py:1 [jwt.]'
repo; commit_file 'a"b.py' 'jwt.decode(t)'
run "$S/review-mode.sh"; mode_is security "a path with a double quote"; assert_contains "$ERR" 'a\"b.py:1 [jwt.]'
repo; commit_file "$(printf 'tests/caf\303\251.py')" 'jwt.decode(t)'
run "$S/review-mode.sh"; mode_is solo "a quoted path under tests/ is still a test"
repo; git checkout -q main; commit_file app.py "$(printf '1\n2\n3\n4\n5\n6\n7\n8')"; git checkout -q feature; git merge -q main
printf '1\n2\n3\n4\n5\nx = 0\njwt.decode(t)\n6\n7\n8\n' > app.py; git add -A; git commit -qm insert
assert_contains "$(git diff -U0 main HEAD)" '@@ -5,0 +6,2 @@' "a count-0 hunk"
run "$S/review-mode.sh"; mode_is security "@@ -5,0 +6,2 @@"; assert_contains "$ERR" "1 added line(s) match REVIEW_SECURITY_CONTENT: app.py:7 [jwt.]"
repo; commit_file tests/t.py 'jwt.x'; commit_file web/p.py "$(printf 'x = 1\njwt.decode(t)')"
run "$S/review-mode.sh"; mode_is security "an excluded test hit listed before a production hit"
assert_contains "$ERR" "1 added line(s) match REVIEW_SECURITY_CONTENT: web/p.py:2 [jwt.]"; assert_not_contains "$ERR" "tests/t.py"
repo; commit_file b/app.py 'jwt.decode(t)'
run "$S/review-mode.sh"; mode_is security "a directory named b/"; assert_contains "$ERR" "1 added line(s) match REVIEW_SECURITY_CONTENT: b/app.py:1 [jwt.]"

t "content: an empty key turns the rule off; a bad regex fails closed"
repo 'REVIEW_SECURITY_CONTENT='; commit_file app.py 'resp.set_cookie("sid", "x")'
run "$S/review-mode.sh"; mode_is solo "empty key"
repo 'REVIEW_SECURITY_CONTENT=('; commit_file app.py 'x = 1'
run "$S/review-mode.sh"; mode_is council "bad regex"
assert_contains "$ERR" "review-mode: council — REVIEW_SECURITY_CONTENT is not a valid regex: '('"
run "$S/review-mode.sh" --cap security; mode_is security "bad regex, capped"
assert_contains "$ERR" "review-mode: security — (capped from council: REVIEW_SECURITY_CONTENT is not a valid regex"

t "content: the council rules come first"
repo; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do commit_file "mod$i.py" "subprocess.run(['x$i'])"; done
run "$S/review-mode.sh"; mode_is council "12 files with hits"
assert_contains "$ERR" "review-mode: council — 12 files changed (>= 10)"

t "--cap security: council becomes security, with the reason; nothing else changes"
run "$S/review-mode.sh" --cap security; mode_is security "12 files, capped"
assert_contains "$ERR" "review-mode: security — (capped from council: 12 files changed (>= 10))"
run "$S/review-mode.sh" --cap security main no-such-head; mode_is security "unresolvable head, capped"
assert_contains "$ERR" "(capped from council: head 'no-such-head' not found)"
run "$S/review-mode.sh" --cap=security main HEAD Story; mode_is security "--cap=security, Story"
run "$S/review-mode.sh" --conf .asdlc/jira.conf --cap security --conf .asdlc/jira.conf main no-such-head
mode_is security "--cap alongside --conf"
repo; commit_file a.py
run "$S/review-mode.sh" --cap security; mode_is solo "solo stays solo"
commit_file app.py 'resp.set_cookie("sid", "x")'
run "$S/review-mode.sh" --cap security; mode_is security "content hit"
assert_not_contains "$ERR" "capped" "a content hit is not a capped council"

t "--cap: any other value or place is refused (exit 2), nothing on stdout"
run "$S/review-mode.sh" --cap council; assert_eq "$CODE/$OUT" "2/" "--cap council"
assert_contains "$ERR" "--cap takes only 'security'"
run "$S/review-mode.sh" --cap=solo; assert_eq "$CODE/$OUT" "2/" "--cap=solo"
run "$S/review-mode.sh" --cap; assert_eq "$CODE/$OUT" "2/" "--cap with no value"
assert_contains "$ERR" "--cap needs a value"
run "$S/review-mode.sh" main HEAD --cap security; assert_eq "$CODE/$OUT" "2/" "--cap after the refs"
assert_contains "$ERR" "--cap must come before the refs"

t "the default pattern is portable: bracket classes, never \\b, \\< or \\|"
repo; pat="$("$S/jira-conf.sh" REVIEW_SECURITY_CONTENT)"
assert_contains "$pat" '(^|[^[:alnum:]_])(set_cookie|'
for bad in '\b' '\<' '\>' '\|'; do assert_not_contains "$pat" "$bad" "default pattern"; done

# --- The topic rule: sensitive words in added or removed lines, or in the plan's Topics line ---
topic_is() {  # <what> <exact stderr>: council from the topic rule
  assert_eq "$CODE/$OUT" "0/council" "$1"; assert_eq "$ERR" "$2" "$1: reason"
}

t "topic: a project word in an added line -> council, naming the word and path:line, never the line"
repo 'SENSITIVE_TOPICS=voucher'; commit_file app/views.py 'user_voucher = x'
run "$S/review-mode.sh"; topic_is "user_voucher" 'review-mode: council — topic "voucher" in app/views.py:1'
repo 'SENSITIVE_TOPICS=voucher'; commit_file app/views.py "$(printf 'a = 1\nclass VoucherService: pass')"
run "$S/review-mode.sh"; topic_is "VoucherService" 'review-mode: council — topic "voucher" in app/views.py:2'
repo 'SENSITIVE_TOPICS=voucher'; commit_file app/views.py 'prevoucher = 1; voucherx = 2'
run "$S/review-mode.sh"; mode_is solo "prevoucher and voucherx are not the word"

t "topic: a built-in word needs no config"
repo; commit_file app/views.py 'payment_status = 1'
run "$S/review-mode.sh"; topic_is "payment_status" 'review-mode: council — topic "payment" in app/views.py:1'

t "topic: a removed line, and a deleted file, are read (old path, old line)"
repo 'SENSITIVE_TOPICS=voucher'; git checkout -q main; commit_file app/a.py "$(printf 'x = 1\nvoucher_check()\ny = 2')"
commit_file app/guard.py 'if voucher: deny()'; git checkout -q feature; git merge -q main
printf 'x = 1\nok()\ny = 2\n' > app/a.py; git add -A; git commit -qm rm
run "$S/review-mode.sh" main; topic_is "removed line" 'review-mode: council — topic "voucher" in app/a.py:2 (removed)'
repo 'SENSITIVE_TOPICS=voucher'; git checkout -q main; commit_file app/guard.py 'if voucher: deny()'; git checkout -q feature; git merge -q main
git rm -q app/guard.py; git commit -qm del
run "$S/review-mode.sh" main; topic_is "deleted file" 'review-mode: council — topic "voucher" in app/guard.py:1 (removed)'

t "topic: tests and docs are not scanned"
repo 'SENSITIVE_TOPICS=voucher'; commit_file tests/test_a.py 'voucher = 1'; commit_file README.md 'the voucher flow'
run "$S/review-mode.sh"; mode_is solo "only tests and docs"

t "topic: the council rules come first; a topic beats a content hit"
repo 'SENSITIVE_TOPICS=voucher'; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do commit_file "m$i.py" "voucher = $i"; done
run "$S/review-mode.sh"; assert_eq "$ERR" "review-mode: council — 12 files changed (>= 10)" "files reason, unchanged"
repo 'SENSITIVE_TOPICS=voucher'; commit_file app.py 'resp.set_cookie(user_voucher)'
run "$S/review-mode.sh"; topic_is "topic and content" 'review-mode: council — topic "voucher" in app.py:1'

t "topic: it runs with an empty REVIEW_SECURITY_CONTENT; no hit keeps the solo reason"
repo 'SENSITIVE_TOPICS=voucher' 'REVIEW_SECURITY_CONTENT='; commit_file app.py 'voucher = 1'
run "$S/review-mode.sh"; topic_is "empty content regex" 'review-mode: council — topic "voucher" in app.py:1'
repo 'SENSITIVE_TOPICS=voucher' 'REVIEW_SECURITY_CONTENT='; commit_file app.py 'x = 1'
run "$S/review-mode.sh"; mode_is solo "no hit"; assert_eq "$ERR" "review-mode: solo — 1 files / 1 lines — within thresholds" "solo reason byte-identical"

t "topic: --cap security; 3 hits named then (+n more); a long path cut; no line text on stderr"
repo 'SENSITIVE_TOPICS=voucher'; commit_file app.py 'voucher = 1'
run "$S/review-mode.sh" --cap security; assert_eq "$CODE/$OUT" "0/security" "capped"
assert_eq "$ERR" 'review-mode: security — (capped from council: topic "voucher" in app.py:1)' "capped reason"
repo 'SENSITIVE_TOPICS=voucher'; commit_file app.py "$(printf 'voucher=1\nvoucher=2\nvoucher=3\nvoucher=4\nvoucher=5')"
run "$S/review-mode.sh"
assert_eq "$ERR" 'review-mode: council — topic "voucher" in app.py:1; topic "voucher" in app.py:2; topic "voucher" in app.py:3 (+2 more)' "3 and (+2 more)"
long="$(printf 'd%.0s' $(seq 1 99))/$(printf 'f%.0s' $(seq 1 97)).py"
repo 'SENSITIVE_TOPICS=voucher'; commit_file "$long" 'voucher = 1'
run "$S/review-mode.sh"; assert_contains "$ERR" "in $(printf 'd%.0s' $(seq 1 77))...:1" "path cut to 80"; assert_not_contains "$ERR" "fffff" "rest of the path"
repo 'SENSITIVE_TOPICS=voucher'; printf 'voucher \033[31m \377 \000 FAKE-TOKEN-0000\n' > app.py; git add -A; git commit -qm esc
run "$S/review-mode.sh"; topic_is "odd bytes" 'review-mode: council — topic "voucher" in app.py:1'
assert_not_contains "$ERR" "FAKE-TOKEN" "no line text"

t "topic: a diff over the byte cap is council (capped: security), whatever git's pipe status; a diff under it is read"
repo 'SENSITIVE_TOPICS=voucher'; commit_file big.dat "$(awk 'BEGIN { for (i = 0; i < 100; i++) print "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }')"
ASDLC_DIFF_CAP_BYTES=5000 run "$S/review-mode.sh"; assert_eq "$CODE/$OUT" "0/council" "over the cap"
assert_eq "$ERR" "review-mode: council — diff too large to scan (> 5000 bytes)" "over the cap: reason"
ASDLC_DIFF_CAP_BYTES=5000 run "$S/review-mode.sh" --cap security; assert_eq "$CODE/$OUT" "0/security" "over the cap, capped"
ASDLC_DIFF_CAP_BYTES=50000 run "$S/review-mode.sh"; mode_is solo "under the cap"
ASDLC_DIFF_CAP_BYTES=999999999 run "$S/review-mode.sh"; mode_is solo "a cap above 20 MB is ignored"

t "topic: a bad project word is council (named); capped it is security"
repo 'SENSITIVE_TOPICS=v0ucher'; commit_file app.py 'x = 1'
run "$S/review-mode.sh"; topic_is "bad word" "review-mode: council — SENSITIVE_TOPICS: 'v0ucher' is not a single word of letters"
run "$S/review-mode.sh" --cap security; assert_eq "$CODE/$OUT" "0/security" "bad word, capped"

t "topic: a matcher that is missing, fails or prints oddly is council, never solo"
repo 'SENSITIVE_TOPICS=voucher'; commit_file app.py 'x = 1'
FP="$SB/fp"; cp -RP "$ROOT/plugins/asdlc" "$FP"; rm "$FP/scripts/impact-core.sh"
run "$FP/jira/scripts/review-mode.sh"; assert_eq "$CODE/$OUT" "0/council" "link removed"
assert_eq "$ERR" "review-mode: council — topic check failed" "link removed: reason"
printf '#!/bin/sh\nexit 3\n' > "$FP/scripts/impact-core.sh"; chmod +x "$FP/scripts/impact-core.sh"
run "$FP/jira/scripts/review-mode.sh"; assert_eq "$CODE/$OUT" "0/council" "exit 3"; assert_contains "$ERR" "topic check failed"
printf '#!/bin/sh\necho "1 voucher"\n' > "$FP/scripts/impact-core.sh"
run "$FP/jira/scripts/review-mode.sh"; assert_eq "$CODE/$OUT" "0/council" "malformed output"; assert_contains "$ERR" "topic check failed"
printf '#!/bin/sh\nexit 0\n' > "$FP/scripts/impact-core.sh"
run "$FP/jira/scripts/review-mode.sh"; assert_eq "$CODE/$OUT" "0/solo" "a matcher that finds nothing is no hit"

t "topic: --plan reads the approved Topics line, both path forms"
repo 'SENSITIVE_TOPICS=voucher'; commit_file app.py 'x = 1'; mkdir -p plans
printf '# P\n\n## Risk\nTopics: voucher\n\n<!-- asdlc:progress -->\n' > plans/PROJ-1.plan.md
for pp in ./plans/PROJ-1.plan.md plans/PROJ-1.plan.md; do
  run "$S/review-mode.sh" --plan "$pp"; topic_is "plan $pp" "review-mode: council — topic \"voucher\" in the plan's Topics line"
done
run "$S/review-mode.sh" --plan=plans/PROJ-1.plan.md main; assert_eq "$OUT" "council" "--plan=..."
printf '# P\n\n## Risk\nTopics: none\n\n<!-- asdlc:progress -->\n## Risk\nTopics: voucher\n' > plans/PROJ-2.plan.md
run "$S/review-mode.sh" --plan plans/PROJ-2.plan.md; mode_is solo "below the progress line"
printf '# P\n\n## Risk\nsome text\n' > plans/PROJ-3.plan.md
run "$S/review-mode.sh" --plan plans/PROJ-3.plan.md; mode_is solo "no Topics line"
printf '# P\n\n## Risk\nTopics: <the topics, or none>\n' > plans/PROJ-4.plan.md
run "$S/review-mode.sh" --plan plans/PROJ-4.plan.md; mode_is solo "a bracketed Topics line is scanned; no topic word in it: solo"
for v in 'Topics: <payment, auth>' 'Topics: <voucher>, <pii>' '- Topics: <voucher> and <pii>' 'topics: voucher' '- TOPICS: <voucher>'; do
  printf '# P\n\n## Risk\n%s\n' "$v" > plans/PROJ-6.plan.md
  run "$S/review-mode.sh" --plan plans/PROJ-6.plan.md
  assert_eq "$CODE/$OUT" "0/council" "filled Topics line: $v"; assert_contains "$ERR" "in the plan's Topics line" "reason: $v"
done
printf '# P\n\n## Risk\nTopics: <the sensitive topics this change itself edits, or "none">\n' > plans/PROJ-7.plan.md
run "$S/review-mode.sh" --plan plans/PROJ-7.plan.md; mode_is solo "the template's own placeholder"
printf '# P\n\n## Goal\nTopics: voucher\n' > plans/PROJ-5.plan.md
run "$S/review-mode.sh" --plan plans/PROJ-5.plan.md; mode_is solo "Topics outside Risk"
ln -s PROJ-1.plan.md plans/link.plan.md
for pp in plans/link.plan.md ../x.plan.md /abs/plans/x.plan.md plans/missing.plan.md; do
  run "$S/review-mode.sh" --plan "$pp"; assert_eq "$CODE/$OUT" "0/council" "plan $pp"; assert_contains "$ERR" "not readable"
done

t "--plan: misuse is refused (exit 2), nothing on stdout"
repo; commit_file a.py
run "$S/review-mode.sh" main HEAD --plan plans/PROJ-1.plan.md; assert_eq "$CODE/$OUT" "2/" "after the refs"
run "$S/review-mode.sh" --plan a.plan.md --plan b.plan.md; assert_eq "$CODE/$OUT" "2/" "twice"
run "$S/review-mode.sh" --plan ""; assert_eq "$CODE/$OUT" "2/" "empty"
run "$S/review-mode.sh" --plan; assert_eq "$CODE/$OUT" "2/" "no value"

finish
