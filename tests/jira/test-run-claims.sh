#!/usr/bin/env bash
# run-state.sh with claims (parallel builds S1 Task 2): run registration, the version-2 sentinel and
# the legacy lock, unlock/status/force-unlock (and, from 1.15.0, unlock's executing-claim and
# release-first rules), both reset-executing forms, start-branch with claims and next-slice on a claimed
# plan. Synthetic sessions only, as in test-claims.sh: every call sets its own CLAUDE_PID and
# CLAUDE_CODE_SESSION_ID. Session A is this test shell ($$); other live sessions are
# "holder" processes (a cat blocked on a FIFO, killed by the trap); a dead PID is a finished `true`.
# D6 (1.16.0): a holder's PID is no ancestor of the scripts, so as_b and as_c set the test opt-in
# ASDLC_TEST_FIXTURE_CHECK=1; A ($$, an ancestor) needs none.
. "$(dirname "$0")/helpers.sh"
RS="$S/run-state.sh"; PS="$SHARED/plan-state.sh"
rs_() { "$BASH" "$RS" "$@"; }
ps_() { "$BASH" "$PS" "$@"; }

HOLDERS=()
claims_cleanup() {
  local p
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do wait "$p" 2>/dev/null; done
  cleanup
}
trap claims_cleanup EXIT

SID_A="aaaa1111-test-session-a"; SID_B="bbbb2222-test-session-b"; SID_C="cccc3333-test-session-c"
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A"
unset ASDLC_SESSION_COMM
HOST="$(uname -n | LC_ALL=C tr -c 'A-Za-z0-9._\n-' '_')"
LABEL_A="aaaa1111@${HOST%%.*}"; LABEL_B="bbbb2222@${HOST%%.*}"

FIFO_DIR="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$FIFO_DIR"); mkfifo "$FIFO_DIR/hold"
new_holder() { cat "$FIFO_DIR/hold" >/dev/null 2>&1 & HOLDERS+=($!); HOLDER=$!; }
new_holder; PID_B="$HOLDER"
new_holder; PID_C="$HOLDER"
DEAD="$(dead_pid)"   # helpers.sh: a PID the kernel never hands out

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }
as_c() { ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_C" CLAUDE_CODE_SESSION_ID="$SID_C" "$@"; }
no_session() { env -u CLAUDE_PID ASDLC_SESSION_COMM=asdlc-no-such-process CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }

# A sandbox repo with one commit on main, pushed to a local bare "origin".
git_sandbox() {
  sandbox "$@"
  echo base > README; git add README; git commit -qm base
  git init -q --bare "$SB/origin.git"; git remote add origin "$SB/origin.git"; git push -q -u origin main
  mkdir -p plans
}
plan() {  # <ID> [status]: a stamped plan, approved (approve_plan, helpers.sh), then set to status (default approved)
  printf '# %s: plan\n\n## Must still work\n- keeps x working\n\n## Changes\n### Task 1\nDo it.\n' "$1" > "plans/$1.plan.md"
  "$PS" stamp "plans/$1.plan.md" >/dev/null; approve_plan "plans/$1.plan.md" "${2:-approved}"
}
executing() { plan "$1"; as_a ps_ set "plans/$1.plan.md" status executing >/dev/null; }
branch_now() { git symbolic-ref --short -q HEAD; }
reg() { printf 'plans/.runs/%s/owner' "$1"; }
field() { awk -v k="$2:" '$1 == k {sub(/^[^:]*: /, ""); print; exit}' "$1"; }
rec_set() {  # <owner file> <key> <value>: what a crash, a resume or another host leaves behind
  K="$2:" V="$3" awk '$1 == ENVIRON["K"] {print ENVIRON["K"] " " ENVIRON["V"]; next} {print}' "$1" > "$1.t" && mv "$1.t" "$1"
}
rec_del() {  # <owner file> <key>: drop a key, e.g. machine_h, to get a 1.13.0 record (host decides "this machine")
  K="$2:" awk '$1 != ENVIRON["K"]' "$1" > "$1.t" && mv "$1.t" "$1"
}
lstart_of() { TZ=UTC LC_ALL=C ps -o lstart= -p "$1" | tr -s ' ' | sed 's/^ //; s/ $//'; }   # as session-lib.sh
LOCK=plans/.jira-run.lock

# ---- registration and the sentinel ---------------------------------------------------------------

t "two sessions' locks both succeed; each run is registered under plans/.runs/<session>/owner"
git_sandbox
run as_a rs_ lock; assert_eq "$CODE/$OUT" "0/$LABEL_A" "A's lock prints its run id"
run as_b rs_ lock; assert_eq "$CODE/$OUT" "0/$LABEL_B" "B's lock is not excluded"
assert_eq "$(field "$(reg "$SID_A")" pid)/$(field "$(reg "$SID_A")" purpose)" "$$/run" "A's registration: session pid, purpose run"
assert_eq "$(field "$(reg "$SID_A")" lstart)" "$(lstart_of $$)" "A's lstart"
assert_eq "$(field "$(reg "$SID_B")" pid)/$(field "$(reg "$SID_B")" session)" "$PID_B/$SID_B" "B's registration"
assert_eq "$(cat $LOCK/version)" "version: 2" "the sentinel carries version 2"
run as_a rs_ lock; assert_eq "$CODE/$OUT" "0/$LABEL_A" "the same session again: no-op"
assert_contains "$ERR" "already registered"
run as_a rs_ status; assert_eq "$CODE" "0" "status exit"
assert_contains "$OUT" "run $LABEL_A live (this session)"; assert_contains "$OUT" "run $LABEL_B live since"

t "a 1.12.x-style mkdir lock always fails against the sentinel, and its message says to update"
mkdir "$LOCK" 2>/dev/null && nok "a 1.12.x lock was taken" || ok
# 1.12.x printed "held by run <run_id> since <started> ... on <host>" from the owner file.
assert_contains "$(field $LOCK/owner run_id)" "update the asdlc plugin" "the holder line a 1.12.x session prints"
rmdir "$LOCK" 2>/dev/null && nok "a 1.12.x force-unlock (rm owner; rmdir) would remove the sentinel" || ok
[ -d "$LOCK" ] && ok || nok "the sentinel is gone"

t "unlock releases only the caller's own claims and registration; the sentinel stays"
plan K1; plan K2; plan K3
as_a ps_ claim K1 build >/dev/null; as_a ps_ claim K3 plan >/dev/null; as_b ps_ claim K2 build >/dev/null
run as_b rs_ unlock "$LABEL_A"; assert_eq "$CODE" "2" "B naming A's run id is refused"
[ -d plans/K1/.run.lock ] && [ -f "$(reg "$SID_A")" ] && ok || nok "B's unlock touched A's run"
run as_a rs_ unlock "$LABEL_A"
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "released K1"; assert_contains "$OUT" "released K3"; assert_contains "$OUT" "unlocked (run $LABEL_A)"
[ ! -e plans/K1/.run.lock ] && [ ! -e plans/K3/.run.lock ] && ok || nok "A's claims left"
[ -d plans/K2/.run.lock ] && ok || nok "B's claim was released by A"
[ ! -e "plans/.runs/$SID_A" ] && ok || nok "A's registration left"
[ -f "$(reg "$SID_B")" ] && ok || nok "B's registration removed"
assert_eq "$(cat $LOCK/version)" "version: 2" "the sentinel stays"
run as_a rs_ unlock "$LABEL_A"; assert_eq "$CODE/$OUT" "0/not locked" "idempotent"
as_a rs_ lock >/dev/null
run as_a rs_ unlock "someone-else"; assert_eq "$CODE" "2" "a wrong run id is refused"
[ -f "$(reg "$SID_A")" ] && ok || nok "the registration was removed on a refused unlock"
run as_a rs_ unlock; assert_eq "$CODE" "0" "unlock with no run id"
run as_b rs_ unlock "$LABEL_B"; assert_eq "$CODE" "0" "B unlocks"
[ ! -e plans/K2/.run.lock ] && ok || nok "B's claim left"
[ -d "$LOCK" ] && ok || nok "unlock removed the sentinel"
run as_a rs_ status; assert_eq "$CODE/$OUT" "0/no run registered, no plan claimed" "nothing left"

t "a new registration warns once when plans/.runs/ is not git-ignored (1.17.0); exit 0 all the same"
RIW="warn: plans/.runs/ is not git-ignored; it holds this session's run registration (session id, host name): add plans/*/ to .gitignore"
run as_a rs_ lock; assert_eq "$CODE/$OUT" "0/$LABEL_A" "exit and run id"; assert_eq "$ERR" "$RIW" "the warning, on stderr"
run as_a rs_ lock; assert_eq "$CODE" "0" "again: exit"; assert_not_contains "$ERR" "git-ignored" "already registered: no second warning"
as_a rs_ unlock >/dev/null
printf 'plans/*/\n' > .gitignore
run as_a rs_ lock; assert_eq "$CODE/$ERR" "0/" "ignored: no warning"
as_a rs_ unlock >/dev/null; rm -f .gitignore

t "no session (no CLAUDE_PID, no claude ancestor): lock and unlock refuse and write nothing"
run no_session "$BASH" "$RS" lock; assert_eq "$CODE" "2" "lock"; assert_contains "$ERR" "no Claude Code session"
[ ! -e plans/.runs ] && ok || nok "a registration was written with no session"
run no_session "$BASH" "$RS" unlock; assert_eq "$CODE" "2" "unlock"

t "a resumed session takes its registration back; the same id under another live PID is refused (10)"
as_a rs_ lock >/dev/null; rec_set "$(reg "$SID_A")" pid "$DEAD"
run as_a rs_ status; assert_contains "$OUT" "run $LABEL_A dead" "dead before the resume"
run as_a rs_ lock; assert_eq "$CODE/$OUT" "0/$LABEL_A" "resumed"; assert_contains "$ERR" "resumed"
assert_eq "$(field "$(reg "$SID_A")" pid)" "$$" "pid rewritten"
rec_set "$(reg "$SID_A")" pid "$PID_B"; rec_set "$(reg "$SID_A")" lstart "$(lstart_of "$PID_B")"
run as_a rs_ lock; assert_eq "$CODE" "10" "another live process of the same session id"
run as_a rs_ unlock; assert_eq "$CODE" "2" "and unlock leaves it alone"
[ -f "$(reg "$SID_A")" ] && ok || nok "the other process's registration was removed"
rec_set "$(reg "$SID_A")" pid "$$"; rec_set "$(reg "$SID_A")" lstart "$(lstart_of $$)"
as_a rs_ unlock >/dev/null

t "a host-name change: unlock still works with the label lock printed, and releases this session's claims"
as_a rs_ lock >/dev/null; as_b rs_ lock >/dev/null; plan H1; plan H2
as_a ps_ claim H1 build >/dev/null; as_b ps_ claim H2 build >/dev/null
OLD_LABEL="aaaa1111@oldhost"                # lock printed this before uname -n changed
rec_set "$(reg "$SID_A")" host oldhost.example; rec_set "$(reg "$SID_A")" run "$OLD_LABEL"
rec_set plans/H1/.run.lock/owner host oldhost.example; rec_set plans/H1/.run.lock/owner run "$OLD_LABEL"
rec_del "$(reg "$SID_A")" machine_h; rec_del plans/H1/.run.lock/owner machine_h   # 1.13.0 records
run as_a rs_ status; assert_contains "$OUT" "run $OLD_LABEL live (this session)" "own registration: this session"
assert_contains "$OUT" "claim H1 build mine $OLD_LABEL oldhost.example" "own claim: mine"
run as_a ps_ claimed H1; assert_eq "$OUT" "mine" "claimed: mine"
run as_b ps_ claimed H1; assert_eq "$OUT" "other-host $OLD_LABEL oldhost.example" "another session: other-host"
run as_b rs_ unlock "$OLD_LABEL"; assert_eq "$CODE" "2" "B naming A's old label is refused"
[ -d plans/H1/.run.lock ] && [ -f "$(reg "$SID_A")" ] && ok || nok "B's unlock touched A's run"
run as_a rs_ unlock "$OLD_LABEL"; assert_eq "$CODE" "0" "unlock with the old label"
assert_contains "$OUT" "released H1"; assert_contains "$OUT" "unlocked (run "
[ ! -e plans/H1/.run.lock ] && ok || nok "A's claim left"
[ ! -e "plans/.runs/$SID_A" ] && ok || nok "A's registration left"
[ -d plans/H2/.run.lock ] && [ -f "$(reg "$SID_B")" ] && ok || nok "A's unlock touched B's run"
run as_b rs_ unlock "$LABEL_B"; assert_eq "$CODE" "0" "B unlocks with its own label"
[ ! -e plans/H2/.run.lock ] && ok || nok "B's claim left"
t "a host-name change: a registration under this id held by another live process stays other-host"
as_a rs_ lock >/dev/null
rec_set "$(reg "$SID_A")" host oldhost.example; rec_del "$(reg "$SID_A")" machine_h
rec_set "$(reg "$SID_A")" pid "$PID_B"; rec_set "$(reg "$SID_A")" lstart "$(lstart_of "$PID_B")"
run as_a rs_ unlock; assert_eq "$CODE" "2" "unlock refused"; assert_contains "$ERR" "another host"
[ -f "$(reg "$SID_A")" ] && ok || nok "the other process's registration was removed"
rec_set "$(reg "$SID_A")" host "$HOST"; rec_set "$(reg "$SID_A")" pid "$$"; rec_set "$(reg "$SID_A")" lstart "$(lstart_of $$)"
as_a rs_ unlock >/dev/null

# ---- the legacy lock ------------------------------------------------------------------------------

t "a legacy lock (no version 2) is refused with exit 17 and cleared by force-unlock"
git_sandbox
mkdir "$LOCK"; printf 'run_id: 20261201T000000Z-1-1\nstarted: 2026-12-01T00:00:00Z\nstarted_epoch: 1764547200\nhost: oldhost\n' > "$LOCK/owner"
run as_a rs_ lock; assert_eq "$CODE" "17" "exit"
assert_contains "$ERR" "an older asdlc run holds the repo lock"; assert_contains "$ERR" "held by run 20261201T000000Z-1-1"
assert_contains "$ERR" "force-unlock" "names the human way out"
[ ! -e plans/.runs ] && ok || nok "a refused lock registered the run"
run as_a rs_ status; assert_eq "$CODE" "17" "status exit"; assert_contains "$OUT" "legacy lock"
run as_a rs_ force-unlock; assert_eq "$CODE" "0" "force-unlock"; assert_contains "$OUT" "removing a legacy lock held by run 20261201T000000Z-1-1"
[ ! -e "$LOCK" ] && ok || nok "legacy lock left"
run as_a rs_ lock; assert_eq "$CODE" "0" "lock after force-unlock"
assert_eq "$(cat $LOCK/version)" "version: 2" "sentinel made"
as_a rs_ unlock >/dev/null
t "a legacy lock with no owner record (a crash while locking) is legacy too"
rm -rf "$LOCK"; mkdir "$LOCK"
run as_a rs_ lock; assert_eq "$CODE" "17" "exit"; assert_contains "$ERR" "no owner record"
run as_a rs_ force-unlock; assert_eq "$CODE" "0"; [ ! -e "$LOCK" ] && ok || nok "left"
t "a version file that does not say version 2 is not a sentinel"
mkdir "$LOCK"; echo "version: 3" > "$LOCK/version"
run as_a rs_ lock; assert_eq "$CODE" "17" "exit"
rm -rf "$LOCK"
t "a symlinked lock path is refused"
ln -s "$SB" "$LOCK"; run as_a rs_ lock; assert_eq "$CODE" "2" "symlinked sentinel path"; rm "$LOCK"

t "force-unlock: dead registrations go; the sentinel stays while a run is registered live (or on another host)"
as_a rs_ lock >/dev/null; as_b rs_ lock >/dev/null; as_c rs_ lock >/dev/null
rec_set "$(reg "$SID_B")" pid "$DEAD"
rec_set "$(reg "$SID_C")" host elsewhere.example; rec_set "$(reg "$SID_C")" pid "$DEAD"; rec_del "$(reg "$SID_C")" machine_h
run as_a rs_ force-unlock; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "removed a dead run registration: $LABEL_B"
assert_contains "$OUT" "kept the version-2 sentinel ./$LOCK: 2 run(s) still registered" "never removed, not even for a moment"
[ ! -e "plans/.runs/$SID_B" ] && ok || nok "dead registration left"
[ -f "$(reg "$SID_A")" ] && ok || nok "a live registration was removed"
[ -f "$(reg "$SID_C")" ] && ok || nok "another host's registration was judged dead"
assert_eq "$(cat $LOCK/version)" "version: 2" "sentinel kept"
as_a rs_ unlock >/dev/null
run as_a rs_ force-unlock; assert_contains "$OUT" "kept the version-2 sentinel ./$LOCK: 1 run(s) still registered" "another host's run still keeps it"
rm -rf "plans/.runs/$SID_C"
run as_a rs_ force-unlock; assert_contains "$OUT" "removed the version-2 sentinel" "no run left: removed"
[ ! -e "$LOCK" ] && ok || nok "sentinel left"
run as_a rs_ force-unlock; assert_eq "$CODE/$OUT" "0/not locked" "nothing to do"

# ---- reset-executing, both forms --------------------------------------------------------------------

t "run-state.sh reset-executing skips a live claim by another session, resets and releases a dead one"
git_sandbox
executing X1; as_b ps_ claim X1 build >/dev/null
executing X2; as_b ps_ claim X2 build >/dev/null; rec_set plans/X2/.run.lock/owner pid "$DEAD"
executing X3
executing X4; as_a ps_ claim X4 build >/dev/null
cp plans/X1.plan.md "$SB/x1.before"
run as_a rs_ reset-executing
assert_eq "$CODE" "0" "a skip is not a refusal"
assert_contains "$OUT" "skipped X1: another session holds its claim live"
assert_contains "$OUT" "$LABEL_B" "names the holder"
cmp -s plans/X1.plan.md "$SB/x1.before" && ok || nok "X1 was written"
[ -d plans/X1/.run.lock ] && ok || nok "X1's live claim was removed"
assert_contains "$OUT" "reset X2: executing -> approved"; assert_contains "$OUT" "X2: released a dead claim from $LABEL_B"
[ ! -e plans/X2/.run.lock ] && ok || nok "X2's dead claim left"
assert_contains "$OUT" "reset X3: executing -> approved"
assert_contains "$OUT" "reset X4: executing -> approved"
assert_contains "$OUT" "X4: released this session's claim" "the caller's own claim on a plan it reset is released (1.15.0, F5)"
run as_a ps_ claimed X4; assert_eq "$OUT" "not claimed" "no claim left on X4"
assert_not_contains "$OUT" "X2: released this session's" "a dead claim is not reported as this session's"
for k in X2 X3 X4; do assert_eq "$(ps_ check "plans/$k.plan.md" 2>/dev/null)" "RUNNABLE" "$k"; done
assert_eq "$(ps_ get plans/X1.plan.md status)" "executing" "X1 still executing"

t "plan-state.sh reset-executing <plan>: the same rules"
executing Y1; as_b ps_ claim Y1 build >/dev/null
executing Y2; as_b ps_ claim Y2 plan >/dev/null; rec_set plans/Y2/.run.lock/owner pid "$DEAD"
executing Y3; mkdir -p plans/Y3/.run.lock; touch -t 202001010000 plans/Y3/.run.lock    # dead, no record
run as_a ps_ reset-executing Y1; assert_eq "$CODE" "10" "live claim: refused"
assert_eq "$(ps_ get plans/Y1.plan.md status)" "executing" "Y1 untouched"
run as_a ps_ reset-executing Y2; assert_eq "$CODE" "0" "dead claim: reset"
assert_contains "$OUT" "released a dead claim from $LABEL_B on Y2"
[ ! -e plans/Y2/.run.lock ] && ok || nok "Y2's dead claim left"
run as_a ps_ reset-executing Y3; assert_eq "$CODE" "0" "dead claim with no record: reset"
[ ! -e plans/Y3/.run.lock ] && ok || nok "Y3's dead lock left"
t "a dead claim is not released when the reset is refused"
executing Y4; as_b ps_ claim Y4 build >/dev/null; rec_set plans/Y4/.run.lock/owner pid "$DEAD"
sed 's/^Do it\.$/Do something else./' plans/Y4.plan.md > "$SB/y4" && mv "$SB/y4" plans/Y4.plan.md
run as_a ps_ reset-executing Y4; assert_eq "$CODE" "11" "changed plan"
[ -d plans/Y4/.run.lock ] && ok || nok "the claim went although nothing was reset"

# ---- start-branch: plan worktrees (1.15.0) retire the one-build-per-checkout guard (exit 18) --------

t "start-branch builds in a worktree while another session holds a build claim on a different plan (18 retired)"
git_sandbox; plan S1; plan S9
as_b ps_ claim S9 build >/dev/null
main_sha="$(git rev-parse HEAD)"
run as_a rs_ start-branch plans/S1.plan.md "do it"
assert_eq "$CODE" "0" "exit"; assert_not_contains "$ERR" "another session is building" "no guard"
assert_eq "$OUT" "feature/S1-do-it
WORKTREE $SB/.worktrees/S1" "the branch and its worktree"
assert_eq "$(branch_now)/$(git rev-parse HEAD)" "main/$main_sha" "the main checkout is untouched"
assert_eq "$(ps_ get plans/S1.plan.md branch)" "feature/S1-do-it" "recorded"
t "start-branch: an other-host build claim, a plan claim and a dead build claim do not block either"
rec_set plans/S9/.run.lock/owner host elsewhere.example; rec_del plans/S9/.run.lock/owner machine_h
plan S6; run as_a rs_ start-branch plans/S6.plan.md "do it"; assert_eq "$CODE" "0" "other host"
as_a ps_ force-release S9 >/dev/null
as_b ps_ claim S9 plan >/dev/null
plan S7; run as_a rs_ start-branch plans/S7.plan.md "do it"; assert_eq "$CODE" "0" "a plan (planning) claim"
as_b ps_ release S9 >/dev/null; as_b ps_ claim S9 build >/dev/null; rec_set plans/S9/.run.lock/owner pid "$DEAD"
plan S2
run as_a rs_ start-branch plans/S2.plan.md "do it"; assert_eq "$CODE" "0" "a dead build claim"
as_a ps_ force-release S9 >/dev/null
assert_eq "$(branch_now)/$(git rev-parse HEAD)" "main/$main_sha" "the main checkout is still untouched"

t "start-branch ignores the caller's own claims (on this plan and on another)"
plan S3; plan S4
as_a ps_ claim S3 build >/dev/null; as_a ps_ claim S4 build >/dev/null
run as_a rs_ start-branch plans/S3.plan.md "mine"; assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s\n' "$OUT" | sed -n 1p)" "feature/S3-mine" "branch"
as_a ps_ release S3 >/dev/null; as_a ps_ release S4 >/dev/null

t "start-branch refuses (10) a plan another session claims live, before any git step"
plan S5; as_b ps_ claim S5 build >/dev/null
run as_a rs_ start-branch plans/S5.plan.md "x"; assert_eq "$CODE" "10" "exit"
assert_contains "$ERR" "claimed by $LABEL_B"
assert_eq "$(branch_now)" "main" "nothing checked out"
run as_a rs_ start-branch S5 "x"; assert_eq "$CODE" "10" "a bare id is the same plan"
as_b ps_ release S5 >/dev/null

# ---- next-slice -------------------------------------------------------------------------------------

t "next-slice refuses (10) a plan another session claims live, and writes nothing"
plan N1 waiting; cp plans/N1.plan.md "$SB/n1.before"
as_b ps_ claim N1 build >/dev/null
run as_a rs_ next-slice plans/N1.plan.md; assert_eq "$CODE" "10" "exit"; assert_contains "$ERR" "claimed by $LABEL_B"
run as_a rs_ next-slice N1; assert_eq "$CODE" "10" "bare id"
cmp -s plans/N1.plan.md "$SB/n1.before" && ok || nok "N1 changed"
as_b ps_ release N1 >/dev/null
run as_a rs_ next-slice plans/N1.plan.md; assert_eq "$CODE" "2" "unclaimed: the usual checks run (no later slice)"

# ---- 1.14.0: claim_each, malformed records (D4) and machine ids (D5) ------------------------------

t "status: one line per registration and per claim, in every state, as in 1.13.0"
git_sandbox
as_a rs_ lock >/dev/null; as_b rs_ lock >/dev/null; as_c rs_ lock >/dev/null
rec_set "$(reg "$SID_C")" pid "$DEAD"
mkdir plans/.runs/dddd4444-test-session-d; cp "$(reg "$SID_B")" "$(reg dddd4444-test-session-d)"
rec_set "$(reg dddd4444-test-session-d)" session dddd4444-test-session-d; rec_set "$(reg dddd4444-test-session-d)" run "dddd4444@elsewhere"
rec_set "$(reg dddd4444-test-session-d)" host elsewhere.example; rec_set "$(reg dddd4444-test-session-d)" machine_h 0123456789abcdef0123456789abcdef
rec_set "$(reg dddd4444-test-session-d)" since 2026-01-01T00:00:00Z
for k in A1 B1 B2 D1 O1; do plan "$k"; done
as_a ps_ claim A1 build >/dev/null; as_b ps_ claim B1 build >/dev/null; as_b ps_ claim B2 plan >/dev/null
as_c ps_ claim D1 build >/dev/null; rec_set plans/D1/.run.lock/owner pid "$DEAD"
as_b ps_ claim O1 build >/dev/null; rec_set plans/O1/.run.lock/owner host elsewhere.example
rec_del plans/O1/.run.lock/owner machine_h; printf 'machine: OTHER-MACHINE-0001\n' >> plans/O1/.run.lock/owner   # a 1.15 record
mkdir -p plans/U1/.run.lock; mkdir -p plans/U2/.run.lock; touch -t 202001010000 plans/U2/.run.lock
mkdir -p plans/X1; : > plans/X1/.run.lock
run as_a rs_ status; assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "run $LABEL_A live (this session) since $(field "$(reg "$SID_A")" since)
run $LABEL_B live since $(field "$(reg "$SID_B")" since)
run cccc3333@${HOST%%.*} dead since $(field "$(reg "$SID_C")" since) (a human can clear it with run-state.sh force-unlock)
run dddd4444@elsewhere on another host (elsewhere.example) since 2026-01-01T00:00:00Z
claim A1 build mine $LABEL_A $HOST
claim B1 build live $LABEL_B $HOST
claim B2 plan live $LABEL_B $HOST
claim D1 build dead cccc3333@${HOST%%.*} $HOST
claim O1 build other-host $LABEL_B elsewhere.example
claim U1 - being-written unknown unknown
claim U2 - dead unknown unknown" "the whole status"
run as_a ps_ holds-build; assert_eq "$OUT" "A1 mine $LABEL_A $HOST
B1 live $LABEL_B $HOST
O1 other-host $LABEL_B elsewhere.example
U1 unknown unknown unknown" "holds-build (m5: a lock being written may be a build; a dead one is not)"
rm -rf plans/X1

t "D4: a malformed claim or registration is reported unreadable, never reaped, reset or released"
executing M1; mkdir -p plans/M1/.run.lock; printf 'garbage\n' > plans/M1/.run.lock/owner; touch -t 202001010000 plans/M1/.run.lock
printf 'not: a record\n' > "$(reg "$SID_C")"; touch -t 202001010000 "plans/.runs/$SID_C"
run as_a rs_ status
assert_contains "$OUT" "claim M1 - unreadable unknown unknown" "the claim"
assert_contains "$OUT" "run $SID_C has an owner record this asdlc cannot read" "the registration"
run as_a rs_ reset-executing; assert_contains "$OUT" "skipped M1: another session holds its claim live" "reset-executing skips it"
assert_eq "$(ps_ get plans/M1.plan.md status)" "executing" "M1 not reset"
run as_a rs_ force-unlock
[ -f "$(reg "$SID_C")" ] && ok || nok "force-unlock removed a malformed registration"
assert_eq "$(cat "$(reg "$SID_C")")" "not: a record" "the registration is untouched"
run as_c rs_ unlock; assert_eq "$CODE" "2" "its own session cannot unlock it either"
assert_contains "$ERR" "cannot read"
[ "$(cat plans/M1/.run.lock/owner)" = garbage ] && ok || nok "the malformed claim changed"
run as_a ps_ force-release M1; assert_eq "$CODE" "0" "force-release clears the claim"
rm -rf "plans/.runs/$SID_C"

t "D5: a registration under a renamed host but this machine's id is this session's; unlock works"
if [ -n "$(field "$(reg "$SID_A")" machine_h)" ]; then
  rec_set "$(reg "$SID_A")" host oldhost.example; rec_set "$(reg "$SID_A")" run "aaaa1111@oldhost"
  rec_set plans/A1/.run.lock/owner host oldhost.example
  run as_b ps_ claimed A1; assert_eq "$OUT" "live $(field plans/A1/.run.lock/owner run) oldhost.example" "another session: live, not other-host"
  rec_set "$(reg "$SID_B")" host oldhost.example
  run as_a rs_ status; assert_contains "$OUT" "run $LABEL_B live since" "B's renamed registration: live to A"
  run as_a rs_ unlock aaaa1111@oldhost; assert_eq "$CODE" "0" "A unlocks"
  [ ! -e plans/A1/.run.lock ] && [ ! -e "plans/.runs/$SID_A" ] && ok || nok "A's claim or registration left"
else
  echo "  note: no machine id on this host; skipped"
fi
as_b rs_ unlock >/dev/null 2>&1; rm -rf plans/.runs/dddd4444-test-session-d plans/O1/.run.lock

# ---- 1.15.0 (S2 Task 3): unlock keeps an executing claim (D1) and releases before it refuses (D2) ----
printf '#!/bin/sh\nexit 1\n' > "$FIFO_DIR/probe"; chmod +x "$FIFO_DIR/probe"   # every port free: no lsof
te_() { ASDLC_TEST_FIXTURE_CHECK=1 ASDLC_PORT_PROBE="$FIFO_DIR/probe" "$BASH" "$SHARED/test-env.sh" "$@"; }
ENVF=.asdlc/test.env

t "D1: unlock keeps the claim of a plan still executing, and its test env file; its other claims go"
git_sandbox
as_a rs_ lock >/dev/null; as_b rs_ lock >/dev/null
executing E1; plan R1; plan R2; plan B1
as_a ps_ claim E1 build >/dev/null; as_a ps_ claim R1 build >/dev/null; as_a ps_ claim R2 plan >/dev/null
as_b ps_ claim B1 build >/dev/null
run as_a te_ write E1; assert_eq "$CODE" "0" "E1's test env file written"
assert_eq "$(sed -n 's/^ASDLC_RUN_KEY=//p' "$ENVF")" "E1" "the file is E1's"
run as_a rs_ unlock "$LABEL_A"
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "kept the claim on E1: still executing (finish or reset it)"
assert_contains "$OUT" "released R1"; assert_contains "$OUT" "released R2"; assert_contains "$OUT" "unlocked (run $LABEL_A)"
assert_not_contains "$OUT" "released E1"
assert_not_contains "$OUT$ERR" "cleared" "no test env file cleared: R1's claim records no tree, and the main checkout's file is E1's run"
run as_a ps_ claimed E1; assert_eq "$OUT" "mine" "E1's claim is still this session's"
assert_eq "$(ps_ get plans/E1.plan.md status)" "executing" "E1 still executing"
assert_eq "$(sed -n 's/^ASDLC_RUN_KEY=//p' "$ENVF" 2>/dev/null)" "E1" "E1's test env file stays (R1's release did not clear it)"
[ ! -e plans/R1/.run.lock ] && [ ! -e plans/R2/.run.lock ] && ok || nok "a claim of a plan not executing was kept"
[ -d plans/B1/.run.lock ] && [ -f "$(reg "$SID_B")" ] && ok || nok "A's unlock touched B's run"
[ ! -e "plans/.runs/$SID_A" ] && ok || nok "A's registration left"
run as_b ps_ reset-executing E1; assert_eq "$CODE" "10" "the kept claim keeps another session's reset-executing off E1"
t "D1: this session's own executing claim from before a resume is kept too"
rec_set plans/E1/.run.lock/owner pid "$DEAD"
run as_a rs_ unlock; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "kept the claim on E1: still executing"
[ -d plans/E1/.run.lock ] && ok || nok "the resumable executing claim was released"
rec_set plans/E1/.run.lock/owner pid "$$"
t "D1: a build claim that is not executing has its test env file cleared, then is released"
as_a ps_ release E1 >/dev/null; as_a te_ clear >/dev/null
plan R3; as_a ps_ claim R3 build >/dev/null
run as_a te_ write R3; assert_eq "$CODE" "0" "R3's test env file written"
run as_a rs_ unlock; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "cleared $SB/$ENVF (R3)"; assert_contains "$OUT" "released R3"
[ ! -e "$ENVF" ] && ok || nok "R3's test env file left"
[ ! -e plans/R3/.run.lock ] && ok || nok "R3's claim left"
t "unlock clears a build's test env file in the plan worktree its claim records; the main checkout's stays"
git worktree add -q -b wt-w1 "$SB/.worktrees/W1" 2>/dev/null; WTW="$SB/.worktrees/W1"
plan W1; plan W2; as_a ps_ claim W1 build >/dev/null; as_a ps_ claim W2 build >/dev/null
run as_a te_ write W1 --tree "$WTW"; assert_eq "$CODE" "0" "W1's file written in its worktree"
run as_a te_ write W2; assert_eq "$CODE" "0" "W2's file written in the main checkout"
as_a rs_ lock >/dev/null
run as_a rs_ unlock; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "cleared $WTW/$ENVF (W1)" "W1's file cleared in the worktree"
assert_contains "$OUT" "cleared $SB/$ENVF (W2)" "W2's file cleared in the main checkout"
assert_contains "$OUT" "released W1"; assert_contains "$OUT" "released W2"
[ ! -e "$WTW/$ENVF" ] && [ ! -e "$ENVF" ] && ok || nok "a test env file was left"
plan W3; as_a ps_ claim W3 build >/dev/null
run as_a te_ write W3 --tree "$WTW"; assert_eq "$CODE" "0"
printf 'ASDLC_RUN_KEY=Z9\n' > "$ENVF"
run as_a rs_ unlock; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "cleared $WTW/$ENVF (W3)" "the worktree's file cleared"
assert_eq "$(cat "$ENVF")" "ASDLC_RUN_KEY=Z9" "the main checkout's file of another run is not touched"
rm -f "$ENVF"; git worktree remove --force "$WTW"

t "D2: a registration unlock must refuse (2) still releases this session's claims first"
as_a rs_ lock >/dev/null; plan G1; plan G2
as_a ps_ claim G1 build >/dev/null; as_a ps_ claim G2 plan >/dev/null; as_a ps_ claim E1 build >/dev/null
rec_set "$(reg "$SID_A")" pid "$PID_C"; rec_set "$(reg "$SID_A")" lstart "$(lstart_of "$PID_C")"
cp "$(reg "$SID_A")" "$SB/reg.before"
run as_a rs_ unlock "$LABEL_A"
assert_eq "$CODE" "2" "still refused"; assert_contains "$ERR" "refusing: this session's run registration belongs to"
assert_contains "$OUT" "released G1"; assert_contains "$OUT" "released G2"; assert_not_contains "$OUT" "unlocked"
[ ! -e plans/G1/.run.lock ] && [ ! -e plans/G2/.run.lock ] && ok || nok "a refused unlock left this session's claims held"
assert_contains "$OUT" "kept the claim on E1" "an executing claim is still kept"
cmp -s "$(reg "$SID_A")" "$SB/reg.before" && ok || nok "the other process's registration changed"
t "D2: an unreadable registration, and a registration path that is not a directory, release first too"
as_a ps_ claim G1 build >/dev/null; printf 'garbage\n' > "$(reg "$SID_A")"
run as_a rs_ unlock; assert_eq "$CODE" "2" "unreadable: refused"; assert_contains "$ERR" "cannot read"
[ ! -e plans/G1/.run.lock ] && ok || nok "claim left behind an unreadable registration"
rm -rf "plans/.runs/$SID_A"; ln -s "$SB" "plans/.runs/$SID_A"; as_a ps_ claim G1 build >/dev/null
run as_a rs_ unlock; assert_eq "$CODE" "2" "symlinked registration: refused"; assert_contains "$ERR" "not a plain directory"
[ ! -e plans/G1/.run.lock ] && ok || nok "claim left behind a symlinked registration"
rm "plans/.runs/$SID_A"
t "D2: another session's run id still refuses before anything is released"
as_a rs_ lock >/dev/null; as_a ps_ claim G1 build >/dev/null
run as_a rs_ unlock "$LABEL_B"; assert_eq "$CODE" "2" "refused"; assert_contains "$ERR" "is not this session's run"
[ -d plans/G1/.run.lock ] && [ -f "$(reg "$SID_A")" ] && ok || nok "a wrong run id released something"
as_a rs_ unlock >/dev/null 2>&1; as_a ps_ release E1 >/dev/null; as_b rs_ unlock >/dev/null 2>&1

t "F5: unlock keeps an executing claim; this session's run-state.sh reset-executing then resets the plan and releases it"
git_sandbox
executing R8; as_b ps_ claim R8 build >/dev/null          # another session's build of another plan: untouched
plan R9; as_a ps_ claim R9 build >/dev/null; as_a ps_ set plans/R9.plan.md status executing >/dev/null
run as_a te_ write R9; assert_eq "$CODE" "0" "R9's test env file written"
as_a rs_ lock >/dev/null
run as_a rs_ unlock; assert_contains "$OUT" "kept the claim on R9: still executing" "unlock keeps R9's claim"
run as_a ps_ holds-build; assert_contains "$OUT" "R9 mine" "the kept claim counts as a build"
run as_b rs_ reset-executing; assert_contains "$OUT" "skipped R9: another session holds its claim live" "another session's reset stays off it"
assert_contains "$OUT" "reset R8: executing -> approved" "B resets its own R8"
assert_contains "$OUT" "R8: released this session's claim" "and releases its own claim on it"
run as_a rs_ reset-executing; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "reset R9: executing -> approved" "the plan is reset"
assert_contains "$OUT" "cleared $SB/$ENVF (R9)" "its test env file is cleared first"
assert_contains "$OUT" "R9: released this session's claim" "then the claim is released"
run as_a ps_ claimed R9; assert_eq "$OUT" "not claimed" "no claim left"
run as_a ps_ holds-build; assert_not_contains "$OUT" "R9" "holds-build no longer lists it, so the review cap does not count it"
[ ! -e "$ENVF" ] && ok || nok "R9's test env file left"
assert_eq "$(ps_ check plans/R9.plan.md 2>/dev/null)" "RUNNABLE" "R9 is runnable again"
t "F5: plan-state.sh reset-executing <plan> (implement-prd's mid-build form) still keeps this session's claim"
as_a ps_ claim R9 build >/dev/null; as_a ps_ set plans/R9.plan.md status executing >/dev/null
run as_a ps_ reset-executing R9; assert_eq "$CODE" "0" "exit"
run as_a ps_ claimed R9; assert_eq "$OUT" "mine" "kept"
as_a ps_ release R9 >/dev/null

# ---- 1.16.0 (S4 Task 1): force-unlock --other-host (D5) and stage's claim check (security MINOR) ----------
t "D5: force-unlock --other-host removes another host's run registrations; without the flag they stay"
git_sandbox
as_a rs_ lock >/dev/null; as_c rs_ lock >/dev/null
rec_set "$(reg "$SID_C")" host elsewhere.example; rec_del "$(reg "$SID_C")" machine_h
run as_a rs_ force-unlock; assert_eq "$CODE" "0" "exit"
[ -f "$(reg "$SID_C")" ] && ok || nok "plain force-unlock removed another host's registration"
run as_a rs_ force-unlock --other-host; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "removed a run registration from another host: cccc3333@${HOST%%.*} (elsewhere.example)"
[ ! -e "plans/.runs/$SID_C" ] && ok || nok "another host's registration left"
[ -f "$(reg "$SID_A")" ] && ok || nok "a live registration was removed"
assert_contains "$OUT" "kept the version-2 sentinel ./$LOCK: 1 run(s) still registered" "A's live run keeps the sentinel"
run as_a rs_ force-unlock --everything; assert_eq "$CODE" "2" "an unknown flag"
run as_a rs_ force-unlock --other-host extra; assert_eq "$CODE" "2" "too many arguments"
as_a rs_ unlock >/dev/null
run as_a rs_ force-unlock --other-host; assert_contains "$OUT" "removed the version-2 sentinel" "nothing left: the sentinel goes as before"

t "stage: only with this session's build claim; another session's, a planning or a resumable claim is 10 and stages nothing"
git_sandbox; plan T1
as_a rs_ start-branch plans/T1.plan.md "stage" >/dev/null 2>&1; WTT="$SB/.worktrees/T1"
echo a > "$WTT/a.txt"
run as_a rs_ stage T1 -- a.txt; assert_eq "$CODE" "10" "no claim"; assert_contains "$ERR" "nothing staged"
as_b ps_ claim T1 build >/dev/null
run as_a rs_ stage T1 -- a.txt; assert_eq "$CODE" "10" "another session's build claim"; assert_contains "$ERR" "$LABEL_B"
assert_eq "$(git -C "$WTT" diff --cached --name-only)" "" "nothing staged in B's build"
as_b ps_ release T1 >/dev/null; as_a ps_ claim T1 plan >/dev/null
run as_a rs_ stage T1 -- a.txt; assert_eq "$CODE" "10" "this session's planning claim"
as_a ps_ release T1 >/dev/null; as_a ps_ claim T1 build >/dev/null; rec_set plans/T1/.run.lock/owner pid "$DEAD"
run as_a rs_ stage T1 -- a.txt; assert_eq "$CODE" "10" "this session's claim from before a resume (take it back first)"
rec_set plans/T1/.run.lock/owner pid "$$"
# stage also needs a passing must-still-work table (exit 23 otherwise: test-worktree.sh): every row a manual check
as_a "$SHARED/must-still-work.sh" init plans/T1.plan.md >/dev/null
sed -e 's/<test \(MSW-[0-9]*\)>/manual: open the page and look at it/' -e 's/<result \(MSW-[0-9]*\)>/manual/' plans/T1/must-still-work.md > plans/T1/m.n && mv plans/T1/m.n plans/T1/must-still-work.md
run as_a rs_ stage T1 -- a.txt; assert_eq "$CODE/$OUT" "0/staged 1 path(s) in $WTT" "this session's build claim"
run as_a rs_ stage T9 -- a.txt; assert_eq "$CODE" "2" "no such plan stays 2"
as_a ps_ release T1 >/dev/null

finish
