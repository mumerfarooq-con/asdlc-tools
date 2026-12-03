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
repo; commit_file app.py '    resp.set_cookie("sid", "FAKE-SECRET-0000-not-real")'
run "$S/review-mode.sh"; mode_is security "fake secret"
assert_contains "$ERR" "app.py:1 [.set_cookie(]"; assert_not_contains "$ERR" "FAKE-SECRET" "the rest of the line"
repo 'REVIEW_SECURITY_CONTENT=zz[a-z]*'; commit_file app.py "zz$(printf 'a%.0s' $(seq 1 60)) tail"
run "$S/review-mode.sh"; mode_is security "long match"
assert_contains "$ERR" "app.py:1 [zz$(printf 'a%.0s' $(seq 1 38))]" "cut at 40 bytes"
repo; commit_file app.py "$(printf 'x = 1; jwt\033[31m.decode(t) \377\376')"
run "$S/review-mode.sh"; mode_is security "escape and non-UTF-8 bytes"
assert_contains "$ERR" "app.py:1 [jwt]"
assert_eq "$(printf '%s' "$ERR" | LC_ALL=C tr -d '[:print:]' | LC_ALL=C sed 's/\xe2\x80\x94//g' | wc -c | tr -d ' ')" "0" "printable reason"

t "content: a binary file never crashes the rule"
repo; printf 'set_cookie(\000\001\002' > blob.bin; git add -A; git commit -qm blob
run "$S/review-mode.sh"; mode_is solo "binary only"
commit_file app.py 'resp.set_cookie("sid", "x")'
run "$S/review-mode.sh"; mode_is security "binary plus a hit"; assert_contains "$ERR" "app.py:1"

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

finish
