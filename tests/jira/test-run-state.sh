#!/usr/bin/env bash
# run-state.sh: run registration, crash recovery across plans, feature-branch create/resume in the plan's worktree.
. "$(dirname "$0")/helpers.sh"
RS="$S/run-state.sh"; PS="$SHARED/plan-state.sh"

# A sandbox repo with one commit on main, pushed to a local bare "origin".
git_sandbox() {
  sandbox "$@"
  echo base > README; git add README; git commit -qm base
  git init -q --bare "$SB/origin.git"; git remote add origin "$SB/origin.git"; git push -q -u origin main
  mkdir -p plans
}
human_status() { sed "1,/^-->/s/^status: .*/status: $2/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
plan() {  # <ID> [status]: a stamped plan, approved (approve_plan, helpers.sh), then set to status (default approved)
  printf '# %s: plan\n\n## Changes\n### Task 1\nDo it.\n' "$1" > "plans/$1.plan.md"
  "$PS" stamp "plans/$1.plan.md" >/dev/null; approve_plan "plans/$1.plan.md" "${2:-approved}"
}
branch_now() { git symbolic-ref --short -q HEAD; }
first() { printf '%s\n' "$1" | sed -n 1p; }   # start-branch's line 1, the branch

# ---- lock ----------------------------------------------------------------------------------------
# Every call runs as one synthetic session (this test shell): the real session's CLAUDE_PID and id leak
# into a developer's shell and must never count. test-run-claims.sh covers several sessions.
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="rs000000-test-session"
unset ASDLC_SESSION_COMM

t "lock prints this session's run id and registers it; status lists it"
git_sandbox
run "$RS" lock; assert_eq "$CODE" "0" "exit"; ID="$OUT"
assert_contains "$ID" "rs000000@" "run id"
assert_file "plans/.runs/$CLAUDE_CODE_SESSION_ID/owner"
run "$RS" status; assert_eq "$CODE" "0" "status exit"
assert_contains "$OUT" "run $ID live (this session)"
run "$RS" lock; assert_eq "$CODE/$OUT" "0/$ID" "a second lock by the same session is a no-op"

t "unlock only releases this session's run"
run "$RS" unlock "someone-else"; assert_eq "$CODE" "2" "wrong id"
assert_contains "$ERR" "refusing"; [ -f "plans/.runs/$CLAUDE_CODE_SESSION_ID/owner" ] && ok || nok "registration removed by the wrong id"
run "$RS" unlock "$ID"; assert_eq "$CODE/$OUT" "0/unlocked (run $ID)"
[ ! -e "plans/.runs/$CLAUDE_CODE_SESSION_ID" ] && ok || nok "registration still there"
run "$RS" unlock "$ID"; assert_eq "$CODE/$OUT" "0/not locked" "idempotent"
run "$RS" status; assert_eq "$CODE/$OUT" "0/no run registered, no plan claimed"

t "force-unlock clears a legacy lock, including one with no owner record"
rm -rf plans/.jira-run.lock; mkdir plans/.jira-run.lock     # what the older version left behind
run "$RS" status; assert_eq "$CODE" "17" "status exit"; assert_contains "$OUT" "no owner record"
run "$RS" lock; assert_eq "$CODE" "17" "lock refused"
run "$RS" force-unlock; assert_eq "$CODE" "0" "force-unlock"; [ ! -e plans/.jira-run.lock ] && ok || nok "legacy lock kept"

# ---- reset-executing across plans ----------------------------------------------------------

t "reset-executing: plans that only logged progress reset; a changed plan is refused"
git_sandbox
plan PROJ-1; "$PS" set plans/PROJ-1.plan.md status executing >/dev/null
printf -- '- Task 1: DONE — a.py\n' >> plans/PROJ-1.plan.md          # progress, below the line
plan PROJ-2; "$PS" set plans/PROJ-2.plan.md status executing >/dev/null
sed 's/^Do it\.$/Do something else./' plans/PROJ-2.plan.md > t && mv t plans/PROJ-2.plan.md   # approved part
plan PROJ-3 pending
run "$RS" reset-executing
assert_eq "$CODE" "11" "exit (one refused)"
assert_contains "$OUT" "reset PROJ-1: executing -> approved"
assert_contains "$OUT" "PROJ-2: its approved part changed"
assert_eq "$("$PS" check plans/PROJ-1.plan.md)" "RUNNABLE" "PROJ-1"
assert_eq "$("$PS" get plans/PROJ-2.plan.md status)" "executing" "PROJ-2 untouched"
assert_eq "$("$PS" get plans/PROJ-3.plan.md status)" "pending" "PROJ-3 untouched"
human_status plans/PROJ-2.plan.md failed
run "$RS" reset-executing; assert_eq "$CODE/$OUT" "0/no plan is executing" "nothing left"

t "list shows each plan's id, state, branch and pr"
"$PS" set plans/PROJ-1.plan.md branch feature/PROJ-1-x >/dev/null
run "$RS" list
assert_contains "$OUT" "PROJ-1"; assert_contains "$OUT" "RUNNABLE"; assert_contains "$OUT" "feature/PROJ-1-x"
assert_contains "$OUT" "PROJ-3"; assert_contains "$OUT" "PENDING"

# ---- start-branch ------------------------------------------------------------------------

t "start-branch: a new plan gets feature/<KEY>-<slug> off an up-to-date target branch, in its worktree"
git_sandbox
git clone -q "$SB/origin.git" "$SB/other" && (cd "$SB/other" && git checkout -q main && echo up > upstream.txt \
  && git add upstream.txt && git commit -qm upstream && git push -q origin main)
plan PROJ-1
run "$RS" start-branch plans/PROJ-1.plan.md "Fix the Badge: guests/see 'Visitor'!"
assert_eq "$CODE" "0" "exit"; assert_eq "$(first "$OUT")" "feature/PROJ-1-fix-the-badge-guests-see-visitor" "branch"
assert_eq "$(printf '%s\n' "$OUT" | sed -n 2p)" "WORKTREE $SB/.worktrees/PROJ-1" "worktree line"
assert_eq "$(git -C .worktrees/PROJ-1 symbolic-ref --short HEAD)" "feature/PROJ-1-fix-the-badge-guests-see-visitor" "checked out in the worktree"
assert_eq "$(branch_now)" "main" "the main checkout stays on main"
[ -f .worktrees/PROJ-1/upstream.txt ] && ok || nok "the branch was not cut from the fetched target"
[ ! -f upstream.txt ] && ok || nok "the main checkout was fast-forwarded"
assert_eq "$("$PS" get plans/PROJ-1.plan.md branch)" "feature/PROJ-1-fix-the-badge-guests-see-visitor" "recorded in the plan"
assert_eq "$("$PS" check plans/PROJ-1.plan.md)" "RUNNABLE" "still runnable"

t "start-branch: slug is [a-z0-9-] only, at most 40 chars; empty summary -> work"
plan PROJ-2
run "$RS" start-branch plans/PROJ-2.plan.md "$(printf 'a%.0s' $(seq 1 60)) --upload-pack=x ../../etc"
slug="$(first "$OUT")"; slug="${slug#feature/PROJ-2-}"
assert_eq "$CODE" "0" "exit"; [ "${#slug}" -le 40 ] && ok || nok "slug too long: $slug"
case "$slug" in *[!a-z0-9-]*) nok "slug has other chars: $slug" ;; *) ok ;; esac
plan PROJ-3
run "$RS" start-branch plans/PROJ-3.plan.md ""; assert_eq "$(first "$OUT")" "feature/PROJ-3-work"

t "start-branch: resumes the branch this plan recorded in its worktree, even with its uncommitted work"
plan PROJ-4
B="$("$RS" start-branch plans/PROJ-4.plan.md "resume me" 2>/dev/null | head -n1)"
echo "half done" >> .worktrees/PROJ-4/README           # the crashed run's partial work
run "$RS" start-branch plans/PROJ-4.plan.md "resume me"
assert_eq "$CODE/$(first "$OUT")" "0/$B" "resume in its worktree"; assert_contains "$ERR" "resuming"
assert_eq "$(git -C .worktrees/PROJ-4 diff --name-only)" "README" "the work is kept"
git -C .worktrees/PROJ-4 checkout -q -- README

t "start-branch: uncommitted changes in the main checkout no longer stop a plan; in its worktree on another branch they do (12)"
echo dirty >> README
plan PROJ-5
run "$RS" start-branch plans/PROJ-5.plan.md "new"; assert_eq "$CODE" "0" "new plan, dirty main checkout"
assert_eq "$(branch_now)" "main" "stayed on main"; assert_eq "$(git diff --name-only)" "README" "the main checkout's change kept"
git checkout -q -- README
git -C .worktrees/PROJ-4 checkout -q -b other-work; echo dirty >> .worktrees/PROJ-4/README
run "$RS" start-branch plans/PROJ-4.plan.md "resume me"; assert_eq "$CODE" "12" "dirty worktree on another branch"
assert_contains "$ERR" "uncommitted changes on 'other-work'"
git -C .worktrees/PROJ-4 checkout -q -- README; git -C .worktrees/PROJ-4 checkout -q "$B"

t "start-branch: an existing branch the plan didn't record is never reused (exit 13)"
plan PROJ-6
git branch feature/PROJ-6-new
run "$RS" start-branch plans/PROJ-6.plan.md "new"
assert_eq "$CODE" "13" "exit"; assert_contains "$ERR" "already exists"
assert_eq "$(branch_now)" "main" "stayed on main"; assert_eq "$("$PS" get plans/PROJ-6.plan.md branch)" "" "nothing recorded"
[ ! -e .worktrees/PROJ-6 ] && ok || nok "a worktree was added"

t "start-branch: a recorded branch that is gone stops the plan (exit 14)"
plan PROJ-7; "$PS" set plans/PROJ-7.plan.md branch feature/PROJ-7-deleted >/dev/null
run "$RS" start-branch plans/PROJ-7.plan.md "x"; assert_eq "$CODE" "14" "exit"; assert_contains "$ERR" "no longer exists"
assert_contains "$ERR" "re-stamp and re-approve" "advice"

t "start-branch: refuses a plan that isn't RUNNABLE, and a bad target branch"
plan PROJ-8 pending
run "$RS" start-branch plans/PROJ-8.plan.md "x"; assert_eq "$CODE" "2" "pending plan"
git_sandbox 'TARGET_BRANCH=-upload-pack'; plan PROJ-8
run "$RS" start-branch plans/PROJ-8.plan.md "x"; assert_eq "$CODE" "2" "option-like target"
assert_eq "$(branch_now)" "main" "nothing checked out"; [ ! -e .worktrees ] && ok || nok "a worktree directory was made"

t "start-branch: a log with no recorded branch stops the plan (exit 15); a re-stamp starts fresh"
git_sandbox; plan PROJ-10
B="$("$RS" start-branch plans/PROJ-10.plan.md "log me" 2>/dev/null | head -n1)"
printf -- '- Task 1: TEST PASS — done\n' >> plans/PROJ-10.plan.md
"$PS" set plans/PROJ-10.plan.md branch "" >/dev/null; git worktree remove .worktrees/PROJ-10; git branch -qD "$B"
run "$RS" start-branch plans/PROJ-10.plan.md "log me"
assert_eq "$CODE" "15" "exit"; assert_contains "$ERR" "re-stamp and re-approve"
assert_eq "$(branch_now)" "main" "HEAD unchanged"
assert_eq "$(git branch --list 'feature/*')" "" "no branch created"
"$PS" stamp plans/PROJ-10.plan.md >/dev/null 2>&1; approve_plan plans/PROJ-10.plan.md
run "$RS" start-branch plans/PROJ-10.plan.md "log me"
assert_eq "$CODE/$(first "$OUT")" "0/$B" "fresh branch after re-stamp"

t "start-branch: a recorded branch must be this ticket's feature branch, never the target (exit 2)"
plan PROJ-11
"$PS" set plans/PROJ-11.plan.md branch main >/dev/null
run "$RS" start-branch plans/PROJ-11.plan.md "x"; assert_eq "$CODE" "2" "target branch"
assert_eq "$(branch_now)" "main" "HEAD unchanged"
git branch feature/PROJ-9-x
"$PS" set plans/PROJ-11.plan.md branch feature/PROJ-9-x >/dev/null
run "$RS" start-branch plans/PROJ-11.plan.md "x"; assert_eq "$CODE" "2" "another key's branch"
assert_contains "$ERR" "feature/PROJ-11-"; assert_eq "$(branch_now)" "main" "HEAD unchanged"

t "start-branch: if worktree add -b fails the recorded branch is cleared again"
plan PROJ-12
git branch feature/PROJ-12-x/y                      # a ref below the name makes 'worktree add -b' fail
run "$RS" start-branch plans/PROJ-12.plan.md "x"
assert_eq "$CODE" "1" "exit"
assert_eq "$("$PS" get plans/PROJ-12.plan.md branch)" "" "branch field cleared"
assert_eq "$(branch_now)" "main" "stayed on main"

t "start-branch: no origin to fetch the target from -> could not fetch (1), nothing recorded"
git_sandbox; git remote remove origin; mv "$SB/origin.git" "$SB/gone.git"; plan PROJ-13   # no "origin" path either
run "$RS" start-branch plans/PROJ-13.plan.md "x"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "could not fetch main from origin"
assert_eq "$("$PS" get plans/PROJ-13.plan.md branch)" "" "nothing recorded"

t "start-branch: exit 18 is retired; tree-path and tree-status are in the usage"
assert_contains "$(sed -n '1,/^set -euo/p' "$RS")" "18 retired in 1.15.0, no longer emitted" "documented as retired"
run "$RS"; assert_contains "$ERR" "tree-path|tree-status" "usage"

t "reset-executing and list: an executing plan that checks EDITED is reported and refused"
git_sandbox; plan PROJ-14; "$PS" set plans/PROJ-14.plan.md status executing >/dev/null
printf '<!-- asdlc:progress -->\n' >> plans/PROJ-14.plan.md      # a second progress line
run "$RS" reset-executing; assert_eq "$CODE" "11" "exit"
assert_contains "$OUT" "PROJ-14: executing but EDITED — delete the extra progress line"
run "$RS" list; assert_contains "$OUT" "EDITED (executing)"

t "1.17.0: reset-executing says a plan executing over a stamp hash was never approved, not that it changed"
git_sandbox; plan PROJ-18
printf '# %s: plan\n\n## Changes\n### Task 1\nDo it.\n' PROJ-19 > plans/PROJ-19.plan.md
"$PS" stamp plans/PROJ-19.plan.md >/dev/null; human_status plans/PROJ-19.plan.md executing   # never approved
"$PS" set plans/PROJ-18.plan.md status executing >/dev/null
sed 's/^Do it\.$/Do something else./' plans/PROJ-18.plan.md > t && mv t plans/PROJ-18.plan.md   # approved, then changed
cp plans/PROJ-19.plan.md "$SB/before19"
run "$RS" reset-executing; assert_eq "$CODE" "11" "exit"
assert_contains "$OUT" "PROJ-19: executing, but it was never approved with /asdlc:plan approve (its plan_hash is the stamp's)" "never approved: says so"
assert_not_contains "$(printf '%s\n' "$OUT" | grep '^PROJ-19')" "approved part changed" "never approved: not 'changed'"
assert_contains "$OUT" "PROJ-18: its approved part changed during the crashed run" "an approved plan that changed: still 'changed'"
cmp -s plans/PROJ-19.plan.md "$SB/before19" && ok || nok "the never-approved plan was written"
assert_eq "$("$PS" get plans/PROJ-19.plan.md status)" "executing" "PROJ-19 untouched"

t "list: a plan with no branch and no pr keeps four aligned columns"
git_sandbox; plan PROJ-15; plan PROJ-16; "$PS" set plans/PROJ-16.plan.md branch feature/PROJ-16-x >/dev/null
run "$RS" list
assert_eq "$(printf '%s\n' "$OUT" | awk 'NF!=4' | wc -l | tr -d ' ')" "0" "every row has 4 fields"
assert_contains "$OUT" "-"

finish
