#!/usr/bin/env bash
# Post a comment on a Bitbucket PR. Text from $2, from --file, or piped via stdin.
# Usage: bb-pr-comment.sh <pr-id> "text"   |   echo "text" | bb-pr-comment.sh <pr-id>
#        bb-pr-comment.sh <pr-id> --file plans/<KEY>/review-brief.md
# <pr-id> is a Bitbucket PR number: digits only, no leading zero, at most 18 digits, checked in
# every mode before any file is read or anything is sent (exit 2 otherwise).
# The first line must start with "[asdlc] " (exit 2 otherwise). A first line starting
# "[asdlc] Human review:" is refused unless --record is given; only /asdlc:review-tour passes it.
# --file reads the text from a regular file under plans/ (no symlinks, not empty, at most 32 KB).
# The text is never printed.
# Over a Bitbucket MCP server (BB_TRANSPORT=mcp, see lib.sh and jira/mcp/bitbucket-<profile>.json):
#   bb-pr-comment.sh --mcp-args <pr-id> "text"   # opens a request, prints the one call to make
#   bb-pr-comment.sh --from-mcp <pr-id>          # prints "Posted comment to PR <id>" once the capture is there
#   (the request lives in plans/.mcp/bb/pr-<pr-id>@<session>/, one per PR and session)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
asdlc_init "$@"; set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
asdlc_refuse_test_modes "bb-pr-comment.sh"
MCP=""; RECORD=""; FILE=""; POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --mcp-args) MCP=args; shift ;;
    --from-mcp) MCP=from; shift ;;
    --record)   RECORD=1; shift ;;
    --file)     [ $# -ge 2 ] || { echo "--file needs a path under plans/" >&2; exit 2; }; FILE="$2"; shift 2 ;;
    *)          POS+=("$1"); shift ;;
  esac
done
set -- ${POS[@]+"${POS[@]}"}
# The PR id goes into the REST URL path and the MCP slot name: a plain number or nothing is done.
# Checked under LC_ALL=C so [0-9] is ASCII only; ^...$ never matches across a newline here.
[ $# -ge 1 ] || { echo "usage: bb-pr-comment.sh <pr-id> [text | --file <path>]" >&2; exit 2; }
PR="$1"
( LC_ALL=C; [[ $PR =~ ^[1-9][0-9]{0,17}$ ]] ) || { echo "pr-id must be a number (digits, no leading zero, at most 18)" >&2; exit 2; }
if [ -z "$MCP" ]; then
  asdlc_bb_mcp_check || exit 2
  [ "$BB_TRANSPORT" = rest ] || { echo "BB_TRANSPORT=mcp: run bb-pr-comment.sh --mcp-args, make the call it prints, then bb-pr-comment.sh --from-mcp" >&2; exit 2; }
  asdlc_need_bb
fi
if [ "$MCP" = from ]; then asdlc_bb_mcp_take "$(asdlc_bb_slot_pr "$PR")" pr_comment >/dev/null || exit 1; echo "Posted comment to PR $PR"; exit 0; fi

# --file: a regular file under plans/, reached without a symlink or a ../ step.
file_refuse() { echo "--file: $1" >&2; exit 2; }
if [ -n "$FILE" ]; then
  [ "${2:-}" = "" ] || { echo "--file and text are exclusive" >&2; exit 2; }
  asdlc_read_plans_file "$FILE" 32768 file_refuse
elif [ "${2:-}" != "" ]; then TEXT="$2"; else TEXT="$(cat)"; fi

# The marker rule (D-H5): judged on the first line only, and never echoed back.
FIRST="${TEXT%%$'\n'*}"
case "$FIRST" in
  "$ASDLC_PR_MARKER"*) ;;
  *) echo "refused: the comment's first line must start with \"${ASDLC_PR_MARKER}\"" >&2; exit 2 ;;
esac
case "$FIRST" in
  "$ASDLC_HR_PREFIX"*) [ -n "$RECORD" ] || { echo "refused: a \"${ASDLC_HR_PREFIX}\" comment is only posted by /asdlc:review-tour (--record)" >&2; exit 2; } ;;
esac

if [ "$MCP" = args ]; then
  asdlc_bb_mcp_open "$(asdlc_bb_slot_pr "$PR")" pr_comment "$(jq -nc --arg w "$BB_WORKSPACE" --arg r "$BB_REPO" --arg p "$PR" --arg t "$TEXT" '{workspace:$w, repo:$r, pr:$p, text:$t}')"
  exit 0
fi

asdlc_send_json bb POST "/repositories/${BB_WORKSPACE}/${BB_REPO}/pullrequests/${PR}/comments" \
  "$(jq -n --arg r "$TEXT" '{content:{raw:$r}}')" >/dev/null
echo "Posted comment to PR $PR"
