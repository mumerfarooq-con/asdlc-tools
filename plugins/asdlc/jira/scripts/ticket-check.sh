#!/usr/bin/env bash
# The ticket check (M4b): does the fetched ticket follow the team's template, and is it blocked? It
# parses plans/<KEY>/raw/ with the section parser (ticket-lib.sh; the state file is ticket-state-lib.sh), prints one verdict line, and for a
# blocked ticket or a stub it keeps the stub and plans/<KEY>/ticket-check.json up to date.
# Usage:
#   ticket-check.sh run <KEY>        one verdict line (below)
#   ticket-check.sh sections <KEY>   one "<canonical name|other|Preamble> filled|empty" line per section,
#                                    then "missing: <names>|none" (for setup and the eval); read-only
#   ticket-check.sh pending          one "<KEY> :todo" line per ticket whose move back to STATUS_TODO is not done
#                                    (a cleared or answered ticket whose move failed) and whose plan is still
#                                    before the build: no plan yet, or PENDING, EDITED or RUNNABLE per plan-state.sh
#                                    check. A plan that is EXECUTING, WAITING, DONE, FAILED, SKIP or STALE prints
#                                    nothing and its stale move is dropped from the state (so it never fires again,
#                                    even when the ticket was later re-planned); a stub prints nothing. :todo is the
#                                    only output: a :needs-info move is never pending, it waits for the questions
#                                    comment and is asked for by "run" alone
#   ticket-check.sh moved <KEY> <:todo|:needs-info>   record that the orchestrator made that move
# Verdict lines of run (the first word is the verdict; the rest is template vocabulary):
#   PLAN pass                        the ticket follows the template; plan it
#   PLAN warn <n> missing: <names>   gaps; plan it, each gap becomes an open question (warn mode)
#   PLAN cleared | PLAN unblocked    a stub was removed (plans/<KEY>/last-stub.md); plan it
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
#   is pending. A new human comment or a changed description changes nothing else. A human who moved the ticket
#   back to STATUS_NEEDS_INFO by hand (no :todo move pending) makes it a new ticket again: NEEDS_INFO new, no
#   second comment (its tag is recorded). Warn mode writes nothing here, so strict -> warn -> strict keeps it.
#   NEXT comment                     the questions comment is not posted yet (not found by its tag either)
#   NEXT transition :needs-info      the ticket is not in STATUS_NEEDS_INFO in Jira yet. It is printed ONLY when the
#                                    questions comment is posted (recorded in the state) or found by its tag, never
#                                    on the same run as NEXT comment: the orchestrator posts the comment, runs
#                                    "run <KEY>" again (NEEDS_INFO same, the transition line alone), then moves
#   NEXT transition :todo            the ticket must go back to STATUS_TODO (cleared or answered)
# A move is pending (ticket-check.json move.done false) until the fetched status equals its target or
# "moved" records it; every run prints NEXT transition again until then. <names> are canonical names, "; "
# apart; no verdict or NEXT line holds ticket text.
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

# A writer that does not go through plan-state.sh stub|unstub looks at the plan's claim itself: exit 10 under
# another session's claim, nothing written.
claim_check() {
  local c
  c="$("$PS" claimed "plans/$KEY.plan.md" 2>/dev/null || true)"
  case "$c" in
    live*|other-host*) echo "ticket-check: $KEY is claimed by another session; nothing written" >&2; DONE=1; exit 10 ;;
  esac
}

case "$SUB" in
  pending)
    for f in plans/*/ticket-check.json; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      k="$(basename "$(dirname "$f")")"; asdlc_is_key "$k" || continue
      # Only a :todo move is ever pending. A needs-info move waits for the questions comment and run asks for it.
      want="$(jq -r '.move | if type == "object" and .done == false and .want == "todo" then .want else empty end' "$f" 2>/dev/null)" || continue
      [ -n "$want" ] || continue
      # Where the plan is decides. A stub waits for the ticket (nothing to retry yet). Before the build (no plan, or
      # PENDING, EDITED, RUNNABLE) the move is retried. Past it (EXECUTING, WAITING, DONE, FAILED, SKIP, STALE) the
      # ticket has moved on: the move is dropped, so a built ticket is never sent back to To Do.
      [ -z "$("$PS" stub-kind "plans/$k.plan.md" 2>/dev/null || true)" ] || continue
      st="$("$PS" check "plans/$k.plan.md" 2>/dev/null | head -n 1 | awk '{print $1}' || true)"
      case "$st" in
        MISSING|PENDING|EDITED|RUNNABLE) echo "$k :$want" ;;
        "") ;;   # unreadable: neither list nor drop
        *) case "$("$PS" claimed "plans/$k.plan.md" 2>/dev/null || true)" in live*|other-host*) ;; *)
             tc_state_write "$k" '{"move":null}' >/dev/null 2>&1 || true ;; esac ;;
      esac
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

# The ids of the human comments of the fetch, as a JSON array (no bodies). Fails (status 1, nothing printed) when
# the comment pages cannot be read: an unknown thread must never be taken for "no comments yet" (the next run
# would count every old comment as an answer). A comment
# holding an "asdlc-check:" line is the pipeline's own (a changed marker must not turn old questions into
# answers), so it is never a human comment.
seen_ids() {  # <dir holding comments-*.json>
  comments_all "$1" "$D/c.json" 2>/dev/null || return 1
  jq -c --arg m "${PIPELINE_COMMENT_MARKER-}" "$JQ_COMMON"'
    def tagged: (.body | if type == "string" then split("\n")
        elif type == "object" then [.. | objects | select(.type == "paragraph") | [.. | objects | select(.type == "text") | .text | strings] | join("")]
        else [] end) | any(.[]; gsub("\\r"; "") | sub("^\\s+"; "") | startswith("asdlc-check:"));
    [.[] | select(ispipe | not) | select(tagged | not) | .id | num] | sort' "$D/c.json" 2>/dev/null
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
    STATE="$(tc_state_read "$KEY" || true)"; [ -n "$STATE" ] || STATE='{}'
    # A pending move is done when Jira already shows its target: record it, then forget it here.
    MOVE_WANT="$(printf '%s' "$STATE" | jq -r '.move | if type == "object" and .done == false and (.want == "todo" or .want == "needs-info") then .want else "" end')"
    if [ -n "$MOVE_WANT" ] && status_is "$MOVE_WANT"; then
      claim_check
      tc_record_move "$KEY" "$MOVE_WANT" done || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"
      MOVE_WANT=""
    fi
    state_write() { tc_state_write "$KEY" "$1" || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"; }
    # set_todo_move: sets MP to the state patch for "this ticket must go back to STATUS_TODO" (no move when Jira
    # already shows it), and TODO_NEXT=1 when the move is needed.
    TODO_NEXT=0; MP='{}'
    set_todo_move() {
      if status_is todo; then MP='{"move":null}'; else TODO_NEXT=1; MP='{"move":{"want":"todo","done":false}}'; fi
    }

    # --- strict mode, a ticket that fails the template: ask, never plan ---
    ROW=""; NEWC=0; HUM='[]'; SEEN='[]'; PEND=""
    if [ "$STRICT" = 1 ] && [ "$N" -gt 0 ]; then
      HUM="$(seen_now "$COMDIR")"
      if [ "$STUBKIND" = needs-info ]; then
        SEEN="$(printf '%s' "$STATE" | jq -c '.seen_comment_ids | if type == "array" then map(tostring) else [] end')"
        NEWC="$(jq -nr --argjson h "$HUM" --argjson s "$SEEN" '[$h[] | select(. as $i | $s | index($i) | not)] | length')"
        if [ "$NEWC" -gt 0 ]; then ROW=""
        elif [ "$(printf '%s' "$STATE" | jq -c '.missing | if type == "array" then sort else null end')" = "$(printf '%s' "$MISSING_JSON" | jq -c 'sort')" ]; then ROW=same
        else ROW=changed; fi
      else
        # No needs-info stub. A ticket that was answered or cleared, and whose plan was never written (the planning
        # failed or was interrupted), is not new: it stays planned-pending (PEND) and is never asked again. A human
        # who moved it back to STATUS_NEEDS_INFO by hand (no :todo move left to make) is asking again: that is new.
        PEND="$(printf '%s' "$STATE" | jq -r '(.resume // .verdict) | if . == "answered" or . == "cleared" then . else "" end')"
        if [ -n "$PEND" ] && { [ ! -e "$PLANF" ] || [ "$STUBKIND" = blocked ]; }; then
          if [ -z "$STUBKIND" ] && [ "$MOVE_WANT" != todo ] && status_is needs-info; then PEND=""; fi
        else PEND=""; fi
        [ -n "$PEND" ] || ROW=new
      fi
    fi
    if [ -n "$ROW" ]; then
      TAGARGS=()
      while IFS= read -r nm; do [ -z "$nm" ] || TAGARGS+=("$nm"); done <<EOF2
$MISSING
EOF2
      TAG="$(tc_questions_tag "${TAGARGS[@]}")" || die2 "could not build the questions tag"
      case "$ROW" in
        new|changed) ps_call stub "$PLANF" needs-info "Missing: $NAMES" ;;
        same)        claim_check ;;
      esac
      POSTED=0
      if [ "$(printf '%s' "$STATE" | jq -r --arg t "$TAG" '.comment | if type == "object" and .tag == $t then "y" else "n" end')" = y ]; then POSTED=1
      else
        FOUND="$(tc_find_tag "$COMDIR" "$TAG" 2>/dev/null || true)"
        if [ -n "$FOUND" ]; then POSTED=1; tc_record_comment "$KEY" "$TAG" "$FOUND" || die2 "could not write plans/$KEY/ticket-check.json (not a plain file)"; fi
      fi
      # The move: an unrecorded or another-target move becomes a pending needs-info move (done when Jira shows it already).
      if [ "$(printf '%s' "$STATE" | jq -r '.move | if type == "object" and .want == "needs-info" then "y" else "n" end')" = y ] && [ "$ROW" != new ]; then
        MPATCH='{}'
      elif status_is needs-info; then MPATCH='{"move":{"want":"needs-info","done":true}}'
      else MPATCH='{"move":{"want":"needs-info","done":false}}'; fi
      PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" --argjson seen "$HUM" --argjson mp "$MPATCH" \
        '{mode:$mode, template:$t, verdict:"needs-info", resume:null, missing:$miss, not_sure:$ns, blockers:[], seen_comment_ids:$seen} + $mp')"
      state_write "$PATCH"
      case "$ROW" in same) echo "NEEDS_INFO same" ;; *) echo "NEEDS_INFO $ROW $NAMES" ;; esac
      [ "$POSTED" = 1 ] || echo "NEXT comment"
      # The move only once the comment is posted or found (a ticket parked in Needs info with no questions is never
      # asked again); the orchestrator runs this check again after posting and then sees the line alone.
      if [ "$POSTED" = 1 ] && [ "$(tc_state_read "$KEY" | jq -r '.move | if type == "object" and .want == "needs-info" and .done == false then "y" else "n" end')" = y ]; then
        echo "NEXT transition :needs-info"
      fi
      DONE=1; exit 0
    fi

    # --- every other row: PLAN or BLOCKED ---
    # A strict needs-info stub whose ticket now passes or got an answer goes back to STATUS_TODO.
    CLEARING=0; [ "$STRICT" = 1 ] && [ "$STUBKIND" = needs-info ] && CLEARING=1
    # What a cleared needs-info stub leaves behind: the answer (or the fix) is recorded with the comment ids it
    # was made on, so a plan that never gets written is not mistaken for a new ticket at the next run.
    RESNEW=""; SEENNOW='[]'
    if [ "$CLEARING" = 1 ]; then SEENNOW="$(seen_now "$COMDIR")"; if [ "$N" -gt 0 ]; then RESNEW=answered; else RESNEW=cleared; fi; fi
    if [ "$BLOCK_N" -gt 0 ]; then
      KEYS_JSON="$(printf '%s\n' "$BLOCK_KEYS" | jq -Rc 'select(length > 0)' | jq -sc .)"
      JOINED="$(printf '%s\n' "$BLOCK_KEYS" | awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }')"
      [ -n "$JOINED" ] || JOINED="a blocking link"
      OLD_KEYS="$(printf '%s' "$STATE" | jq -c '.blockers // []' 2>/dev/null || true)"
      # The stub's own reason line (first non-blank line after its heading): "same keys" is not "same stub" when
      # the reason class changed (unfinished <-> status unknown, or the unreadable-link note).
      OLD_REASON=""
      if [ "$STUBKIND" = blocked ]; then OLD_REASON="$(awk 'f && NF {print; exit} /^# .*: stub \(/ {f=1}' "$PLANF")"; fi
      [ "$CLEARING" = 0 ] || set_todo_move
      if [ "$STUBKIND" = blocked ] && [ "$OLD_KEYS" = "$KEYS_JSON" ] && [ "$OLD_REASON" = "$BLOCK_REASON" ]; then
        # This branch writes no stub, so plan-state.sh's claim guard does not run: look at the claim here,
        # before the state file is touched (exit 10 under another session's claim, nothing written).
        claim_check
        PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" --argjson b "$KEYS_JSON" \
          '{mode:$mode, template:$t, verdict:"blocked", missing:$miss, not_sure:$ns, blockers:$b}')"
      else
        ps_call stub "$PLANF" blocked "$BLOCK_REASON"
        SEENB="$(seen_now "$COMDIR")"
        PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" --argjson b "$KEYS_JSON" --argjson seen "$SEENB" --argjson mp "$MP" --arg res "$RESNEW" \
          '{mode:$mode, template:$t, verdict:"blocked", missing:$miss, not_sure:$ns, blockers:$b, seen_comment_ids:$seen} + $mp + (if $res == "" then {} else {resume:$res} end)')"
      fi
      state_write "$PATCH"
      echo "BLOCKED $JOINED"
      [ "$TODO_NEXT" = 0 ] || echo "NEXT transition :todo"
    elif [ -n "$STUBKIND" ]; then
      ps_call unstub "$PLANF"
      if [ "$STUBKIND" = blocked ]; then WORD=unblocked; else WORD=cleared; fi
      if [ "$CLEARING" = 1 ]; then
        set_todo_move
        if [ "$N" -gt 0 ]; then WORD="answered $N missing, $NEWC new comments"; fi
      elif [ "$STUBKIND" = needs-info ] && [ "$(printf '%s' "$STATE" | jq -r '.move | if type == "object" and .want == "needs-info" then "y" else "n" end')" = y ]; then
        MP='{"move":null}'   # warn mode: no Jira write, so no move to retry
      fi
      PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --arg v "${WORD%% *}" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" --argjson mp "$MP" --arg res "$RESNEW" --argjson seen "$SEENNOW" \
        '{mode:$mode, template:$t, verdict:$v, missing:$miss, not_sure:$ns, blockers:[]} + $mp
         + (if $res == "" then {} else {resume:$res, seen_comment_ids:$seen} end)')"
      state_write "$PATCH"
      if [ "$STUBKIND" = needs-info ] && [ "$STRICT" = 0 ]; then
        if [ -z "$CUR" ] || status_is needs-info; then
          echo "the ticket is still in ${STATUS_NEEDS_INFO:-Needs info} in Jira" >&2
        fi
      fi
      echo "PLAN $WORD"
      [ "$TODO_NEXT" = 0 ] || echo "NEXT transition :todo"
    elif [ -n "$PEND" ]; then
      # Answered or cleared, still no plan: print the same PLAN row again, without a stub or a new question. The
      # answer's comment ids stay recorded; a human comment newer than them still counts as one more answer.
      claim_check
      SEEN="$(printf '%s' "$STATE" | jq -c '.seen_comment_ids | if type == "array" then map(tostring) else [] end')"
      NEWC="$(jq -nr --argjson h "$HUM" --argjson s "$SEEN" '[$h[] | select(. as $i | $s | index($i) | not)] | length')"
      if [ "$PEND" = answered ]; then WORD="answered $N missing, $NEWC new comments"; else WORD=cleared; fi
      PATCH="$(jq -nc --arg mode "$TICKET_CHECK_MODE" --arg t "$KIND" --arg v "$PEND" --argjson miss "$MISSING_JSON" --argjson ns "$NOT_SURE" --argjson seen "$HUM" \
        '{mode:$mode, template:$t, verdict:$v, resume:$v, missing:$miss, not_sure:$ns, blockers:[], seen_comment_ids:$seen}')"
      state_write "$PATCH"
      echo "PLAN $WORD"
      [ "$MOVE_WANT" != todo ] || echo "NEXT transition :todo"
    elif [ "$N" -eq 0 ]; then echo "PLAN pass"
    else echo "PLAN warn $N missing: $NAMES"; fi ;;
  sections)
    jq -r '.sections[] | "\(if .canonical != null then .canonical elif .known then "Preamble" else "other" end) \(if .empty then "empty" else "filled" end)"' "$D/ticket.json" |
      tr -d '\000-\011\013-\037'
    echo "missing: $([ "$N" -eq 0 ] && echo none || echo "$NAMES")" ;;
esac
DONE=1
