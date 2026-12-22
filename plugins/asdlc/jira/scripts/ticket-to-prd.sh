#!/usr/bin/env bash
# Turn one Jira ticket into a PRD markdown file for /asdlc:implement-prd. Prints the path.
# Usage: ticket-to-prd.sh <ISSUE-KEY> [--conf <file>] [--fixtures <dir>]
# Deprecated in 1.4.0; not used by jira-run; use jira-context.sh (scheduled for removal in 2.0.0).
# Exit codes: 0 written, prints the path; 1 a setup problem (no config, JIRA_BASE_URL unset or
# refused, JIRA_EMAIL or JIRA_TOKEN unset), no issue key, or Jira refused the call; 2 called from a
# plan worktree whose main checkout it cannot enter.
set -euo pipefail
echo "ticket-to-prd.sh is deprecated; jira-run uses jira-context.sh" >&2
. "$(dirname "$0")/lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
asdlc_init "$@"; set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
asdlc_need_jira
KEY="${1:?usage: ticket-to-prd.sh <ISSUE-KEY>}"
mkdir -p ./prds
OUT="./prds/${KEY}.md"

json=$(asdlc_get_json jira "/rest/api/2/issue/$KEY" \
  --data-urlencode "fields=summary,description,issuetype,labels,priority")

summary=$(jq -r '.fields.summary' <<<"$json")
type=$(jq -r '.fields.issuetype.name' <<<"$json")
# v2 returns description as text for most tickets. If your tickets use rich
# formatting and this comes out as JSON, re-fetch with expand=renderedFields
# and read .renderedFields.description instead.
desc=$(jq -r 'if (.fields.description|type)=="string" then .fields.description
              else "See ticket for full formatted description." end' <<<"$json")

{
  echo "# ${KEY}: ${summary}"
  echo
  echo "- Source: ${JIRA_BASE_URL}/browse/${KEY}"
  echo "- Type: ${type}"
  echo
  echo "## Description / Requirements"
  echo
  echo "${desc}"
  echo
  echo "## Acceptance criteria"
  echo
  echo "Treat any checklist items or \"AC:\" lines in the description above as required."
} > "$OUT"

echo "$OUT"
