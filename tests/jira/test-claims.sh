#!/usr/bin/env bash
# plan-state.sh claims: claim, release, force-release, claimed, holds-build, and writers refused
# on a plan another session holds. Synthetic sessions only: every call sets its own CLAUDE_PID and
# CLAUDE_CODE_SESSION_ID (the real session's values leak into a developer's shell and must never
# count). Session A is this test shell ($$, alive for the whole test); other live sessions are
# "holder" processes (a cat blocked on a FIFO, killed by the trap); a dead PID is a finished `true`.
# D6 (1.16.0): CLAUDE_PID is trusted only when it is an ancestor of the script ($$, this test shell,
# is one for A) or a claude process, so the holders' forged PIDs need the test opt-in
# ASDLC_TEST_FIXTURE_CHECK=1, which as_b and every other forged-PID call below set. A never sets it.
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
DEAD="$(dead_pid)"   # helpers.sh: a PID the kernel never hands out

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }
LABEL_A="aaaa1111@"; LABEL_B="bbbb2222@"

body() { printf '# %s: plan\n\n## Changes\n### Task 1\n1. do it\n' "$1"; }
mk() { body "$1" > "plans/$1.plan.md"; ps_ stamp "plans/$1.plan.md" >/dev/null; }
rec() { awk -v k="$2:" '$1 == k {sub(/^[^:]*: /, ""); print; exit}' "plans/$1/.run.lock/owner"; }
rec_set() {  # <ID> <key> <value>: what a crash, a resume or another host leaves behind
  K="$2:" V="$3" awk '$1 == ENVIRON["K"] {print ENVIRON["K"] " " ENVIRON["V"]; next} {print}' \
    "plans/$1/.run.lock/owner" > "$SB/rec.tmp" && mv "$SB/rec.tmp" "plans/$1/.run.lock/owner"
}
rec_del() {  # <ID> <key>: drop a key, e.g. machine_h, to get a 1.13.0 record (host decides "this machine")
  K="$2:" awk '$1 != ENVIRON["K"]' "plans/$1/.run.lock/owner" > "$SB/rec.tmp" && mv "$SB/rec.tmp" "plans/$1/.run.lock/owner"
}
rec_add() { printf '%s\n' "$2" >> "plans/$1/.run.lock/owner"; }   # <ID> <line>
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
run as_b ps_ stub K1 needs-info "x"; assert_eq "$CODE" "10" "stub"
run as_b ps_ unstub K1; assert_eq "$CODE" "10" "unstub"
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
rec_set K1 host elsewhere.example; rec_set K1 pid "$DEAD"; rec_del K1 machine_h   # a 1.13.0 record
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
# m5: it may be a build being claimed, so holds-build lists it (the cap and the guard count it).
run as_a ps_ holds-build; assert_eq "$OUT/$CODE" "K1 unknown unknown unknown/0" "young: holds-build lists it as unknown"
touch -t 202001010000 plans/K1/.run.lock
run as_a ps_ claimed K1; assert_eq "$OUT" "dead unknown" "old: dead"
run as_a ps_ holds-build; assert_eq "$OUT/$CODE" "/0" "old: dead, holds-build drops it"
run as_a ps_ claim K1 build; assert_eq "$CODE" "0"; assert_contains "$OUT" "took over a dead claim from unknown"
assert_eq "$(rec K1 session)" "$SID_A" "record written"
as_a ps_ release K1 >/dev/null
mkdir plans/K1/.run.lock; printf 'garbage\n' > plans/K1/.run.lock/owner; touch -t 202001010000 plans/K1/.run.lock
# 1.14.0 (D4): a non-empty record that does not parse is unknown at any age, never dead.
run as_b ps_ claim K1 plan; assert_eq "$CODE" "10" "an old malformed record is not taken over"
assert_eq "$(cat plans/K1/.run.lock/owner)" "garbage" "record kept"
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
mk K5; as_b ps_ claim K5 build >/dev/null; rec_set K5 host elsewhere.example; rec_del K5 machine_h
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
rec_del H1 machine_h                        # in a 1.13.0 record, which has no machine id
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
as_b ps_ claim H1 build >/dev/null; rec_set H1 host renamed-host.example; rec_del H1 machine_h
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

t "1.26.1: a process table that cannot be read never makes a live claim dead (no takeover)"
# A `ps` shim that fails (or prints nothing) for the start-time read of one pid and passes every other call through:
# what a loaded machine does now and then. The holder still runs (kill -0), so its claim stays live: exit 10.
REAL_PS="$(command -v ps)"; mkdir "$SB/psbin"
new_holder; PID_L="$HOLDER"; new_holder; PID_T="$HOLDER"
cat > "$SB/psbin/ps" <<SHIM
#!/bin/sh
case "\$*" in *lstart*"$PID_L"*) [ "\${PS_SHIM_MODE:-fail}" = empty ] && exit 0; exit 1 ;; esac
exec "$REAL_PS" "\$@"
SHIM
chmod +x "$SB/psbin/ps"
mk U1; ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_L" CLAUDE_CODE_SESSION_ID="llll-live" "$BASH" "$PS" claim U1 build >/dev/null
for mode in fail empty; do
  run env PATH="$SB/psbin:$PATH" PS_SHIM_MODE="$mode" ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_T" CLAUDE_CODE_SESSION_ID="tttt-taker" "$BASH" "$PS" claim U1 build
  assert_eq "$CODE" "10" "ps $mode on a live holder: refused, not taken over"
  assert_contains "$ERR" "another session holds U1" "ps $mode: the refusal names the claim"
  assert_eq "$(rec U1 session)" "llll-live" "ps $mode: the holder's record is untouched"
  run env PATH="$SB/psbin:$PATH" PS_SHIM_MODE="$mode" ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_T" CLAUDE_CODE_SESSION_ID="tttt-taker" "$BASH" "$PS" claimed U1
  assert_eq "$OUT" "live $(rec U1 run) $HOST" "ps $mode: claimed says live"
done
# A process that is really gone is still dead, with the shim on the path (its read fails and kill -0 fails too).
rec_set U1 pid "$DEAD"
run env PATH="$SB/psbin:$PATH" ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_T" CLAUDE_CODE_SESSION_ID="tttt-taker" "$BASH" "$PS" claim U1 build
assert_eq "$CODE" "0" "a gone process is still taken over"
assert_contains "$OUT" "took over a dead claim" "a gone process: dead"
ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_T" CLAUDE_CODE_SESSION_ID="tttt-taker" "$BASH" "$PS" release U1 >/dev/null

t "20 sessions race for one plan: exactly one wins, the rest get exit 10"
mk R1
RACERS=(); i=0
while [ "$i" -lt 20 ]; do new_holder; RACERS+=("$HOLDER"); i=$((i + 1)); done
RACE="$SB/race"; mkdir "$RACE"; RPIDS=()
i=0
for p in "${RACERS[@]}"; do
  ( ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$p" CLAUDE_CODE_SESSION_ID="race-$i-session" "$BASH" "$PS" claim R1 build >"$RACE/$i.out" 2>&1
    echo $? > "$RACE/$i.rc" ) &
  RPIDS+=($!); i=$((i + 1))
done
for p in "${RPIDS[@]}"; do wait "$p"; done
wins=0; refused=0; winner=""
for f in "$RACE"/*.rc; do
  case "$(cat "$f")" in 0) wins=$((wins + 1)); winner="${f%.rc}" ;; 10) refused=$((refused + 1)) ;; esac
done
race_dump() { local f; for f in "$RACE"/*.rc; do printf '  racer %s: exit %s: %s\n' "$(basename "$f" .rc)" "$(cat "$f")" "$(tr '\n' ' ' < "${f%.rc}.out")"; done; }
assert_eq "$wins/$refused" "1/19" "one winner, 19 refused$([ "$wins/$refused" = 1/19 ] || { echo; race_dump; })"
assert_contains "$(cat "$winner.out")" "claimed R1 for build" "the winner claimed"
assert_eq "$(rec R1 session)" "race-$(basename "$winner")-session" "the record is the winner's"
assert_eq "$(ls -A plans/R1/.run.lock)" "owner" "one record, no temp files"

t "20 sessions race to take over one dead claim: exactly one takes it"
mk R2; as_a ps_ claim R2 build >/dev/null; rec_set R2 pid "$DEAD"; rec_set R2 session "dddd4444-dead"
rm -rf "$RACE"; mkdir "$RACE"; RPIDS=(); i=0
for p in "${RACERS[@]}"; do
  ( ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$p" CLAUDE_CODE_SESSION_ID="take-$i-session" "$BASH" "$PS" claim R2 build >"$RACE/$i.out" 2>&1
    echo $? > "$RACE/$i.rc" ) &
  RPIDS+=($!); i=$((i + 1))
done
for p in "${RPIDS[@]}"; do wait "$p"; done
wins=0; refused=0; winner=""
for f in "$RACE"/*.rc; do
  case "$(cat "$f")" in 0) wins=$((wins + 1)); winner="${f%.rc}" ;; 10) refused=$((refused + 1)) ;; esac
done
assert_eq "$wins/$refused" "1/19" "one taker, 19 refused$([ "$wins/$refused" = 1/19 ] || { echo; race_dump; })"
assert_contains "$(cat "$winner.out")" "took over a dead claim from" "the winner took it over"
assert_eq "$(rec R2 session)" "take-$(basename "$winner")-session" "the record is the taker's"
assert_eq "$(ls -A plans/R2/.run.lock)" "owner" "one record, no owner.next, reap or temp files"

# ---- 1.14.0: the record format (D4, D5, the port key), claim_each and claim_set_fields port= -------

# This machine's id, found the way session-lib.sh finds it; empty when there is none. MACHINE_H is the
# form a record keeps since 1.16.0: 32 hex digits of the SHA-256 of "asdlc-machine:" + the id.
MACHINE="$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '$2 == "IOPlatformUUID" {print $4; exit}')"
[ -n "$MACHINE" ] || MACHINE="$(head -n 1 /etc/machine-id 2>/dev/null)"
mhash() {
  if command -v sha256sum >/dev/null 2>&1; then printf 'asdlc-machine:%s' "$1" | sha256sum
  else printf 'asdlc-machine:%s' "$1" | shasum -a 256; fi | cut -c1-32
}
MACHINE_H=""; [ -z "$MACHINE" ] || MACHINE_H="$(mhash "$MACHINE")"
# A driver that sources the libraries as the scripts do, to call claim-lib functions directly.
cat > "$SB/drv.sh" <<'DRV'
set -euo pipefail
. "$ASDLC_LIBDIR/plan-lib.sh"; . "$ASDLC_LIBDIR/claim-lib.sh"
plan="caller-plan"   # the caller's own $plan: no helper may change it
show() { echo "$1 $CL_STATE ${CL_PORT:--} $plan"; }
stop7() { echo "$1"; return 7; }
case "$1" in
  # claim_set_fields <plan> port=<n> (claim_set_port, its 1.14 wrapper, is gone in 1.16.0).
  setport) rc=0; claim_set_fields "${2-}" "port=${3-}" || rc=$?; echo "rc=$rc plan=$plan" ;;
  has) if declare -F "$2" >/dev/null; then echo "defined"; else echo "not defined"; fi ;;
  keep) R_KEY="K-1"; R_TREE="/t/w"; rc=0; claim_keep "${@:2}" || rc=$?
        echo "rc=$rc ${CL_KEEP[*]+${CL_KEEP[*]}}" ;;
  mhash) asdlc_machine_hash "$2" || echo "rc=$?" ;;
  # D10 (1.16.0): every mv, ln and rm a takeover (or a reap) makes is wrapped. After each one, the
  # hook records whether the lock still has a non-empty owner record and what another process
  # (plan-state.sh claimed, with no session) sees at that moment, so a missing owner at any step
  # shows in the log. Deterministic: the hooks run in line, between the steps, with no wait.
  take|reaphook)
        verb="$1"; plan="$2"; claim_paths; HAVE_ME=0; if claim_me; then HAVE_ME=1; fi; claim_state
        hook() {
          local o r
          if [ ! -d "$CL_DIR" ]; then o="lock gone"
          elif [ -f "$CL_DIR/owner" ] && [ ! -L "$CL_DIR/owner" ]; then
            if [ -s "$CL_DIR/owner" ]; then o="owner present"; else o="owner empty"; fi
          else o="owner absent"; fi
          r="$(env -u CLAUDE_PID -u ASDLC_TEST_FIXTURE_CHECK ASDLC_SESSION_COMM=asdlc-no-such-process \
               "$BASH" "$ASDLC_LIBDIR/plan-state.sh" claimed "$plan" 2>&1 | cut -d' ' -f1-2)"
          echo "$1: $o; reader: $r" >> "$ASDLC_HOOK_LOG"
        }
        mv() { local rc=0; command mv "$@" || rc=$?; hook mv; return "$rc"; }
        ln() { local rc=0; command ln "$@" || rc=$?; hook ln; return "$rc"; }
        rm() { local rc=0; command rm "$@" || rc=$?; hook rm; return "$rc"; }
        rc=0
        if [ "$verb" = take ]; then claim_takeover "$3" || rc=$?; else claim_reap || rc=$?; fi
        unset -f mv ln rm; echo "rc=$rc" ;;
  setfields) shift; rc=0; claim_set_fields "$@" || rc=$?; echo "rc=$rc plan=$plan" ;;
  record) shift; claim_me; rc=0; claim_record "$@" || rc=$?; echo "rc=$rc" ;;
  # D10: claim_remove is wrapped to report, at the moment a reap removes the lock, whether the owner
  # placeholder is there and what a reader sees then.
  reap) plan="$2"; claim_paths; HAVE_ME=0; if claim_me; then HAVE_ME=1; fi; claim_state
        eval "real_claim_remove() $(declare -f claim_remove | sed 1d)"
        claim_remove() {
          if [ -f "$CL_DIR/owner" ] && [ ! -L "$CL_DIR/owner" ]; then
            echo "during: owner present, $(wc -c < "$CL_DIR/owner" | tr -d ' ') bytes"
          else echo "during: owner absent"; fi
          claim_state; echo "during: $CL_STATE"
          real_claim_remove
        }
        rc=0; claim_reap || rc=$?; echo "rc=$rc"
        if [ -e "$CL_DIR" ]; then echo "after: lock left"; else echo "after: lock gone"; fi ;;
  # D8: a plan writer's shape: claim_guard, the temp file, the hook "$@" (another session acting
  # meanwhile), claim_guard_final, then the mv.
  guardfinal) plan="$2"; shift 2
        claim_guard
        otmp="$(dirname "$plan")/.final.tmp.$$"; echo "new content" > "$otmp"
        "$@" >/dev/null 2>&1 || true
        claim_guard_final
        mv "$otmp" "$plan"; otmp=""; echo "written" ;;
  each) rc=0; claim_each show "${2:-plans}" || rc=$?; echo "rc=$rc plan=$plan" ;;
  each-stop) rc=0; claim_each stop7 || rc=$?; echo "rc=$rc" ;;
  state) plan="$2"; claim_paths; HAVE_ME=0; if claim_me; then HAVE_ME=1; fi; claim_state
         echo "$CL_STATE port=${CL_PORT:--} machine=${CL_MACHINE:--} malformed=$CL_MALFORMED key=${CL_KEY:--} tree=${CL_TREE:--}" ;;
esac
DRV
drv() { ASDLC_LIBDIR="$SHARED" "$BASH" "$SB/drv.sh" "$@"; }
mk_owner() { mkdir -p "plans/$1/.run.lock"; printf '%s' "$2" > "plans/$1/.run.lock/owner"; }
for k in R1 R2; do as_a ps_ force-release "$k" >/dev/null; done   # the racers' claims

t "D4: a non-empty record that does not parse stays unknown after the grace; only force-release clears it"
mk M1
for bad in 'garbage' 'session: x
pid: 1' "$(printf 'session: %s\npid: %s\nlstart: %s\nhost: %s\npurpose: deploy\nrun: x@y\nsince: 2026-01-01T00:00:00Z' "$SID_B" "$PID_B" "$(lstart_of "$PID_B")" "$HOST")" \
           "$(printf 'session: %s\npid: %s\nlstart: %s\nhost: %s\npurpose: build\nrun: x@y\nsince: 2026-01-01T00:00:00Z\npid: %s' "$SID_B" "$PID_B" "$(lstart_of "$PID_B")" "$HOST" "$PID_B")" \
           '   ' '
'; do
  rm -rf plans/M1; mk_owner M1 "$bad"; touch -t 202001010000 plans/M1/.run.lock
  cp plans/M1/.run.lock/owner "$SB/m1.owner"
  run as_a ps_ claimed M1; assert_eq "$OUT/$CODE" "live unknown unknown/0" "claimed: unknown (shown live) [$bad]"
  run as_a ps_ claim M1 build; assert_eq "$CODE" "10" "claim refused [$bad]"
  assert_contains "$ERR" "cannot read" "the refusal says the record cannot be read [$bad]"
  run as_a ps_ log M1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "writes refused [$bad]"
  run as_a ps_ release M1; assert_eq "$CODE" "10" "release refused [$bad]"
  cmp -s plans/M1/.run.lock/owner "$SB/m1.owner" && ok || nok "the record changed [$bad]"
done
rm -rf plans/M1; mkdir -p plans/M1/.run.lock/owner; touch -t 202001010000 plans/M1/.run.lock
run as_a ps_ claim M1 build; assert_eq "$CODE" "10" "an owner that is a directory: unknown too"
run as_a ps_ force-release M1; assert_eq "$CODE/$OUT" "0/force-released M1 (was unknown unknown unknown)" "force-release clears it"
[ ! -e plans/M1/.run.lock ] && ok || nok "force-release left the lock"
mk_owner M1 'garbage'; touch -t 202001010000 plans/M1/.run.lock
as_b ps_ claim M1 build >/dev/null 2>&1; run as_a ps_ holds-build; assert_eq "$OUT/$CODE" "/0" "holds-build skips it"
rm -rf plans/M1

t "D4: only a missing or empty owner (or 1.13.0's reap placeholder) is dead after the grace"
mk_owner M1 ''; run as_a ps_ claim M1 build; assert_eq "$CODE" "10" "an empty owner, young: unknown"
touch -t 202001010000 plans/M1/.run.lock
run as_a ps_ claimed M1; assert_eq "$OUT" "dead unknown" "an empty owner, old: dead"
run as_a ps_ claim M1 build; assert_contains "$OUT" "took over a dead claim from unknown" "and taken over"
as_a ps_ release M1 >/dev/null
mk_owner M1 'reaping: 4242'; touch -t 202001010000 plans/M1/.run.lock
run as_a ps_ claim M1 build; assert_contains "$OUT" "took over a dead claim from unknown" "a 1.13.0 reap placeholder, old: dead"
as_a ps_ release M1 >/dev/null

t "unknown keys are ignored; known optional keys are read"
mk U1; as_b ps_ claim U1 build >/dev/null
printf 'future: anything at all\nzz-later: 1\n' >> plans/U1/.run.lock/owner
run as_a ps_ claimed U1; assert_eq "$OUT" "live $(rec U1 run) $HOST" "another session: still live"
run as_b ps_ claimed U1; assert_eq "$OUT" "mine" "the holder: still mine"
run as_a ps_ claim U1 build; assert_eq "$CODE" "10" "still refused"
printf 'port: 8123\n' >> plans/U1/.run.lock/owner
run as_b drv state plans/U1.plan.md; assert_contains "$OUT" "mine port=8123" "port is read (CL_PORT)"
as_b ps_ release U1 >/dev/null

t "1.16.0: the record carries this machine's id hashed (machine_h), never the raw id"
assert_eq "$(drv mhash x)" "d5afc52026381c2e49db8574469cd120" "machine_h: 32 hex digits of sha256(asdlc-machine:<id>)"
assert_eq "$(drv mhash '')" "rc=1" "no id, no hash"
mk D1; as_a ps_ claim D1 build >/dev/null
if [ -n "$MACHINE" ]; then
  assert_eq "$(rec D1 machine_h)" "$MACHINE_H" "machine_h is this machine's hashed id"
  assert_eq "$(grep -c '^machine:' plans/D1/.run.lock/owner)" "0" "no raw machine key"
  assert_eq "$(grep -cF -- "$MACHINE" plans/D1/.run.lock/owner)" "0" "the raw id is nowhere in the record"
else
  echo "  note: no machine id on this host; the machine cases below test the host fallback only"
fi
mkdir -p "$SB/bin-fake"; printf '#!/bin/sh\necho "  \\"IOPlatformUUID\\" = \\"FAKE-0000-UUID\\""\n' > "$SB/bin-fake/ioreg"
mkdir -p "$SB/bin-odd"; printf '#!/bin/sh\necho "  \\"IOPlatformUUID\\" = \\"has space\\""\n' > "$SB/bin-odd/ioreg"
mkdir -p "$SB/bin-none"; printf '#!/bin/sh\nexit 0\n' > "$SB/bin-none/ioreg"
chmod +x "$SB"/bin-*/ioreg
# No SHA-256 tool that works: every one prints garbage, so no machine_h is written.
mkdir -p "$SB/bin-nohash"; cp "$SB/bin-fake/ioreg" "$SB/bin-nohash/ioreg"
for c in sha256sum shasum openssl; do printf '#!/bin/sh\necho garbage\n' > "$SB/bin-nohash/$c"; done
chmod +x "$SB"/bin-nohash/*
as_a ps_ release D1 >/dev/null
run as_a env PATH="$SB/bin-fake:$PATH" "$BASH" "$PS" claim D1 build; assert_eq "$CODE" "0"
if [ ! -f /etc/machine-id ]; then
  assert_eq "$(rec D1 machine_h)" "$(mhash FAKE-0000-UUID)" "the hashed IOPlatformUUID from ioreg"
  assert_eq "$(grep -c -e '^machine:' -e 'FAKE-0000-UUID' plans/D1/.run.lock/owner)" "0" "the raw id is not written"
fi
as_a ps_ force-release D1 >/dev/null
run as_a env PATH="$SB/bin-odd:$PATH" "$BASH" "$PS" claim D1 build; assert_eq "$CODE" "0"
if [ ! -f /etc/machine-id ]; then
  assert_eq "$(grep -c '^machine' plans/D1/.run.lock/owner)" "0" "an odd id is left out, not mangled"
fi
as_a ps_ force-release D1 >/dev/null
run as_a env PATH="$SB/bin-nohash:$PATH" "$BASH" "$PS" claim D1 build; assert_eq "$CODE" "0"
if [ ! -f /etc/machine-id ]; then
  assert_eq "$(grep -c '^machine' plans/D1/.run.lock/owner)" "0" "no working SHA-256 tool: no machine key at all"
fi
as_a ps_ force-release D1 >/dev/null
mkdir -p "$SB/bin-badsha"; printf '#!/bin/sh\necho garbage\n' > "$SB/bin-badsha/sha256sum"; chmod +x "$SB/bin-badsha/sha256sum"
run env PATH="$SB/bin-badsha:$PATH" ASDLC_LIBDIR="$SHARED" "$BASH" "$SB/drv.sh" mhash x
assert_eq "$OUT" "d5afc52026381c2e49db8574469cd120" "a tool that prints garbage is passed over for the next one"

if [ -n "$MACHINE" ]; then
t "D5: with both machine ids, the machine decides: a renamed host is still this machine"
as_b ps_ claim D1 build >/dev/null; rec_set D1 host renamed-host.example
run as_a ps_ claimed D1; assert_eq "$OUT" "live $(rec D1 run) renamed-host.example" "another session's live claim: live, not other-host"
run as_a ps_ claim D1 build; assert_eq "$CODE" "10" "refused as live"
assert_not_contains "$ERR" "another host" "not called another host"
run as_b ps_ claimed D1; assert_eq "$OUT" "mine" "the holder: mine"
rec_set D1 pid "$DEAD"
run as_a ps_ claimed D1; assert_eq "$OUT" "dead $(rec D1 run)" "its process gone: dead (a 1.13.0 record would be other-host)"
run as_a ps_ claim D1 build; assert_contains "$OUT" "took over a dead claim from" "taken over"
assert_eq "$(rec D1 machine_h)|$(grep -c '^machine:' plans/D1/.run.lock/owner)" "$MACHINE_H|0" "the takeover writes machine_h"
as_a ps_ release D1 >/dev/null

t "D5: with both machine ids, another machine is other-host even under the same host name"
as_b ps_ claim D1 build >/dev/null; rec_set D1 machine_h 0123456789abcdef0123456789abcdef; rec_set D1 pid "$DEAD"
run as_a ps_ claimed D1; assert_eq "$OUT" "other-host $(rec D1 run) $HOST" "same host name, other machine: other-host"
run as_a ps_ claim D1 build; assert_eq "$CODE" "10" "never taken over"; assert_contains "$ERR" "another host"
run as_a ps_ log D1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "writes refused"
run as_a ps_ holds-build; assert_eq "$OUT" "D1 other-host $(rec D1 run) $HOST" "holds-build lists it as other-host"
as_a ps_ force-release D1 >/dev/null
as_a ps_ claim D1 build >/dev/null; rec_set D1 machine_h 0123456789abcdef0123456789abcdef
run as_a ps_ claimed D1; assert_eq "$OUT" "mine" "this session's own live record under another machine id: mine"
run as_b ps_ claimed D1; assert_contains "$OUT" "other-host " "to another session: other-host"
as_a ps_ release D1 >/dev/null

t "1.16.0: a 1.14 or 1.15 record (raw machine) is compared raw, like with like; a rewrite hashes it"
as_b ps_ claim D1 build >/dev/null; rec_del D1 machine_h; rec_add D1 "machine: $MACHINE"
rec_set D1 host renamed-host.example
run as_a ps_ claimed D1; assert_eq "$OUT" "live $(rec D1 run) renamed-host.example" "this machine's raw id: this machine, live"
rec_set D1 machine OTHER-MACHINE-0001
run as_a ps_ claimed D1; assert_eq "$OUT" "other-host $(rec D1 run) renamed-host.example" "another raw id: other-host"
rec_set D1 machine "$MACHINE"; rec_add D1 "machine_h: 0123456789abcdef0123456789abcdef"
run as_a ps_ claimed D1; assert_contains "$OUT" "other-host " "both keys: machine_h decides (it says another machine)"
as_a ps_ force-release D1 >/dev/null
as_a ps_ claim D1 build >/dev/null; rec_del D1 machine_h; rec_add D1 "machine: $MACHINE"
run as_a drv setport plans/D1.plan.md 8130; assert_eq "$OUT" "rc=0 plan=caller-plan" "a rewrite of the 1.15 record"
assert_eq "$(rec D1 machine_h)|$(grep -c '^machine:' plans/D1/.run.lock/owner)" "$MACHINE_H|0" "it now holds machine_h, not the raw id"
as_a ps_ release D1 >/dev/null

t "D5: a 1.13.0 record (no machine) is judged by host"
as_b ps_ claim D1 build >/dev/null; rec_del D1 machine_h; rec_set D1 pid "$DEAD"
run as_a ps_ claimed D1; assert_eq "$OUT" "dead $(rec D1 run)" "same host, process gone: dead"
rec_set D1 host elsewhere.example
run as_a ps_ claimed D1; assert_eq "$OUT" "other-host $(rec D1 run) elsewhere.example" "another host: other-host"
as_a ps_ force-release D1 >/dev/null
if [ ! -f /etc/machine-id ]; then
  as_b ps_ claim D1 build >/dev/null; rec_set D1 host elsewhere.example
  run as_a env PATH="$SB/bin-none:$PATH" "$BASH" "$PS" claimed D1
  assert_eq "$OUT" "other-host $(rec D1 run) elsewhere.example" "a reader with no machine id: judged by host"
  as_a ps_ force-release D1 >/dev/null
fi
fi

t "claim_set_fields port=: only this session's own claim; the rest of the record stays; written whole"
mk P1
run as_a drv setport plans/P1.plan.md 8123; assert_eq "$OUT" "rc=10 plan=caller-plan" "not claimed: 10"
[ ! -e plans/P1 ] && ok || nok "set-port created a claim"
as_a ps_ claim P1 build >/dev/null; rec_set P1 since 2026-01-02T03:04:05Z
cp plans/P1/.run.lock/owner "$SB/p1.before"
run as_b drv setport plans/P1.plan.md 8123; assert_eq "$OUT" "rc=10 plan=caller-plan" "another session's claim: 10"
cmp -s plans/P1/.run.lock/owner "$SB/p1.before" && ok || nok "another session's set-port changed the record"
for bad in 0 65536 123456 abc '' 08123 '81 23'; do
  run as_a drv setport plans/P1.plan.md "$bad"; assert_eq "$OUT" "rc=2 plan=caller-plan" "bad port [$bad]: 2"
done
run as_a drv setport plans/P1.plan.md; assert_eq "$OUT" "rc=2 plan=caller-plan" "no port: 2"
run as_a drv setport P1 8123; assert_eq "$OUT" "rc=2 plan=caller-plan" "not a .plan.md path: 2"
run env -u CLAUDE_PID ASDLC_SESSION_COMM=asdlc-no-such-process CLAUDE_CODE_SESSION_ID="$SID_A" \
  ASDLC_LIBDIR="$SHARED" "$BASH" "$SB/drv.sh" setport plans/P1.plan.md 8123
assert_eq "$OUT" "rc=2 plan=caller-plan" "no session: 2"
cmp -s plans/P1/.run.lock/owner "$SB/p1.before" && ok || nok "a refused set-port changed the record"
run as_a drv setport plans/P1.plan.md 8123; assert_eq "$OUT" "rc=0 plan=caller-plan" "mine: 0, the caller's plan untouched"
assert_eq "$(rec P1 port)" "8123" "port recorded"
for k in session pid lstart host machine_h purpose run since; do
  assert_eq "$(rec P1 "$k")" "$(K="$k:" awk '$1 == ENVIRON["K"] {sub(/^[^:]*: /, ""); print; exit}' "$SB/p1.before")" "$k kept"
done
run as_a drv setport plans/P1.plan.md 65535; assert_eq "$OUT" "rc=0 plan=caller-plan" "again"
assert_eq "$(grep -c '^port:' plans/P1/.run.lock/owner)/$(rec P1 port)" "1/65535" "replaced, one port line"
assert_eq "$(ls -A plans/P1/.run.lock)" "owner" "no temp file left"
run as_a ps_ claimed P1; assert_eq "$OUT" "mine" "still mine"
run as_b ps_ claimed P1; assert_eq "$OUT" "live $(rec P1 run) $HOST" "still live to another session"
run as_a ps_ claim P1 plan; assert_eq "$(rec P1 purpose)/$(rec P1 port)" "plan/65535" "a purpose change keeps the port"
as_a ps_ claim P1 build >/dev/null
rec_set P1 pid "$DEAD"
run as_a drv setport plans/P1.plan.md 8200; assert_eq "$OUT" "rc=10 plan=caller-plan" "resumable (not yet taken back): 10"
run as_a ps_ claim P1 build; assert_contains "$OUT" "resumed claim" "resumed"
assert_eq "$(rec P1 port)" "65535" "a resumed claim keeps its port"
run as_b drv setport plans/P1.plan.md 8200; assert_eq "$OUT" "rc=10 plan=caller-plan" "resumed claim, other session: 10"
as_a ps_ release P1 >/dev/null
as_b ps_ claim P1 build >/dev/null; rec_set P1 pid "$DEAD"
run as_a drv setport plans/P1.plan.md 8200; assert_eq "$OUT" "rc=10 plan=caller-plan" "another session's dead claim: 10"
as_a ps_ force-release P1 >/dev/null
mk_owner P1 'garbage'
run as_a drv setport plans/P1.plan.md 8200; assert_eq "$OUT/$(cat plans/P1/.run.lock/owner)" "rc=10 plan=caller-plan/garbage" "unknown: 10"
rm -rf plans/P1

t "a die inside a claim-lib writer keeps its exit code: the EXIT trap reads an initialised otmp (1.14.1)"
# claim_set_fields dies 2 (claim_state) when the lock is swapped for a symbolic link after it was
# claimed. A bare `local otmp` left the variable unset, so plan-lib.sh's trap aborted under set -u
# ("otmp: unbound variable") and the exit code became 1. Run under every bash found: this one,
# /bin/bash, and a bash 4 or later (Linux CI; Homebrew on macOS), where an unset local is the rule.
mk Q1; as_a ps_ claim Q1 build >/dev/null
mv plans/Q1/.run.lock "$SB/q1-lock.real"; ln -s "$SB/q1-lock.real" plans/Q1/.run.lock
bashes=""; bash4=""
for b in "$BASH" /bin/bash "$(command -v bash 2>/dev/null || true)" /opt/homebrew/bin/bash /usr/local/bin/bash; do
  [ -n "$b" ] && [ -x "$b" ] || continue
  case " $bashes " in *" $b "*) continue ;; esac
  bashes="$bashes $b"
  v="$("$b" -c 'echo "${BASH_VERSINFO[0]}"' 2>/dev/null || true)"
  case "$v" in ''|*[!0-9]*) ;; *) if [ "$v" -ge 4 ]; then bash4="$bash4 $b"; fi ;; esac
  run env CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" ASDLC_LIBDIR="$SHARED" "$b" "$SB/drv.sh" setport plans/Q1.plan.md 8123
  assert_eq "$CODE" "2" "exit 2, not 1 (under $b, bash $v)"
  assert_not_contains "$ERR" "unbound variable" "the trap ran clean (under $b)"
  assert_contains "$ERR" "is not a plain directory" "the die's own message (under $b)"
done
if [ -z "$bash4" ]; then
  echo "  note: SKIPPED the bash 4+ run of the otmp trap case: no bash 4 or later found (tried \$BASH, /bin/bash, command -v bash, /opt/homebrew/bin/bash, /usr/local/bin/bash); ran under:$bashes"
fi
rm plans/Q1/.run.lock; mv "$SB/q1-lock.real" plans/Q1/.run.lock
assert_eq "$(rec Q1 session)" "$SID_A" "the claim is untouched"
as_a ps_ release Q1 >/dev/null; rm -rf plans/Q1 plans/Q1.plan.md

# ---- 1.15.0: key and tree, a malformed optional key, claim_set_fields, D8, D10 ------------------

t "a malformed optional key is ignored: the record still reads, as if the key were absent (1.15.0)"
mk O1; as_b ps_ claim O1 build >/dev/null
for k in machine machine_h port key tree; do rec_del O1 "$k"; done
cp plans/O1/.run.lock/owner "$SB/o1.base"
for l in "port: 99999" "port: 0" "port: 8123x" "key: bad key" "key: -lead" "key: $(printf 'k%.0s' $(seq 1 129))" \
         "tree: relative/path" "tree: " "tree: /a$(printf '\t')b" "machine: has space" "machine: "; do
  cp "$SB/o1.base" plans/O1/.run.lock/owner; printf '%s\n' "$l" >> plans/O1/.run.lock/owner
  run as_a ps_ claimed O1; assert_eq "$OUT" "live $(rec O1 run) $HOST" "another session: still live [$l]"
  run as_b drv state plans/O1.plan.md
  assert_eq "$OUT" "mine port=- machine=- malformed=0 key=- tree=-" "the holder: mine, the bad key empty [$l]"
done
for k in "port: 8123" "key: O1" "tree: /x/y" "machine: M-1"; do
  cp "$SB/o1.base" plans/O1/.run.lock/owner; printf '%s\n%s\n' "$k" "$k" >> plans/O1/.run.lock/owner
  run as_b drv state plans/O1.plan.md
  assert_eq "$OUT" "mine port=- machine=- malformed=0 key=- tree=-" "an optional key given twice is dropped [$k]"
done
cp "$SB/o1.base" plans/O1/.run.lock/owner; printf 'key: O1-s2\ntree: /x/y: z\nport: 8123\n' >> plans/O1/.run.lock/owner
run as_b drv state plans/O1.plan.md
assert_eq "$OUT" "mine port=8123 machine=- malformed=0 key=O1-s2 tree=/x/y: z" "well-formed key and tree are read (CL_KEY, CL_TREE)"
cp "$SB/o1.base" plans/O1/.run.lock/owner; printf 'session: %s\n' "$SID_B" >> plans/O1/.run.lock/owner
run as_a ps_ claimed O1; assert_eq "$OUT" "live unknown unknown" "a required key given twice: still unreadable"
as_a ps_ force-release O1 >/dev/null

t "claim_record: named arguments (1.15.0)"
run as_a drv record "$SB/r.out" purpose=build port=8100 key=K-1 tree=/t/w since=2026-01-02T03:04:05Z
assert_eq "$OUT" "rc=0" "exit"
assert_eq "$(grep -v -e '^machine_h: ' "$SB/r.out" | cut -d: -f1 | tr '\n' ' ')" "session pid lstart host purpose run since port key tree " "the keys, in order"
assert_eq "$(sed -n 's/^since: //p; s/^port: //p; s/^key: //p; s/^tree: //p' "$SB/r.out" | tr '\n' ' ')" "2026-01-02T03:04:05Z 8100 K-1 /t/w " "the values"
run as_a drv record "$SB/r.out" purpose=plan port= key=
assert_eq "$OUT|$(grep -c -e '^port:' -e '^key:' -e '^tree:' "$SB/r.out")" "rc=0|0" "an empty value leaves its key out"
assert_contains "$(sed -n 's/^since: //p' "$SB/r.out")" "T" "since defaults to now"
rm -f "$SB/r.out"
run as_a drv record "$SB/r.out" purpose=build bogus=1; assert_eq "$OUT" "rc=2" "an unknown name: 2"
run as_a drv record "$SB/r.out" port=8100; assert_eq "$OUT" "rc=2" "no purpose: 2"
[ ! -e "$SB/r.out" ] && ok || nok "a refused record wrote the file"

t "claim_set_fields: port, key and tree; every known key kept; bad input refused (1.15.0)"
mk F1; as_a ps_ claim F1 build >/dev/null; rec_set F1 since 2026-01-02T03:04:05Z
run as_a drv setfields plans/F1.plan.md key=F1 tree=/abs/wt; assert_eq "$OUT" "rc=0 plan=caller-plan" "key and tree"
assert_eq "$(rec F1 key)|$(rec F1 tree)|$(grep -c '^port:' plans/F1/.run.lock/owner)" "F1|/abs/wt|0" "recorded, no port yet"
run as_a drv setport plans/F1.plan.md 8124; assert_eq "$OUT" "rc=0 plan=caller-plan" "port alone"
assert_eq "$(rec F1 port)|$(rec F1 key)|$(rec F1 tree)" "8124|F1|/abs/wt" "port alone keeps key and tree"
run as_a drv setfields plans/F1.plan.md "tree=/abs/other wt"; assert_eq "$OUT" "rc=0 plan=caller-plan" "a tree with a space"
assert_eq "$(rec F1 port)|$(rec F1 key)|$(rec F1 tree)" "8124|F1|/abs/other wt" "only the named key changes"
run as_a drv setfields plans/F1.plan.md port=8125 key=F1-s2 tree=/abs/wt
assert_eq "$(rec F1 port)|$(rec F1 key)|$(rec F1 tree)" "8125|F1-s2|/abs/wt" "all three at once"
for k in session pid lstart host purpose run since; do assert_eq "$(grep -c "^$k: " plans/F1/.run.lock/owner)" "1" "$k kept, once"; done
assert_eq "$(rec F1 since)" "2026-01-02T03:04:05Z" "since kept"
assert_eq "$(ls -A plans/F1/.run.lock)" "owner" "no temp file left"
cp plans/F1/.run.lock/owner "$SB/f1.before"
for bad in "" nope=1 keyonly "key=bad key" key= "key=-x" "key=$(printf 'k%.0s' $(seq 1 129))" tree=relative tree= \
           "tree=/a$(printf '\t')b" port=0 port=65536 "key=A key=B"; do
  # shellcheck disable=SC2086
  if [ "$bad" = "key=A key=B" ]; then run as_a drv setfields plans/F1.plan.md key=A key=B
  elif [ -z "$bad" ]; then run as_a drv setfields plans/F1.plan.md
  else run as_a drv setfields plans/F1.plan.md "$bad"; fi
  assert_eq "$OUT" "rc=2 plan=caller-plan" "bad input [$bad]: 2"
done
run as_a drv setfields P1 key=x; assert_eq "$OUT" "rc=2 plan=caller-plan" "not a .plan.md path: 2"
run as_b drv setfields plans/F1.plan.md key=x; assert_eq "$OUT" "rc=10 plan=caller-plan" "another session's claim: 10"
cmp -s plans/F1/.run.lock/owner "$SB/f1.before" && ok || nok "a refused claim_set_fields changed the record"

t "plan-state.sh claim keeps key and tree on a purpose change and a resume; a dead takeover drops them"
run as_a ps_ claim F1 plan; assert_contains "$OUT" "purpose now plan"
assert_eq "$(rec F1 purpose)|$(rec F1 port)|$(rec F1 key)|$(rec F1 tree)" "plan|8125|F1-s2|/abs/wt" "a purpose change keeps them"
as_a ps_ claim F1 build >/dev/null
assert_eq "$(rec F1 key)|$(rec F1 tree)" "F1-s2|/abs/wt" "and back"
rec_set F1 pid "$DEAD"
run as_a ps_ claim F1 build; assert_contains "$OUT" "resumed claim"
assert_eq "$(rec F1 pid)|$(rec F1 port)|$(rec F1 key)|$(rec F1 tree)" "$$|8125|F1-s2|/abs/wt" "a resume keeps them"
rec_set F1 pid "$DEAD"
run as_b ps_ claim F1 build; assert_contains "$OUT" "took over a dead claim"
assert_eq "$(rec F1 session)|$(grep -c -e '^port:' -e '^key:' -e '^tree:' plans/F1/.run.lock/owner)" "$SID_B|0" "another session's takeover starts without them"
as_b ps_ release F1 >/dev/null

t "D10: a reap keeps an owner file (the empty placeholder) in the lock until the lock goes"
mk F2; as_b ps_ claim F2 build >/dev/null; rec_set F2 pid "$DEAD"; touch -t 202001010000 plans/F2/.run.lock
assert_eq "$(as_a ps_ claimed F2)" "dead $(rec F2 run)" "a dead claim"
run as_a drv reap plans/F2.plan.md
assert_eq "$OUT" "during: owner present, 0 bytes
during: unknown
rc=0
after: lock gone" "the placeholder is there while the lock is removed, so a reader sees a claim being written"
[ ! -e plans/F2/.run.lock ] && ok || nok "the reap left the lock"

t "D8: claim_guard_final refuses a write when another session took the claim meanwhile"
mk G1; cp plans/G1.plan.md "$SB/g1.before"
GRAB=(env ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" claim plans/G1.plan.md build)
run as_a drv guardfinal plans/G1.plan.md "${GRAB[@]}"
assert_eq "$CODE" "10" "exit 10"
assert_contains "$ERR" "refusing: G1 was claimed by $LABEL_B" "names the new holder"
assert_contains "$ERR" "while this write was being made" "and when"
assert_not_contains "$OUT" "written" "no write"
cmp -s plans/G1.plan.md "$SB/g1.before" && ok || nok "the plan changed"
assert_eq "$(ls -A plans | grep -c '^\.final\.tmp\.' || true)" "0" "the temp file is removed by the EXIT trap"
assert_eq "$(rec G1 session)" "$SID_B" "the other session holds it"
rec_set G1 pid "$DEAD"
run as_a drv guardfinal plans/G1.plan.md true; assert_eq "$CODE|$OUT" "0|written" "a dead claim: written"
as_a ps_ force-release G1 >/dev/null
run as_a drv guardfinal plans/G1.plan.md true; assert_eq "$CODE|$OUT" "0|written" "no claim: written"
as_a ps_ claim G1 build >/dev/null
run as_a drv guardfinal plans/G1.plan.md true; assert_eq "$CODE|$OUT" "0|written" "this session's claim: written"
run as_a drv guardfinal plans/G1.plan.md env CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$BASH" "$PS" claim plans/G1.plan.md plan
assert_eq "$CODE|$OUT" "0|written" "this session's own change meanwhile: written"
as_a ps_ release G1 >/dev/null
rm -rf plans/F1 plans/F2 plans/G1 plans/O1

t "claim_each: every plan claim once, in order; symbolic links and odd lock paths skipped; plan kept"
rm -rf plans; mkdir plans
for k in E1 E2 E3; do mk "$k"; done
as_a ps_ claim E1 build >/dev/null; as_b ps_ claim E2 plan >/dev/null
as_a drv setport plans/E1.plan.md 8111 >/dev/null
mkdir -p plans/E4; : > plans/E4/.run.lock                         # a lock path that is a file
mkdir -p "$SB/elsewhere/E5/.run.lock"; ln -s "$SB/elsewhere/E5" plans/E5   # a symlinked plans/<ID>
mkdir -p plans/E6 "$SB/elsewhere/lock6"; ln -s "$SB/elsewhere/lock6" plans/E6/.run.lock   # a symlinked lock
run as_a drv each; assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "E1 mine 8111 plans/E1.plan.md
E2 live - plans/E2.plan.md
rc=0 plan=caller-plan" "the walk"
run as_a ps_ holds-build; assert_eq "$OUT/$CODE" "E1 mine $(rec E1 run) $HOST/0" "holds-build skips the same paths"
run as_a drv each-stop; assert_eq "$OUT" "E1
rc=7" "a callback's non-zero status stops the walk and is returned"
mkdir "$SB/plans2"; ln -s "$SB/plans2" plans-link
run as_a drv each plans-link; assert_eq "$CODE" "2" "a symlinked plans directory is refused"
assert_contains "$ERR" "plans-link is a symbolic link"
rm plans-link; rm -rf plans/E4 plans/E5 plans/E6
as_a ps_ release E1 >/dev/null; as_b ps_ release E2 >/dev/null

t "D8 in every plan writer: a claim another session takes after claim_guard, before the mv, refuses (10); the plan is unchanged"
# Deterministic: a PATH shim runs session B's claim once, from inside the writer, after its claim_guard
# found the plan unclaimed: at the mktemp of the writer's temp copy of the plan (stamp, log, set,
# reset-executing), or at the head of has_block (replan, which has no temp file). claim_guard_final
# must then see B's live claim before the mv.
mkdir "$SB/shim"
for c in mktemp head; do
  real="$(command -v "$c")"
  case "$c" in mktemp) pat='*.plan.md.tmp.*' ;; head) pat='*.plan.md' ;; esac
  printf '#!/bin/sh\ncase "$*" in %s) if [ -f "%s/grab.cmd" ]; then mv "%s/grab.cmd" "%s/grab.run"; sh "%s/grab.run" >/dev/null 2>&1; fi ;; esac\nexec "%s" "$@"\n' \
    "$pat" "$SB" "$SB" "$SB" "$SB" "$real" > "$SB/shim/$c"
  chmod +x "$SB/shim/$c"
done
arm() { printf 'ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID=%s CLAUDE_CODE_SESSION_ID=%s "%s" "%s" claim plans/%s.plan.md build\n' "$PID_B" "$SID_B" "$BASH" "$PS" "$1" > "$SB/grab.cmd"; }
shimmed() { as_a env PATH="$SB/shim:$PATH" "$BASH" "$PS" "$@"; }
d8_case() {  # <ID> <what> <writer args...>
  local id="$1" what="$2"; shift 2
  cp "plans/$id.plan.md" "$SB/d8.before"; arm "$id"
  run shimmed "$@"
  assert_eq "$CODE" "10" "$what: exit 10"
  assert_contains "$ERR" "refusing: $id was claimed by $LABEL_B" "$what: names the new holder"
  assert_contains "$ERR" "while this write was being made" "$what: refused by the final guard, not the first"
  [ ! -e "$SB/grab.cmd" ] && ok || nok "$what: the grab did not run"
  cmp -s "plans/$id.plan.md" "$SB/d8.before" && ok || nok "$what: the plan changed"
  assert_eq "$(ls -A plans | grep -c "^\.$id\.plan\.md\.tmp\." || true)" "0" "$what: no temp file left"
  [ ! -e "plans/$id.plan.prev.md" ] && ok || nok "$what: the plan was moved"
  assert_eq "$(rec "$id" session)" "$SID_B" "$what: B holds the claim"
  as_b ps_ release "$id" >/dev/null
}
mk D1
d8_case D1 log log D1 1 EXECUTOR DONE "note"
d8_case D1 set set D1 branch feature/d1
d8_case D1 stamp stamp D1
d8_case D1 replan replan D1
# 1.19.0: stub (a rewrite over a stub: its temp file is the shim's trigger) and unstub (has_block's head).
as_a ps_ stub D2 needs-info "r" >/dev/null
d8_case D2 stub stub D2 blocked "r2"
d8_case D2 unstub unstub D2
[ ! -e plans/D2/last-stub.md ] && ok || nok "unstub: the stub was moved"
rm -rf plans/D2 plans/D2.plan.md
approve_plan plans/D1.plan.md
as_a ps_ set D1 status executing >/dev/null
d8_case D1 reset-executing reset-executing D1
run shimmed log D1 1 EXECUTOR DONE "no grab armed"; assert_eq "$CODE" "0" "with nothing armed the shimmed writer writes"
rm -f "$SB/grab.run"; rm -rf "$SB/shim" plans/D1 plans/D1.plan.md

# ---- 1.16.0: D6 (CLAUDE_PID trusted only as an ancestor or a claude process), D10 in a takeover,
# ---- claim_keep's named argument, claim_set_port gone ---------------------------------------------

t "D6: a CLAUDE_PID that is neither an ancestor nor a claude process is not this session"
# The fallback ancestor walk is pointed at a name no process has, so the forged PID alone decides:
# without the test opt-in there is no session at all.
mk S6; as_b ps_ claim S6 build >/dev/null
forged() { env -u ASDLC_TEST_FIXTURE_CHECK ASDLC_SESSION_COMM=asdlc-no-such-process "$@"; }
run forged CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" claimed S6
assert_eq "$OUT" "live $(rec S6 run) $HOST" "B's PID forged by another process: B's claim is live, not mine"
cp plans/S6/.run.lock/owner "$SB/s6.before"
run forged CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" release S6
assert_eq "$CODE" "10" "release refused"
run forged CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" log S6 1 EXECUTOR DONE "x"
assert_eq "$CODE" "10" "writes refused"
run forged CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" claim S6 plan
assert_eq "$CODE" "2" "claim: no session"; assert_contains "$ERR" "no Claude Code session"
cmp -s plans/S6/.run.lock/owner "$SB/s6.before" && ok || nok "a forged CLAUDE_PID changed B's record"
run forged CLAUDE_PID=1 CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" claim S6x build
assert_eq "$CODE" "2" "PID 1 (live, the root of every tree) is not trusted either"
[ ! -e plans/S6x ] && ok || nok "a claim was made under PID 1"
run forged CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" ASDLC_TEST_FIXTURE_CHECK=1 "$BASH" "$PS" claimed S6
assert_eq "$OUT" "mine" "the same PID with the test opt-in: trusted (how the holders act as B)"

t "D6: an ancestor CLAUDE_PID, and a claude process that is not an ancestor, are trusted without the opt-in"
as_b ps_ release S6 >/dev/null
run forged CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" bash -c '"$0" "$1" claim S6 build' "$BASH" "$PS"
assert_eq "$CODE" "0" "this test shell, two processes up: claimed"
assert_eq "$(rec S6 pid)" "$$" "the ancestor is the recorded pid"
as_a ps_ release S6 >/dev/null
# A process whose command is claude (a link named claude to cat, blocked on the FIFO): not an ancestor.
mkdir -p "$SB/cbin"; ln -s "$(command -v cat)" "$SB/cbin/claude"
"$SB/cbin/claude" "$SB/hold" >/dev/null 2>&1 & HOLDERS+=($!); PID_CL=$!
if [ "$(ps -o comm= -p "$PID_CL" 2>/dev/null | sed 's#.*/##')" = claude ]; then
  run forged CLAUDE_PID="$PID_CL" CLAUDE_CODE_SESSION_ID=cccc3333-claude-proc "$BASH" "$PS" claim S6 build
  assert_eq "$CODE" "0" "a claude process: trusted"
  assert_eq "$(rec S6 pid)" "$PID_CL" "its pid is recorded"
  run forged CLAUDE_PID="$PID_CL" CLAUDE_CODE_SESSION_ID=cccc3333-claude-proc "$BASH" "$PS" claimed S6
  assert_eq "$OUT" "mine" "and the claim is its own"
  as_a ps_ force-release S6 >/dev/null
else
  echo "  note: SKIPPED the claude-comm case: ps does not show the link's name as the command here"
fi
rm -rf plans/S6 plans/S6.plan.md

t "D10: a takeover never leaves the lock without its owner record, at any step"
mk T1; as_b ps_ claim T1 build >/dev/null; rec_set T1 pid "$DEAD"
assert_eq "$(as_a ps_ claimed T1)" "dead $(rec T1 run)" "a dead claim"
: > "$SB/hook.log"
run as_a env ASDLC_HOOK_LOG="$SB/hook.log" ASDLC_LIBDIR="$SHARED" "$BASH" "$SB/drv.sh" take plans/T1.plan.md build
assert_eq "$OUT" "rc=0" "taken over"
assert_eq "$(rec T1 session)|$(rec T1 pid)" "$SID_A|$$" "the record is the taker's"
assert_eq "$(ls -A plans/T1/.run.lock)" "owner" "no owner.next or temp file left"
assert_contains "$(cat "$SB/hook.log")" "ln: owner present" "the hooks ran at the ln"
assert_contains "$(cat "$SB/hook.log")" "mv: owner present; reader: live $LABEL_A" "and at the mv, after which a reader sees the taker"
assert_not_contains "$(cat "$SB/hook.log")" "absent" "owner never absent"
assert_not_contains "$(cat "$SB/hook.log")" "unknown" "a reader never sees a claim without a record"
assert_eq "$(grep -cv -e '; reader: dead ' -e '; reader: live ' "$SB/hook.log")" "0" "every step: the old record (dead) or the new one (live)"
# A resume (resumable) takes the same path, with its port, key and tree kept.
rec_set T1 pid "$DEAD"; rec_add T1 "port: 8140"; rec_add T1 "key: T1"
: > "$SB/hook.log"
run as_a ps_ claim T1 build; assert_contains "$OUT" "resumed claim" "a resume"
assert_eq "$(rec T1 port)|$(rec T1 key)" "8140|T1" "keeps port and key"
as_a ps_ release T1 >/dev/null

t "D10: owner.next keeps a second taker out; a stale one (a taker killed half way) is cleared after the grace"
as_b ps_ claim T1 build >/dev/null; rec_set T1 pid "$DEAD"
cp plans/T1/.run.lock/owner "$SB/t1.before"
printf 'session: x\n' > plans/T1/.run.lock/owner.next     # another taker, in the middle of its takeover
run as_a ps_ claim T1 build; assert_eq "$CODE" "10" "a fresh owner.next: not taken over"
assert_contains "$ERR" "kept changing" "the claim is reported as changing"
cmp -s plans/T1/.run.lock/owner "$SB/t1.before" && ok || nok "the record changed"
assert_eq "$(cat plans/T1/.run.lock/owner.next)" "session: x" "the other taker's owner.next is left"
run as_a drv reap plans/T1.plan.md
assert_contains "$OUT" "rc=1" "a reap is kept out too"; [ -d plans/T1/.run.lock ] && ok || nok "the reap removed the lock"
touch -t 202001010000 plans/T1/.run.lock/owner.next
run as_a ps_ claim T1 build; assert_contains "$OUT" "took over a dead claim" "a stale owner.next: cleared, then taken over"
assert_eq "$(ls -A plans/T1/.run.lock)" "owner" "only the new record is left"
assert_eq "$(rec T1 session)" "$SID_A" "the record is the taker's"
as_a ps_ release T1 >/dev/null

t "D10: a takeover of a claim that changed meanwhile keeps the new record"
as_b ps_ claim T1 build >/dev/null; rec_set T1 pid "$DEAD"
cat > "$SB/drv-changed.sh" <<'DRV2'
set -euo pipefail
. "$ASDLC_LIBDIR/plan-lib.sh"; . "$ASDLC_LIBDIR/claim-lib.sh"
plan="$1"; claim_paths; HAVE_ME=0; if claim_me; then HAVE_ME=1; fi; claim_state
# Another session took the dead claim over after this one judged it.
printf '%s\n' "$2" > "$CL_DIR/other.tmp"; command mv -f "$CL_DIR/other.tmp" "$CL_DIR/owner"
rc=0; claim_takeover build || rc=$?; echo "rc=$rc"
DRV2
run as_a env ASDLC_LIBDIR="$SHARED" "$BASH" "$SB/drv-changed.sh" plans/T1.plan.md "$(cat plans/T1/.run.lock/owner | sed 's/^since: .*/since: 2026-02-02T02:02:02Z/')"
assert_eq "$OUT" "rc=1" "refused: the claim changed"
assert_eq "$(rec T1 since)|$(rec T1 session)" "2026-02-02T02:02:02Z|$SID_B" "the other taker's record stays"
assert_eq "$(ls -A plans/T1/.run.lock)" "owner" "owner.next removed"
as_a ps_ force-release T1 >/dev/null

t "D10: a reap renames its placeholder over the record, so the owner is never absent before the lock goes"
as_b ps_ claim T1 build >/dev/null; rec_set T1 pid "$DEAD"
: > "$SB/hook.log"
run as_a env ASDLC_HOOK_LOG="$SB/hook.log" ASDLC_LIBDIR="$SHARED" "$BASH" "$SB/drv.sh" reaphook plans/T1.plan.md
assert_eq "$OUT" "rc=0" "reaped"
assert_not_contains "$(cat "$SB/hook.log")" "absent" "owner never absent"
assert_contains "$(cat "$SB/hook.log")" "mv: owner empty" "the placeholder is in"
assert_eq "$(tail -n 1 "$SB/hook.log" | cut -d';' -f1)" "rm: lock gone" "then the lock goes"
[ ! -e plans/T1/.run.lock ] && ok || nok "the reap left the lock"
rm -rf plans/T1 plans/T1.plan.md

t "claim_keep takes a named argument (keep=0 or keep=1); claim_set_port is gone (1.16.0)"
run as_a drv keep keep=1; assert_eq "$OUT" "rc=0 key=K-1 tree=/t/w" "keep=1: key and tree"
run as_a drv keep keep=0; assert_eq "$OUT" "rc=0 " "keep=0: nothing"
for bad in 2 1 keep=2 "" "keep=1 keep=1"; do
  # shellcheck disable=SC2086
  run as_a drv keep $bad; assert_eq "$OUT" "rc=2 " "refused, nothing kept [$bad]"
done
run as_a drv has claim_set_port; assert_eq "$OUT" "not defined" "claim_set_port"
run as_a drv has claim_set_fields; assert_eq "$OUT" "defined" "claim_set_fields stays"

t "a new build claim warns once when plans/<ID>/ is not git-ignored (1.16.0); exit 0 all the same"
IGW="warn: plans/G1/ is not git-ignored; it holds this session's claim record (session id, host name) and per-run keys: add plans/*/ to .gitignore"
mk G1; run as_a ps_ claim G1 build
assert_eq "$CODE" "0" "exit"; assert_eq "$ERR" "$IGW" "the warning, on stderr"; assert_contains "$OUT" "claimed G1 for build"
run as_a ps_ claim G1 build; assert_eq "$ERR" "" "already mine: no second warning"
as_a ps_ release G1 >/dev/null
run as_a ps_ claim G1 plan; assert_eq "$CODE" "0" "plan claim: exit"; assert_eq "$ERR" "" "a plan claim: no warning"
as_a ps_ release G1 >/dev/null
printf 'plans/*/\n' > .gitignore
run as_a ps_ claim G1 build; assert_eq "$CODE" "0" "ignored: exit"; assert_eq "$ERR" "" "ignored: no warning"
as_a ps_ release G1 >/dev/null; rm -f .gitignore
NR="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$NR"); mkdir "$NR/plans"; body G2 > "$NR/plans/G2.plan.md"
( cd "$NR" && ps_ stamp plans/G2.plan.md >/dev/null )
run as_a bash -c 'cd "$1" && "$BASH" "$2" claim plans/G2.plan.md build' _ "$NR" "$PS"
assert_eq "$CODE" "0" "no git repository: exit"; assert_eq "$ERR" "" "no git repository: no warning"

t "claim-lib.sh refuses to load without plan-lib.sh"
run "$BASH" -c 'set -euo pipefail; . "$1/claim-lib.sh"; echo loaded' _ "$SHARED"
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "source plan-lib.sh first"; assert_not_contains "$OUT" "loaded"

finish
