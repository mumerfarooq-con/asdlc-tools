#!/usr/bin/env bash
# escape-mine.sh: mine escaped-bug candidates from a git repository (a maintainer tool, not part of either plugin).
#
# A candidate is a pair (PR, fix): a fix commit removed or changed lines that an earlier PR's own diff had added. The
# pair says "this PR let a bug through that a later fix had to correct", so it is the ground truth for scoring review
# reports by location (replay-score.sh). Git only: no network, nothing is written to the mined repository.
#
# Usage: escape-mine.sh --repo <path> --base <branch> [options]
#   --repo <path>          the repository to mine (read only)
#   --base <branch>        the branch PRs and fixes are counted on (a ref name, for example main)
#   --since <YYYY-MM-DD>   only fixes that reached the base on or after this day (UTC)
#   --fix-grep <ERE>       a fix is a non-merge commit whose message matches (case-insensitive;
#                          default: a word fix, fixes, fixed, bugfix, bug, hotfix or regression)
#   --fix-subject-only     match --fix-grep against the subject line only (default: the whole message, one line)
#   --fix-key-re <ERE>     a commit whose message matches this bug-key pattern is a fix too (case-sensitive); given
#                          alone it replaces the default --fix-grep
#   --pr-re <ERE>          which first-parent commits are PRs (default: GitHub "Merge pull request #N", Bitbucket
#                          "(pull request #N)", squash "(#N)" at the end of the subject)
#   --key-re <ERE>         the bug key shown in the output, the first match in the fix message
#                          (default: --fix-key-re when given, else two or more capitals, a dash and digits such as PROJ-12,
#                          skipping SHA-256, UTF-8, ISO-8601, CVE-2024 and similar look-alikes; a key with a tab or newline is dropped)
#   --exclude <ERE>        paths to skip (default: test dirs, docs dirs, markdown, rst and adoc files, CHANGELOG, README, LICENSE); '' skips nothing
#   --max-pr-files N       skip a PR that changes more files (default 60)
#   --max-pr-lines N       skip a PR that adds plus removes more lines (default 2500)
#   --max-fix-lines N      skip a fix that adds plus removes more lines, after --exclude (default 120)
#   --max-gap-days N       skip a pair whose fix reached the base more than N days after the PR (default 60)
#   --no-text              leave the blamed line text out of the output
#   --out <file>           where to write (default: ${ASDLC_REPLAY_HOME:-$HOME/.asdlc/replay}/<slug>/candidates.jsonl)
# Prints "candidates: <n>" and "path: <file>". The line format is in schema.md; the rules are in README.md.
#
# Exit codes: 0 done (also when no candidate was found), 1 a git or jq step failed, 2 usage error or a refused repository or path.
set -euo pipefail
export LC_ALL=C GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0
# No user or system git config (git 2.32 and newer honour GIT_CONFIG_GLOBAL and GIT_CONFIG_SYSTEM; GIT_CONFIG_NOSYSTEM is older).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=core.hooksPath GIT_CONFIG_VALUE_1=/dev/null
umask 077
TAB=$'\t'
HERE="$(cd "$(dirname "$0")" && pwd -P)" || exit 1
# One hash rule for the slug: the run ledger's.
# shellcheck source=../../plugins/asdlc/scripts/ledger-lib.sh
. "$HERE/../../plugins/asdlc/scripts/ledger-lib.sh"

usage() { sed -n '2,/^# Exit codes:/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
die() { echo "escape-mine: $*" >&2; exit 2; }
fail() { echo "escape-mine: $*" >&2; exit 1; }

REPO=""; BASE=""; SINCE=""
FIXRE='(^|[^A-Za-z])(fix(e[sd])?|bugfix|bug|hotfix|regression)([^A-Za-z]|$)'; FIXRE_SET=0; SUBJ_ONLY=0; FIXKEYRE=""
PRRE='Merge pull request #[0-9]+|\(pull request #[0-9]+\)|\(#[0-9]+\)$'
KEYRE=""; EXCL='(^|/)(tests?|__tests__|specs?|e2e|docs?|fixtures?)/|\.(md|rst|adoc)$|(^|/)(CHANGELOG|README|LICENSE)[^/]*$|\.(test|spec)\.[A-Za-z]+$'
MAXPRF=60; MAXPRL=2500; MAXFIX=120; MAXGAP=60; NOTEXT=0; OUT=""
need() { [ "$2" -ge 2 ] || die "$1 needs a value"; }
num() { case "$2" in ''|*[!0-9]*) die "$1 takes a number, not '$2'" ;; esac; }
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --repo) need "$1" $#; REPO="$2"; shift 2 ;;
    --base) need "$1" $#; BASE="$2"; shift 2 ;;
    --since) need "$1" $#; SINCE="$2"; shift 2 ;;
    --fix-grep) need "$1" $#; FIXRE="$2"; FIXRE_SET=1; shift 2 ;;
    --fix-subject-only) SUBJ_ONLY=1; shift ;;
    --fix-key-re) need "$1" $#; FIXKEYRE="$2"; shift 2 ;;
    --pr-re) need "$1" $#; PRRE="$2"; shift 2 ;;
    --key-re) need "$1" $#; KEYRE="$2"; shift 2 ;;
    --exclude) need "$1" $#; EXCL="$2"; shift 2 ;;
    --max-pr-files) need "$1" $#; num "$1" "$2"; MAXPRF="$2"; shift 2 ;;
    --max-pr-lines) need "$1" $#; num "$1" "$2"; MAXPRL="$2"; shift 2 ;;
    --max-fix-lines) need "$1" $#; num "$1" "$2"; MAXFIX="$2"; shift 2 ;;
    --max-gap-days) need "$1" $#; num "$1" "$2"; MAXGAP="$2"; shift 2 ;;
    --no-text) NOTEXT=1; shift ;;
    --out) need "$1" $#; OUT="$2"; shift 2 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done
[ -n "$REPO" ] || { usage >&2; die "--repo is required"; }
[ -n "$BASE" ] || { usage >&2; die "--base is required"; }
case "$BASE" in -*) die "--base must be a branch name" ;; esac
[ -d "$REPO" ] || die "--repo is not a directory: $REPO"
REPO="$(cd "$REPO" && pwd -P)"
command -v jq >/dev/null || die "jq is required"
[ -n "$FIXKEYRE" ] && [ "$FIXRE_SET" = 0 ] && FIXRE=""
KEYDEFAULT=0
if [ -z "$KEYRE" ]; then
  if [ -n "$FIXKEYRE" ]; then KEYRE="$FIXKEYRE"; else KEYRE='[A-Z][A-Z]+[A-Z0-9]*-[0-9]+'; KEYDEFAULT=1; fi
fi
# The default key shape is two or more capitals, a dash and digits; these well-known prefixes (SHA-256, UTF-8, CVE-2024-1) are not keys.
KEYDENY=" SHA UTF ISO RFC CVE CWE AES RSA TLS SSL HTTP IEEE ECMA PEP "
for re in "$FIXRE" "$FIXKEYRE" "$PRRE" "$KEYRE" "$EXCL"; do
  [ -n "$re" ] || continue
  rc=0; grep -E -e "$re" </dev/null >/dev/null 2>&1 || rc=$?
  [ "$rc" -le 1 ] || die "not a valid extended regular expression: $re"
done

# --since as a UTC epoch (integer arithmetic: no date -j / date -d).
SINCE_EP=0
if [ -n "$SINCE" ]; then
  [[ $SINCE =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]] || die "--since takes YYYY-MM-DD, not '$SINCE'"
  y=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[2]})); d=$((10#${BASH_REMATCH[3]}))
  [ "$m" -ge 1 ] && [ "$m" -le 12 ] || die "--since: month out of range"
  ml=31; case "$m" in 4|6|9|11) ml=30 ;; 2) ml=28; if [ $((y % 4)) = 0 ] && { [ $((y % 100)) != 0 ] || [ $((y % 400)) = 0 ]; }; then ml=29; fi ;; esac
  [ "$d" -ge 1 ] && [ "$d" -le "$ml" ] || die "--since: day out of range"
  [ "$m" -le 2 ] && y=$((y - 1))
  era=$((y / 400)); yoe=$((y - era * 400)); mp=$(((m + 9) % 12)); doy=$(((153 * mp + 2) / 5 + d - 1))
  doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
  SINCE_EP=$(((era * 146097 + doe - 719468) * 86400))
fi

# Every git call reads only, and runs no program the mined repository names: its config (textconv, external diff, gpg.program, fsmonitor,
# hooks) is never allowed to start one (the wrapper below, plus --no-textconv, --no-ext-diff and --no-show-signature on each call that
# could use them). Paths print raw (no octal quoting of non-ASCII), with the a/ b/ prefixes whatever the user's config says.
g() { git -c core.quotePath=false -c diff.noprefix=false -c diff.mnemonicPrefix=false -c diff.external= -c log.showSignature=false \
  -c core.fsmonitor=false -c core.hooksPath=/dev/null -C "$REPO" "$@" </dev/null; }
g rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not a git work tree: $REPO"
BASESHA="$(g rev-parse --verify --quiet "$BASE^{commit}")" || die "no such branch or commit in $REPO: $BASE"

# Where the output goes: checked before any work is done.
ensure_dir() {  # <dir>: a directory of ours, never a link; created 0700
  if [ -L "$1" ]; then die "refusing a symlink: $1"; fi
  if [ -e "$1" ]; then
    [ -d "$1" ] || die "not a directory: $1"
    [ -O "$1" ] || die "not owned by you: $1"
    chmod 700 "$1" || die "cannot set 0700 on $1"    # a directory that existed with a wider mode is closed
  else
    mkdir "$1" || die "cannot create $1"
  fi
}
if [ -z "$OUT" ]; then
  if [ -n "${ASDLC_REPLAY_HOME-}" ]; then HOME_DIR="$ASDLC_REPLAY_HOME"
  else [ -n "${HOME-}" ] || die "no HOME and no ASDLC_REPLAY_HOME"; HOME_DIR="${HOME%/}/.asdlc/replay"; fi
  case "$HOME_DIR" in /*) ;; *) die "ASDLC_REPLAY_HOME must be an absolute path" ;; esac
  SLUG="$(cd "$REPO" && asdlc_ledger_slug)" || die "cannot work out the repository slug for $REPO"
  [ -e "$HOME_DIR" ] || mkdir -p "$HOME_DIR" || die "cannot create $HOME_DIR"   # umask 077: every directory it makes is 0700
  ensure_dir "$HOME_DIR"; ensure_dir "$HOME_DIR/$SLUG"
  OUT="$HOME_DIR/$SLUG/candidates.jsonl"
else
  [ -d "$(dirname "$OUT")" ] || die "--out: no such directory: $(dirname "$OUT")"
fi
[ ! -L "$OUT" ] || die "refusing a symlink: $OUT"
{ [ ! -e "$OUT" ] || [ -f "$OUT" ]; } || die "--out is not a regular file: $OUT"

W="$(mktemp -d)" || fail "cannot make a temp dir"
TMPOUT=""
trap 'rm -rf "$W"; [ -z "$TMPOUT" ] || rm -f "$TMPOUT"' EXIT

# ---- awk pieces (mawk-safe) ------------------------------------------------------------------
UNQ_AWK='
function unq(s,   o, i, c, n, d) {            # C-unquote a path git printed in double quotes
  s = substr(s, 2, length(s) - 2); o = ""; i = 1
  while (i <= length(s)) {
    c = substr(s, i, 1)
    if (c != "\\") { o = o c; i++; continue }
    i++; c = substr(s, i, 1)
    if (c ~ /[0-7]/) { n = 0; d = 0; while (d < 3 && substr(s, i, 1) ~ /[0-7]/) { n = n * 8 + substr(s, i, 1); i++; d++ }; if (n > 0) o = o sprintf("%c", n); continue }
    if (c == "t") o = o "\t"; else if (c == "n") o = o "\n"; else if (c == "a") o = o "\a"; else if (c == "b") o = o "\b"
    else if (c == "f") o = o "\f"; else if (c == "r") o = o "\r"; else if (c == "v") o = o "\v"; else o = o c
    i++
  }
  return o
}'
# git diff --numstat -> "<path>\t<added+deleted>" (renames shown as their new path; binary counts 0; paths with a tab are skipped)
NUMSTAT_AWK="$UNQ_AWK"'
BEGIN { FS = "\t"; OFS = "\t" }
{ a = ($1 == "-") ? 0 : $1; d = ($2 == "-") ? 0 : $2; p = $3
  for (i = 4; i <= NF; i++) p = p "\t" $i
  if (p ~ /^"/) p = unq(p)
  if (index(p, " => ") > 0) {
    i = index(p, "{"); j = index(p, "}")
    if (i > 0 && j > i) { mid = substr(p, i + 1, j - i - 1); k = index(mid, " => "); if (k > 0) { p = substr(p, 1, i - 1) substr(mid, k + 4) substr(p, j + 1); gsub("//", "/", p) } }
    else p = substr(p, index(p, " => ") + 4)
  }
  if (index(p, "\t") == 0 && index(p, "\n") == 0) print p, a + d }'
# git diff -U0 -> "<old path>\t<first old line>\t<old line count>" for every hunk that removes or changes lines
HUNK_AWK="$UNQ_AWK"'
BEGIN { OFS = "\t" }
rem_o > 0 || rem_n > 0 { c = substr($0, 1, 1); if (c == "-") rem_o--; else if (c == "+") rem_n--; next }
/^diff --git / { path = ""; inhdr = 1; next }
inhdr && /^--- / { p = substr($0, 5); sub(/\t$/, "", p); if (p ~ /^"/) p = unq(p); if (p == "/dev/null") path = ""; else path = substr(p, 3); next }
inhdr && /^\+\+\+ / { next }
/^@@ / { inhdr = 0
  split($2, a, ","); s = substr(a[1], 2); c = (a[2] == "") ? 1 : a[2]
  split($3, b, ","); c2 = (b[2] == "") ? 1 : b[2]
  rem_o = c; rem_n = c2
  if (path != "" && c > 0 && index(path, "\t") == 0) print path, s, c
  next }'
# git blame --porcelain -> "<sha>\t<orig line>\t<final line>\t<text>" (with P=<path> in the environment: the path before the text)
BLAME_AWK='
BEGIN { p = ENVIRON["P"] }
/^\t/ { if (have) { if (p != "") print sha "\t" orig "\t" fin "\t" p "\t" substr($0, 2); else print sha "\t" orig "\t" fin "\t" substr($0, 2) }; next }
{ if (length($1) >= 40 && $1 ~ /^[0-9a-f]+$/ && NF >= 3 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/) { sha = $1; orig = $2; fin = $3; have = 1 } }'
HEADTAB_AWK='
/^\t/ { next }
{ if (length($1) >= 40 && $1 ~ /^[0-9a-f]+$/ && NF >= 3 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/) print $1 "\t" $2 "\t" $3 }'

# <file> <path column>: the rows whose path does not match --exclude (a row with an empty --exclude always stays)
filter_excl() {
  if [ -z "$EXCL" ]; then cat "$1"; return 0; fi
  cut -f"$2" "$1" | grep -n -E -e "$EXCL" | cut -d: -f1 > "$W/ex.n" || true
  awk 'FILENAME == ARGV[1] { ex[$1] = 1; next } !(FNR in ex)' "$W/ex.n" "$1"
}

# ---- 1. first-parent history: the PRs and the commit -> PR map --------------------------------
# bringers: <idx> <sha> <kind> <first parent> <head> <time> <pr number>; kind is merge, squash, direct or other.
# map.all: <sha> <idx> of the first-parent commit that brought each commit to the base (the first one in merge order).
# map.pr: the same, only for the commits that PRs brought.
g log --no-show-signature --first-parent --reverse --format='%H %P%x09%ct%x09%s' "$BASESHA" -- > "$W/fp.log" || fail "git log failed"
idx=0
{
  while IFS="$TAB" read -r hd ct subj; do
    # shellcheck disable=SC2086
    set -- $hd; sha="$1"; shift
    np=$#; p1="${1-}"; idx=$((idx + 1)); kind=direct; prn=""; head=""
    if [[ $subj =~ $PRRE ]]; then
      if [ "$np" -ge 2 ]; then kind=merge; head="$2"; elif [ "$np" -eq 1 ]; then kind=squash; head="$sha"; fi
      mt="${BASH_REMATCH[0]}"
      case "$mt" in *"#"*) prn="${mt##*#}"; prn="${prn%%[!0-9]*}" ;; esac
    elif [ "$np" -ge 2 ]; then kind=other; fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$idx" "$sha" "$kind" "$p1" "$head" "$ct" "$prn"
    if [ "$np" -ge 2 ]; then
      g rev-list "$sha" "^$p1" | while IFS= read -r s; do
        printf '%s\t%s\n' "$s" "$idx" >&3
        case "$kind" in merge) printf '%s\t%s\n' "$s" "$idx" >&4 ;; esac
      done
    else
      printf '%s\t%s\n' "$sha" "$idx" >&3
      case "$kind" in squash) printf '%s\t%s\n' "$sha" "$idx" >&4 ;; esac
    fi
  done < "$W/fp.log"
} > "$W/bringers" 3> "$W/map.all.u" 4> "$W/map.pr.u" || fail "reading the first-parent history failed"
LC_ALL=C sort -t "$TAB" -k1,1 "$W/map.all.u" > "$W/map.all"
LC_ALL=C sort -t "$TAB" -k1,1 "$W/map.pr.u" > "$W/map.pr"

# ---- 2. the fix commits ----------------------------------------------------------------------
g log --no-show-signature --no-merges --format='%x01%H%x09%ct%n%B' "$BASESHA" -- > "$W/raw.log" || fail "git log failed"
awk -v RS="\001" -v FS="\n" -v sf="$W/f.sha" -v subf="$W/f.subj" -v fullf="$W/f.full" '
  $1 ~ /^[0-9a-f]+\t[0-9]+$/ {
    print $1 > sf
    print $2 > subf
    m = ""; for (i = 2; i <= NF; i++) { if ($i == "" && i == NF) continue; m = m (m == "" ? "" : " ") $i }
    print m > fullf }' "$W/raw.log"
: >> "$W/f.sha"; : >> "$W/f.subj"; : >> "$W/f.full"
: > "$W/f.hit"
if [ -n "$FIXRE" ]; then
  if [ "$SUBJ_ONLY" = 1 ]; then src="$W/f.subj"; else src="$W/f.full"; fi
  grep -n -i -E -e "$FIXRE" "$src" | cut -d: -f1 >> "$W/f.hit" || true
fi
if [ -n "$FIXKEYRE" ]; then
  grep -n -E -e "$FIXKEYRE" "$W/f.full" | cut -d: -f1 >> "$W/f.hit" || true
fi
LC_ALL=C sort -un "$W/f.hit" > "$W/f.hit.s"
# fixes.tsv: <sha> <bringer idx> <fix_time = the bringer's time>, newest first as git printed them
awk -F'\t' -v since="$SINCE_EP" '
  FILENAME == ARGV[1] { want[$1] = 1; next }
  FILENAME == ARGV[2] { if (FNR in want) { fix[++nf] = $1; ft[nf] = $2 }; next }
  FILENAME == ARGV[3] { m[$1] = $2; next }
  { ct[$1] = $6 }
  END { for (i = 1; i <= nf; i++) { id = m[fix[i]]; if (id == "") continue; t = ct[id]; if (t + 0 < since + 0) continue; print fix[i] "\t" id "\t" t } }' \
  "$W/f.hit.s" "$W/f.sha" "$W/map.all" "$W/bringers" > "$W/fixes.tsv"

# ---- 3. per fix: blame, map to PRs, filter, head coordinates ---------------------------------
: > "$W/pairs.tsv"; : > "$W/rows.tsv"; : > "$W/prsize"
bring() { awk -F'\t' -v i="$1" '$1 == i { print; exit }' "$W/bringers"; }
pr_size() {  # <idx> <kind> <p1> <head> <sha>: sets PR_FILES PR_LINES (cached)
  local line base
  line="$(awk -F'\t' -v i="$1" '$1 == i { print; exit }' "$W/prsize")"
  if [ -n "$line" ]; then IFS="$TAB" read -r _ PR_FILES PR_LINES <<< "$line"; return 0; fi
  PR_FILES=999999; PR_LINES=999999
  if [ "$2" = merge ]; then base="$(g merge-base "$3" "$4" 2>/dev/null)" || base=""; else base="$3"; fi
  if [ -n "$base" ] && g diff --numstat -M --no-ext-diff --no-textconv "$base" "$4" -- > "$W/pr.num" 2>/dev/null; then
    awk 'BEGIN { FS = "\t" } { n++; if ($1 != "-") l += $1 + $2 } END { print n + 0 "\t" l + 0 }' "$W/pr.num" > "$W/pr.sz"
    IFS="$TAB" read -r PR_FILES PR_LINES < "$W/pr.sz"
  fi
  printf '%s\t%s\t%s\n' "$1" "$PR_FILES" "$PR_LINES" >> "$W/prsize"
}

while IFS="$TAB" read -r fix fidx ftime; do
  # the size of the fix comes first: nothing else is read for a fix that is too big or touches only excluded paths
  g diff --numstat -M --no-ext-diff --no-textconv "$fix^" "$fix" -- 2>/dev/null | awk "$NUMSTAT_AWK" > "$W/fx.num" || continue
  filter_excl "$W/fx.num" 1 > "$W/fx.kept" || true
  [ -s "$W/fx.kept" ] || continue
  flines="$(awk -F'\t' '{ s += $2 } END { print s + 0 }' "$W/fx.kept")"
  [ "$flines" -le "$MAXFIX" ] || continue
  g diff -U0 -M --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ "$fix^" "$fix" -- 2>/dev/null | awk "$HUNK_AWK" > "$W/fx.hunks.all" || continue
  filter_excl "$W/fx.hunks.all" 1 > "$W/fx.hunks" || true
  [ -s "$W/fx.hunks" ] || continue
  # blame the removed lines at the fix's parent, one blame per file with all its ranges
  : > "$W/bl.raw"
  cur=""; args=()
  flush_blame() {
    [ -n "$cur" ] || return 0
    g blame --no-textconv --porcelain -w -M "${args[@]}" "$fix^" -- "$cur" 2>/dev/null | P="$cur" awk "$BLAME_AWK" >> "$W/bl.raw" || true
  }
  while IFS="$TAB" read -r hp hs hc; do
    if [ "$hp" != "$cur" ]; then flush_blame; cur="$hp"; args=(); fi
    args+=(-L "$hs,$((hs + hc - 1))")
  done < "$W/fx.hunks"
  flush_blame
  [ -s "$W/bl.raw" ] || continue
  LC_ALL=C sort -t "$TAB" -k1,1 "$W/bl.raw" > "$W/bl.sorted"
  # sha, idx, orig, final, path, text: only commits a PR brought
  LC_ALL=C join -t "$TAB" -1 1 -2 1 "$W/map.pr" "$W/bl.sorted" > "$W/bl.joined" || true
  [ -s "$W/bl.joined" ] || continue
  cut -f2 "$W/bl.joined" | LC_ALL=C sort -u > "$W/pr.idx"
  key=""; keydone=0
  while IFS= read -r pidx; do
    [ "$pidx" != "$fidx" ] || continue                       # a fix inside its own PR
    b="$(bring "$pidx")"
    IFS="$TAB" read -r _ psha kind p1 head ptime pnum <<< "$b"   # a PR row has no empty field before the last
    [ "$ftime" -ge "$ptime" ] || continue
    gap=$(((ftime - ptime) / 86400))
    [ "$gap" -le "$MAXGAP" ] || continue
    pr_size "$pidx" "$kind" "$p1" "$head"
    [ "$PR_FILES" -le "$MAXPRF" ] && [ "$PR_LINES" -le "$MAXPRL" ] || continue
    if [ "$keydone" = 0 ]; then
      keydone=1; msg="$(g log --no-show-signature -1 --format=%B "$fix")"
      rest="$msg"
      while [[ $rest =~ $KEYRE ]]; do
        cand="${BASH_REMATCH[0]}"
        if [ "$KEYDEFAULT" = 1 ]; then case "$KEYDENY" in *" ${cand%%-*} "*) rest="${rest#*"$cand"}"; continue ;; esac; fi
        key="$cand"; break
      done
      case "$key" in *"$TAB"*|*$'\n'*|*$'\r'*) key="" ;; esac   # a key that would break a row is no key
    fi
    pk="${fix:0:10}-$pidx"
    awk -F'\t' -v i="$pidx" '$2 == i' "$W/bl.joined" > "$W/pair.rows"
    cut -f5 "$W/pair.rows" | LC_ALL=C sort -u > "$W/pair.paths"
    while IFS= read -r path; do
      hpath="$path"
      if ! g cat-file -e "$head:$path" 2>/dev/null; then    # renamed between the PR head and the fix: the path the review saw
        g diff --name-status -M --no-ext-diff --no-textconv "$head" "$fix^" -- 2>/dev/null | P="$path" awk -F'\t' '$1 ~ /^R/ && $3 == ENVIRON["P"] { print $2; exit }' > "$W/hpath" || : > "$W/hpath"
        IFS= read -r hpath < "$W/hpath" || hpath="$path"
        [ -n "$hpath" ] || hpath="$path"
      fi
      g blame --no-textconv --porcelain -w -M "$head" -- "$hpath" 2>/dev/null | awk "$HEADTAB_AWK" > "$W/head.tab" || : > "$W/head.tab"
      PK="$pk" PATHV="$path" HPATH="$hpath" awk -F'\t' -v OFS='\t' '
        BEGIN { pk = ENVIRON["PK"]; path = ENVIRON["PATHV"]; hpath = ENVIRON["HPATH"] }
        FILENAME == ARGV[1] { H[$1 SUBSEP $2] = $3; next }
        $5 == path {
          t = $6; for (i = 7; i <= NF; i++) t = t OFS $i
          hl = ((($1 SUBSEP $3) in H) ? H[$1 SUBSEP $3] : "")
          print pk, path, $4, (hl == "" ? "" : hpath), hl, substr($1, 1, 10), t }' "$W/head.tab" "$W/pair.rows" >> "$W/rows.tsv"
    done < "$W/pair.paths"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pk" "$pnum" "$psha" "$ptime" "$PR_FILES" "$PR_LINES" "$key" "$fix" "$ftime" "$flines" "$gap" >> "$W/pairs.tsv"
  done < "$W/pr.idx"
done < "$W/fixes.tsv"

# ---- 4. the output lines ---------------------------------------------------------------------
cat > "$W/emit.jq" <<'JQ'
def redact:
  .
  | gsub("-----BEGIN [A-Z ]*PRIVATE KEY-----"; "[redacted]")
  | gsub("AKIA[0-9A-Z]{16}"; "[redacted]")
  | gsub("ghp_[A-Za-z0-9]{36}"; "[redacted]")
  | gsub("github_pat_[A-Za-z0-9_]{22,}"; "[redacted]")
  | gsub("xox[abprs]-[A-Za-z0-9-]{10,}"; "[redacted]")
  | gsub("ATATT[A-Za-z0-9_=-]{20,}"; "[redacted]")
  | gsub("ATBB[A-Za-z0-9_=-]{20,}"; "[redacted]")
  | gsub("eyJ[A-Za-z0-9_-]{8,}\\.eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]*"; "[redacted]")
  | gsub("[Bb]earer[ ]+[A-Za-z0-9._~+/=-]{8,}"; "[redacted]")
  | gsub("sk-[A-Za-z0-9_-]{20,}"; "[redacted]")
  | gsub("sk_live_[A-Za-z0-9]{16,}"; "[redacted]")
  | gsub("glpat-[A-Za-z0-9_-]{20,}"; "[redacted]")
  | gsub("npm_[A-Za-z0-9]{36}"; "[redacted]")
  | gsub("AIza[A-Za-z0-9_-]{35}"; "[redacted]")
  | gsub("gh[osur]_[A-Za-z0-9]{36}"; "[redacted]")
  | gsub("(?<s>[A-Za-z][A-Za-z0-9+.-]*://)[^/ :@]+:[^@ /]+@"; "\(.s)[redacted]@")
  | gsub("(?<n>[A-Za-z0-9_.-]*(key|secret|token|password|passwd|pass|pwd)[A-Za-z0-9_.-]*[\"']?[ \\t]*[=:][ \\t]*)(\"[^\"]*\"|'[^']*'|[^ \\t,;)\"']+)"; "\(.n)[redacted]"; "i");
def cut80:
  explode
  | reduce .[] as $c ({n: 0, o: [], s: false};
      if .s then .
      else (if $c < 128 then 1 elif $c < 2048 then 2 elif $c < 65536 then 3 else 4 end) as $w
           | if .n + $w > 80 then .s = true else .n += $w | .o += [$c] end end)
  | .o | implode;
def nz: if . == "" then null else . end;
def score($key; $n; $fl; $gap):
  (if $key != null then 25 else 0 end) + ([$n, 5] | min) * 8
  + (if $fl <= 20 then 20 elif $fl <= 60 then 10 else 0 end)
  + (if $gap <= 14 then 15 elif $gap <= 30 then 5 else 0 end);
($rows | split("\n") | map(select(length > 0) | split("\t")) | group_by(.[0]) | map({key: .[0][0], value: .}) | from_entries) as $by
| [ $pairs | split("\n") | map(select(length > 0) | split("\t"))[]
    | . as $p
    | (($by[$p[0]] // [])
       | map({file: .[1], line: (.[2] | tonumber),
              head_file: (.[3] | nz),
              head_line: (.[4] | if . == "" then null else tonumber end),
              sha10: .[5],
              text: (.[6:] | join("\t") | rtrimstr("\r") | redact | cut80)}
             | if $notext == 1 then del(.text) else . end)
       | sort_by([.file, .line])) as $bl
    | ($p[6] | nz) as $key
    | {pr: ($p[1] | if . == "" then null else tonumber end), pr_merge: $p[2], pr_time: ($p[3] | tonumber),
       pr_files: ($p[4] | tonumber), pr_lines: ($p[5] | tonumber), key: $key, fix: $p[7], fix_time: ($p[8] | tonumber),
       fix_lines: ($p[9] | tonumber), gap_days: ($p[10] | tonumber), blames: $bl}
    | . + {score: score($key; ($bl | length); .fix_lines; .gap_days), v: 1} ]
| sort_by([-.score, .gap_days, .fix, .pr_merge])[]
JQ
jq -n -c --rawfile pairs "$W/pairs.tsv" --rawfile rows "$W/rows.tsv" --argjson notext "$NOTEXT" -f "$W/emit.jq" > "$W/out.jsonl" || fail "jq could not build the output"
N="$(wc -l < "$W/out.jsonl" | tr -d ' ')"
TMPOUT="$(mktemp "$(dirname "$OUT")/.cand.XXXXXX")" || fail "cannot write in $(dirname "$OUT")"   # unpredictable name, created 0600, never a link
cat "$W/out.jsonl" > "$TMPOUT" || fail "cannot write $OUT"
mv -f "$TMPOUT" "$OUT" || fail "cannot write $OUT"
TMPOUT=""
printf 'candidates: %s\npath: %s\n' "$N" "$OUT"
