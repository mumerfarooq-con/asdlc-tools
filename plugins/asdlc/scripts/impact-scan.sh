#!/usr/bin/env bash
# Impact scan for the planner: where else are the things this change touches used?
#   impact-scan.sh <ID> [--conf <file>] [--reset]     (run from the repo root)
# Reads ./plans/<ID>/terms.txt (one term per line; blank and # lines ignored), searches the repo
# (and IMPACT_EXTRA_PATHS, read-only) for each term as a fixed, whole word, and rewrites
# ./plans/<ID>/impact.md. Every run also copies the plan template to
# ./plans/<ID>/plan-template.md, so the planner reads it from inside the repo (subagents may not
# be allowed to read the plugin dir). At most two passes per plan (the planner may add terms after
# reading the first hits); --reset starts again at pass 1 for a re-plan. Works with no .asdlc/jira.conf.
# The search is impact-core.sh (shared with the ovo plugin; a link next to this script): this
# wrapper owns the config, the plans/<ID>/ paths, the root-only excludes and the template copy.
# The header also names the known traps and access-rules entries that share a term or a sensitive topic with
# the change ("Known traps matched:", "Access rules matched:", from learn_match) and the topics that count as
# access ("Access topics:"). A file that is missing, a refused path or a matcher failure is said in that line
# and never stops the scan.
# Uses ripgrep when a real rg binary is on PATH, else grep; ASDLC_IMPACT_NO_RG=1 forces grep.
# Both give the same output for the same tree. ASDLC_IMPACT_NOW overrides the timestamp (tests).
# Exit codes: 0 written; 2 bad input or refused (usage, a bad ID, no terms.txt, bad term, no terms,
# third pass, plugin template missing, or called from a plan worktree whose main checkout it cannot
# enter) or a failed search (nothing written): impact-core.sh's code is passed on. 1 only when
# --conf or --fixtures has no value, or --fixtures names no directory (lib.sh).
set -euo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ASDLC_CONF_OPTIONAL=1
# shellcheck source=../jira/scripts/lib.sh
. "$HERE/jira/scripts/lib.sh"
# shellcheck source=learn-lib.sh
. "$HERE/scripts/learn-lib.sh"
# shellcheck source=ledger-lib.sh
. "$HERE/scripts/ledger-lib.sh"

# Skipped only at the root being searched (a nested src/plans is real code). .ovo holds the ovo
# plugin's reports. .worktrees holds the plan worktrees of parallel builds (run-state.sh start-branch):
# other checkouts of this repository, which would otherwise be scanned again under .worktrees/<id>/.
ALWAYS_EXCLUDE="plans prds .asdlc .ovo .worktrees"

reset=0
args=()
for a in "$@"; do
  case "$a" in --reset) reset=1 ;; *) args+=("$a") ;; esac
done
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
asdlc_init ${args[@]+"${args[@]}"}
set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
id="${1:-}"
[ -n "$id" ] || { echo "usage: impact-scan.sh <ID> [--conf <file>] [--reset]" >&2; exit 2; }
[ $# -eq 1 ] || { echo "impact-scan.sh: unexpected argument '$2'" >&2; exit 2; }
if ! [[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  echo "impact-scan.sh: refusing: ID must match [A-Za-z0-9][A-Za-z0-9._-]*" >&2; exit 2
fi

top="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
dir="plans/$id"
terms_file="$dir/terms.txt"
out="$dir/impact.md"
tpl_src="$HERE/templates/plan.md"
tpl_out="$dir/plan-template.md"
[ -f "$tpl_src" ] || { echo "impact-scan.sh: plan template $tpl_src not found (broken plugin install?)" >&2; exit 2; }
[ -f "$terms_file" ] || { echo "impact-scan.sh: $terms_file not found (the planner writes it first)" >&2; exit 2; }

# The built-in topics plus the project's own; a bad project word is warned about and left out, and never
# stops the scan.
topics="$(asdlc_topics)" || true
present() { if [ -f "$1" ]; then echo present; else echo missing; fi; }

# The path rule (learn-lib.sh) for both keys: a refused value is shown as refused, never read, and the
# default is not used in its place. Two keys naming the same file are both refused.
a_ok=1; t_ok=1
learn_path_ok "$ACCESS_RULES_PATH" "$top" || a_ok=0
learn_path_ok "$KNOWN_TRAPS_PATH" "$top" || t_ok=0
if [ "$a_ok" -eq 1 ] && [ "$t_ok" -eq 1 ]; then
  s=0; learn_paths_ok "$ACCESS_RULES_PATH" "$KNOWN_TRAPS_PATH" "$top" || s=$?
  [ "$s" -eq 0 ] || { a_ok=0; t_ok=0; }
fi
state() {  # <ok 1|0> <path> -> "<path> (present|missing|refused)"; a refused value is untrusted text
  if [ "$1" -eq 1 ]; then printf '%s (%s)' "$2" "$(present "$top/$2")"
  else printf '%s (refused)' "$(printf '%s' "$2" | LC_ALL=C tr -cd '[:print:]' | cut -c1-80)"; fi
}

# One "matched" header line. learn_match lists at most 20 entries then "(+n more)"; a heading is shown
# cleaned (no ; or |, 80 bytes at most), which is display only.
match_line() {  # <label> <ok 1|0> <doc> <terms> <topics> traps|access <separator>
  local label="$1" ok="$2" doc="$3" sep="$7" m rc=0 k kind what txt="" more=""
  if [ "$ok" -ne 1 ]; then printf '%s: (path refused)' "$label"; return 0; fi
  if [ ! -f "$top/$doc" ]; then printf '%s: (file missing)' "$label"; return 0; fi
  m="$(learn_match "$4" "$5" "$top/$doc" "$6" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then printf '%s: (could not be read)' "$label"; return 0; fi
  while IFS=$'\t' read -r k kind what; do
    [ -n "$k" ] || continue
    case "$k" in "(+"*) more=" $k"; continue ;; esac
    k="$(printf '%s' "$k" | tr -cd '[:print:]' | tr -d ';|' | cut -c1-80)"
    [ "$kind" != "topic" ] || what="topic $what"
    txt="$txt${txt:+$sep}$k ($what)"
  done <<<"$m"
  printf '%s: %s%s' "$label" "${txt:-none}" "$more"
}
traps_line="$(match_line "Known traps matched" "$t_ok" "$KNOWN_TRAPS_PATH" "$terms_file" "$topics" traps ", ")"
access_line="$(match_line "Access rules matched" "$a_ok" "$ACCESS_RULES_PATH" "$terms_file" "$topics" access "; ")"
project_topics="$(asdlc_topics project 2>/dev/null)" || true
access_topics="access, permission"
while IFS= read -r w; do [ -n "$w" ] && access_topics="$access_topics, $w"; done < <(asdlc_split_csv "$project_topics")

core=("$HERE/scripts/impact-core.sh" --prog impact-scan.sh --id "$id" --terms "$terms_file" --out "$out" --top "$top"
  --hint "an unreadable file or directory? add it to IMPACT_EXCLUDE, keeping the defaults"
  --label also=IMPACT_EXTRA_PATHS --label sensitive-paths=REVIEW_COUNCIL_PATHS --label sensitive-words=SENSITIVE_TOPICS
  --sensitive-paths "$REVIEW_COUNCIL_PATHS" --sensitive-words "$topics"
  --header-line "$(printf 'Access rules: %s | Known traps: %s' "$(state "$a_ok" "$ACCESS_RULES_PATH")" "$(state "$t_ok" "$KNOWN_TRAPS_PATH")")"
  --header-line "$traps_line" --header-line "$access_line" --header-line "Access topics: $access_topics")
for x in $ALWAYS_EXCLUDE; do core+=(--always-exclude "$x"); done
while IFS= read -r x; do [ -n "$x" ] && core+=(--exclude "$x"); done < <(asdlc_split_csv "$IMPACT_EXCLUDE")
while IFS= read -r p; do [ -n "$p" ] && core+=(--also "$p"); done < <(asdlc_split_csv "$IMPACT_EXTRA_PATHS")
[ "$reset" -eq 0 ] || core+=(--reset)
[ "${ASDLC_IMPACT_NO_RG:-0}" != "1" ] || core+=(--no-rg)
[ -z "${ASDLC_IMPACT_NOW:-}" ] || core+=(--now "$ASDLC_IMPACT_NOW")
done_line="$("${core[@]}")" || exit $?
# The run ledger (1.28.0): "pass <n>, <m> term(s) -> <out>" -> pass and terms; a line of another shape drops the event.
lg_p="${done_line#pass }"; lg_p="${lg_p%%,*}"; lg_t="${done_line#*, }"; lg_t="${lg_t%% *}"
asdlc_ledger impact_scan "id=${id-}" "pass=${lg_p-}" "terms=${lg_t-}"

# The template copy, only after the scan succeeded.
ttmp=""
trap '[ -z "$ttmp" ] || rm -f "$ttmp"' EXIT
ttmp="$(mktemp "$dir/.template.XXXXXX")"
cat "$tpl_src" > "$ttmp"
mv "$ttmp" "$tpl_out"; ttmp=""
echo "impact-scan: $done_line (+ $tpl_out)"
