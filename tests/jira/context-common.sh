# Sourced by the test-context-*.sh files after helpers.sh (not a test file itself, so run.sh does not
# pick it up): the shared setup and helpers for jira-context.sh fetch / build / fingerprint / check.
JC="$S/jira-context.sh"
PS="$SHARED/plan-state.sh"
API=jira/rest/api/2
# The stale check refuses fixture mode unless a test says otherwise (see the fixture-mode test in test-context-fingerprint.sh).
export ASDLC_TEST_FIXTURE_CHECK=1
# The session the scripts see (never the developer's own; $$ stands in for the claude process): an MCP
# ticket request lives in its slot, plans/<KEY>/.mcp/<session>/.
SESS=context-session; export CLAUDE_PID=$$ CLAUDE_CODE_SESSION_ID="$SESS"

ctx_sandbox() {  # [conf lines...]: a sandbox with the context fixtures and a tiny PNG for attachment 10001
  sandbox "$@"; use_fixtures context
  mkdir -p "fx/$API/attachment/content"
  printf '\211PNG\r\n\032\n\000\001' > "fx/$API/attachment/content/10001.json"
}
gets() { requests | jq -r '[.[] | select(.method == "GET") | .path] | join(" ")'; }
plan_file() {  # <KEY> <status>: a plan with a header block, written directly
  mkdir -p plans; printf '<!-- asdlc\nticket: %s\nstatus: %s\nplan_hash: sha256:00\n-->\n# plan\n' "$1" "$2" > "plans/$1.plan.md"
}
fp() { run "$JC" fingerprint "$1"; echo "$OUT"; }
# A copy of the fetched raw dir at $SB/<name> with a jq filter applied to one of its files.
variant() {  # <name> <jq filter over issue.json>
  rm -rf "${SB:?}/${1:?}"; cp -R plans/PROJ-1/raw "$SB/$1"
  jq -c "$2" plans/PROJ-1/raw/issue.json > "$SB/$1/issue.json"
}
variant_comments() {  # <name> <jq filter over comments-0.json>
  rm -rf "${SB:?}/${1:?}"; cp -R plans/PROJ-1/raw "$SB/$1"
  jq -c "$2" plans/PROJ-1/raw/comments-0.json > "$SB/$1/comments-0.json"
}

# Captures as the MCP hook writes them (see test-context-mcp.sh); the hook itself is tested in test-mcp-capture.sh.
MCPFX="$FIXTURES/context-mcp"
write_cap() {  # <KEY> <role> <response file> [epoch offset from the request] [nonce override] [jq filter on the issue node]
  local req="plans/$1/.mcp/$SESS/request.json" node="${6:-.}"
  jq -n --slurpfile r "$3" --slurpfile q "$req" --arg role "$2" --argjson off "${4:-0}" --arg nonce "${5:-}" '
    {nonce: (if $nonce == "" then $q[0].nonce else $nonce end), tool_name: "mcp__\($q[0].server)__getJiraIssue",
     session_id: "s1", captured_epoch: ($q[0].created_epoch + $off), role: $role, response: ($r[0] | del(.context))}
    | .response.issues.nodes[0] |= ('"$node"')' \
    > "plans/$1/.mcp/$SESS/cap-$(jq -r '.created_epoch' "$req")-$RANDOM$RANDOM.json"
}
mcp_caps() {  # [issue filter]: open a fetch request for PROJ-1 and capture the issue and its parent
  run "$JC" mcp-request PROJ-1 --for fetch
  write_cap PROJ-1 issue "$MCPFX/issue.response.json" 0 "" "${1:-}"
  write_cap PROJ-1 parent "$MCPFX/parent.response.json"
}
mcp_sandbox() { ctx_sandbox "$@"; mcp_caps; }

# ---- approved plans for the stale check (REST and mcp) -------------------------------------
# An approved plan whose header carries the fingerprint of a fetch of the fixture ticket.
approved_plan() {  # [KEY]: fetch, write a plan, stamp it (picks up the fingerprint), approve by hand
  local k="${1:-PROJ-1}"
  run "$JC" fetch "$k" >/dev/null 2>&1
  printf '# %s: plan\n\n## Changes\n1. do it\n' "$k" > "plans/$k.plan.md"
  "$PS" stamp "plans/$k.plan.md" >/dev/null
  approve_plan "plans/$k.plan.md"
  : > "$ASDLC_FIXTURE_LOG"
}
edit_fx() {  # <fixture file under fx/jira/rest/api/2/> <jq filter>
  jq "$2" "fx/$API/$1" > fx/t && mv fx/t "fx/$API/$1"
}
unchanged_plan() {  # <what>: the plan is byte-identical to $SB/before and nothing else was written
  cmp -s plans/PROJ-1.plan.md "$SB/before" && ok || nok "plan changed ($1)"
  [ ! -e plans/PROJ-1.plan.prev.md ] && ok || nok ".prev written ($1)"
  [ ! -e plans/PROJ-1/changes.md ] && ok || nok "changes.md written ($1)"
}
mcp_approved_plan() {  # a plan made over MCP: fetch from captures, stamp, approve by hand
  ctx_sandbox; mcp_caps
  run "$JC" fetch PROJ-1 --source mcp >/dev/null 2>&1
  printf '# PROJ-1: plan\n\n## Changes\n1. do it\n' > plans/PROJ-1.plan.md
  "$PS" stamp plans/PROJ-1.plan.md >/dev/null
  approve_plan plans/PROJ-1.plan.md
  : > "$ASDLC_FIXTURE_LOG"; cp plans/PROJ-1.plan.md "$SB/before"
}
check_caps() {  # [issue filter] [epoch offset]: open a check request and capture the issue under it
  run "$JC" mcp-request PROJ-1 --for check
  write_cap PROJ-1 issue "$MCPFX/issue.response.json" "${2:-0}" "" "${1:-}"
}
