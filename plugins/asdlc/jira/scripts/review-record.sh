#!/usr/bin/env bash
# The human-review record store. No network. Only /asdlc:review-tour writes records, and only for
# hunks the user answered. The record is an honesty aid, not a security control: a model could forge it.
# Usage:
#   review-record.sh add <KEY> <PR_ID> <sha40> <path:start-end>[=<outcome>]...
#       appends one JSON line to plans/<KEY>/human-review.jsonl, writes the PR comment text to
#       plans/<KEY>/human-review.comment.md and prints that path (post it: bb-pr-comment.sh --record --file)
#       <outcome> is match, partly, mismatch, mismatch-code or mismatch-reader; give one to every hunk or to none.
#       With outcomes the JSON line gains "outcomes" (an array parallel to "hunks"; "hunks" stays plain). Each add
#       writes one review_tour ledger event (counts only; has_outcomes 0 or 1). The comment text never carries the outcomes.
#   review-record.sh last <KEY> [<PR_ID>]   prints the sha of the newest record (for that PR), or nothing
#   review-record.sh parse-comment          reads one comment body on stdin; prints the sha if its first
#                                           line is "[asdlc] Human review: hunks <h>, ... at <sha40>", else exit 1
# Exit codes: 0 done (add: the record written and the comment path printed; last: the sha printed,
# or nothing when there is no record; parse-comment: the sha printed); 1 parse-comment: the first line
# is not a human-review record; 2 refused, nothing written: no or unknown verb, a missing argument, a
# bad key, PR id (not a plain number: no leading zero, at most 18 digits), sha or hunk, an unknown outcome,
# outcomes on some hunks and not on others, a symbolic link
# in plans/<KEY> or at a record file, or run from a plan worktree whose main checkout cannot be entered.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$ASDLC_SHARED_SCRIPTS/ledger-lib.sh"   # asdlc_ledger: one local run-ledger line per tour record (never prints)
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)

die2() { echo "review-record: $*" >&2; exit 2; }
# asdlc_need_key and asdlc_need_dir (review-lib.sh) report through die2.
SHA_RE='^[0-9a-f]{40}$'
case "${1:-}" in
  add)
    shift
    KEY="${1:-}"; PR="${2:-}"; SHA="${3:-}"; shift 3 2>/dev/null || die2 "usage: review-record.sh add <KEY> <PR_ID> <sha40> <path:start-end>[=outcome]..."
    asdlc_need_key "$KEY"
    asdlc_pr_id_ok "$PR" || die2 "PR id must be a number (digits, no leading zero, at most 18)"
    [[ $SHA =~ $SHA_RE ]] || die2 "sha must be 40 lowercase hex characters"
    [ $# -gt 0 ] || die2 "give at least one hunk (path:start-end)"
    # An argument has an outcome only when it ends in :<n>-<n>=<outcome>; anything else is a plain hunk as before.
    OUT_RE='^(.+:[0-9]+-[0-9]+)=(match|partly|mismatch|mismatch-code|mismatch-reader)$'
    HUNKS=(); OUTS=(); n_out=0
    for h in "$@"; do
      if [[ $h =~ $OUT_RE ]]; then HUNKS+=("${BASH_REMATCH[1]}"); OUTS+=("${BASH_REMATCH[2]}"); n_out=$((n_out + 1))
      else HUNKS+=("$h"); fi
    done
    for h in "${HUNKS[@]}"; do asdlc_valid_hunk "$h" || die2 "bad hunk '$(printf '%s' "$h" | tr -cd '[:print:]')': want path:start-end[=outcome], a relative path with no '..', no leading '-', no spaces or commas"; done
    [ "$n_out" -eq 0 ] || [ "$n_out" -eq "${#HUNKS[@]}" ] || die2 "give an outcome to every hunk or to none"
    D="$(asdlc_need_dir "$KEY")"
    mkdir -p "$D"
    for f in "$D/human-review.jsonl" "$D/human-review.comment.md"; do [ ! -L "$f" ] || die2 "$f is a symlink"; done
    if [ "$n_out" -gt 0 ]; then
      jq -nc --argjson pr "$PR" --arg sha "$SHA" --argjson at "$(date +%s)" --argjson o "$(printf '%s\n' "${OUTS[@]}" | jq -Rsc 'split("\n")[:-1]')" \
        '{v:1, pr:$pr, sha:$sha, hunks:$ARGS.positional, outcomes:$o, at:$at}' --args "${HUNKS[@]}" >> "$D/human-review.jsonl"
    else
      jq -nc --argjson pr "$PR" --arg sha "$SHA" --argjson at "$(date +%s)" \
        '{v:1, pr:$pr, sha:$sha, hunks:$ARGS.positional, at:$at}' --args "${HUNKS[@]}" >> "$D/human-review.jsonl"
    fi
    list=""; for h in "${HUNKS[@]}"; do list="${list:+$list, }$h"; done
    printf '%s hunks %s at %s\nReviewed in /asdlc:review-tour. This record is written by the reviewer'"'"'s own tooling.\n' \
      "$ASDLC_HR_PREFIX" "$list" "$SHA" > "$D/human-review.comment.md"
    echo "$D/human-review.comment.md"
    if asdlc_ledger_on; then
      c_m=0; c_p=0; c_mc=0; c_mr=0; c_mu=0
      for o in ${OUTS[@]+"${OUTS[@]}"}; do
        case "$o" in match) c_m=$((c_m + 1)) ;; partly) c_p=$((c_p + 1)) ;; mismatch-code) c_mc=$((c_mc + 1)) ;;
          mismatch-reader) c_mr=$((c_mr + 1)) ;; mismatch) c_mu=$((c_mu + 1)) ;; esac
      done
      asdlc_ledger review_tour id="$KEY" hunks="${#HUNKS[@]}" match="$c_m" partly="$c_p" mismatch_code="$c_mc" \
        mismatch_reader="$c_mr" mismatch="$c_mu" has_outcomes="$([ "$n_out" -gt 0 ] && echo 1 || echo 0)"
    fi
    ;;
  last)
    KEY="${2:-}"; PR="${3:-}"
    asdlc_need_key "$KEY"
    [ -z "$PR" ] || asdlc_pr_id_ok "$PR" || die2 "PR id must be a number (digits, no leading zero, at most 18)"
    D="$(asdlc_need_dir "$KEY")"
    [ -f "$D/human-review.jsonl" ] || exit 0
    # Newest = last line. Lines that don't parse, or lack a 40-hex sha, are skipped.
    jq -Rr --arg pr "${PR:-}" 'fromjson? | select(type == "object" and (.sha | type) == "string" and (.sha | test("^[0-9a-f]{40}$")))
        | select($pr == "" or ((.pr | tostring) == $pr)) | .sha' "$D/human-review.jsonl" | tail -n 1
    ;;
  parse-comment)
    IFS= read -r line || [ -n "$line" ] || exit 1
    line="${line%$'\r'}"
    re="^\\[asdlc\\] Human review: hunks .+ at ([0-9a-f]{40})\$"
    [[ $line =~ $re ]] || exit 1
    printf '%s\n' "${BASH_REMATCH[1]}"
    ;;
  *) echo "usage: review-record.sh add|last|parse-comment ..." >&2; exit 2 ;;
esac
