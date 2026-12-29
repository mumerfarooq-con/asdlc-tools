#!/usr/bin/env bash
# Pins for validate's access-rules and known-traps warnings (W1-W4): where they hang, what they never do.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
LIBF="$P/scripts/plan-lib.sh"
L="$(cat "$LIBF")"
FN="$(sed -n '/^learn_warnings() {/,/^}/p' "$LIBF")"

t "plan-lib.sh sources the one library and defines learn_warnings"
assert_contains "$L" '. "$_pld/learn-lib.sh"' "sources learn-lib.sh"
assert_contains "$L" "learn_warnings() {" "defined"
assert_eq "$(grep -c '^learn_warnings() {' "$LIBF")" "1" "once"

t "do_validate runs it after the examples warning, only with an impact.md, and never fails on it"
ex="$(grep -n 'the plan has \$m_ex Example: lines' "$LIBF" | head -n 1 | cut -d: -f1)"
call="$(grep -n 'learn_warnings "\$id" || true' "$LIBF" | head -n 1 | cut -d: -f1)"
ver="$(grep -n 'if \[ "\$rc" -eq 0 \]; then echo VALID' "$LIBF" | head -n 1 | cut -d: -f1)"
if [ -n "$ex" ] && [ -n "$call" ] && [ -n "$ver" ] && [ "$ex" -lt "$call" ] && [ "$call" -lt "$ver" ]; then ok; else nok "order: examples $ex, call $call, verdict $ver"; fi
assert_contains "$(sed -n "${call}p" "$LIBF")" 'if [ "$has" -eq 1 ]' "gated on impact.md"
# validate_part is the old verdict: it knows nothing of the new warnings
assert_eq "$(sed -n '/^validate_part() {/,/^}/p' "$LIBF" | grep -cE 'learn_|T-[0-9]|access rules' || true)" "0" "validate_part is unchanged in kind"

t "the warnings are warnings: every line starts warn:, the function never exits or counts a problem"
assert_eq "$(printf '%s\n' "$FN" | grep -c 'echo "' )" "$(printf '%s\n' "$FN" | grep 'echo "' | grep -c 'echo "warn: ')" "every echo is a warn: line"
assert_eq "$(printf '%s\n' "$FN" | grep -cE '(^|[^a-z_])exit[ ;]|problem\(|bad\+\+|return [1-9]')" "0" "no exit, no problem, no nonzero return"
assert_contains "$FN" "  return 0" "returns 0"

t "the gate, the sources of truth and the one question string"
assert_contains "$FN" 'learn__header_value "$imp" "Known traps matched"' "the 1.23.0 header line is the gate"
assert_contains "$FN" 'learn_match "$terms" "$sens"' "W1 and W2 recompute with learn_match over terms.txt"
assert_contains "$FN" 'learn_access' "W3 and W4 read the entries through the parsers"
assert_contains "$FN" 'learn_path_ok' "both paths go through the one path rule"
assert_contains "$FN" '$LEARN_ASK_MISSING' "the question string comes from the library constant"
assert_eq "$(printf '%s\n' "$FN" | grep -c 'access rules missing for')" "0" "no second copy of the string in the function"
assert_eq "$(printf '%s\n' "$FN" | grep -cE 'Access rules matched|Known traps matched: ')" "0" "the display lines of the match are not parsed"
assert_contains "$FN" '"$LEARN_CORE" --topic-hits' "W3 uses the one topic matcher"

t "the library keeps its own state: no option set, plan-lib adds no case pattern for the paths"
assert_eq "$(grep -cE '^[[:space:]]*set -[a-z]' "$P/scripts/learn-lib.sh" || true)" "0" "learn-lib sets no option"
assert_eq "$(printf '%s\n' "$FN" | grep -cE "case .* in ''\|/\*|\*\.\.\*" || true)" "0" "no path case pattern"

t "no private plan ids in the files of this task"
hits="$(grep -nE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' "$LIBF" "$ROOT/tests/jira/test-learn-validate.sh" "$ROOT/tests/jira/test-pins-validate-learn.sh" || true)"
assert_eq "$hits" "" "private ids"

finish
