#!/usr/bin/env bash
# jira-context.sh fingerprint: the ticket fingerprint over REST raw dirs (pins, what changes it and what
# does not), then the one issue read and one entry point (SF-1, SF-2, N-5..N-10) that fetch, build,
# check and plan-state.sh stamp share; context-lib.sh's facts, and per fact the STALE verdict of a REST
# and an mcp plan. Fixture mode only: no network. The shared setup is in context-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/context-common.sh"

# ---- fingerprint ---------------------------------------------------------------------------
t "fingerprint: the same raw input twice gives the same value; the command needs no site config"
ctx_sandbox; run "$JC" fetch PROJ-1
BASE="$(fp plans/PROJ-1/raw)"
assert_contains "$BASE" "sha256:" "value"; assert_eq "$(fp plans/PROJ-1/raw)" "$BASE" "repeat"
mv .asdlc/jira.conf "$SB/jira.conf.off"
assert_eq "$("$JC" fingerprint plans/PROJ-1/raw)" "$BASE" "no config needed"
mv "$SB/jira.conf.off" .asdlc/jira.conf
run "$JC" fetch PROJ-1 >/dev/null 2>&1
assert_eq "$(fp plans/PROJ-1/raw)" "$BASE" "a second fetch of the same ticket"

# Pinned values: one literal per fixture, so a run on another machine (or another jq, awk, sort
# or sha) that hashes differently fails here instead of turning approved plans STALE. If the
# preimage changes on purpose, change asdlc-ticket-fp-v1 with it and update these.
# (M4b S1-5: the two fixture-text pins below moved once because the description fixtures were scrubbed of a
# domain word, critic #17; the preimage did not change, and the fp-nonstring pins are untouched.)
t "fingerprint: pinned values (the fixture ticket, and a non-text description through tojson)"
assert_eq "$BASE" "sha256:c6caef374b0952e74b2c7884f4776dc809d88d778ba2a573bcd4cce0a80549e1" "pinned fingerprint of the fixture raw dir"
assert_eq "$(fp "$FIXTURES/context/fp-nonstring")" "sha256:cae23bca8ac7b58d5a02c75fecd7a172178e2f08132ba3435e4249b3d10fdb0a" "pinned fingerprint with a non-string description"
differs_from() { :; }

same() {  # <what> <raw dir>
  assert_eq "$(fp "$2")" "$BASE" "$1 must not change the fingerprint"
}
differs() {  # <what> <raw dir>
  local v; v="$(fp "$2")"
  if [ "$v" != "$BASE" ] && [ -n "$v" ]; then ok; else nok "$1 must change the fingerprint"; fi
}

t "fingerprint: unchanged by a new pipeline comment, in both marker forms"
variant_comments x '.comments += [{"id":"900","body":"[asdlc] new bot note","created":"2026-02-01T00:00:00.000+0000"},{"id":"901","body":"\\[asdlc\\] escaped","created":"2026-02-02T00:00:00.000+0000"}]'
same "pipeline comments" "$SB/x"

t "fingerprint: unchanged by status, assignee, sprint, rank, updated, author, type, labels, priority, linked summaries"
variant x '.fields.status.name = "Done" | .fields.assignee = {"displayName":"Zed"} | .fields.customfield_10020 = [{"name":"Sprint 9"}]
           | .fields.customfield_10019 = "0|i0002z:" | .fields.updated = "2030-01-01T00:00:00.000+0000"
           | .fields.issuetype.name = "Story" | .fields.labels = ["x"] | .fields.priority = {"name":"Low"}
           | .fields.issuelinks[0].inwardIssue.fields.summary = "renamed" | .fields.issuelinks[0].inwardIssue.fields.status.name = "Done"'
same "ticket metadata" "$SB/x"
variant_comments x '.comments[0].author.displayName = "Someone else" | .comments[0].created = "2030-01-01T00:00:00.000+0000"'
same "comment author and timestamp" "$SB/x"

t "fingerprint: unchanged by a reversed comment order, CRLF line endings and trailing whitespace"
variant_comments x '.comments |= reverse'; same "reversed comment order" "$SB/x"
variant x '.fields.description |= gsub("\n"; "\r\n")'; same "CRLF description" "$SB/x"
variant x '.fields.description |= (split("\n") | map(. + "  \t") | join("\n"))'; same "trailing whitespace" "$SB/x"
variant x '.fields.description |= ("\n\n" + . + "\n\n  \n")'; same "surrounding blank lines" "$SB/x"
variant_comments x '.comments |= map(.body |= gsub("\n"; "\r\n"))'; same "CRLF comments" "$SB/x"
variant x '.fields.summary += "   "'; same "trailing spaces in the summary" "$SB/x"
# a comment that shows up on two pages counts once
rm -rf "${SB:?}/x"; cp -R plans/PROJ-1/raw "$SB/x"; cp plans/PROJ-1/raw/comments-0.json "$SB/x/comments-99.json"
same "a comment seen on two pages" "$SB/x"

t "fingerprint: changes with a new human comment, an edited comment, an edited description"
variant_comments x '.comments += [{"id":"900","body":"human follow-up","created":"2026-02-01T00:00:00.000+0000"}]'; differs "new human comment" "$SB/x"
variant_comments x '(.comments[] | select(.id == "105") | .body) += " (edited)"'; differs "edited comment" "$SB/x"
variant_comments x '.comments |= map(select(.id != "105"))'; differs "removed comment" "$SB/x"
variant x '.fields.description += " more"'; differs "edited description" "$SB/x"
variant x '.fields.description = null'; differs "removed description" "$SB/x"
variant x '.fields.summary += "!"'; differs "edited summary" "$SB/x"

t "fingerprint: changes with a new link, a new attachment, a changed parent"
variant x '.fields.issuelinks += [{"type":{"name":"Relates","inward":"relates to","outward":"relates to"},"outwardIssue":{"key":"PROJ-7","fields":{}}}]'
differs "new link" "$SB/x"
variant x '.fields.issuelinks |= map(select(.outwardIssue.key != "PROJ-6"))'; differs "removed link" "$SB/x"
variant x '.fields.issuelinks[0].type.name = "Relates"'; differs "changed link type" "$SB/x"
variant x '.fields.attachment += [{"id":"10099","filename":"n.png","mimeType":"image/png","size":1}]'; differs "new attachment" "$SB/x"
variant x '.fields.parent.key = "PROJ-8"'; differs "changed parent" "$SB/x"
variant x 'del(.fields.parent)'; differs "removed parent" "$SB/x"
variant x '.fields.parent.fields.summary = "renamed epic"'; same "the parent's own summary (only its key counts)" "$SB/x"

t "fingerprint: a different marker changes which comments count"
echo 'PIPELINE_COMMENT_MARKER=[other]' >> .asdlc/jira.conf
if [ "$("$JC" fingerprint plans/PROJ-1/raw)" != "$BASE" ]; then ok; else nok "marker ignored"; fi

# ---- one issue read, one entry point (SF-1, N-8, N-9, N-10, N-5) -----------------------------
issue_fields() {  # the fields= of the first issue GET in the request log
  requests | jq -r '[.[] | select(.method == "GET" and .path == "/rest/api/2/issue/PROJ-1")][0].args | map(select(startswith("fields="))) | .[0]'
}

t "fetch and check read the issue with an identical fields= (one ISSUE_FIELDS)"
ctx_sandbox; run "$JC" fetch PROJ-1; FF="$(issue_fields)"
assert_contains "$FF" "fields=summary,description" "fetch asks for fields"
approved_plan; run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "0" "check exit"
assert_eq "$(issue_fields)" "$FF" "check's issue request carries fetch's fields="

t "every source build can write is accepted by stamp, and is what the fingerprint file says"
BS="$(sed -n 's/^BUILD_SOURCES="\(.*\)"$/\1/p' "$S/jira-context.sh")"
assert_contains "$BS" "rest" "BUILD_SOURCES readable"
for src in $BS; do
  ctx_sandbox
  if [ "$src" = mcp ]; then mcp_caps; run "$JC" fetch PROJ-1 --source mcp; else run "$JC" fetch PROJ-1; fi
  run "$JC" build PROJ-1 --source "$src"; assert_eq "$CODE" "0" "build --source $src"
  assert_eq "$(sed -n 3p plans/PROJ-1/fingerprint)" "fingerprint_source: $src" "written source ($src)"
  printf '# PROJ-1: plan\n\n## Changes\n1. do it\n' > plans/PROJ-1.plan.md
  run "$PS" stamp plans/PROJ-1.plan.md; assert_eq "$CODE" "0" "stamp accepts $src"
  assert_eq "$("$PS" get plans/PROJ-1.plan.md fingerprint_source)" "$src" "stamped source ($src)"
done

t "build refuses an unknown or missing --source with exit 2"
ctx_sandbox; run "$JC" fetch PROJ-1
for bad in soap "" "rest mcp"; do
  run "$JC" build PROJ-1 --source "$bad"; assert_eq "$CODE" "2" "source [$bad]"; assert_contains "$ERR" "--source" "usage"
done
run "$JC" build PROJ-1 --source; assert_eq "$CODE" "2" "--source without a value"

t "fetch: a 503 on comment page 2 exits 1 and writes nothing"
ctx_sandbox; echo 503 > "fx/$API/issue/PROJ-1/comment.startAt-3.code"
run "$JC" fetch PROJ-1; assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "HTTP 503"
[ ! -e plans/PROJ-1/raw ] && [ ! -e plans/PROJ-1/context.md ] && [ ! -e plans/PROJ-1/fingerprint ] && ok || nok "something was written"
assert_eq "$(ls -a plans/PROJ-1 | grep -c '^\.fetch\.')" "0" "temp dir cleaned up"

t "fixture mode: said on stderr whenever fixtures are used; the stale check refuses it unless a test says so"
ctx_sandbox; run "$JC" fetch PROJ-1; assert_contains "$ERR" "fixture mode: Jira was not contacted" "fetch notice"
approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
run env -u ASDLC_TEST_FIXTURE_CHECK "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "21" "refused"; assert_contains "$OUT" "UNCHECKED fixture mode is for tests" "verdict"
assert_not_contains "$OUT" "FRESH"; assert_eq "$(requests)" "[]" "no request"; unchanged_plan "fixture refusal"
run env ASDLC_TEST_FIXTURE_CHECK=1 "$JC" check plans/PROJ-1.plan.md
assert_eq "$OUT/$CODE" "FRESH/0" "allowed for tests"; assert_contains "$ERR" "fixture mode: Jira was not contacted" "check notice"
run env ASDLC_TEST_FIXTURE_CHECK=0 "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "only the value 1 allows it"
cd "$SB" && ASDLC_FIXTURES="$SB/fx" run env -u ASDLC_TEST_FIXTURE_CHECK "$JC" check --fixtures "$SB/fx" plans/PROJ-1.plan.md
assert_eq "$CODE" "21" "--fixtures is refused the same way"

t "the transport functions never end the script (N-9): no exit in them"
for fn in fetch_comments rest_read_issue source_read; do
  body="$(awk -v f="$fn" '$0 ~ "^" f "\\(\\)" {on=1} on {print} on && /^}/ {exit}' "$S/jira-context.sh")"
  assert_contains "$body" "$fn()" "found $fn"
  if printf '%s\n' "$body" | grep -E '(^|[^A-Za-z_-])exit([^A-Za-z_-]|$)' >/dev/null; then nok "$fn calls exit"; else ok; fi
done

t "SF-2: the facts output holds exactly the six facts the fingerprint and the change report know (both sources)"
# A new key in facts reaches the snapshot on its own, but the fingerprint and describe_changes list
# the facts by hand. This fails until a seventh key is added HERE, which is the reminder to give it a
# fingerprint line and a describe_changes rule (the per-fact test below then has to cover it).
FACT_KEYS='["attachments","comments","description","links","parent","summary"]'
facts_keys() {  # <rawdir>: the sorted key set of the facts of a raw dir, whichever its source
  ( . "$ROOT/plugins/asdlc/scripts/fp-sources.sh"; . "$S/context-lib.sh"; PIPELINE_COMMENT_MARKER='[asdlc]'
    snapshot "$1" "$SB/facts.json" && jq -c 'keys' "$SB/facts.json" )
}
ctx_sandbox; run "$JC" fetch PROJ-1
assert_eq "$(facts_keys plans/PROJ-1/raw)" "$FACT_KEYS" "REST: the facts' key set"
mcp_sandbox; run "$JC" fetch PROJ-1 --source mcp
assert_eq "$(facts_keys plans/PROJ-1/raw)" "$FACT_KEYS" "mcp: the facts' key set"
assert_eq "$(jq -c '[.comments, .links, .attachments] | map(length > 0)' "$SB/facts.json")" "[true,true,true]" "mcp: the fixture has comments, links and attachments"
assert_eq "$(jq -r '.parent' "$SB/facts.json")" "PROJ-0" "mcp: the fixture has a parent"
ctx_sandbox; run "$JC" fetch PROJ-1; run "$JC" fingerprint plans/PROJ-1/raw; assert_contains "$OUT" "sha256:"

t "N-5: fetch.json records a hash of the marker; a changed marker is named in the report"
assert_eq "$(jq -r '.marker_sha256' plans/PROJ-1/raw/fetch.json | awk '{print length($0)}')" "64" "marker_sha256 in fetch.json"
approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
echo 'PIPELINE_COMMENT_MARKER=[other]' >> .asdlc/jira.conf
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE/$OUT" "17/STALE ticket changed (pipeline marker changed since the plan was made)" "named"
assert_contains "$(cat plans/PROJ-1/changes.md)" "PIPELINE_COMMENT_MARKER" "changes.md says why"

# ---- SF-2 per fact, over REST and mcp plans ---------------------------------------------
t "SF-2: changing any one fact changes the fingerprint (STALE) and changes.md names it, for both sources"
LINK='{"type":{"name":"Relates","inward":"relates to","outward":"relates to"},"outwardIssue":{"key":"PROJ-7","fields":{}}}'
ATT='{"id":"10099","filename":"n.png","mimeType":"image/png","size":1}'
fact_case() {  # <source> <fact> <jq filter on the issue (REST) or node (mcp)> <verdict> <changes.md fragment>
  local src="$1" fact="$2" f="$3"
  if [ "$src" = rest ]; then
    ctx_sandbox; approved_plan
    if [ "$fact" = comments ]; then edit_fx issue/PROJ-1/comment.json "$f"; else edit_fx issue/PROJ-1.json "$f"; fi
  else
    mcp_approved_plan; check_caps "$f"
  fi
  run "$JC" check plans/PROJ-1.plan.md
  assert_eq "$CODE" "17" "$src $fact: STALE"; assert_eq "$(printf '%s' "$OUT" | head -n1)" "STALE $4" "$src $fact: verdict"
  assert_contains "$(cat plans/PROJ-1/changes.md)" "$5" "$src $fact: changes.md"
}
for src in rest mcp; do
  if [ "$src" = rest ]; then CEDIT='(.comments[] | select(.id == "105") | .body) += " (edited)"'
  else CEDIT='(.fields.comment.comments[] | select(.id == "105") | .body) += " (edited)"'; fi
  fact_case "$src" summary '.fields.summary += " v2"' "title edited" "## Title edited"
  fact_case "$src" description '.fields.description += " more"' "description edited" "## Description edited (diff, old to new)"
  fact_case "$src" comments "$CEDIT" "1 edited comment" $'## Edited comments (ids)\n- 105'
  fact_case "$src" parent '.fields.parent.key = "PROJ-8"' "parent changed" "- from PROJ-0 to PROJ-8"
  fact_case "$src" links ".fields.issuelinks += [$LINK]" "1 link added" "- outward Relates PROJ-7"
  fact_case "$src" attachments ".fields.attachment += [$ATT]" "1 attachment added" $'## Attachments added (ids)\n- 10099'
done

finish
