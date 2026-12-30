#!/usr/bin/env bash
# Writes the description of the pull request that /asdlc:jira-run opens: plans/<KEY>/pr-description.md.
# Deterministic and offline (no network call): it is built from the plan, its Progress log and a git
# diff summary, so the orchestrator never writes prose and never reads ticket text. It prints one line
# and never the plan's or the file's text.
#
# Usage: pr-description.sh <plan> <base> <head>
#   <base> and <head> are refs (no leading '-'); the diff summary is merge-base(<base>, <head>)..<head>.
# Output: pr-description: <path> bytes=<n> tasks=<n> tests=<n>
#   tasks = tasks of this slice; tests = how many of them have TEST PASS as their last verdict.
# The file, in this order: "<KEY>: <JIRA_BASE_URL>/browse/<KEY>" (the key alone when the URL is empty
#   or refused), "## Why" (the plan's Goal, at most 1500 bytes), "## What changed" (this slice's task
#   titles, then the git shortstat), "## How it was tested" (the last TEST PASS note per task from the
#   Progress log; "TEST PASS (no note)" when the note is empty), "## Review", and a footer.
#   ship.md section 5 repeats the Why / What changed / How it was tested headings: change both together. At most 8192 bytes: when over, the test notes are cut
#   first (to 120 bytes), then the Goal. At most 30 task lines (then "...and <n> more").
# Exit codes: 0 written (prints the line above); 2 refused (bad arguments or ref, no merge base, no
#   stamped plan, a bad ticket key, no Goal, bad slices, a secret-like string, a symlink, over 8192
#   bytes, or called from a plan worktree whose main checkout it cannot enter); 1 git diff failed.
#   A failed run leaves no file: it writes a temp file, then moves it.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
. "$ASDLC_SHARED_SCRIPTS/plan-lib.sh"   # slice_info; it sets an EXIT handler, replaced just below

# plan-lib's cleanup removes its own temp files; this one handler also removes ours.
tmp=""
trap 'cleanup; rm -f "${tmp:-}"' EXIT

MAX_BYTES=8192
GOAL_MAX=1500
MAX_LINES=30
TITLE_MAX=100

# plan-lib's die <code> <msg> is used as is. asdlc_need_key and asdlc_need_dir report through die2.
die2() { die 2 "pr-description: $*"; }

[ $# -eq 3 ] || die 2 "usage: pr-description.sh <plan> <base> <head>"
plan="$1"; base="$2"; head="$3"   # the global "plan" that plan-lib's functions read

bad_ref() { case "$1" in -*) die2 "invalid ref '$1': must not start with '-'" ;; esac; }
resolve() {  # <ref> -> full sha, or exit 2
  local s
  bad_ref "$1"
  s="$(git rev-parse --verify --quiet --end-of-options "$1^{commit}" 2>/dev/null)" || die2 "cannot resolve '$1' to a commit"
  printf '%s' "$s"
}

# cut_bytes <text> <max>: the text, or its first <max> bytes without a split UTF-8 character plus "…".
# cut_lines <text> <max>: the text, or whole lines that fit in <max> bytes with "…" on a last line.
# Both run in the C locale, so ${#s} and ${s:a:b} count bytes.
utf8_trim() {  # <string>: drops a trailing partial UTF-8 sequence (C locale)
  local s="$1" i=${#1} k=0 c b need
  while [ "$k" -lt 3 ] && [ "$((i - k))" -gt 0 ]; do
    c="${s:$((i - k - 1)):1}"; b=$(printf '%d' "'$c"); [ "$b" -ge 0 ] || b=$((b + 256))
    if [ "$b" -ge 128 ] && [ "$b" -lt 192 ]; then k=$((k + 1)); else break; fi
  done
  if [ "$((i - k))" -gt 0 ]; then
    c="${s:$((i - k - 1)):1}"; b=$(printf '%d' "'$c"); [ "$b" -ge 0 ] || b=$((b + 256))
    need=1
    if [ "$b" -ge 240 ]; then need=4; elif [ "$b" -ge 224 ]; then need=3; elif [ "$b" -ge 192 ]; then need=2; fi
    if [ "$need" -gt "$((k + 1))" ]; then s="${s:0:$((i - k - 1))}"; fi
  fi
  printf '%s' "$s"
}
cut_bytes() (
  LC_ALL=C
  s="$1"; max="$2"
  if [ "${#s}" -le "$max" ]; then printf '%s' "$s"; exit 0; fi
  printf '%s…' "$(utf8_trim "${s:0:$max}")"
)
cut_lines() (
  LC_ALL=C
  t="$1"; max="$2"
  if [ "${#t}" -le "$max" ]; then printf '%s' "$t"; exit 0; fi
  lim=$((max - 4)); [ "$lim" -gt 0 ] || lim=0   # room for a newline and the 3-byte marker
  out=""; first=1
  while IFS= read -r line; do
    add=$((${#line} + 1))
    if [ "$((${#out} + add))" -gt "$lim" ]; then
      if [ "$first" -eq 1 ]; then out="$(utf8_trim "${line:0:$lim}")"; first=0; fi
      break
    fi
    out="${out:+$out
}$line"; first=0
  done <<EOF
$t
EOF
  printf '%s\n…' "$out"
)

# ---- the plan ----------------------------------------------------------------------------------
[ -f "$plan" ] || die2 "no such plan: $plan"
has_block "$plan" || die2 "$plan has no header block: stamp it first (plan-state.sh stamp)"
KEY="$(hdr_get "$plan" ticket)"
asdlc_need_key "$KEY"
bsha="$(resolve "$base")"; hsha="$(resolve "$head")"
mb="$(git merge-base "$bsha" "$hsha" 2>/dev/null)" || die2 "no merge base between '$base' and '$head'"
slice_info || die2 "the plan's slice header or PR slices section is invalid"

ASDLC_CONF_OPTIONAL=1 asdlc_load_conf   # no config: no link, never an error
link=""
if [ -n "$JIRA_BASE_URL" ] && asdlc_jira_url_ok "$JIRA_BASE_URL" 2>/dev/null; then
  link="$JIRA_BASE_URL/browse/$KEY"
fi

approved="$(body_of "$plan" | approved_part | tr -d '\r')"
# awk reads to the end (no early exit): under pipefail, a plan bigger than the pipe buffer would
# otherwise fail the printf with a broken pipe (issue #23).
goal="$(printf '%s\n' "$approved" | awk '/^## Goal[ \t]*$/ && !done {g=1; next} g && /^## / {g=0; done=1} g {print}')"
goal="${goal#"${goal%%[![:space:]]*}"}"
[ -n "$goal" ] || die2 "the plan has no Goal section"

# This slice's tasks: "<n><TAB><title>" lines, kept when <n> is in SL_TASKS (or SL_TASKS is "all").
all_tasks="$(printf '%s\n' "$approved" | LC_ALL=C awk '/^### Task [0-9]+/ {
  s = $0; sub(/^### Task /, "", s); n = s; sub(/[^0-9].*/, "", n); t = s; sub(/^[0-9]+:?[ \t]*/, "", t); print n "\t" t }')"
slice_tasks=""
while IFS=$'\t' read -r n title; do
  [ -n "$n" ] || continue
  if [ "$SL_TASKS" != all ]; then case ",$SL_TASKS," in *",$n,"*) ;; *) continue ;; esac; fi
  slice_tasks="${slice_tasks:+$slice_tasks
}$n"$'\t'"$title"
done <<EOF
$all_tasks
EOF

# Last tester verdict per task, from the Progress part only (below the progress line):
# "<n><TAB><PASS|FAIL><TAB><note>".
verdicts="$(body_of "$plan" | tr -d '\r' | LC_ALL=C awk -v re="$PROGRESS_AWK" '
  $0 ~ re { p = 1; next }
  p && /^- Task [0-9]+: TEST (PASS|FAIL)( |$)/ {
    s = $0; sub(/^- Task /, "", s); n = s; sub(/:.*/, "", n); v = s; sub(/^[0-9]+: TEST /, "", v); sub(/ .*/, "", v)
    i = index(s, " — "); note = (i > 0) ? substr(s, i + length(" — ")) : ""
    if (!(n in last)) order[++cnt] = n
    last[n] = v; notes[n] = note
  }
  END { for (i = 1; i <= cnt; i++) print order[i] "\t" last[order[i]] "\t" notes[order[i]] }')"

ntasks=0; ntests=0
while IFS=$'\t' read -r n title; do
  [ -n "$n" ] || continue
  ntasks=$((ntasks + 1))
  v="$(printf '%s\n' "$verdicts" | awk -F'\t' -v n="$n" '$1 == n { print $2 }')"
  if [ "$v" = PASS ]; then ntests=$((ntests + 1)); fi
done <<EOF
$slice_tasks
EOF

# build <note-cap> <goal-max> <title-cap>: the description on stdout.
build() {
  local ncap="$1" gmax="$2" tcap="$3" n title v note shown=0 lines
  if [ -n "$link" ]; then printf '%s: %s\n\n' "$KEY" "$link"; else printf '%s\n\n' "$KEY"; fi
  printf '## Why\n%s\n\n' "$(cut_lines "$goal" "$gmax")"
  printf '## What changed\n'
  if [ "$SL_N" -gt 1 ]; then printf 'Slice %s of %s.\n' "$SL_CUR" "$SL_N"; fi
  shown=0
  while IFS=$'\t' read -r n title; do
    [ -n "$n" ] || continue
    shown=$((shown + 1))
    [ "$shown" -le "$MAX_LINES" ] || continue
    printf -- '- Task %s: %s\n' "$n" "$(cut_bytes "$title" "$tcap")"
  done <<EOF
$slice_tasks
EOF
  [ "$shown" -le "$MAX_LINES" ] || printf '…and %s more\n' "$((shown - MAX_LINES))"
  if [ -n "$stat" ]; then printf '\n%s\n\n' "$stat"; else printf '\nNo file changes.\n\n'; fi
  printf '## How it was tested\n'
  shown=0
  while IFS=$'\t' read -r n title; do
    [ -n "$n" ] || continue
    shown=$((shown + 1))
    [ "$shown" -le "$MAX_LINES" ] || continue
    v="$(printf '%s\n' "$verdicts" | awk -F'\t' -v n="$n" '$1 == n { print $2 }')"
    note="$(printf '%s\n' "$verdicts" | awk -F'\t' -v n="$n" '$1 == n { print $3 }')"
    case "$v" in
      PASS) if [ -n "$note" ]; then printf -- '- Task %s: %s\n' "$n" "$(cut_bytes "$note" "$ncap")"
            else printf -- '- Task %s: TEST PASS (no note)\n' "$n"; fi ;;
      FAIL) printf -- '- Task %s: last verdict TEST FAIL\n' "$n" ;;
      *)    printf -- '- Task %s: no tester verdict logged\n' "$n" ;;
    esac
  done <<EOF
$slice_tasks
EOF
  [ "$shown" -le "$MAX_LINES" ] || printf '…and %s more\n' "$((shown - MAX_LINES))"
  printf '\n## Review\nThe AI review runs next. When it approves, the reviewer brief is posted as the first comment, and then the AI summary. A human review is still required.\n\n'
  printf 'Opened by /asdlc:jira-run.\n'
}
size_of() { printf '%s\n' "$1" | wc -c | tr -d ' '; }

stat="$(git diff --no-ext-diff --no-textconv --shortstat "$mb" "$hsha" -- 2>/dev/null)" \
  || { echo "pr-description: git diff failed" >&2; exit 1; }
stat="$(asdlc_trim "$stat")"

dir="$(asdlc_need_dir "$KEY")"
mkdir -p "$dir"
out="$dir/pr-description.md"
[ ! -L "$out" ] || die2 "$out is a symlink"
[ ! -e "$out" ] || [ -f "$out" ] || die2 "$out is not a regular file"
tmp="$(mktemp "$dir/.pr-description.XXXXXX")"

# Secret shapes are checked on the full text, before any cut. Counts only, never the text.
build 100000 100000 100000 > "$tmp"
nsec="$(asdlc_secret_count "$tmp")"
[ "${nsec:-0}" -eq 0 ] || die2 "refused: $nsec secret-like string(s)"

# Fit in MAX_BYTES: test notes first, then the Goal.
text="$(build 300 "$GOAL_MAX" "$TITLE_MAX")"
if [ "$(size_of "$text")" -gt "$MAX_BYTES" ]; then
  text="$(build 120 "$GOAL_MAX" "$TITLE_MAX")"
fi
if [ "$(size_of "$text")" -gt "$MAX_BYTES" ]; then
  gused="$(size_of "$(cut_lines "$goal" "$GOAL_MAX")")"
  gbudget=$((gused - ($(size_of "$text") - MAX_BYTES)))
  [ "$gbudget" -ge 200 ] || gbudget=200
  text="$(build 120 "$gbudget" "$TITLE_MAX")"
  if [ "$(size_of "$text")" -gt "$MAX_BYTES" ]; then text="$(build 40 200 60)"; fi
fi
[ "$(size_of "$text")" -le "$MAX_BYTES" ] || die2 "the description does not fit in $MAX_BYTES bytes"

printf '%s\n' "$text" > "$tmp"
mv "$tmp" "$out"; tmp=""
printf 'pr-description: %s bytes=%s tasks=%s tests=%s\n' "$out" "$(wc -c < "$out" | tr -d ' ')" "$ntasks" "$ntests"
