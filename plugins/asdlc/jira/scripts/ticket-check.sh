#!/usr/bin/env bash
# The ticket check (M4b): does the fetched ticket follow the team's template? Read-only in this
# release: it parses plans/<KEY>/raw/ with the section parser (ticket-lib.sh) and prints one line.
# Usage:
#   ticket-check.sh run <KEY>        prints "PLAN pass" or "PLAN warn <n> missing: <names>"
#   ticket-check.sh sections <KEY>   one "<canonical name|other|Preamble> filled|empty" line per section,
#                                    then "missing: <names>|none" (for setup and the eval)
# Warn mode (TICKET_CHECK_MODE=warn, the default): every gap goes to the planner, which turns it into an
# open question (context.md's "Ticket check"). TICKET_CHECK_MODE=strict is checked as warn until 1.20.0
# and says so on stderr ("warn: strict arrives in 1.20.0; checked as warn").
# stdout carries only template vocabulary: the verdict word, canonical section names and counts. Never a
# heading the reporter typed and never section text (D-B5). Nothing is written and nothing is fetched:
# the check reads what jira-context.sh fetch saved, REST or MCP (fetch.json names which).
# Run it from the main checkout; from a plan worktree it works in the main checkout.
# Exit codes: 0 a verdict (or the sections list) was printed; 2 refused, nothing printed on stdout (a bad key,
# no plans/<KEY>/raw/, a symbolic link, an unknown source, malformed saved data, a bad override ticket
# template in .asdlc/ticket-templates/, TICKET_CHECK_MODE not strict or warn, an unknown subcommand,
# or run from a plan worktree whose main checkout cannot be entered); 1 an unexpected failure (a missing
# or bad config, a tool that failed): no verdict line is printed, so the caller must not plan unchecked.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$ASDLC_SHARED_SCRIPTS/fp-sources.sh"            # fp_source_ok (used by raw_source)
. "$(dirname "$0")/context-lib.sh"                 # raw_source, mcp_view
. "$(dirname "$0")/ticket-lib.sh"                  # ticket_parse, ticket_template_for/file/ok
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
usage() { die2 "usage: ticket-check.sh run <KEY> | sections <KEY>"; }

SUB="${1:-}"
case "$SUB" in run|sections) ;; *) usage ;; esac
[ $# -eq 2 ] || usage
KEY="$2"
asdlc_is_key "$KEY" || die2 "'$KEY' is not a ticket key like PROJ-1"
asdlc_init
case "${TICKET_CHECK_MODE:-}" in strict|warn) ;; *) die2 "TICKET_CHECK_MODE must be strict or warn (is '${TICKET_CHECK_MODE:-}')" ;; esac

RAW="plans/$KEY/raw"
asdlc_plain_walk "$RAW" die2
[ -d "$RAW" ] || die2 "no $RAW; run: jira-context.sh fetch $KEY"
SRC="$(raw_source "$RAW")" || die2 "$RAW/fetch.json names an unknown source"
D="$(mktemp -d)"
case "$SRC" in
  mcp) asdlc_plain_walk "$RAW/mcp-issue.json" die2
       mcp_view "$RAW" "$D/view" 2>/dev/null || die2 "$RAW/mcp-issue.json is missing or malformed"
       ISSUE="$D/view/issue.json"; MARKUP=md ;;
  *)   asdlc_plain_walk "$RAW/issue.json" die2
       [ -f "$RAW/issue.json" ] || die2 "no $RAW/issue.json; run: jira-context.sh fetch $KEY"
       ISSUE="$RAW/issue.json"; MARKUP=wiki ;;
esac
jq -e --arg k "$KEY" '.key == $k' "$ISSUE" >/dev/null 2>&1 || die2 "the saved ticket in $RAW is not $KEY"

TYPE="$(jq -r '.fields.issuetype.name // "" | if type == "string" then . else "" end' "$ISSUE")"
KIND="$(ticket_template_for "$TYPE")"
TFILE="$(ticket_template_file "$KIND")" || die2 "cannot find the $KIND ticket template"
ERR="$(ticket_template_ok "$TFILE" "$KIND" 2>&1)" || die2 "ticket templates invalid: $(printf '%s' "$ERR" | tr -d '\000-\037' | cut -c1-200) (fix .asdlc/ticket-templates/; jira-setup check)"
ticket_parse "$ISSUE" "$TFILE" "$D/ticket.json" "$MARKUP" 2>/dev/null || die2 "could not read the sections of the description in $RAW (malformed data)"

# The missing names are canonical template names, one per line; control characters and long names are cut.
MISSING="$(jq -r '.missing[]' "$D/ticket.json" | tr -d '\000-\011\013-\037' | cut -c1-80)"
N=0; [ -z "$MISSING" ] || N="$(printf '%s\n' "$MISSING" | wc -l | tr -d ' ')"
NAMES="$(printf '%s\n' "$MISSING" | awk 'NF { printf "%s%s", (n++ ? "; " : ""), $0 } END { print "" }')"

case "$SUB" in
  run)
    [ "$TICKET_CHECK_MODE" != strict ] || echo "warn: strict arrives in 1.20.0; checked as warn" >&2
    if [ "$N" -eq 0 ]; then echo "PLAN pass"; else echo "PLAN warn $N missing: $NAMES"; fi ;;
  sections)
    jq -r '.sections[] | "\(if .canonical != null then .canonical elif .known then "Preamble" else "other" end) \(if .empty then "empty" else "filled" end)"' "$D/ticket.json" |
      tr -d '\000-\011\013-\037'
    echo "missing: $([ "$N" -eq 0 ] && echo none || echo "$NAMES")" ;;
esac
DONE=1
