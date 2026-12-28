#!/usr/bin/env bash
# scripts/test-env.sh write: the port it picks (another build's port in a plan-state.sh claim
# record, a busy port, all 800 taken, a malformed port line) and the port probe seam (not an
# executable file, the ASDLC_TEST_FIXTURE_CHECK=1 gate). The sessions, the probe stub and the
# cleanup are in test-env-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/test-env-common.sh"

# ---- ports and the probe -------------------------------------------------------------------------
sandbox 'TEST_ENV=DB_NAME=app_test{suffix} URL=http://localhost:{port}/x RUN={key} LIT=a;b|c&d>e<f(g)~h*i#j!k%s%% OUT=a>pwned'
mkdir plans
# The write cases (test-test-env-write.sh) leave A's build claim on Ab-12.x recording port P1, its
# file cleared; the same commands build that here. Their released and dead claims hold no port.
mk Ab-12.x; as_a ps_ claim Ab-12.x build >/dev/null
P1="$(hport Ab-12.x)"
as_a te_ write Ab-12.x >/dev/null; as_a te_ clear >/dev/null

t "port: another build claim's port is skipped, then a port in use"
mk E3; as_a ps_ claim E3 build >/dev/null
P3="$(hport E3)"
mk E9; as_b ps_ claim E9 build >/dev/null; rec_add E9 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$P3")" "a live claim's port is skipped"
echo "$(nextp "$P3")" > "$TOOLS/busy"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$(nextp "$P3")")" "then a busy port"
assert_contains "$(cat "$TOOLS/probe.log")" "$(nextp "$P3")" "the probe was asked"
: > "$TOOLS/busy"
rec_save E9; rec_other_host E9
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$P3")" "another host's claim's port is skipped"
rec_restore E9; rec_set E9 pid "$DEAD"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "a dead claim's port is free"
rec_set E9 pid "$PID_B"; rec_drop_ports E9
# A bad port line: a malformed port is ignored (1.15.0: the record still reads, as B's live build,
# with no port), a line without ": " makes the record unreadable (unknown); either way no port counts.
for l in "port: $P3 " "port:$P3" " port: $P3" "port: ${P3}x" "port: 0$P3" "port: 123456" "xport: $P3"; do
  rec_drop_ports E9; rec_add E9 "$l"
  run as_a te_ write E3; assert_eq "$CODE/$(sed -n 's/^port: //p' <<<"$OUT")" "0/$P3" "a malformed port line counts for nothing: [$l]"
done
rec_drop_ports E9; rec_add E9 "port: $P3"; rec_add E9 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "two port lines: the port is ignored (1.15.0), nothing counts"
assert_eq "$(as_b ps_ claimed E9)" "mine" "and the record still reads (1.15.0)"
rec_drop_ports E9; rec_add E9 "port: 80"; rec_add E9 "future_key: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "an unknown key is ignored; port 80 is outside the range"
assert_eq "$(as_b ps_ claimed E9)" "mine" "that record still parses"
rec_drop_ports E9
mk E4; as_a ps_ claim E4 build >/dev/null; rec_add E4 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$P3")" "this session's claim on another plan counts"
rec_drop_ports E4; rec_drop_ports E3; rec_add E3 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "the plan's own record does not block its port"
rec_drop_ports E3

t "port: all 800 ports taken by other claims or busy -> exit 2, nothing changed"
# Three ports recorded in live build claims (B's E9, A's own E4, and P1 in A's Ab-12.x since the
# first write) and the other 797 busy: the probe is asked about those 797 only.
cp "$ENVF" "$TOOLS/e3.before"
P4="$(nextp "$P3")"
assert_eq "$(rec Ab-12.x port)" "$P1" "Ab-12.x still records P1"
rec_add E9 "port: $P3"; rec_add E4 "port: $P4"
i=8100; while [ "$i" -le 8899 ]; do
  case " $P1 $P3 $P4 " in *" $i "*) ;; *) echo "$i" ;; esac; i=$((i + 1))
done > "$TOOLS/busy"
: > "$TOOLS/probe.log"
run as_a te_ write E3
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "no free port"
assert_eq "$(sort "$TOOLS/probe.log")" "$(sort "$TOOLS/busy")" "the probe is asked about every port no claim holds, once"
assert_eq "$(grep -cx -e "$P1" -e "$P3" -e "$P4" "$TOOLS/probe.log")" "0" "and never about a claimed one"
cmp -s "$ENVF" "$TOOLS/e3.before" && ok || nok "the file changed"
: > "$TOOLS/busy"; rec_drop_ports E9; rec_drop_ports E4
run as_a te_ write E3; assert_eq "$CODE/$(sed -n 's/^port: //p' <<<"$OUT")" "0/$P3" "free again"

t "a probe that is not an executable file is ignored"
chmod -x "$TOOLS/probe"; : > "$TOOLS/probe.log"
run as_a te_ write E3
assert_eq "$CODE" "0" "exit"; assert_contains "$ERR" "ASDLC_PORT_PROBE is not an executable file"
assert_eq "$(cat "$TOOLS/probe.log")" "" "the stub was not run"
chmod +x "$TOOLS/probe"

t "the probe seam is honoured only with ASDLC_TEST_FIXTURE_CHECK=1 (1.16.0)"
: > "$TOOLS/probe.log"
run as_a env -u ASDLC_TEST_FIXTURE_CHECK "$BASH" "$TE" write E3
assert_eq "$CODE" "0" "exit"
assert_contains "$ERR" "ASDLC_PORT_PROBE is a test seam, honoured only with ASDLC_TEST_FIXTURE_CHECK=1" "a warning says so"
assert_eq "$(cat "$TOOLS/probe.log")" "" "the stub was not run: the built-in probe was"
: > "$TOOLS/probe.log"
run as_a te_ write E3; assert_eq "$CODE" "0" "with the opt-in"
assert_not_contains "$ERR" "test seam" "no warning"
[ -s "$TOOLS/probe.log" ] && ok || nok "the stub was run with the opt-in"
run as_a env -u ASDLC_TEST_FIXTURE_CHECK "$BASH" "$TE" show
assert_eq "$CODE/$ERR" "0/" "show: no probe warning (run-state.sh reads clear's combined output)"
run as_a env -u ASDLC_TEST_FIXTURE_CHECK "$BASH" "$TE" clear
assert_eq "$CODE/$ERR" "0/" "clear: no probe warning either"
assert_contains "$OUT" "cleared " "clear's output starts with cleared"
run as_a te_ write E3; assert_eq "$CODE" "0" "written again"

finish
