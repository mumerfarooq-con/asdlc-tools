#!/usr/bin/env bash
# known-traps.sh: next-id, gather (the inputs, the fix diff, the record) and prepare (the draft checked
# against the record and the tree), with learn-lib.sh's draft pieces. Offline: the trap fixtures
# (PROJ-7, "is caused by" PROJ-3) and sandbox git repos built here; no network.
. "$(dirname "$0")/helpers.sh"
KT="$S/known-traps.sh"
PS="$SHARED/plan-state.sh"
LIB="$SHARED/learn-lib.sh"
TFX="$FIXTURES/trap"
export ASDLC_TEST_FIXTURE_CHECK=1 ASDLC_TRAP_TODAY=2026-12-29
. "$LIB"
NL=$'\n'
GATHER_RE='^GATHER PROJ-7: next T-005; cause 1 \(1 with a plan\); related 1; fix diff [1-9][0-9]* lines; context fetched 2026-12-20; record sha256:[0-9a-f]{64}$'
sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# The badge incident's repo: the docs, PROJ-3's change committed on main, PROJ-7's context saved, and
# PROJ-3's plan. An ignored .claude/settings.local.json and a CLAUDE.md, as a project has them.
base_repo() {  # [conf lines...]
  sandbox "SENSITIVE_TOPICS=badge" "$@"
  printf '.claude/settings.local.json\n' > .gitignore
  mkdir -p docs downloads header tests .claude
  cp "$TFX/docs/known-traps.md" "$TFX/docs/access-rules.md" docs/
  cp "$TFX/repo/permissions.py" downloads/permissions.py
  cp "$TFX/repo/member_badge-before.py" header/member_badge.py
  printf 'def test_placeholder():\n    pass\n' > tests/test_downloads.py
  printf '# Project rules\n' > CLAUDE.md
  printf '{"permissions": {"allow": []}}\n' > .claude/settings.local.json
  git add -A && git commit -qm base
  cp "$TFX/repo/member_badge-cause.py" header/member_badge.py
  git commit -qam "PROJ-3: the header shows the member level as a label"
  mkdir -p plans/PROJ-7
  cp -R "$TFX/raw-rest" plans/PROJ-7/raw
  cp "$TFX/context-PROJ-7.md" plans/PROJ-7/context.md
  cp "$TFX/plan-PROJ-3.md" plans/PROJ-3.plan.md
}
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
gathered() {  # base_repo, gather, the good draft in place; REC = the record hash
  base_repo "$@"
  run "$KT" gather PROJ-7
  REC="${OUT##*record }"
  [ "$CODE" = 0 ] && [[ $REC =~ ^sha256:[0-9a-f]{64}$ ]] && ok || nok "gather failed: $CODE $OUT $ERR"
  cp "$TFX/draft-good.md" plans/PROJ-7/trap/draft.md
}
# No ticket, plan, diff or draft text reaches either stream.
no_text() {  # <what>
  local w
  for w in Gold gold member session badge_label can_download_hd 'caused by PROJ' summary 'not-a-real' pwned touch; do
    assert_not_contains "$OUT$ERR" "$w" "$1: no '$w'"
  done
  case "$OUT$ERR" in *$'\033'*) nok "$1: an escape byte reached a stream" ;; *) ok ;; esac
}
DRAFT=plans/PROJ-7/trap/draft.md
dv() {  # <awk program>: the good draft, edited by awk, as the draft
  LC_ALL=C awk "$1" "$TFX/draft-good.md" > "$DRAFT"
}
refused() {  # <what> <fragment of stderr>: prepare refuses, nothing on stdout
  run "$KT" prepare PROJ-7 "$REC"
  assert_eq "$CODE" "2" "$1: exit"
  assert_eq "$OUT" "" "$1: nothing on stdout"
  assert_contains "$ERR" "$2" "$1: the reason"
  no_text "$1"
}
accepted() {  # <what>
  run "$KT" prepare PROJ-7 "$REC"
  assert_eq "$CODE/$ERR" "0/" "$1: exit and stderr"
  assert_eq "$OUT" "DRAFT T-005 PROJ-7 sha256:$(sha "$DRAFT")" "$1: the draft line"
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

# ---- prepare: the record and the tree ---------------------------------------------------------------------
t "prepare: the record must be the one gather wrote"
gathered
run "$KT" prepare PROJ-7 "sha256:$(printf '%064d' 0)"; assert_eq "$CODE/$OUT" "2/" "a wrong hash"
assert_contains "$ERR" "its hash differs" "says why"
for bad in "" sha256: "sha256:${REC#sha256:}0" "SHA256:${REC#sha256:}" "$(printf '%s' "${REC#sha256:}" | tr a-f A-F)"; do
  run "$KT" prepare PROJ-7 "$bad"; assert_eq "$CODE/$OUT" "2/" "hash '$bad'"
done
cp plans/PROJ-7/trap/record "$TEST_TMP/rec"
sed 's/^causes PROJ-3$/causes PROJ-3,PROJ-9/' "$TEST_TMP/rec" > plans/PROJ-7/trap/record
refused "a cause added to the record after gather" "its hash differs"
printf ' ' >> plans/PROJ-7/trap/record; refused "a byte added" "its hash differs"
rm plans/PROJ-7/trap/record; refused "no record" "no record for PROJ-7"
cp "$TEST_TMP/rec" plans/PROJ-7/trap/record
accepted "the record restored"
run "$KT" prepare PROJ-8 "$REC"; assert_eq "$CODE" "2" "another bug"
run "$KT" prepare PROJ-7; assert_eq "$CODE" "2" "usage"

t "prepare: files changed since gather are refused, plans/ never counts"
since() {  # <what> <change command> <fragment>
  gathered; eval "$2"
  refused "$1" "files changed since gather: $3"
}
since "CLAUDE.md" "printf 'x\n' >> CLAUDE.md" "the working tree"
since "the ignored .claude/settings.local.json" "printf '{}\n' > .claude/settings.local.json" "the working tree"
since "a new file in .claude/" "mkdir -p .claude/agents; printf 'x\n' > .claude/agents/a.md" "the working tree"
since "a new file in .asdlc/" "printf 'x\n' > .asdlc/notes" "the working tree"
since "a new untracked file outside plans/" "printf 'x\n' > notes.md" "the working tree"
since "a tracked file" "printf 'x\n' >> downloads/permissions.py" "the working tree"
since "a staged file" "printf 'x\n' > staged.py; git add staged.py" "the working tree"
since "a commit" "git commit -q --allow-empty -m empty" "the working tree"
since "git's own exclude file" "printf 'notes.md\n' >> .git/info/exclude" "the working tree"
since "a git hook" "mkdir -p .git/hooks; printf '#!/bin/sh\n' > .git/hooks/pre-commit" "the working tree"
since "the known-traps file" "printf 'x\n' >> docs/known-traps.md" "the known-traps file"
since "the access-rules file" "printf 'x\n' >> docs/access-rules.md" "the access-rules file"
since "KNOWN_TRAPS_PATH moved" "cp docs/known-traps.md docs/traps2.md; git add docs/traps2.md; git commit -qm t2; conf_set KNOWN_TRAPS_PATH docs/traps2.md" "the known-traps file"
gathered; printf 'x\n' >> docs/known-traps.md; printf 'x\n' >> CLAUDE.md
refused "two at once" "files changed since gather: the known-traps file, the working tree"
gathered
printf 'scratch\n' > plans/PROJ-7/trap/scratch.md; printf 'x\n' >> plans/PROJ-3.plan.md; mkdir -p prds; printf 'x\n' > prds/a.md
accepted "a change under plans/PROJ-7/trap/, plans/ and prds/"
git init -q .claude/worktrees/w; printf 'x\n' > .claude/worktrees/w/f
run "$KT" gather PROJ-7; REC="${OUT##*record }"; cp "$TFX/draft-good.md" "$DRAFT"
printf 'y\n' > .claude/worktrees/w/f; printf 'z\n' > .claude/worktrees/w/g
accepted "a change in a Claude Code worktree under .claude/worktrees/"

# ---- prepare: the draft format ---------------------------------------------------------------------------
t "prepare: each break of the draft format is refused, by line and field, with no draft text"
gathered
dv 'NR == 1 { sub(/T-005/, "T-006") } 1';                    refused "line 1, another id" 'line 1 is not "<!-- asdlc trap draft v1 | bug PROJ-7 | id T-005 -->"'
dv 'NR == 1 { $0 = "" } 1';                                  refused "no draft marker" "line 1 is not"
dv 'NR == 2 { sub(/T-005/, "T-006") } 1';                    refused "the heading id" "the heading id is not T-005"
dv 'NR == 2 { sub(/2026-12-29/, "2026-12-28") } 1';          refused "the heading date" "the heading date is not 2026-12-29"
dv 'NR == 2 { sub(/\| PROJ-7 /, "| PROJ-8 ") } 1';           refused "the heading bug" "the heading bug is not PROJ-7"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by PROJ-9") } 1'; refused "a related ticket as the cause" "the heading cause is not one the record allows (PROJ-3)"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by PROJ-11") } 1'; refused "a ticket PROJ-7 caused, as the cause" "the heading cause is not one the record allows (PROJ-3)"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by unknown") } 1'; refused "unknown when a cause is linked" "the heading cause is not one the record allows (PROJ-3)"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by someone") } 1'; refused "not a key" "the heading cause is not a ticket key or unknown"
dv 'NR == 2 { sub(/^## /, "### ") } 1';                       refused "not a level-2 heading" "line 2 is not the entry heading"
dv 'NR == 2 { sub(/ \(caused by PROJ-3\)/, "") } 1';         refused "no cause part" 'line 2 is not "## T-005 | 2026-12-29 | PROJ-7 (caused by <key>)"'
dv 'NR == 5 { next } 1';                                     refused "a field missing" 'line 5 is not "Rule: <value>"'
dv 'NR == 4 { $0 = "Trap: again" } 1';                       refused "a field twice" 'line 4 is not "How to spot it: <value>"'
dv 'NR == 5 { r = $0; next } NR == 6 { print; print r; next } 1'; refused "fields out of order" 'line 5 is not "Rule: <value>"'
dv 'NR == 5 { $0 = "Rule:" } 1';                             refused "an empty field" '"Rule:" is empty'
dv 'NR == 5 { $0 = "Rule: " } 1';                            refused "an empty field after the space" '"Rule:" is empty'
dv 'NR == 3 { $0 = "Trap: " sprintf("%401s", "x") } 1';      refused "a field over 400 bytes" '"Trap:" is over 400 bytes'
dv 'NR == 5 { $0 = "Rule: <what the planner must do>" } 1';  refused "a template hint" '"Rule:" is a template hint'
dv 'NR == 3 { $0 = $0 " <!-- note" } 1';                     refused "a comment opener" '"Trap:" holds "<!--" or "-->"'
dv 'NR == 4 { $0 = $0 " -->" } 1';                           refused "a comment closer" '"How to spot it:" holds "<!--" or "-->"'
dv 'NR == 5 { $0 = "Rule: ## T-001" } 1';                    refused "a value starting with ##" '"Rule:" starts with "##"'
dv 'NR == 3 { $0 = $0 "\tx" } 1';                            refused "a tab" "line 3 has a byte outside printable ASCII"
dv 'NR == 3 { $0 = $0 " caf\303\251" } 1';                   refused "a UTF-8 byte in the entry" "line 3 has a byte outside printable ASCII"
dv 'NR == 6 { print; print "Note: one more line"; next } 1'; refused "another line in the block" "line 7 is not blank"
dv 'NR == 7 { next } 1';                                     refused "no blank line" "line 7 is not blank"
dv 'NR == 8 { $0 = "## Guard" } 1';                          refused "no guard test heading" 'line 8 is not "## Guard test"'
dv 'NR == 9 { $0 = "Where: tests/test_downloads.py" } 1';    refused "no Path line" 'line 9 is not "Path: <path>"'
dv '{ gsub(/tests\/test_downloads.py/, "tests/test_other.py") } NR == 6 { sub(/tests\/test_other.py/, "tests/test_downloads.py") } 1'
refused "Test not under Path" '"Test:" does not start with "<Path>::"'
for p in ../x.py /tmp/x.py plans/x.py prds/x.py .claude/x.py .asdlc/x.py .git/x.py CLAUDE.md AGENTS.md 'tests/a b.py' 'tests/$(x).py' -x.py tests//x.py; do
  P="$p" LC_ALL=C awk 'NR == 9 { $0 = "Path: " ENVIRON["P"] } NR == 6 { $0 = "Test: " ENVIRON["P"] "::test_x" } 1' "$TFX/draft-good.md" > "$DRAFT"
  refused "Path $p" '"Path:" is refused by the path rule'
done
# The paths below are made before a fresh gather: made after it, they change the tree.
mkdir -p "$TEST_TMP/real"; ln -s "$TEST_TMP/real" tests/link; ln -s "$TEST_TMP/real/f.py" tests/f.py; mkdir -p tests/dir.py
run "$KT" gather PROJ-7; REC="${OUT##*record }"
dv '{ gsub(/tests\/test_downloads.py/, "tests/link/test_x.py") } 1'; refused "a symlink on the Path" '"Path:" is refused by the path rule'
dv '{ gsub(/tests\/test_downloads.py/, "tests/f.py") } 1'; refused "a symlinked Path file" '"Path:" is refused by the path rule'
dv '{ gsub(/tests\/test_downloads.py/, "tests/dir.py") } 1'; refused "a directory at Path" '"Path:" is not a regular file'
dv '{ gsub(/tests\/test_downloads.py/, "tests/test_new.py") } 1'; accepted "a Path that does not exist yet"
dv 'NR == 10 { $0 = "def x():" } 1';                         refused "no fence" "line 10 does not open a code fence"
dv 'NR == 10 { $0 = "```python bad" } 1';                    refused "a fence with two words" "line 10 does not open a code fence"
dv '$0 == "```" { next } 1';                                 refused "the fence not closed" "the guard test fence is not closed"
dv 'NR > 10 && NR < 14 { next } 1';                          refused "an empty guard test" "the guard test is empty"
dv 'NR == 11 { for (i = 0; i < 201; i++) print "    pass"; next } NR < 14 && NR > 11 { next } 1'
refused "201 lines" "the guard test has more than 200 lines"
dv '1; END { print ""; print "trailing text" }';             refused "text after the fence" "is after the guard test fence"
dv 'NR == 12 { $0 = $0 "\033[31m" } 1';                      refused "an escape byte in the guard test" "line 12 (the guard test) has a control character"
dv '{ printf "%s\r\n", $0 }';                                refused "CRLF line ends" "line 1 is not"
printf 'x\000y\n' >> "$DRAFT";                               refused "a NUL byte" "draft: a NUL byte"
rm "$DRAFT";                                                 refused "no draft" "draft: no draft"
mkdir "$DRAFT";                                              refused "a directory as the draft" "draft: no draft"
rmdir "$DRAFT"; ln -s "$TFX/draft-good.md" "$DRAFT";         refused "a symlinked draft" "draft: no draft"
rm "$DRAFT"; awk 'BEGIN { for (i = 0; i < 70000; i++) printf "x" }' > "$DRAFT"; refused "over 64 KiB" "draft: over 64 KiB"
dv '1; END { print "" }';                                    accepted "a trailing blank line"
dv 'NR == 10 { $0 = "~~~" } $0 == "```" { $0 = "~~~" } 1';   accepted "a ~~~ fence"
dv 'NR == 10 { $0 = "```" } 1';                              accepted "a fence with no language"

t "prepare: many problems are listed, at most 20 lines"
gathered
printf 'nothing like a draft\n' > "$DRAFT"
run "$KT" prepare PROJ-7 "$REC"
assert_eq "$CODE" "2" "exit"
n="$(printf '%s\n' "$ERR" | grep -c '^draft: ')"
[ "$n" -ge 8 ] && [ "$n" -le 20 ] && ok || nok "problem lines: $n"

t "a hostile-bytes draft: accepted when well-formed; nothing of it is printed; nothing runs"
gathered
{ printf '<!-- asdlc trap draft v1 | bug PROJ-7 | id T-005 -->\n## T-005 | 2026-12-29 | PROJ-7 (caused by PROJ-3)\n'
  printf '%s\n' 'Trap: $(touch pwned1) `touch pwned2` %s %n \ "quoted" '"'single'"' ;|& <b> > < ${IFS}'
  printf '%s\n' 'How to spot it: $((1+1)) [[ -x ]] *?[a] ~root !! #comment'
  printf '%s\n' 'Rule: %%s \\n \x41 $HOME'
  printf '%s\n' 'Test: tests/test_downloads.py::test_x $(touch pwned3)'
  printf '\n## Guard test\nPath: tests/test_downloads.py\n```python\n'
  printf 'def test_x():  # caf\303\251 \377\376 \342\200\256 $(touch pwned4) `touch pwned5`\n'
  printf '\tassert "%%s" != "\\x1b"\n```\n'; } > "$DRAFT"
accepted "hostile bytes"
no_text "hostile, accepted"
for i in 1 2 3 4 5; do [ ! -e "pwned$i" ] && ok || nok "pwned$i was created"; done
LC_ALL=C awk 'NR == 3 { $0 = $0 " \033]0;title\007 $(touch pwned6)" } 1' "$DRAFT" > "$SB/h" && mv "$SB/h" "$DRAFT"
refused "hostile bytes with an escape sequence in a field" "line 3 has a byte outside printable ASCII"
[ ! -e pwned6 ] && ok || nok "pwned6 was created"

# ---- the library pieces trap-write builds on --------------------------------------------------------------
t "learn_hash, learn_record_read and learn_record_write: shapes, symlinks and atomic writes"
sandbox
assert_eq "$(learn_hash "$SB/none")" "missing" "nothing there"
printf 'abc' > "$SB/f"; assert_eq "$(learn_hash "$SB/f")" "sha256:$(sha "$SB/f")" "a file"
mkdir "$SB/d"; learn_hash "$SB/d" >/dev/null && nok "a directory hashed" || ok
ln -s "$SB/f" "$SB/l"; assert_eq "$(learn_hash "$SB/l"; echo "rc=$?")" "rc=1" "a symlink: nothing printed, status 1"
H="sha256:$(printf '%064d' 1)"
learn_record_write "$SB/r" PROJ-7 T-005 2026-12-29 PROJ-3,PROJ-12 docs/a.md missing docs/t.md "$H" "$H" && ok || nok "write"
learn_record_read "$SB/r" && ok || nok "read back"
assert_eq "$LR_BUG $LR_ID $LR_DATE $LR_CAUSES $LR_ACCESS_PATH $LR_ACCESS_HASH $LR_TRAPS_PATH $LR_TRAPS_HASH $LR_TREE" \
  "PROJ-7 T-005 2026-12-29 PROJ-3,PROJ-12 docs/a.md missing docs/t.md $H $H" "the values"
assert_eq "$(ls -a "$SB" | grep -c '^\.record\.')" "0" "no temp file left"
for args in "proj-7 T-005 2026-12-29 unknown" "PROJ-7 T-05 2026-12-29 unknown" "PROJ-7 T-005 2026-1-29 unknown" \
            "PROJ-7 T-005 2026-12-29 PROJ-3," "PROJ-7 T-005 2026-12-29 Unknown"; do
  set -- $args
  learn_record_write "$SB/r2" "$1" "$2" "$3" "$4" docs/a.md missing docs/t.md "$H" "$H" && nok "written: $args" || ok
done
learn_record_write "$SB/r2" PROJ-7 T-005 2026-12-29 unknown "../a.md" missing docs/t.md "$H" "$H" && nok "a ../ path written" || ok
learn_record_write "$SB/r2" PROJ-7 T-005 2026-12-29 unknown "a b.md" missing docs/t.md "$H" "$H" && nok "a path with a space written" || ok
[ ! -e "$SB/r2" ] && ok || nok "a refused record was written"
ln -s "$SB/f" "$SB/rl"
learn_record_write "$SB/rl" PROJ-7 T-005 2026-12-29 unknown docs/a.md missing docs/t.md "$H" "$H" && nok "written through a symlink" || ok
assert_eq "$(cat "$SB/f")" "abc" "the symlink's target is untouched"
bad_rec() {  # <what> <awk program over the good record>
  LC_ALL=C awk "$2" "$SB/r" > "$SB/rb"
  learn_record_read "$SB/rb" && nok "read: $1" || ok
}
bad_rec "a ninth line" '1; END { print "extra x" }'
bad_rec "a partial last line" '1; END { printf "x" }'
bad_rec "a line missing" 'NR != 5'
bad_rec "lines swapped" 'NR == 3 { s = $0; next } NR == 4 { print; print s; next } 1'
bad_rec "another head" 'NR == 1 { $0 = "asdlc trap record v2" } 1'
bad_rec "a CR" '{ printf "%s\r\n", $0 }'
bad_rec "a cause with a space" 'NR == 5 { $0 = "causes PROJ-3, PROJ-4" } 1'
bad_rec "a path with a space" 'NR == 6 { $0 = "access-rules docs/a.md x missing" } 1'
ln -s "$SB/r" "$SB/rs"; learn_record_read "$SB/rs" && nok "read through a symlink" || ok

t "learn_draft_check: an id that is no longer the next one is refused (the second fence behind learn_since_gather)"
sandbox; mkdir docs; cp "$TFX/docs/known-traps.md" docs/
H="sha256:$(printf '%064d' 1)"
learn_record_write "$SB/rec" PROJ-7 T-005 2026-12-29 PROJ-3 docs/access-rules.md missing docs/known-traps.md "$H" "$H" && ok || nok "record"
cp "$TFX/draft-good.md" "$SB/d"
rc=0; out="$(learn_draft_check "$SB/d" "$SB/rec" "$SB")" || rc=$?
assert_eq "$rc/$out" "0/" "T-005 is the next id: clean"
printf '\n## T-005 | 2026-12-28 | PROJ-8 (caused by unknown)\n' >> docs/known-traps.md
rc=0; out="$(learn_draft_check "$SB/d" "$SB/rec" "$SB")" || rc=$?
assert_eq "$rc/$out" "1/draft: T-005 is not the next id now (T-006)" "a T-005 added since: not the next id now"

t "learn_trap_insert_point: where the block goes; nothing for a missing or linked file"
assert_eq "$(learn_trap_insert_point "$TFX/docs/known-traps.md")" "$(m="$(grep -n 'Entries start below this line' "$TFX/docs/known-traps.md" | cut -d: -f1)"; echo "$((m + 1)) 0 1")" "after the marker and its blank line"
printf '# Known traps\n' > "$SB/t.md"; assert_eq "$(learn_trap_insert_point "$SB/t.md")" "1 1 0" "no marker, no entry: at the end, a blank before"
: > "$SB/e.md"; assert_eq "$(learn_trap_insert_point "$SB/e.md")" "0 0 0" "an empty file"
ln -s "$SB/t.md" "$SB/l.md"
assert_eq "$(learn_trap_insert_point "$SB/l.md"; echo "rc=$?")" "rc=1" "a symlink: nothing, status 1"
assert_eq "$(learn_trap_insert_point "$SB/none.md"; echo "rc=$?")" "rc=1" "missing: nothing, status 1"

t "learn_guard_path_ok: the path rule without the .md ending"
sandbox; mkdir tests
learn_guard_path_ok tests/test_x.py "$SB" && ok || nok "a test file"
learn_guard_path_ok tests/a.md "$SB" && ok || nok "a .md file too"
for p in ../x.py plans/x.py .claude/x.py .github/x.py CLAUDE.md "a b.py" tests/; do
  learn_guard_path_ok "$p" "$SB" && nok "accepted '$p'" || ok
done
learn_path_ok tests/test_x.py "$SB" && nok "learn_path_ok still wants .md" || ok

t "learn_tree_fingerprint: stable, and plans/ and prds/ never count"
base_repo
a="$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")"
[[ $a =~ ^sha256:[0-9a-f]{64}$ ]] && ok || nok "shape: $a"
assert_eq "$(cd "$SB/docs" && learn_tree_fingerprint docs/access-rules.md docs/known-traps.md)" "$a" "the root defaults to the top level"
mkdir -p prds; printf 'x\n' > plans/new.md; printf 'x\n' > prds/new.md
assert_eq "$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")" "$a" "plans/ and prds/ changes"
printf 'x' > "$SB/odd\"name"; b="$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")"
[ "$b" != "$a" ] && ok || nok "a file whose name starts with a quote counts"
printf 'y' > "$SB/odd\"name"
[ "$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")" != "$b" ] && ok || nok "and its content"
ln -s /nowhere "$SB/.claude/dangling"
[ "$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")" != "$b" ] && ok || nok "a dangling link in .claude/"
learn_tree_fingerprint a.md b.md "$TEST_TMP/nogit-$$" >/dev/null 2>&1 && nok "a missing root" || ok

finish
