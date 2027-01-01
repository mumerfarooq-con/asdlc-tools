#!/usr/bin/env bash
# replay-score.sh: score a saved review report against escape candidates, by location (a maintainer tool, not part of either plugin).
#
# For each escape in a candidate file (escape-mine.sh, format in schema.md) the question is: did the report cite one of the
# lines the escaped bug lived on, and how strongly? Whether the finding names the right mechanism stays with a human.
#
# Usage: replay-score.sh --candidate <file> --report <file> [--line <n>] [--window 10] [--table]
#   --candidate <file>  the candidate JSON Lines file
#   --report <file>     the saved report: a markdown review (solo, council or chair), the JSON of `claude -p --output-format json`
#                       whose .result embeds a JSON list of findings (file, line keys), or an impact report (table rows marked
#                       needs change / unsure / fine). The kind is detected.
#   --line <n>          score only the n-th candidate line (1 based; default: all)
#   --window <n>        lines either side of a cited line that still count (default 10)
#   --table             print one summary line instead of the JSON lines
# Output, one JSON line per escape: {fix, pr, verdict, best:{file, line, severity, source} or null, cited_files:n, score_v:2}
#   caught    = a finding rated BLOCKER or MAJOR (or a [T..] tag, or impact "needs change") on the same file, a line within the window
#   weak      = a finding on that file with a line within the window rated lower or not rated, impact "unsure", or only a
#               "Human must read" row (a line in the window is required)
#   file-only = the file is cited but no line within the window: a file-only mention, or findings elsewhere in the file
#               (score_v 2; score_v 1 called these weak or missed)
#   missed    = nothing. Per escape the best verdict over its blamed lines counts. Lines are the head coordinates (head_file,
#   head_line; file and line when head_line is null). Paths match when equal or when one is a path suffix of the other.
#
# Exit codes: 0 scored (also when the report cites nothing), 1 a jq or awk step failed, 2 usage error or an unreadable or invalid input.
set -euo pipefail
export LC_ALL=C

usage() { sed -n '2,/^# Exit codes:/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
die() { echo "replay-score: $*" >&2; exit 2; }
fail() { echo "replay-score: $*" >&2; exit 1; }

CAND=""; REPORT=""; SEL=0; WINDOW=10; TABLE=0
need() { [ "$2" -ge 2 ] || die "$1 needs a value"; }
num() { case "$2" in ''|*[!0-9]*) die "$1 takes a non-negative number, not '$2'" ;; esac; }
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --candidate) need "$1" $#; CAND="$2"; shift 2 ;;
    --report) need "$1" $#; REPORT="$2"; shift 2 ;;
    --line) need "$1" $#; num "$1" "$2"; [ "$2" -ge 1 ] || die "--line counts from 1"; SEL="$2"; shift 2 ;;
    --window) need "$1" $#; num "$1" "$2"; WINDOW="$2"; shift 2 ;;
    --table) TABLE=1; shift ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done
[ -n "$CAND" ] || { usage >&2; die "--candidate is required"; }
[ -n "$REPORT" ] || { usage >&2; die "--report is required"; }
[ -f "$CAND" ] && [ -r "$CAND" ] || die "cannot read the candidate file: $CAND"
[ -f "$REPORT" ] && [ -r "$REPORT" ] || die "cannot read the report: $REPORT"
command -v jq >/dev/null || die "jq is required"

TMP="$(mktemp -d)" || fail "cannot make a temporary directory"
trap 'rm -rf "$TMP"' EXIT

# ---- the candidates: one row per blamed line, in head coordinates ---------------------------------
jq -sr --argjson sel "$SEL" '
  to_entries[] | select($sel == 0 or .key + 1 == $sel) | .key as $i | .value as $c
  | $c.blames[]
  | (if .head_line != null then [.head_file, .head_line] else [.file, .line] end) as $h
  | [($i + 1), $c.fix, ($c.pr // ""), $h[0], $h[1]] | @tsv' "$CAND" > "$TMP/blames.tsv" 2>"$TMP/err" ||
  die "the candidate file is not valid candidate JSON Lines: $(head -n 1 "$TMP/err")"
[ "$SEL" -eq 0 ] || [ -s "$TMP/blames.tsv" ] || die "no candidate on line $SEL"

# ---- the report reader: findings as TSV  path, first line, last line, severity, strong(0/1), rank, source ----
cat > "$TMP/extract.awk" <<'AWK_EOF'
# Variables: mode = review | impact. Reads markdown, writes the findings.
function has(u, l, nm, heading,   up, cp) {
  up = toupper(nm); cp = toupper(substr(nm, 1, 1)) substr(nm, 2)
  if (u ~ ("[^A-Za-z]" up "S?[^A-Za-z]")) return 1
  if (u ~ ("([*|\\[(]|: ?)[ ]*" cp "s?[^A-Za-z]")) return 1
  if (heading && l ~ ("[^a-z]" nm "s?[^a-z]")) return 1
  return 0
}
# sets SL (label) and SR (rank; 0 = none)
function sev(s, heading,   u, l) {
  SL = ""; SR = 0
  u = " " s " "; l = tolower(u)
  if (has(u, l, "blocker", heading)) { SL = "BLOCKER"; SR = 6; return }
  if (has(u, l, "major", heading)) { SL = "MAJOR"; SR = 5; return }
  if (match(s, /\[T-?[0-9][0-9A-Za-z._-]*\]/)) { SL = substr(s, RSTART, RLENGTH); SR = 5; return }
  if (l ~ /[^a-z]should[- ]fix[^a-z]/) { SL = "should-fix"; SR = 4; return }
  if (has(u, l, "minor", heading)) { SL = "MINOR"; SR = 3; return }
  if (l ~ /[^a-z]nit(s|pick|picks)?[^a-z]/) { SL = "nit"; SR = 2; return }
}
function emit(p, lo, hi, lab, rk, src,   cl) {
  cl = (rk >= 5 && src != "must-read") ? 1 : 0
  printf "%s\t%s\t%s\t%s\t%d\t%d\t%s\n", p, lo, hi, lab, cl, rk, src
}
function cleanpath(p) {
  gsub(/\001/, " ", p)
  while (p ~ /^\.\//) p = substr(p, 3)
  if (p == "" || p ~ /^\/\// || p !~ /[.\/]/ || p !~ /[A-Za-z]/) return ""
  return p
}
function cites(s0, lab, rk, src,   s, n, parts, i, c, w, out, t, tok, p, sp, m, items, k, a, b, rest, rest2, par) {
  s = " " s0 " "
  n = split(s, parts, "`")
  out = parts[1]
  for (i = 2; i <= n; i++) {                        # a closed backtick span that is one path (maybe with spaces, maybe with :N)
    c = parts[i]
    if (i % 2 == 0 && i < n && c ~ /^[^ :][^:]*(:~?[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*)?$/) {
      w = c; sub(/ .*/, "", w)
      if (w ~ /[.\/]/) gsub(/ /, "\001", c)
    }
    out = out c
  }
  t = out; rest = ""
  while (match(t, CITE)) {                          # path:N  path:N-M  path:N,M  path:~N
    tok = substr(t, RSTART, RLENGTH); rest = rest substr(t, 1, RSTART - 1) " "; t = substr(t, RSTART + RLENGTH)
    p = index(tok, ":"); sp = substr(tok, p + 1); p = cleanpath(substr(tok, 1, p - 1))
    if (p == "") continue
    gsub(/~/, "", sp)
    m = split(sp, items, ",")
    for (k = 1; k <= m; k++) {
      a = items[k]; b = a
      if (index(a, "-")) { b = substr(a, index(a, "-") + 1); a = substr(a, 1, index(a, "-") - 1) }
      a += 0; b += 0; if (b < a) b = a
      emit(p, a, b, lab, rk, src)
    }
  }
  t = rest t; rest2 = ""
  while (match(t, LINEFORM)) {                      # path (~line N)  path (line N-M)
    tok = substr(t, RSTART, RLENGTH); rest2 = rest2 substr(t, 1, RSTART - 1) " "; t = substr(t, RSTART + RLENGTH)
    p = index(tok, "("); par = substr(tok, p); p = tok; sub(/[ ]*\(.*/, "", p); p = cleanpath(p)
    if (p == "") continue
    gsub(/[^0-9-]+/, "", par)
    a = par; b = par
    if (index(par, "-")) { a = substr(par, 1, index(par, "-") - 1); b = substr(par, index(par, "-") + 1) }
    a += 0; b += 0; if (b < a) b = a
    emit(p, a, b, lab, rk, src)
  }
  t = rest2 t
  while (match(t, PCP)) {                           # a file named without a line
    tok = substr(t, RSTART, RLENGTH); t = substr(t, RSTART + RLENGTH)
    sub(/[.!?]+$/, "", tok)
    p = cleanpath(tok)
    if (p == "" || p ~ /^[0-9]/ || p == "e.g" || p == "i.e") continue
    w = p; sub(/.*\./, "", w)
    if (p ~ /\.[A-Za-z][A-Za-z0-9]*$/ && length(w) <= 6) emit(p, "", "", lab, rk, src)
  }
}
function impact_row(line,   n, c, i, x, st, rest) {
  if (line !~ /^[ \t]*\|/) return
  n = split(line, c, "|"); st = ""
  for (i = 1; i <= n && st == ""; i++) {
    x = tolower(c[i]); gsub(/\([^)]*\)/, "", x); gsub(/[*`_ \t.]/, "", x)
    if (x ~ /^(needschange|needs-change|unsure|fine)$/) { st = x; c[i] = "" }
  }
  if (st == "" || st == "fine") return
  rest = ""; for (i = 1; i <= n; i++) rest = rest " " c[i]
  if (st == "unsure") cites(rest, "unsure", 2, "impact"); else cites(rest, "needs change", 5, "impact")
}
BEGIN {
  PC = "[^] \t`'\"()<>|*,;:=[{}]"
  PCP = PC "+"
  CITE = PC "+:~?[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*"
  LINEFORM = PC "+[ ]*\\((~ ?|approx\\.? ?)?(line|lines|L)[ ]?~?[0-9]+(-[0-9]+)?\\)"
  mustread = 0; hsl = ""; hsr = 0; lsl = ""; lsr = 0
}
{
  line = $0; sub(/\r$/, "", line)
  gsub(/–/, "-", line)
  gsub(/—|“|”|‘|’|…|«|»|•|·|→|✓|✗/, " ", line)
  if (mode == "impact") { impact_row(line); next }
  isrow = (line ~ /^[ \t]*\|/)
  if (isrow && line ~ /^[ \t|:-]+$/) next
  if (line ~ /^[ \t]*$/) { lsl = ""; lsr = 0; next }                 # a blank line ends a finding: its severity is not inherited by the next paragraph
  src = "review"
  if (line ~ /^[ \t]*#+[ \t]/) {                    # a heading: the severity of the finding below it
    sev(line, 1); hsl = SL; hsr = SR; lsl = ""; lsr = 0
    mustread = (tolower(line) ~ /human[ -]must[ -]read/) ? 1 : 0
    if (mustread) src = "must-read"
    if (SR > 0) cites(line, SL, SR, src); else cites(line, "unrated", 1, src)
    next
  }
  if (!isrow && length(line) < 100 && tolower(line) ~ /human[ -]must[ -]read/) mustread = 1
  if (mustread) src = "must-read"
  sev(line, 0)
  if (SR > 0) {
    lab = SL; rk = SR
    if (!isrow) { lsl = SL; lsr = SR }
  } else {
    if (!isrow && line ~ /^(\*\*|[-*+] |[0-9]+[.)] )/) { lsl = ""; lsr = 0 }
    if (lsr > 0) { lab = lsl; rk = lsr } else if (hsr > 0) { lab = hsl; rk = hsr } else { lab = "unrated"; rk = 1 }
  }
  cites(line, lab, rk, src)
}
AWK_EOF

is_impact() {  # a table row with a cell that is needs change, unsure or fine
  awk '{ sub(/\r$/, "") } /^[ \t]*\|/ { n = split($0, c, "|"); for (i = 1; i <= n; i++) { x = tolower(c[i]); gsub(/\([^)]*\)/, "", x); gsub(/[*`_ \t.]/, "", x)
         if (x ~ /^(needschange|needs-change|unsure|fine)$/) found = 1 } } END { exit found ? 0 : 1 }' "$REPORT"
}

# JSON findings: an array, or an object with a findings array, as TSV
JQ_FINDINGS='
  (if type == "array" then . elif (type == "object" and (.findings | type) == "array") then .findings else [] end)[]
  | select(type == "object") | select((.file // .path // "") != "")
  | ((.file // .path) | tostring | ltrimstr("./")) as $p
  | (.line // .line_start // .start_line // null) as $ln
  | (if ($ln | type) == "number" then [$ln, $ln]
     elif ($ln | type) == "string" then ($ln | capture("^~?(?<a>[0-9]+)(-(?<b>[0-9]+))?") // null | if . == null then [null, null] else [(.a | tonumber), ((.b // .a) | tonumber)] end)
     else [null, null] end) as $r
  | ((.severity // .sev // .level // .priority // null) | if . == null then null else tostring end) as $s
  | ($s // "unrated") as $lab
  | (if $s == null then [0, 1]
     elif ($s | test("^(blocker|critical)$"; "i")) then [1, 6]
     elif ($s | test("^(major|high)$"; "i") or test("^\\[?T-?[0-9]")) then [1, 5]
     elif ($s | test("^(should-fix|should fix)$"; "i")) then [0, 4]
     elif ($s | test("^(minor|medium|low)$"; "i")) then [0, 3]
     else [0, 2] end) as $k
  | [$p, $r[0], $r[1], $lab, $k[0], $k[1], "json"] | @tsv'

json_list() {  # prints the findings list found in the report's text, or nothing
  local f="$1" txt="$TMP/result.txt" b n
  if jq -e 'type == "array" or (type == "object" and (.findings | type) == "array")' "$f" >/dev/null 2>&1; then cat "$f"; return 0; fi
  jq -e '.result != null' "$f" >/dev/null 2>&1 || die "the report's result is null: the run produced no text to score"
  jq -r '.result | if type == "string" then . else tojson end' "$f" > "$txt"
  rm -f "$TMP"/blk.*
  awk -v d="$TMP" '/^[ \t]*```/ { if (inb) { inb = 0 } else { inb = 1; n++ }; next } inb { print > (d "/blk." n) }' "$txt"
  for b in "$TMP"/blk.*; do
    [ -f "$b" ] || continue
    if jq -e 'type == "array" or (type == "object" and (.findings | type) == "array")' "$b" >/dev/null 2>&1; then cat "$b"; return 0; fi
  done
  if jq -e 'type == "array"' "$txt" >/dev/null 2>&1; then cat "$txt"; return 0; fi
  # a list in the prose: from the first "[ {" to the last "]" that makes valid JSON (the prose may hold a later "]")
  tr '\n' ' ' < "$txt" | awk '{ if (match($0, /\[ *\{/)) print substr($0, RSTART) }' > "$TMP/bare.start"
  [ -s "$TMP/bare.start" ] || return 0
  awk '{ for (i = length($0); i > 0; i--) if (substr($0, i, 1) == "]") print i }' "$TMP/bare.start" | head -n 200 > "$TMP/bare.ends" || true
  while IFS= read -r n; do
    head -c "$n" "$TMP/bare.start" > "$TMP/bare.json"
    if jq -e 'type == "array"' "$TMP/bare.json" >/dev/null 2>&1; then cat "$TMP/bare.json"; return 0; fi
  done < "$TMP/bare.ends"
  return 0
}

if jq -e 'type == "array" or (type == "object" and (has("result") or (.findings | type) == "array"))' "$REPORT" >/dev/null 2>&1; then
  KIND=json
  json_list "$REPORT" > "$TMP/list.json"
  if [ -s "$TMP/list.json" ]; then jq -r "$JQ_FINDINGS" "$TMP/list.json" > "$TMP/findings.tsv" || fail "cannot read the findings list"
  else : > "$TMP/findings.tsv"; fi
elif is_impact; then
  KIND=impact
  awk -v mode=impact -f "$TMP/extract.awk" "$REPORT" > "$TMP/findings.tsv" || fail "cannot read the impact report"
else
  KIND=review
  awk -v mode=review -f "$TMP/extract.awk" "$REPORT" > "$TMP/findings.tsv" || fail "cannot read the review report"
fi
CITED="$(cut -f1 "$TMP/findings.tsv" | sort -u | awk 'END { print NR }')"
: "$KIND"

# ---- the verdicts ---------------------------------------------------------------------------------
cat > "$TMP/score.awk" <<'AWK_EOF'
function ends(s, t) { return length(s) >= length(t) && substr(s, length(s) - length(t) + 1) == t }
function pm(a, b) { return a == b || ends(a, "/" b) || ends(b, "/" a) }
function flush(   v) {
  if (cur == "") return
  # these verdict ranks (2000 caught, 1000 weak, 500 file-only) repeat as the order in replay-run.sh's per-PR ranking: change both together
  v = bs >= 2000 ? "caught" : (bs >= 1000 ? "weak" : (bs >= 500 ? "file-only" : "missed"))
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", cur, cfix, cpr, v, bfile, bline, bsev, bsrc
}
FILENAME == ARGV[1] { n++; fp[n] = $1; flo[n] = $2; fhi[n] = $3; fsev[n] = $4; fcl[n] = $5; frk[n] = $6; fsrc[n] = $7; next }
{
  if ($1 != cur) { flush(); cur = $1; cfix = $2; cpr = $3; bs = 0; bfile = ""; bline = ""; bsev = ""; bsrc = "" }
  file = $4; ln = $5 + 0
  for (i = 1; i <= n; i++) {
    if (!pm(file, fp[i])) continue
    if (flo[i] == "") s = 500 + 2 * frk[i]                                   # file-only: a mention with no line
    else if (ln >= flo[i] - W && ln <= fhi[i] + W) s = (fcl[i] == 1 ? 2000 : 1000) + 100 + frk[i]
    else s = 501 + 2 * frk[i]                                                # file-only: the file is cited, no line in the window
    if (s > bs) { bs = s; bfile = fp[i]; bline = flo[i]; bsev = fsev[i]; bsrc = fsrc[i] }
  }
}
END { flush() }
AWK_EOF
awk -F '\t' -v W="$WINDOW" -f "$TMP/score.awk" "$TMP/findings.tsv" "$TMP/blames.tsv" > "$TMP/verdicts.tsv" || fail "scoring failed"

jq -Rc --argjson cf "$CITED" '
  split("\t") | {fix: .[1], pr: (if .[2] == "" then null else (.[2] | tonumber) end), verdict: .[3],
    best: (if .[3] == "missed" then null
           else {file: .[4], line: (if .[5] == "" then null else (.[5] | tonumber) end), severity: .[6], source: .[7]} end),
    cited_files: $cf, score_v: 2}' "$TMP/verdicts.tsv" > "$TMP/out.jsonl" || fail "cannot write the verdicts"

if [ "$TABLE" -eq 1 ]; then
  jq -rs '"escapes \(length): caught \(map(select(.verdict == "caught")) | length), weak \(map(select(.verdict == "weak")) | length), file-only \(map(select(.verdict == "file-only")) | length), missed \(map(select(.verdict == "missed")) | length)"' "$TMP/out.jsonl"
else
  cat "$TMP/out.jsonl"
fi
