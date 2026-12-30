#!/usr/bin/env bash
# Pins for the trap suggestion after a merge: /asdlc:merged runs jira-context.sh trap-hint for each
# ticket key, reports a /asdlc:jira-trap command for a bug with a cause, and never runs it itself.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
JCS="$P/jira/scripts/jira-context.sh"
MG="$P/commands/merged.md"
JT="$P/commands/jira-trap.md"
mgfm="$(sed -n '/^---$/,/^---$/p' "$MG" | grep -E '^allowed-tools:' || true)"
mgb="$(awk 'f>=2; /^---$/{f++}' "$MG")"
s2b="$(sed -n '/^## 2b\./,/^## 3\./p' "$MG")"
body="$(awk '/^cmd_trap_hint\(\) \{/ {on = 1} on {print} on && /^}/ {exit}' "$JCS")"
SUGGEST='`<KEY>: a bug with a "caused by" link. To record the lesson, run /asdlc:jira-trap <KEY> --fix <merge sha>`'

t "merged pre-approves exactly the trap-hint verb of jira-context.sh"
assert_contains "$mgfm" 'Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh trap-hint:*)' "the trap-hint rule"
assert_eq "$(printf '%s\n' "$mgfm" | grep -o 'jira-context.sh[^)]*' | tr '\n' ' ')" "jira-context.sh trap-hint:* " "no other jira-context.sh rule"
assert_not_contains "$mgfm" "jira-trap" "merged does not pre-approve /asdlc:jira-trap or its scripts"
assert_not_contains "$mgfm" "known-traps.sh" "merged does not pre-approve known-traps.sh"

t "step 2b runs trap-hint for each key and reports the suggestion word for word"
[ -n "$s2b" ] && ok || nok "no step 2b"
assert_contains "$s2b" '`${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh trap-hint <KEY>`' "the call"
assert_eq "$(printf '%s\n' "$mgb" | grep -o 'jira-context.sh [a-z-]*' | sort -u | tr '\n' ' ')" "jira-context.sh trap-hint " "the only jira-context.sh verb merged names"
assert_contains "$s2b" "For each ticket key of a merged PR" "for each key"
assert_contains "$s2b" "Only when the project has a Jira config" "only with a Jira config"
assert_contains "$s2b" '`TRAP <KEY> cause <CAUSE>`' "the TRAP line"
assert_contains "$s2b" "$SUGGEST" "the suggestion string"
assert_contains "$s2b" "with the full merge sha from step 1" "the fix is the merge sha"
assert_not_contains "$(printf '%s\n' "$s2b" | grep -F 'To record the lesson')" "--cause <" "the suggestion passes no --cause"
assert_contains "$s2b" '`TRAP <KEY> recorded <T-n>`: add `<KEY>: already in the known-traps file as <T-n>; no suggestion`' "the recorded case"
assert_contains "$s2b" "This is a suggestion: never run /asdlc:jira-trap (a person runs it)." "it never runs jira-trap"
assert_contains "$s2b" "Never read the saved ticket files yourself." "it never reads the ticket"
assert_contains "$s2b" "Nothing: no line." "no TRAP line, no report line"

t "step 2b sits after step 2 and before step 3; the report lists its lines"
l2="$(printf '%s\n' "$mgb" | grep -n '^## 2\. ' | cut -d: -f1)"
l2b="$(printf '%s\n' "$mgb" | grep -n '^## 2b\. Trap suggestion' | cut -d: -f1)"
l3="$(printf '%s\n' "$mgb" | grep -n '^## 3\. ' | cut -d: -f1)"
if [ -n "$l2" ] && [ -n "$l2b" ] && [ -n "$l3" ] && [ "$l2" -lt "$l2b" ] && [ "$l2b" -lt "$l3" ]; then ok
else nok "step 2b (line '$l2b') must sit between step 2 (line '$l2') and step 3 (line '$l3')"; fi
assert_eq "$(printf '%s\n' "$mgb" | grep -c '^## 2b\.')" "1" "one step 2b"
assert_contains "$(sed -n '/^## 6\./,$p' "$MG")" "the step 2b lines" "the report lists the suggestion lines"

t "jira-trap still takes the fix commit the suggestion passes"
assert_contains "$(grep -E '^argument-hint:' "$JT")" '<BUG_KEY> [--cause <KEY>] [--fix <commit>]' "jira-trap's argument-hint"

t "trap-hint is documented, needs no config, and refuses the test modes"
hdr="$(sed -n '/^set -euo pipefail/q;p' "$JCS")"
assert_contains "$hdr" "jira-context.sh trap-hint <KEY>" "the usage block of the header"
assert_contains "$hdr" '"TRAP <KEY> cause <CAUSE>"' "the header names the cause line"
assert_contains "$hdr" '"TRAP <KEY> recorded <T-n>"' "the header names the recorded line"
assert_contains "$(awk '/^# Exit codes/ {on = 1} /^set -euo pipefail/ {exit} on' "$JCS")" "trap-hint    0 always (nothing printed when there is nothing to suggest); 2 usage, or --conf or" "the Exit codes header"
assert_contains "$(grep '^usage()' "$JCS")" "| trap-hint <KEY> |" "usage()"
assert_contains "$(grep -E '^  trap-hint\)' "$JCS")" 'cmd_trap_hint "$@"' "dispatch"
assert_contains "$(grep -F 'ASDLC_CONF_OPTIONAL=1' "$JCS" | head -n1)" "|meta|trap-hint|links)" "needs no site config, listed before links"
[ -n "$body" ] && ok || nok "no cmd_trap_hint function"
assert_eq "$(printf '%s\n' "$body" | sed -n 2p)" '  asdlc_refuse_test_modes "jira-context.sh trap-hint"' "the test-mode refusal comes first"

t "trap-hint reuses meta, links and learn-lib, reads nothing else, and prints only fixed words, keys and an id"
assert_contains "$body" '"$(cmd_meta "$key")"' "the type through meta, in a subshell"
assert_contains "$body" '"$(cmd_links "$key")"' "the cause through links, in a subshell"
assert_contains "$body" 'ticket_template_for "$type"' "the type is compared as the ticket check does"
assert_contains "$body" '. "$ASDLC_SHARED_SCRIPTS/learn-lib.sh"' "sources learn-lib.sh"
assert_contains "$body" 'learn_path_ok "$KNOWN_TRAPS_PATH"' "the path rule before the read"
assert_contains "$body" 'learn_traps "$KNOWN_TRAPS_PATH"' "the entries through learn_traps"
assert_not_contains "$body" "jq " "no new reader of the saved issue"
assert_not_contains "$body" "raw/" "no path into raw/"
assert_not_contains "$body" "asdlc_http" "no network call"
assert_eq "$(printf '%s\n' "$body" | grep -oE '>[^&>=][^ )]*' | grep -vx '>/dev/null' || true)" "" "no redirect but to /dev/null"
assert_eq "$(printf '%s\n' "$body" | grep -cE '(printf|echo) ' || true)" "1" "one print line"
assert_contains "$body" 'echo "TRAP $key recorded $tid"; else echo "TRAP $key cause $cause"' "it prints the key, then the id or the cause"

t "no private plan ids in the files of this change"
files="$JCS $MG $ROOT/tests/jira/test-context-links.sh $ROOT/tests/jira/test-pins-merged-trap.sh"
assert_eq "$(grep -nE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' $files || true)" "" "private ids"

finish
