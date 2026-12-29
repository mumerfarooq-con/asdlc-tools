#!/usr/bin/env bash
# asdlc_test_seam (lib.sh), the one gate for test-only values: it prints the value of a named variable only with
# ASDLC_TEST_FIXTURE_CHECK=1 and a value of the right type (int, date, flag), else nothing, always status 0.
# Also checks that the trap scripts keep no gate of their own. No network, no repository.
. "$(dirname "$0")/helpers.sh"
LIBSH="$ROOT/plugins/asdlc/jira/scripts/lib.sh"

# seam <gate|UNSET> <NAME> <value|UNSET> [type]: runs the function in a fresh shell under set -e; prints "<status>:<output>"
seam() {
  local gate="$1" name="$2" val="$3" type="${4:-}" a=(env -u ASDLC_TEST_FIXTURE_CHECK -u TS_VAR)
  [ "$gate" = UNSET ] || a+=("ASDLC_TEST_FIXTURE_CHECK=$gate")
  [ "$val" = UNSET ] || a+=("$name=$val")
  "${a[@]}" bash -c 'set -e; . "$1"; x="$(asdlc_test_seam "$2" ${3:+"$3"})"; echo "$?:$x"' _ "$LIBSH" "$name" "$type"
}

t "int: 1-6 digits, no leading zero, above 0"
for v in 1 7 42 100 123456 999999; do assert_eq "$(seam 1 TS_VAR "$v" int)" "0:$v" "int '$v' passes"; done
for v in 0 00 03 -3 3x " 3" "3 " 1234567 1000000000 "" 1.5 "1
2"; do assert_eq "$(seam 1 TS_VAR "$v" int)" "0:" "int '$v' prints nothing"; done

t "date: YYYY-MM-DD"
for v in 2026-12-29 1999-01-01; do assert_eq "$(seam 1 TS_VAR "$v" date)" "0:$v" "date '$v' passes"; done
for v in 2026-1-1 26-12-29 2026/12/29 2026-12-29x " 2026-12-29" "" 2026-12-299 "2026-12-29
x"; do assert_eq "$(seam 1 TS_VAR "$v" date)" "0:" "date '$v' prints nothing"; done

t "flag: exactly 1, and the type defaults to flag"
assert_eq "$(seam 1 TS_VAR 1 flag)" "0:1" "flag 1"
assert_eq "$(seam 1 TS_VAR 1)" "0:1" "no type: flag"
for v in 0 2 11 01 true "" " 1" "1 "; do assert_eq "$(seam 1 TS_VAR "$v" flag)" "0:" "flag '$v' prints nothing"; done
assert_eq "$(seam 1 TS_VAR 1 nonsense)" "0:" "an unknown type prints nothing"

t "the gate is exactly ASDLC_TEST_FIXTURE_CHECK=1"
for g in UNSET 0 2 "" 11 true " 1"; do
  assert_eq "$(seam "$g" TS_VAR 5 int)" "0:" "gate '$g': int ignored"
  assert_eq "$(seam "$g" TS_VAR 2026-12-29 date)" "0:" "gate '$g': date ignored"
  assert_eq "$(seam "$g" TS_VAR 1 flag)" "0:" "gate '$g': flag ignored"
done

t "an unset name prints nothing, status 0 under set -e"
assert_eq "$(seam 1 TS_VAR UNSET int)" "0:" "unset int"
assert_eq "$(seam 1 TS_VAR UNSET flag)" "0:" "unset flag"

t "a bad NAME is refused before the indirect read"
for n in 'a-b' 'lower' '1X' '' 'X;echo pwned' 'X[0]' 'X Y' '$(id)'; do
  assert_eq "$(seam 1 "$n" UNSET flag)" "0:" "name '$n'"
done
assert_eq "$(seam 1 lower 1 flag)" "0:" "a lower-case name is not read even when set"

t "the trap scripts keep no gate of their own"
for f in known-traps.sh trap-write.sh; do
  code="$(grep -v '^[[:space:]]*#' "$ROOT/plugins/asdlc/jira/scripts/$f")"
  assert_eq "$(printf '%s\n' "$code" | grep -c 'test_hook' || true)" "0" "$f: no test_hook"
  assert_eq "$(printf '%s\n' "$code" | grep -c 'asdlc_test_seam' || true)" "2" "$f: its seams go through asdlc_test_seam"
done
finish
