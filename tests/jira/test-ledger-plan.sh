#!/usr/bin/env bash
# The plan events of the run ledger (1.28.0, Task B): impact_scan (impact-scan.sh), plan_stamp, plan_status and
# plan_log (plan-state.sh), and plan_status to=approved from run-state.sh next-slice. Offline. helpers.sh turns the
# ledger off; this file turns it on (and off again for the golden runs). Every event is read with jq, `at` and
# `plugin` masked. Golden: each instrumented command prints the same stdout and stderr, exits the same and leaves
# the same plans/ tree with ASDLC_LEDGER=0 and =1.
. "$(dirname "$0")/helpers.sh"
export ASDLC_TEST_FIXTURE_CHECK=1
export ASDLC_IMPACT_NOW="2000-01-01T00:00:00Z"
command -v jq >/dev/null 2>&1 || { echo "test-ledger-plan.sh: jq is required"; exit 2; }
PS="$SHARED/plan-state.sh"; PA="$SHARED/plan-approve.sh"; SCAN="$SHARED/impact-scan.sh"; RS="$S/run-state.sh"
. "$SHARED/ledger-lib.sh"
unset ASDLC_LEDGER ASDLC_LEDGER_NESTED
URL="https://bitbucket.org/acme/widgets/pull-requests/7"

# <KEY> [slices rows]: a complete plan that validates: 2 tasks, 1 answered question, 4 critic rows (blocker with a
# response, Should-Fix, **note**, and a severity nobody defined), and the given slice rows (none: no section).
mkplan() {
  local k="$1" rows="${2-}"
  {
    printf '# %s: plan\n\n## Goal\nDo the thing.\n\n## Context used\n- Ticket sections: all\n\n' "$k"
    printf '## What else uses this\n| Usage | What it does | Verdict | Why |\n|---|---|---|---|\n| a.py:1 | reads it | fine | read only |\n\n'
    printf '## Must still work\n- As a user, when I log in, I still can.\n\n## Changes\n'
    printf '### Task 1: step 1\n- Goal: do step 1\n\n### Task 2: step 2\n- Goal: do step 2\n\n'
    if [ -n "$rows" ]; then printf '## PR slices\n| Slice | Tasks | Why separate |\n|---|---|---|\n%s\n\n' "$rows"; fi
    printf '## Tests\n- a test\n\n## Risk\nLow.\n\n## Open questions\n- [x] Which format? -> Answer: CSV\n\n## Critic notes\n'
    printf '| # | Severity | Finding | Evidence | Planner response |\n|---|---|---|---|---|\n'
    printf '| 1 | blocker | CANARYCRIT one | a.py:1 | addressed in Changes |\n| 2 | Should-Fix | two | a.py:2 | addressed |\n'
    printf '| 3 | **note** | three | a.py:3 | n/a |\n| 4 | whatever | four | a.py:4 | n/a |\n'
  } > "plans/$k.plan.md"
}
ROWS2='| 1 | 1 | first |
| 2 | 2 | second |'
LEDGER_DIR() { ( cd "$SB" && dirname "$(asdlc_ledger_path)" ); }
ledger() { local f; f="$(cd "$SB" && asdlc_ledger_path 2>/dev/null)" || return 0; [ -f "$f" ] && jq -c 'del(.at, .plugin)' "$f" || true; }
nlines() { ledger | wc -l | tr -d ' '; }
fresh() { rm -rf "$ASDLC_LEDGER_HOME"; }
sha16() { local h; h="$("$PS" get "$1" plan_hash)"; h="${h#*sha256:}"; printf '%s' "${h:0:16}"; }

# ---- the fixture flow -----------------------------------------------------------------------------
t "flow: impact-scan, stamp, approve, executing, three logs, done write exactly the expected events"
sandbox; mkdir -p plans/PROJ-1 src; printf 'alpha\n' > plans/PROJ-1/terms.txt; echo alpha > src/a.py
printf 'CANARYCTX\n' > plans/PROJ-1/context.md
fresh; export ASDLC_LEDGER=1
run "$SCAN" PROJ-1; assert_eq "$CODE" "0" "impact-scan exit"
mkplan PROJ-1
run "$PS" stamp plans/PROJ-1.plan.md; assert_eq "$CODE" "0" "stamp exit"
SH1="$(sha16 plans/PROJ-1.plan.md)"
run "$PA" PROJ-1; assert_eq "$CODE" "0" "plan-approve exit"
assert_eq "$(nlines)" "2" "approve writes no event"
AP="$(sha16 plans/PROJ-1.plan.md)"
run "$PS" set plans/PROJ-1.plan.md status executing; assert_eq "$CODE" "0" "set executing"
"$PS" log plans/PROJ-1.plan.md 1 EXECUTOR DONE "CANARYNOTE did it" >/dev/null
"$PS" log plans/PROJ-1.plan.md 1 REVIEW CHANGES_REQUESTED "CANARYNOTE fix it" >/dev/null
"$PS" log plans/PROJ-1.plan.md 1 TEST PASS "CANARYNOTE fine" >/dev/null
run "$PS" set plans/PROJ-1.plan.md status done; assert_eq "$CODE" "0" "set done"
EXP="$(jq -nc --arg s1 "$SH1" --arg ap "$AP" '
  {v:1,ev:"impact_scan",id:"PROJ-1",pass:1,terms:1},
  {v:1,ev:"plan_stamp",id:"PROJ-1",sha:$s1,tasks:2,open_questions:1,critic_blocker:1,critic_should_fix:1,critic_note:1,critic_other:1,slices:0},
  {v:1,ev:"plan_status",id:"PROJ-1",from:"approved",to:"executing",sha:$ap},
  {v:1,ev:"plan_log",id:"PROJ-1",task:1,role:"executor",verdict:"done"},
  {v:1,ev:"plan_log",id:"PROJ-1",task:1,role:"review",verdict:"changes_requested"},
  {v:1,ev:"plan_log",id:"PROJ-1",task:1,role:"test",verdict:"pass"},
  {v:1,ev:"plan_status",id:"PROJ-1",from:"executing",to:"done",sha:$ap}')"
assert_eq "$(ledger)" "$EXP" "the events, in order, with their values"
assert_eq "$(ledger | grep -c '"ev":"plan_log"')" "3" "one plan_log line per log call"
[[ $SH1 =~ ^[0-9a-f]{16}$ ]] && ok || nok "stamp sha is 16 hex: $SH1"
[ "$SH1" != "$AP" ] && ok || nok "the stamp hash and the approval hash differ"
assert_eq "$("$PS" get plans/PROJ-1.plan.md status)" "done" "the plan itself moved on"

t "the role of a log call is the word the caller used, lower-cased (EXECUTOR, REVIEW, TEST)"
assert_eq "$(ledger | jq -r 'select(.ev=="plan_log") | .role' | tr '\n' ' ')" "executor review test " "roles"

t "no free text: a canary in context.md, a verdict note, a critic row and a PRD basename never reaches the ledger"
cp "$SB/plans/PROJ-1.plan.md" "$SB/keep.md"
mkplan prd-canary; run "$PS" stamp plans/prd-canary.plan.md; assert_eq "$CODE" "0" "stamp of a PRD-named plan"
LD="$(LEDGER_DIR)"
assert_eq "$(grep -rl 'CANARY\|canary' "$LD" 2>/dev/null | wc -l | tr -d ' ')" "0" "no canary under the ledger root"
PIDV="$(ledger | jq -r 'select(.ev=="plan_stamp") | .id' | tail -n1)"
[[ $PIDV =~ ^p-[0-9a-f]{12}$ ]] && ok || nok "a non-key id is stored hashed: $PIDV"
assert_eq "$(grep -rl 'prd' "$LD" 2>/dev/null | wc -l | tr -d ' ')" "0" "the basename is nowhere"

t "reset-executing writes plan_status executing -> approved with the stored hash"
fresh; mkplan PROJ-2; "$PS" stamp plans/PROJ-2.plan.md >/dev/null; "$PA" PROJ-2 >/dev/null 2>&1
"$PS" set plans/PROJ-2.plan.md status executing >/dev/null
run "$PS" reset-executing plans/PROJ-2.plan.md; assert_eq "$CODE" "0" "reset exit"
A2="$(sha16 plans/PROJ-2.plan.md)"
assert_eq "$(ledger | tail -n1)" "$(jq -nc --arg a "$A2" '{v:1,ev:"plan_status",id:"PROJ-2",from:"executing",to:"approved",sha:$a}')" "reset event"
assert_eq "$(nlines)" "3" "stamp, executing, reset: three lines"

t "run-state.sh reset-executing resets through plan-state.sh: one executing -> approved event"
fresh; "$PS" set plans/PROJ-2.plan.md status executing >/dev/null
run "$RS" reset-executing; assert_eq "$CODE" "0" "run-state reset exit"
assert_eq "$(ledger | jq -r 'select(.to=="approved") | .from')" "executing" "from"
assert_eq "$(ledger | jq -r 'select(.to=="approved") | .ev' | wc -l | tr -d ' ')" "1" "exactly one"

t "a stub park (set status skip on a stub) writes plan_status from needs-info to skip, no sha; the stub body stays out"
fresh; "$PS" stub plans/PROJ-3.plan.md needs-info "CANARYSTUB reason words" >/dev/null
assert_eq "$(nlines)" "0" "stub writes no event"
run "$PS" set plans/PROJ-3.plan.md status skip; assert_eq "$CODE" "0" "park exit"
assert_eq "$(ledger)" '{"v":1,"ev":"plan_status","id":"PROJ-3","from":"needs-info","to":"skip"}' "park event"

t "stamp counts: slice rows, and a plan with no critic section rows or open questions"
fresh; mkplan PROJ-4 "$ROWS2"; run "$PS" stamp plans/PROJ-4.plan.md; assert_eq "$CODE" "0" "stamp"
assert_eq "$(ledger | jq -r '.slices, .tasks' | tr '\n' ' ')" "2 2 " "two slice rows, two tasks"
printf '# PROJ-5: bare\n\n## Changes\n### Task 1: a\n### Task 2: b\n### Task 3: c\n' > plans/PROJ-5.plan.md
fresh; run "$PS" stamp plans/PROJ-5.plan.md; assert_eq "$CODE" "0" "stamp of a bare body"
assert_eq "$(ledger | jq -c 'del(.sha)')" '{"v":1,"ev":"plan_stamp","id":"PROJ-5","tasks":3,"open_questions":0,"critic_blocker":0,"critic_should_fix":0,"critic_note":0,"critic_other":0,"slices":0}' "bare counts"

t "impact-scan: a second pass and --reset"
sandbox; mkdir -p plans/PROJ-1 src; printf 'alpha\nbeta\n' > plans/PROJ-1/terms.txt; echo "alpha beta" > src/a.py
fresh; "$SCAN" PROJ-1 >/dev/null; "$SCAN" PROJ-1 >/dev/null; "$SCAN" PROJ-1 >/dev/null 2>&1; "$SCAN" PROJ-1 --reset >/dev/null
assert_eq "$(ledger | jq -r '"\(.pass)/\(.terms)"' | tr '\n' ' ')" "1/2 2/2 1/2 " "pass 3 is refused and writes nothing; --reset starts again"

t "next-slice writes plan_status waiting -> approved with the stored hash"
sandbox; echo base > README; git add README; git commit -qm base
git init -q --bare "$SB/origin.git"; git remote add origin "$SB/origin.git"; git push -q -u origin main
mkdir -p plans; use_fixtures basic
PRD="$SB/fx/bb/repositories/acme/widgets/pullrequests"; mkdir -p "$PRD"
waiting_plan() {
  mkplan "$1" "$ROWS2"; "$PS" stamp "plans/$1.plan.md" >/dev/null; approve_plan "plans/$1.plan.md"
  "$RS" start-branch "plans/$1.plan.md" "Add the thing" >/dev/null 2>&1
  "$PS" set "plans/$1.plan.md" pr "$URL" >/dev/null
  "$PS" set "plans/$1.plan.md" status executing >/dev/null; "$PS" set "plans/$1.plan.md" status waiting >/dev/null
  git checkout -q main
}
waiting_plan PROJ-6
B6="$("$PS" get plans/PROJ-6.plan.md branch)"
jq -nc --arg b "$B6" '{id:7,state:"MERGED",source:{branch:{name:$b}}}' > "$PRD/7.json"
fresh; run "$RS" next-slice plans/PROJ-6.plan.md; assert_eq "$CODE" "0" "next-slice exit"
A6="$(sha16 plans/PROJ-6.plan.md)"
assert_eq "$(ledger)" "$(jq -nc --arg a "$A6" '{v:1,ev:"plan_status",id:"PROJ-6",from:"waiting",to:"approved",sha:$a}')" "event"
fresh; run "$RS" next-slice plans/PROJ-6.plan.md; assert_eq "$CODE" "2" "a refused next-slice (not waiting)"
assert_eq "$(nlines)" "0" "writes nothing"

t "off: with ASDLC_LEDGER=0 nothing is written by any of them"
sandbox; mkdir -p plans/PROJ-1; printf 'alpha\n' > plans/PROJ-1/terms.txt; mkplan PROJ-1
fresh; export ASDLC_LEDGER=0
"$SCAN" PROJ-1 >/dev/null; "$PS" stamp plans/PROJ-1.plan.md >/dev/null; "$PA" PROJ-1 >/dev/null 2>&1
"$PS" set plans/PROJ-1.plan.md status executing >/dev/null; "$PS" log plans/PROJ-1.plan.md 1 TEST PASS x >/dev/null
assert_eq "$([ -e "$ASDLC_LEDGER_HOME" ] && echo yes || echo no)" "no" "no ledger directory"
unset ASDLC_LEDGER

# ---- golden: the same stdout, stderr, exit code and plans/ tree, ledger off and on ----------------------
tree_of() { { find plans -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do printf '== %s\n' "$f"; sed 's/^updated: .*/updated: X/' "$f"; done; } ; }
# gold <label> <setup function> <expected events with the ledger on> <command...>
gold() {
  local label="$1" setup="$2" want="$3" m r0="" r1="" n=0; shift 3
  for m in 0 1; do
    "$setup"; fresh; export ASDLC_LEDGER="$m"
    run "$@"
    local r="exit=$CODE
out=$OUT
err=$ERR
$(tree_of)"
    if [ "$m" = 0 ]; then r0="$r"; else r1="$r"; n="$(nlines)"; fi
  done
  unset ASDLC_LEDGER
  if [ "$r0" = "$r1" ]; then ok; else nok "$label: output, exit code or plans/ differ between ASDLC_LEDGER=0 and =1"; fi
  assert_eq "$n" "$want" "$label: events written with the ledger on"
}
s_plain() { sandbox; mkdir -p plans; mkplan G; }
s_stamped() { s_plain; "$PS" stamp plans/G.plan.md >/dev/null; }
s_approved() { s_stamped; approve_plan plans/G.plan.md; }
s_exec() { s_approved; "$PS" set plans/G.plan.md status executing >/dev/null; }
s_scan() { sandbox; mkdir -p plans/G src; printf 'alpha\n' > plans/G/terms.txt; echo alpha > src/a.py; }
s_stub() { sandbox; mkdir -p plans; "$PS" stub plans/G.plan.md blocked "waiting on another" >/dev/null; }
s_slice() {
  sandbox; echo base > README; git add README; git commit -qm base
  git init -q --bare "$SB/origin.git"; git remote add origin "$SB/origin.git"; git push -q -u origin main
  mkdir -p plans; use_fixtures basic
  PRD="$SB/fx/bb/repositories/acme/widgets/pullrequests"; mkdir -p "$PRD"
  waiting_plan G
  jq -nc --arg b "$("$PS" get plans/G.plan.md branch)" '{id:7,state:"MERGED",source:{branch:{name:$b}}}' > "$PRD/7.json"
}

t "golden: stamp (ok, no argument, bad ticket, a stub)"
gold "stamp ok" s_plain 1 "$PS" stamp plans/G.plan.md
gold "stamp no plan" s_plain 0 "$PS" stamp
gold "stamp bad ticket" s_plain 0 "$PS" stamp plans/G.plan.md 'bad ticket'
gold "stamp over a stub" s_stub 0 "$PS" stamp plans/G.plan.md
t "golden: set (executing, done refused, approved refused, unknown field, stub park, stub other)"
gold "set executing" s_approved 1 "$PS" set plans/G.plan.md status executing
gold "set executing refused" s_stamped 0 "$PS" set plans/G.plan.md status executing
gold "set approved refused" s_stamped 0 "$PS" set plans/G.plan.md status approved
gold "set unknown field" s_stamped 0 "$PS" set plans/G.plan.md colour red
gold "set branch" s_approved 0 "$PS" set plans/G.plan.md branch feature/x
gold "set done" s_exec 1 "$PS" set plans/G.plan.md status done
gold "stub park" s_stub 1 "$PS" set plans/G.plan.md status skip
gold "stub other" s_stub 0 "$PS" set plans/G.plan.md status done
t "golden: log (ok, bad role, bad task, multi-line note)"
gold "log ok" s_exec 1 "$PS" log plans/G.plan.md 1 TEST FAIL "a note"
gold "log bad role" s_exec 0 "$PS" log plans/G.plan.md 1 TESTER PASS x
gold "log bad task" s_exec 0 "$PS" log plans/G.plan.md 9 TEST PASS x
gold "log usage" s_exec 0 "$PS" log plans/G.plan.md 1
t "golden: reset-executing (ok, refused)"
gold "reset ok" s_exec 1 "$PS" reset-executing plans/G.plan.md
gold "reset refused" s_approved 0 "$PS" reset-executing plans/G.plan.md
t "golden: impact-scan (ok, no argument, bad id, no terms)"
gold "scan ok" s_scan 1 "$SCAN" G
gold "scan usage" s_scan 0 "$SCAN"
gold "scan bad id" s_scan 0 "$SCAN" 'a b'
gold "scan no terms" s_plain 0 "$SCAN" G
t "golden: run-state next-slice (ok, not waiting)"
gold "next-slice ok" s_slice 1 "$RS" next-slice plans/G.plan.md
gold "next-slice refused" s_exec 0 "$RS" next-slice plans/G.plan.md

t "plan-approve.sh output and exit are unchanged by the ledger, and it writes nothing"
gold "approve ok" s_stamped 0 "$PA" G
gold "approve refused" s_plain 0 "$PA" G

t "the ledger is never loaded by plan-approve.sh"
assert_eq "$(grep -c 'ledger' "$SHARED/plan-approve.sh" | tr -d ' ')" "0" "no mention"

finish
