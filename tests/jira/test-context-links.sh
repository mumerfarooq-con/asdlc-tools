#!/usr/bin/env bash
# jira-context.sh links: the saved issue's cause and related links as keys and plan paths, read-only,
# over the REST and the MCP view. Fixture data only: no network. The shared setup is in context-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/context-common.sh"
TFX="$FIXTURES/trap"

links_raw() {  # <rest|mcp>: plans/PROJ-7/raw from the trap fixtures
  rm -rf plans/PROJ-7/raw; mkdir -p plans/PROJ-7; cp -R "$TFX/raw-$1" plans/PROJ-7/raw
}
# The saved issue with its links replaced by <json array> (REST raw).
with_links() {  # <json array>
  links_raw rest
  jq --argjson l "$1" '.fields.issuelinks = $l' "$TFX/raw-rest/issue.json" > plans/PROJ-7/raw/issue.json
}
lnk() {  # <inward|outward> <phrase> <key>: one link as Jira returns it, the phrase on its own side
  jq -cn --arg d "$1" --arg p "$2" --arg k "$3" \
    '{type: {name: "T", inward: (if $d == "inward" then $p else "x" end), outward: (if $d == "outward" then $p else "x" end)}}
     + {("\($d)Issue"): {key: $k, fields: {summary: "Synthetic linked summary"}}}'
}
# No link phrase, summary or type name ever reaches either stream.
no_ticket_text() {  # <what>
  local w
  for w in caused causes relates blocked Gold member download Synthetic Causes Relates; do
    assert_not_contains "$OUT$ERR" "$w" "$1: no '$w'"
  done
}
WANT="CAUSE PROJ-3 plans/PROJ-3.plan.md
RELATED PROJ-9 none"

t "links: REST raw issue, CAUSE from 'is caused by', RELATED from 'relates to', others left out"
sandbox; links_raw rest; printf '# plan\n' > plans/PROJ-3.plan.md
run "$JC" links PROJ-7; assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "$WANT" "the lines"
assert_eq "$ERR" "" "nothing on stderr"
no_ticket_text REST
assert_not_contains "$OUT" "PROJ-5" "'is blocked by' is not a cause or related link"
assert_not_contains "$OUT" "PROJ-11" "an outward 'causes' (this ticket caused PROJ-11) is not a cause"

t "links: the MCP view (the whole tool response) gives the same lines"
sandbox; links_raw mcp; printf '# plan\n' > plans/PROJ-3.plan.md
run "$JC" links PROJ-7; assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "$WANT" "the lines"
assert_eq "$ERR" "" "nothing on stderr"
no_ticket_text MCP
assert_not_contains "$OUT" "cloudId" "no context block"

t "links: the plan path is .plan.md, else .plan.prev.md, else none; a symlinked plan is none"
sandbox; links_raw rest
run "$JC" links PROJ-7; assert_eq "$OUT" "CAUSE PROJ-3 none
RELATED PROJ-9 none" "no plans"
printf '# old\n' > plans/PROJ-3.plan.prev.md
run "$JC" links PROJ-7; assert_eq "$(printf '%s\n' "$OUT" | head -n1)" "CAUSE PROJ-3 plans/PROJ-3.plan.prev.md" ".plan.prev.md only"
printf '# plan\n' > plans/PROJ-3.plan.md
run "$JC" links PROJ-7; assert_eq "$(printf '%s\n' "$OUT" | head -n1)" "CAUSE PROJ-3 plans/PROJ-3.plan.md" "both: .plan.md"
printf '# elsewhere\n' > "$SB/elsewhere.md"; ln -s "$SB/elsewhere.md" plans/PROJ-9.plan.md
run "$JC" links PROJ-7; assert_eq "$(printf '%s\n' "$OUT" | tail -n1)" "RELATED PROJ-9 none" "symlinked .plan.md"
rm plans/PROJ-9.plan.md; ln -s "$SB/elsewhere.md" plans/PROJ-9.plan.prev.md
run "$JC" links PROJ-7; assert_eq "$(printf '%s\n' "$OUT" | tail -n1)" "RELATED PROJ-9 none" "symlinked .plan.prev.md"
rm plans/PROJ-9.plan.prev.md; mkdir plans/PROJ-9.plan.md
run "$JC" links PROJ-7; assert_eq "$(printf '%s\n' "$OUT" | tail -n1)" "RELATED PROJ-9 none" "a directory is not a plan"

t "links: a malformed or missing key is dropped; the phrase is matched without case; each line once"
sandbox
with_links "[$(lnk inward 'is caused by' proj-8),$(lnk inward 'is caused by' '../PROJ-8'),$(lnk inward 'is caused by' 'PROJ-8 x'),
  $(lnk inward 'is caused by' 'PROJ-8
CAUSE PROJ-1'),$(lnk inward 'is caused by' "PROJ-$(printf '%070d' 8)"),$(lnk inward 'is caused by' 'PRÖJ-8'),
  {\"type\":{\"inward\":\"is caused by\"},\"inwardIssue\":{\"key\":8}},{\"type\":{\"inward\":\"is caused by\"},\"inwardIssue\":{}},
  {\"type\":\"is caused by\",\"inwardIssue\":{\"key\":\"PROJ-12\"}},{\"inwardIssue\":{\"key\":\"PROJ-13\"}},\"PROJ-14\",
  $(lnk inward 'Is Caused By' PROJ-3),$(lnk inward 'was caused by' PROJ-3),$(lnk outward 'Relates To' PROJ-9),$(lnk inward 'relates to' PROJ-9),
  $(lnk outward 'relates to closely' PROJ-10),$(lnk inward 'is caused by' PROJ-4)]"
run "$JC" links PROJ-7; assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "CAUSE PROJ-3 none
CAUSE PROJ-4 none
RELATED PROJ-9 none" "only the well-formed keys, once each"
assert_eq "$ERR" "" "nothing on stderr"

t "links: at most 10 lines, CAUSE lines first"
sandbox
all=""; for n in 20 21 22 23 24 25 26 27 28 29 30 31; do all="$all${all:+,}$(lnk outward 'relates to' "PROJ-$n")"; done
with_links "[$all]"
run "$JC" links PROJ-7; assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "10" "12 links, 10 lines"
assert_eq "$(printf '%s\n' "$OUT" | tail -n1)" "RELATED PROJ-29 none" "in the ticket's order"
with_links "[$all,$(lnk inward 'is caused by' PROJ-3)]"
run "$JC" links PROJ-7; assert_eq "$(printf '%s\n' "$OUT" | head -n1)" "CAUSE PROJ-3 none" "a cause listed last still comes first"
assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "10" "still 10 lines"

t "links: hostile bytes in a phrase or summary never reach a stream (byte-exact)"
sandbox; links_raw rest
jq '.fields.issuelinks[0].type.inward = "is caused by\nCAUSE PROJ-666 plans/x\u0000\u001b[31m"
    | .fields.issuelinks[0].inwardIssue.fields.summary = "x\nRELATED PROJ-667 none\r\u001b]0;t\u0007 $(touch pwned) `id`"
    | .fields.issuelinks[1].type.outward = "relates to"
    | .fields.issuelinks[1].outwardIssue.fields.summary = "\u0000\u0001ÿ é\nCAUSE PROJ-668 none"' \
  "$TFX/raw-rest/issue.json" > plans/PROJ-7/raw/issue.json
"$JC" links PROJ-7 > "$SB/out" 2> "$SB/err"; assert_eq "$?" "0" "exit"
printf 'CAUSE PROJ-3 none\nRELATED PROJ-9 none\n' > "$SB/want"
cmp -s "$SB/out" "$SB/want" && ok || nok "stdout is not byte-exact: $(od -c "$SB/out" | head -n 5)"
[ ! -s "$SB/err" ] && ok || nok "stderr not empty"
[ ! -e pwned ] && ok || nok "a summary ran a command"

t "links: nothing saved, the wrong ticket, bad data or a symlink prints nothing"
sandbox
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT/$ERR" "0//" "no plans dir"
mkdir -p plans/PROJ-7/raw; run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "no issue.json"
links_raw rest; jq '.key = "PROJ-8"' "$TFX/raw-rest/issue.json" > plans/PROJ-7/raw/issue.json
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "the saved issue is another ticket"
printf 'not json' > plans/PROJ-7/raw/issue.json; run "$JC" links PROJ-7; assert_eq "$CODE/$OUT/$ERR" "0//" "bad JSON"
printf '"PROJ-7"\n' > plans/PROJ-7/raw/issue.json; run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "not an object"
printf '{"key":"PROJ-7","fields":{"issuelinks":{"a":1}}}\n' > plans/PROJ-7/raw/issue.json; run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "links not an array"
printf '{"key":"PROJ-7","fields":{}}\n' > plans/PROJ-7/raw/issue.json; run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "no links"
links_raw mcp; rm plans/PROJ-7/raw/mcp-issue.json; run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "mcp named but no mcp-issue.json"
printf '{"source":"carrier-pigeon"}\n' > plans/PROJ-7/raw/fetch.json; run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "unknown source"
links_raw rest; mv plans/PROJ-7/raw/issue.json "$SB/real.json"; ln -s "$SB/real.json" plans/PROJ-7/raw/issue.json
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "issue.json is a symlink"
links_raw mcp; mv plans/PROJ-7/raw/mcp-issue.json "$SB/real-mcp.json"; ln -s "$SB/real-mcp.json" plans/PROJ-7/raw/mcp-issue.json
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "mcp-issue.json is a symlink"
links_raw rest; mv plans/PROJ-7/raw/fetch.json "$SB/fetch.json"; ln -s "$SB/fetch.json" plans/PROJ-7/raw/fetch.json
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "fetch.json is a symlink"
rm -rf plans/PROJ-7/raw; cp -R "$TFX/raw-rest" "$SB/rawdir"; ln -s "$SB/rawdir" plans/PROJ-7/raw
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "raw/ is a symlink"
rm -rf plans/PROJ-7; mkdir -p "$SB/elsewhere"; cp -R "$TFX/raw-rest" "$SB/elsewhere/raw"; ln -s "$SB/elsewhere" plans/PROJ-7
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "plans/<KEY> is a symlink"
rm plans/PROJ-7; mv plans "$SB/plans-real"; ln -s "$SB/plans-real" plans; mkdir -p "$SB/plans-real/PROJ-7"; cp -R "$TFX/raw-rest" "$SB/plans-real/PROJ-7/raw"
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/" "plans/ is a symlink"

t "links: bad arguments exit 2; it needs no site config and never writes"
sandbox; links_raw rest; rm .asdlc/jira.conf
find . -path ./.git -prune -o -print | LC_ALL=C sort > "$TEST_TMP/before.lst"
run "$JC" links PROJ-7; assert_eq "$CODE/$OUT" "0/CAUSE PROJ-3 none
RELATED PROJ-9 none" "no jira.conf needed"
find . -path ./.git -prune -o -print | LC_ALL=C sort > "$TEST_TMP/after.lst"
cmp -s "$TEST_TMP/before.lst" "$TEST_TMP/after.lst" && ok || nok "links wrote a file"
assert_eq "$(git status --porcelain --ignored | LC_ALL=C sort | tr '\n' ' ')" "?? plans/ " "nothing but the fixture"
run "$JC" links; assert_eq "$CODE" "2" "no key"
run "$JC" links proj-7; assert_eq "$CODE" "2" "lower-case key"
run "$JC" links '../PROJ-7'; assert_eq "$CODE" "2" "path in key"
run "$JC" links PROJ-7 extra; assert_eq "$CODE" "2" "extra argument"
assert_contains "$ERR" "links <KEY>" "usage names links"

finish
