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
rec_del() {  # <ID> <key>: drop a key, e.g. machine, to get a 1.13.0 record (host decides "this machine")
  K="$2:" awk '$1 != ENVIRON["K"]' "plans/$1/.run.lock/owner" > "$SB/rec.tmp" && mv "$SB/rec.tmp" "plans/$1/.run.lock/owner"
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
rec_set K1 host elsewhere.example; rec_set K1 pid "$DEAD"; rec_del K1 machine   # a 1.13.0 record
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
mk K5; as_b ps_ claim K5 build >/dev/null; rec_set K5 host elsewhere.example; rec_del K5 machine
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
rec_del H1 machine                          # in a 1.13.0 record, which has no machine id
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
as_b ps_ claim H1 build >/dev/null; rec_set H1 host renamed-host.example; rec_del H1 machine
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

# ---- 1.14.0: the record format (D4, D5, the port key), claim_each and claim_set_port ----------------

# This machine's id, found the way session-lib.sh finds it; empty when there is none.
MACHINE="$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '$2 == "IOPlatformUUID" {print $4; exit}')"
[ -n "$MACHINE" ] || MACHINE="$(head -n 1 /etc/machine-id 2>/dev/null)"
# A driver that sources the libraries as the scripts do, to call claim-lib functions directly.
cat > "$SB/drv.sh" <<'DRV'
set -euo pipefail
. "$ASDLC_LIBDIR/plan-lib.sh"; . "$ASDLC_LIBDIR/claim-lib.sh"
plan="caller-plan"   # the caller's own $plan: no helper may change it
show() { echo "$1 $CL_STATE ${CL_PORT:--} $plan"; }
stop7() { echo "$1"; return 7; }
case "$1" in
  setport) shift; rc=0; claim_set_port "$@" || rc=$?; echo "rc=$rc plan=$plan" ;;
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

t "D5: the record carries this machine's id"
mk D1; as_a ps_ claim D1 build >/dev/null
if [ -n "$MACHINE" ]; then
  assert_eq "$(rec D1 machine)" "$MACHINE" "machine is this machine's id"
else
  echo "  note: no machine id on this host; the machine cases below test the host fallback only"
fi
mkdir -p "$SB/bin-fake"; printf '#!/bin/sh\necho "  \\"IOPlatformUUID\\" = \\"FAKE-0000-UUID\\""\n' > "$SB/bin-fake/ioreg"
mkdir -p "$SB/bin-odd"; printf '#!/bin/sh\necho "  \\"IOPlatformUUID\\" = \\"has space\\""\n' > "$SB/bin-odd/ioreg"
mkdir -p "$SB/bin-none"; printf '#!/bin/sh\nexit 0\n' > "$SB/bin-none/ioreg"
chmod +x "$SB"/bin-*/ioreg
as_a ps_ release D1 >/dev/null
run as_a env PATH="$SB/bin-fake:$PATH" "$BASH" "$PS" claim D1 build; assert_eq "$CODE" "0"
assert_eq "$(rec D1 machine)" "FAKE-0000-UUID" "the IOPlatformUUID from ioreg"
as_a ps_ force-release D1 >/dev/null
run as_a env PATH="$SB/bin-odd:$PATH" "$BASH" "$PS" claim D1 build; assert_eq "$CODE" "0"
if [ ! -f /etc/machine-id ]; then
  assert_eq "$(grep -c '^machine:' plans/D1/.run.lock/owner)" "0" "an odd id is left out, not mangled"
fi
as_a ps_ force-release D1 >/dev/null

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
as_a ps_ release D1 >/dev/null

t "D5: with both machine ids, another machine is other-host even under the same host name"
as_b ps_ claim D1 build >/dev/null; rec_set D1 machine OTHER-MACHINE-0001; rec_set D1 pid "$DEAD"
run as_a ps_ claimed D1; assert_eq "$OUT" "other-host $(rec D1 run) $HOST" "same host name, other machine: other-host"
run as_a ps_ claim D1 build; assert_eq "$CODE" "10" "never taken over"; assert_contains "$ERR" "another host"
run as_a ps_ log D1 1 EXECUTOR DONE "x"; assert_eq "$CODE" "10" "writes refused"
run as_a ps_ holds-build; assert_eq "$OUT" "D1 other-host $(rec D1 run) $HOST" "holds-build lists it as other-host"
as_a ps_ force-release D1 >/dev/null
as_a ps_ claim D1 build >/dev/null; rec_set D1 machine OTHER-MACHINE-0001
run as_a ps_ claimed D1; assert_eq "$OUT" "mine" "this session's own live record under another machine id: mine"
run as_b ps_ claimed D1; assert_contains "$OUT" "other-host " "to another session: other-host"
as_a ps_ release D1 >/dev/null

t "D5: a 1.13.0 record (no machine) is judged by host"
as_b ps_ claim D1 build >/dev/null; rec_del D1 machine; rec_set D1 pid "$DEAD"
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

t "claim_set_port: only this session's own claim; the rest of the record stays; written whole"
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
for k in session pid lstart host machine purpose run since; do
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
# claim_set_port dies 2 (claim_state) when the lock is swapped for a symbolic link after it was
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
for k in machine port key tree; do rec_del O1 "$k"; done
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
assert_eq "$(grep -v -e '^machine: ' "$SB/r.out" | cut -d: -f1 | tr '\n' ' ')" "session pid lstart host purpose run since port key tree " "the keys, in order"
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
run as_a drv setport plans/F1.plan.md 8124; assert_eq "$OUT" "rc=0 plan=caller-plan" "claim_set_port"
assert_eq "$(rec F1 port)|$(rec F1 key)|$(rec F1 tree)" "8124|F1|/abs/wt" "claim_set_port keeps key and tree"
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
GRAB=(env CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" claim plans/G1.plan.md build)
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
arm() { printf 'CLAUDE_PID=%s CLAUDE_CODE_SESSION_ID=%s "%s" "%s" claim plans/%s.plan.md build\n' "$PID_B" "$SID_B" "$BASH" "$PS" "$1" > "$SB/grab.cmd"; }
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
sed "1,/^-->/s/^status: .*/status: approved/" plans/D1.plan.md > "$SB/d1.t" && mv "$SB/d1.t" plans/D1.plan.md
as_a ps_ set D1 status executing >/dev/null
d8_case D1 reset-executing reset-executing D1
run shimmed log D1 1 EXECUTOR DONE "no grab armed"; assert_eq "$CODE" "0" "with nothing armed the shimmed writer writes"
rm -f "$SB/grab.run"; rm -rf "$SB/shim" plans/D1 plans/D1.plan.md

t "claim-lib.sh refuses to load without plan-lib.sh"
run "$BASH" -c 'set -euo pipefail; . "$1/claim-lib.sh"; echo loaded' _ "$SHARED"
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "source plan-lib.sh first"; assert_not_contains "$OUT" "loaded"

finish
