#!/usr/bin/env bash
# Pins for jira-context.sh links: documented where the script's verbs are, read-only like meta, and
# printing nothing of the ticket but keys and plan paths.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
JCS="$P/jira/scripts/jira-context.sh"
RM="$P/jira/README.md"
body="$(awk '/^cmd_links\(\) \{/ {on = 1} on {print} on && /^}/ {exit}' "$JCS")"

t "links is in the header, the usage, the dispatch and the no-config list"
assert_contains "$(sed -n '/^set -euo pipefail/q;p' "$JCS")" "jira-context.sh links <KEY>" "the usage block of the header"
assert_contains "$(awk '/^# Exit codes/ {on = 1} /^set -euo pipefail/ {exit} on' "$JCS")" "links        0 always (nothing printed when nothing is saved); 2 usage" "the Exit codes header"
assert_contains "$(grep '^usage()' "$JCS")" "| links <KEY> |" "usage()"
assert_contains "$(grep -E '^  links\)' "$JCS")" 'cmd_links "$@"' "dispatch"
assert_contains "$(grep -F 'ASDLC_CONF_OPTIONAL=1' "$JCS" | head -n1)" "|links)" "needs no site config"
[ -n "$body" ] && ok || nok "no cmd_links function"

t "links is read-only, offline, and prints only fixed words, keys and plan paths"
assert_not_contains "$body" "asdlc_http" "no network call"
assert_not_contains "$body" "mktemp \"" "no file written in the tree"
assert_eq "$(printf '%s\n' "$body" | grep -oE '>[^&>=][^ )]*' | grep -vx '>/dev/null' || true)" "" "no redirect but to /dev/null"
assert_eq "$(printf '%s\n' "$body" | grep -cE '(printf|echo) ' || true)" "1" "one print statement"
assert_contains "$body" "printf '%s %s %s\\n' \"\$kind\" \"\$k\" \"\$plan\"" "it prints the kind, the key and the plan"
assert_contains "$body" 'asdlc_plain_walk "$raw" links_none' "a symlinked plans/, plans/<KEY> or raw/ is never followed"
assert_contains "$body" '( LC_ALL=C; asdlc_is_key "$k" ) || continue' "each printed key is a ticket key"
assert_contains "$body" '[ "$n" -lt 10 ] || break' "at most 10 lines"
assert_contains "$body" '.inwardIssue | type) == "object" then [((.type | objects | .inward' "an inward issue reads the inward phrase"
assert_contains "$body" '.outwardIssue | type) == "object" then [((.type | objects | .outward' "an outward issue reads the outward phrase"

t "the README has the script line and the exit-code row"
assert_contains "$(grep -F -- '- `jira-context.sh` —' "$RM")" "| links <KEY>\`" "script line"
assert_contains "$(cat "$RM")" "| \`jira-context.sh links <KEY>\` | \`0\` always (nothing printed when nothing is saved); \`2\` usage |" "exit-code row"
assert_contains "$(cat "$RM")" "never a link phrase or summary" "the README says what is never printed"

t "the fixtures use synthetic keys only"
keys="$(cat "$ROOT"/tests/jira/fixtures/trap/raw-*/* | grep -oE '"key": *"[^"]*"' | sed -E 's/.*"([^"]*)"$/\1/' | LC_ALL=C sort -u | tr '\n' ' ')"
assert_eq "$keys" "PROJ-11 PROJ-3 PROJ-5 PROJ-7 PROJ-9 " "keys"

t "no private plan ids in the files of this change"
files="$JCS $ROOT/tests/jira/test-context-links.sh $ROOT/tests/jira/test-pins-links.sh $(find "$ROOT/tests/jira/fixtures/trap" -type f | tr '\n' ' ')"
assert_eq "$(grep -nE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' $files || true)" "" "private ids"
assert_eq "$(grep -F 'links' "$RM" | grep -cE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' || true)" "0" "README lines"

finish
