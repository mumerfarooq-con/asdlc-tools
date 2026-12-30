#!/usr/bin/env bash
# Decide PR review depth from the ACTUAL diff against the base branch.
# Prints exactly one word, "council", "security" or "solo", on stdout; a one-line
# reason on stderr ("review-mode: <mode> — <reason>").
# Usage: review-mode.sh [--cap security] [--plan <plan>] [base-branch] [head-ref] [issue_type] [labels_csv]
# base-branch defaults to TARGET_BRANCH. Settings come from .asdlc/jira.conf:
#   REVIEW_COUNCIL_FILES  (default 10)   files changed >= this  -> council
#   REVIEW_COUNCIL_LINES  (default 400)  lines changed >= this  -> council
#   REVIEW_COUNCIL_PATHS  (regex)        any changed path matching -> council
#                                        (empty = no path rule)
#   SENSITIVE_TOPICS      (words)        the project's own topic words, added to the built-in
#                                        list (asdlc_topics in lib.sh is the one reader)
#   REVIEW_SECURITY_CONTENT (regex)      when no council rule fired: any ADDED line
#                                        matching (grep -Ei), outside test and doc
#                                        files -> security (empty = no content rule)
# Rule order: the council rules (files, lines, paths, issue type Epic/Story, label "large"),
# then the topic rule, then the content rule. The topic rule runs whether or not
# REVIEW_SECURITY_CONTENT is empty: a topic word in an added or a removed line (a deleted
# file's lines included, under its old path), outside test and doc files, or in the Topics
# line of the plan's Risk section (--plan), means council. Words match identifier parts
# (user_voucher, VoucherService, vouchers), by impact-core.sh --topic-hits, the one matcher.
# The reason names the configured word and path:line, never line text:
#   topic "<word>" in <path>:<line>            an added line
#   topic "<word>" in <path>:<line> (removed)  a removed line, its old path and line
#   topic "<word>" in the plan's Topics line
# up to 3, then "(+<n> more)"; the path printable, at most 80 bytes.
# --plan <plan> (before the refs): plans/<name>.plan.md or ./plans/<name>.plan.md in the main
# checkout, a regular file and no symlink. Only the approved part is read (above the progress
# line), and in it the first filled Topics line under "## Risk" (key in any case; only the template's
# own placeholder is unfilled; any other value, even in <...>, is scanned).
# The content rule's reason for "security" names up to 3 hits as "path:line [match]": the match
# only, at most 40 printable bytes, never the whole line; the path printable, at most 80 bytes.
# What the content rule never scans: removed lines (deleting a guard adds none),
# files on the test and doc paths, and mode-only changes. Files git treats as
# binary are read as text (--text; UTF-16 byte by byte, so its words don't match)
# and a moved file as all added lines (--no-renames).
# So "solo" means no added line matched, not "no security-relevant change": a
# solo review still reads the whole diff against the threat checklist, and
# review-pr --security forces the security depth.
# --cap security (before the refs): any "council", fail-closed included, prints
# "security" instead, with "(capped from council: <reason>)". No other --cap value.
# Fails closed: if the diff can't be measured (a ref doesn't resolve, git or
# grep errors, a bad threshold or regex), the plan can't be read, a topic word is bad, or the
# topic matcher is missing, fails or prints something odd, the answer is "council" with the
# reason, never "solo" (or "security" under --cap).
# Exit codes: 0 a mode was printed (fail-closed council included); 1 nothing
# printed on stdout: no base was given and TARGET_BRANCH is empty or unset (no
# config counts as unset), or --fixtures names no directory; 2 a ref has invalid
# syntax, --cap or --plan is misused (no value, twice, after the refs), or it was called from a plan worktree whose main
# checkout it cannot enter. The callers fail closed on any non-zero exit:
# review-pr's automatic depth reads it as "security", jira-run as "council".
set -euo pipefail
_sd="${0%/*}"; [ "$_sd" != "$0" ] || _sd=.   # dirname "$0" without a process
. "$_sd/lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
. "$ASDLC_SHARED_SCRIPTS/plan-lib.sh"   # body_of, approved_part, re_ok; it sets an EXIT handler, replaced just below
. "$ASDLC_SHARED_SCRIPTS/ledger-lib.sh"  # asdlc_ledger: one local run-ledger line per answer (never prints)
TMPD=""
trap 'cleanup; rm -rf "${TMPD:-}"' EXIT
ASDLC_CONF_OPTIONAL=1 asdlc_init "$@"; set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
# asdlc_init has taken --conf/--fixtures from anywhere; --cap and --plan must come before the refs.
CAP=""; PLAN=""; PLAN_SET=0
while [ $# -gt 0 ]; do
  case "$1" in
    --cap)   [ $# -ge 2 ] || { echo "review-mode: --cap needs a value: security" >&2; exit 2; }
             CAP="$2"; shift 2
             [ "$CAP" = "security" ] || { echo "review-mode: --cap takes only 'security'" >&2; exit 2; } ;;
    --cap=*) CAP="${1#--cap=}"; shift
             [ "$CAP" = "security" ] || { echo "review-mode: --cap takes only 'security'" >&2; exit 2; } ;;
    --plan|--plan=*)
             [ "$PLAN_SET" -eq 0 ] || { echo "review-mode: --plan given twice" >&2; exit 2; }
             if [ "$1" = --plan ]; then
               [ $# -ge 2 ] || { echo "review-mode: --plan needs a value: the plan file" >&2; exit 2; }
               PLAN="$2"; shift 2
             else PLAN="${1#--plan=}"; shift; fi
             PLAN_SET=1
             case "$PLAN" in ""|-*) echo "review-mode: --plan needs a plan file" >&2; exit 2 ;; esac ;;
    *)       break ;;
  esac
done
for a in "$@"; do
  case "$a" in
    --cap|--cap=*)   echo "review-mode: --cap must come before the refs" >&2; exit 2 ;;
    --plan|--plan=*) echo "review-mode: --plan must come before the refs" >&2; exit 2 ;;
  esac
done
BASE="${1:-$TARGET_BRANCH}"
[ -n "$BASE" ] || asdlc_die "pass a base branch or set TARGET_BRANCH in $ASDLC_CONF_FILE"
HEAD_REF="${2:-HEAD}"
ITYPE="${3:-}"; LABELS="${4:-}"

FILES_MAX="$REVIEW_COUNCIL_FILES"
LINES_MAX="$REVIEW_COUNCIL_LINES"
SENSITIVE="$REVIEW_COUNCIL_PATHS"
CONTENT_RE="$REVIEW_SECURITY_CONTENT"

# Refs, patterns and thresholds come from the config or the caller, so show
# them printable-only (no terminal escapes in our own message).
printable() { printf '%s' "$1" | tr -cd '[:print:]'; }
# Print the mode and its reason and stop. Under --cap security a council becomes security.
say() {  # <mode> <reason>
  local lid="" lb="" lcap=0 lmode="$1"
  if [ "$1" = council ] && [ "$CAP" = security ]; then lcap=1; lmode=security; fi
  if [ "${PLAN_SET-0}" -eq 1 ] && [[ ${PLAN-} =~ ^(\./)?plans/[A-Za-z0-9][A-Za-z0-9._-]*\.plan\.md$ ]]; then lb="${PLAN##*/}"; lid="${lb%.plan.md}"; fi
  asdlc_ledger review_mode id="$lid" mode="$lmode" capped="$lcap" files="${nfiles-}" lines="${nlines-}"
  if [ "$1" = council ] && [ "$CAP" = security ]; then
    echo "security"; echo "review-mode: security — (capped from council: $2)" >&2
  else
    echo "$1"; echo "review-mode: $1 — $2" >&2
  fi
  exit 0
}
# Can't tell how big or risky the change is: be strict, say why.
council_because() { say council "$*"; }
bad_ref() { echo "review-mode: $*" >&2; exit 2; }

# Refs: reject a leading '-' first (check-ref-format would read it as an
# option), then require valid branch-name syntax for the base. After this only
# commit SHAs reach git, so nothing from a config can act as an option.
case "$BASE" in -*) bad_ref "invalid base ref '$(printable "$BASE")': must not start with '-'" ;; esac
git check-ref-format --branch "$BASE" >/dev/null 2>&1 \
  || bad_ref "invalid base ref '$(printable "$BASE")': not a valid branch name"
case "$HEAD_REF" in -*) bad_ref "invalid head ref '$(printable "$HEAD_REF")': must not start with '-'" ;; esac

# Thresholds must be positive integers (at most 9 digits, so test(1) can't
# overflow); anything else would fall through to "solo" in the comparisons.
for pair in "REVIEW_COUNCIL_FILES:$FILES_MAX" "REVIEW_COUNCIL_LINES:$LINES_MAX"; do
  v="${pair#*:}"
  if ! [[ $v =~ ^[1-9][0-9]*$ ]] || [ "${#v}" -gt 9 ]; then
    council_because "${pair%%:*} '$(printable "$v")' is not a positive integer"
  fi
done

resolve() { git rev-parse --verify --quiet --end-of-options "$1^{commit}" 2>/dev/null; }
base_sha="$(resolve "$BASE")" || council_because "base '$(printable "$BASE")' not found (fetch it?)"
head_sha="$(resolve "$HEAD_REF")" || council_because "head '$(printable "$HEAD_REF")' not found"
mb="$(git merge-base "$base_sha" "$head_sha" 2>/dev/null)" \
  || council_because "no merge base between '$(printable "$BASE")' and '$(printable "$HEAD_REF")'"
files="$(git diff --name-only "$mb" "$head_sha" 2>/dev/null)" || council_because "git diff failed"
numstat="$(git diff --numstat "$mb" "$head_sha" 2>/dev/null)" || council_because "git diff failed"
files="$(printf '%s\n' "$files" | sed '/^$/d')"
nfiles="$(printf '%s\n' "$files" | grep -c . || true)"
adddel="$(printf '%s\n' "$numstat" | awk '{a+=($1=="-"?0:$1); d+=($2=="-"?0:$2)} END{print a+0, d+0}')"
nlines=$(( ${adddel% *} + ${adddel#* } ))

# An empty pattern is "no path rule" (as an -e pattern it would match every
# path). grep exits 2 on a bad regex; 1 only means "no match".
hits=""
if [ -n "$SENSITIVE" ]; then
  rc=0; hits="$(printf '%s\n' "$files" | grep -Ei -e "$SENSITIVE" 2>/dev/null)" || rc=$?
  [ "$rc" -le 1 ] || council_because "REVIEW_COUNCIL_PATHS is not a valid regex: '$(printable "$SENSITIVE")'"
fi

mode="solo"; reason="$nfiles files / $nlines lines — within thresholds"
if   [ -n "$hits" ]; then mode="council"; reason="sensitive paths: $(printf '%s' "$hits" | tr '\n' ' ' | sed 's/ *$//')"
elif [ "$nfiles" -ge "$FILES_MAX" ]; then mode="council"; reason="$nfiles files changed (>= $FILES_MAX)"
elif [ "$nlines" -ge "$LINES_MAX" ]; then mode="council"; reason="$nlines lines changed (>= $LINES_MAX)"
elif printf '%s' "$ITYPE" | grep -iE '^(epic|story)$' >/dev/null; then mode="council"; reason="issue type $ITYPE"
elif printf ',%s,' "$LABELS" | grep -iE ',[[:space:]]*large[[:space:]]*,' >/dev/null; then mode="council"; reason="labelled large"
fi
[ "$mode" = solo ] || say "$mode" "$reason"

# The diff is read whether or not the content rule is on: the topic rule needs it.
# Added lines (and removed ones, for the topic rule) only, in files that are neither tests nor docs.
# awk follows the -U0 hunk headers ("@@ -a,b +c,d @@"), so an added line that starts
# with "++" is still content and never read as a file header. Bytes, not characters
# (LC_ALL=C) from here on, so grep, awk, sed and cut read any byte the same way.
export LC_ALL=C
TMPD="$(mktemp -d 2>/dev/null)" || council_because "no temp dir for the diff rules"
# --no-color and the explicit prefixes: a user's color.diff or diff.noprefix can't hide a line.
# --text: a -diff or binary attribute (the PR's own .gitattributes), a NUL byte or UTF-16
# can't turn added lines into "Binary files differ". --no-renames: a moved file is all
# added lines, whatever the user's diff.renames says. tr: a NUL becomes a space, because
# some awks (BSD) end a line at a NUL and would drop the rest of it.
# head -c: a binary or minified file counts as 0 lines in numstat, so the diff is capped in bytes
# (DIFF_CAP_BYTES, 20 MB); past it the answer is council, checked before the pipeline status
# (git's SIGPIPE on a cut-off read is not "git diff failed").
DIFF_CAP_BYTES=20971520
# A lower cap can be set for tests (ASDLC_DIFF_CAP_BYTES, digits only, never above 20 MB).
case "${ASDLC_DIFF_CAP_BYTES:-}" in
  ''|*[!0-9]*) ;;
  *) [ "${#ASDLC_DIFF_CAP_BYTES}" -le 8 ] && [ "$ASDLC_DIFF_CAP_BYTES" -ge 1 ] && [ "$ASDLC_DIFF_CAP_BYTES" -le "$DIFF_CAP_BYTES" ] && DIFF_CAP_BYTES="$ASDLC_DIFF_CAP_BYTES" ;;
esac
drc=0
git diff --no-ext-diff --no-textconv --no-color --text --no-renames --src-prefix=a/ --dst-prefix=b/ -U0 "$mb" "$head_sha" \
  2>/dev/null | head -c $((DIFF_CAP_BYTES + 1)) | tr '\000' ' ' > "$TMPD/diff" || drc=$?
[ "$(( $(wc -c < "$TMPD/diff") ))" -le "$DIFF_CAP_BYTES" ] \
  || council_because "diff too large to scan (> $DIFF_CAP_BYTES bytes)"
[ "$drc" -eq 0 ] || council_because "git diff failed"
META="$TMPD/meta" TEXT="$TMPD/text" RMETA="$TMPD/rmeta" RTEXT="$TMPD/rtext" awk '
  function excluded(p,  q) {
    q = "/" p
    return q ~ /\/(tests?|spec|__tests__)\// || p ~ /_test\./ || p ~ /\.test\./ || p ~ /\.spec\./ ||
           q ~ /\/test_[^\/]*$/ || p ~ /\.(md|markdown|rst|txt|adoc)$/
  }
  function unq(f) { sub(/\t$/, "", f); if (f ~ /^".*"$/) f = substr(f, 2, length(f) - 2); return f }
  BEGIN { meta = ENVIRON["META"]; text = ENVIRON["TEXT"]; rmeta = ENVIRON["RMETA"]; rtext = ENVIRON["RTEXT"]
          old = 0; new = 0; file = ""; ofile = "" }
  old > 0 || new > 0 {                       # inside a hunk: every line is content
    c = substr($0, 1, 1)
    if (c == "+") { if (file != "" && !excluded(file)) { print file "\t" ln > meta; print substr($0, 2) > text }
                    ln++; new-- }
    else if (c == "-") { if (ofile != "" && !excluded(ofile)) { print ofile "\t" oln > rmeta; print substr($0, 2) > rtext }
                         oln++; old-- }
    else if (c == " ") { old--; new--; ln++; oln++ }
    next
  }
  /^diff --git / { file = ""; ofile = ""; next }
  /^--- / {
    f = unq(substr($0, 5))
    ofile = (f ~ /^a\//) ? substr(f, 3) : ""
    next
  }
  /^\+\+\+ / {
    f = unq(substr($0, 5))
    file = (f ~ /^b\//) ? substr(f, 3) : ""
    next
  }
  /^@@ / {
    h = $0; sub(/^@@ -/, "", h)
    o = h; sub(/ .*/, "", o); n = h; sub(/^[^ ]* \+/, "", n); sub(/ .*/, "", n)
    old = (o ~ /,/) ? substr(o, index(o, ",") + 1) + 0 : 1
    new = (n ~ /,/) ? substr(n, index(n, ",") + 1) + 0 : 1
    ln = n + 0; oln = o + 0
    next
  }
' "$TMPD/diff" || council_because "could not read the diff for the topic and content rules"
: >> "$TMPD/meta"; : >> "$TMPD/text"; : >> "$TMPD/rmeta"; : >> "$TMPD/rtext"

# --- Topic rule. The list is asdlc_topics' (built-in words plus SENSITIVE_TOPICS); the match is
# impact-core.sh --topic-hits, the one matcher, through the plugin's own link. Any trouble is council.
trc=0; tout="$(asdlc_topics 2>&1)" || trc=$?
topics="$(printf '%s\n' "$tout" | sed -n '$p')"
if [ "$trc" -ne 0 ]; then
  bw="$(printf '%s\n' "$tout" | awk '/^SENSITIVE_TOPICS: / && !d {print; d=1}' | tr -cd '[:print:]')"
  council_because "${bw:-SENSITIVE_TOPICS is not a list of single words of letters}"
fi
[ -n "$topics" ] || council_because "topic check failed"
IMPACT="$ASDLC_SHARED_SCRIPTS/impact-core.sh"
# <text file> <out file>: the matcher's lines, each "<n>\t<word>" with a word of the list.
topic_scan() {
  local rc=0 n w
  [ -f "$IMPACT" ] && [ -x "$IMPACT" ] || return 1
  "$IMPACT" --topic-hits "$topics" "$1" > "$2" 2>/dev/null || rc=$?
  [ "$rc" -eq 0 ] || return 1
  while IFS=$'\t' read -r n w; do
    [[ $n =~ ^[0-9]+$ && $w =~ ^[a-z]+$ ]] || return 1
    case ",$topics," in *",$w,"*) ;; *) return 1 ;; esac
  done < "$2"
  return 0
}
FOUND="$TMPD/found"; : > "$FOUND"
# <hits file> <meta file> <suffix>: one "topic ..." line per hit, path:line from the meta file.
topic_lines() {
  local n w where p
  while IFS=$'\t' read -r n w; do
    where="$(sed -n "${n}p" "$2")"
    [ -n "$where" ] || return 1
    p="$(printable "${where%	*}")"
    [ "${#p}" -le 80 ] || p="${p:0:77}..."
    printf 'topic "%s" in %s:%s%s\n' "$w" "$p" "${where##*	}" "$3" >> "$FOUND"
  done < "$1"
}
topic_scan "$TMPD/text" "$TMPD/th-add" && topic_lines "$TMPD/th-add" "$TMPD/meta" "" \
  || council_because "topic check failed"
topic_scan "$TMPD/rtext" "$TMPD/th-del" && topic_lines "$TMPD/th-del" "$TMPD/rmeta" " (removed)" \
  || council_because "topic check failed"

# The plan's Topics line (approved part): plan_topics_value in plan-lib.sh, the reader validate uses too.
if [ "$PLAN_SET" -eq 1 ]; then
  plan_ok=0
  if re_ok "$PLAN" '^(\./)?plans/[A-Za-z0-9][A-Za-z0-9._-]*\.plan\.md$' && [ -f "$PLAN" ] && [ ! -L "$PLAN" ] && [ -r "$PLAN" ]; then plan_ok=1; fi
  [ "$plan_ok" -eq 1 ] || council_because "plan '$(printable "$PLAN" | cut -c1-80)' not readable"
  { body_of "$PLAN" | approved_part | tr '\000\r' '  ' | plan_topics_value; } > "$TMPD/ptext" 2>/dev/null || council_because "plan '$(printable "$PLAN" | cut -c1-80)' not readable"
  topic_scan "$TMPD/ptext" "$TMPD/th-plan" || council_because "topic check failed"
  while IFS=$'\t' read -r n w; do
    printf 'topic "%s" in the plan'"'"'s Topics line\n' "$w" >> "$FOUND"
  done < "$TMPD/th-plan"
fi
nfound="$(grep -c . "$FOUND" || true)"
if [ "$nfound" -gt 0 ]; then
  shown="$(sed -n '1,3p' "$FOUND" | paste -sd';' - | sed 's/;/; /g')"
  [ "$nfound" -le 3 ] || shown="$shown (+$((nfound - 3)) more)"
  council_because "$shown"
fi

# No topic hit. An empty content regex turns the content rule off: solo, the reason as before.
[ -n "$CONTENT_RE" ] || say solo "$reason"

# Content rule (added lines only).
# grep exits 2 on a bad regex; 1 only means "no match". -a: an odd byte never turns
# a line into "Binary file matches".
rc=0; grep -naEi -e "$CONTENT_RE" "$TMPD/text" > "$TMPD/hits" 2>/dev/null || rc=$?
[ "$rc" -le 1 ] || council_because "REVIEW_SECURITY_CONTENT is not a valid regex: '$(printable "$CONTENT_RE")'"
[ "$rc" -eq 0 ] || say solo "$reason"

nhits="$(grep -c . "$TMPD/hits" || true)"; shown=""
for k in $(cut -d: -f1 "$TMPD/hits" | sed -n '1,3p'); do
  where="$(sed -n "${k}p" "$TMPD/meta")"
  m="$(sed -n "${k}p" "$TMPD/text" | grep -oaEi -e "$CONTENT_RE" 2>/dev/null | sed -n 1p)" || true
  m="$(asdlc_trim "$(printf '%s' "$m" | tr -cd '[:print:]')")"   # ASCII only: bytes = chars
  p="$(printable "${where%	*}")"                  # the author picks the path: cap it too
  [ "${#p}" -le 80 ] || p="${p:0:77}..."
  shown="$shown${shown:+, }$p:${where##*	} [${m:0:40}]"
done
say security "$nhits added line(s) match REVIEW_SECURITY_CONTENT: $shown"
