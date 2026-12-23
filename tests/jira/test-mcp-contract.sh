#!/usr/bin/env bash
# The MCP capture contract, end to end (PR #8 SF-3). Every chain here is real on all three sides:
# the script that opens the request prints the call, the REAL hooks/mcp-capture.sh stores what that
# call returned, and the REAL consumer reads what the hook stored. Nothing in a chain is written by
# hand except the (synthetic) tool_response, so a change to the envelope, the request schema, the
# expiry or the nonce on one side fails here even when each half still passes its own tests.
# No MCP server, no network, no Jira: the stdin JSON the hook gets is built from the printed call.
. "$(dirname "$0")/helpers.sh"
JC="$S/jira-context.sh"; PS="$SHARED/plan-state.sh"; HOOK="$ROOT/plugins/asdlc/hooks/mcp-capture.sh"
MCPFX="$FIXTURES/context-mcp"
SERVER=fixture_atlassian
export ASDLC_JIRA_MCP_SERVER="$SERVER" ASDLC_TEST_FIXTURE_CHECK=1
unset JIRA_EMAIL JIRA_TOKEN
# The session the scripts and the hook see (never the developer's own; $$ stands in for the claude process).
export CLAUDE_PID=$$ CLAUDE_CODE_SESSION_ID=sess-1
OS="open-feature-x-$(printf '%s' feature/x | cksum | cut -d' ' -f1)@sess-1"     # this session's bb slot of source branch feature/x
TR=plans/PROJ-1/.mcp/sess-1/request.json     # this session's ticket request of PROJ-1

# Feed the hook the call the opener printed ({tool, args}) and a tool_response body. Sets OUT/ERR/CODE.
hook_call() {  # <printed call json> <response json> [hook mode]
  local in; in="$(jq -nc --argjson c "$1" --arg r "$2" '
    {session_id: "sess-1", cwd: "/x", hook_event_name: "PostToolUse", tool_name: $c.tool, tool_input: $c.args,
     tool_response: [{type: "text", text: $r}], tool_use_id: "toolu_x"}')"
  run env CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "$1" | "$2" "${@:3}"' _ "$in" "$HOOK" ${3:+"$3"}
}
receipt_text() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.updatedMCPToolOutput // empty' 2>/dev/null; }
# After a hook run: it captured (its receipt says so) and withheld the response.
captured() {  # <what>
  assert_eq "$CODE" "0" "$1: hook exit"
  assert_contains "$(receipt_text)" "captured" "$1: receipt"
}
ctx_sandbox() { sandbox "$@"; use_fixtures context; mkdir -p "fx/jira/rest/api/2/attachment/content"; printf '\211PNG\r\n\032\n\000\001' > "fx/jira/rest/api/2/attachment/content/10001.json"; }

# ---- jira-context.sh: mcp-request -> hook (issue, then the parent it names) -> fetch -> build ----
t "contract: mcp-request, the hook's issue and parent captures, then fetch --source mcp and build"
ctx_sandbox
run "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "0" "mcp-request exit"; CALL="$OUT"
hook_call "$CALL" "$(cat "$MCPFX/issue.response.json")"; captured "issue"
NEXTCALL="$(receipt_text | sed -n 's/.*exactly these args, then run [^:]*: //p')"
assert_eq "$(printf '%s' "$NEXTCALL" | jq -r '.args.issueIdOrKey' 2>/dev/null)" "PROJ-0" "the receipt names the parent call"
hook_call "$NEXTCALL" "$(cat "$MCPFX/parent.response.json")"; captured "parent"
run "$JC" fetch PROJ-1 --source mcp
assert_eq "$CODE" "0" "fetch exit"; assert_contains "$OUT" "parent PROJ-0" "fetch saw the parent the hook captured"
assert_eq "$(sed -n 3p plans/PROJ-1/fingerprint)" "fingerprint_source: mcp" "source"
assert_eq "$(jq -r '.source' plans/PROJ-1/raw/fetch.json)" "mcp" "fetch.json"
run "$JC" build PROJ-1 --source mcp; assert_eq "$CODE" "0" "build exit"
assert_contains "$(cat plans/PROJ-1/context.md)" "# PROJ-1:" "context.md built"

# ---- jira-context.sh check on an approved mcp plan: FRESH, then STALE after a changed capture ----
t "contract: check over MCP is FRESH on the same ticket and STALE after the hook stores a changed one"
printf '# PROJ-1: plan\n\n## Changes\n1. do it\n' > plans/PROJ-1.plan.md
"$PS" stamp plans/PROJ-1.plan.md >/dev/null
approve_plan plans/PROJ-1.plan.md
assert_eq "$("$PS" get plans/PROJ-1.plan.md fingerprint_source)" "mcp" "an mcp plan"
run "$JC" mcp-request PROJ-1 --for check; CALL="$OUT"
hook_call "$CALL" "$(cat "$MCPFX/issue.response.json")"; captured "check capture"
run "$JC" check plans/PROJ-1.plan.md; assert_eq "$CODE/$OUT" "0/FRESH" "unchanged ticket"
run "$JC" mcp-request PROJ-1 --for check; CALL="$OUT"
hook_call "$CALL" "$(jq -c '.issues.nodes[0].fields.comment.comments[0].body = "Edited: the copy changed."' "$MCPFX/issue.response.json")"; captured "changed capture"
run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "17" "exit"; assert_eq "$(printf '%s' "$OUT" | head -n1)" "STALE 1 edited comment" "verdict"
assert_not_contains "$OUT$ERR" "Edited: the copy changed." "no comment text on stdout/stderr"

# ---- jira-transition.sh --mcp-args -> hook (both reads) -> --from-mcp ----------------------
t "contract: transition --mcp-args, the hook's two captures, then --from-mcp prints the write"
sandbox 'STATUS_TESTING=QA'; use_fixtures basic
run "$S/jira-transition.sh" --mcp-args PROJ-1; assert_eq "$CODE" "0" "--mcp-args exit"
READ1="$(printf '%s\n' "$OUT" | sed -n 1p)"; READ2="$(printf '%s\n' "$OUT" | sed -n 2p)"
hook_call "$READ1" '{"issues":{"nodes":[{"key":"PROJ-1","fields":{"status":{"name":"To Do"}}}]}}'; captured "status read"
hook_call "$READ2" '{"transitions":[{"id":"21","name":"Start work","to":{"name":"In Progress"}},{"id":"31","name":"Ready for QA","to":{"name":"QA"}}]}'; captured "transitions read"
run "$S/jira-transition.sh" --from-mcp PROJ-1 :testing
assert_eq "$CODE" "0" "--from-mcp exit"; assert_eq "$(printf '%s\n' "$OUT" | sed -n 1p)" "TRANSITION 31" "the id the hook-stored list gave"
assert_eq "$(printf '%s\n' "$OUT" | sed -n 2p | jq -c '.args.transition')" '{"id":"31"}' "the write call"

t "contract: after the write, --verify-args prints the read-back call, the hook stores it, --verify-from-mcp prints MOVED or NOT MOVED"
run "$S/jira-transition.sh" --verify-args PROJ-1; assert_eq "$CODE" "0" "--verify-args exit"; VCALL="$OUT"
hook_call "$VCALL" '{"issues":{"nodes":[{"key":"PROJ-1","fields":{"status":{"name":"To Do"}}}]}}'; captured "verify read"
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 :testing
assert_eq "$CODE" "3" "still To Do: exit"; assert_contains "$ERR" 'NOT MOVED: status is "To Do", expected "QA"' "message"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
hook_call "$VCALL" '{"issues":{"nodes":[{"key":"PROJ-1","fields":{"status":{"name":"QA"}}}]}}'; captured "second verify read"
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 :testing
assert_eq "$CODE/$OUT" '0/MOVED "QA"' "moved"

# ---- jira-notify.sh --adf -> the guard and the hook -> --from-mcp --------------------------
t "contract: notify --adf arms the guard, the hook stores the comment id, --from-mcp prints it"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1'; use_fixtures basic
run "$S/jira-notify.sh" --adf PROJ-1 "Ready."; assert_eq "$CODE" "0" "--adf exit"; ADF="$OUT"
CLOUD="$(jq -r '.cloud_id' "$TR")"
WRITE="$(jq -nc --arg t "mcp__${SERVER}__addCommentToJiraIssue" --arg c "$CLOUD" --arg b "$ADF" \
  '{tool: $t, args: {cloudId: $c, issueIdOrKey: "PROJ-1", contentFormat: "adf", commentBody: $b}}')"
run env CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "$1" | "$2" guard' _ \
  "$(jq -nc --argjson w "$WRITE" '{session_id: "s", hook_event_name: "PreToolUse", tool_name: $w.tool, tool_input: $w.args}')" "$HOOK"
assert_eq "$CODE/$ERR" "0/" "the guard lets the printed body through"
hook_call "$WRITE" '{"id":"10042","body":"never stored"}'; captured "comment write"
run "$S/jira-notify.sh" --from-mcp PROJ-1; assert_eq "$CODE/$OUT" "0/COMMENT 10042" "the id the hook stored"

# ---- jira-mine.sh --mcp-args -> hook -> --from-mcp -----------------------------------------
t "contract: mine --mcp-args, the hook's search capture, then --from-mcp lists the tickets"
sandbox
run "$S/jira-mine.sh" --mcp-args --anyone --any-status; assert_eq "$CODE" "0" "--mcp-args exit"; CALL="$OUT"
hook_call "$CALL" '{"issues":{"nodes":[{"key":"PROJ-1","fields":{"summary":"Ticket 1","status":{"name":"To Do"},"priority":{"name":"High"},"issuetype":{"name":"Bug"},"labels":["web"]}}],"pageInfo":{"hasNextPage":false,"endCursor":null}}}'
captured "search"
run "$S/jira-mine.sh" --from-mcp --anyone --any-status
assert_eq "$CODE" "0" "--from-mcp exit"; assert_eq "$(jq -c '[.[].key]' <<<"$OUT")" '["PROJ-1"]' "the ticket the hook stored"

t "contract: two sessions fetch sibling tickets; one parent call is stored for both and both fetches see it"
ctx_sandbox
run "$JC" mcp-request PROJ-1 --for fetch; C1="$OUT"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$JC" mcp-request PROJ-2 --for fetch; C2="$OUT"
hook_call "$C1" "$(cat "$MCPFX/issue.response.json")"; captured "issue PROJ-1"
P1CALL="$(receipt_text | sed -n 's/.*exactly these args, then run [^:]*: //p')"
hook_call "$C2" "$(jq -c '.issues.nodes[0].key = "PROJ-2"' "$MCPFX/issue.response.json")"; captured "issue PROJ-2"
P2CALL="$(receipt_text | sed -n 's/.*exactly these args, then run [^:]*: //p')"
assert_eq "$P2CALL" "$P1CALL" "both receipts name the same parent call"
hook_call "$P1CALL" "$(cat "$MCPFX/parent.response.json")"; captured "the shared parent"
assert_contains "$(receipt_text)" "the parent of each of PROJ-1 PROJ-2" "the receipt names both children"
run "$JC" fetch PROJ-1 --source mcp; assert_eq "$CODE" "0" "fetch PROJ-1"; assert_contains "$OUT" "parent PROJ-0" "PROJ-1 saw the parent"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$JC" fetch PROJ-2 --source mcp; assert_eq "$CODE" "0" "fetch PROJ-2"; assert_contains "$OUT" "parent PROJ-0" "PROJ-2 saw the parent"

t "contract: two sessions fetch the same ticket; each fetch reads its own slot, and the first to finish leaves the other's"
ctx_sandbox
run "$JC" mcp-request PROJ-1 --for fetch; C1="$OUT"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$OUT" "$C1" "the same printed call"
hook_call "$C1" "$(cat "$MCPFX/issue.response.json")"; captured "the one issue call"
PCALL="$(receipt_text | sed -n 's/.*exactly these args, then run [^:]*: //p')"
hook_call "$PCALL" "$(cat "$MCPFX/parent.response.json")"; captured "the one parent call"
run "$JC" fetch PROJ-1 --source mcp; assert_eq "$CODE" "0" "session 1 fetches"; assert_contains "$OUT" "parent PROJ-0" "session 1 saw the parent"
[ ! -e "$TR" ] && [ -f plans/PROJ-1/.mcp/sess-2/request.json ] && ok || nok "session 1's fetch closed only its own request"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$JC" fetch PROJ-1 --source mcp; assert_eq "$CODE" "0" "session 2 fetches"; assert_contains "$OUT" "parent PROJ-0" "session 2 saw the parent"
[ ! -e plans/PROJ-1/.mcp ] && ok || nok "both used up"

t "contract: two sessions run the same search; the one call is stored for both and each --from-mcp lists it"
sandbox
run "$S/jira-mine.sh" --mcp-args --anyone --any-status; CALL="$OUT"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/jira-mine.sh" --mcp-args --anyone --any-status; assert_eq "$OUT" "$CALL" "the same printed call"
hook_call "$CALL" '{"issues":{"nodes":[{"key":"PROJ-1","fields":{"summary":"Ticket 1","status":{"name":"To Do"},"priority":{"name":"High"},"issuetype":{"name":"Bug"},"labels":["web"]}}],"pageInfo":{"hasNextPage":false,"endCursor":null}}}'
captured "the shared search"
run "$S/jira-mine.sh" --from-mcp --anyone --any-status; assert_eq "$CODE/$(jq -c '[.[].key]' <<<"$OUT")" '0/["PROJ-1"]' "session 1"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/jira-mine.sh" --from-mcp --anyone --any-status; assert_eq "$CODE/$(jq -c '[.[].key]' <<<"$OUT")" '0/["PROJ-1"]' "session 2"

t "contract: two sessions comment on one PR; each --from-mcp reads the id of its own call"
sandbox 'BB_TRANSPORT=mcp'
export ASDLC_BB_MCP_SERVER=bbfixture ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1
run "$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] from one"; C1="$OUT"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] from two"; C2="$OUT"
hook_call "$C1" '{"id": 701, "links": {"html": {"href": "https://bitbucket.example.test/c/701"}}}' bb; assert_contains "$(receipt_text)" "(id 701)" "session 1's call"
hook_call "$C2" '{"id": 702, "links": {"html": {"href": "https://bitbucket.example.test/c/702"}}}' bb; assert_contains "$(receipt_text)" "(id 702)" "session 2's call"
run "$S/bb-pr-comment.sh" --from-mcp 7; assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "session 1 completes"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/bb-pr-comment.sh" --from-mcp 7; assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "session 2 completes"
unset ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE

# ---- bb-open-pr.sh --mcp-args -> the hook's bb mode -> --from-mcp (test profile) -----------
t "contract: bb-open-pr --mcp-args, the hook's bb capture, then --from-mcp prints '<id> <url>'"
sandbox 'BB_TRANSPORT=mcp'
export ASDLC_BB_MCP_SERVER=bbfixture ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1
URL="https://bitbucket.example.test/acme/widgets/pull-requests/42"
run "$S/bb-open-pr.sh" --mcp-args feature/x "Add x"; assert_eq "$CODE" "0" "--mcp-args exit"; CALL="$OUT"
hook_call "$CALL" "$(jq -nc --arg u "$URL" '{id: 42, title: "never stored", links: {html: {href: $u}}}')" bb
assert_contains "$(receipt_text)" "captured the Bitbucket response (id 42)" "bb receipt"
run "$S/bb-open-pr.sh" --from-mcp feature/x; assert_eq "$CODE/$OUT" "0/42 $URL" "the id and url the hook stored"
unset ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE

# ---- every request the scripts write carries its kind (the capture protocol, jira/README.md) ----
t "contract: each opener writes a request with its kind, the shared fields and the one TTL"
kind_of() { jq -r '[.v, .kind, (.nonce | test("\\A[0-9a-f]{24}\\z")), (.expires_epoch - .created_epoch)] | join(" ")' "$1"; }
ctx_sandbox
for k in fetch check transition comment; do
  run "$JC" mcp-request PROJ-1 --for "$k"; assert_eq "$CODE" "0" "mcp-request --for $k"
  assert_eq "$(kind_of "$TR")" "1 $k true 600" "a $k request"
  assert_eq "$(jq -r 'has("purpose")' "$TR")" "false" "a ticket request has no purpose field"
done
# questions_tag is an opener-only field (M4b S3-1): only a comment request opened with --tag has it; the hook never reads it.
for k in fetch check transition comment; do
  run "$JC" mcp-request PROJ-1 --for "$k"; assert_eq "$(jq -r 'has("questions_tag")' "$TR")" "false" "a $k request without --tag has no questions_tag"
done
run "$JC" mcp-request PROJ-1 --for comment --tag 0123abcd; assert_eq "$CODE" "0" "mcp-request --for comment --tag"
assert_eq "$(kind_of "$TR")" "1 comment true 600" "a tagged comment request keeps the shared fields"
assert_eq "$(jq -r '.questions_tag' "$TR")" "0123abcd" "and carries the tag"
assert_eq "$(jq -r 'del(.questions_tag) | keys | join(",")' "$TR")" "$(run "$JC" mcp-request PROJ-1 --for comment >/dev/null; jq -r 'keys | join(",")' "$TR")" "the tag is the only extra field"
assert_not_contains "$(cat "$ROOT/plugins/asdlc/hooks/mcp-capture.sh")" "questions_tag" "the capture hook does not read questions_tag"
sandbox; run "$S/jira-mine.sh" --mcp-args --anyone --any-status; assert_eq "$CODE" "0" "mine --mcp-args"
assert_eq "$(kind_of plans/.mcp/search/sess-1/request.json)" "1 search true 600" "a search request"
sandbox 'BB_TRANSPORT=mcp'
export ASDLC_BB_MCP_SERVER=bbfixture ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1
run "$S/bb-open-pr.sh" --mcp-args feature/x "Add x"; assert_eq "$CODE" "0" "bb-open-pr --mcp-args"
assert_eq "$(kind_of "plans/.mcp/bb/$OS/request.json")" "1 bb true 600" "a bb request (open_pr)"
run "$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] hi"; assert_eq "$CODE" "0" "bb-pr-comment --mcp-args"
assert_eq "$(kind_of plans/.mcp/bb/pr-7@sess-1/request.json)" "1 bb true 600" "a bb request (pr_comment)"
assert_eq "$(jq -r .op plans/.mcp/bb/pr-7@sess-1/request.json)" "pr_comment" "its op"
assert_eq "$(jq -r .op "plans/.mcp/bb/$OS/request.json")" "open_pr" "the open_pr request next to it is untouched"
unset ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE

finish
