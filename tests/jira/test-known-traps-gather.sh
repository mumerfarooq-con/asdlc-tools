#!/usr/bin/env bash
# known-traps.sh, the first half: next-id and gather (the inputs, the fix diff, the causes, the states). The
# prepare half, with learn-draft-lib.sh's pieces, is test-known-traps-prepare.sh. Offline: the trap fixtures
# (PROJ-7, "is caused by" PROJ-3) and sandbox git repos built here; no network. Shared setup: trap-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/trap-common.sh"
. "$LIB"
NL=$'\n'
GATHER_RE='^GATHER PROJ-7: next T-005; cause 1 \(1 with a plan\); related 1; fix diff [1-9][0-9]* lines; context fetched 2026-12-20; record sha256:[0-9a-f]{64}$'
base_repo() { TRAP_REPO_HISTORY=1 trap_base_repo "$@"; }
# PROJ-7's fix on the branch fix/PROJ-7 (one commit that also touches a .env), then back on main. FIX = its commit.
fix_branch() {
  git checkout -q -b fix/PROJ-7
  cp "$TFX/repo/member_badge-fix.py" header/member_badge.py
  cp "$TFX/repo/permissions-fix.py" downloads/permissions.py
  printf 'API_KEY=not-a-real-value\n' > .env
  git add header downloads .env && git commit -qm "PROJ-7: the header gets its own badge_label"
  FIX="$(git rev-parse HEAD)"
  git checkout -q main
}
bug_plan() {  # <status> [branch]: plans/PROJ-7.plan.md with a header block
  printf '<!-- asdlc\nticket: PROJ-7\nstatus: %s\nplan_hash: sha256:00\nbranch: %s\npr:\n-->\n# PROJ-7: plan\n' "$1" "${2:-}" > plans/PROJ-7.plan.md
}

# ---- next-id -----------------------------------------------------------------------------------------
t "next-id: the largest heading plus 1; a near miss counts, a fenced example does not"
sandbox; mkdir docs
run "$KT" next-id; assert_eq "$CODE/$OUT" "0/T-001" "no file"
cp "$ROOT/plugins/asdlc/jira/templates/docs/known-traps.md" docs/known-traps.md
run "$KT" next-id; assert_eq "$CODE/$OUT" "0/T-001" "the template, no entries"
printf '## T-009 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: x\n' > docs/known-traps.md
run "$KT" next-id; assert_eq "$OUT" "T-010" "T-009"
printf '## T-999 | 2026-01-01 | PROJ-1 (caused by unknown)\n' > docs/known-traps.md
run "$KT" next-id; assert_eq "$OUT" "T-1000" "T-999"
printf '## T-002 | 2026-01-01 | PROJ-1 (caused by unknown)\n\n## T-010 | 2026-01-01 | PROJ-2 (caused by unknown)\n\n## T-003 | 2026-01-01 | PROJ-3 (caused by unknown)\n' > docs/known-traps.md
run "$KT" next-id; assert_eq "$OUT" "T-011" "out of order"
cp "$TFX/docs/known-traps.md" docs/known-traps.md
run "$KT" next-id; assert_eq "$CODE/$OUT/$ERR" "0/T-005/" "T-001 and the malformed '## T-004 near miss' (a fenced T-050 does not count)"
printf '## T-004 near miss\n' > docs/known-traps.md
run "$KT" next-id; assert_eq "$OUT" "T-005" "a near miss alone"
assert_eq "$(learn_next_id "$SB/docs/known-traps.md")" "T-005" "learn_next_id says the same"

t "next-id: a refused KNOWN_TRAPS_PATH is 2, no config is 1, an argument is usage"
sandbox "KNOWN_TRAPS_PATH=plans/known-traps.md"
run "$KT" next-id; assert_eq "$CODE/$OUT" "2/" "refused path"; assert_contains "$ERR" "(refused)" "says refused"
sandbox; mkdir docs; ln -s "$SB" docs/link
conf_set KNOWN_TRAPS_PATH docs/link/known-traps.md
run "$KT" next-id; assert_eq "$CODE" "2" "a symlink on the path"
conf_set KNOWN_TRAPS_PATH docs/known-traps.md
run "$KT" next-id extra; assert_eq "$CODE" "2" "usage"
run "$KT" frob; assert_eq "$CODE" "2" "unknown subcommand"
rm .asdlc/jira.conf
run "$KT" next-id; assert_eq "$CODE" "1" "no config"

t "--conf and --fixtures are test modes: refused outside tests, before anything is read"
sandbox; mkdir docs
for args in "next-id" "gather PROJ-7" "prepare PROJ-7 sha256:$(printf '%064d' 0)"; do
  run env -u ASDLC_TEST_FIXTURE_CHECK "$KT" $args --conf .asdlc/jira.conf
  assert_eq "$CODE/$OUT" "2/" "$args --conf"; assert_contains "$ERR" "known-traps.sh: refused: --fixtures and --conf are test modes" "$args --conf: says why"
done
run env -u ASDLC_TEST_FIXTURE_CHECK "$KT" next-id --fixtures "$SB"; assert_eq "$CODE/$OUT" "2/" "--fixtures"
run env -u ASDLC_TEST_FIXTURE_CHECK ASDLC_FIXTURES="$SB" "$KT" next-id; assert_eq "$CODE/$OUT" "2/" "ASDLC_FIXTURES"
run env -u ASDLC_TEST_FIXTURE_CHECK "$KT" next-id; assert_eq "$CODE/$OUT" "0/T-001" "no test mode: it runs"
[ ! -e plans ] && ok || nok "a refusal wrote plans/"

# ---- the badge incident ------------------------------------------------------------------------------
t "the badge incident: gather with --fix, then the good draft prepares"
base_repo; fix_branch
run "$KT" gather PROJ-7 --fix "$FIX"
assert_eq "$CODE/$ERR" "0/" "exit and stderr"
[[ $OUT =~ $GATHER_RE ]] && ok || nok "the GATHER line: $OUT"
REC="${OUT##*record }"
assert_eq "$REC" "sha256:$(sha plans/PROJ-7/trap/record)" "the record hash is the record file's"
no_text gather
in="$(cat plans/PROJ-7/trap/inputs.md)"
assert_contains "$in" "- plans/PROJ-3.plan.md: the plan of PROJ-3" "inputs.md lists PROJ-3's plan"
assert_contains "$in" "- plans/PROJ-7/trap/fix.diff: the fix (" "inputs.md lists fix.diff"
assert_contains "$in" "- plans/PROJ-7/context.md:" "and the bug's context"
assert_contains "$in" "- docs/known-traps.md:" "and the known traps"
assert_contains "$in" "- docs/access-rules.md:" "and the access rules"
assert_contains "$in" "Draft (the only file to write): plans/PROJ-7/trap/draft.md" "the draft path"
assert_contains "$in" "Allowed causes: PROJ-3" "the causes"
assert_not_contains "$in" "PROJ-9.plan" "a related ticket without a plan is not listed"
assert_not_contains "$in" "Gold" "no ticket text in inputs.md"
fd="$(cat plans/PROJ-7/trap/fix.diff)"
assert_contains "$fd" "def can_download_hd" "fix.diff has the can_download_hd change"
assert_contains "$fd" "badge_label" "and the header's own label"
assert_not_contains "$fd" ".env" "not the .env the commit also touched"
assert_not_contains "$fd" "not-a-real-value" "nor its value"
n="${OUT#*fix diff }"; n="${n%% lines*}"
assert_eq "$n" "$(( $(wc -l < plans/PROJ-7/trap/fix.diff) ))" "the line count is fix.diff's"
assert_eq "$(cat plans/PROJ-7/trap/record)" "asdlc trap record v1
bug PROJ-7
id T-005
date 2026-12-29
causes PROJ-3
access-rules docs/access-rules.md sha256:$(sha docs/access-rules.md)
known-traps docs/known-traps.md sha256:$(sha docs/known-traps.md)
tree $(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")" "the record"
cp "$TFX/draft-good.md" "$DRAFT"
accepted "the good draft"
cmp -s "$DRAFT" "$TFX/draft-good.md" && ok || nok "prepare changed the draft"
run "$KT" prepare PROJ-7 "${REC#sha256:}"; assert_eq "$CODE/$OUT" "0/DRAFT T-005 PROJ-7 sha256:$(sha "$DRAFT")" "the bare hex is taken too"
for f in docs/known-traps.md docs/access-rules.md; do cmp -s "$f" "$TFX/$f" && ok || nok "$f was written"; done

t "the badge incident over the MCP raw view: the same causes and related count"
base_repo; rm -rf plans/PROJ-7/raw; cp -R "$TFX/raw-mcp" plans/PROJ-7/raw
run "$KT" gather PROJ-7
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "; cause 1 (1 with a plan); related 1; fix diff 0 lines; " "the counts"
assert_contains "$(cat plans/PROJ-7/trap/record)" "${NL}causes PROJ-3${NL}" "the record's causes"

t "gather removes an old draft and keeps nothing of a fix diff it no longer finds"
gathered
printf 'old\n' > plans/PROJ-7/trap/fix.diff
run "$KT" gather PROJ-7
assert_eq "$CODE" "0" "exit"
[ ! -e "$DRAFT" ] && ok || nok "the old draft is still there"
[ ! -e plans/PROJ-7/trap/fix.diff ] && ok || nok "a stale fix.diff is still there"
assert_not_contains "$(cat plans/PROJ-7/trap/inputs.md)" "fix.diff" "inputs.md lists no fix.diff"

# ---- the fix diff --------------------------------------------------------------------------------------
t "fix diff: the bug plan's branch, not merged: the three-dot diff"
base_repo; fix_branch; bug_plan done fix/PROJ-7
printf 'main moved on\n' > notes.txt; git add notes.txt; git commit -qm "main only"
run "$KT" gather PROJ-7
assert_eq "$CODE" "0" "exit"
assert_not_contains "$OUT" "no fix diff" "a diff was found"
fd="$(cat plans/PROJ-7/trap/fix.diff)"
assert_contains "$fd" "badge_label" "the branch's change"
assert_not_contains "$fd" "notes.txt" "not main's own commit after the branch point"
assert_not_contains "$fd" ".env" "secret files left out"
assert_contains "$(cat plans/PROJ-7/trap/inputs.md)" "- plans/PROJ-7.plan.md: the bug's plan" "the bug's plan is listed"

t "fix diff: the branch already merged by a merge commit: that merge's first-parent diff, not empty"
base_repo; fix_branch; bug_plan done fix/PROJ-7
printf 'main moved on\n' > notes.txt; git add notes.txt; git commit -qm "main only"
git merge -q --no-ff -m "Merge fix/PROJ-7" fix/PROJ-7
for i in 1 2 3; do printf '%s\n' "$i" >> notes.txt; git commit -qam "later $i"; done
git checkout -q -b other; printf 'other\n' > other.txt; git add other.txt; git commit -qm other
git checkout -q main; git merge -q --no-ff -m "Merge other" other
run "$KT" gather PROJ-7
assert_eq "$CODE" "0" "exit"
assert_not_contains "$OUT" "no fix diff" "a diff was found"
assert_not_contains "$OUT" "fix diff 0 lines" "not empty"
fd="$(cat plans/PROJ-7/trap/fix.diff)"
assert_contains "$fd" "badge_label" "the merged change"
assert_contains "$fd" "def can_download_hd" "and the permission check's hunk"
assert_not_contains "$fd" "other.txt" "not a later merge"
assert_not_contains "$fd" "notes.txt" "not main's own commits"
assert_not_contains "$fd" ".env" "secret files left out"

t "fix diff: the merge window: a merge 4 first-parent commits back is outside a window of 3 and inside 4"
base_repo; fix_branch; bug_plan done fix/PROJ-7
git merge -q --no-ff -m "Merge fix/PROJ-7" fix/PROJ-7
for i in 1 2 3; do printf '%s\n' "$i" > "later$i.txt"; git add "later$i.txt"; git commit -qm "later $i"; done
assert_eq "$(git rev-list --first-parent HEAD | grep -n "$(git rev-parse HEAD~3)" | cut -d: -f1)" "4" "the merge is the 4th commit of the first-parent line"
run env ASDLC_TEST_MERGE_WINDOW=3 "$KT" gather PROJ-7
assert_eq "$CODE" "0" "window 3: exit"
assert_contains "$OUT" "fix diff 0 lines; no fix diff: the merge was not found in the last 3 commits of main; pass --fix <commit>; context fetched " "window 3: the hint names the window"
[ ! -e plans/PROJ-7/trap/fix.diff ] && ok || nok "window 3: a fix.diff was written"
run env ASDLC_TEST_MERGE_WINDOW=4 "$KT" gather PROJ-7
assert_eq "$CODE" "0" "window 4: exit"
assert_not_contains "$OUT" "no fix diff" "window 4: found"
assert_contains "$(cat plans/PROJ-7/trap/fix.diff)" "badge_label" "window 4: the merged change"
run "$KT" gather PROJ-7
assert_not_contains "$OUT" "no fix diff" "no setting: the 500-commit window finds it"
for bad in 0 -3 3x "" 03 " 3" 1000000000; do
  run env ASDLC_TEST_MERGE_WINDOW="$bad" "$KT" gather PROJ-7
  assert_not_contains "$OUT" "no fix diff" "window '$bad' is ignored (not a positive integer): the default window"
done
run env -u ASDLC_TEST_FIXTURE_CHECK ASDLC_TEST_MERGE_WINDOW=3 "$KT" gather PROJ-7
assert_not_contains "$OUT" "no fix diff" "outside the test gate the setting changes nothing"
run env ASDLC_TEST_FIXTURE_CHECK=0 ASDLC_TEST_MERGE_WINDOW=3 "$KT" gather PROJ-7
assert_not_contains "$OUT" "no fix diff" "the gate is exactly 1"

t "the date seam: under the gate a set but malformed ASDLC_TRAP_TODAY is refused (2); a good one is used; no gate, no seam"
base_repo
for bad in 2026-1-1 20261229 2026-12-29x tomorrow; do
  run env ASDLC_TRAP_TODAY="$bad" "$KT" gather PROJ-7
  assert_eq "$CODE/$OUT" "2/" "'$bad': refused, nothing on stdout"
  assert_contains "$ERR" "ASDLC_TRAP_TODAY must be YYYY-MM-DD" "'$bad': says why"
done
run env ASDLC_TRAP_TODAY= "$KT" gather PROJ-7
assert_not_contains "$ERR" "ASDLC_TRAP_TODAY" "an empty value is the real date"
run env -u ASDLC_TEST_FIXTURE_CHECK ASDLC_TRAP_TODAY=tomorrow "$KT" gather PROJ-7
assert_not_contains "$ERR" "ASDLC_TRAP_TODAY" "outside the test gate the value is not read"

t "fix diff: a fast-forward merge, a squash merge or a deleted branch: 0 lines and the --fix hint"
base_repo; fix_branch; bug_plan done fix/PROJ-7
git merge -q --squash fix/PROJ-7 >/dev/null 2>&1; git commit -qm "PROJ-7 (squashed)"; git branch -q -D fix/PROJ-7
run "$KT" gather PROJ-7
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "; fix diff 0 lines; no fix diff: the branch is gone or was squash-merged; pass --fix <commit>; context fetched 2026-12-20; record sha256:" "deleted after a squash"
[ ! -e plans/PROJ-7/trap/fix.diff ] && ok || nok "a fix.diff was written"
base_repo; fix_branch; bug_plan done fix/PROJ-7
git merge -q --ff-only fix/PROJ-7
run "$KT" gather PROJ-7
assert_contains "$OUT" "; fix diff 0 lines; no fix diff: the merge was not found in the last 500 commits of main; pass --fix <commit>; context fetched " "fast-forward: no merge commit to find, and the hint says so"
base_repo; bug_plan done fix/PROJ-7
run "$KT" gather PROJ-7
assert_contains "$OUT" "fix diff 0 lines; no fix diff:" "the branch never existed here"
base_repo; fix_branch; bug_plan done '-x'
run "$KT" gather PROJ-7
assert_eq "$CODE" "0" "a branch header that reads as an option"
assert_contains "$OUT" "fix diff 0 lines; no fix diff:" "is not used"
base_repo "TARGET_BRANCH="; fix_branch; bug_plan done fix/PROJ-7
run "$KT" gather PROJ-7
assert_contains "$OUT" "fix diff 0 lines; no fix diff:" "no TARGET_BRANCH"

t "fix diff: --fix takes a commit; anything else is refused before anything is written"
base_repo; fix_branch
for bad in -x --all "a b" 'HEAD:x' nosuchref 'HEAD@{1}'; do
  run "$KT" gather PROJ-7 --fix "$bad"
  assert_eq "$CODE/$OUT" "2/" "--fix '$bad'"
done
run "$KT" gather PROJ-7 --fix "$(git rev-list --max-parents=0 HEAD)"
assert_eq "$CODE" "2" "a root commit"; assert_contains "$ERR" "no parent" "says why"
run "$KT" gather PROJ-7 --fix; assert_eq "$CODE" "2" "--fix with no value"
run "$KT" gather PROJ-7 --fix "$FIX" --fix "$FIX"; assert_eq "$CODE" "2" "--fix twice"
[ ! -e plans/PROJ-7/trap ] && ok || nok "a refusal wrote trap/"
run "$KT" gather PROJ-7 --fix fix/PROJ-7; assert_eq "$CODE" "0" "a branch name is a commit"

t "fix diff: cut at 300 KB"
base_repo; git checkout -q -b fix/PROJ-7
awk 'BEGIN { for (i = 0; i < 12000; i++) printf "line %06d of a long generated file\n", i }' > big.txt
git add big.txt; git commit -qm big; FIX="$(git rev-parse HEAD)"; git checkout -q main
run "$KT" gather PROJ-7 --fix "$FIX"
assert_eq "$CODE" "0" "exit"
assert_eq "$(tail -n1 plans/PROJ-7/trap/fix.diff)" "(cut)" "the last line"
sz="$(( $(wc -c < plans/PROJ-7/trap/fix.diff) ))"
[ "$sz" -le 307210 ] && ok || nok "fix.diff is $sz bytes"

# ---- causes --------------------------------------------------------------------------------------------
t "no cause link: the hint with the fetch date, and unknown is the one allowed cause; --cause adds one"
base_repo
jq '.fields.issuelinks = []' "$TFX/raw-rest/issue.json" > plans/PROJ-7/raw/issue.json
run "$KT" gather PROJ-7
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "GATHER PROJ-7: next T-005; no cause link in the context fetched 2026-12-20; pass --cause <KEY> if it was linked later; related 0; " "the hint"
assert_contains "$(cat plans/PROJ-7/trap/record)" "${NL}causes unknown${NL}" "the record allows unknown"
REC="${OUT##*record }"; dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by unknown") } 1'
accepted "a draft caused by unknown"
run "$KT" gather PROJ-7 --cause PROJ-3
assert_contains "$OUT" "; cause 1 (1 with a plan); related 0; " "--cause PROJ-3"
assert_contains "$(cat plans/PROJ-7/trap/record)" "${NL}causes PROJ-3${NL}" "the record allows PROJ-3"
assert_contains "$(cat plans/PROJ-7/trap/inputs.md)" "- plans/PROJ-3.plan.md: the plan of PROJ-3" "its plan is listed"
REC="${OUT##*record }"; cp "$TFX/draft-good.md" "$DRAFT"
accepted "a draft caused by PROJ-3"
run "$KT" gather PROJ-7 --cause PROJ-12
assert_contains "$OUT" "; cause 1 (0 with a plan); " "--cause with no plan"
for bad in proj-3 PROJ 'PROJ-3 x' PROJ-7 -x; do
  run "$KT" gather PROJ-7 --cause "$bad"; assert_eq "$CODE/$OUT" "2/" "--cause '$bad'"
done

t "a cause link and --cause: both allowed, each once; a cause's saved context is listed"
base_repo
mkdir -p plans/PROJ-3 plans/PROJ-12; printf 'ctx\n' > plans/PROJ-3/context.md
run "$KT" gather PROJ-7 --cause PROJ-12
assert_contains "$OUT" "; cause 2 (1 with a plan); " "two causes"
assert_contains "$(cat plans/PROJ-7/trap/record)" "${NL}causes PROJ-3,PROJ-12${NL}" "the record"
assert_contains "$(cat plans/PROJ-7/trap/inputs.md)" "- plans/PROJ-3/context.md: the ticket context of PROJ-3" "the cause's context"
run "$KT" gather PROJ-7 --cause PROJ-3
assert_contains "$(cat plans/PROJ-7/trap/record)" "${NL}causes PROJ-3${NL}" "the same key once"

# ---- gather states ---------------------------------------------------------------------------------------
t "gather: no context and no plan is 3; a plan (STALE too) with no context is 4; nothing is written"
base_repo; rm -rf plans/PROJ-7
run "$KT" gather PROJ-7
assert_eq "$CODE" "3" "no context, no plan"
assert_eq "$OUT" "GATHER PROJ-7: no context and no plan file: fetch the ticket, then gather again" "the line"
[ ! -e plans/PROJ-7 ] && ok || nok "plans/PROJ-7 was made"
mkdir -p plans/PROJ-7; printf 'x\n' > plans/PROJ-7.plan.prev.md
run "$KT" gather PROJ-7; assert_eq "$CODE" "3" "a .plan.prev.md alone is no plan"
rm plans/PROJ-7.plan.prev.md
bug_plan stale; cp plans/PROJ-7.plan.md "$SB/before"
run "$KT" gather PROJ-7 --fix HEAD
assert_eq "$CODE" "4" "a STALE plan, no context"
assert_eq "$OUT" "GATHER PROJ-7: no context for PROJ-7 and a plan exists (STALE): re-plan it with /asdlc:jira-run, or run /asdlc:jira-trap after it is planned" "the line"
cmp -s plans/PROJ-7.plan.md "$SB/before" && ok || nok "the plan changed"
[ ! -e plans/PROJ-7.plan.prev.md ] && ok || nok "a .prev was written"
[ ! -e plans/PROJ-7/trap ] && ok || nok "trap/ was made"
bug_plan approved
run "$KT" gather PROJ-7; assert_eq "$CODE" "4" "any plan state"
assert_contains "$OUT" "a plan exists (" "names the state"
mkdir -p plans/PROJ-7/raw; cp "$TFX/raw-rest/"* plans/PROJ-7/raw/
run "$KT" gather PROJ-7; assert_eq "$CODE" "4" "raw/ alone is not a context"
cp "$TFX/context-PROJ-7.md" plans/PROJ-7/context.md
bug_plan stale
run "$KT" gather PROJ-7; assert_eq "$CODE" "0" "a context with a STALE plan: gathered"
assert_eq "$(sed -n 's/^status: //p' plans/PROJ-7.plan.md)" "stale" "the plan is untouched"

t "gather and prepare refuse a symlinked plans/<BUG>, trap/ or file in it, and a refused docs path"
base_repo; mkdir "$SB/elsewhere"
ln -s "$SB/elsewhere" plans/PROJ-7/trap
run "$KT" gather PROJ-7; assert_eq "$CODE/$OUT" "2/" "symlinked trap/"
assert_eq "$(ls "$SB/elsewhere")" "" "nothing written through it"
run "$KT" prepare PROJ-7 "sha256:$(printf '%064d' 0)"; assert_eq "$CODE" "2" "prepare: symlinked trap/"
rm plans/PROJ-7/trap
for f in record inputs.md fix.diff draft.md; do
  mkdir -p plans/PROJ-7/trap; ln -s "$SB/elsewhere/x" "plans/PROJ-7/trap/$f"
  run "$KT" gather PROJ-7; assert_eq "$CODE" "2" "symlinked trap/$f"
  rm -rf plans/PROJ-7/trap
done
mv plans/PROJ-7 "$SB/p7"; ln -s "$SB/p7" plans/PROJ-7
run "$KT" gather PROJ-7; assert_eq "$CODE" "2" "symlinked plans/PROJ-7"
rm plans/PROJ-7; mv "$SB/p7" plans/PROJ-7
conf_set KNOWN_TRAPS_PATH plans/x.md
run "$KT" gather PROJ-7; assert_eq "$CODE/$OUT" "2/" "refused KNOWN_TRAPS_PATH"
conf_set KNOWN_TRAPS_PATH docs/access-rules.md
run "$KT" gather PROJ-7; assert_eq "$CODE" "2" "the two paths name one file"
mkdir docs/dir.md; conf_set KNOWN_TRAPS_PATH docs/dir.md
run "$KT" gather PROJ-7; assert_eq "$CODE/$OUT" "2/" "a directory at KNOWN_TRAPS_PATH"
conf_set KNOWN_TRAPS_PATH docs/known-traps.md
run "$KT" gather proj-7; assert_eq "$CODE" "2" "a bad key"
run "$KT" gather; assert_eq "$CODE" "2" "no key"
run "$KT" gather PROJ-7 --what; assert_eq "$CODE" "2" "an unknown option"
[ ! -e plans/PROJ-7/trap ] && ok || nok "a refusal wrote trap/"
mkdir "$TEST_TMP/nogit"; cd "$TEST_TMP/nogit"
run "$KT" gather PROJ-7 --conf "$SB/.asdlc/jira.conf"; assert_eq "$CODE" "2" "not a git repository"

t "gather and prepare refuse a missing known-traps file; gather refuses a bug that has an entry; nothing is written"
base_repo
mv docs/known-traps.md "$SB/kt"
run "$KT" gather PROJ-7
assert_eq "$CODE/$OUT" "2/" "gather: no known-traps file"
assert_contains "$ERR" "the known-traps file (docs/known-traps.md) is missing: create it with /asdlc:jira-setup" "the jira-setup hint"
[ ! -e plans/PROJ-7/trap ] && ok || nok "gather wrote trap/ for a missing known-traps file"
mv "$SB/kt" docs/known-traps.md
run "$KT" gather PROJ-7; REC="${OUT##*record }"; cp "$TFX/draft-good.md" "$DRAFT"
mv docs/known-traps.md "$SB/kt"
refused "prepare: no known-traps file" "is missing: create it with /asdlc:jira-setup"
mv "$SB/kt" docs/known-traps.md
accepted "the file back"
cp plans/PROJ-7/trap/record "$TEST_TMP/rec"
printf '\n## T-005 | 2026-12-20 | PROJ-7 (caused by PROJ-3)\nTrap: a\nHow to spot it: b\nRule: c\nTest: d\n' >> docs/known-traps.md
run "$KT" gather PROJ-7
assert_eq "$CODE/$OUT" "2/" "gather: an entry for the bug exists"
assert_contains "$ERR" "refusing: an entry for PROJ-7 exists already (T-005); one entry per bug; nothing was written" "says which"
cmp -s plans/PROJ-7/trap/record "$TEST_TMP/rec" && ok || nok "the record was rewritten"
[ -f "$DRAFT" ] && ok || nok "the draft was removed"
no_text "an entry exists"
rm plans/PROJ-7/context.md
run "$KT" gather PROJ-7; assert_eq "$CODE/$OUT" "2/" "refused before the no-context exit"
run "$KT" gather PROJ-8; assert_eq "$CODE" "3" "another bug is not refused"


finish
