#!/usr/bin/env bash
# escape-mine.sh on a synthetic repository built here (invented names and dates; nothing real is mined).
. "$(dirname "$0")/helpers.sh"
EM="$RT/escape-mine.sh"   # run with the shell running this test, so /bin/bash (3.2) covers the tool too

# ---- the synthetic repository -----------------------------------------------------------------
# main: an initial commit; merge PRs #1 #2 #6 #7 #8 #10 #11 #12, squash PRs #3 #5 #9 #13-#16, a Bitbucket-style
# squash #4 ("Merged in ... (pull request #4)", one parent), a revert squash with two (#N) (its PR is #5), a stack
# (#6 then #7 branched from #6), a back-merge of main into #8's branch, then one fix per PR (direct commits).
R="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$R"); cd "$R"
git init -q -b main .
mkdir -p src "src/with space" docs
nlines 10 app > app.txt
ci "Initial import"
NA=$'src/na\xc3\xafve.txt'
days 1
git checkout -q -b feat-a; nlines 3 calc > src/calc.txt; ci "Add calc"
printf 'calc 4\ncalc 5\ncalc 6\n' >> src/calc.txt; ci "More calc"
git checkout -q main; days 1; merge_pr feat-a "Merge pull request #1 from acme/feat-a"; PR1="$(head_sha)"
git checkout -q -b feat-b; nlines 4 note > "src/with space/note.txt"; nlines 4 naive > "$NA"; ci "Add notes"
git checkout -q main; days 1; merge_pr feat-b "Merge pull request #2 from acme/feat-b"
git checkout -q -b feat-c; nlines 4 parse > src/parse.txt; ci "parser 1"; printf 'parse 5\nparse 6\nparse 7\nparse 8\n' >> src/parse.txt; ci "parser 2"
git checkout -q main; days 1; squash_pr feat-c "Add parser (#3)"
git checkout -q -b feat-d; nlines 4 bb > src/bb.txt; ci "bb work"
git checkout -q main; days 1; squash_pr feat-d "Merged in feat-d (pull request #4)"; PR4="$(head_sha)"
git checkout -q -b rev-b; nlines 3 rev > src/rev.txt; ci "rev work"
git checkout -q main; days 1; squash_pr rev-b 'Revert "Add parser (#3)" (#5)'
git checkout -q -b stack-1 main; nlines 3 s1 > src/s1.txt; ci "stack 1"
git checkout -q -b stack-2; nlines 3 s2 > src/s2.txt; ci "stack 2"
git checkout -q main; days 1; merge_pr stack-1 "Merge pull request #6 from acme/stack-1"; days 1; merge_pr stack-2 "Merge pull request #7 from acme/stack-2"
git checkout -q -b bm main; nlines 4 bm > src/bm.txt; ci "bm work"
git checkout -q main; days 1; edit app.txt 's/^app 1$/app 1 changed/'; ci "Tune app"
git checkout -q bm; stamp; git merge -q -m "Merge main into bm" main
git checkout -q main; days 1; merge_pr bm "Merge pull request #8 from acme/bm"
git checkout -q -b hdr; { nlines 30 hdr; cat src/calc.txt; } > src/calc.new; mv src/calc.new src/calc.txt; ci "header"
git checkout -q main; days 1; squash_pr hdr "Prepend header (#9)"
git checkout -q -b big; for i in 1 2 3 4 5 6 7; do nlines 3 "big$i" > "src/big$i.txt"; done; ci "big"
git checkout -q main; days 1; merge_pr big "Merge pull request #10 from acme/big"
git checkout -q -b old; nlines 3 old > src/old.txt; ci "old work"
git checkout -q main; days 1; merge_pr old "Merge pull request #11 from acme/old"; PR11="$(head_sha)"
git checkout -q -b own; nlines 3 own > src/own.txt; ci "Add own"
edit src/own.txt 's/^own 2$/own 2 typo/'; ci "fix typo in own"; FIXOWN="$(head_sha)"
git checkout -q main; days 1; merge_pr own "Merge pull request #12 from acme/own"
git checkout -q -b docs-b; nlines 3 guide > docs/guide.md; ci "guide"
git checkout -q main; days 1; squash_pr docs-b "Add guide (#13)"
git checkout -q -b sub-b; nlines 3 sub > src/sub.txt; ci "sub"
git checkout -q main; days 1; squash_pr sub-b "Add sub (#14)"
git checkout -q -b k-b; nlines 3 kfile > src/kfile.txt; ci "kfile"
git checkout -q main; days 1; squash_pr k-b "Add kfile (#15)"
git checkout -q -b cfg-b
{ printf 'password = "hunter2hunter2"\nurl = http://x.example/y\naws AKIA%s end\nplain line\n' ABCDEFGHIJKLMNOP
  awk 'BEGIN { s = "a"; for (i = 0; i < 50; i++) s = s "\303\251"; print s }'; } > src/cfg.txt; ci "cfg"
git checkout -q main; days 1; squash_pr cfg-b "Add cfg (#16)"
# the fixes: direct commits on main, a day apart
edit "src/with space/note.txt" 's/^note 2$/note 2 b/'; days 1; ci "fix: note handling"; F2A="$(head_sha)"
edit "$NA" 's/^naive 2$/naive 2 b/'; days 1; ci "fix: naive handling"; F2B="$(head_sha)"
edit src/parse.txt 's/^parse 3$/parse 3 b/'; edit src/parse.txt 's/^parse 7$/parse 7 b/'; days 1; ci "fix: parser edge PROJ-7"; F3="$(head_sha)"
edit src/bb.txt 's/^bb 2$/bb 2 b/'; days 1; ci "fix: bb"; F4="$(head_sha)"
edit src/rev.txt 's/^rev 1$/rev 1 b/'; days 1; ci "fix: rev"; F5="$(head_sha)"
edit src/s1.txt 's/^s1 2$/s1 2 b/'; days 1; ci "fix: s1"; F6="$(head_sha)"
edit src/s2.txt 's/^s2 2$/s2 2 b/'; days 1; ci "fix: s2"; F7="$(head_sha)"
edit src/bm.txt 's/^bm 2$/bm 2 b/'; days 1; ci "fix: bm"; F8="$(head_sha)"
edit src/calc.txt 's/^calc 4$/calc 4 b/'; days 1; ci "fix: calc off by one"; F1="$(head_sha)"
edit src/big1.txt 's/^big1 1$/big1 1 b/'; days 1; ci "fix: big1"; F10="$(head_sha)"
edit docs/guide.md 's/^guide 2$/guide 2 b/'; days 1; ci "fix: guide wording"; F13="$(head_sha)"
edit src/sub.txt 's/^sub 2$/sub 2 b/'; days 1; ci "Tweak sub handling" -m "This fixes the crash on line 2."; F14="$(head_sha)"
edit src/kfile.txt 's/^kfile 2$/kfile 2 b/'; days 1; ci "Handle empty input PROJ-42"; F15="$(head_sha)"
{ printf 'password = "other"\nurl = http://x.example/z\naws none\nplain edit\n'
  awk 'BEGIN { s = "b"; for (i = 0; i < 50; i++) s = s "\303\251"; print s }'; } > src/cfg.txt; days 1; ci "fix: cfg"; F16="$(head_sha)"
days 100; edit src/old.txt 's/^old 2$/old 2 b/'; ci "fix: old"; F11="$(head_sha)"

HOME_DIR="$TEST_TMP/replay-home"; export ASDLC_REPLAY_HOME="$HOME_DIR"
SNAP() { { git status --porcelain=v1; git for-each-ref; git rev-parse HEAD; (cd .git && find . -type f | LC_ALL=C sort | xargs cksum); } 2>&1 | cksum; }

# the schema, as a jq check: every key in order, the types, and the rules schema.md states
SCHEMA_JQ='
def isint: type == "number" and . == floor;
def isstr: type == "string";
((keys_unsorted == ["pr","pr_merge","pr_time","pr_files","pr_lines","key","fix","fix_time","fix_lines","gap_days","blames","fix_kind","touched_after","later_in_file","fix_siblings","score","v"]
     and (.fix_kind | . == "code" or . == "comment-only" or . == "comment-blames" or . == "unknown") and ([.touched_after, .later_in_file, .fix_siblings] | all(isint and . >= 0)))
    or keys_unsorted == ["pr","pr_merge","pr_time","pr_files","pr_lines","key","fix","fix_time","fix_lines","gap_days","blames","score","v"])
and (.pr | (. == null) or (isint and . >= 0))
and (.pr_merge | isstr and test("^[0-9a-f]{40}$")) and (.fix | isstr and test("^[0-9a-f]{40}$"))
and ([.pr_time, .pr_files, .pr_lines, .fix_time, .fix_lines, .gap_days, .score] | all(isint and . >= 0))
and (.key | (. == null) or isstr)
and (.score <= 100) and (.gap_days >= 0) and (.v == 1)
and (.blames | type == "array" and length > 0)
and (.blames | all(
      (keys_unsorted == ["file","line","head_file","head_line","sha10","text"] or keys_unsorted == ["file","line","head_file","head_line","sha10"])
      and (.file | isstr and length > 0) and (.line | isint and . >= 1)
      and ((.head_file == null) == (.head_line == null))
      and (.head_line | (. == null) or (isint and . >= 1))
      and (.sha10 | isstr and test("^[0-9a-f]{10}$"))
      and ((has("text") | not) or (.text | isstr))))'
schema_bad() { jq -c "select((${SCHEMA_JQ}) | not) | .fix" "$1" | tr '\n' ' '; }

# ---- usage ---------------------------------------------------------------------------------------
t "usage: --help, missing and bad arguments exit 2, nothing is written"
run "$BASH" "$EM" --help; assert_eq "$CODE" "0" "--help exits 0"; assert_contains "$OUT" "Usage: escape-mine.sh --repo" "usage text"
run "$BASH" "$EM"; assert_eq "$CODE" "2" "no arguments"
run "$BASH" "$EM" --repo "$R"; assert_eq "$CODE" "2" "no --base"
run "$BASH" "$EM" --repo "$R" --base nosuchbranch; assert_eq "$CODE" "2" "unknown base"; assert_contains "$ERR" "nosuchbranch" "names the base"
run "$BASH" "$EM" --repo "$TEST_TMP" --base main; assert_eq "$CODE" "2" "not a git work tree"
run "$BASH" "$EM" --repo "$R" --base main --bogus; assert_eq "$CODE" "2" "unknown option"
run "$BASH" "$EM" --repo "$R" --base main --since 2023-13-01; assert_eq "$CODE" "2" "bad month"
run "$BASH" "$EM" --repo "$R" --base main --since 2023-02-30; assert_eq "$CODE" "2" "bad day"
run "$BASH" "$EM" --repo "$R" --base main --max-gap-days x; assert_eq "$CODE" "2" "a non-number"
run "$BASH" "$EM" --repo "$R" --base main --fix-grep '('; assert_eq "$CODE" "2" "an invalid regex"
run "$BASH" "$EM" --repo "$R" --base main --out "$TEST_TMP/no/such/dir/x.jsonl"; assert_eq "$CODE" "2" "--out in a missing directory"
assert_eq "$(ls -A "$HOME_DIR" 2>/dev/null | tr '\n' ' ')" "" "a refused run creates no data dir"

# ---- the default run -----------------------------------------------------------------------------
t "the default run: one pair per escape, read-only, under the data home with 0700/0600"
before="$(SNAP)"
cd "$TEST_TMP"
run "$BASH" "$EM" --repo "$R" --base main
assert_eq "$CODE" "0" "exit 0"; assert_contains "$OUT" "candidates: 12" "twelve escapes"
cd "$R"
assert_eq "$(SNAP)" "$before" "the mined repository is unchanged (status, refs, every file under .git)"
SLUG="$( . "$ROOT/plugins/asdlc/scripts/ledger-lib.sh"; asdlc_ledger_slug )"
[ "${#SLUG}" = 16 ] && ok || nok "slug is 16 hex: $SLUG"
C="$HOME_DIR/$SLUG/candidates.jsonl"
assert_contains "$OUT" "path: $C" "the path is under <home>/<ledger slug of the mined repo>, run from another directory"
assert_file "$C"
assert_eq "$(ls -ld "$HOME_DIR/$SLUG" | cut -c1-10)/$(ls -l "$C" | cut -c1-10)" "drwx------/-rw-------" "directory 0700, file 0600"
assert_eq "$(ls -ld "$HOME_DIR" | cut -c1-10)" "drwx------" "the data home is 0700 too"
assert_eq "$(wc -l < "$C" | tr -d ' ')" "12" "twelve lines"
assert_eq "$(schema_bad "$C")" "" "every line follows schema.md"
sel() { jq -c --arg f "$1" 'select(.fix == $f)' "$C"; }
fld() { sel "$1" | jq -r "$2"; }
for f in "$F2A" "$F2B" "$F3" "$F4" "$F5" "$F6" "$F7" "$F8" "$F1" "$F10" "$F14" "$F16"; do
  [ -n "$(sel "$f")" ] && ok || nok "fix $f has a candidate"
done
for f in "$FIXOWN" "$F13" "$F15" "$F11"; do
  [ -z "$(sel "$f")" ] && ok || nok "fix $f has no candidate by default"
done

t "PRs by parent count: merge, squash, Bitbucket-style squash, the last (#N) of a revert, a stack, a back-merge"
assert_eq "$(fld "$F1" .pr)/$(fld "$F1" .pr_merge)" "1/$PR1" "a merge PR: number and merge commit"
assert_eq "$(fld "$F4" .pr)" "4" "Bitbucket squash (one parent, Merged in ...)"
assert_eq "$(fld "$F4" .pr_merge)" "$PR4" "its PR commit is the squash commit"
assert_eq "$(fld "$F5" .pr)" "5" "a revert with two (#N): the last one"
assert_eq "$(fld "$F3" .pr)/$(fld "$F3" .pr_files)/$(fld "$F3" .pr_lines)" "3/1/8" "a squash PR: p..commit"
assert_eq "$(fld "$F6" .pr)/$(fld "$F7" .pr)" "6/7" "a stack: each line belongs to the PR that first brought it"
assert_eq "$(fld "$F7" .pr_files)/$(fld "$F7" .pr_lines)" "1/3" "the stacked PR's diff starts at its merge base"
assert_eq "$(fld "$F8" .pr)/$(fld "$F8" .pr_files)/$(fld "$F8" .pr_lines)" "8/1/4" "a back-merge of the base into the PR branch does not enlarge the PR"
assert_eq "$(fld "$F1" .pr_files)/$(fld "$F1" .pr_lines)" "1/6" "PR #1 size"

t "head coordinates: a later PR inserting 30 lines above the blamed line"
assert_eq "$(fld "$F1" '.blames[0] | "\(.file) \(.line) \(.head_file) \(.head_line)"')" "src/calc.txt 34 src/calc.txt 4" "line 34 at the fix's parent is line 4 at the PR head"
assert_eq "$(fld "$F1" '.blames | length')" "1" "one blamed line"
assert_eq "$(fld "$F1" '.blames[0].text')" "calc 4" "the blamed line is the old text"
assert_eq "$(fld "$F3" '[.blames[] | .line] | join(",")')" "3,7" "two hunks, both blamed"
assert_eq "$(fld "$F3" '[.blames[] | .head_line] | join(",")')" "3,7" "head lines of a squash PR"
assert_eq "$(fld "$F3" .key)" "PROJ-7" "the bug key is the first key-shaped word of the fix message"
assert_eq "$(fld "$F1" .key)" "null" "no key"

t "dates and the score"
ft="$(git log -1 --format=%ct "$F1")"; pt="$(git log -1 --format=%ct "$PR1")"
assert_eq "$(fld "$F1" .fix_time)/$(fld "$F1" .pr_time)" "$ft/$pt" "epochs: a direct fix is when it reached the base; a merge PR is its merge commit"
assert_eq "$(fld "$F1" .gap_days)" "$(((ft - pt) / 86400))" "gap_days is whole days"
assert_eq "$(fld "$F8" .fix_time)" "$(git log -1 --format=%ct "$F8")" "fix_time of PR #8's fix"
exp3="$(( 25 + 2 * 8 + 20 ))"; g3="$(fld "$F3" .gap_days)"; if [ "$g3" -le 14 ]; then exp3=$((exp3 + 15)); elif [ "$g3" -le 30 ]; then exp3=$((exp3 + 5)); fi
assert_eq "$(fld "$F3" .score)" "$exp3" "score = 25 if keyed + 8 per blamed line (max 5) + fix size 20/10 + gap 15/5"
assert_eq "$(jq -s '[.[].score] == ([.[].score] | sort | reverse)' "$C")" "true" "ranked by score, highest first"

t "paths: a space, non-ASCII"
assert_eq "$(fld "$F2A" '.blames[0] | "\(.file)|\(.head_file)|\(.head_line)"')" "src/with space/note.txt|src/with space/note.txt|2" "a path with a space"
assert_eq "$(fld "$F2B" '.blames[0].file')" "$NA" "a non-ASCII path is unquoted"
assert_eq "$(fld "$F2B" '.blames[0].head_file')" "$NA" "and its head file too"

t "filters: too-large PR, gap over the limit, a fix inside its own PR"
run "$BASH" "$EM" --repo "$R" --base main --max-pr-files 6 --out "$TEST_TMP/o1.jsonl"
assert_eq "$(jq -r --arg f "$F10" 'select(.fix == $f) | .fix' "$TEST_TMP/o1.jsonl")" "" "--max-pr-files 6 drops the 7-file PR"
assert_eq "$(fld "$F10" .pr_files)" "7" "by default it stays (7 files)"
run "$BASH" "$EM" --repo "$R" --base main --max-pr-lines 5 --out "$TEST_TMP/o1.jsonl"
assert_eq "$(jq -r --arg f "$F1" 'select(.fix == $f) | .fix' "$TEST_TMP/o1.jsonl")" "" "--max-pr-lines 5 drops the 6-line PR"
run "$BASH" "$EM" --repo "$R" --base main --max-fix-lines 3 --out "$TEST_TMP/o1.jsonl"
assert_eq "$(jq -r --arg f "$F3" 'select(.fix == $f) | .fix' "$TEST_TMP/o1.jsonl")" "" "--max-fix-lines 3 drops the 4-line fix (before any blame)"
assert_eq "$(jq -r --arg f "$F1" 'select(.fix == $f) | .fix' "$TEST_TMP/o1.jsonl")" "$F1" "and keeps the 2-line fix"
run "$BASH" "$EM" --repo "$R" --base main --max-gap-days 200 --out "$TEST_TMP/o1.jsonl"
assert_eq "$(jq -r --arg f "$F11" 'select(.fix == $f) | .gap_days' "$TEST_TMP/o1.jsonl")" "$((($(git log -1 --format=%ct "$F11") - $(git log -1 --format=%ct "$PR11")) / 86400))" "a long gap appears when the limit is raised"
assert_contains "$OUT" "candidates: 13" "13 with the gap raised (the own-PR fix is still no candidate)"
assert_eq "$(jq -r --arg f "$FIXOWN" 'select(.fix == $f) | .fix' "$TEST_TMP/o1.jsonl")" "" "a fix inside its own PR is never a candidate"

t "--exclude, --fix-subject-only, --fix-key-re, --fix-grep, --pr-re, --since"
run "$BASH" "$EM" --repo "$R" --base main --exclude '^nomatch/' --out "$TEST_TMP/o2.jsonl"
assert_eq "$(jq -r --arg f "$F13" 'select(.fix == $f) | .pr' "$TEST_TMP/o2.jsonl")" "13" "docs are skipped by default and kept when --exclude changes"
run "$BASH" "$EM" --repo "$R" --base main --exclude '' --out "$TEST_TMP/o2.jsonl"
assert_eq "$(jq -r --arg f "$F13" 'select(.fix == $f) | .pr' "$TEST_TMP/o2.jsonl")" "13" "an empty --exclude skips nothing"
run "$BASH" "$EM" --repo "$R" --base main --exclude 'sub\.txt$' --out "$TEST_TMP/o2.jsonl"
assert_eq "$(jq -r --arg f "$F14" 'select(.fix == $f) | .pr' "$TEST_TMP/o2.jsonl")" "" "a custom --exclude skips a path"
run "$BASH" "$EM" --repo "$R" --base main --fix-subject-only --out "$TEST_TMP/o3.jsonl"
assert_eq "$(jq -r --arg f "$F14" 'select(.fix == $f) | .pr' "$TEST_TMP/o3.jsonl")" "" "--fix-subject-only: the body's \"fixes\" no longer counts"
assert_eq "$(jq -r --arg f "$F1" 'select(.fix == $f) | .pr' "$TEST_TMP/o3.jsonl")" "1" "a subject match still counts"
assert_eq "$(fld "$F14" .pr)" "14" "by default the whole message counts"
run "$BASH" "$EM" --repo "$R" --base main --fix-key-re 'PROJ-[0-9]+' --out "$TEST_TMP/o4.jsonl"
assert_contains "$OUT" "candidates: 2" "--fix-key-re alone replaces the default word match"
assert_eq "$(jq -r '.key' "$TEST_TMP/o4.jsonl" | LC_ALL=C sort | tr '\n' ' ')" "PROJ-42 PROJ-7 " "both keyed fixes, keys as written"
run "$BASH" "$EM" --repo "$R" --base main --fix-grep 'calc off' --out "$TEST_TMP/o4.jsonl"
assert_contains "$OUT" "candidates: 1" "--fix-grep replaces the default"
run "$BASH" "$EM" --repo "$R" --base main --fix-grep 'calc off' --fix-key-re 'PROJ-42' --out "$TEST_TMP/o4.jsonl"
assert_contains "$OUT" "candidates: 2" "both given: either matches"
run "$BASH" "$EM" --repo "$R" --base main --pr-re 'no such marker' --out "$TEST_TMP/o4.jsonl"
assert_contains "$OUT" "candidates: 0" "no commit matches --pr-re: no PR, no pair"
assert_eq "$(wc -c < "$TEST_TMP/o4.jsonl" | tr -d ' ')" "0" "an empty file"
run "$BASH" "$EM" --repo "$R" --base main --pr-re '^Merge pull request #[0-9]+' --out "$TEST_TMP/o4.jsonl"
assert_eq "$(jq -r --arg f "$F3" 'select(.fix == $f) | .fix' "$TEST_TMP/o4.jsonl")" "" "--pr-re limited to merge commits: squash PRs vanish"
assert_eq "$(jq -r --arg f "$F1" 'select(.fix == $f) | .pr' "$TEST_TMP/o4.jsonl")" "1" "and merge PRs stay"
t6="$(git log -1 --format=%ct "$F6")"
since="$(jq -nr --argjson t "$t6" '$t | strftime("%Y-%m-%d")')"
run "$BASH" "$EM" --repo "$R" --base main --since "$since" --out "$TEST_TMP/o5.jsonl"
assert_eq "$(jq -r --arg f "$F2A" 'select(.fix == $f) | .fix' "$TEST_TMP/o5.jsonl")" "" "--since drops a fix from before the day"
assert_eq "$(jq -r --arg f "$F16" 'select(.fix == $f) | .pr' "$TEST_TMP/o5.jsonl")" "16" "and keeps one from after"
assert_eq "$(jq -s --argjson t "$t6" 'all(.[]; .fix_time >= ($t - ($t % 86400)))' "$TEST_TMP/o5.jsonl")" "true" "every fix is on or after the day"
assert_contains "$OUT" "path: $TEST_TMP/o5.jsonl" "--out names the file"
assert_eq "$(ls -l "$TEST_TMP/o5.jsonl" | cut -c1-10)" "-rw-------" "an explicit --out is 0600 too"

t "secrets are redacted, text is cut at 80 bytes on a UTF-8 boundary, --no-text leaves it out"
tx() { fld "$F16" ".blames | map(select(.line == $1)) | .[0].text"; }
assert_contains "$(tx 1)" "[redacted]" "a password assignment"
assert_not_contains "$(tx 1)" "hunter2hunter2" "its value is gone"
assert_contains "$(tx 1)" "password" "the name stays"
assert_eq "$(tx 2)" "url = http://x.example/y" "an ordinary assignment stays"
assert_not_contains "$(tx 3)" "AKIAABCDEFGHIJKLMNOP" "an AWS key shape"
assert_contains "$(tx 3)" "[redacted]" "replaced"
assert_eq "$(tx 4)" "plain line" "a plain line stays"
assert_eq "$(fld "$F16" '.blames | map(select(.line == 5)) | .[0].text | utf8bytelength')" "79" "101 bytes cut to 79: a 2-byte character is never split"
assert_eq "$(fld "$F16" '.blames | map(select(.line == 5)) | .[0].text | test("^a(é)+$")')" "true" "valid text"
run "$BASH" "$EM" --repo "$R" --base main --no-text --out "$TEST_TMP/o6.jsonl"
assert_eq "$(jq -s '[.[].blames[] | has("text")] | any' "$TEST_TMP/o6.jsonl")" "false" "--no-text: no text key anywhere"
assert_eq "$(schema_bad "$TEST_TMP/o6.jsonl")" "" "and the lines are still valid"
assert_eq "$(jq -s 'length' "$TEST_TMP/o6.jsonl")" "12" "same candidates"

t "the data home: refused when it or the slug directory is a link; an existing directory is reused"
H2="$TEST_TMP/home2"; mkdir -p "$H2"; ln -s "$TEST_TMP" "$H2/$SLUG"
ASDLC_REPLAY_HOME="$H2" run "$BASH" "$EM" --repo "$R" --base main
assert_eq "$CODE" "2" "a symlinked slug directory"; assert_contains "$ERR" "symlink" "says so"
rm -f "${H2:?}/${SLUG:?}"; ln -s "$H2" "$TEST_TMP/homelink"
ASDLC_REPLAY_HOME="$TEST_TMP/homelink" run "$BASH" "$EM" --repo "$R" --base main
assert_eq "$CODE" "2" "a symlinked data home"
ASDLC_REPLAY_HOME="relative/path" run "$BASH" "$EM" --repo "$R" --base main
assert_eq "$CODE" "2" "a relative data home"
mkdir -p "$H2/$SLUG"; ASDLC_REPLAY_HOME="$H2" run "$BASH" "$EM" --repo "$R" --base main
assert_eq "$CODE" "0" "an existing directory is reused"
rm -f "${H2:?}/${SLUG:?}/candidates.jsonl"; ln -s "$TEST_TMP/elsewhere.jsonl" "$H2/$SLUG/candidates.jsonl"
ASDLC_REPLAY_HOME="$H2" run "$BASH" "$EM" --repo "$R" --base main
assert_eq "$CODE" "2" "a symlinked output file"
assert_eq "$(ls "$TEST_TMP/elsewhere.jsonl" 2>/dev/null)" "" "nothing was written through the link"

t "the fixture candidate for the scorer follows the schema"
assert_eq "$(schema_bad "$RFIX/candidate-1.jsonl")" "" "tests/replay/fixtures/candidate-1.jsonl"
assert_eq "$(wc -l < "$RFIX/candidate-1.jsonl" | tr -d ' ')" "3" "three lines"

finish
