# shellcheck shell=bash
# The MCP request library of the Jira leg: how a script opens a capture request, reads it back and
# picks the capture the hook stored. Sourced by lib.sh; not meant to be run on its own.
# The protocol (request schema, envelope, receipts, exit codes, TTL, who opens and who takes what)
# is written down once, in jira/README.md ("Capture protocol"). Written for bash 3.2.
#
# Openers:   asdlc_mcp_ticket_request (kind fetch|check|transition|comment), jira-mine.sh (search),
#            asdlc_bb_mcp_open in lib.sh (bb). All three go through mcp_request_open.
# Slots:     one request per directory, each named by the Claude Code session that opened it:
#            plans/<KEY>/.mcp/<session> (a ticket), plans/.mcp/search/<session> (a search) and
#            plans/.mcp/bb/pr-<id>@<session> or plans/.mcp/bb/open-<branch slug>@<session> (bb).
#            So two sessions never share a request, even on one ticket or one PR.
# Consumers: asdlc_mcp_take (the ticket requests), jira-mine.sh --from-mcp and asdlc_bb_mcp_take.
#            All three go through mcp_request_load and mcp_pick_capture.

MCP_TTL=600                                   # seconds a request stays open: the one place it is written
MCP_PARENT_FIELDS="summary,description,status,issuetype"

# The host of JIRA_BASE_URL, which the Atlassian MCP accepts as its cloudId. Returns 1 (the reason on
# stderr) unless the URL passes asdlc_jira_url_ok (lib.sh): https only, the same host rules as REST.
asdlc_mcp_cloud() {
  local h
  asdlc_jira_url_ok "${JIRA_BASE_URL:-}" || return 1
  h="${JIRA_BASE_URL#https://}"; h="${h%%[:/]*}"
  printf '%s' "$h"
}

# The name of the Atlassian MCP server (per install, from the environment, never the repo).
asdlc_mcp_server() {
  local s="${ASDLC_JIRA_MCP_SERVER:-claude_ai_Atlassian}"
  [[ $s =~ ^[A-Za-z0-9_-]+$ ]] || { echo "ASDLC_JIRA_MCP_SERVER must be letters, digits, _ and - only" >&2; return 1; }
  printf '%s' "$s"
}

# Return 1 with MCP_WHY set when <path> or any directory above it is a symbolic link.
mcp_path_clean() {  # <relative path>
  local rest="$1" acc="" seg
  while [ -n "$rest" ]; do
    seg="${rest%%/*}"; acc="${acc:+$acc/}$seg"
    if [ -L "$acc" ]; then MCP_WHY="refusing: $acc is a symbolic link"; return 1; fi
    case "$rest" in */*) rest="${rest#*/}" ;; *) rest="" ;; esac
  done
}

# The calling session's slot name (MCP_SID): asdlc_session_id, [A-Za-z0-9_-], at most 80 characters
# (the capture hook keeps 80 of the payload's session_id). Returns 1 with MCP_WHY set when there is no
# session: a shared fallback slot would let two sessions overwrite each other's request.
mcp_session() {
  MCP_SID="$(asdlc_session_id 2>/dev/null)" || MCP_SID=""
  [[ $MCP_SID =~ ^[A-Za-z0-9_-]{1,80}$ ]] && return 0
  MCP_SID=""
  MCP_WHY="no Claude Code session found (CLAUDE_CODE_SESSION_ID is unset or malformed and no claude process runs this script); an MCP request is filed per session, so run it from a Claude Code session"
  return 1
}

# The ticket slot of <KEY> for this session: MCP_DIR=plans/<KEY>/.mcp/<session>. Returns 1 (MCP_WHY).
# Before 1.15.0 the request sat in plans/<KEY>/.mcp itself; that file is no longer read (run-state.sh
# lock sweeps it when it expires).
mcp_ticket_slot() {  # <KEY>
  MCP_DIR=""
  mcp_session || return 1
  MCP_DIR="plans/$1/.mcp/$MCP_SID"
}

# Open a request in <dir> (one slot): drop the earlier request and captures of that slot only, never a
# neighbour's, and write <dir>/request.json with the fields every request carries (v, kind, server,
# nonce, created_epoch, expires_epoch) plus the members of <extra-json>. Returns 2 (MCP_WHY set) for a symbolic link, 1 for a failed write.
# Another session may remove an empty kind directory (rmdir plans/.mcp/bb plans/.mcp after its own
# take) between the levels mkdir -p creates, or sweep an old empty slot before the temp file lands in
# it: the directory and the temp file are therefore made together, and tried again when that fails.
mcp_request_open() {  # <dir> <kind> <server> <extra-json>
  local dir="$1" kind="$2" server="$3" extra="$4" now nonce tmp="" n
  MCP_WHY=""
  mcp_path_clean "$dir" || return 2
  for n in 1 2 3 4 5 6 7 8; do
    if mkdir -p "$dir" 2>/dev/null && tmp="$(mktemp "$dir/.request.XXXXXX" 2>/dev/null)"; then break; fi
    tmp=""
  done
  [ -n "$tmp" ] || { MCP_WHY="could not create the request directory $dir"; return 1; }
  mcp_path_clean "$dir" || { rm -f "$tmp"; return 2; }
  rm -f "$dir"/request.json "$dir"/cap-*.json
  now="$(date +%s)"; nonce="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  jq -n --arg kind "$kind" --arg server "$server" --arg nonce "$nonce" --argjson now "$now" --argjson ttl "$MCP_TTL" --argjson extra "$extra" \
      '{v: 1, kind: $kind, server: $server, nonce: $nonce, created_epoch: $now, expires_epoch: ($now + $ttl)} + $extra' > "$tmp" ||
    { rm -f "$tmp"; MCP_WHY="could not write the request"; return 1; }
  mv "$tmp" "$dir/request.json"
}

# Open a ticket request (plans/<KEY>/.mcp/<session>) for <kind> (fetch|check|transition|comment) and
# print the one call the model may make: {"tool":...,"args":{...}}. Returns 2 (MCP_WHY set) with no
# session, no usable JIRA_BASE_URL host or a bad server name, else as mcp_request_open (2 a symbolic
# link, 1 a failed write). It copies PIPELINE_COMMENT_MARKER into the request but does not check it:
# the caller checks it first (asdlc_need_marker, which exits 1; jira-context.sh mcp-request).
asdlc_mcp_ticket_request() {  # <KEY> <kind> <issue-fields csv> [questions tag, comment only]
  local key="$1" kind="$2" ifields="$3" qtag="${4:-}" server host extra
  mcp_ticket_slot "$key" || return 2
  host="$(asdlc_mcp_cloud)" || { MCP_WHY="JIRA_BASE_URL is refused, so no MCP cloudId (see above)"; return 2; }
  server="$(asdlc_mcp_server)" || { MCP_WHY="ASDLC_JIRA_MCP_SERVER must be letters, digits, _ and - only"; return 2; }
  extra="$(jq -nc --arg key "$key" --arg kind "$kind" --arg cloud "$host" --arg marker "$PIPELINE_COMMENT_MARKER" \
        --arg ifields "$ifields" --arg qtag "$qtag" --arg pfields "$MCP_PARENT_FIELDS" '
      def md($f): {fields: $f, format: "markdown"};
      {key: $key, cloud_id: $cloud, marker: $marker,
       calls: (if $kind == "fetch" then {getJiraIssue: md(($ifields | split(",")) + ["comment"]), parent: md($pfields | split(","))}
               elif $kind == "check" then {getJiraIssue: md(($ifields | split(",")) + ["comment"])}
               elif $kind == "transition" then {getJiraIssue: md(["status"]), getTransitionsForJiraIssue: {}, transitionJiraIssue: {}}
               else {addCommentToJiraIssue: {}} end),
       allow_keys: [$key]} + (if $kind == "comment" and $qtag != "" then {questions_tag: $qtag} else {} end)')" || { MCP_WHY="could not write the request"; return 1; }
  mcp_request_open "$MCP_DIR" "$kind" "$server" "$extra" || return $?
  jq -nc --arg t "mcp__${server}__$(if [ "$kind" = comment ]; then echo addCommentToJiraIssue; else echo getJiraIssue; fi)" \
        --arg cloud "$host" --arg key "$key" --slurpfile r "$MCP_DIR/request.json" '
      {tool: $t, args: ({cloudId: $cloud, issueIdOrKey: $key}
        + (if $r[0].calls.getJiraIssue then {fields: $r[0].calls.getJiraIssue.fields, responseContentFormat: "markdown", updateHistory: false} else {} end))}'
}

# Read and check the request <req>. <what> names it in messages ("MCP request for PROJ-1"), <kind> is
# the kind the caller serves, <how> says how to open a new one ("with jira-mine.sh --mcp-args"), and
# <key>, when given, must be the request's key. Returns 1 with MCP_WHY set when the request is
# missing, unreadable, of another kind or expired. On success MCP_SERVER, MCP_NONCE, MCP_CREATED,
# MCP_EXPIRES, MCP_OP and MCP_TOOL hold its fields (MCP_OP and MCP_TOOL are "null" when it has none).
mcp_request_load() {
  local req="$1" what="$2" kind="$3" how="$4" key="${5:-}" line v rkind rkey
  MCP_WHY=""; MCP_SERVER=""; MCP_NONCE=""; MCP_CREATED=""; MCP_EXPIRES=""; MCP_OP=""; MCP_TOOL=""
  mcp_path_clean "$req" || return 1
  [ -f "$req" ] || { MCP_WHY="no open $what; open one $how, make the call it prints, then retry"; return 1; }
  line="$(jq -r '[.v, .kind, .server, .nonce, .created_epoch, .expires_epoch, .key, .op, .tool] | map(tostring) | join(" ")' "$req" 2>/dev/null)" || line=""
  read -r v rkind MCP_SERVER MCP_NONCE MCP_CREATED MCP_EXPIRES rkey MCP_OP MCP_TOOL <<<"$line" || true
  if ! { [ "${v:-}" = 1 ] && [[ ${rkind:-} =~ ^[a-z]+$ ]] && [[ ${MCP_SERVER:-} =~ ^[A-Za-z0-9_-]+$ ]] &&
         [[ ${MCP_NONCE:-} =~ ^[0-9a-f]{8,64}$ ]] && [[ ${MCP_CREATED:-} =~ ^[0-9]+$ ]] && [[ ${MCP_EXPIRES:-} =~ ^[0-9]+$ ]] &&
         { [ -z "$key" ] || [ "${rkey:-}" = "$key" ]; }; }; then
    MCP_WHY="the $what is unreadable; open a new one $how"; return 1
  fi
  [ "$rkind" = "$kind" ] || { MCP_WHY="the open $what is for $rkind, not $kind; open a new one $how"; return 1; }
  [ "$MCP_EXPIRES" -gt "$(date +%s)" ] || { MCP_WHY="the $what has expired; open a new one $how"; return 1; }
}

# Print the file of the newest valid capture in <dir> (nothing if none). Valid means: an object with
# the request's <nonce>, the <tool> name and <role>, taken no earlier than the request's <created>
# epoch, and satisfying <filter>, a jq condition over the capture (it may use $want). Ties on the
# second go to the later file name. <filter> is spliced into the jq program as text, so it must be an
# MCP_FILTER_* constant (below), never a string built from input. Never exits.
mcp_pick_capture() {  # <dir> <nonce> <created> <tool> <role> <want> <filter>
  local dir="$1" nonce="$2" created="$3" tool="$4" role="$5" want="$6" filter="$7" f e best="" beste=-1
  for f in "$dir"/cap-*.json; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    e="$(jq -r --arg n "$nonce" --argjson c "$created" --arg tool "$tool" --arg role "$role" --arg want "$want" '
          select(type == "object" and .nonce == $n and .tool_name == $tool and .role == $role
                 and (.captured_epoch | type) == "number" and .captured_epoch >= $c
                 and ('"$filter"'))
          | .captured_epoch | floor' "$f" 2>/dev/null)" || continue
    [[ $e =~ ^[0-9]+$ ]] || continue
    if [ "$e" -gt "$beste" ] || { [ "$e" = "$beste" ] && [[ $f > $best ]]; }; then best="$f"; beste="$e"; fi
  done
  printf '%s' "$best"
}

# Capture filters (jq conditions for mcp_pick_capture). The <filter> argument of mcp_pick_capture is
# spliced into the jq program as text, so it must always be one of these MCP_FILTER_* constants, never
# a string built from input.
MCP_FILTER_ANY='(.response | type) != "null"'
MCP_FILTER_ISSUE='(.response | type) == "object" and ((.response.issues.nodes // []) | length) == 1
  and (.response.issues.nodes[0].fields | type) == "object" and .response.issues.nodes[0].key == $want'
MCP_FILTER_SEARCH='(.response.issues.nodes | type) == "array"'
# A Bitbucket id (the PR's, or the comment's) as asdlc_pr_id_ok takes it: no leading zero, at most 18
# digits. \A and \z, not ^ and $: in jq, $ also matches before a final newline ("12\n").
MCP_FILTER_BB='(.response.id | type) == "string" and (.response.id | test("\\A[1-9][0-9]{0,17}\\z"))'

# Read the captures of this session's plans/<KEY>/.mcp/<session> for <kind> into <outdir>/<role>.json, or
# into <outdir>/<file> for a role given as <role>=<file> (the stored response of each role: "issue" and "parent" are getJiraIssue nodes, any other role is the tool's own name
# and its whole response). The request must be of <kind>, be about <KEY> and not have expired; a
# capture counts only if its nonce is the request's, it came from the request's server and tool,
# it is not older than the request, and (issue) it is for <KEY>. Role "parent" is optional: it is
# the capture of the parent the issue names, if there is one. The newest valid capture per role
# wins. The captures are deleted once read (use once); the request stays, for asdlc_mcp_close.
# Never exits: returns 1 with MCP_WHY set. On success MCP_SERVER is the request's server name.
asdlc_mcp_take() {  # <KEY> <kind> <outdir> <role>[=<file>]...
  local key="$1" kind="$2" out="$3" dir role file tool best want filter pk arg written=()
  local issuefile="issue.json"
  shift 3
  mcp_ticket_slot "$key" || return 1
  dir="$MCP_DIR"
  mcp_request_load "$dir/request.json" "MCP request for $key" "$kind" "with jira-context.sh mcp-request $key --for $kind" "$key" || return 1
  mkdir -p "$out"
  for arg in "$@"; do
    role="${arg%%=*}"; file="$role.json"; case "$arg" in *=*) file="${arg#*=}" ;; esac
    [ "$role" != issue ] || issuefile="$file"
    tool="mcp__${MCP_SERVER}__$role"; want="$key"; filter="$MCP_FILTER_ANY"
    case "$role" in
      issue|parent) tool="mcp__${MCP_SERVER}__getJiraIssue"; filter="$MCP_FILTER_ISSUE" ;;
    esac
    if [ "$role" = parent ]; then
      pk="$(jq -r '.fields.parent.key // "" | tostring' "$out/$issuefile" 2>/dev/null)" || pk=""
      asdlc_is_key "$pk" || continue
      want="$pk"
    fi
    best="$(mcp_pick_capture "$dir" "$MCP_NONCE" "$MCP_CREATED" "$tool" "$role" "$want" "$filter")"
    if [ -z "$best" ]; then
      [ "$role" != parent ] || continue
      MCP_WHY="no valid $role capture of $key under the open MCP request (make the call the request printed, with exactly those args; a capture from another or an older request is ignored)"
      [ "${#written[@]}" = 0 ] || rm -f "${written[@]}"; return 1
    fi
    written+=("$out/$file")
    case "$role" in issue|parent) jq -c '.response.issues.nodes[0]' "$best" > "$out/$file" 2>/dev/null ;; *) jq -c '.response' "$best" > "$out/$file" 2>/dev/null ;; esac ||
      { MCP_WHY="could not read the $role capture of $key"; rm -f "${written[@]}"; return 1; }
  done
  rm -f "$dir"/cap-*.json
}

# Drop this session's request of <KEY> (and any capture still there): nothing more is expected of
# it. Another session's request of the same ticket is left alone; the empty .mcp goes too. An
# rmdir that races another session's mkdir -p is harmless: mcp_request_open tries again.
asdlc_mcp_close() {  # <KEY>
  local dir
  mcp_ticket_slot "$1" || return 0
  dir="$MCP_DIR"
  [ -L plans ] || [ -L "plans/$1" ] || [ -L "plans/$1/.mcp" ] || [ -L "$dir" ] && return 0
  rm -f "$dir"/request.json "$dir"/cap-*.json; rmdir "$dir" "plans/$1/.mcp" 2>/dev/null || true
}
