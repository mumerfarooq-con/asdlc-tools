#!/usr/bin/env bash
# The ticket check (M4b): does the fetched ticket follow the team's template, and is it blocked? It
# parses plans/<KEY>/raw/ with the section parser (ticket-lib.sh; the state file is ticket-state-lib.sh), prints one verdict line, and for a
# blocked ticket or a stub it keeps the stub and plans/<KEY>/ticket-check.json up to date.
# Usage:
#   ticket-check.sh run <KEY>        one verdict line (below)
#   ticket-check.sh sections <KEY>   one "<canonical name|other|Preamble> filled|empty" line per section,
#                                    then "missing: <names>|none" (for setup and the eval); read-only
#   ticket-check.sh examples <KEY>   "EXAMPLES <n>": how many examples the ticket lists (ticket_examples_count in
#                                    ticket-lib.sh: the list items of its Examples or Acceptance criteria section,
#                                    1 for a paragraph, 0 for none; a bug has none); a count only, read-only
#   ticket-check.sh pending          one "<KEY> :todo" line per ticket whose move back to STATUS_TODO is not done
#                                    (a cleared or answered ticket whose move failed) and whose plan is still
#                                    before the build: no plan yet, or PENDING, RUNNABLE or STALE per plan-state.sh
#                                    check, or EDITED while its status is approved or pending; and only while the
#                                    saved fetch still shows STATUS_NEEDS_INFO (or no status). Any other plan state
#                                    (EXECUTING, WAITING, DONE, FAILED, SKIP, EDITED with another status) or another
#                                    fetched status prints nothing and the stale move is dropped from the state (so it
#                                    never fires again, even when the ticket was later re-planned); a stub prints
#                                    nothing. A STALE plan is before the build (its ticket changed): it keeps its move. :todo is the
#                                    only output: a :needs-info move is never pending, it waits for the questions
#                                    comment and is asked for by "run" alone
#   ticket-check.sh moved <KEY> <:todo|:needs-info>   record that the orchestrator made that move
# Verdict lines of run (the first word is the verdict; the rest is template vocabulary):
#   PLAN pass                        the ticket follows the template; plan it
#   PLAN warn <n> missing: <names>   gaps; plan it, each gap becomes an open question (warn mode)
#   PLAN cleared | PLAN unblocked    a stub was removed (plans/<KEY>/last-stub.md); plan it (strict mode: a still-pending
#                                    move back to STATUS_TODO is printed as NEXT transition :todo, but only while the
#                                    fetched status is STATUS_NEEDS_INFO or unknown; any other fetched status drops the
#                                    stale move and prints nothing, as `pending` does)
#   BLOCKED <KEY>, <KEY>             an unfinished ticket blocks it: a "blocked" stub is kept, do not plan
# Strict mode only (TICKET_CHECK_MODE=strict), each followed by NEXT lines for the orchestrator:
#   NEEDS_INFO new <names>           an incomplete ticket: a needs-info stub is written; do not plan
#   NEEDS_INFO changed <names>       the stub's missing list changed (a new questions tag); do not plan
#   NEEDS_INFO same                  nothing changed since the stub was written; do not plan (also what the re-run
#                                    after the questions comment is posted prints, with the transition line alone)
#   PLAN answered <n> missing, <m> new comments   still incomplete but a human commented: stub removed; plan it
#   (PLAN cleared / PLAN unblocked also apply, and BLOCKED when an unfinished blocker is found on a PLAN row.)
#   An answered or cleared ticket whose plan is never written (planning failed or was interrupted) is not new at the
#   next run: with no plan and no stub, and the state's last verdict (or "resume") answered or cleared, it prints
#   the same PLAN row again (PLAN answered <n> missing, <m> new comments; m counts only comments newer than the
#   recorded ones) with no stub, no questions and no move to Needs info; NEXT transition :todo only while that move
#   is pending (and the fetched status is not another one, as above). A new human comment or a changed description
#   changes nothing else (a cleared ticket whose gaps changed is checked again; a cleared ticket is resumed only
#   after a warn-mode run cleared its stub, since a strict clear leaves no gaps, so a strict ticket that fails
#   again after a clear is new). A human who moved the ticket back to STATUS_NEEDS_INFO by hand (no :todo move
#   pending) makes it a new ticket again: NEEDS_INFO new, no second comment (its tag is recorded). The saved answer
#   expires (resume and verdict cleared) once a plan exists or a run is not in strict mode.
#   NEXT comment                     the questions comment is not posted yet (not found by its tag either)
#   NEXT transition :needs-info      the ticket is not in STATUS_NEEDS_INFO in Jira yet. It is printed ONLY when the
#                                    questions comment is posted (recorded in the state) or found by its tag, never
#                                    on the same run as NEXT comment: the orchestrator posts the comment, runs
#                                    "run <KEY>" again (NEEDS_INFO same, the transition line alone), then moves
#   NEXT transition :todo            the ticket must go back to STATUS_TODO (cleared or answered)
# A move is pending (ticket-check.json move.done false) until the fetched status equals its target or
# "moved" records it; every run prints NEXT transition again until then. <names> are canonical names, "; "
# apart; no verdict or NEXT line holds ticket text.
# One table decides a run: tc_decide, in the run section below. It maps the mode, the stub kind, the missing and
# blocker counts, the saved verdict, the plan, the new human comments, the pending move and the fetched status to one
# row (D_ID), and the row gives the stub action, the state patch, the verdict line and the NEXT lines. One builder
# (tc_patch) writes every state patch. The README's strict re-run table names its rows by D_ID, and
# test-ticket-check-*.sh check that each of them is produced (TICKET_CHECK_TRACE=<file> appends the D_ID of a run).
# Warn mode (TICKET_CHECK_MODE=warn, the default): every gap goes to the planner, which turns it into an
# open question (context.md's "Ticket check"). No needs-info stub, no Jira write.
# Strict mode (a ticket that fails the template): incomplete tickets get a needs-info stub, and the questions
# comment and the move to STATUS_NEEDS_INFO are asked for through NEXT lines. Human comments (not the pipeline
# marker, not holding an "asdlc-check:" line) that the stub's state has not seen count as an answer. A ticket
# that fails is not checked for blockers (NEEDS_INFO first); every PLAN row is.
# The blocker check applies in both modes: a link of a LINK_BLOCKER_TYPES type with an inwardIssue whose
# status category is not done blocks. A link with no category is read once over REST when a Jira login is
# ready, else it blocks ("status of <KEY> unknown"). It runs for every ticket about to be planned.
# A stub (plans/<KEY>.plan.md with a stub: line, written by plan-state.sh stub) is re-checked on every run:
# still blocked -> rewritten only if the blocking keys or the reason changed (the unchanged case looks at the plan's claim first: exit 10, nothing written); no longer blocked -> unstub. A needs-info
# stub is cleared (nothing in the plan or the ticket is left to wait for) and says on stderr that the ticket may still be in STATUS_NEEDS_INFO in Jira.
# plans/<KEY>/ticket-check.json is written (atomically) on every blocked, unblocked or strict run: a still-blocked run
# with the same keys and reason skips the stub rewrite but refreshes the file (checked_at, missing, not_sure).
# stdout carries only template vocabulary: the verdict word, canonical section names, validated Jira keys
# and counts. Never a heading the reporter typed and never section text. Nothing is fetched or written to
# Jira: the check reads what jira-context.sh fetch saved, REST or MCP (fetch.json names which).
# Run it from the main checkout; from a plan worktree it works in the main checkout.
# Exit codes: 0 a verdict (or the sections list, the examples count, or pending/moved output) was printed; 2 refused, nothing
# printed on stdout (a bad key, no plans/<KEY>/raw/, a symbolic link, an unknown source, malformed saved
# data, a bad override ticket template in .asdlc/ticket-templates/, TICKET_CHECK_MODE not strict or warn,
# an unknown subcommand, a stub that plan-state.sh refused to write, or run from a plan worktree whose main
# checkout cannot be entered); 10 another session holds the key's plan claim (relayed from plan-state.sh
# stub|unstub), nothing written; 1 an unexpected failure (a missing or bad config, a tool that failed):
# no verdict line is printed, so the caller must not plan unchecked.
set -euo pipefail
_sd="${0%/*}"; [ "$_sd" != "$0" ] || _sd=.   # dirname "$0" without a process
. "$_sd/lib.sh"
. "$ASDLC_SHARED_SCRIPTS/fp-sources.sh"            # fp_source_ok (used by raw_source)
. "$_sd/context-lib.sh"                 # raw_source, mcp_view
. "$_sd/ticket-lib.sh"                  # ticket_parse, ticket_kind_of, ticket_template_file/validate
. "$_sd/ticket-state-lib.sh"            # tc_state_read/write, tc_record_move (plans/<KEY>/ticket-check.json)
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
usage() { die2 "usage: ticket-check.sh run <KEY> | sections <KEY> | examples <KEY> | pending | moved <KEY> <:todo|:needs-info>"; }

SUB="${1:-}"; KEY=""; TARGET=""
case "$SUB" in
  run|sections|examples) [ $# -eq 2 ] || usage; KEY="$2" ;;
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

# A writer that does not go through plan-state.sh stub|unstub looks at the plan's claim itself: exit 10 under
# another session's claim, nothing written.
claim_check() {
  local c
  c="$("$PS" claimed "plans/$KEY.plan.md" 2>/dev/null || true)"
  case "$c" in
    live*|other-host*) echo "ticket-check: $KEY is claimed by another session; nothing written" >&2; DONE=1; exit 10 ;;
  esac
}

# The status name the saved fetch of a ticket shows (REST or MCP raw/), or nothing when there is none.
raw_status() {  # <KEY>
  local f
  for f in "plans/$1/raw/issue.json" "plans/$1/raw/mcp-issue.json"; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    jq -r '(.fields // .issues.nodes[0].fields // {}) | .status | objects | .name | strings' "$f" 2>/dev/null | head -n 1 | tr -d '\000-\037' | cut -c1-80 || true
    return 0
  done
}

case "$SUB" in
  pending)
    for f in plans/*/ticket-check.json; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      k="${f%/*}"; k="${k##*/}"; asdlc_is_key "$k" || continue
      # Only a :todo move is ever pending. A needs-info move waits for the questions comment and run asks for it.
      want="$(jq -r '.move | if type == "object" and .done == false and .want == "todo" then .want else empty end' "$f" 2>/dev/null)" || continue
      [ -n "$want" ] || continue
      # Where the plan and the ticket are decides. A stub waits for the ticket (nothing to retry yet). Before the build
      # (no plan, PENDING, RUNNABLE, STALE, or EDITED while its status is approved or pending) the move is retried, but
      # only while the saved fetch still shows STATUS_NEEDS_INFO (or has no status). Past it (EXECUTING, WAITING, DONE,
      # FAILED, SKIP, a built or reset plan whose header was damaged) or once Jira shows another status, the ticket has
      # moved on: the move is dropped, so a built ticket is never sent back to To Do.
      [ -z "$("$PS" stub-kind "plans/$k.plan.md" 2>/dev/null || true)" ] || continue
      st="$("$PS" check "plans/$k.plan.md" 2>/dev/null | head -n 1 | awk '{print $1}' || true)"
      pre=0
      case "$st" in
        "") continue ;;   # unreadable: neither list nor drop
        MISSING|PENDING|RUNNABLE|STALE) pre=1 ;;
        EDITED) case "$("$PS" get "plans/$k.plan.md" status 2>/dev/null || true)" in approved|pending) pre=1 ;; esac ;;
      esac
      if [ "$pre" = 1 ]; then
        cur="$(raw_status "$k")"
        if [ -n "$cur" ] && [ "$(printf '%s' "$cur" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "${STATUS_NEEDS_INFO:-}" | tr '[:upper:]' '[:lower:]')" ]; then pre=0; fi
      fi
      if [ "$pre" = 1 ]; then echo "$k :$want"
      else
        case "$("$PS" claimed "plans/$k.plan.md" 2>/dev/null || true)" in live*|other-host*) ;; *)
          tc_state_write "$k" '{"move":null}' >/dev/null 2>&1 || true ;; esac
      fi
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
    printf '%s\n' "$types" | grep -xF -- "$tl" >/dev/null || continue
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

# The ids of the human comments of the fetch, as a JSON array (no bodies). Fails (status 1, nothing printed) when
# the comment pages cannot be read: an unknown thread must never be taken for "no comments yet" (the next run
# would count every old comment as an answer). A comment
# holding an "asdlc-check:" line is the pipeline's own (a changed marker must not turn old questions into
# answers), so it is never a human comment.
seen_ids() {  # <dir holding comments-*.json>
  comments_all "$1" "$D/c.json" 2>/dev/null || return 1
  jq -c --arg m "${PIPELINE_COMMENT_MARKER-}" "$JQ_COMMON$TC_JQ_COMMENT"'
    [.[] | select(ispipe | not) | select(any(tc_lines | .[]; tc_tagline) | not) | .id | num] | sort' "$D/c.json" 2>/dev/null
}
# seen_ids for a caller in the run: strict mode stops (exit 1, no verdict) when the thread is unreadable; warn
# mode keeps no ids and does not need them.
seen_now() {  # <dir>
  local r
  if r="$(seen_ids "$1")"; then printf '%s' "$r"
  elif [ "$STRICT" = 1 ]; then echo "ticket-check: cannot read the comments of $KEY (plans/$KEY/raw); fetch it again" >&2; exit 1
  else echo '[]'; fi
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
    PLANF="plans/$KEY.plan.md"; STUBKIND=""
    if [ -e "$PLANF" ]; then
      STUBKIND="$("$PS" stub-kind "$PLANF" 2>/dev/null || true)"
      case "$STUBKIND" in needs-info|blocked) ;; *) STUBKIND="" ;; esac
    fi
    blocker_check "$ISSUE"
    MISSING_JSON="$(jq -c '.missing | map(tostring | gsub("[\u0000-\u001f]"; "") | .[0:80])' "$D/ticket.json")"
    NOT_SURE="$(jq -r '.not_sure == true' "$D/ticket.json")"
    STRICT=0; [ "$TICKET_CHECK_MODE" != strict ] || STRICT=1
    CUR="$(jq -r '.fields.status.name // "" | if type == "string" then . else "" end' "$ISSUE" 2>/dev/null | tr -d '\000-\037' | cut -c1-80)" || CUR=""
    CURL="$(printf '%s' "$CUR" | tr '[:upper:]' '[:lower:]')"
    # status_is <todo|needs-info>: does the fetched status name equal that target's configured status?
    status_is() {
      local want
      case "$1" in todo) want="${STATUS_TODO:-}" ;; *) want="${STATUS_NEEDS_INFO:-}" ;; esac
      [ -n "$CURL" ] && [ "$CURL" = "$(printf '%s' "$want" | tr '[:upper:]' '[:lower:]')" ]
    }
    state_write() { tc_state_write "$KEY" "$1" || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"; }
    STATE="$(tc_state_read "$KEY" || true)"; [ -n "$STATE" ] || STATE='{}'
    # A pending move is done when Jira already shows its target: record it, then forget it here.
    MOVE_WANT="$(printf '%s' "$STATE" | jq -r '.move | if type == "object" and .done == false and (.want == "todo" or .want == "needs-info") then .want else "" end')"
    if [ -n "$MOVE_WANT" ] && status_is "$MOVE_WANT"; then
      claim_check
      tc_record_move "$KEY" "$MOVE_WANT" done || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"
      MOVE_WANT=""
    fi
    # "answered"/"cleared" is remembered (resume, else the last verdict) for a ticket whose plan was never written.
    # It expires once a plan exists or the ticket is not in strict mode any more (one best-effort write, never under
    # another session's claim), so a re-planned or re-opened ticket is checked again.
    RESUME_KIND="$(printf '%s' "$STATE" | jq -r '(.resume // .verdict) | if . == "answered" or . == "cleared" then . else "" end')"
    if [ -n "$RESUME_KIND" ] && { [ "$STRICT" = 0 ] || { [ -e "$PLANF" ] && [ -z "$STUBKIND" ]; }; }; then
      case "$("$PS" claimed "$PLANF" 2>/dev/null || true)" in
        live*|other-host*) ;;
        *) tc_state_write "$KEY" '{"resume":null,"verdict":null}' >/dev/null 2>&1 || true
           RESUME_KIND=""; STATE="$(tc_state_read "$KEY" || true)"; [ -n "$STATE" ] || STATE='{}' ;;
      esac
    fi
    ST_NI=0; [ "$(printf '%s' "$STATE" | jq -r '.move | if type == "object" and .want == "needs-info" then "y" else "n" end')" != y ] || ST_NI=1

    # The human comments of the fetch (ids), read once and only when a row needs them; before any write, so an
    # unreadable thread (exit 1 in strict mode) leaves nothing behind.
    HUM=""; HUM_SET=0
    hum() { if [ "$HUM_SET" = 0 ]; then HUM="$(seen_now "$COMDIR")"; HUM_SET=1; fi; }

    # ---- the facts the table reads ----
    NEWC=0; LISTSAME=0; PEND=""; HANDMOVE=0
    if [ "$STRICT" = 1 ] && [ "$N" -gt 0 ]; then
      hum
      SEENST="$(printf '%s' "$STATE" | jq -c '.seen_comment_ids | if type == "array" then map(tostring) else [] end')"
      NEWC="$(jq -nr --argjson h "$HUM" --argjson s "$SEENST" '[$h[] | select(. as $i | $s | index($i) | not)] | length')"
      if [ "$(printf '%s' "$STATE" | jq -c '.missing | if type == "array" then sort else null end')" = "$(printf '%s' "$MISSING_JSON" | jq -c 'sort')" ]; then LISTSAME=1; fi
      if [ "$STUBKIND" != needs-info ]; then
        # No needs-info stub. A ticket that was answered or cleared, and whose plan was never written (the planning
        # failed or was interrupted), is not new: it is planned again and never asked again. A cleared ticket only
        # while its gaps are the ones it was cleared with. A human who moved it back to STATUS_NEEDS_INFO by hand (no
        # :todo move left to make) is asking again: that is new (HANDMOVE).
        PEND="$RESUME_KIND"
        if [ -n "$PEND" ] && { [ ! -e "$PLANF" ] || [ "$STUBKIND" = blocked ]; }; then
          if [ "$PEND" = cleared ] && [ "$LISTSAME" = 0 ]; then PEND=""   # a cleared ticket whose gaps changed is checked again
          elif [ -z "$STUBKIND" ] && [ "$MOVE_WANT" != todo ] && status_is needs-info; then PEND=""; HANDMOVE=1; fi
        else PEND=""; fi
      fi
    fi
    KEYS_JSON='[]'; JOINED=""; UNCH=0
    if [ "$BLOCK_N" -gt 0 ]; then
      KEYS_JSON="$(printf '%s\n' "$BLOCK_KEYS" | jq -Rc 'select(length > 0)' | jq -sc .)"
      JOINED="$(printf '%s\n' "$BLOCK_KEYS" | awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }')"
      [ -n "$JOINED" ] || JOINED="a blocking link"
      if [ "$STUBKIND" = blocked ]; then
        # "same keys" is not "same stub" when the reason class changed (unfinished <-> status unknown, or the
        # unreadable-link note): the stub's own reason line is the first non-blank line after its heading.
        OLD_REASON="$(awk 'f && NF {print; exit} /^# .*: stub \(/ {f=1}' "$PLANF")"
        if [ "$(printf '%s' "$STATE" | jq -c '.blockers // []' 2>/dev/null || true)" = "$KEYS_JSON" ] && [ "$OLD_REASON" = "$BLOCK_REASON" ]; then UNCH=1; fi
      fi
    fi
    # Moves (the patch builder's words): "" leaves the state's move alone, null forgets it.
    if status_is needs-info; then MV_NI_NEW=ni-done; else MV_NI_NEW=ni-open; fi
    if [ "$ST_NI" = 1 ]; then MV_NI_KEEP=""; MV_WARN_DROP=null; else MV_NI_KEEP="$MV_NI_NEW"; MV_WARN_DROP=""; fi
    if status_is todo; then MV_TODO=null; TODO_ASK=0; else MV_TODO=todo; TODO_ASK=1; fi
    # A pending :todo is printed again (unblocked, resumed) only while the fetched status is STATUS_NEEDS_INFO or
    # unknown, the rule `pending` uses. When the fetch shows another status a human moved the ticket on: the move is
    # dropped (the rows are claim-guarded) and nothing is printed, so a ticket is never dragged back to To Do.
    TODO_KEEP=0; TODO_DROP=""
    if [ "$STRICT" = 1 ] && [ "$MOVE_WANT" = todo ]; then
      if [ -n "$CUR" ] && ! status_is needs-info; then TODO_DROP=null; else TODO_KEEP=1; fi
    fi

    # ---- THE TABLE: the one place that decides a run ----
    # Inputs: mode (STRICT), the stub kind, N missing sections, the blockers (BLOCK_N), the saved verdict or resume
    # (PEND), the plan (PLANF), the human comments the state has not seen (NEWC), the questions comment (POSTED, read
    # after the stub is written), the pending move (MOVE_WANT) and the fetched status (CUR). Output, one row:
    #   D_ID       the row (README "Strict mode" re-run table)       D_LINE     the verdict line
    #   D_STUB     write-ni | write-blocked | unstub | claim | none  D_ASK      1: NEXT comment / NEXT transition :needs-info
    #   D_VERDICT  state verdict    D_KEYS 1: the blockers are the state's   D_SEEN hum: record the human comment ids
    #   D_RESUME   ""|null|answered|cleared    D_MOVE  ""|null|todo|ni-open|ni-done    D_TODO 1: NEXT transition :todo
    # cls is the situation: new, rehand (a hand move back to Needs info), changed, same, answered (a stub, still
    # incomplete, a human commented), fixed (a stub, now complete), pending (answered or cleared, plan not written),
    # plain (everything else). The key is cls:stopped|clear:stub-<needs-info|blocked|none>:unchanged-blocked-stub(1|0).
    tc_decide() {
      local cls=plain blk=clear
      [ "$BLOCK_N" -eq 0 ] || blk=stopped
      if [ "$STRICT" = 1 ]; then
        if [ "$N" -gt 0 ]; then
          if [ "$STUBKIND" = needs-info ]; then
            if [ "$NEWC" -gt 0 ]; then cls=answered; elif [ "$LISTSAME" = 1 ]; then cls=same; else cls=changed; fi
          elif [ -n "$PEND" ]; then cls=pending
          elif [ "$HANDMOVE" = 1 ]; then cls=rehand
          else cls=new; fi
        elif [ "$STUBKIND" = needs-info ]; then cls=fixed; fi
      fi
      D_ID=""; D_LINE=""; D_STUB=none; D_ASK=0; D_VERDICT=""; D_KEYS=0; D_SEEN=""; D_RESUME=""; D_MOVE=""; D_TODO=0
      case "$cls:$blk:stub-${STUBKIND:-none}:$UNCH" in
        new:*|rehand:*)
          D_ID=$cls; D_LINE="NEEDS_INFO new $NAMES"; D_STUB=write-ni; D_ASK=1; D_VERDICT=needs-info; D_SEEN=hum; D_RESUME=null; D_MOVE=$MV_NI_NEW ;;
        changed:*)
          D_ID=changed; D_LINE="NEEDS_INFO changed $NAMES"; D_STUB=write-ni; D_ASK=1; D_VERDICT=needs-info; D_SEEN=hum; D_RESUME=null; D_MOVE=$MV_NI_KEEP ;;
        same:*)
          D_ID=same; D_LINE="NEEDS_INFO same"; D_STUB=claim; D_ASK=1; D_VERDICT=needs-info; D_SEEN=hum; D_RESUME=null; D_MOVE=$MV_NI_KEEP ;;
        answered:stopped:*|fixed:stopped:*)    # cleared of questions but blocked: a blocked stub, the move to To Do still wanted
          D_ID=blocked; D_LINE="BLOCKED $JOINED"; D_STUB=write-blocked; D_VERDICT=blocked; D_KEYS=1; D_SEEN=hum
          if [ "$cls" = answered ]; then D_RESUME=answered; else D_RESUME=cleared; fi; D_MOVE=$MV_TODO; D_TODO=$TODO_ASK ;;
        answered:clear:*)
          D_ID=answered; D_LINE="PLAN answered $N missing, $NEWC new comments"; D_STUB=unstub; D_VERDICT=answered; D_SEEN=hum; D_RESUME=answered; D_MOVE=$MV_TODO; D_TODO=$TODO_ASK ;;
        fixed:clear:*)
          D_ID=cleared; D_LINE="PLAN cleared"; D_STUB=unstub; D_VERDICT=cleared; D_SEEN=hum; D_RESUME=cleared; D_MOVE=$MV_TODO; D_TODO=$TODO_ASK ;;
        *:stopped:stub-blocked:1)                   # still blocked by the same keys for the same reason: no stub rewrite
          D_ID=blocked-same; D_LINE="BLOCKED $JOINED"; D_STUB=claim; D_VERDICT=blocked; D_KEYS=1 ;;
        *:stopped:*)
          D_ID=blocked; D_LINE="BLOCKED $JOINED"; D_STUB=write-blocked; D_VERDICT=blocked; D_KEYS=1; D_SEEN=hum ;;
        *:clear:stub-needs-info:*)                  # warn mode: the stub goes, no Jira write, no move to retry
          D_ID=warn-cleared; D_LINE="PLAN cleared"; D_STUB=unstub; D_VERDICT=cleared; D_MOVE=$MV_WARN_DROP ;;
        *:clear:stub-blocked:*)
          D_ID=unblocked; D_LINE="PLAN unblocked"; D_STUB=unstub; D_VERDICT=unblocked; D_TODO=$TODO_KEEP; D_MOVE=$TODO_DROP ;;
        pending:clear:stub-none:*)                     # answered or cleared, still no plan: the same PLAN row again
          D_ID=resumed; D_STUB=claim; D_VERDICT=$PEND; D_SEEN=hum; D_RESUME=$PEND; D_TODO=$TODO_KEEP; D_MOVE=$TODO_DROP
          if [ "$PEND" = answered ]; then D_LINE="PLAN answered $N missing, $NEWC new comments"; else D_LINE="PLAN cleared"; fi ;;
        *:clear:stub-none:*)
          if [ "$N" -eq 0 ]; then D_ID=pass; D_LINE="PLAN pass"; else D_ID=warn; D_LINE="PLAN warn $N missing: $NAMES"; fi ;;
      esac
    }
    # One patch builder for every state write of a run.
    tc_patch() {
      local seen='' blk='[]'
      [ "$D_SEEN" != hum ] || seen="$HUM"
      [ "$D_KEYS" != 1 ] || blk="$KEYS_JSON"
      jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --arg v "$D_VERDICT" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" \
        --argjson b "$blk" --arg seen "$seen" --arg res "$D_RESUME" --arg mv "$D_MOVE" \
        '{mode:$mode, template:$t, verdict:$v, missing:$miss, not_sure:$ns, blockers:$b}
         + (if $seen == "" then {} else {seen_comment_ids: ($seen | fromjson)} end)
         + (if $res == "" then {} elif $res == "null" then {resume: null} else {resume: $res} end)
         + ({"": {}, "null": {move: null}, "todo": {move: {want: "todo", done: false}},
             "ni-open": {move: {want: "needs-info", done: false}}, "ni-done": {move: {want: "needs-info", done: true}}}[$mv])'
    }

    tc_decide
    [ -z "${TICKET_CHECK_TRACE:-}" ] || printf '%s\n' "$D_ID" >> "$TICKET_CHECK_TRACE"
    # Effects: read what the row needs, then the stub, then the questions comment, then the state, then the lines.
    if [ "$D_SEEN" = hum ]; then hum; fi
    case "$D_STUB" in
      write-ni)      ps_call stub "$PLANF" needs-info "Missing: $NAMES" ;;
      write-blocked) ps_call stub "$PLANF" blocked "$BLOCK_REASON" ;;
      unstub)        ps_call unstub "$PLANF" ;;
      claim)         claim_check ;;
    esac
    POSTED=0
    if [ "$D_ASK" = 1 ]; then
      TAGARGS=()
      while IFS= read -r nm; do [ -z "$nm" ] || TAGARGS+=("$nm"); done <<EOF2
$MISSING
EOF2
      TAG="$(tc_questions_tag "${TAGARGS[@]}")" || die2 "could not build the questions tag"
      if [ "$(printf '%s' "$STATE" | jq -r --arg t "$TAG" '.comment | if type == "object" and .tag == $t then "y" else "n" end')" = y ]; then POSTED=1
      else
        FOUND="$(tc_find_tag "$COMDIR" "$TAG" "$(printf '%s' "$STATE" | jq -r '.comment | if type == "object" and (.id | type) == "string" then .id else "" end')" 2>/dev/null || true)"
        if [ -n "$FOUND" ]; then POSTED=1; tc_record_comment "$KEY" "$TAG" "$FOUND" || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"; fi
      fi
    fi
    if [ "$D_STUB" != none ]; then state_write "$(tc_patch)"; fi
    if [ "$D_ID" = warn-cleared ] && { [ -z "$CUR" ] || status_is needs-info; }; then
      echo "the ticket is still in ${STATUS_NEEDS_INFO:-Needs info} in Jira" >&2
    fi
    echo "$D_LINE"
    if [ "$D_ASK" = 1 ]; then
      [ "$POSTED" = 1 ] || echo "NEXT comment"
      # The move only once the comment is posted or found (a ticket parked in Needs info with no questions is never
      # asked again); the orchestrator runs this check again after posting and then sees the line alone.
      if [ "$POSTED" = 1 ] && [ "$(tc_state_read "$KEY" | jq -r '.move | if type == "object" and .want == "needs-info" and .done == false then "y" else "n" end')" = y ]; then
        echo "NEXT transition :needs-info"
      fi
    fi
    [ "$D_TODO" = 0 ] || echo "NEXT transition :todo"
    DONE=1; exit 0 ;;
  sections)
    jq -r '.sections[] | "\(if .canonical != null then .canonical elif .known then "Preamble" else "other" end) \(if .empty then "empty" else "filled" end)"' "$D/ticket.json" |
      tr -d '\000-\011\013-\037'
    echo "missing: $([ "$N" -eq 0 ] && echo none || echo "$NAMES")" ;;
  examples)
    EXN="$(ticket_examples_count "$ISSUE" "$TFILE" "$MARKUP")" || die2 "could not count the examples of the description in $RAW (malformed data)"
    echo "EXAMPLES $EXN" ;;
esac
DONE=1
