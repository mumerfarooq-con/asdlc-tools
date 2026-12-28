#!/usr/bin/env bash
# jira-context.sh check over REST: the stale check of an approved plan (FRESH, STALE, UNCHECKED, not
# applicable), the plan-state.sh status it sets, .prev and changes.md. Fixture mode only: no network.
# The shared setup is in context-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/context-common.sh"

# ---- check (the stale check) ---------------------------------------------------------------
t "check: an interrupted re-plan keeps changes.md; a .prev with another fingerprint drops it"
ctx_sandbox; approved_plan
edit_fx issue/PROJ-1/comment.json '.total = 6'
edit_fx issue/PROJ-1/comment.startAt-3.json '.total = 6 | .comments += [{"id":"106","author":{"displayName":"Pat Product"},"body":"Please also cover the dark theme.","created":"2026-02-03T00:00:00.000+0000"}]'
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "17" "exit"
assert_contains "$(cat plans/PROJ-1/changes.md)" "Approved fingerprint: $(sed -n 's/^ticket_fingerprint: //p' plans/PROJ-1.plan.prev.md)" "changes.md names the fingerprint it compared against"
run "$JC" fetch PROJ-1; assert_eq "$CODE" "0" "re-plan fetch"
[ ! -e plans/PROJ-1.plan.md ] && ok || nok "plan still in place"
assert_contains "$(cat plans/PROJ-1/changes.md)" $'## New comments (ids)\n- 106' "kept by the first fetch"
cp plans/PROJ-1/changes.md "$SB/changes.kept"
run "$JC" fetch PROJ-1; assert_eq "$CODE" "0" "fetch after the interrupted re-plan"
cmp -s plans/PROJ-1/changes.md "$SB/changes.kept" && ok || nok "changes.md lost after an interrupted re-plan"
sed "s/^ticket_fingerprint: .*/ticket_fingerprint: sha256:$(printf 'b%.0s' $(seq 1 64))/" plans/PROJ-1.plan.prev.md > plans/t && mv plans/t plans/PROJ-1.plan.prev.md
run "$JC" fetch PROJ-1; assert_eq "$CODE" "0" "fetch after a newer manual replan"
[ ! -e plans/PROJ-1/changes.md ] && ok || nok "an old changes.md was carried into a later replan"

t "check: an unchanged ticket is FRESH (exit 0), the plan is byte-identical, and nothing but GETs is sent"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" "FRESH" "verdict"; unchanged_plan fresh
assert_eq "$(requests | jq -r '[.[] | select(.method != "GET")] | length')" "0" "only GETs"
assert_not_contains "$(gets)" "PROJ-0" "the parent was fetched"; assert_not_contains "$(gets)" "attachment/content" "a download"
assert_eq "$(requests | jq -r '[.[] | select(.path | endswith("/comment"))] | length')" "2" "both comment pages"
assert_eq "$(ls -a "$SB" | grep -c '^\.fetch\.')" "0" "no stray temp dir"

t "check: FRESH despite a status change, a new pipeline comment (both forms) and a new updated time"
edit_fx issue/PROJ-1.json '.fields.status.name = "Done" | .fields.updated = "2031-01-01T00:00:00.000+0000"'
edit_fx issue/PROJ-1/comment.startAt-3.json '.total = 7 | .comments += [{"id":"900","body":"[asdlc] note","created":"2026-02-01T00:00:00.000+0000"},{"id":"901","body":"\\[asdlc\\] note","created":"2026-02-01T00:00:00.000+0000"}]'
edit_fx issue/PROJ-1/comment.json '.total = 7'
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$OUT/$CODE" "FRESH/0"; unchanged_plan "metadata only"

t "check: a new human comment is STALE (exit 17): stale status, .prev, changes.md, only GETs"
ctx_sandbox; approved_plan
edit_fx issue/PROJ-1/comment.json '.total = 6'
edit_fx issue/PROJ-1/comment.startAt-3.json '.total = 6 | .comments += [{"id":"106","author":{"displayName":"Pat Product"},"body":"Please also cover the dark theme.","created":"2026-02-03T00:00:00.000+0000"}]'
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "17" "exit"; assert_eq "$OUT" "STALE 1 new comment" "verdict line"
assert_eq "$("$PS" get plans/PROJ-1.plan.md status)" "stale" "status"
run "$PS" check plans/PROJ-1.plan.md; assert_eq "$OUT/$CODE" "STALE/17" "plan-state agrees"
assert_file plans/PROJ-1.plan.prev.md; assert_eq "$("$PS" get plans/PROJ-1.plan.prev.md status)" "stale" ".prev was copied after the status change"
assert_eq "$(sed '1,/^-->/d' plans/PROJ-1.plan.prev.md)" "$(sed '1,/^-->/d' plans/PROJ-1.plan.md)" ".prev body"
CH="$(cat plans/PROJ-1/changes.md)"
assert_contains "$CH" "# Changes to PROJ-1 since the plan was approved" "heading"
assert_contains "$CH" $'## New comments (ids)\n- 106' "comment id"
assert_not_contains "$CH" "dark theme" "comment text is not copied"
assert_not_contains "$CH" "Description edited" "no description section"
assert_eq "$(requests | jq -r '[.[] | select(.method != "GET")] | length')" "0" "only GETs"
assert_eq "$(ls -a plans | grep -c 'XXXXXX\|\.tmp')" "0" "no temp files left in plans/"

t "check: an edited description and a removed comment: summary, 200-line-capped diff"
ctx_sandbox; approved_plan
edit_fx issue/PROJ-1.json '.fields.description += "\nA brand new requirement line."'
edit_fx issue/PROJ-1/comment.json '.total = 4'
edit_fx issue/PROJ-1/comment.startAt-3.json '.total = 4 | .comments |= map(select(.id != "101"))'
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "17" "exit"; assert_eq "$OUT" "STALE 1 removed comment, description edited" "verdict line"
CH="$(cat plans/PROJ-1/changes.md)"
assert_contains "$CH" $'## Removed comments (ids)\n- 101' "removed id"
assert_contains "$CH" "## Description edited (diff, old to new)" "diff heading"
assert_contains "$CH" "+A brand new requirement line." "diff line"
assert_not_contains "$CH" "--- " "no diff file header"
ctx_sandbox; approved_plan
edit_fx issue/PROJ-1.json '.fields.description = ([range(300) | "line \(.)"] | join("\n"))'
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "17" "exit"
assert_contains "$(cat plans/PROJ-1/changes.md)" "(diff cut at 200 lines)" "cap"
assert_eq "$(grep -c '^[-+ ]line\|^[-+]' plans/PROJ-1/changes.md | awk '{print ($1 <= 202) ? "ok" : $1}')" "ok" "at most 200 diff lines"

t "check: an edited comment, a new link, a new attachment, a changed parent, an edited title"
ctx_sandbox; approved_plan
edit_fx issue/PROJ-1/comment.json '(.comments[] | select(.id == "105") | .body) += " (edited)"'
edit_fx issue/PROJ-1.json '.fields.issuelinks += [{"type":{"name":"Relates","inward":"relates to","outward":"relates to"},"outwardIssue":{"key":"PROJ-7","fields":{}}}] | .fields.attachment += [{"id":"10099","filename":"n.png","mimeType":"image/png","size":1}] | .fields.parent.key = "PROJ-8" | .fields.summary += " v2"'
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$OUT" "STALE 1 edited comment, title edited, parent changed, 1 link added, 1 attachment added" "verdict line"
CH="$(cat plans/PROJ-1/changes.md)"
assert_contains "$CH" $'## Edited comments (ids)\n- 105'; assert_contains "$CH" "- from PROJ-0 to PROJ-8"
assert_contains "$CH" "- outward Relates PROJ-7"; assert_contains "$CH" "- 10099"
assert_contains "$CH" "+Course page shows wrong badge v2" "title diff"

t "check: a plan that was reset from executing is checked like any approved plan; the report names its branch"
ctx_sandbox; approved_plan
"$PS" set plans/PROJ-1.plan.md branch feature/PROJ-1-badge >/dev/null
"$PS" set plans/PROJ-1.plan.md status executing >/dev/null; "$PS" reset-executing plans/PROJ-1.plan.md >/dev/null
edit_fx issue/PROJ-1.json '.fields.description += " more"'
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "17" "exit"; assert_eq "$OUT" $'STALE description edited\nbranch: feature/PROJ-1-badge' "verdict and branch"
assert_contains "$(cat plans/PROJ-1/changes.md)" "Branch: feature/PROJ-1-badge" "branch in changes.md"

t "check: when the plan's own raw/ is gone or altered, STALE still holds and says details are unavailable"
ctx_sandbox; approved_plan; rm -rf plans/PROJ-1/raw
edit_fx issue/PROJ-1.json '.fields.description += " more"'
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE/$OUT" "17/STALE ticket changed (details unavailable)"; assert_contains "$(cat plans/PROJ-1/changes.md)" "cannot be listed"
ctx_sandbox; approved_plan; jq -c '.fields.description += " tampered"' plans/PROJ-1/raw/issue.json > "$SB/t" && mv "$SB/t" plans/PROJ-1/raw/issue.json
edit_fx issue/PROJ-1.json '.fields.description += " more"'
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE/$OUT" "17/STALE ticket changed (details unavailable)" "raw/ no longer hashes to the header value"

t "check: HTTP failures on the issue are UNCHECKED (exit 21); the plan, .prev and changes.md are untouched"
for c in 000 401 403 404 429 500 503; do
  ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
  echo "$c" > "fx/$API/issue/PROJ-1.code"
  edit_fx issue/PROJ-1.json '.fields.description += " changed too"'   # even a changed ticket must not be judged on a failed read
  run "$JC" check plans/PROJ-1.plan.md
  assert_eq "$CODE" "21" "exit ($c)"; assert_contains "$OUT" "UNCHECKED" "verdict ($c)"; assert_not_contains "$OUT" "FRESH"; unchanged_plan "$c"
done
ctx_sandbox; approved_plan; echo 429 > "fx/$API/issue/PROJ-1.code"
run "$JC" check plans/PROJ-1.plan.md; assert_contains "$ERR" "rate limiting" "429 hint"

t "check: a failure on comment page 2, a short page and a malformed page are UNCHECKED"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
echo 503 > "fx/$API/issue/PROJ-1/comment.startAt-3.code"
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "21" "503 on page 2"; assert_contains "$OUT" "UNCHECKED comments of PROJ-1 could not be read completely"; assert_contains "$OUT" "HTTP 503"; unchanged_plan "page 2 503"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
edit_fx issue/PROJ-1/comment.json '.total = 6'; edit_fx issue/PROJ-1/comment.startAt-3.json '.total = 6'
echo '{"startAt":5,"maxResults":3,"total":6,"comments":[]}' > "fx/$API/issue/PROJ-1/comment.startAt-5.json"
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "21" "pages short of the total"; assert_contains "$OUT" "did not add up"; unchanged_plan "short pages"
assert_eq "$(requests | jq '[.[] | select(.path | endswith("/comment"))] | length')" "6" "retried once"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
echo '{"startAt":3,"total":5,"comments":"nope"}' > "fx/$API/issue/PROJ-1/comment.startAt-3.json"
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "malformed page"; unchanged_plan "malformed page"

t "check: a moved key and malformed ticket data are UNCHECKED"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
edit_fx issue/PROJ-1.json '.key = "PROJ-2"'
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "moved key"; assert_contains "$OUT" "different ticket"; unchanged_plan "moved key"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
edit_fx issue/PROJ-1.json '.fields.attachment[0].id = "10001x"'
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "bad attachment id"; assert_contains "$OUT" "malformed"; unchanged_plan "malformed data"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
echo '<html>gateway</html>' > "fx/$API/issue/PROJ-1.json"
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "HTML instead of JSON"; unchanged_plan "html"

t "check: a timeout (curl exit 28) and a missing config are UNCHECKED"
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"
unset ASDLC_FIXTURES; export FAKECURL_LOG="$SB/curl.log"; : > "$FAKECURL_LOG"
PATH="$ROOT/tests/jira/fakebin:$PATH" JIRA_EMAIL=me@example.com JIRA_TOKEN=s3cr3t-value FAKECURL_EXIT=28 FAKECURL_CODE=000 run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "21" "timeout"; assert_contains "$OUT" "UNCHECKED could not reach Jira"; unchanged_plan "timeout"
assert_contains "$(cat "$FAKECURL_LOG")" "--max-time" "requests carry a time limit"
assert_not_contains "$OUT$ERR" "s3cr3t-value" "token on output"
unset FAKECURL_LOG
ctx_sandbox; approved_plan; cp plans/PROJ-1.plan.md "$SB/before"; mv .asdlc/jira.conf "$SB/jira.conf.off"
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "no config"; assert_contains "$OUT" "UNCHECKED"; unchanged_plan "no config"
mv "$SB/jira.conf.off" .asdlc/jira.conf
sed 's/^JIRA_BASE_URL=.*/JIRA_BASE_URL=http:\/\/evil.example.com/' .asdlc/jira.conf > "$SB/c" && mv "$SB/c" .asdlc/jira.conf
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "refused URL"; unchanged_plan "refused URL"
assert_eq "$(requests)" "[]" "no request"

t "check: an mcp plan with no MCP request is UNCHECKED (connect or replan), never over REST; an unknown source is UNCHECKED"
ctx_sandbox; approved_plan
sed 's/^fingerprint_source: .*/fingerprint_source: mcp/' plans/PROJ-1.plan.md > "$SB/t" && mv "$SB/t" plans/PROJ-1.plan.md; cp plans/PROJ-1.plan.md "$SB/before"
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "21" "exit"; assert_contains "$OUT" "UNCHECKED no open MCP request for PROJ-1" "reason"
assert_contains "$OUT" "connect the Atlassian MCP (/mcp), or /asdlc:plan replan PROJ-1 to plan over REST" "the connect-or-replan message"
assert_eq "$(requests)" "[]" "no request"; unchanged_plan "mcp"
sed 's/^fingerprint_source: .*/fingerprint_source: x y/' plans/PROJ-1.plan.md > "$SB/t" && mv "$SB/t" plans/PROJ-1.plan.md
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "21" "odd source"

t "check: not applicable gives exit 2 and no request (no fingerprint, not RUNNABLE, not a Jira ticket, no plan, bad usage)"
ctx_sandbox; run "$JC" fetch PROJ-1 >/dev/null 2>&1; printf '# p\n\n## Changes\n1. x\n' > plans/PROJ-1.plan.md
rm plans/PROJ-1/fingerprint; "$PS" stamp plans/PROJ-1.plan.md >/dev/null
assert_eq "$("$PS" get plans/PROJ-1.plan.md ticket_fingerprint)" "" "stamped without a fingerprint"
approve_plan plans/PROJ-1.plan.md; : > "$ASDLC_FIXTURE_LOG"
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "2" "no fingerprint"; assert_contains "$ERR" "re-plan"; assert_eq "$OUT" "" "stdout"
ctx_sandbox; approved_plan; sed "1,/^-->/s/^status: .*/status: pending/" plans/PROJ-1.plan.md > "$SB/t" && mv "$SB/t" plans/PROJ-1.plan.md
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "2" "pending"; assert_contains "$ERR" "not RUNNABLE"
for st in executing done stale needs-info; do
  sed "1,/^-->/s/^status: .*/status: $st/" plans/PROJ-1.plan.md > "$SB/t" && mv "$SB/t" plans/PROJ-1.plan.md
  run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE" "2" "$st"
done
ctx_sandbox; mkdir plans; printf '# prd plan\n\n## Changes\n1. x\n' > plans/my-prd.plan.md; "$PS" stamp plans/my-prd.plan.md >/dev/null
approve_plan plans/my-prd.plan.md
run "$JC" check plans/my-prd.plan.md; assert_eq "$CODE" "2" "non-Jira id"; assert_contains "$ERR" "not a Jira key"
run "$JC" check plans/PROJ-9.plan.md; assert_eq "$CODE" "2" "no plan file"
run "$JC" check; assert_eq "$CODE" "2" "no argument"; run "$JC" check a b; assert_eq "$CODE" "2" "two arguments"
run "$JC" check plans/my-prd.md; assert_eq "$CODE" "2" "not a plan file name"
assert_eq "$(requests)" "[]" "no request on any refusal"

finish
