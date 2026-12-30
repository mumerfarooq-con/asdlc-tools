#!/usr/bin/env bash
# Atlassian MCP capture hook (PostToolUse) and comment guard (PreToolUse), for the Jira leg.
#
#   mcp-capture.sh          PostToolUse: while jira-context.sh has a request open
#                           (plans/<KEY>/.mcp/<session>/request.json) or jira-mine.sh has a search open
#                           (plans/.mcp/search/<session>/request.json), store the Atlassian response
#                           next to that request and replace what the model sees with a receipt that
#                           carries no ticket text (updatedMCPToolOutput).
#   mcp-capture.sh guard    PreToolUse on addCommentToJiraIssue / editJiraIssue: while a request is
#                           open for the ticket, block a comment edit, any issue edit, and a comment
#                           that does not start with the pipeline marker; and while any session has
#                           any ticket or search request open, block a call whose issueIdOrKey is
#                           missing or not a canonical key (a numeric id, a lower-case key), since it
#                           matches no request (each block: exit 2 and a reason on stderr).
#   mcp-capture.sh bb       PostToolUse on any MCP tool: while bb-open-pr.sh / bb-pr-comment.sh
#                           --mcp-args has a request open (plans/.mcp/bb/<slot>@<session>/request.json:
#                           pr-<id> per PR, open-<branch slug> per PR being opened), store the PR id
#                           and URL of the Bitbucket answer. The tool name comes from the request (which got
#                           it from the profile), never from a list in this script.
#
# The request schema, the envelope and the receipts: jira/README.md, "Capture protocol".
#
# Every request is checked on its own, with the same rules (server, cloudId, nonce, the printed
# args), and a call is stored in EVERY open request it matches, each under its own nonce: two
# sessions' identical searches both get it, and so do two sessions' sibling tickets that name the
# same parent. Opening a request never touches another request's directory.
#
# Sessions. Every slot is named by the session that opened it (the last path part; for bb, the part
# after the @). This session is the payload's session_id (CLAUDE_CODE_SESSION_ID's value; the
# environment's when the payload has none), and pid-<CLAUDE_PID>, the name a script gives its slot
# when it has no session id. A call that matches no request is withheld only while THIS session has
# a request of that kind open (or expired, naming the call's ticket): another session's open request
# never withholds this session's unrelated read. The comment guard still counts every session's
# request: it protects the ticket, not the session. Slots of older layouts (plans/<KEY>/.mcp/request.json,
# a bb slot without @<session>) are not read; run-state.sh lock sweeps them when they expire.
#
# With no request open it is a no-op: a few glob tests, no output, no writes, exit 0. It makes no
# network calls, parses no config (the request file carries what it needs), writes only inside the
# request directories (plans/<KEY>/.mcp/<session>/, plans/.mcp/search/<session>/, plans/.mcp/bb/<slot>@<session>/), never
# prints ticket text, and always exits 0 (the guard alone may exit 2).
# Exit codes: 0 always for the capture and bb modes; guard: 0 the call goes through (also with jq
# missing: it fails open), 2 the call is blocked.
# Needs jq. If a request is open and anything goes wrong, the model still gets a receipt, never
# the raw response.
set -euo pipefail
MODE="${1:-capture}"
MAXB="${ASDLC_MCP_MAX_BYTES:-4194304}"

cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
SEARCH_OPEN=0      # any session's search request: plans/.mcp/search/<session>/request.json
if compgen -G 'plans/.mcp/search/*/request.json' >/dev/null; then SEARCH_OPEN=1; fi
if [ "$MODE" = bb ]; then compgen -G 'plans/.mcp/bb/*/request.json' >/dev/null || exit 0; fi    # bb mode: its own requests only
compgen -G 'plans/*/.mcp/*/request.json' >/dev/null || [ "$SEARCH_OPEN" = 1 ] || [ "$MODE" = bb ] || exit 0     # the fast path: nothing open

ENGAGED=0; EMITTED=0
finish() {
  local rc=$?
  if [ "$MODE" = guard ]; then [ "$rc" != 2 ] || exit 2; exit 0; fi
  if [ "$ENGAGED" = 1 ] && [ "$EMITTED" = 0 ]; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","updatedMCPToolOutput":"asdlc could not capture the Atlassian response and withheld it. Nothing was stored. Open a new request with jira-context.sh mcp-request to retry."}}'
  fi
  exit 0
}
trap finish EXIT
# Without jq nothing can be checked or stored. A request is open, so the response is withheld
# (the EXIT trap prints the fixed receipt); the guard has nothing to go on and lets the call through.
if ! command -v jq >/dev/null 2>&1; then [ "$MODE" = bb ] || ENGAGED=1; exit 0; fi   # bb mode sees every MCP call: it never withholds one it cannot check

why() { [ -n "$WHY" ] || WHY="$1"; }   # <reason>: keep the first reason a request failed for
receipt() {  # <text>: replace the tool output the model sees
  EMITTED=1
  jq -nc --arg r "$1" '{hookSpecificOutput:{hookEventName:"PostToolUse",updatedMCPToolOutput:$r}}' 2>/dev/null ||
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","updatedMCPToolOutput":"asdlc withheld the Atlassian response (receipt could not be built)."}}'
}
reject() {  # <reason>
  receipt "asdlc rejected the Atlassian response for ${KEY:-an invalid key}: $1. Nothing was stored and the response was withheld from this session. Open a new request with jira-context.sh mcp-request to retry."
  exit 0
}
pass() { ENGAGED=0; exit 0; }   # the call is none of this hook's business: the model sees it unchanged

NOW="$(date +%s)"
IN="$(cat)"

# Only values that pass a strict shape test leave this step, so nothing below can be steered by them.
BBFLAG=false; [ "$MODE" != bb ] || BBFLAG=true
# The key test below is a literal copy of ASDLC_KEY_RE (the key-lib script): this hook sources no library.
{ IFS= read -r TN; IFS= read -r SID; IFS= read -r KEY; } < <(printf '%s' "$IN" | jq -r --argjson bb "$BBFLAG" '
  (.tool_name // "" | tostring | if test(if $bb then "\\Amcp__[A-Za-z0-9_-]+__[A-Za-z][A-Za-z0-9_-]*\\z" else "\\Amcp__[A-Za-z0-9_-]+__[A-Za-z]+\\z" end) then . else "" end),
  (.session_id // "" | tostring | gsub("[^A-Za-z0-9_-]"; "") | .[0:80]),
  (.tool_input.issueIdOrKey // "" | tostring | if test("\\A[A-Z][A-Z0-9_]*-[0-9]+\\z") then . else "" end)' 2>/dev/null) || true
TN="${TN:-}"; SID="${SID:-}"; KEY="${KEY:-}"
[ -n "$TN" ] || exit 0
# This session's slot names (see Sessions above): the payload's id, else the environment's.
if [ -z "$SID" ] && [[ ${CLAUDE_CODE_SESSION_ID:-} =~ ^[A-Za-z0-9_-]{1,80}$ ]]; then SID="$CLAUDE_CODE_SESSION_ID"; fi
SIDPID=""; if [[ ${CLAUDE_PID:-} =~ ^[0-9]{1,10}$ ]] && [ "pid-$CLAUDE_PID" != "$SID" ]; then SIDPID="pid-$CLAUDE_PID"; fi
mine() { [ -n "$1" ] && { [ "$1" = "$SID" ] || [ "$1" = "$SIDPID" ]; }; }   # <slot owner>: this session's?
TOOL="${TN##*__}"; SERVER="${TN#mcp__}"; SERVER="${SERVER%__*}"

# One response body, whichever of the three shapes the tool_response has.
NORMJQ='def norm: if type == "string" then fromjson
      elif type == "array" then (map(select(type == "object" and .type == "text") | .text) | join("") | fromjson)
      elif type == "object" and (.content | type) == "array" and (has("issues") | not) then (.content | norm)
      else . end;'
# One capture, for the search block and the bb block (the ticket block below has its own checks but
# stores with capture_put too). capture_prepare normalizes the response into a private temp directory
# under <dir> (CT, removed on exit), checks it and strips it into $CT/stripped.json. capture_put then
# stores {nonce, tool_name, session_id, captured_epoch, role, response} as <dir>/cap-*.json, once for
# each request the call matched. A failure calls <reject-fn> "<reason>", which exits.
capture_prepare() {  # <dir> <reject-fn> <strip-jq> <check-jq> <check-reason> [jq args for strip-jq...]
  local dir="$1" rj="$2" strip="$3" chk="$4" chkwhy="$5"
  shift 5
  CT="$(mktemp -d "$dir/.cap.XXXXXX")" || "$rj" "could not write inside the request directory"
  trap 'rm -rf "$CT"; finish' EXIT
  printf '%s' "$IN" | jq -c "$NORMJQ"'.tool_response | norm' > "$CT/resp.json" 2>/dev/null || "$rj" "the response is not valid JSON"
  jq -e '(type == "object") and ((.error // false) | not)' "$CT/resp.json" >/dev/null 2>&1 || "$rj" "the tool reported an error"
  jq -c "$@" "$strip" "$CT/resp.json" > "$CT/stripped.json" 2>/dev/null || "$rj" "the response could not be read"
  if [ -n "$chk" ]; then jq -e "$chk" "$CT/stripped.json" >/dev/null 2>&1 || "$rj" "$chkwhy"; fi
}
capture_put() {  # <dir> <role> <nonce> <reject-fn>: $CT/stripped.json as one capture of the request in <dir>
  local dir="$1" role="$2" nonce="$3" rj="$4"
  jq -n --arg nonce "$nonce" --arg tn "$TN" --arg sid "$SID" --argjson at "$NOW" --arg role "$role" --slurpfile r "$CT/stripped.json" \
        '{nonce: $nonce, tool_name: $tn, session_id: $sid, captured_epoch: $at, role: $role, response: $r[0]}' > "$CT/cap.json" 2>/dev/null \
    || "$rj" "the capture could not be written"
  mv "$CT/cap.json" "$dir/cap-$NOW-$RANDOM$RANDOM.json" || "$rj" "the capture could not be written"
}

# ---- a Bitbucket call (bb-open-pr.sh / bb-pr-comment.sh --mcp-args): plans/.mcp/bb/<slot>@<session>/request.json ----
# Each request names the one tool, its exact arguments and where the id and URL sit in the answer
# (all from the profile). Only the id and URL are stored, in every request the call matches; the
# model gets a receipt. A call that matches none is withheld only when this session has a request
# for that tool: two sessions commenting on one PR each keep their own request.
if [ "$MODE" = bb ]; then
  KEY="the Bitbucket call"
  bb_reject() {  # <reason>
    EMITTED=1
    jq -nc --arg r "asdlc rejected the Bitbucket response: $1. Nothing was stored and the response was withheld from this session. Open a new request with --mcp-args to retry." \
      '{hookSpecificOutput:{hookEventName:"PostToolUse",updatedMCPToolOutput:$r}}' 2>/dev/null ||
      printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","updatedMCPToolOutput":"asdlc withheld the Bitbucket response."}}'
    exit 0
  }
  if [ -L plans ] || [ -L plans/.mcp ] || [ -L plans/.mcp/bb ]; then ENGAGED=1; bb_reject "a request location is a symbolic link"; fi
  BDIRS=(); BNONCES=(); NB=0; BMINE=0; BMLIVE=0; BIDP=""; BURLP=""
  for f in plans/.mcp/bb/*/request.json; do
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then continue; fi
    if [ -L "${f%/request.json}" ] || [ -L "$f" ]; then ENGAGED=1; bb_reject "a request location is a symbolic link"; fi
    bslot="${f%/request.json}"; bslot="${bslot##*/}"
    case "$bslot" in *@*) ;; *) continue ;; esac      # a slot of an older layout (no @<session>): not read
    bown=0; if mine "${bslot##*@}"; then bown=1; fi
    bline="$(jq -r '[.v, .kind, .server, .tool, .nonce, .created_epoch, .expires_epoch, .id_path, .url_path] | map(tostring) | join(" ")' "$f" 2>/dev/null)" || bline=""
    read -r bv bkind bsrv btool bnonce bcreated bexp bidp burlp <<<"$bline" || true
    # An unreadable request can't say whether this call was its own: it is skipped, so it never
    # withholds another tool's answer.
    { [ "${bv:-}" = 1 ] && [ "${bkind:-}" = bb ] && [[ ${bexp:-} =~ ^[0-9]+$ ]] && [[ ${bcreated:-} =~ ^[0-9]+$ ]] \
        && [[ ${bnonce:-} =~ ^[0-9a-f]{8,64}$ ]] && [[ ${bsrv:-} =~ ^[A-Za-z0-9_-]+$ ]] && [[ ${btool:-} =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]] \
        && [[ ${bidp:-} =~ ^[A-Za-z0-9_.]+$ ]] && [[ ${burlp:-} =~ ^[A-Za-z0-9_.]+$ ]]; } || continue
    # Another tool than the one the request names is none of its business (the hook sees every MCP call).
    [ "$TN" = "mcp__${bsrv}__${btool}" ] || continue
    [ "$bown" = 0 ] || BMINE=1
    [ "$bexp" -gt "$NOW" ] || continue
    [ "$bown" = 0 ] || BMLIVE=1
    printf '%s' "$IN" | jq -e --slurpfile r "$f" '.tool_input == $r[0].args' >/dev/null 2>&1 || continue
    # The id and URL paths come from the profile, so requests for one tool share them; one that differs is not matched.
    if [ "$NB" = 0 ]; then BIDP="$bidp"; BURLP="$burlp"; elif [ "$bidp $burlp" != "$BIDP $BURLP" ]; then continue; fi
    BDIRS+=("${f%/request.json}"); BNONCES+=("$bnonce"); NB=$((NB + 1))
  done
  # Stored when it matches any session's request; withheld unmatched only for this session's own.
  [ "$NB" -gt 0 ] || [ "$BMINE" = 1 ] || exit 0
  ENGAGED=1
  [ "$NB" -gt 0 ] || [ "$BMLIVE" = 1 ] || bb_reject "the request has expired"
  if [ "${#IN}" -gt "$MAXB" ]; then bb_reject "the response is larger than the capture limit"; fi
  [ "$NB" -gt 0 ] || bb_reject "the call's arguments differ from what the request asked for"
  capture_prepare "${BDIRS[0]}" bb_reject '
      (getpath($ip | split(".")) | if type == "string" or type == "number" then tostring else null end) as $i
      | (getpath($up | split(".")) | if type == "string" then . else null end) as $u
      | {id: (if $i != null and ($i | test("\\A[1-9][0-9]{0,17}\\z")) then $i else null end),
         url: (if $u != null and ($u | test("\\Ahttps://[^[:space:]]+\\z")) then $u else "" end)}' \
    '.id != null' "the response holds no PR or comment id at the profile's path" --arg ip "$BIDP" --arg up "$BURLP"
  i=0
  while [ "$i" -lt "$NB" ]; do capture_put "${BDIRS[$i]}" bb "${BNONCES[$i]}" bb_reject; i=$((i + 1)); done
  EMITTED=1
  jq -nc --arg r "asdlc captured the Bitbucket response (id $(jq -r .id "$CT/stripped.json")). Next: run the same script with --from-mcp." \
    '{hookSpecificOutput:{hookEventName:"PostToolUse",updatedMCPToolOutput:$r}}'
  exit 0
fi
case "$TOOL" in
  getJiraIssue|getTransitionsForJiraIssue|transitionJiraIssue|addCommentToJiraIssue) ;;
  editJiraIssue) [ "$MODE" = guard ] || exit 0 ;;
  searchJiraIssuesUsingJql) [ "$MODE" != guard ] || exit 0 ;;
  *) exit 0 ;;
esac


# ---- a search (jira-mine.sh --mcp-args): plans/.mcp/search/<session>/request.json --------------
# Same discipline as a ticket read: a request must be open, unexpired, for this server and for
# exactly the jql, fields and maxResults it printed. The response is stored in every session's
# request it matches (two sessions may run the same search), and the model gets a receipt with
# counts only. The calling session's own request is checked first, so a rejection gives its reason.
# A search that matches no request is withheld only while this session has a search request; with
# only other sessions' requests open it passes unchanged.
if [ "$TOOL" = searchJiraIssuesUsingJql ]; then
  [ "$SEARCH_OPEN" = 1 ] || exit 0
  ENGAGED=1; KEY="the search"
  SD=plans/.mcp/search
  if [ -L plans ] || [ -L plans/.mcp ] || [ -L "$SD" ]; then reject "a request location is a symbolic link"; fi
  OWN=0; SREQS=()
  for o in "$SID" "$SIDPID"; do
    if [ -n "$o" ] && { [ -e "$SD/$o/request.json" ] || [ -L "$SD/$o/request.json" ]; }; then SREQS+=("$SD/$o/request.json"); OWN=$((OWN + 1)); fi
  done
  for f in "$SD"/*/request.json; do
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then continue; fi
    o="${f%/request.json}"; o="${o##*/}"
    if mine "$o"; then continue; fi
    SREQS+=("$f")
  done
  WHY=""; OWNWHY=""; SOK=(); SNONCE=(); NS=0; i=0
  for f in ${SREQS[@]+"${SREQS[@]}"}; do
    i=$((i + 1))
    if [ -L "${f%/request.json}" ] || [ -L "$f" ]; then reject "a request location is a symbolic link"; fi
    sline="$(jq -r '[.v, .kind, .server, .nonce, .created_epoch, .expires_epoch] | map(tostring) | join(" ")' "$f" 2>/dev/null)" || sline=""
    read -r sv skind ssrv snonce screated sexp <<<"$sline" || true
    if ! { [ "${sv:-}" = 1 ] && [ "${skind:-}" = search ] && [[ ${sexp:-} =~ ^[0-9]+$ ]] && [[ ${screated:-} =~ ^[0-9]+$ ]] \
        && [[ ${snonce:-} =~ ^[0-9a-f]{8,64}$ ]]; }; then why "unreadable request"
    elif [ "$sexp" -le "$NOW" ]; then why "the request has expired"
    elif [ "$SERVER" != "${ssrv:-}" ]; then why "the tool belongs to another MCP server than the request names"
    else SOK+=("$f"); SNONCE+=("$snonce"); NS=$((NS + 1)); continue; fi
    if [ "$i" -le "$OWN" ] && [ -z "$OWNWHY" ]; then OWNWHY="$WHY"; fi
  done
  if [ "$NS" = 0 ]; then
    [ "$OWN" -gt 0 ] || pass          # only other sessions' requests, none usable: not this session's call
    reject "${OWNWHY:-unreadable request}"
  fi
  SM=(); SMN=(); NM=0; i=0
  while [ "$i" -lt "$NS" ]; do
    if printf '%s' "$IN" | jq -e --slurpfile r "${SOK[$i]}" '
        ($r[0]) as $w | (.tool_input.cloudId == $w.cloud_id) and (.tool_input.jql == $w.jql) and (.tool_input.maxResults == $w.maxResults)
        and (.tool_input.fields | type) == "array" and ((.tool_input.fields | sort) == ($w.fields | sort))' >/dev/null 2>&1; then
      SM+=("${SOK[$i]%/request.json}"); SMN+=("${SNONCE[$i]}"); NM=$((NM + 1))
    fi
    i=$((i + 1))
  done
  if [ "$NM" = 0 ]; then
    [ "$OWN" -gt 0 ] || pass                 # it matches no request, and this session has none open
    [ -z "$OWNWHY" ] || reject "$OWNWHY"     # the caller's own request failed first: its reason
    reject "the call's jql, fields or maxResults differ from what the request asked for, or its cloudId does (use the printed args)"
  fi
  if [ "${#IN}" -gt "$MAXB" ]; then reject "the response is larger than the capture limit"; fi
  capture_prepare "${SM[0]}" reject 'del(.context)' '(.issues.nodes | type) == "array"' "the response is not a search result"
  i=0
  while [ "$i" -lt "$NM" ]; do capture_put "${SM[$i]}" search "${SMN[$i]}" reject; i=$((i + 1)); done
  SSTATS="$(jq -r '"\(.issues.nodes | length) tickets, more pages: \(if .issues.pageInfo.hasNextPage == true then "yes" else "no" end)"' "$CT/stripped.json" 2>/dev/null)" || SSTATS="counts unavailable"
  receipt "asdlc captured the search ($SSTATS). Next: run jira-mine.sh --from-mcp with the same selection."
  exit 0
fi

# Find the open requests for KEY, in every session's slot plans/<KEY>/.mcp/<session>/: the request of
# KEY itself (role issue) and every request whose allow_keys name KEY as the parent its issue capture
# named (role parent). Two sessions may each have one for KEY, and sibling tickets planned by two
# sessions can share a parent, so there may be several. Issue requests come first, and within each
# role this session's own first, so the first match speaks for this session.
# ANY: some session has a ticket request open (the guard's test). MYANY and MYEXP: this session has
# one open, or an expired one naming KEY (the capture's test for withholding a call nothing matches).
IM=(); IO=(); PM=(); PO=(); NR=0; ANY=0; MYANY=0; MYEXP=0; UNSAFE=0
[ ! -L plans ] || UNSAFE=1      # a symlinked plans directory is never followed
for f in plans/*/.mcp/*/request.json; do
  [ "$UNSAFE" = 0 ] || break
  [ -e "$f" ] || [ -L "$f" ] || continue
  d="${f%/request.json}"
  if [ -L "$f" ] || [ -L "$d" ] || [ -L "${d%/*}" ] || [ -L "${d%/*/*}" ]; then UNSAFE=1; continue; fi
  own=0; if mine "${d##*/}"; then own=1; fi
  line="$(jq -r --arg k "$KEY" '[(.expires_epoch | tostring),
      (if $k != "" and .key == $k then "issue" elif $k != "" and ((.allow_keys // []) | index($k)) != null then "parent" else "none" end)] | join(" ")' "$f" 2>/dev/null)" || { ANY=1; [ "$own" = 0 ] || MYANY=1; continue; }
  exp="${line% *}"; r="${line#* }"
  [[ $exp =~ ^[0-9]+$ ]] || { ANY=1; [ "$own" = 0 ] || MYANY=1; continue; }
  if [ "$exp" -le "$NOW" ]; then
    if [ "$r" != none ] && [ "$own" = 1 ]; then MYEXP=1; fi
    continue
  fi
  ANY=1; [ "$own" = 0 ] || MYANY=1
  case "$r$own" in
    issue1) IM+=("$f") ;; issue0) IO+=("$f") ;; parent1) PM+=("$f") ;; parent0) PO+=("$f") ;; *) continue ;;
  esac
  NR=$((NR + 1))
done
REQS=(); ROLES=()
for f in ${IM[@]+"${IM[@]}"} ${IO[@]+"${IO[@]}"}; do REQS+=("$f"); ROLES+=(issue); done
for f in ${PM[@]+"${PM[@]}"} ${PO[@]+"${PO[@]}"}; do REQS+=("$f"); ROLES+=(parent); done
REQ=""; ROLE=""
if [ "$NR" -gt 0 ]; then REQ="${REQS[0]}"; ROLE="${ROLES[0]}"; fi
WITHHOLD=0; if [ "$MYANY" = 1 ] || [ "$MYEXP" = 1 ]; then WITHHOLD=1; fi

# ---- the guard ---------------------------------------------------------------------------
if [ "$MODE" = guard ]; then
  case "$TOOL" in addCommentToJiraIssue|editJiraIssue) ;; *) exit 0 ;; esac
  if [ -z "$KEY" ]; then
    # A key that is not canonical (a numeric id, a lower-case key) matches no request, so it must
    # not be a way round the guard while any request is open.
    if [ "$ANY" = 0 ] && [ "$SEARCH_OPEN" = 1 ]; then
      for f in plans/.mcp/search/*/request.json; do      # any session's search counts
        if [ -L "$f" ] || [ -L "${f%/request.json}" ] || [ ! -f "$f" ]; then continue; fi
        sx="$(jq -r '.expires_epoch // 0 | tostring' "$f" 2>/dev/null)" || sx=0
        if [[ $sx =~ ^[0-9]+$ ]] && [ "$sx" -gt "$NOW" ]; then ANY=1; break; fi
      done
    fi
    if [ "$ANY" = 1 ]; then
      echo "asdlc: a pipeline request is open and this call's issueIdOrKey is not a canonical issue key (like ABC-123); comment and issue edits are blocked until it closes. Not posted." >&2; exit 2
    fi
    exit 0
  fi
  [ -n "$REQ" ] || exit 0
  if [ "$TOOL" = editJiraIssue ]; then
    echo "asdlc: $KEY has an open pipeline request; editing the issue is blocked. Pipeline comments are new comments only." >&2; exit 2
  fi
  marker="$(jq -r '.marker // ""' "$REQ" 2>/dev/null)" || marker=""
  if printf '%s' "$IN" | jq -e '.tool_input | has("commentId") or has("comment_id")' >/dev/null 2>&1; then
    echo "asdlc: $KEY has an open pipeline request; editing an existing comment is blocked. Post a new comment." >&2; exit 2
  fi
  if ! printf '%s' "$IN" | jq -e --arg m "$marker" '
        def unesc: split("\\[") | join("[") | split("\\]") | join("]");
        (.tool_input.commentBody // .tool_input.body // null) as $b
        | (if ($b | type) == "string" then ($b | try fromjson catch null) else $b end) as $p
        | (if ($p | type) == "object" then ([$p | .. | objects | select(has("text")) | .text | strings] | .[0] // "")
           elif ($b | type) == "string" then $b else "" end) as $t
        | ($m | length) > 0 and ($t | sub("^\\s+"; "") | unesc | startswith($m))' >/dev/null 2>&1; then
    echo "asdlc: a comment on $KEY must start with the pipeline marker; this one does not (or its first text could not be read). Not posted." >&2; exit 2
  fi
  exit 0
fi

# ---- the capture -------------------------------------------------------------------------
if [ "$UNSAFE" = 1 ] && [ "$TOOL" = getJiraIssue ]; then ENGAGED=1; reject "a request location is a symbolic link"; fi
if [ -z "$REQ" ]; then
  # No request covers KEY: withheld only while this session has a ticket request of its own.
  [ "$TOOL" = getJiraIssue ] && [ "$WITHHOLD" = 1 ] || exit 0
  ENGAGED=1
  if [ -z "$KEY" ]; then reject "the call named no valid Jira key"
  elif [ "$MYEXP" = 1 ] && [ "$MYANY" = 0 ]; then reject "the request has expired"
  else reject "no open request covers this ticket (a parent is only accepted after its child was captured)"; fi
fi

ENGAGED=1
# Each request that names KEY is checked on its own. First what it is: readable, this server, a call
# it asked for, a kind it knows. A write tool that no request asked for is not ours.
WHY=""; P1=(); P1R=(); N1=0; i=0
while [ "$i" -lt "$NR" ]; do
  f="${REQS[$i]}"; role="${ROLES[$i]}"; i=$((i + 1))
  if [ "$(jq -r '.v' "$f" 2>/dev/null)" != 1 ]; then why "unreadable request"; continue; fi
  if [ "$SERVER" != "$(jq -r '.server' "$f" 2>/dev/null)" ]; then why "the tool belongs to another MCP server than the request names"; continue; fi
  call="getJiraIssue"; [ "$role" != parent ] || call="parent"
  [ "$TOOL" = getJiraIssue ] || call="$TOOL"
  if [ "$(jq -r --arg c "$call" '.calls | has($c)' "$f" 2>/dev/null)" != true ]; then
    [ "$TOOL" != getJiraIssue ] || why "this request does not cover a ticket read"
    continue      # a write tool this request did not ask for: not this request's
  fi
  if ! [[ $(jq -r '.kind' "$f" 2>/dev/null) =~ ^(fetch|check|transition|comment)$ ]]; then why "unreadable request"; continue; fi
  P1+=("$f"); P1R+=("$role"); N1=$((N1 + 1))
done
if [ "$N1" = 0 ]; then
  [ -n "$WHY" ] || pass                       # a write tool no request asked for: not ours
  [ "$WITHHOLD" = 1 ] || pass                 # only other sessions' requests name KEY
  reject "$WHY"
fi

# Then the call against each: every stored capture must come from the site the script printed (the
# connector can reach several), and a read must use the printed fields. The capture goes to every
# request that passes; a rejection gives the first failing request's reason.
WHY=""; MREQ=(); MROLE=(); NM=0; i=0
while [ "$i" -lt "$N1" ]; do
  f="${P1[$i]}"; role="${P1R[$i]}"; i=$((i + 1))
  if ! printf '%s' "$IN" | jq -e --slurpfile r "$f" '(.tool_input.cloudId | type) == "string" and .tool_input.cloudId == $r[0].cloud_id' >/dev/null 2>&1; then
    why "the call's cloudId differs from the one the request printed (use the printed args)"; continue
  fi
  if [ "$TOOL" = getJiraIssue ]; then
    call="getJiraIssue"; [ "$role" != parent ] || call="parent"
    want="$(jq -c --arg c "$call" '.calls[$c]' "$f" 2>/dev/null)" || { why "unreadable request"; continue; }
    if ! printf '%s' "$IN" | jq -e --argjson w "$want" '
        (.tool_input.fields | type) == "array" and ((.tool_input.fields | sort) == ($w.fields | sort))
        and (.tool_input.responseContentFormat == $w.format) and (.tool_input.updateHistory == false)' >/dev/null 2>&1; then
      why "the call's fields or format differ from what the request asked for, or updateHistory is not false (use the printed args)"; continue
    fi
  fi
  MREQ+=("$f"); MROLE+=("$role"); NM=$((NM + 1))
done
if [ "$NM" = 0 ]; then
  [ "$WITHHOLD" = 1 ] || pass                 # it matches no request, and this session has none open
  reject "$WHY"
fi
if [ "${#IN}" -gt "$MAXB" ]; then reject "the response is larger than the capture limit"; fi
# The first match (the ticket's own request when it matched, this session's first) speaks for the receipt.
REQ="${MREQ[0]}"; ROLE="${MROLE[0]}"; RD="${REQ%/request.json}"
rq() { jq -r "$1" "$REQ" 2>/dev/null; }
PURPOSE="$(rq '.kind')"

CT="$(mktemp -d "$RD/.cap.XXXXXX")" || reject "could not write inside the request directory"
trap 'rm -rf "$CT"; finish' EXIT
printf '%s' "$IN" | jq -c '
    '"$NORMJQ"'.tool_response | norm' > "$CT/resp.json" 2>/dev/null || { [ "$TOOL" = transitionJiraIssue ] && echo '{}' > "$CT/resp.json"; } || reject "the response is not valid JSON"
# A transition that worked may answer with nothing at all: that is a response of {}.
if [ "$TOOL" = transitionJiraIssue ] && ! jq -e 'type == "object" or type == "array"' "$CT/resp.json" >/dev/null 2>&1; then echo '{}' > "$CT/resp.json"; fi
[ "$(jq -r 'if type == "object" or type == "array" then "ok" else "no" end' "$CT/resp.json" 2>/dev/null)" = ok ] || reject "the response is not valid JSON"
case "$TOOL" in
  getTransitionsForJiraIssue)
    jq -e '(type == "object") and ((.error // false) | not) and ((.transitions | type) == "array")' "$CT/resp.json" >/dev/null 2>&1 \
      || reject "the response is not a list of transitions (or the tool reported an error)" ;;
  transitionJiraIssue|addCommentToJiraIssue)
    jq -e '((type == "object") | not) or ((.error // false) | not)' "$CT/resp.json" >/dev/null 2>&1 || reject "the tool reported an error" ;;
esac

if [ "$TOOL" = getJiraIssue ]; then
  jq -e '(type == "object") and ((.error // false) | not)' "$CT/resp.json" >/dev/null 2>&1 || reject "the tool reported an error"
  jq -e '((.issues.nodes // []) | length) == 1' "$CT/resp.json" >/dev/null 2>&1 || reject "the response does not hold exactly one issue"
  jq -e --arg k "$KEY" '.issues.nodes[0].key == $k and (.issues.nodes[0].fields | type) == "object"' "$CT/resp.json" >/dev/null 2>&1 \
    || reject "the response is for a different ticket than the one asked for (moved or renamed?)"
fi

if [ "$TOOL" = addCommentToJiraIssue ]; then
  # Only the new comment's id is kept (M4's "no second comment" needs it); the body and the rest are dropped.
  jq -c '(if type == "object" then (.id // .comment.id // null) else null end) as $i
         | {id: (if ($i | type) == "string" or ($i | type) == "number" then ($i | tostring) else null end)}
         | .id |= (if . != null and test("\\A[0-9]{1,20}\\z") then . else null end)' "$CT/resp.json" > "$CT/stripped.json" 2>/dev/null || reject "the response could not be stripped"
elif [ "$TOOL" = transitionJiraIssue ]; then
  echo '{}' > "$CT/stripped.json"     # nothing of a transition's answer is needed
else
  jq -c 'if type == "object" then del(.context) else . end' "$CT/resp.json" > "$CT/stripped.json" 2>/dev/null || reject "the response could not be stripped"
fi
# One capture per matching request, each with that request's nonce and role.
i=0
while [ "$i" -lt "$NM" ]; do
  ro="${MROLE[$i]}"; [ "$TOOL" = getJiraIssue ] || ro="$TOOL"
  capture_put "${MREQ[$i]%/request.json}" "$ro" "$(jq -r '.nonce' "${MREQ[$i]}" 2>/dev/null)" reject
  i=$((i + 1))
done
RKEY="$(rq '.key')"; CLOUD="$(rq '.cloud_id')"

# Only a read of the ticket itself says anything about a parent; a parent read is the end of the chain.
if [ "$TOOL" = addCommentToJiraIssue ]; then
  CID="$(jq -r '.id // "unknown"' "$CT/stripped.json" 2>/dev/null)" || CID="unknown"
  receipt "asdlc captured the addCommentToJiraIssue response for $KEY ($PURPOSE): comment id $CID. Next: run jira-notify.sh --from-mcp $KEY"
  exit 0
fi
if [ "$TOOL" != getJiraIssue ]; then
  if [ "$PURPOSE" = transition ] && [ "$TOOL" = transitionJiraIssue ]; then
    receipt "asdlc captured the $TOOL response for $KEY ($PURPOSE). Next: the move is made, never repeat it; run jira-transition.sh --verify-args $KEY, make the call it prints, then jira-transition.sh --verify-from-mcp $KEY <target>"
  elif [ "$PURPOSE" = transition ]; then
    receipt "asdlc captured the $TOOL response for $KEY ($PURPOSE). Next: once the status read is captured too, run jira-transition.sh --from-mcp $KEY <target>"
  else receipt "asdlc captured the $TOOL response for $KEY ($PURPOSE)."; fi
  exit 0
fi

# The key test below is a literal copy of ASDLC_KEY_RE (the key-lib script): this hook sources no library.
PK="$(jq -r '.issues.nodes[0].fields.parent.key // "" | tostring | if test("\\A[A-Z][A-Z0-9_]*-[0-9]+\\z") then . else "" end' "$CT/stripped.json" 2>/dev/null)" || PK=""
NEXT=""
if [ "$ROLE" = parent ] && [ "$NM" = 1 ]; then
  NEXT="run jira-context.sh fetch $RKEY --source mcp"
  receipt "asdlc captured $KEY, the parent of $RKEY ($PURPOSE). Next: $NEXT"
  exit 0
fi
if [ "$ROLE" = parent ]; then
  # Sibling tickets of several open requests share this parent: each request got its own capture.
  # The key test below is a literal copy of ASDLC_KEY_RE (the key-lib script): this hook sources no library.
  KIDS="$(for f in "${MREQ[@]}"; do jq -r '.key // "" | tostring | if test("\\A[A-Z][A-Z0-9_]*-[0-9]+\\z") then . else "?" end' "$f" 2>/dev/null; done | tr '\n' ' ')"
  receipt "asdlc captured $KEY, the parent of each of ${KIDS% } ($NM open requests, one capture each). Next: run jira-context.sh fetch <KEY> --source mcp for the ticket you are fetching"
  exit 0
fi
if [ -n "$PK" ] && [ "$(rq '.calls | has("parent")')" = true ]; then
  # Every fetch request that took this issue now accepts its parent (two sessions may fetch one ticket).
  i=0
  while [ "$i" -lt "$NM" ]; do
    f="${MREQ[$i]}"; i=$((i + 1))
    [ "${MROLE[$((i - 1))]}" = issue ] && [ "$(jq -r '.calls | has("parent")' "$f" 2>/dev/null)" = true ] || continue
    jq --arg p "$PK" '.allow_keys |= ((. // []) as $a | if ($a | index($p)) then $a else $a + [$p] end)' "$f" > "$CT/req.json" 2>/dev/null && mv "$CT/req.json" "$f" || true
  done
  NEXT="call this tool once with exactly these args, then run jira-context.sh fetch $KEY --source mcp: $(jq -nc --arg t "mcp__${SERVER}__getJiraIssue" --arg c "$CLOUD" --arg k "$PK" --argjson f "$(jq -c '.calls.parent.fields' "$REQ")" \
    '{tool: $t, args: {cloudId: $c, issueIdOrKey: $k, fields: $f, responseContentFormat: "markdown", updateHistory: false}}')"
elif [ "$PURPOSE" = check ]; then NEXT="run jira-context.sh check plans/$KEY.plan.md"
elif [ "$PURPOSE" = fetch ]; then NEXT="run jira-context.sh fetch $KEY --source mcp"
elif [ "$PURPOSE" = transition ]; then
  # The first status read and the read-back after the move look the same here: name both, and the rule.
  NEXT="before the transition call (once the transitions read is captured too), run jira-transition.sh --from-mcp $KEY <target>; after it, run jira-transition.sh --verify-from-mcp $KEY <target>; never repeat the transition call"
else NEXT="continue with the $PURPOSE step"; fi
# Counts only: numbers and a validated key, never a word of the ticket.
STATS="$(jq -r --arg pk "$PK" '.issues.nodes[0].fields as $f
    | ((($f.comment.comments // []) | if type == "array" then length else "?" end) | tostring) as $n
    | (($f.comment.total | numbers | tostring) // "?") as $t
    | ((($f.attachment // []) | if type == "array" then length else "?" end) | tostring) as $a
    | "\($n)/\($t) comments, parent \(if $pk == "" then "none" else $pk end), \($a) attachments"' "$CT/stripped.json" 2>/dev/null)" || STATS="counts unavailable"
receipt "asdlc captured $KEY ($PURPOSE): $STATS. Next: $NEXT"
exit 0
