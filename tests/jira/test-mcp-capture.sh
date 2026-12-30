#!/usr/bin/env bash
# The MCP capture protocol: jira-context.sh mcp-request, the PostToolUse capture hook, the
# PreToolUse comment guard, and run-state.sh's sweep of expired requests. The hook is fed fixture
# stdin JSON (synthetic PROJ tickets); there is no MCP server, no network, no Jira.
. "$(dirname "$0")/helpers.sh"
JC="$S/jira-context.sh"; RS="$S/run-state.sh"; HOOK="$ROOT/plugins/asdlc/hooks/mcp-capture.sh"
SERVER=fixture_atlassian; TOOL="mcp__${SERVER}__getJiraIssue"
SENTINEL="SENTINEL-DESC-123"
export ASDLC_JIRA_MCP_SERVER="$SERVER"
# The session the scripts and the hook see (never the developer's own; $$ stands in for the claude
# process). The hook stdin below says session_id "sess-1" too, as Claude Code would.
SESS=sess-1; export CLAUDE_PID=$$ CLAUDE_CODE_SESSION_ID="$SESS"
SREQ="plans/.mcp/search/$SESS/request.json"     # this session's search request
FIELDS='["summary","description","status","issuetype","parent","issuelinks","attachment","comment"]'
PFIELDS='["summary","description","status","issuetype"]'

# The tool_response body of a ticket, as Atlassian's getJiraIssue returns it.
issue_text() {  # <KEY> [parent KEY or ""]
  jq -nc --arg k "$1" --arg p "${2:-}" --arg s "$SENTINEL" '
    {issues: {nodes: [{key: $k, fields: ({summary: "Synthetic ticket", description: ($s + " the secret body"),
       comment: {comments: [{id: "1", body: "first"}, {id: "2", body: "second"}], total: 2, maxResults: 2, startAt: 0},
       attachment: [{id: "10001"}]} + (if $p == "" then {} else {parent: {key: $p}} end))}]},
     context: {cloudId: "per-call-id", requestId: "r-1"}}'
}
# The hook stdin for a call. shape: string | array | object.
stdin_json() {  # <tool_name> <KEY> <fields json> <format> <response text> [shape]
  jq -nc --arg tn "$1" --arg k "$2" --argjson f "$3" --arg fmt "$4" --arg r "$5" --arg shape "${6:-array}" '
    {session_id: "sess-1", cwd: "/x", hook_event_name: "PostToolUse", tool_name: $tn,
     tool_input: {cloudId: "example.atlassian.net", issueIdOrKey: $k, fields: $f, responseContentFormat: $fmt, updateHistory: false},
     tool_response: (if $shape == "string" then $r elif $shape == "array" then [{type: "text", text: $r}]
                     else ($r | fromjson) end),
     tool_use_id: "toolu_x"}'
}
hook() {  # <stdin json> [mode]: run the hook from the sandbox with the project dir set
  local in="$1"; shift
  run env CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "$1" | "$2" "${@:3}"' _ "$in" "$HOOK" "$@"
}
caps() { find "$SB/plans" -name 'cap-*.json' 2>/dev/null | sort; }
ncaps() { caps | grep -c . || true; }
receipt_text() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.updatedMCPToolOutput // empty' 2>/dev/null; }
open_req() {  # <KEY> <purpose>
  run "$JC" mcp-request "$1" --for "$2"; assert_eq "$CODE" "0" "mcp-request $1 $2 exit"
}
issue_call() {  # <KEY> [response text] [shape]
  hook "$(stdin_json "$TOOL" "$1" "$FIELDS" markdown "${2:-$(issue_text "$1" PROJ-0)}" "${3:-array}")"
}
expect_rejected() {  # <what> <reason fragment>: after a hook run
  assert_eq "$CODE" "0" "$1: exit"
  assert_contains "$(receipt_text)" "rejected" "$1: receipt"
  assert_contains "$(receipt_text)" "$2" "$1: reason"
  assert_not_contains "$OUT$ERR" "$SENTINEL" "$1: sentinel"
  assert_eq "$(ncaps)" "0" "$1: captures written"
}

# ---- no request: a no-op ------------------------------------------------------------------
t "with no request open the hook is silent, writes nothing, and exits 0"
sandbox
before="$(find "$SB" -not -path '*/.git/*' | sort)"
issue_call PROJ-1
assert_eq "$CODE/$OUT/$ERR" "0//" "no plans/ at all"
mkdir -p plans/PROJ-1
issue_call PROJ-1; assert_eq "$CODE/$OUT/$ERR" "0//" "plans/PROJ-1 without a request"
rmdir plans/PROJ-1; rmdir plans 2>/dev/null || true
assert_eq "$(find "$SB" -not -path '*/.git/*' | sort)" "$before" "files"
run env CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "not json at all" | "$1"' _ "$HOOK"
assert_eq "$CODE/$OUT/$ERR" "0//" "garbage stdin"

# ---- mcp-request --------------------------------------------------------------------------
t "mcp-request writes the request and prints the one call the model may make"
sandbox
open_req PROJ-1 fetch
assert_eq "$(printf '%s' "$OUT" | wc -l | tr -d ' ')" "0" "one line"
assert_eq "$(printf '%s' "$OUT" | jq -c '.')" "$OUT" "valid JSON"
assert_eq "$(printf '%s' "$OUT" | jq -r '.tool')" "$TOOL" "tool"
assert_eq "$(printf '%s' "$OUT" | jq -c '.args')" "$(jq -nc --argjson f "$FIELDS" '{cloudId: "example.atlassian.net", issueIdOrKey: "PROJ-1", fields: $f, responseContentFormat: "markdown", updateHistory: false}')" "args"
R=plans/PROJ-1/.mcp/$SESS/request.json        # this session's slot of the ticket
assert_file "$R"
assert_eq "$(jq -r '[.v, .key, .kind, .server, (.nonce | test("\\A[0-9a-f]{24}\\z")), (.expires_epoch - .created_epoch), .allow_keys[0], .marker] | join(" ")' "$R")" "1 PROJ-1 fetch $SERVER true 600 PROJ-1 [asdlc]" "request fields"
assert_eq "$(jq -c '.calls.getJiraIssue.fields' "$R")" "$FIELDS" "request asks for the issue fields plus comment"
assert_eq "$(jq -c '.calls.parent.fields' "$R")" "$PFIELDS" "request asks for the parent fields"
assert_not_contains "$(cat "$R")" "$HOME" "no personal path"
old="$(jq -r .nonce "$R")"
open_req PROJ-1 check; assert_eq "$(jq -r '[.kind, .nonce != "'"$old"'", (.calls | has("parent"))] | join(" ")' "$R")" "check true false" "a new request replaces the old"
run "$JC" mcp-request PROJ-1 --for bogus; assert_eq "$CODE" "2" "bad purpose"
run "$JC" mcp-request "../x" --for fetch; assert_eq "$CODE" "2" "bad key"
run "$JC" mcp-request PROJ-1; assert_eq "$CODE" "2" "no --for"
run env ASDLC_JIRA_MCP_SERVER='a b' "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "2" "bad server name"
rm -rf plans/PROJ-1/.mcp; mkdir -p "$SB/elsewhere" plans/PROJ-1; ln -s "$SB/elsewhere" plans/PROJ-1/.mcp
run "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "2" "symlinked .mcp refused"
assert_eq "$(ls "$SB/elsewhere" | wc -l | tr -d ' ')" "0" "nothing written through the link"
rm plans/PROJ-1/.mcp; mkdir -p plans/PROJ-1/.mcp; ln -s "$SB/elsewhere" "plans/PROJ-1/.mcp/$SESS"
run "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "2" "a symlinked session slot refused"
assert_eq "$(ls "$SB/elsewhere" | wc -l | tr -d ' ')" "0" "nothing written through the slot link"
rm "plans/PROJ-1/.mcp/$SESS"
run env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID ASDLC_SESSION_COMM=no-such-session-process "$JC" mcp-request PROJ-1 --for fetch
assert_eq "$CODE" "2" "no session: refused"; assert_contains "$ERR" "no Claude Code session" "no session: message"
assert_eq "$(ls -A plans/PROJ-1/.mcp | wc -l | tr -d ' ')" "0" "no session: nothing written"
run env CLAUDE_CODE_SESSION_ID='a/../b' "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "2" "a malformed session id refused"
run env CLAUDE_CODE_SESSION_ID="$(printf 's%.0s' $(seq 1 81))" "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "2" "a session id over 80 characters refused"

# ---- the happy path, three response shapes -------------------------------------------------
for shape in string array object; do
  t "capture ($shape response): stored without context, receipt has counts and no ticket text"
  sandbox; open_req PROJ-1 fetch
  issue_call PROJ-1 "$(issue_text PROJ-1 PROJ-0)" "$shape"
  assert_eq "$CODE" "0" "exit"
  assert_eq "$(ncaps)" "1" "one capture"
  c="$(caps)"
  assert_eq "$(jq -r '[.nonce == "'"$(jq -r .nonce plans/PROJ-1/.mcp/$SESS/request.json)"'", .role, .tool_name, .session_id, (.captured_epoch | type), .response.issues.nodes[0].key, (.response | has("context"))] | join(" ")' "$c")" "true issue $TOOL sess-1 number PROJ-1 false" "capture content"
  assert_eq "$(jq -r '.response.issues.nodes[0].fields.description' "$c")" "$SENTINEL the secret body" "ticket text is kept in the capture"
  rcpt="$(receipt_text)"
  assert_eq "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.hookEventName')" "PostToolUse" "event name"
  assert_contains "$rcpt" "asdlc captured PROJ-1 (fetch): 2/2 comments, parent PROJ-0, 1 attachments." "receipt counts"
  assert_contains "$rcpt" '"issueIdOrKey":"PROJ-0"' "receipt names the parent call"
  assert_contains "$rcpt" "$PFIELDS" "receipt asks for the parent fields"
  assert_not_contains "$OUT$ERR" "$SENTINEL" "receipt sentinel"
  assert_not_contains "$OUT$ERR" "secret body" "receipt text"
  assert_not_contains "$OUT$ERR" "Synthetic ticket" "receipt summary"
  assert_eq "$(jq -c '.allow_keys' plans/PROJ-1/.mcp/$SESS/request.json)" '["PROJ-1","PROJ-0"]' "the parent was allowed"
  assert_file plans/PROJ-1/.mcp/$SESS/request.json
done

t "a parent is accepted only after the issue capture named it, and only with the parent fields"
sandbox; open_req PROJ-1 fetch
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")"
expect_rejected "parent before the issue" "no open request covers this ticket"
issue_call PROJ-1 >/dev/null; assert_eq "$(ncaps)" "1" "issue captured"
hook "$(stdin_json "$TOOL" PROJ-0 "$FIELDS" markdown "$(issue_text PROJ-0)")"
assert_contains "$(receipt_text)" "rejected" "parent with the issue's fields"
assert_eq "$(ncaps)" "1" "still one capture"
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")"
assert_contains "$(receipt_text)" "captured PROJ-0, the parent of PROJ-1" "parent accepted"
assert_not_contains "$OUT" "$SENTINEL" "parent receipt"
assert_eq "$(ncaps)" "2" "two captures"
assert_eq "$(for c in $(caps); do jq -r .role "$c"; done | sort | tr '\n' ' ')" "issue parent " "roles"
hook "$(stdin_json "$TOOL" PROJ-5 "$PFIELDS" markdown "$(issue_text PROJ-5)")"
assert_contains "$(receipt_text)" "rejected" "an unrelated key while a request is open"

t "a check request takes no parent, and its receipt points at the stale check"
sandbox; open_req PROJ-1 check
issue_call PROJ-1
assert_contains "$(receipt_text)" "(check): 2/2 comments, parent PROJ-0, 1 attachments. Next: run jira-context.sh check plans/PROJ-1.plan.md" "check receipt"
assert_eq "$(jq -c '.allow_keys' plans/PROJ-1/.mcp/$SESS/request.json)" '["PROJ-1"]' "no parent allowed"
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")"
assert_contains "$(receipt_text)" "rejected" "parent under a check request"

# ---- rejections ---------------------------------------------------------------------------
t "rejections: nothing stored, a receipt names the reason, no ticket text reaches the model"
sandbox; open_req PROJ-1 fetch
good="$(issue_text PROJ-1)"
hook "$(stdin_json "$TOOL" PROJ-2 "$FIELDS" markdown "$(issue_text PROJ-2)")"; expect_rejected "key mismatch" "no open request covers"
hook "$(stdin_json "$TOOL" PROJ-1 '["summary","description"]' markdown "$good")"; expect_rejected "fields without comment" "fields or format differ"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" adf "$good")"; expect_rejected "wrong format" "fields or format differ"
hook "$(stdin_json "mcp__other_server__getJiraIssue" PROJ-1 "$FIELDS" markdown "$good")"; expect_rejected "another server" "another MCP server"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(jq -nc --arg s "$SENTINEL" '{error: true, message: ("not found " + $s), statusCode: 404}')")"; expect_rejected ".error" "reported an error"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-9)")"; expect_rejected "moved key" "different ticket"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(printf '%s' "$good" | jq -c '.issues.nodes += .issues.nodes')")"; expect_rejected "two nodes" "exactly one issue"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "{not json $SENTINEL" string)"; expect_rejected "malformed JSON" "not valid JSON"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$good" array)"; assert_eq "$(ncaps)" "1" "control: the same call is accepted"
rm -f plans/PROJ-1/.mcp/$SESS/cap-*.json
run env CLAUDE_PROJECT_DIR="$SB" ASDLC_MCP_MAX_BYTES=300 bash -c 'printf "%s" "$1" | "$2"' _ "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$good")" "$HOOK"; expect_rejected "over-size" "larger than the capture limit"
hook "$(stdin_json "$TOOL" '../etc/PROJ-1' "$FIELDS" markdown "$good")"; expect_rejected "a ../ key" "no valid Jira key"
assert_eq "$(find "$SB" -name 'cap-*' | wc -l | tr -d ' ')" "0" "nothing anywhere"
hook "$(stdin_json "$TOOL" "PROJ-1
PROJ-2" "$FIELDS" markdown "$good")"; expect_rejected "a key with a newline" "no valid Jira key"

t "an expired request is rejected, and never captures"
jq '.expires_epoch = (now | floor) - 1' plans/PROJ-1/.mcp/$SESS/request.json > r.tmp && mv r.tmp plans/PROJ-1/.mcp/$SESS/request.json
issue_call PROJ-1; expect_rejected "expired" "expired"

t "a symlinked .mcp, session slot or request is rejected and nothing is written through it"
sandbox; open_req PROJ-1 fetch
mv plans/PROJ-1/.mcp "$SB/real-mcp"; ln -s "$SB/real-mcp" plans/PROJ-1/.mcp
issue_call PROJ-1
assert_contains "$(receipt_text)" "symbolic link" "receipt"
assert_not_contains "$OUT" "$SENTINEL" "sentinel"
assert_eq "$(find "$SB/real-mcp" -name 'cap-*' | wc -l | tr -d ' ')" "0" "nothing through the link"
rm plans/PROJ-1/.mcp; mkdir -p "plans/PROJ-1/.mcp/$SESS"; ln -s "$SB/real-mcp/$SESS/request.json" "plans/PROJ-1/.mcp/$SESS/request.json"
issue_call PROJ-1
assert_contains "$(receipt_text)" "symbolic link" "request.json link"
assert_eq "$(find "$SB/plans" -name 'cap-*' | wc -l | tr -d ' ')" "0" "no captures"
rm -rf "plans/PROJ-1/.mcp/$SESS"; ln -s "$SB/real-mcp/$SESS" "plans/PROJ-1/.mcp/$SESS"
issue_call PROJ-1
assert_contains "$(receipt_text)" "symbolic link" "a symlinked session slot"
assert_eq "$(find "$SB/real-mcp" "$SB/plans" -name 'cap-*' | wc -l | tr -d ' ')" "0" "nothing through the slot link"

t "a malformed request is rejected the same way (fail closed)"
sandbox; mkdir -p "plans/PROJ-1/.mcp/$SESS"; echo '{broken' > "plans/PROJ-1/.mcp/$SESS/request.json"
issue_call PROJ-1
assert_contains "$(receipt_text)" "rejected" "receipt"
assert_not_contains "$OUT" "$SENTINEL" "sentinel"

t "if the hook cannot run jq while a request is open it still withholds the response"
sandbox; open_req PROJ-1 fetch
nojq="$SB/nojq"; mkdir -p "$nojq"
for b in date cat mktemp rm dirname bash; do ln -s "$(command -v $b)" "$nojq/$b"; done
run env PATH="$nojq" CLAUDE_PROJECT_DIR="$SB" "$(command -v bash)" -c 'printf "%s" "$1" | "$2"' _ "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1)")" "$HOOK"
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "withheld" "fixed receipt"
assert_not_contains "$OUT$ERR" "$SENTINEL" "sentinel"

t "a write tool this request did not ask for is left alone; one it did ask for is captured"
sandbox; open_req PROJ-1 fetch
hook "$(stdin_json "mcp__${SERVER}__transitionJiraIssue" PROJ-1 '[]' markdown '{"ok":true}')"
assert_eq "$CODE/$OUT" "0/" "not part of a fetch request"
open_req PROJ-1 transition
hook "$(stdin_json "mcp__${SERVER}__getTransitionsForJiraIssue" PROJ-1 '[]' markdown '{"transitions":[{"id":"11","name":"Start"}]}')"
assert_eq "$(ncaps)" "1" "transitions captured"
assert_eq "$(jq -r .role "$(caps)")" "getTransitionsForJiraIssue" "role"
assert_contains "$(receipt_text)" "captured the getTransitionsForJiraIssue response for PROJ-1" "receipt"
assert_contains "$(receipt_text)" "Next: once the status read is captured too, run jira-transition.sh --from-mcp PROJ-1 <target>" "the transitions read names --from-mcp"
assert_not_contains "$(receipt_text)" "verify" "the transitions read comes before the move: no read-back yet"

# ---- the PreToolUse guard -------------------------------------------------------------------
guard_in() {  # <tool> <tool_input json>
  jq -nc --arg tn "mcp__${SERVER}__$1" --argjson ti "$2" '{session_id: "s", hook_event_name: "PreToolUse", tool_name: $tn, tool_input: $ti}'
}
# tool_input of a comment: a markdown body ("md"), or an ADF document whose first text is $2 ("adf").
comment_in() {  # <md|adf> <text> [extra tool_input json]
  local extra="${3-}"; [ -n "$extra" ] || extra='{}'
  jq -nc --arg f "$1" --arg t "$2" --argjson x "$extra" '
    {issueIdOrKey: "PROJ-1"} + $x + (if $f == "md" then {commentBody: $t}
      else {contentFormat: "adf", commentBody: ({type: "doc", version: 1, content: [{type: "paragraph", content: [{type: "text", text: $t}, {type: "mention", attrs: {id: "a1"}}]}]} | tojson)} end)'
}
t "the guard blocks a comment edit, an issue edit and an unmarked comment, but only while a request is open"
sandbox
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"PROJ-1","fields":{}}')" guard; assert_eq "$CODE" "0" "no request: editJiraIssue allowed"
hook "$(guard_in addCommentToJiraIssue '{"issueIdOrKey":"PROJ-1","commentBody":"hello"}')" guard; assert_eq "$CODE/$OUT/$ERR" "0//" "no request: any comment allowed"
open_req PROJ-1 comment
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "[asdlc] edited" '{"commentId":"77"}')")" guard
assert_eq "$CODE" "2" "commentId"; assert_contains "$ERR" "existing comment" "reason"
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"PROJ-1","fields":{"summary":"x"}}')" guard
assert_eq "$CODE" "2" "editJiraIssue"; assert_contains "$ERR" "editing the issue is blocked" "reason"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "no marker here")")" guard
assert_eq "$CODE" "2" "unmarked markdown body"; assert_contains "$ERR" "pipeline marker" "reason"
hook "$(guard_in addCommentToJiraIssue "$(comment_in adf "hi [asdlc]")")" guard
assert_eq "$CODE" "2" "unmarked ADF body"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "  \\[asdlc\\] plan ready")")" guard
assert_eq "$CODE/$ERR" "0/" "a marked body, with Jira's wiki escapes and leading space"
hook "$(guard_in addCommentToJiraIssue "$(comment_in adf "[asdlc] ready")")" guard
assert_eq "$CODE/$ERR" "0/" "a marked ADF body"
hook "$(guard_in addCommentToJiraIssue '{"issueIdOrKey":"PROJ-1"}')" guard; assert_eq "$CODE" "2" "no body"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "unmarked, another ticket" '{"issueIdOrKey":"PROJ-7"}')")" guard
assert_eq "$CODE" "0" "a ticket with no open request"
jq '.expires_epoch = (now | floor) - 1' plans/PROJ-1/.mcp/$SESS/request.json > r.tmp && mv r.tmp plans/PROJ-1/.mcp/$SESS/request.json
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"PROJ-1","fields":{}}')" guard; assert_eq "$CODE" "0" "expired request: not open"

# ---- a comment request opened by jira-notify.sh --adf arms the guard and records the id ------
write_in() {  # <tool> <response text or ""> [tool_input json]: PostToolUse stdin for a write
  local dti='{"cloudId":"example.atlassian.net","issueIdOrKey":"PROJ-1"}'
  jq -nc --arg tn "mcp__${SERVER}__$1" --arg r "$2" --argjson ti "${3:-$dti}" '
    {session_id: "sess-1", hook_event_name: "PostToolUse", tool_name: $tn, tool_input: $ti,
     tool_response: [{type: "text", text: $r}], tool_use_id: "toolu_x"}'
}
t "jira-notify.sh --adf is what arms the comment guard; without it nothing is blocked"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1'
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "no marker here")")" guard
assert_eq "$CODE" "0" "no request yet: not blocked"
run "$S/jira-notify.sh" --adf PROJ-1 "Ready." ; assert_eq "$CODE" "0" "notify --adf exit"; ADF="$OUT"
assert_eq "$(jq -r '.kind' plans/PROJ-1/.mcp/$SESS/request.json)" "comment" "request purpose"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "no marker here")")" guard
assert_eq "$CODE" "2" "unmarked body now blocked"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "x" '{"commentId":"5"}')")" guard
assert_eq "$CODE" "2" "commentId blocked"
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"PROJ-1","fields":{}}')" guard
assert_eq "$CODE" "2" "editJiraIssue blocked"
hook "$(guard_in addCommentToJiraIssue "$(jq -nc --arg b "$ADF" '{issueIdOrKey: "PROJ-1", contentFormat: "adf", commentBody: $b}')")" guard
assert_eq "$CODE/$ERR" "0/" "the body --adf printed passes the guard"
hook "$(guard_in addCommentToJiraIssue "$(jq -nc --argjson b "$ADF" '{issueIdOrKey: "PROJ-1", contentFormat: "adf", commentBody: $b}')")" guard
assert_eq "$CODE/$ERR" "0/" "the same body as an object passes too"

t "the comment write is captured with its id only, and the model gets a receipt without ticket text"
hook "$(write_in addCommentToJiraIssue "$(jq -nc --arg s "$SENTINEL" '{id: "10042", body: ("[asdlc] " + $s), author: {accountId: "acc-9"}}')")"
assert_eq "$CODE" "0" "exit"
assert_eq "$(ncaps)" "1" "one capture"
assert_eq "$(jq -c '[.role, .response]' "$(caps)")" '["addCommentToJiraIssue",{"id":"10042"}]' "role and only the id"
assert_contains "$(receipt_text)" "comment id 10042" "receipt carries the id"
assert_not_contains "$OUT$(cat "$(caps)")" "$SENTINEL" "no body anywhere"
assert_not_contains "$OUT$(cat "$(caps)")" "acc-9" "no author"
run "$S/jira-notify.sh" --from-mcp PROJ-1
assert_eq "$CODE/$OUT" "0/COMMENT 10042" "consumed"
assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "closed after use"
run "$S/jira-notify.sh" --adf PROJ-1 >/dev/null 2>&1
hook "$(write_in addCommentToJiraIssue '{"comment":{"id":77}}')"
assert_eq "$(jq -c .response "$(caps)")" '{"id":"77"}' "a nested numeric id"
rm -f "$(caps)"
hook "$(write_in addCommentToJiraIssue '{"id":"not-a-number","body":"x"}')"
assert_eq "$(jq -c .response "$(caps)")" '{"id":null}' "an odd id is not stored"; assert_contains "$(receipt_text)" "comment id unknown" "receipt"
rm -f "$(caps)"
hook "$(write_in addCommentToJiraIssue '{"error":true,"message":"nope"}')"
expect_rejected "a comment error" "tool reported an error"
t "questions comment (M4b S3-1): the body --questions-adf prints passes the guard, commentId is still blocked, the hook stores the id only, --from-mcp records it"
sandbox
run bash -c '. "$1/ticket-state-lib.sh"; tc_state_write PROJ-1 "$2"' _ "$S" '{"template":"bug","verdict":"needs-info","missing":["Goal","Must still work"]}'
run "$S/jira-notify.sh" --questions-adf PROJ-1; assert_eq "$CODE" "0" "--questions-adf exit"; QADF="$OUT"
hook "$(guard_in addCommentToJiraIssue "$(jq -nc --arg b "$QADF" '{issueIdOrKey: "PROJ-1", contentFormat: "adf", commentBody: $b}')")" guard
assert_eq "$CODE/$ERR" "0/" "the questions body passes the guard"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "x" '{"commentId":"5"}')")" guard; assert_eq "$CODE" "2" "commentId still blocked"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "asdlc-check: 12345678")")" guard; assert_eq "$CODE" "2" "a body with the tag line but no marker is blocked"
hook "$(write_in addCommentToJiraIssue '{"id":"10077","body":"x"}')"
assert_eq "$(jq -c .response "$(caps)")" '{"id":"10077"}' "the hook keeps the id only"
run "$S/jira-notify.sh" --from-mcp PROJ-1; assert_eq "$CODE/$OUT" "0/COMMENT 10077" "consumed"
assert_eq "$(jq -r '.comment.id' plans/PROJ-1/ticket-check.json)" "10077" "the id is recorded in the state"
assert_not_contains "$(cat plans/PROJ-1/ticket-check.json)" "$SENTINEL" "no ticket text in the state"
assert_not_contains "$(grep -n '^allowed-tools' "$ROOT/plugins/asdlc/commands/jira-run.md")" "jira-notify.sh" "jira-notify.sh is not pre-approved"
assert_not_contains "$(grep -n '^allowed-tools' "$ROOT/plugins/asdlc/commands/jira-run.md")" "addCommentToJiraIssue" "addCommentToJiraIssue is not pre-approved"

t "a comment write while a fetch request is open is not ours; a transition write with an empty answer is recorded"
sandbox; open_req PROJ-1 fetch
hook "$(write_in addCommentToJiraIssue '{"id":"1"}')"; assert_eq "$CODE/$OUT" "0/" "left alone"; assert_eq "$(ncaps)" "0" "no capture"
open_req PROJ-1 transition
hook "$(write_in transitionJiraIssue "" '{"cloudId":"example.atlassian.net","issueIdOrKey":"PROJ-1","transition":{"id":"21"}}')"
assert_eq "$(ncaps)" "1" "captured"; assert_eq "$(jq -c '[.role, .response]' "$(caps)")" '["transitionJiraIssue",{}]' "empty answer"
assert_contains "$(receipt_text)" "captured the transitionJiraIssue response" "receipt"
assert_contains "$(receipt_text)" "Next: the move is made, never repeat it; run jira-transition.sh --verify-args PROJ-1, make the call it prints, then jira-transition.sh --verify-from-mcp PROJ-1 <target>" "the move's receipt names the read-back, never --from-mcp"
assert_not_contains "$(receipt_text)" "--from-mcp PROJ-1" "no second --from-mcp after the move"
rm -f "$(caps)"
hook "$(write_in getTransitionsForJiraIssue '{"nope":1}')"
expect_rejected "a transitions answer without a list" "not a list of transitions"

# ---- run-state sweeps expired requests ----------------------------------------------------
# lock registers the calling session: one synthetic session (this shell), never the real one's values.
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SESS"; unset ASDLC_SESSION_COMM
t "run-state lock and unlock sweep expired requests, keep live ones, never follow a link"
sandbox
open_req PROJ-1 fetch >/dev/null; open_req PROJ-2 check >/dev/null; open_req PROJ-3 fetch >/dev/null
jq '.expires_epoch = (now | floor) - 5' plans/PROJ-1/.mcp/$SESS/request.json > r.tmp && mv r.tmp plans/PROJ-1/.mcp/$SESS/request.json
mkdir -p plans/.mcp/search/sess-9; echo '{"expires_epoch": 1}' > plans/.mcp/search/sess-9/request.json
mkdir -p plans/PROJ-4/.mcp/sess-9; echo junk > plans/PROJ-4/.mcp/sess-9/cap-1-1.json; touch -t 202001010000 plans/PROJ-4/.mcp/sess-9
mkdir -p "$SB/keep"; echo x > "$SB/keep/request.json"; mkdir -p plans/PROJ-5; ln -s "$SB/keep" plans/PROJ-5/.mcp
mkdir -p "$SB/keep6" plans/PROJ-6/.mcp; echo '{"expires_epoch": 1}' > "$SB/keep6/request.json"; ln -s "$SB/keep6" plans/PROJ-6/.mcp/sess-9
run "$RS" lock; assert_eq "$CODE" "0" "lock exit"; ID="$OUT"
assert_not_contains "$OUT" "mcp" "lock stays quiet"
[ ! -e plans/PROJ-1/.mcp ] && ok || nok "expired request kept"
[ -f plans/PROJ-2/.mcp/$SESS/request.json ] && [ -f plans/PROJ-3/.mcp/$SESS/request.json ] && ok || nok "live request swept"
[ ! -e plans/.mcp ] && ok || nok "expired search request kept"
[ ! -e plans/PROJ-4/.mcp ] && ok || nok "old orphan directory kept"
[ -L plans/PROJ-5/.mcp ] && [ -f "$SB/keep/request.json" ] && ok || nok "swept through a symlink"
[ -L plans/PROJ-6/.mcp/sess-9 ] && [ -f "$SB/keep6/request.json" ] && ok || nok "swept through a symlinked session slot"
jq '.expires_epoch = (now | floor) - 5' plans/PROJ-2/.mcp/$SESS/request.json > r.tmp && mv r.tmp plans/PROJ-2/.mcp/$SESS/request.json
run "$RS" unlock "$ID"; assert_eq "$CODE" "0" "unlock exit"
[ ! -e plans/PROJ-2/.mcp ] && ok || nok "unlock did not sweep"
[ -f plans/PROJ-3/.mcp/$SESS/request.json ] && ok || nok "unlock swept a live request"
rm -rf plans/.jira-run.lock; mkdir plans/.jira-run.lock      # a legacy (1.12.x) lock: lock refuses (17)
run "$RS" lock; assert_eq "$CODE" "17" "a refused lock still refuses"
[ -f plans/PROJ-3/.mcp/$SESS/request.json ] && ok || nok "live request lost"

t "N-1: a live bb request survives the sweep while an expired search request next to it is removed"
sandbox 'BB_TRANSPORT=mcp'
export ASDLC_BB_MCP_SERVER=bbfixture ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1
run "$S/bb-open-pr.sh" --mcp-args feature/x "Add x"; assert_eq "$CODE" "0" "bb --mcp-args exit"
unset ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE
BBR="$(ls -d plans/.mcp/bb/open-*)/request.json"
mkdir -p plans/.mcp/search/sess-9; echo '{"expires_epoch": 1}' > plans/.mcp/search/sess-9/request.json
run "$RS" lock; ID="$OUT"; assert_eq "$CODE" "0" "lock exit"
[ -f "$BBR" ] && ok || nok "the live bb request was swept"
[ ! -e plans/.mcp/search ] && ok || nok "the expired search request was kept"
jq '.expires_epoch = 1' "$BBR" > r.tmp && mv r.tmp "$BBR"
run "$RS" unlock "$ID"; assert_eq "$CODE" "0" "unlock exit"
[ ! -e plans/.mcp ] && ok || nok "an expired bb request was kept"

t "N-1: a symlinked plans/<KEY> or plans is never followed by the sweep"
sandbox
mkdir -p "$SB/elsewhere/.mcp" plans; echo '{"expires_epoch": 1}' > "$SB/elsewhere/.mcp/request.json"
ln -s "$SB/elsewhere" plans/PROJ-9
run "$RS" lock; assert_eq "$CODE" "0" "lock exit"
[ -f "$SB/elsewhere/.mcp/request.json" ] && ok || nok "swept through a symlinked plans/<KEY>"
sandbox; mkdir -p "$SB/realplans/PROJ-1/.mcp/$SESS" "$SB/realplans/.mcp/search/sess-9"
echo '{"expires_epoch": 1}' > "$SB/realplans/PROJ-1/.mcp/$SESS/request.json"; echo '{"expires_epoch": 1}' > "$SB/realplans/.mcp/search/sess-9/request.json"
ln -s "$SB/realplans" "$SB/plans"
run "$RS" lock; assert_eq "$CODE" "2" "lock refuses a symlinked plans (registrations never go through a link)"
[ -f "$SB/realplans/PROJ-1/.mcp/$SESS/request.json" ] && [ -f "$SB/realplans/.mcp/search/sess-9/request.json" ] && ok || nok "swept through a symlinked plans"
sandbox; mkdir -p "$SB/realslot" plans/.mcp/search plans/.mcp/bb; echo '{"expires_epoch": 1}' > "$SB/realslot/request.json"
ln -s "$SB/realslot" plans/.mcp/search/sess-9; ln -s "$SB/realslot" plans/.mcp/bb/pr-7
run "$RS" lock; assert_eq "$CODE" "0" "lock exit, slots are links"
[ -f "$SB/realslot/request.json" ] && [ -L plans/.mcp/search/sess-9 ] && [ -L plans/.mcp/bb/pr-7 ] && ok || nok "swept through a symlinked slot"

t "N-1: the hook's capture refuses a symlinked plans directory"
sandbox; open_req PROJ-1 fetch >/dev/null
mv plans "$SB/realplans"; ln -s "$SB/realplans" plans
issue_call PROJ-1
assert_eq "$CODE" "0" "exit"; assert_contains "$(receipt_text)" "symbolic link" "rejected"
assert_eq "$(find "$SB/realplans" -name 'cap-*.json' | wc -l | tr -d ' ')" "0" "nothing stored"
assert_not_contains "$OUT$ERR" "$SENTINEL" "no ticket text"

t "N-2: while a request is open the guard blocks a numeric id and a lower-case key; with none open they pass"
sandbox
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"10001","fields":{}}')" guard; assert_eq "$CODE" "0" "no request: numeric id passes"
hook "$(guard_in addCommentToJiraIssue '{"issueIdOrKey":"proj-1","commentBody":"x"}')" guard; assert_eq "$CODE" "0" "no request: lower-case key passes"
open_req PROJ-1 comment >/dev/null
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"10001","fields":{}}')" guard
assert_eq "$CODE" "2" "numeric id, editJiraIssue"; assert_contains "$ERR" "not a canonical issue key" "reason"
hook "$(guard_in addCommentToJiraIssue '{"issueIdOrKey":"proj-1","commentId":"7","commentBody":"x"}')" guard
assert_eq "$CODE" "2" "lower-case key, comment edit"
hook "$(guard_in addCommentToJiraIssue '{"issueIdOrKey":"10001","commentBody":"[asdlc] x"}')" guard
assert_eq "$CODE" "2" "numeric id, even a marked comment"
hook "$(guard_in addCommentToJiraIssue '{"commentBody":"x"}')" guard; assert_eq "$CODE" "2" "no key at all"
jq '.expires_epoch = (now | floor) - 1' plans/PROJ-1/.mcp/$SESS/request.json > r.tmp && mv r.tmp plans/PROJ-1/.mcp/$SESS/request.json
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"10001","fields":{}}')" guard; assert_eq "$CODE" "0" "expired request: passes again"

# ---- the plugin's hook wiring --------------------------------------------------------------
t "hooks.json wires the capture to the five tools and the guard to comment and edit only"
HJ="$ROOT/plugins/asdlc/hooks/hooks.json"
assert_eq "$(jq -r '.hooks.PostToolUse[0].matcher' "$HJ")" '^mcp__.+__(getJiraIssue|searchJiraIssuesUsingJql|getTransitionsForJiraIssue|transitionJiraIssue|addCommentToJiraIssue)$' "post matcher"
assert_eq "$(jq -r '.hooks.PreToolUse[0].matcher' "$HJ")" '^mcp__.+__(addCommentToJiraIssue|editJiraIssue)$' "pre matcher"
assert_eq "$(jq -r '.hooks.PostToolUse[0].hooks[0] | "\(.command) \(.timeout)"' "$HJ")" '"${CLAUDE_PLUGIN_ROOT}/hooks/mcp-capture.sh" 30' "post command"
assert_eq "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$HJ")" '"${CLAUDE_PLUGIN_ROOT}/hooks/mcp-capture.sh" guard' "pre command"
for tn in getJiraIssue searchJiraIssuesUsingJql getTransitionsForJiraIssue transitionJiraIssue addCommentToJiraIssue; do
  printf '%s' "mcp__any_Server-1__$tn" | grep -E "$(jq -r '.hooks.PostToolUse[0].matcher' "$HJ")" >/dev/null && ok || nok "matcher misses $tn"
done
printf '%s' "mcp__s__createJiraIssue" | grep -E "$(jq -r '.hooks.PostToolUse[0].matcher' "$HJ")" >/dev/null && nok "matcher takes createJiraIssue" || ok

# ---- the search request (jira-mine.sh --mcp-args) -------------------------------------------
STOOL="mcp__${SERVER}__searchJiraIssuesUsingJql"
SF='["summary","status","priority","issuetype","labels"]'
SECRET="SENTINEL-SUMMARY-9"
search_text() { jq -nc --arg s "$SECRET" '{issues: {nodes: [{key: "PROJ-1", fields: {summary: $s, status: {name: "To Do"}}}, {key: "PROJ-2", fields: {summary: "b", status: {name: "To Do"}}}], pageInfo: {hasNextPage: false, endCursor: null}}, context: {cloudId: "c"}}'; }
search_in() {  # <response text> [jql] [fields json] [maxResults] [tool name]
  jq -nc --arg tn "${5:-$STOOL}" --arg r "$1" --arg q "${2:-$SJQL}" --argjson f "${3:-$SF}" --argjson m "${4:-40}" '
    {session_id: "sess-1", hook_event_name: "PostToolUse", tool_name: $tn,
     tool_input: {cloudId: "example.atlassian.net", jql: $q, fields: $f, maxResults: $m},
     tool_response: [{type: "text", text: $r}], tool_use_id: "t"}'
}
scaps() { find "$SB/plans/.mcp/search" -name 'cap-*.json' 2>/dev/null | sort; }
open_search() { run "$S/jira-mine.sh" --mcp-args --anyone --any-status; assert_eq "$CODE" "0" "--mcp-args exit"; }
SJQL='project = "PROJ" ORDER BY created ASC'
srej() {  # <what> <reason fragment>
  assert_eq "$CODE" "0" "$1: exit"; assert_contains "$(receipt_text)" "rejected" "$1: receipt"; assert_contains "$(receipt_text)" "$2" "$1: reason"
  assert_not_contains "$OUT$ERR" "$SECRET" "$1: ticket text"; assert_eq "$(scaps | grep -c . || true)" "0" "$1: captures written"
}

t "a search request alone engages the hook: capture without context, receipt with counts and no ticket text"
sandbox; open_search
assert_eq "$(jq -r '.kind' "$SREQ")" "search" "request kind"
hook "$(search_in "$(search_text)")"
assert_eq "$CODE" "0" "exit"; assert_eq "$ERR" "" "stderr"
assert_eq "$(receipt_text)" "asdlc captured the search (2 tickets, more pages: no). Next: run jira-mine.sh --from-mcp with the same selection." "receipt"
assert_not_contains "$OUT" "$SECRET" "ticket text"
assert_eq "$(scaps | grep -c .)" "1" "one capture"
c="$(scaps | head -n1)"
assert_eq "$(jq -r '[.role, .tool_name, (.nonce == input.nonce), has("response"), (.response | has("context")), (.response.issues.nodes | length)] | map(tostring) | join(" ")' "$c" "$SREQ")" "search $STOOL true true false 2" "capture"
assert_eq "$(find "$SB/plans/.mcp/search" -name '.cap.*' | wc -l | tr -d ' ')" "0" "no temp dir left"
for shape in string object; do
  sandbox; open_search
  if [ "$shape" = string ]; then in="$(jq -c --arg r "$(search_text)" '.tool_response = $r' <<<"$(search_in x)")"; else in="$(jq -c --argjson r "$(search_text)" '.tool_response = $r' <<<"$(search_in x)")"; fi
  hook "$in"; assert_contains "$(receipt_text)" "captured the search" "$shape response"; assert_eq "$(scaps | grep -c .)" "1" "$shape capture"
done
sandbox; open_search; hook "$(search_in "$(search_text | jq -c '.issues.pageInfo.hasNextPage = true')")"
assert_contains "$(receipt_text)" "more pages: yes" "hasNextPage in the receipt"

t "search capture rejections: another server, expired, args that differ, an error, not a search result, malformed, over-size, symlinks"
sandbox; open_search; hook "$(search_in "$(search_text)" "$SJQL" "$SF" 40 "mcp__other_server__searchJiraIssuesUsingJql")"; srej "another server" "another MCP server"
sandbox; open_search; hook "$(search_in "$(search_text)" 'project = "OTHER"')"; srej "another jql" "differ from what the request asked for"
sandbox; open_search; hook "$(search_in "$(search_text)" "$SJQL" '["summary","description"]')"; srej "other fields" "differ"
sandbox; open_search; hook "$(search_in "$(search_text)" "$SJQL" "$SF" 41)"; srej "other maxResults" "differ"
sandbox; open_search; jq '.expires_epoch = (now | floor) - 5' "$SREQ" > "$SB/r" && mv "$SB/r" "$SREQ"
hook "$(search_in "$(search_text)")"; srej "expired" "expired"
sandbox; open_search; hook "$(search_in '{"error":true,"message":"nope","statusCode":500}')"; srej "an error" "reported an error"
sandbox; open_search; hook "$(search_in '{"issues":{"nodes":"x"}}')"; srej "not a search result" "not a search result"
sandbox; open_search; hook "$(search_in 'not json {')"; srej "malformed" "not valid JSON"
sandbox; open_search; run env ASDLC_MCP_MAX_BYTES=50 CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "$1" | "$2"' _ "$(search_in "$(search_text)")" "$HOOK"; srej "over-size" "larger than the capture limit"
sandbox; open_search; rm -rf "$SREQ"; echo '{}' > "$SREQ"; hook "$(search_in "$(search_text)")"; srej "unreadable request" "unreadable request"
sandbox; open_search; mv plans/.mcp/search "$SB/real"; ln -s "$SB/real" plans/.mcp/search
hook "$(search_in "$(search_text)")"; srej "symlinked search dir" "symbolic link"
assert_eq "$(find "$SB/real" -name 'cap-*' | wc -l | tr -d ' ')" "0" "nothing written through the link"
sandbox; open_search; mv "plans/.mcp/search/$SESS" "$SB/real"; ln -s "$SB/real" "plans/.mcp/search/$SESS"
hook "$(search_in "$(search_text)")"; srej "symlinked session slot" "symbolic link"
assert_eq "$(find "$SB/real" -name 'cap-*' | wc -l | tr -d ' ')" "0" "nothing written through the slot link"
sandbox; open_search; mv "$SREQ" "$SB/real.json"; ln -s "$SB/real.json" "$SREQ"
hook "$(search_in "$(search_text)")"; srej "symlinked request.json" "symbolic link"
sandbox; open_search; rm "$SREQ"; hook "$(search_in "$(search_text)")"
assert_eq "$CODE/$OUT/$ERR" "0//" "no request: a search is not ours"
sandbox; open_req PROJ-1 fetch; hook "$(search_in "$(search_text)")"
assert_eq "$CODE/$OUT/$ERR" "0//" "only an issue request is open: a search is not ours"; assert_eq "$(ncaps)" "0" "nothing captured"
sandbox; open_search; issue_call PROJ-1
assert_eq "$CODE/$OUT/$ERR" "0//" "only a search request is open: an issue read is not touched"

# ---- SF-1: every capture must come from the printed site, with the printed args ---------------
t "a wrong cloudId is rejected, and nothing is stored, in every capture branch"
cid() {  # <stdin json> <cloudId>: the same call with another cloudId
  jq -c --arg c "$2" '.tool_input.cloudId = $c' <<<"$1"
}
sandbox; open_req PROJ-1 fetch
hook "$(cid "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1 PROJ-0)")" "other-site.atlassian.net")"
expect_rejected "issue read, another cloudId" "use the printed args"
hook "$(cid "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1 PROJ-0)")" "")"
expect_rejected "issue read, empty cloudId" "use the printed args"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1 PROJ-0)" | jq -c 'del(.tool_input.cloudId)')"
expect_rejected "issue read, no cloudId" "use the printed args"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1 PROJ-0)" | jq -c '.tool_input.cloudId = ["example.atlassian.net"]')"
expect_rejected "issue read, cloudId of another type" "use the printed args"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1 PROJ-0)" | jq -c 'del(.tool_input.updateHistory)')"
expect_rejected "issue read, updateHistory missing" "updateHistory"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1 PROJ-0)" | jq -c '.tool_input.updateHistory = true')"
expect_rejected "issue read, updateHistory true" "updateHistory"
assert_eq "$(jq -r '.nonce | length > 0' plans/PROJ-1/.mcp/$SESS/request.json)" "true" "the request is still open"
# The right call still works, then its parent read is held to the same rules.
issue_call PROJ-1; assert_eq "$(ncaps)" "1" "the printed call is captured"
hook "$(cid "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")" "other-site.atlassian.net")"
assert_contains "$(receipt_text)" "use the printed args" "parent, another cloudId: receipt"; assert_eq "$(ncaps)" "1" "parent, another cloudId: nothing more stored"
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)" | jq -c 'del(.tool_input.updateHistory)')"
assert_contains "$(receipt_text)" "updateHistory" "parent, updateHistory missing: receipt"; assert_eq "$(ncaps)" "1" "parent, updateHistory missing: nothing more stored"
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")"
assert_eq "$(ncaps)" "2" "the printed parent call is captured"

sandbox; open_search
hook "$(cid "$(search_in "$(search_text)")" "other-site.atlassian.net")"; srej "search, another cloudId" "cloudId"
sandbox; open_search
hook "$(search_in "$(search_text)" | jq -c 'del(.tool_input.cloudId)')"; srej "search, no cloudId" "cloudId"
sandbox; open_search; hook "$(search_in "$(search_text)")"
assert_eq "$(scaps | grep -c .)" "1" "the printed search is captured"

sandbox; open_req PROJ-1 transition
TRIN='{"cloudId":"other-site.atlassian.net","issueIdOrKey":"PROJ-1"}'
hook "$(write_in getTransitionsForJiraIssue '{"transitions":[{"id":"21","name":"Done","to":{"name":"Done"}}]}' "$TRIN")"
expect_rejected "transitions, another cloudId" "use the printed args"
hook "$(write_in getTransitionsForJiraIssue '{"transitions":[{"id":"21","name":"Done","to":{"name":"Done"}}]}' '{"issueIdOrKey":"PROJ-1"}')"
expect_rejected "transitions, no cloudId" "use the printed args"
hook "$(write_in transitionJiraIssue "" '{"cloudId":"other-site.atlassian.net","issueIdOrKey":"PROJ-1","transition":{"id":"21"}}')"
expect_rejected "transitionJiraIssue, another cloudId" "use the printed args"
hook "$(write_in getTransitionsForJiraIssue '{"transitions":[{"id":"21","name":"Done","to":{"name":"Done"}}]}')"
assert_eq "$(ncaps)" "1" "the printed transitions call is captured"
# The read-back of a transition (jira-transition.sh --verify-args) is an ordinary status read of the open request.
sandbox; open_req PROJ-1 transition
STATUS_BODY='{"issues":{"nodes":[{"key":"PROJ-1","fields":{"status":{"name":"In Progress"}}}]}}'
hook "$(cid "$(stdin_json "$TOOL" PROJ-1 '["status"]' markdown "$STATUS_BODY")" "other-site.atlassian.net")"
expect_rejected "verify read, another cloudId" "use the printed args"
hook "$(stdin_json "$TOOL" PROJ-1 '["status"]' markdown "$STATUS_BODY" | jq -c 'del(.tool_input.cloudId)')"
expect_rejected "verify read, no cloudId" "use the printed args"
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$STATUS_BODY")"
expect_rejected "verify read, other fields" "fields or format"
hook "$(stdin_json "$TOOL" PROJ-1 '["status"]' markdown "$STATUS_BODY")"
assert_eq "$(ncaps)" "1" "the printed verify read is captured"; assert_eq "$(jq -r '[.role, .response.issues.nodes[0].fields.status.name] | join(" ")' "$(caps)")" "issue In Progress" "role and status"
assert_contains "$(receipt_text)" "Next: before the transition call (once the transitions read is captured too), run jira-transition.sh --from-mcp PROJ-1 <target>; after it, run jira-transition.sh --verify-from-mcp PROJ-1 <target>; never repeat the transition call" "the status read's receipt names both steps and the rule"

sandbox 'NOTIFY_ACCOUNT_IDS=acc-1'; run "$S/jira-notify.sh" --adf PROJ-1 "Ready." >/dev/null
hook "$(write_in addCommentToJiraIssue '{"id":"5"}' '{"cloudId":"other-site.atlassian.net","issueIdOrKey":"PROJ-1"}')"
expect_rejected "comment write, another cloudId" "use the printed args"

# ---- parallel sessions: one slot per request, a capture for every request it matches (S1 Task 4) ----
t "two sessions' identical searches: one call is stored in both slots, each under its own nonce"
sandbox; open_search
run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/jira-mine.sh" --mcp-args --anyone --any-status; assert_eq "$CODE" "0" "session 2 opens"
S2REQ=plans/.mcp/search/sess-2/request.json
assert_file "$SREQ"; assert_file "$S2REQ"
[ "$(jq -r .nonce "$SREQ")" != "$(jq -r .nonce "$S2REQ")" ] && ok || nok "two requests, two nonces"
hook "$(search_in "$(search_text)")"
assert_contains "$(receipt_text)" "captured the search (2 tickets" "receipt"; assert_not_contains "$OUT" "$SECRET" "ticket text"
for r in "$SREQ" "$S2REQ"; do
  d="${r%/request.json}"
  assert_eq "$(find "$d" -name 'cap-*.json' | wc -l | tr -d ' ')" "1" "one capture in $d"
  assert_eq "$(jq -r '[.role, (.nonce == input.nonce), (.response.issues.nodes | length)] | map(tostring) | join(" ")' "$d"/cap-*.json "$r")" "search true 2" "$d: its own nonce"
  assert_eq "$(find "$d" -name '.cap.*' | wc -l | tr -d ' ')" "0" "no temp dir left in $d"
done
run "$S/jira-mine.sh" --from-mcp --anyone --any-status; assert_eq "$CODE" "0" "session 1 reads it"
run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/jira-mine.sh" --from-mcp --anyone --any-status; assert_eq "$CODE" "0" "session 2 reads it"

t "two sessions' different searches: a call is stored only where it matches; the caller's own reason is given first"
sandbox; open_search
run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/jira-mine.sh" --mcp-args --key PROJ-2; S2REQ=plans/.mcp/search/sess-2/request.json
hook "$(search_in "$(search_text)")"; assert_contains "$(receipt_text)" "captured the search" "session 1's call"
assert_eq "$(find plans/.mcp/search/$SESS -name 'cap-*' | wc -l | tr -d ' ')/$(find plans/.mcp/search/sess-2 -name 'cap-*' | wc -l | tr -d ' ')" "1/0" "only session 1's slot"
rm -f plans/.mcp/search/*/cap-*.json
jq '.expires_epoch = (now | floor) - 5' "$SREQ" > "$SB/r" && mv "$SB/r" "$SREQ"
hook "$(search_in "$(search_text)" 'project = "OTHER"')"; srej "no slot matches" "expired"
hook "$(search_in "$(search_text)" 'key in ("PROJ-2") ORDER BY created ASC' | jq -c '.session_id = "sess-2"')"
assert_contains "$(receipt_text)" "captured the search" "session 2's call still matches its own slot"
assert_eq "$(find plans/.mcp/search/sess-2 -name 'cap-*' | wc -l | tr -d ' ')" "1" "stored for session 2"

t "a search slot of another session arms the guard for a non-canonical key"
sandbox; run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/jira-mine.sh" --mcp-args >/dev/null
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"10001","fields":{}}')" guard; assert_eq "$CODE" "2" "blocked while session 2's search is open"
jq '.expires_epoch = (now | floor) - 1' plans/.mcp/search/sess-2/request.json > r.tmp && mv r.tmp plans/.mcp/search/sess-2/request.json
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"10001","fields":{}}')" guard; assert_eq "$CODE" "0" "expired: passes"

t "two sibling fetches (two sessions) both get the parent they share"
# open_req2: session 2 opens a ticket request (its own slot, plans/<KEY>/.mcp/sess-2/).
open_req2() { run env CLAUDE_CODE_SESSION_ID=sess-2 "$JC" mcp-request "$1" --for "$2"; assert_eq "$CODE" "0" "session 2: mcp-request $1 $2 exit"; }
slotreq() { echo "plans/$1/.mcp/$2/request.json"; }   # <KEY> <session>
sandbox; open_req PROJ-1 fetch; open_req2 PROJ-2 fetch
issue_call PROJ-1 >/dev/null; issue_call PROJ-2 "$(issue_text PROJ-2 PROJ-0)" >/dev/null
assert_eq "$(jq -c .allow_keys "$(slotreq PROJ-1 "$SESS")")/$(jq -c .allow_keys "$(slotreq PROJ-2 sess-2)")" '["PROJ-1","PROJ-0"]/["PROJ-2","PROJ-0"]' "both allow the parent"
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")"
assert_contains "$(receipt_text)" "captured PROJ-0, the parent of each of PROJ-1 PROJ-2" "receipt names both"
assert_contains "$(receipt_text)" "jira-context.sh fetch" "receipt names the next step"
assert_not_contains "$OUT" "$SENTINEL" "receipt text"
for ks in "PROJ-1 $SESS" "PROJ-2 sess-2"; do
  k="${ks% *}"; ks="${ks#* }"
  pc="$(for c in plans/$k/.mcp/$ks/cap-*.json; do [ "$(jq -r .role "$c")" = parent ] && echo "$c"; done)"
  assert_eq "$(printf '%s\n' "$pc" | grep -c .)" "1" "$k: one parent capture"
  assert_eq "$(jq -r '[(.nonce == input.nonce), .response.issues.nodes[0].key] | map(tostring) | join(" ")' "$pc" "$(slotreq "$k" "$ks")")" "true PROJ-0" "$k: under its own nonce"
done
assert_eq "$(find plans -name '.cap.*' | wc -l | tr -d ' ')" "0" "no temp dir left"
# A parent read that only one of the two requests accepts goes to that one.
sandbox; open_req PROJ-1 fetch; open_req2 PROJ-2 fetch
issue_call PROJ-1 >/dev/null; issue_call PROJ-2 "$(issue_text PROJ-2 PROJ-0)" >/dev/null
jq '.cloud_id = "other-site.atlassian.net"' "$(slotreq PROJ-2 sess-2)" > r.tmp && mv r.tmp "$(slotreq PROJ-2 sess-2)"
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")"
assert_contains "$(receipt_text)" "captured PROJ-0, the parent of PROJ-1 (fetch)" "one match: the usual receipt"
npar() { for c in plans/$1/.mcp/*/cap-*.json; do [ -f "$c" ] && jq -r .role "$c"; done | grep -c '^parent$' || true; }
assert_eq "$(npar PROJ-1)/$(npar PROJ-2)" "1/0" "stored only where it matched"

t "legacy single-slot leftovers (1.12.x) are swept by their own expiry; the slots next to them are kept"
sandbox
mkdir -p plans/.mcp/search plans/.mcp/bb
echo '{"expires_epoch": 1}' > plans/.mcp/search/request.json; echo junk > plans/.mcp/search/cap-1-1.json; mkdir plans/.mcp/search/.cap.x
echo '{"expires_epoch": 1}' > plans/.mcp/bb/request.json; echo junk > plans/.mcp/bb/cap-1-1.json
open_search >/dev/null
export ASDLC_BB_MCP_SERVER=bbfixture ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1
conf_set BB_TRANSPORT mcp; run "$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] hi"; assert_eq "$CODE" "0" "a live bb slot"
unset ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE
run "$RS" lock; ID="$OUT"; assert_eq "$CODE" "0" "lock exit"
for f in plans/.mcp/search/request.json plans/.mcp/search/cap-1-1.json plans/.mcp/search/.cap.x plans/.mcp/bb/request.json plans/.mcp/bb/cap-1-1.json; do
  [ ! -e "$f" ] && ok || nok "legacy $f kept"
done
assert_file "$SREQ"; assert_file "plans/.mcp/bb/pr-7@$SESS/request.json"
run "$RS" unlock "$ID"
sandbox; mkdir -p plans/.mcp/search
jq -n '{expires_epoch: ((now | floor) + 300)}' > plans/.mcp/search/request.json
run "$RS" lock; ID="$OUT"
assert_file plans/.mcp/search/request.json; run "$RS" unlock "$ID"
sandbox; mkdir -p plans/.mcp/bb; echo junk > plans/.mcp/bb/cap-1-1.json
run "$RS" lock; ID="$OUT"; [ -f plans/.mcp/bb/cap-1-1.json ] && ok || nok "a fresh orphan capture was swept"
run "$RS" unlock "$ID"
touch -t 202001010000 plans/.mcp/bb/cap-1-1.json
run "$RS" lock; ID="$OUT"; [ ! -e plans/.mcp ] && ok || nok "an old orphan capture was kept"
run "$RS" unlock "$ID"
sandbox; mkdir -p "$SB/keep" plans/.mcp; echo '{"expires_epoch": 1}' > "$SB/keep/request.json"; ln -s "$SB/keep" plans/.mcp/bb
run "$RS" lock; ID="$OUT"; [ -f "$SB/keep/request.json" ] && ok || nok "swept a legacy request through a symlinked bb directory"
run "$RS" unlock "$ID"

t "the hook ignores a legacy single-slot request: it is not a session's slot"
sandbox; mkdir -p plans/.mcp/search; run "$S/jira-mine.sh" --mcp-args --anyone --any-status
mv "$SREQ" plans/.mcp/search/request.json; rmdir "plans/.mcp/search/$SESS"
hook "$(search_in "$(search_text)")"; assert_eq "$CODE/$OUT/$ERR" "0//" "silent"; assert_eq "$(scaps | grep -c . || true)" "0" "nothing stored"

# ---- S2 Task 5 (D9, D11): every request belongs to the session that opened it ----------------
# hookenv: the hook with environment changes (env options and NAME=value pairs before the stdin).
hookenv() {  # <stdin json> [env args...]
  local in="$1"; shift
  run env "$@" CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "$1" | "$2"' _ "$in" "$HOOK"
}
as_sess() { jq -c --arg s "$1" '.session_id = $s'; }     # stdin json -> the same call from session $1
silent() {  # <what>: the hook let the call through untouched
  assert_eq "$CODE/$OUT/$ERR" "0//" "$1: passed through"
}
withheld() {  # <what> <reason fragment>
  assert_eq "$CODE" "0" "$1: exit"; assert_contains "$(receipt_text)" "rejected" "$1: withheld"
  assert_contains "$(receipt_text)" "$2" "$1: reason"; assert_not_contains "$OUT$ERR" "$SENTINEL" "$1: sentinel"
}

t "D9: another session's open ticket request never withholds this session's unrelated read"
sandbox; open_req2 PROJ-1 fetch
issue_call PROJ-5; silent "an unrelated ticket"
hook "$(stdin_json "$TOOL" PROJ-1 '["summary"]' markdown "$(issue_text PROJ-1)")"; silent "the same ticket, other fields"
hook "$(cid "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1)")" other-site.atlassian.net)"; silent "the same ticket, another site"
hook "$(stdin_json "mcp__other_server__getJiraIssue" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1)")"; silent "another server"
hook "$(stdin_json "$TOOL" "PROJ-1 x" "$FIELDS" markdown "$(issue_text PROJ-1)")"; silent "no valid key"
assert_eq "$(ncaps)" "0" "nothing stored"
# The exact printed call is still stored for session 2 (a capture goes to every request it matches).
issue_call PROJ-1; assert_contains "$(receipt_text)" "asdlc captured PROJ-1 (fetch)" "a matching call is captured"
assert_eq "$(find plans/PROJ-1/.mcp/sess-2 -name 'cap-*.json' | wc -l | tr -d ' ')" "1" "in session 2's slot"
# Once this session has a request of its own, an unrelated read is withheld again.
open_req PROJ-7 fetch
issue_call PROJ-5; withheld "this session's own request open" "no open request covers"
hook "$(stdin_json "$TOOL" PROJ-1 '["summary"]' markdown "$(issue_text PROJ-1)")"; withheld "other fields, own request open" "fields or format differ"

t "D9: another session's expired or unreadable ticket request withholds nothing; this session's still does"
sandbox; open_req2 PROJ-1 fetch
jq '.expires_epoch = (now | floor) - 1' "$(slotreq PROJ-1 sess-2)" > r.tmp && mv r.tmp "$(slotreq PROJ-1 sess-2)"
issue_call PROJ-1; silent "session 2's expired request of this ticket"
mkdir -p plans/PROJ-2/.mcp/sess-2; echo '{broken' > "$(slotreq PROJ-2 sess-2)"
issue_call PROJ-2; silent "session 2's unreadable request"
issue_call PROJ-5; silent "an unrelated ticket"
mkdir -p "plans/PROJ-3/.mcp/$SESS"; echo '{broken' > "$(slotreq PROJ-3 "$SESS")"
issue_call PROJ-5; withheld "this session's unreadable request" "no open request covers"
rm -rf "plans/PROJ-3/.mcp/$SESS"; open_req PROJ-1 fetch
jq '.expires_epoch = (now | floor) - 1' "$(slotreq PROJ-1 "$SESS")" > r.tmp && mv r.tmp "$(slotreq PROJ-1 "$SESS")"
issue_call PROJ-1; withheld "this session's expired request" "expired"
assert_eq "$(ncaps)" "0" "nothing stored"

t "D9: the session is the payload's session_id, the environment's only without one, and pid-<CLAUDE_PID>"
sandbox; open_req2 PROJ-1 fetch
U="$(stdin_json "$TOOL" PROJ-5 "$FIELDS" markdown "$(issue_text PROJ-5)")"
hookenv "$(as_sess sess-2 <<<"$U")"; withheld "payload session 2" "no open request covers"
hookenv "$(as_sess sess-2 <<<"$U")" CLAUDE_CODE_SESSION_ID=sess-1; withheld "payload session 2, environment session 1" "no open request covers"
hookenv "$(as_sess sess-1 <<<"$U")" CLAUDE_CODE_SESSION_ID=sess-2; silent "payload session 1, environment session 2: the payload wins"
hookenv "$(jq -c 'del(.session_id)' <<<"$U")" CLAUDE_CODE_SESSION_ID=sess-2; withheld "no payload id: the environment's" "no open request covers"
hookenv "$(as_sess '' <<<"$U")" CLAUDE_CODE_SESSION_ID=sess-1; silent "an empty payload id, environment session 1"
hookenv "$(jq -c 'del(.session_id)' <<<"$U")" -u CLAUDE_CODE_SESSION_ID; silent "no id anywhere"
# A script with no session id files its slot as pid-<CLAUDE_PID>; the hook sees that PID.
sandbox
run env -u CLAUDE_CODE_SESSION_ID CLAUDE_PID=$$ ASDLC_SESSION_COMM=no-such-session-process "$JC" mcp-request PROJ-1 --for fetch
assert_eq "$CODE" "0" "pid slot: opened"; assert_file "plans/PROJ-1/.mcp/pid-$$/request.json"
hookenv "$(as_sess some-uuid <<<"$U")" CLAUDE_PID=$$; withheld "the slot of this session's PID" "no open request covers"
hookenv "$(as_sess some-uuid <<<"$U")" CLAUDE_PID=1; silent "another PID"

t "D9: another session's open search never withholds this session's different search"
sandbox; run env CLAUDE_CODE_SESSION_ID=sess-2 "$S/jira-mine.sh" --mcp-args --key PROJ-2; assert_eq "$CODE" "0" "session 2 searches"
hook "$(search_in "$(search_text)")"; silent "another selection"
hook "$(search_in "$(search_text)" "$SJQL" "$SF" 40 "mcp__other_server__searchJiraIssuesUsingJql")"; silent "another server"
assert_eq "$(scaps | grep -c . || true)" "0" "nothing stored"
jq '.expires_epoch = (now | floor) - 5' plans/.mcp/search/sess-2/request.json > "$SB/r" && mv "$SB/r" plans/.mcp/search/sess-2/request.json
hook "$(search_in "$(search_text)" 'key in ("PROJ-2") ORDER BY created ASC')"; silent "session 2's expired request"
open_search; hook "$(search_in "$(search_text)" 'project = "OTHER"')"; srej "this session's own search open" "differ from what the request asked for"

t "D9: the comment guard still counts every session's request (it protects the ticket)"
sandbox; open_req2 PROJ-1 comment
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "no marker here")")" guard
assert_eq "$CODE" "2" "an unmarked comment on session 2's ticket"; assert_contains "$ERR" "pipeline marker" "reason"
hook "$(guard_in editJiraIssue '{"issueIdOrKey":"10001","fields":{}}')" guard; assert_eq "$CODE" "2" "a non-canonical key while session 2's request is open"

t "D9: each session's ticket slot is separate: opening one never touches the other's"
sandbox; open_req PROJ-1 fetch; N1="$(jq -r .nonce "$(slotreq PROJ-1 "$SESS")")"
open_req2 PROJ-1 check; N2="$(jq -r .nonce "$(slotreq PROJ-1 sess-2)")"
assert_eq "$(jq -r '[.kind, .nonce] | join(" ")' "$(slotreq PROJ-1 "$SESS")")" "fetch $N1" "session 1's request untouched"
assert_eq "$(jq -r .kind "$(slotreq PROJ-1 sess-2)")" "check" "session 2's request"
[ "$N1" != "$N2" ] && ok || nok "two requests, two nonces"
issue_call PROJ-1; assert_contains "$(receipt_text)" "asdlc captured PROJ-1 (fetch)" "session 1's call: its own request speaks"
for ss in "$SESS $N1" "sess-2 $N2"; do
  sd="plans/PROJ-1/.mcp/${ss% *}"
  assert_eq "$(find "$sd" -name 'cap-*.json' | wc -l | tr -d ' ')/$(jq -r .nonce "$sd"/cap-*.json)" "1/${ss#* }" "${ss% *}: one capture under its own nonce"
done
assert_eq "$(jq -c .allow_keys "$(slotreq PROJ-1 "$SESS")")/$(jq -c .allow_keys "$(slotreq PROJ-1 sess-2)")" '["PROJ-1","PROJ-0"]/["PROJ-1"]' "only the fetch takes the parent"
rm -f plans/PROJ-1/.mcp/*/cap-*.json
hook "$(stdin_json "$TOOL" PROJ-1 "$FIELDS" markdown "$(issue_text PROJ-1 PROJ-0)" | as_sess sess-2)"
assert_contains "$(receipt_text)" "asdlc captured PROJ-1 (check)" "session 2's call: its own request speaks"
open_req PROJ-1 transition
assert_eq "$(jq -r .nonce "$(slotreq PROJ-1 sess-2)")/$(find plans/PROJ-1/.mcp/sess-2 -name 'cap-*.json' | wc -l | tr -d ' ')" "$N2/1" "a new request of session 1 keeps session 2's request and capture"
# Two sessions fetching one ticket both accept, and both get, its parent.
sandbox; open_req PROJ-1 fetch; open_req2 PROJ-1 fetch
issue_call PROJ-1 >/dev/null
assert_eq "$(jq -c .allow_keys "$(slotreq PROJ-1 "$SESS")")/$(jq -c .allow_keys "$(slotreq PROJ-1 sess-2)")" '["PROJ-1","PROJ-0"]/["PROJ-1","PROJ-0"]' "both allow the parent"
hook "$(stdin_json "$TOOL" PROJ-0 "$PFIELDS" markdown "$(issue_text PROJ-0)")"
assert_contains "$(receipt_text)" "captured PROJ-0, the parent of each of PROJ-1 PROJ-1" "the parent for both"
assert_eq "$(npar PROJ-1)" "2" "one parent capture in each slot"

t "D9: a legacy ticket request (plans/<KEY>/.mcp/request.json, 1.13-1.14) is ignored by the hook and swept by its expiry"
sandbox; open_req PROJ-1 fetch; mv "$(slotreq PROJ-1 "$SESS")" plans/PROJ-1/.mcp/request.json; rmdir "plans/PROJ-1/.mcp/$SESS"
issue_call PROJ-1; silent "a live legacy request is not read"
issue_call PROJ-5; silent "nor does it withhold another read"
assert_eq "$(ncaps)" "0" "nothing stored"
open_req PROJ-2 comment; mv "$(slotreq PROJ-2 "$SESS")" plans/PROJ-2/.mcp/request.json; rmdir "plans/PROJ-2/.mcp/$SESS"
hook "$(guard_in addCommentToJiraIssue "$(comment_in md "no marker here" '{"issueIdOrKey":"PROJ-2"}')")" guard
assert_eq "$CODE" "0" "a legacy comment request does not arm the guard"
run "$S/jira-notify.sh" --from-mcp PROJ-2; assert_eq "$CODE" "1" "the scripts do not read it either"
# The sweep: an expired legacy request goes with its captures; a live one and the slots next to it stay.
sandbox; open_req PROJ-1 fetch
echo '{"expires_epoch": 1}' > plans/PROJ-1/.mcp/request.json; echo junk > plans/PROJ-1/.mcp/cap-1-1.json; mkdir plans/PROJ-1/.mcp/.cap.x
mkdir -p plans/PROJ-2/.mcp; jq -n '{expires_epoch: ((now | floor) + 300)}' > plans/PROJ-2/.mcp/request.json
mkdir -p plans/PROJ-3/.mcp; echo junk > plans/PROJ-3/.mcp/cap-1-1.json
mkdir -p plans/PROJ-4/.mcp; echo junk > plans/PROJ-4/.mcp/cap-1-1.json; touch -t 202001010000 plans/PROJ-4/.mcp/cap-1-1.json
run "$RS" lock; ID="$OUT"; assert_eq "$CODE" "0" "lock exit"
for f in plans/PROJ-1/.mcp/request.json plans/PROJ-1/.mcp/cap-1-1.json plans/PROJ-1/.mcp/.cap.x; do [ ! -e "$f" ] && ok || nok "legacy $f kept"; done
assert_file "$(slotreq PROJ-1 "$SESS")"
assert_file plans/PROJ-2/.mcp/request.json
[ -f plans/PROJ-3/.mcp/cap-1-1.json ] && ok || nok "a fresh orphan legacy capture was swept"
[ ! -e plans/PROJ-4/.mcp ] && ok || nok "an old orphan legacy capture was kept"
run "$RS" unlock "$ID"

t "D11 m2: an rmdir of an empty kind directory racing mkdir -p never loses a request"
REALMKDIR="$(command -v mkdir)"
# A mkdir that, once, behaves as if another session's rmdir landed between mkdir -p's levels: it
# makes the directories above the slot, removes the last one, and fails the way mkdir -p then fails.
mkrace() {
  rm -f "$SB/race.done"; mkdir -p "$SB/racebin"
  cat > "$SB/racebin/mkdir" <<RACE
#!/bin/bash
if [ ! -e "$SB/race.done" ] && [ "\$1" = -p ]; then
  case "\$2" in
    *.mcp/*) : > "$SB/race.done"; "$REALMKDIR" -p "\$(dirname "\$2")"; rmdir "\$(dirname "\$2")"
             echo "mkdir: \$2: No such file or directory" >&2; exit 1 ;;
  esac
fi
exec "$REALMKDIR" "\$@"
RACE
  chmod +x "$SB/racebin/mkdir"
}
sandbox; mkrace
run env PATH="$SB/racebin:$PATH" "$JC" mcp-request PROJ-1 --for fetch
assert_eq "$CODE" "0" "ticket: opened"; assert_file "$SB/race.done"; assert_file "$(slotreq PROJ-1 "$SESS")"
mkrace; run env PATH="$SB/racebin:$PATH" "$S/jira-mine.sh" --mcp-args --anyone --any-status
assert_eq "$CODE" "0" "search: opened"; assert_file "$SB/race.done"; assert_file "$SREQ"
conf_set BB_TRANSPORT mcp; mkrace
run env PATH="$SB/racebin:$PATH" ASDLC_BB_MCP_SERVER=bbfixture ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1 "$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] hi"
assert_eq "$CODE" "0" "bb: opened"; assert_file "$SB/race.done"; assert_file "plans/.mcp/bb/pr-7@$SESS/request.json"
# The same race for real: openers in several sessions while empty kind directories are removed.
sandbox
( n=0; while [ "$n" -lt 400 ]; do rmdir plans/.mcp/search plans/.mcp 2>/dev/null; n=$((n + 1)); done ) & RP=$!
for n in 1 2 3 4 5 6 7 8; do env CLAUDE_CODE_SESSION_ID="race-$n" "$S/jira-mine.sh" --mcp-args --anyone --any-status >/dev/null 2>&1 || nok "race-$n: the open failed"; done
wait "$RP"
assert_eq "$(find plans/.mcp/search -name request.json | wc -l | tr -d ' ')" "8" "every request is there"

finish
