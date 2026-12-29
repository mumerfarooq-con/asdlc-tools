# shellcheck shell=bash
# Shared setup of the test-ticket-check-*.sh files (ticket-check.sh, offline), sourced after helpers.sh.
# Not a test-*.sh file, so run.sh never runs it on its own.
TC="$S/ticket-check.sh"
F="$FIXTURES/tickets"
PSH="$SHARED/plan-state.sh"
SL="$S/ticket-state-lib.sh"; TL="$S/ticket-lib.sh"
unset TEMPLATE_BUG_TYPES TICKET_BOLD_HEADINGS
# Every run appends the row (tc_decide's D_ID) it took; each file's last test (tc_rows_check) reads it.
TRACE="$TEST_TMP/trace"; : > "$TRACE"; export TICKET_CHECK_TRACE="$TRACE"

# mkraw <KEY> <rest|mcp> <text file> <issue type>: the saved raw/ of a ticket, as fetch leaves it.
mkraw() {
  local k="$1" src="$2" d="$SB/plans/$1/raw"
  rm -rf "$d"; mkdir -p "$d"
  if [ "$src" = rest ]; then
    jq -n --arg k "$k" --rawfile d "$3" --arg t "$4" '{key: $k, fields: {issuetype: {name: $t}, description: $d}}' > "$d/issue.json"
    echo '{"source":"rest"}' > "$d/fetch.json"
    echo '{"comments":[],"total":0,"startAt":0,"maxResults":100}' > "$d/comments-0.json"
  else
    jq -n --arg k "$k" --rawfile d "$3" --arg t "$4" '{key: $k, fields: {issuetype: {name: $t}, description: $d,
      comment: {comments: [], total: 0, startAt: 0, maxResults: 100}}}' > "$d/mcp-issue.json"
    echo '{"source":"mcp"}' > "$d/fetch.json"
  fi
}
tree_sum() { (cd "$SB" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs shasum | shasum | cut -c1-16); }

# addlink <KEY> <type> <in|out> <blocker key> [category]: put a link into the saved issue (REST or MCP raw/).
addlink() {
  local k="$1" ty="$2" dir="$3" bk="$4" cat="${5-}" f
  f="$SB/plans/$k/raw/issue.json"; [ -f "$f" ] || f="$SB/plans/$k/raw/mcp-issue.json"
  jq --arg ty "$ty" --arg d "$dir" --arg bk "$bk" --arg c "$cat" '
    ({key: $bk, fields: {status: ({name: "Some status"} + (if $c == "" then {} else {statusCategory: {key: $c, name: "x"}} end))}}) as $o
    | ([{type: {name: $ty, inward: "is blocked by", outward: "blocks"}} + (if $d == "in" then {inwardIssue: $o} else {outwardIssue: $o} end)]) as $l
    | if .issues then .issues.nodes[0].fields.issuelinks += $l else .fields.issuelinks += $l end' "$f" > "$SB/l.json" && mv "$SB/l.json" "$f"
}
planf() { printf '%s/plans/%s.plan.md' "$SB" "$1"; }
inode() { ls -i "$1" | awk '{print $1}'; }
st() { "$PSH" check "$(planf "$1")" 2>/dev/null || true; }
# ql <function> [args]: call a ticket-lib.sh / ticket-state-lib.sh function in a subshell, with the marker
# (PCM, default [asdlc]) as PIPELINE_COMMENT_MARKER.
ql() { ( . "$TL"; . "$SL"; export PIPELINE_COMMENT_MARKER="${PCM-[asdlc]}"; "$@" ); }

# jset <KEY> <jq filter>: edit the saved issue (REST issue.json or MCP mcp-issue.json).
jset() {
  local f="$SB/plans/$1/raw/issue.json"; [ -f "$f" ] || f="$SB/plans/$1/raw/mcp-issue.json"
  jq "$2" "$f" > "$SB/j.json" && mv "$SB/j.json" "$f"
}
# comments <KEY> <json array of {id, body}>: the saved comments (REST page file, or MCP's embedded list).
comments() {
  if [ -f "$SB/plans/$1/raw/issue.json" ]; then jq -nc --argjson c "$2" '{comments: $c, total: ($c | length), startAt: 0, maxResults: 100}' > "$SB/plans/$1/raw/comments-0.json"
  else jset "$1" ".fields.comment.comments = $2"; fi
}
NAMES3="Goal; What changes, per user type / Examples; Must still work"
TAG3="$(ql tc_questions_tag "Goal" "What changes, per user type / Examples" "Must still work")"
strictbare() {  # <rest|mcp>: a strict sandbox with an incomplete feature ticket
  sandbox TICKET_CHECK_MODE=strict; mkraw PROJ-1 "$1" "$F/feature-bare.$1.txt" Story
}

# The README's strict re-run table names its rows by D_ID, and the suite must produce every one of them. The
# files run in parallel and in any order, so none can read another's trace. Instead each file declares, on a
# TC_ROWS="..." line of its own, the table rows it produces, and its last test runs tc_rows_check: every row it
# declares is in its own trace (the declaration is true) and is a row of the table, and the TC_ROWS lines of all
# test-ticket-check-*.sh files, read as text, hold every row of the table between them (with each of those files
# running this check). So every row the table lists is produced by some test, whatever the order.
tc_rows_check() {
  local readme="$S/../README.md" rows declared r
  rows="$(awk '/^The re-run table \(strict/ {f=1} f && /^\| `/ {print} f && /^An answered or cleared ticket/ {exit}' "$readme" | sed -n 's/^| `\([a-z-]*\)`.*/\1/p')"
  [ -n "$rows" ] && ok || nok "no rows found in the README's re-run table"
  for r in $TC_ROWS; do
    if grep -qx "$r" "$TRACE"; then ok; else nok "row '$r' is in TC_ROWS but produced by no test in ${0##*/}"; fi
    if printf '%s\n' "$rows" | grep -x "$r" >/dev/null; then ok; else nok "row '$r' in TC_ROWS is not a row of the README's re-run table"; fi
  done
  declared="$(sed -n 's/^TC_ROWS="\(.*\)"$/\1/p' "$ROOT"/tests/jira/test-ticket-check-*.sh | tr ' ' '\n')"
  while IFS= read -r r; do
    [ -z "$r" ] && continue
    if printf '%s\n' "$declared" | grep -x "$r" >/dev/null; then ok; else nok "README row '$r' is in no test-ticket-check-*.sh file's TC_ROWS"; fi
  done <<EOF2
$rows
EOF2
  assert_eq "$(grep -L '^tc_rows_check$' "$ROOT"/tests/jira/test-ticket-check-*.sh || true)" "" "every test-ticket-check-*.sh file checks its TC_ROWS"
}
