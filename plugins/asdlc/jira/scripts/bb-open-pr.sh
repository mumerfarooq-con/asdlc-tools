#!/usr/bin/env bash
# Open a Bitbucket PR from <source-branch> into the target branch. Prints: "<pr_id> <pr_url>"
# (the id as asdlc_pr_id_ok takes it, the URL https://; an answer without them exits 1)
# Usage: bb-open-pr.sh [--description-file <path>] <source-branch> <title> [dest-branch]
#        (dest defaults to TARGET_BRANCH; the flag may stand anywhere among the arguments)
# --description-file reads the PR description from a regular file under plans/ (no symlinks, not empty, at
# most 32 KB); a bad file is refused (exit 2) before any request, so no PR opens without its description.
# Without the flag the PR opens with no description, as before.
# Over a Bitbucket MCP server (BB_TRANSPORT=mcp, see lib.sh and jira/mcp/bitbucket-<profile>.json):
#   bb-open-pr.sh --mcp-args [--description-file <path>] <source-branch> <title> [dest-branch]
#                                                                    # opens a request, prints the one call to make
#                                    (the profile's optional {description} placeholder takes the file text)
#   bb-open-pr.sh --from-mcp <source-branch>                         # prints "<pr_id> <pr_url>" from the capture
#   (the request lives in plans/.mcp/bb/open-<branch slug>@<session>/, this session's own slot, so --from-mcp
#   names the same source branch, from the same session)
# Auth: BB_AUTH=bearer (default; workspace/repo access tokens and user API tokens)
#       or BB_AUTH=basic with BITBUCKET_EMAIL, for personal API tokens Bearer rejects.
# Exit codes: 0 the PR opened and "<pr_id> <pr_url>" printed (REST, --from-mcp), or the request opened
# and its call printed (--mcp-args); 1 a setup problem (no config, BB_WORKSPACE or BB_REPO unset or
# refused, BITBUCKET_TOKEN unset, or BITBUCKET_EMAIL with BB_AUTH=basic), no source branch or title, no
# dest branch and TARGET_BRANCH empty, Bitbucket refused the call, its answer has no usable PR id or
# https:// URL (the PR may be open: check before opening another), the MCP request could not be
# written, or (--from-mcp) no valid capture, or BB_TRANSPORT is not mcp; 2 refused before any request:
# a bad --description-file (or one whose text looks like a secret), --description-file with --from-mcp, no branch given to --from-mcp, a branch
# that gives no slot name, BB_TRANSPORT not rest (REST) or not mcp (--mcp-args) or not valid, no Claude
# Code session, an MCP server or profile that is not usable, or run from a plan worktree whose main
# checkout cannot be entered.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
asdlc_init "$@"; set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
MCP=""; DESC_FILE=""; POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --mcp-args) MCP=args; shift ;;
    --from-mcp) MCP=from; shift ;;
    --description-file) [ $# -ge 2 ] || { echo "--description-file needs a path under plans/" >&2; exit 2; }; DESC_FILE="$2"; shift 2 ;;
    *)          POS+=("$1"); shift ;;
  esac
done
set -- ${POS[@]+"${POS[@]}"}
if [ "$MCP" = from ]; then
  [ -z "$DESC_FILE" ] || { echo "--description-file belongs to --mcp-args, not --from-mcp" >&2; exit 2; }
  [ -n "${1:-}" ] || { echo "usage: bb-open-pr.sh --from-mcp <source-branch> (the branch given to --mcp-args)" >&2; exit 2; }
  SLOT="$(asdlc_bb_slot_open "$1")" || exit 2
  asdlc_bb_mcp_take "$SLOT" open_pr || exit 1; exit 0
fi
# The description file is read before any request, so a bad one never opens a PR without a description.
desc_refuse() { echo "--description-file: $1" >&2; exit 2; }
DESC=""
if [ -n "$DESC_FILE" ]; then asdlc_read_plans_file "$DESC_FILE" 32768 desc_refuse; DESC="$TEXT"
  # Scan the text that will be sent (not the file again).
  hits="$(printf '%s\n' "$DESC" | asdlc_secret_count /dev/stdin)"   # no temp copy of the text
  if [ "${hits:-0}" -gt 0 ]; then desc_refuse "the text looks like it holds a secret; nothing was sent"; fi
fi
if [ -z "$MCP" ]; then
  asdlc_bb_mcp_check || exit 2
  [ "$BB_TRANSPORT" = rest ] || { echo "BB_TRANSPORT=mcp: run bb-open-pr.sh --mcp-args, make the call it prints, then bb-open-pr.sh --from-mcp" >&2; exit 2; }
  asdlc_need_bb
fi
SRC="${1:?usage: bb-open-pr.sh <source-branch> <title> [dest-branch]}"
TITLE="${2:?title required}"
DEST="${3:-$TARGET_BRANCH}"
[ -n "$DEST" ] || asdlc_die "pass a dest branch or set TARGET_BRANCH in $ASDLC_CONF_FILE"

if [ "$MCP" = args ]; then
  if [ -n "$DESC_FILE" ]; then
    asdlc_bb_mcp_check || exit 2
    grep -q '{description}' "$BBM_PROFILE_FILE" 2>/dev/null || echo "profile has no {description}; the PR opens without one" >&2
  fi
  SLOT="$(asdlc_bb_slot_open "$SRC")" || exit 2
  asdlc_bb_mcp_open "$SLOT" open_pr "$(jq -nc --arg w "$BB_WORKSPACE" --arg r "$BB_REPO" --arg t "$TITLE" --arg s "$SRC" --arg d "$DEST" --arg desc "$DESC" \
    '{workspace:$w, repo:$r, title:$t, source:$s, dest:$d, description:$desc}')"
  exit 0
fi

body=$(jq -n --arg t "$TITLE" --arg s "$SRC" --arg d "$DEST" --arg desc "$DESC" --argjson hasdesc "$([ -n "$DESC_FILE" ] && echo true || echo false)" \
  '{title:$t, source:{branch:{name:$s}}, destination:{branch:{name:$d}}, close_source_branch:true}
   + (if $hasdesc then {description:$desc} else {} end)')

resp=$(asdlc_send_json bb POST "/repositories/${BB_WORKSPACE}/${BB_REPO}/pullrequests" "$body")

# The id is printed only when it is one the other scripts take (asdlc_pr_id_ok, as the capture hook
# checks the MCP answer), and the URL only when it is https:// with no whitespace.
pid="$(jq -r '.id // empty | tostring' <<<"$resp" 2>/dev/null)" || pid=""
purl="$(jq -r '.links.html.href // empty | strings' <<<"$resp" 2>/dev/null)" || purl=""
if ! asdlc_pr_id_ok "$pid" || ! [[ $purl =~ ^https://[^[:space:]]+$ ]]; then
  asdlc_die "Bitbucket answered without a usable PR id and URL; the PR may be open: check the repo's pull requests before opening another"
fi
echo "$pid $purl"
