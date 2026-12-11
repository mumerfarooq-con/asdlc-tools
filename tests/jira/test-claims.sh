#!/usr/bin/env bash
# plan-state.sh claims: claim, release, force-release, claimed, holds-build, and writers refused
# on a plan another session holds. Synthetic sessions only: every call sets its own CLAUDE_PID and
# CLAUDE_CODE_SESSION_ID (the real session's values leak into a developer's shell and must never
# count). Session A is this test shell ($$, alive for the whole test); other live sessions are
# "holder" processes (a cat blocked on a FIFO, killed by the trap); a dead PID is a finished `true`.
. "$(dirname "$0")/helpers.sh"
PS="$SHARED/plan-state.sh"
# Run the script under the bash running this test, so a /bin/bash (3.2) run covers the script too.
ps_() { "$BASH" "$PS" "$@"; }

HOLDERS=()
claims_cleanup() {
  local p
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do wait "$p" 2>/dev/null; done
  cleanup
}
trap claims_cleanup EXIT

SID_A="aaaa1111-test-session-a"; SID_B="bbbb2222-test-session-b"
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A"
unset ASDLC_SESSION_COMM

sandbox; mkdir plans
mkfifo "$SB/hold"
new_holder() { cat "$SB/hold" >/dev/null 2>&1 & HOLDERS+=($!); HOLDER=$!; }
new_holder; PID_B="$HOLDER"
true & DEAD=$!; wait "$DEAD"

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }
LABEL_A="aaaa1111@"; LABEL_B="bbbb2222@"

body() { printf '# %s: plan\n\n## Changes\n### Task 1\n1. do it\n' "$1"; }
mk() { body "$1" > "plans/$1.plan.md"; ps_ stamp "plans/$1.plan.md" >/dev/null; }
rec() { awk -v k="$2:" '$1 == k {sub(/^[^:]*: /, ""); print; exit}' "plans/$1/.run.lock/owner"; }
rec_set() {  # <ID> <key> <value>: what a crash, a resume or another host leaves behind
  K="$2:" V="$3" awk '$1 == ENVIRON["K"] {print ENVIRON["K"] " " ENVIRON["V"]; next} {print}' \
    "plans/$1/.run.lock/owner" > "$SB/rec.tmp" && mv "$SB/rec.tmp" "plans/$1/.run.lock/owner"
}
lstart_of() { TZ=UTC LC_ALL=C ps -o lstart= -p "$1" | tr -s ' ' | sed 's/^ //; s/ $//'; }   # as session-lib.sh
HOST="$(uname -n | LC_ALL=C tr -c 'A-Za-z0-9._\n-' '_')"

t "claim: the record names the session process, and stays live after the claiming child exits"
mk K1
run as_a bash -c '"$0" "$1" claim K1 build' "$BASH" "$PS"
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "claimed K1 for build as $LABEL_A" "output"
assert_eq "$(rec K1 pid)" "$$" "pid is the session's, not the script's"
assert_eq "$(rec K1 session)" "$SID_A" "session"
assert_eq "$(rec K1 lstart)" "$(lstart_of $$)" "lstart"
assert_eq "$(rec K1 purpose)" "build" "purpose"
assert_eq "$(rec K1 host)" "$HOST" "host"
assert_contains "$(rec K1 run)" "$LABEL_A" "run label"
assert_eq "$(ls -A plans/K1/.run.lock)" "owner" "only the owner record in the lock"
run as_a ps_ claimed K1; assert_eq "$OUT/$CODE" "mine/0" "mine for the session"
run as_b ps_ claimed K1; assert_eq "$OUT" "live $(rec K1 run) $HOST" "live for another session"
run env -u CLAUDE_PID ASDLC_SESSION_COMM=asdlc-no-such-process "$BASH" "$PS" claimed K1
assert_eq "$OUT" "live $(rec K1 run) $HOST" "live for a caller with no session"

t "claim again in the same session: no-op; another purpose is rewritten in place"
run as_a ps_ claim K1 build; assert_eq "$CODE" "0"; assert_contains "$OUT" "already claimed by this session"
run as_a ps_ claim K1 plan; assert_eq "$CODE" "0"; assert_eq "$(rec K1 purpose)" "plan" "purpose rewritten"
as_a ps_ claim K1 build >/dev/null

t "claim held live by another session: exit 10 with the holder's label and host"
run as_b ps_ claim K1 build
assert_eq "$CODE" "10" "exit"
assert_contains "$ERR" "$(rec K1 run) on $HOST" "names the holder"
assert_eq "$(rec K1 session)" "$SID_A" "record untouched"

t "release and every writer by another session are refused (exit 10); nothing is written"
cp plans/K1.plan.md "$SB/K1.before"
run as_b ps_ release K1; assert_eq "$CODE" "10" "release"; assert_contains "$ERR" "force-release" "release names the human way out"
[ -d plans/K1/.run.lock ] && ok || nok "the claim was removed by another session"
run as_b ps_ log K1 1 EXECUTOR DONE "sneaky"; assert_eq "$CODE" "10" "log"
assert_contains "$ERR" "$(rec K1 run)" "log names the holder"
run as_b ps_ set K1 branch feature/x; assert_eq "$CODE" "10" "set"
run as_b ps_ stamp K1; assert_eq "$CODE" "10" "stamp"
run as_b ps_ reset-executing K1; assert_eq "$CODE" "10" "reset-executing"
run as_b ps_ replan K1; assert_eq "$CODE" "10" "replan"
run env -u CLAUDE_PID ASDLC_SESSION_COMM=asdlc-no-such-process "$BASH" "$PS" log K1 1 EXECUTOR DONE "x"
assert_eq "$CODE" "10" "log with no session at all"
if cmp -s plans/K1.plan.md "$SB/K1.before"; then ok; else nok "the plan changed"; fi
run as_b ps_ check K1; assert_eq "$OUT" "PENDING" "read-only check still works"
run as_b ps_ get K1 status; assert_eq "$OUT" "pending" "read-only get still works"

t "the holder writes its own plan; an unclaimed plan is written by anyone, as before"
run as_a ps_ log K1 1 EXECUTOR DONE "mine"; assert_eq "$CODE" "0" "holder logs"
run as_a ps_ set K1 branch feature/k1; assert_eq "$CODE" "0" "holder sets"
mk K2
run as_b ps_ log K2 1 EXECUTOR DONE "free"; assert_eq "$CODE" "0" "unclaimed log"
[ ! -e plans/K2 ] && ok || nok "a write created a claim directory"

t "release by the holder removes the claim"
run as_a ps_ release K1; assert_eq "$OUT/$CODE" "released K1/0"
[ ! -e plans/K1/.run.lock ] && ok || nok "lock left behind"
run as_a ps_ claimed K1; assert_eq "$OUT" "not claimed"
run as_a ps_ release K1; assert_eq "$CODE" "0" "releasing nothing is fine"

t "a dead claim on this host is taken over, naming the old holder"
as_b ps_ claim K1 build >/dev/null; old_run="$(rec K1 run)"
rec_set K1 pid "$DEAD"
run as_a ps_ claimed K1; assert_eq "$OUT" "dead $old_run" "claimed says dead"
run as_a ps_ log K1 1 EXECUTOR DONE "after death"; assert_eq "$CODE" "0" "a dead claim does not block writes"
run as_a ps_ claim K1 build
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "took over a dead claim from $old_run" "output"
assert_eq "$(rec K1 session)/$(rec K1 pid)" "$SID_A/$$" "record is the taker's"
run as_a ps_ claimed K1; assert_eq "$OUT" "mine"
assert_eq "$(ls -A plans/K1/.run.lock)" "owner" "no reap or temp file left"

t "a reused PID (same number, other start time) is dead too"
rec_set K1 session "cccc3333-other"; rec_set K1 lstart "Mon Jan  1 00:00:00 2001"
run as_b ps_ claim K1 build; assert_contains "$OUT" "took over a dead claim" "lstart mismatch = dead"
as_b ps_ release K1 >/dev/null

t "a resumed session (same id, new PID, recorded PID dead) takes its claim back as resumed"
as_a ps_ claim K1 build >/dev/null; rec_set K1 pid "$DEAD"
run as_a ps_ claimed K1; assert_eq "$OUT" "dead $(rec K1 run)" "dead before the resume claims it"
run as_a ps_ claim K1 build
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "resumed claim on K1" "output"
assert_not_contains "$OUT" "took over" "not a takeover"
assert_eq "$(rec K1 pid)/$(rec K1 lstart)" "$$/$(lstart_of $$)" "pid and lstart rewritten"

t "the same id under another live PID (resumed twice): the claim is that PID's"
rec_set K1 pid "$PID_B"; rec_set K1 lstart "$(lstart_of "$PID_B")"
run as_a ps_ claim K1 build; assert_eq "$CODE" "10" "the live PID keeps it"
run as_a ps_ claimed K1; assert_contains "$OUT" "live " "claimed says live"
rec_set K1 pid "$$"; rec_set K1 lstart "$(lstart_of $$)"

t "a resumed session releases its own claim"
rec_set K1 pid "$DEAD"
run as_a ps_ release K1; assert_eq "$OUT/$CODE" "released K1/0"

t "a claim from another host is never judged dead or taken over; force-release clears it"
as_a ps_ claim K1 build >/dev/null
rec_set K1 host elsewhere.example; rec_set K1 pid "$DEAD"
run as_b ps_ claimed K1; assert_eq "$OUT" "other-host $(rec K1 run) elsewhere.example"
run as_b ps_ claim K1 build; assert_eq "$CODE" "10" "not taken over"; assert_contains "$ERR" "another host"
run as_a ps_ claim K1 build; assert_eq "$CODE" "10" "not even by its own session id"
run as_b ps_ log K1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "writes refused"
run as_b ps_ release K1; assert_eq "$CODE" "10" "release refused"
run as_b ps_ force-release K1; assert_eq "$CODE" "0" "force-release"
assert_contains "$OUT" "force-released K1 (was other-host" "output"
[ ! -e plans/K1/.run.lock ] && ok || nok "force-release left the lock"

t "force-release clears a live claim of another session"
as_a ps_ claim K1 build >/dev/null
run as_b ps_ force-release K1; assert_eq "$CODE" "0"; assert_contains "$OUT" "was live"
[ ! -e plans/K1/.run.lock ] && ok || nok "lock left"

t "a lock with no owner record: live while young, dead (label unknown) after the grace"
mkdir plans/K1/.run.lock
run as_a ps_ claimed K1; assert_eq "$OUT" "live unknown unknown" "young: being written"
run as_a ps_ claim K1 build; assert_eq "$CODE" "10" "young: not taken"
run as_a ps_ log K1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "young: writes refused"
touch -t 202001010000 plans/K1/.run.lock
run as_a ps_ claimed K1; assert_eq "$OUT" "dead unknown" "old: dead"
run as_a ps_ claim K1 build; assert_eq "$CODE" "0"; assert_contains "$OUT" "took over a dead claim from unknown"
assert_eq "$(rec K1 session)" "$SID_A" "record written"
as_a ps_ release K1 >/dev/null
mkdir plans/K1/.run.lock; printf 'garbage\n' > plans/K1/.run.lock/owner; touch -t 202001010000 plans/K1/.run.lock
run as_b ps_ claim K1 plan; assert_contains "$OUT" "took over a dead claim from unknown" "an old malformed record is dead"
assert_eq "$(rec K1 session)" "$SID_B" "record replaced"
run as_b ps_ force-release K1; assert_eq "$CODE" "0"
mkdir plans/K1/.run.lock; touch -t 202001010000 plans/K1/.run.lock
run as_b ps_ force-release K1; assert_eq "$CODE/$OUT" "0/force-released K1 (was dead unknown unknown)" "force-release clears a legacy lock"

t "no session (no CLAUDE_PID, no claude ancestor): claim refuses and creates nothing"
run env -u CLAUDE_PID ASDLC_SESSION_COMM=asdlc-no-such-process CLAUDE_CODE_SESSION_ID="$SID_A" "$BASH" "$PS" claim K1 build
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "no Claude Code session"
[ ! -e plans/K1/.run.lock ] && ok || nok "a lock was made with no session"

t "no CLAUDE_PID: the nearest ancestor named like the session process is the session"
ln -s "$BASH" "$SB/asdlcfakesess"
run env -u CLAUDE_PID ASDLC_SESSION_COMM=asdlcfakesess CLAUDE_CODE_SESSION_ID=walk-0000-session \
  "$SB/asdlcfakesess" -c '"$1" "$2" claim K1 build; echo $$ > "$3"' _ "$BASH" "$PS" "$SB/walkpid"
assert_contains "$OUT" "claimed K1 for build" "claimed through the ancestor walk"
assert_eq "$(rec K1 pid)" "$(cat "$SB/walkpid")" "the recorded pid is the ancestor"
run as_a ps_ claimed K1; assert_eq "$OUT" "dead $(rec K1 run)" "that process has exited: dead"
as_a ps_ force-release K1 >/dev/null

t "bad input"
run as_a ps_ claim K1 deploy; assert_eq "$CODE" "2" "purpose"
run as_a ps_ claim K1; assert_eq "$CODE" "2" "no purpose"
run as_a ps_ claim "$SB/notaplan.md" build; assert_eq "$CODE" "2" "not a .plan.md path"
ln -s "$SB" plans/K9; run as_a ps_ claim K9 build; assert_eq "$CODE" "2" "symlinked plans/<ID>"; rm plans/K9
mkdir -p plans/K8; : > plans/K8/.run.lock
run as_a ps_ claim K8 build; assert_eq "$CODE" "2" "lock path is a file"
run as_a ps_ claimed K8; assert_eq "$CODE" "2" "claimed on a file lock"
rm -rf plans/K8

t "holds-build lists live build claims (mine, live, other host), not plan or dead claims"
as_a ps_ claim K1 build >/dev/null
as_b ps_ claim K2 build >/dev/null
mk K3; as_b ps_ claim K3 plan >/dev/null
mk K4; as_b ps_ claim K4 build >/dev/null; rec_set K4 pid "$DEAD"
mk K5; as_b ps_ claim K5 build >/dev/null; rec_set K5 host elsewhere.example
run as_a ps_ holds-build
assert_eq "$CODE" "0"
assert_eq "$OUT" "K1 mine $(rec K1 run) $HOST
K2 live $(rec K2 run) $HOST
K5 other-host $(rec K5 run) elsewhere.example" "list"
for k in K1 K2 K3 K4 K5; do as_a ps_ force-release "$k" >/dev/null; done
run as_a ps_ holds-build; assert_eq "$OUT/$CODE" "/0" "empty when nothing is held"

t "liveness does not depend on TZ: a claim made under UTC stays live under Karachi, and mine under LA"
# ps prints lstart in local time; session-lib.sh pins it to UTC. Each zone must really move the
# local time, or this test would pass without testing anything.
lt() { TZ="$1" LC_ALL=C ps -o lstart= -p $$ | tr -s ' ' | sed 's/^ //; s/ $//'; }
[ "$(lt UTC)" != "$(lt Asia/Karachi)" ] && [ "$(lt UTC)" != "$(lt America/Los_Angeles)" ] && ok \
  || nok "the zone database does not move ps's local time: this test would prove nothing"
mk TZ1
run as_a env TZ=UTC "$BASH" "$PS" claim TZ1 build; assert_eq "$CODE" "0" "A claims under UTC"
assert_eq "$(rec TZ1 lstart)" "$(lstart_of $$)" "the record holds the UTC start time"
cp plans/TZ1/.run.lock/owner "$SB/tz1.owner"
run as_b env TZ=Asia/Karachi "$BASH" "$PS" claimed TZ1; assert_eq "$OUT/$CODE" "live $(rec TZ1 run) $HOST/0" "B under Karachi: live"
run as_b env TZ=Asia/Karachi "$BASH" "$PS" claim TZ1 build; assert_eq "$CODE" "10" "B under Karachi: claim refused"
assert_not_contains "$OUT" "took over" "never a takeover"
run as_b env TZ=Asia/Karachi "$BASH" "$PS" log TZ1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "B under Karachi: writes refused"
run as_b env TZ=America/Los_Angeles "$BASH" "$PS" claim TZ1 build; assert_eq "$CODE" "10" "B under LA: claim refused"
cmp -s plans/TZ1/.run.lock/owner "$SB/tz1.owner" && ok || nok "A's record changed"
run as_a env TZ=America/Los_Angeles "$BASH" "$PS" claimed TZ1; assert_eq "$OUT/$CODE" "mine/0" "A under LA: mine"
run as_a env TZ=America/Los_Angeles "$BASH" "$PS" claim TZ1 build; assert_contains "$OUT" "already claimed by this session" "A under LA: no takeover of its own claim"
run as_a env TZ=America/Los_Angeles "$BASH" "$PS" log TZ1 1 EXECUTOR DONE "la"; assert_eq "$CODE" "0" "A under LA writes"
run as_a env TZ=Asia/Karachi "$BASH" "$PS" release TZ1; assert_eq "$OUT/$CODE" "released TZ1/0" "A under Karachi releases"
run as_a env TZ=Asia/Karachi "$BASH" "$PS" claim TZ1 build; assert_eq "$CODE" "0" "A claims under Karachi"
run as_b env TZ=UTC "$BASH" "$PS" claimed TZ1; assert_eq "$OUT" "live $(rec TZ1 run) $HOST" "B under UTC: live"
run as_b env TZ=UTC "$BASH" "$PS" claim TZ1 build; assert_eq "$CODE" "10" "B under UTC: claim refused"
as_a ps_ release TZ1 >/dev/null

t "a host-name change: the caller's own live claim stays mine; another session's stays other-host"
mk H1
as_a ps_ claim H1 build >/dev/null
rec_set H1 host renamed-host.example        # what uname -n changing mid-run leaves behind
run as_a ps_ claimed H1; assert_eq "$OUT/$CODE" "mine/0" "own claim under the old host name: mine"
run as_a ps_ claim H1 build; assert_contains "$OUT" "already claimed by this session" "claim: a no-op, not a refusal"
run as_a ps_ log H1 1 EXECUTOR DONE "after rename"; assert_eq "$CODE" "0" "log"
run as_a ps_ set H1 branch feature/h1; assert_eq "$CODE" "0" "set"
run as_b ps_ claimed H1; assert_eq "$OUT" "other-host $(rec H1 run) renamed-host.example" "another session still sees other-host"
run as_b ps_ claim H1 build; assert_eq "$CODE" "10" "another session's claim refused"
run as_b ps_ log H1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "another session's write refused"
run as_a ps_ release H1; assert_eq "$OUT/$CODE" "released H1/0" "release"
[ ! -e plans/H1/.run.lock ] && ok || nok "the claim was not released"
t "another host: a different session's live claim, or this id under another PID, still refuses"
as_b ps_ claim H1 build >/dev/null; rec_set H1 host renamed-host.example
run as_a ps_ claimed H1; assert_eq "$OUT" "other-host $(rec H1 run) renamed-host.example" "B's live claim: other-host to A"
run as_a ps_ claim H1 build; assert_eq "$CODE" "10" "A cannot take it"
run as_a ps_ log H1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "A cannot write"
run as_a ps_ release H1; assert_eq "$CODE" "10" "A cannot release it"
run as_b ps_ claimed H1; assert_eq "$OUT" "mine" "B's own claim is mine to B"
rec_set H1 session "$SID_A"                 # A's id, but B's live PID and start time
run as_a ps_ claimed H1; assert_contains "$OUT" "other-host " "same session id, another PID: other-host"
rec_set H1 session "$SID_B"; rec_set H1 pid "$$"; rec_set H1 lstart "$(lstart_of $$)"
run as_a ps_ claimed H1; assert_contains "$OUT" "other-host " "A's PID and start time, another session id: other-host"
rec_set H1 session "$SID_A"; rec_set H1 lstart "Mon Jan  1 00:00:00 2001"
run as_a ps_ claimed H1; assert_contains "$OUT" "other-host " "A's id and PID, another start time: other-host"
as_a ps_ force-release H1 >/dev/null

t "20 sessions race for one plan: exactly one wins, the rest get exit 10"
mk R1
RACERS=(); i=0
while [ "$i" -lt 20 ]; do new_holder; RACERS+=("$HOLDER"); i=$((i + 1)); done
RACE="$SB/race"; mkdir "$RACE"; RPIDS=()
i=0
for p in "${RACERS[@]}"; do
  ( CLAUDE_PID="$p" CLAUDE_CODE_SESSION_ID="race-$i-session" "$BASH" "$PS" claim R1 build >"$RACE/$i.out" 2>&1
    echo $? > "$RACE/$i.rc" ) &
  RPIDS+=($!); i=$((i + 1))
done
for p in "${RPIDS[@]}"; do wait "$p"; done
wins=0; refused=0; winner=""
for f in "$RACE"/*.rc; do
  case "$(cat "$f")" in 0) wins=$((wins + 1)); winner="${f%.rc}" ;; 10) refused=$((refused + 1)) ;; esac
done
assert_eq "$wins/$refused" "1/19" "one winner, 19 refused"
assert_contains "$(cat "$winner.out")" "claimed R1 for build" "the winner claimed"
assert_eq "$(rec R1 session)" "race-$(basename "$winner")-session" "the record is the winner's"
assert_eq "$(ls -A plans/R1/.run.lock)" "owner" "one record, no temp files"

t "20 sessions race to take over one dead claim: exactly one takes it"
mk R2; as_a ps_ claim R2 build >/dev/null; rec_set R2 pid "$DEAD"; rec_set R2 session "dddd4444-dead"
rm -rf "$RACE"; mkdir "$RACE"; RPIDS=(); i=0
for p in "${RACERS[@]}"; do
  ( CLAUDE_PID="$p" CLAUDE_CODE_SESSION_ID="take-$i-session" "$BASH" "$PS" claim R2 build >"$RACE/$i.out" 2>&1
    echo $? > "$RACE/$i.rc" ) &
  RPIDS+=($!); i=$((i + 1))
done
for p in "${RPIDS[@]}"; do wait "$p"; done
wins=0; refused=0; winner=""
for f in "$RACE"/*.rc; do
  case "$(cat "$f")" in 0) wins=$((wins + 1)); winner="${f%.rc}" ;; 10) refused=$((refused + 1)) ;; esac
done
assert_eq "$wins/$refused" "1/19" "one taker, 19 refused"
assert_contains "$(cat "$winner.out")" "took over a dead claim from" "the winner took it over"
assert_eq "$(rec R2 session)" "take-$(basename "$winner")-session" "the record is the taker's"
assert_eq "$(ls -A plans/R2/.run.lock)" "owner" "one record, no reap or temp files"

finish
