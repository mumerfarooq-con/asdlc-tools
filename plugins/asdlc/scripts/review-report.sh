#!/usr/bin/env bash
# Reads the "## Human must read" section of a review report (the chair's canonical report or the
# solo reviewer's) and prints what it says as one JSON object. Never prints a row's "why" text:
# that is free text a reviewer may have copied from the PR.
#
# Usage:
#   review-report.sh must-read <report> [--diff <base> <head>]
# Prints {tier, reasons:[...], rows:[{n, file, start, end, reason}], skim, warnings:[...]}:
#   tier     high | normal | skim
#   reasons  the distinct reasons other than "other", in row order
#   skim     "docs-only" | "tests-only" | null
# The section is the heading "## Human must read", a line "Risk tier: high|normal|skim", then
# a table "| # | Hunk | Reason | Why a human must read it |" of at most 5 rows. Hunk is
# path:start-end (path:line is read as line-line). Reason is one of: migration authz irreversible billing infra concurrency
# api-contract env-config other. The tier is high if any row has a reason other than "other",
# normal if every row is "other", skim with no rows and a line "Skim OK: docs-only|tests-only".
# --diff checks the tier against the merge-base diff of <base>..<head>, names as git prints them
# with --no-renames (a rename out of code shows the old path) and core.quotepath off (a path git
# still quotes, with a quote, a backslash or a control byte, is never a doc). Any changed path that is not a doc or
# a test turns skim into normal (with a warning). A diff that changes only docs turns high or normal
# into skim, with skim "docs-only", no rows and a warning; a diff that cannot be read leaves them.
# A doc here is a file ending in .md, .rst or .adoc, except CLAUDE.md, CLAUDE.local.md, AGENTS.md and GEMINI.md, anything under .claude/, .github/, .cursor/, .windsurf/, .clinerules/, .kiro/, .continue/, .asdlc/, commands/, agents/, skills/, hooks/ or prompts/, docs/review-checklist.md, docs/threat-checklist.md, and the project's access-rules and known-traps files.
# Those two paths are ACCESS_RULES_PATH and KNOWN_TRAPS_PATH in .asdlc/jira.conf at <head> (a regular
# file there, else the defaults docs/access-rules.md and docs/known-traps.md). Paths are compared
# ignoring case. The config is read by asdlc_conf_values_at in lib.sh; a config there that cannot be read
# fails closed: no path counts as a doc, and a warning says so. A path that is a symbolic link or a
# submodule at the base or the head is never a doc, and neither is a line of the diff that cannot be read. A test is a path under tests/, test/ or
# __tests__/, or a file test_*, *_test.*, *.test.* or *.spec.*.
# Exit codes: 0 the JSON was printed. 3 fails closed, with {tier:"high", warnings:[...]}, when the
# report or section is missing, has more than 5 rows, an unknown reason, a malformed hunk, or a tier
# the rows contradict. 2 bad usage, a ref starting with '-', jq missing, or called from a plan
# worktree whose main checkout it cannot enter. Needs jq.
set -euo pipefail

MAX_ROWS=5
REASONS=" migration authz irreversible billing infra concurrency api-contract env-config other "

usage() { echo "usage: review-report.sh must-read <report> [--diff <base> <head>]" >&2; exit 2; }
command -v jq >/dev/null || { echo "review-report.sh: jq is required" >&2; exit 2; }
. "$(dirname "$0")/../jira/scripts/lib.sh"   # asdlc_conf_defaults/_parse; review-lib.sh (asdlc_valid_hunk), worktree-lib.sh
. "$(dirname "$0")/ledger-lib.sh"             # asdlc_ledger: one local run-ledger line per tier (never prints)
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)

# The ledger's id: the report's name without pr-review- and .md (empty for any other name: no event).
ledger_id() {
  local b="${report-}"; b="${b##*/}"
  case "$b" in pr-review-?*.md) b="${b#pr-review-}"; printf '%s' "${b%.md}" ;; esac
}

# Fail closed: print the high-tier object with one warning and exit 3.
fail() {
  if [ "${ASDLC_LEDGER_NESTED-}" != 1 ] && asdlc_ledger_on; then asdlc_ledger review_tier id="$(ledger_id)" tier=high rows=0 warnings=1 exit=3; fi
  jq -nc --arg w "$1" '{tier: "high", reasons: [], rows: [], skim: null, warnings: [$w]}'
  exit 3
}

trim() { local x="$1"; x="${x#"${x%%[![:space:]]*}"}"; x="${x%"${x##*[![:space:]]}"}"; printf '%s' "$x"; }
# A value wrapped in backticks (models like them) is read without them.
unquote() { local x; x="$(trim "$1")"; case "$x" in \`*\`) x="${x#\`}"; x="${x%\`}" ;; esac; printf '%s' "$x"; }

[ "${1:-}" = must-read ] || usage
shift
[ $# -ge 1 ] || usage
report="$1"; shift
base=""; head=""; want_diff=0
if [ $# -gt 0 ]; then
  [ $# -eq 3 ] && [ "$1" = --diff ] || usage
  want_diff=1; base="$2"; head="$3"
  case "$base" in -*) echo "review-report.sh: invalid base ref: must not start with '-'" >&2; exit 2 ;; esac
  case "$head" in -*) echo "review-report.sh: invalid head ref: must not start with '-'" >&2; exit 2 ;; esac
fi

[ -f "$report" ] && [ -r "$report" ] || fail "report not found"
# Strip CRs so a CRLF report reads the same.
text="$(tr -d '\r' < "$report")"
heads="$(printf '%s\n' "$text" | grep -c '^## Human must read[[:space:]]*$' || true)"
[ "$heads" -ge 1 ] || fail "no '## Human must read' section"
[ "$heads" -eq 1 ] || fail "more than one '## Human must read' section"
# awk reads to the end (no early exit), so a large report never fails the printf under pipefail.
section="$(printf '%s\n' "$text" | awk '
  f && /^## / {f=0; done=1}
  f {print}
  /^## Human must read[ \t]*$/ && !done {f=1}')"

tiers="$(printf '%s\n' "$section" | grep -c '^Risk tier:' || true)"
[ "$tiers" -eq 1 ] || fail "want exactly one 'Risk tier:' line, found $tiers"
tier="$(trim "$(printf '%s\n' "$section" | sed -n 's/^Risk tier:[[:space:]]*//p')")"
case "$tier" in high|normal|skim) ;; *) fail "unknown risk tier" ;; esac
skim=""
skims="$(printf '%s\n' "$section" | grep -c '^Skim OK:' || true)"
if [ "$skims" -gt 0 ]; then
  [ "$skims" -eq 1 ] || fail "more than one 'Skim OK:' line"
  skim="$(trim "$(printf '%s\n' "$section" | sed -n 's/^Skim OK:[[:space:]]*//p')")"
  case "$skim" in docs-only|tests-only) ;; *) fail "'Skim OK:' must say docs-only or tests-only" ;; esac
fi

# Table rows: lines starting with '|'; the header and the |---| separator are skipped.
rows_tsv=""; nrows=0; has_non_other=0; reasons=""
# path:start-end, or path:line (a one-line hunk, read as line-line: models sometimes write it).
line_re='^(.+):([0-9]+)$'
while IFS= read -r line; do
  case "$line" in '|'*) ;; *) continue ;; esac
  IFS='|' read -r _ n hunk reason _ <<EOT
$line
EOT
  n="$(trim "$n")"
  case "$n" in '#') continue ;; esac
  if [[ $n =~ ^:?-+:?$ ]]; then continue; fi
  nrows=$((nrows + 1))
  [ "$nrows" -le "$MAX_ROWS" ] || fail "more than $MAX_ROWS rows"
  [[ $n =~ ^[0-9]{1,3}$ ]] || fail "row $nrows: the # column is not a number"
  hunk="$(unquote "$hunk")"; reason="$(unquote "$reason")"
  if [[ $hunk =~ $line_re ]]; then hunk="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}-${BASH_REMATCH[2]}"; fi
  if ! asdlc_valid_hunk "$hunk"; then
    case "$HUNK_ERR" in
      form) fail "row $nrows: malformed hunk (want path:start-end)" ;;
      range) fail "row $nrows: malformed hunk range" ;;
      *) fail "row $nrows: malformed hunk path" ;;
    esac
  fi
  file="$HUNK_PATH"; start="$HUNK_START"; end="$HUNK_END"
  case "$REASONS" in *" $reason "*) ;; *) fail "row $nrows: unknown reason" ;; esac
  if [ "$reason" != other ]; then
    has_non_other=1
    case " $reasons " in *" $reason "*) ;; *) reasons="$reasons $reason" ;; esac
  fi
  rows_tsv="$rows_tsv$n	$file	$start	$end	$reason
"
done <<EOS
$section
EOS

# The tier must agree with the rows.
case "$tier" in
  skim)   [ "$nrows" -eq 0 ] || fail "tier skim but the table has rows"
          [ -n "$skim" ] || fail "tier skim needs a 'Skim OK: docs-only|tests-only' line" ;;
  high)   [ "$has_non_other" -eq 1 ] || fail "tier high but no row has a reason other than 'other'" ;;
  normal) [ "$nrows" -gt 0 ] && [ "$has_non_other" -eq 0 ] || fail "tier normal needs rows that are all 'other'" ;;
esac
if [ "$tier" != skim ] && [ -n "$skim" ]; then fail "a 'Skim OK:' line with tier $tier"; fi

# The access-rules and known-traps paths, lower-cased: from .asdlc/jira.conf at <head> when it is a
# regular file there (its first 64 KB, up to the last whole line, parsed, never sourced), else the defaults. Read once, when a
# path first gets that far in doc_path.
conf_read=0; conf_failed=0; conf_warn=""
head_conf_paths() {
  local st=0 v
  conf_read=1
  v="$(asdlc_conf_values_at "$head" ACCESS_RULES_PATH KNOWN_TRAPS_PATH)" || st=$?
  if [ "$st" -ge 2 ]; then
    conf_failed=1
    conf_warn="the config at the head could not be read: no path counts as a doc"
    return 0
  fi
  local a="" t=""
  { IFS= read -r a || :; IFS= read -r t || :; } <<EOF_CONF
$v
EOF_CONF
  ACCESS_LC="$(lc_path "$a")"; TRAPS_LC="$(lc_path "$t")"
}
lc_path() { local p="$1"; while [ "${p#./}" != "$p" ]; do p="${p#./}"; done; printf '%s' "$p" | LC_ALL=C tr 'A-Z' 'a-z'; }

# doc_path <path, lower-cased>: 0 when the path is a doc by the rule in the header. Markdown that
# acts as code or config (instructions, commands, prompts, checklists, the rules files) is not.
doc_path() {
  case "$1" in *.md|*.rst|*.adoc) ;; *) return 1 ;; esac
  case "/$1" in */claude.md|*/claude.local.md|*/agents.md|*/gemini.md) return 1 ;; esac
  case "/$1" in */.claude/*|*/.github/*|*/.cursor/*|*/.windsurf/*|*/.clinerules/*|*/.kiro/*|*/.continue/*) return 1 ;; esac
  case "/$1" in */.asdlc/*|*/commands/*|*/agents/*|*/skills/*|*/hooks/*|*/prompts/*) return 1 ;; esac
  case "$1" in docs/review-checklist.md|docs/threat-checklist.md) return 1 ;; esac
  [ "$conf_read" -eq 1 ] || head_conf_paths
  [ "$conf_failed" -eq 0 ] || return 1
  case "$1" in "$ACCESS_LC"|"$TRAPS_LC") return 1 ;; esac
  return 0
}
# test_path <path as git prints it>: 0 when the path is a test.
test_path() {
  case "$1" in tests/*|*/tests/*|test/*|*/test/*|__tests__/*|*/__tests__/*) return 0 ;; esac
  case "${1##*/}" in test_*|*_test.*|*.test.*|*.spec.*) return 0 ;; esac
  return 1
}

# plain_modes <raw diff line>: 0 when the line reads ":<mode> <mode> <sha> <sha> <status>\t<path>" and
# each mode is a regular file or none (000000): a symbolic link (120000) or a submodule (160000) is not.
plain_modes() {
  local meta="${1%%$'\t'*}" m1 m2
  [ "$meta" != "$1" ] || return 1
  case "$meta" in :*) ;; *) return 1 ;; esac
  meta="${meta#:}"; m1="${meta%% *}"; meta="${meta#* }"; m2="${meta%% *}"
  case "$m1" in 000000|100644|100755) ;; *) return 1 ;; esac
  case "$m2" in 000000|100644|100755) ;; *) return 1 ;; esac
}

warnings=""   # one warning per line
if [ "$want_diff" -eq 1 ]; then
  diff_ok=0; mb=""; files=""
  # --raw for the modes; core.quotepath off, so a non-ASCII path is judged by its real name.
  if mb="$(git merge-base "$base" "$head" 2>/dev/null)" \
     && files="$(git -c core.quotepath=false diff --raw --no-renames "$mb" "$head" 2>/dev/null)"; then
    diff_ok=1
  fi
  nfiles=0; all_docs=1; docs_or_tests=1
  if [ "$diff_ok" -eq 1 ]; then
    lower="$(printf '%s\n' "$files" | LC_ALL=C tr 'A-Z' 'a-z')"
    while IFS= read -r raw && IFS= read -r lraw <&3; do
      [ -n "$raw" ] || continue
      nfiles=$((nfiles + 1))
      f="${raw#*$'\t'}"; lf="${lraw#*$'\t'}"
      plain_modes "$raw" && doc_path "$lf" && continue
      all_docs=0
      [ "$tier" = skim ] || break   # high or normal: one path that is not a doc settles it
      test_path "$f" || { docs_or_tests=0; break; }
    done <<EOF2 3<<EOF3
$files
EOF2
$lower
EOF3
  fi
  if [ "$tier" = skim ]; then
    # Fail closed: a skim claim that can't be checked, or that the diff contradicts, is "normal".
    if [ "$diff_ok" -eq 0 ]; then
      warnings="the report says skim ($skim) but the diff could not be checked"
    elif [ "$docs_or_tests" -eq 0 ]; then
      warnings="the report says skim ($skim) but the diff changes a path that is not docs or tests"
    fi
    if [ -n "$warnings" ]; then tier=normal; skim=""; fi
  elif [ "$diff_ok" -eq 1 ] && [ "$nfiles" -gt 0 ] && [ "$all_docs" -eq 1 ]; then
    # Only docs changed: the tier is skim whatever the report says (high or normal).
    warnings="the report says $tier but the diff changes only docs: tier skim"
    tier=skim; skim=docs-only; rows_tsv=""; reasons=""
  fi
fi

if [ -n "$conf_warn" ]; then warnings="${warnings:+$warnings
}$conf_warn"; fi
reasons_json="$(printf '%s\n' $reasons | jq -R . | jq -sc 'map(select(. != ""))')"
rows_json="$(printf '%s' "$rows_tsv" | jq -Rnc '[inputs | select(. != "") | split("\t")
  | {n: (.[0] | tonumber), file: .[1], start: (.[2] | tonumber), end: (.[3] | tonumber), reason: .[4]}]')"
warn_json="$(printf '%s' "$warnings" | jq -Rnc '[inputs | select(. != "")]')"
if [ "${ASDLC_LEDGER_NESTED-}" != 1 ] && asdlc_ledger_on; then
  lrows="$(printf '%s' "$rows_tsv" | grep -c . || true)"; lwarn="$(printf '%s' "$warnings" | grep -c . || true)"
  asdlc_ledger review_tier id="$(ledger_id)" tier="$tier" reasons="$(printf '%s' "${reasons# }" | tr ' ' ',')" rows="${lrows-}" skim="${skim-}" warnings="${lwarn-}" exit=0
fi
jq -nc --arg tier "$tier" --arg skim "$skim" --argjson reasons "$reasons_json" \
  --argjson rows "$rows_json" --argjson warnings "$warn_json" \
  '{tier: $tier, reasons: $reasons, rows: $rows, skim: (if $skim == "" then null else $skim end), warnings: $warnings}'
