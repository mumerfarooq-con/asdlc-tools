#!/usr/bin/env bash
# The ticket check (M4b): does the fetched ticket follow the team's template, and is it blocked? It
# parses plans/<KEY>/raw/ with the section parser (ticket-lib.sh; the state file is ticket-state-lib.sh), prints one verdict line, and for a
# blocked ticket or a stub it keeps the stub and plans/<KEY>/ticket-check.json up to date.
# Usage:
#   ticket-check.sh run <KEY>        one verdict line (below)
#   ticket-check.sh sections <KEY>   one "<canonical name|other|Preamble> filled|empty" line per section,
#                                    then "missing: <names>|none" (for setup and the eval); read-only
#   ticket-check.sh pending          one "<KEY> :todo|:needs-info" line per ticket whose move in Jira is not
#                                    done and whose plan is no longer a stub (nothing yet: strict, which sets a move, arrives in 1.20.0)
#   ticket-check.sh moved <KEY> <:todo|:needs-info>   record that the orchestrator made that move
# Verdict lines of run (the first word is the verdict; the rest is template vocabulary):
#   PLAN pass                        the ticket follows the template; plan it
#   PLAN warn <n> missing: <names>   gaps; plan it, each gap becomes an open question (warn mode)
#   PLAN cleared | PLAN unblocked    a stub was removed (plans/<KEY>/last-stub.md); plan it
#   BLOCKED <KEY>, <KEY>             an unfinished ticket blocks it: a "blocked" stub is kept, do not plan
# Warn mode (TICKET_CHECK_MODE=warn, the default): every gap goes to the planner, which turns it into an
# open question (context.md's "Ticket check"). TICKET_CHECK_MODE=strict is checked as warn (it arrives in 1.20.0)
# and says so on stderr ("warn: strict arrives in 1.20.0; checked as warn"): no needs-info stub, no Jira write.
# The blocker check applies in both modes: a link of a LINK_BLOCKER_TYPES type with an inwardIssue whose
# status category is not done blocks. A link with no category is read once over REST when a Jira login is
# ready, else it blocks ("status of <KEY> unknown"). It runs for every ticket about to be planned.
# A stub (plans/<KEY>.plan.md with a stub: line, written by plan-state.sh stub) is re-checked on every run:
# still blocked -> rewritten only if the blocking keys or the reason changed (the unchanged case looks at the plan's claim first: exit 10, nothing written); no longer blocked -> unstub. A needs-info
# stub is cleared (nothing in the plan or the ticket is left to wait for) and says on stderr that the ticket may still be in STATUS_NEEDS_INFO in Jira.
# plans/<KEY>/ticket-check.json is written (atomically) on every blocked or unblocked run: a still-blocked run
# with the same keys and reason skips the stub rewrite but refreshes the file (checked_at, missing, not_sure).
# stdout carries only template vocabulary: the verdict word, canonical section names, validated Jira keys
# and counts. Never a heading the reporter typed and never section text. Nothing is fetched or written to
# Jira: the check reads what jira-context.sh fetch saved, REST or MCP (fetch.json names which).
# Run it from the main checkout; from a plan worktree it works in the main checkout.
# Exit codes: 0 a verdict (or the sections list, or pending/moved output) was printed; 2 refused, nothing
# printed on stdout (a bad key, no plans/<KEY>/raw/, a symbolic link, an unknown source, malformed saved
# data, a bad override ticket template in .asdlc/ticket-templates/, TICKET_CHECK_MODE not strict or warn,
# an unknown subcommand, a stub that plan-state.sh refused to write, or run from a plan worktree whose main
# checkout cannot be entered); 10 another session holds the key's plan claim (relayed from plan-state.sh
# stub|unstub), nothing written; 1 an unexpected failure (a missing or bad config, a tool that failed):
# no verdict line is printed, so the caller must not plan unchecked.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$ASDLC_SHARED_SCRIPTS/fp-sources.sh"            # fp_source_ok (used by raw_source)
. "$(dirname "$0")/context-lib.sh"                 # raw_source, mcp_view
. "$(dirname "$0")/ticket-lib.sh"                  # ticket_parse, ticket_kind_of, ticket_template_file/validate
. "$(dirname "$0")/ticket-state-lib.sh"            # tc_state_read/write, tc_record_move (plans/<KEY>/ticket-check.json)
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)

D=""; DONE=""
cleanup() {
  local rc=$?
  [ -z "$D" ] || rm -rf "$D"
  # A way out that did not come through a verdict or a refusal (a failed command) is exit 1, never a silent pass.
  if [ -z "$DONE" ] && [ "$rc" != 2 ] && [ "$rc" != 0 ]; then exit 1; fi
  return 0
}
trap cleanup EXIT

die2() { echo "ticket-check: $*" >&2; DONE=1; exit 2; }
usage() { die2 "usage: ticket-check.sh run <KEY> | sections <KEY> | pending | moved <KEY> <:todo|:needs-info>"; }

SUB="${1:-}"; KEY=""; TARGET=""
case "$SUB" in
  run|sections) [ $# -eq 2 ] || usage; KEY="$2" ;;
  pending)      [ $# -eq 1 ] || usage ;;
  moved)        [ $# -eq 3 ] || usage; KEY="$2"; TARGET="$3" ;;
  *)            usage ;;
esac
[ -z "$KEY" ] || asdlc_is_key "$KEY" || die2 "'$KEY' is not a ticket key like PROJ-1"
asdlc_init
PS="$ASDLC_SHARED_SCRIPTS/plan-state.sh"

# plan-state.sh stub|unstub, with its refusal (2) as ours and a claim held by another session (10) relayed.
ps_call() {
  local out rc=0
  out="$("$PS" "$@" 2>&1)" || rc=$?
  case "$rc" in
    0) return 0 ;;
    10) echo "ticket-check: $KEY is claimed by another session; nothing written" >&2; DONE=1; exit 10 ;;
    2) die2 "$(printf '%s' "$out" | tr -d '\000-\037' | cut -c1-200)" ;;
    *) printf '%s\n' "$out" >&2; return "$rc" ;;
  esac
}

case "$SUB" in
  pending)
    for f in plans/*/ticket-check.json; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      k="$(basename "$(dirname "$f")")"; asdlc_is_key "$k" || continue
      want="$(jq -r '.move | if type == "object" and .done == false and (.want == "todo" or .want == "needs-info") then .want else empty end' "$f" 2>/dev/null)" || continue
      [ -n "$want" ] || continue
      # A plan that is still a stub waits for the ticket; only a cleared one has a move to retry.
      [ -z "$("$PS" stub-kind "plans/$k.plan.md" 2>/dev/null || true)" ] || continue
      echo "$k :$want"
    done
    DONE=1; exit 0 ;;
  moved)
    case "$TARGET" in :todo|:needs-info) ;; *) die2 "the target must be :todo or :needs-info" ;; esac
    tc_record_move "$KEY" "${TARGET#:}" || die2 "could not record the move (plans/$KEY/ticket-check.json is not a plain file)"
    DONE=1; exit 0 ;;
esac

# The blocker check. Sets BLOCK_KEYS (one per line, sorted), BLOCK_REASON, and BLOCK_N.
blocker_check() {  # <issue.json>
  local types line t k c tl tmp code unfinished="" unknown="" bad=0
  BLOCK_KEYS=""; BLOCK_REASON=""; BLOCK_N=0
  types="$(asdlc_split_csv "${LINK_BLOCKER_TYPES-Blocks}" | tr '[:upper:]' '[:lower:]')"
  [ -n "$types" ] || return 0
  while IFS="$(printf '\t')" read -r t k c; do
    tl="$(asdlc_trim "$(printf '%s' "$t" | tr '[:upper:]' '[:lower:]')")"
    printf '%s\n' "$types" | grep -qxF -- "$tl" || continue
    c="$(printf '%s' "$c" | tr '[:upper:]' '[:lower:]')"
    [ "$c" != done ] || continue
    if ! asdlc_is_key "$k"; then bad=1; continue; fi
    if [ -z "$c" ] && asdlc_rest_ready; then   # the category is missing: one REST read of the blocker's status
      tmp="$D/blocker.json"; code="$(asdlc_http jira GET "/rest/api/2/issue/$k" "$tmp" --max-time 60 --data-urlencode "fields=status")" || code=000
      if asdlc_http_ok "$code"; then c="$(jq -r '.fields.status.statusCategory.key // "" | if type == "string" then . else "" end' "$tmp" 2>/dev/null | tr '[:upper:]' '[:lower:]')" || c=""; fi
      rm -f "$tmp"
      [ "$c" != done ] || continue
    fi
    if [ -z "$c" ]; then unknown="$unknown$k"$'\n'; else unfinished="$unfinished$k"$'\n'; fi
  done < <(jq -r '(.fields.issuelinks | if type == "array" then . else [] end)[]
                  | select(type == "object" and (.inwardIssue | type) == "object")
                  | [((.type | objects | .name | strings) // ""), ((.inwardIssue.key | strings) // ""),
                     ((.inwardIssue.fields | objects | .status | objects | .statusCategory | objects | .key | strings) // "")] | @tsv' "$1")
  unfinished="$(printf '%s' "$unfinished" | LC_ALL=C sort -u)"; unknown="$(printf '%s' "$unknown" | LC_ALL=C sort -u)"
  BLOCK_KEYS="$(printf '%s\n%s\n' "$unfinished" "$unknown" | awk 'NF' | LC_ALL=C sort -u)"
  if [ -n "$BLOCK_KEYS" ]; then BLOCK_N="$(printf '%s\n' "$BLOCK_KEYS" | wc -l | tr -d ' ')"; fi
  [ -z "$unfinished" ] || BLOCK_REASON="Blocked by unfinished $(printf '%s\n' "$unfinished" | awk '{ printf "%s%s", (n++ ? ", " : ""), $0 }')"
  if [ -n "$unknown" ]; then
    BLOCK_REASON="${BLOCK_REASON:+$BLOCK_REASON; }status of $(printf '%s\n' "$unknown" | awk '{ printf "%s%s", (n++ ? ", " : ""), $0 }') unknown"
  fi
  if [ "$bad" = 1 ]; then
    BLOCK_REASON="${BLOCK_REASON:+$BLOCK_REASON; }a blocking link has no readable key"
    BLOCK_N=$((BLOCK_N + 1))
  fi
  [ "$BLOCK_N" -gt 0 ] || return 0
  BLOCK_REASON="$(printf '%s' "$BLOCK_REASON" | tr -d '\000-\037' | cut -c1-300)"
}

# The ids of the human comments of the fetch, as a JSON array (no bodies): [] when none can be read.
seen_ids() {  # <dir holding comments-*.json>
  comments_all "$1" "$D/c.json" 2>/dev/null || { echo '[]'; return 0; }
  jq -c --arg m "${PIPELINE_COMMENT_MARKER-}" "$JQ_COMMON"'[.[] | select(ispipe | not) | .id | num] | sort' "$D/c.json" 2>/dev/null || echo '[]'
}

case "${TICKET_CHECK_MODE:-}" in strict|warn) ;; *) die2 "TICKET_CHECK_MODE must be strict or warn (is '${TICKET_CHECK_MODE:-}')" ;; esac

RAW="plans/$KEY/raw"
asdlc_plain_walk "$RAW" die2
[ -d "$RAW" ] || die2 "no $RAW; run: jira-context.sh fetch $KEY"
SRC="$(raw_source "$RAW")" || die2 "$RAW/fetch.json names an unknown source"
D="$(mktemp -d)"
case "$SRC" in
  mcp) asdlc_plain_walk "$RAW/mcp-issue.json" die2
       mcp_view "$RAW" "$D/view" 2>/dev/null || die2 "$RAW/mcp-issue.json is missing or malformed"
       ISSUE="$D/view/issue.json"; MARKUP=md; COMDIR="$D/view" ;;
  *)   asdlc_plain_walk "$RAW/issue.json" die2
       [ -f "$RAW/issue.json" ] || die2 "no $RAW/issue.json; run: jira-context.sh fetch $KEY"
       ISSUE="$RAW/issue.json"; MARKUP=wiki; COMDIR="$RAW" ;;
esac
jq -e --arg k "$KEY" '.key == $k' "$ISSUE" >/dev/null 2>&1 || die2 "the saved ticket in $RAW is not $KEY"

KIND="$(ticket_kind_of "$ISSUE")"
TFILE="$(ticket_template_file "$KIND")" || die2 "cannot find the $KIND ticket template"
ERR="$(ticket_template_validate "$TFILE" "$KIND")" || die2 "ticket templates invalid: $ERR (fix .asdlc/ticket-templates/; jira-setup check)"
ticket_parse "$ISSUE" "$TFILE" "$D/ticket.json" "$MARKUP" 2>/dev/null || die2 "could not read the sections of the description in $RAW (malformed data)"

# The missing names are canonical template names, one per line; control characters and long names are cut.
MISSING="$(jq -r '.missing[]' "$D/ticket.json" | tr -d '\000-\011\013-\037' | cut -c1-80)"
N=0; [ -z "$MISSING" ] || N="$(printf '%s\n' "$MISSING" | wc -l | tr -d ' ')"
NAMES="$(printf '%s\n' "$MISSING" | awk 'NF { printf "%s%s", (n++ ? "; " : ""), $0 } END { print "" }')"

case "$SUB" in
  run)
    [ "$TICKET_CHECK_MODE" != strict ] || echo "warn: strict arrives in 1.20.0; checked as warn" >&2
    PLANF="plans/$KEY.plan.md"; STUBKIND=""
    if [ -e "$PLANF" ]; then
      STUBKIND="$("$PS" stub-kind "$PLANF" 2>/dev/null || true)"
      case "$STUBKIND" in needs-info|blocked) ;; *) STUBKIND="" ;; esac
    fi
    blocker_check "$ISSUE"
    MISSING_JSON="$(jq -c '.missing | map(tostring | gsub("[\u0000-\u001f]"; "") | .[0:80])' "$D/ticket.json")"
    NOT_SURE="$(jq -r '.not_sure == true' "$D/ticket.json")"
    if [ "$BLOCK_N" -gt 0 ]; then
      KEYS_JSON="$(printf '%s\n' "$BLOCK_KEYS" | jq -Rc 'select(length > 0)' | jq -sc .)"
      JOINED="$(printf '%s\n' "$BLOCK_KEYS" | awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }')"
      [ -n "$JOINED" ] || JOINED="a blocking link"
      OLD_KEYS="$(tc_state_read "$KEY" | jq -c '.blockers // []' 2>/dev/null || true)"
      # The stub's own reason line (first non-blank line after its heading): "same keys" is not "same stub" when
      # the reason class changed (unfinished <-> status unknown, or the unreadable-link note).
      OLD_REASON=""
      if [ "$STUBKIND" = blocked ]; then OLD_REASON="$(awk 'f && NF {print; exit} /^# .*: stub \(/ {f=1}' "$PLANF")"; fi
      if [ "$STUBKIND" = blocked ] && [ "$OLD_KEYS" = "$KEYS_JSON" ] && [ "$OLD_REASON" = "$BLOCK_REASON" ]; then
        # This branch writes no stub, so plan-state.sh's claim guard does not run: look at the claim here,
        # before the state file is touched (exit 10 under another session's claim, nothing written).
        CLAIMED="$("$PS" claimed "$PLANF" 2>/dev/null || true)"
        case "$CLAIMED" in
          live*|other-host*) echo "ticket-check: $KEY is claimed by another session; nothing written" >&2; DONE=1; exit 10 ;;
        esac
        PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" --argjson b "$KEYS_JSON" \
          '{mode:$mode, template:$t, verdict:"blocked", missing:$miss, not_sure:$ns, blockers:$b}')"
      else
        ps_call stub "$PLANF" blocked "$BLOCK_REASON"
        PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" --argjson b "$KEYS_JSON" --argjson seen "$(seen_ids "$COMDIR")" \
          '{mode:$mode, template:$t, verdict:"blocked", missing:$miss, not_sure:$ns, blockers:$b, seen_comment_ids:$seen}')"
      fi
      tc_state_write "$KEY" "$PATCH" || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"
      echo "BLOCKED $JOINED"
    elif [ -n "$STUBKIND" ]; then
      ps_call unstub "$PLANF"
      if [ "$STUBKIND" = blocked ]; then WORD=unblocked; else WORD=cleared; fi
      PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --arg v "$WORD" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" \
        '{mode:$mode, template:$t, verdict:$v, missing:$miss, not_sure:$ns, blockers:[]}')"
      tc_state_write "$KEY" "$PATCH" || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"
      if [ "$STUBKIND" = needs-info ]; then
        CUR="$(jq -r '.fields.status.name // "" | if type == "string" then . else "" end' "$ISSUE" 2>/dev/null | tr -d '\000-\037' | cut -c1-80)" || CUR=""
        if [ -z "$CUR" ] || [ "$(printf '%s' "$CUR" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "${STATUS_NEEDS_INFO:-}" | tr '[:upper:]' '[:lower:]')" ]; then
          echo "the ticket is still in ${STATUS_NEEDS_INFO:-Needs info} in Jira" >&2
        fi
      fi
      echo "PLAN $WORD"
    elif [ "$N" -eq 0 ]; then echo "PLAN pass"
    else echo "PLAN warn $N missing: $NAMES"; fi ;;
  sections)
    jq -r '.sections[] | "\(if .canonical != null then .canonical elif .known then "Preamble" else "other" end) \(if .empty then "empty" else "filled" end)"' "$D/ticket.json" |
      tr -d '\000-\011\013-\037'
    echo "missing: $([ "$N" -eq 0 ] && echo none || echo "$NAMES")" ;;
esac
DONE=1
