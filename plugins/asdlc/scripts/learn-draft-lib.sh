# shellcheck shell=bash
# The known-trap draft flow, in one library: the next id, the insert point, the hashes, the tree fingerprint,
# the gather record, the since-gather check and the draft check. Sourced by known-traps.sh and trap-write.sh
# (and the tests), never run; it sets no shell option. Written for bash 3.2 and mawk-safe awk. It sources
# learn-lib.sh (the parsers, LEARN_AWK, the path rule) and, through it, key-lib.sh (asdlc_is_key64). The
# access rules, the match and the path rule stay in learn-lib.sh.
# No double-source guard: a second source re-defines the same functions and constants, so it is idempotent.
#
# Constants
#   LEARN_RECORD_HEAD   'asdlc trap record v1'  (the record's first line)
#   LEARN_WHERE_AWK, LEARN_DRAFT_AWK   the insert point's and the draft check's awk programs
#
# Functions (each described below): learn_next_id, learn_trap_insert_point, learn_hash,
# learn_tree_fingerprint, learn_record_write, learn_record_read, learn_since_gather, learn_draft_check;
# helpers learn__sha, learn__fp_list, learn__tree_manifest, learn__key_ok, learn__causes_ok,
# learn__rpath_ok, learn__dochash_ok.
#
# A known-trap draft (known-traps.sh gather and prepare, and the human-only writer). Nothing here prints
# a byte of a draft, a docs file or the tree: only ids, keys, dates, hashes and fixed words.
#   learn_next_id <traps file>
#       T-<n>: the largest id learn_trap_ids finds (a near miss and a hand edit count, a fenced example
#       does not) plus 1, at least 3 digits (T-001 for a missing or empty file). Status 0.
#   learn_trap_insert_point <traps file>
#       where a new entry block goes, by the parsers' own reading of the file (their fences, their
#       marker, their entry heading rule): one line "<kept> <before> <after>". The new file is the first
#       <kept> lines, a blank line when <before> is 1, the block, a blank line when <after> is 1, then
#       the rest. Newest first: after the marker line and one blank line (the blank is added when the
#       marker has none after it); with no marker, before the first entry heading outside code fences;
#       with neither, at the end. Status 1 (nothing printed) for a missing, linked or non-regular file,
#       or when awk fails.
#   learn_hash <file>
#       sha256:<64 hex> of the file's bytes; "missing" when nothing is at the path. Status 1 (nothing
#       printed) for a symbolic link, a directory or anything else that is not a regular file.
#   learn_tree_fingerprint <access path> <traps path> [<root>]
#       sha256:<64 hex> over the working tree as far as a drafter could change it: the HEAD commit;
#       git diff HEAD --binary; the names and content hashes of untracked files that are not ignored; and,
#       ignored or not, every file and link under .claude/ (but .claude/worktrees/) and .asdlc/,
#       CLAUDE.md, CLAUDE.local.md, both docs files, and git's own info/exclude, hooks/ and config.
#       plans/ and prds/ are left out of the first three. A link counts by its target text, never followed.
#       <root> defaults to the git top level. Status 1 when git fails (not a repository, no hash tool).
#   learn_record_write <file> <bug> <id> <date> <causes> <access path> <access hash> <traps path> <traps hash> <tree>
#       writes the gather record atomically (a temp file in the same directory, then mv). <causes> is
#       comma separated ticket keys (at most 11) or "unknown"; a hash is learn_hash's output; <tree> is
#       learn_tree_fingerprint's. Status 1, nothing written, on a value of the wrong shape or when
#       <file> is a symbolic link or not a regular file. The record is exactly these eight lines:
#         asdlc trap record v1
#         bug <BUG>
#         id T-<n>
#         date <YYYY-MM-DD>
#         causes <KEY,KEY|unknown>
#         access-rules <path> <sha256:<hex>|missing>
#         known-traps <path> <sha256:<hex>|missing>
#         tree sha256:<hex>
#       Its learn_hash is the record hash that prepare and the writer are given back: a record edited
#       after gather never matches it.
#   learn_record_read <file>
#       sets LR_BUG LR_ID LR_DATE LR_CAUSES LR_ACCESS_PATH LR_ACCESS_HASH LR_TRAPS_PATH LR_TRAPS_HASH
#       LR_TREE from a record of exactly that shape (a regular file, at most 4 KiB). Status 1 otherwise.
#   learn_since_gather <record> <access path> <traps path> [<root>]
#       what changed since the record was written: one line, the changed ones of "the access-rules file",
#       "the known-traps file" and "the working tree", joined by ", " (a docs path that differs from
#       the record's counts as that file changed). Status 0 nothing changed (nothing printed); 1 changed;
#       2 the record cannot be read or the fingerprint cannot be computed (nothing printed).
#   learn_draft_check <draft> <record> [<root>]
#       the draft format, against the record. One problem per line, "draft: <problem>", fixed words and
#       the record's own values only; at most 20 lines. Status 0 clean (nothing printed), 1 problems.
#       The draft (at most 64 KiB, no NUL byte) is exactly:
#         line 1   <!-- asdlc trap draft v1 | bug <BUG> | id T-<n> -->
#         line 2   ## T-<n> | <date> | <BUG> (caused by <cause>)
#         line 3-6 Trap: / How to spot it: / Rule: / Test: , each "<Key>: <value>", in that order
#         line 7   blank
#         line 8   ## Guard test
#         line 9   Path: <path>
#         line 10  a code fence opening (``` or ~~~, then an optional language word)
#         then 1 to 200 lines, the same fence alone on a line, and nothing after it but blank lines.
#       Checks: the bug, id and date are the record's; the id is also learn_next_id of the known-traps
#       file now; the cause is one of the record's causes; lines 1-9 are printable ASCII; each value is
#       1 to 400 bytes, not a template hint (<...>), with no "<!--" or "-->", not starting with "##";
#       Path passes learn_guard_path_ok and is absent or a regular file; Test starts "<Path>::"; the
#       guard test's lines hold no control character but tab.
#
# Exit codes: the library has no literal exit and never exits on its own. Statuses are the ones listed above.
_ldl="${BASH_SOURCE[0]%/*}"; [ "$_ldl" != "${BASH_SOURCE[0]}" ] || _ldl=.
. "$_ldl/learn-lib.sh"   # the parsers, LEARN_AWK, learn_guard_path_ok; key-lib.sh (asdlc_is_key64)
unset _ldl

# ---- a known-trap draft ---------------------------------------------------------------------------
LEARN_RECORD_HEAD='asdlc trap record v1'

learn_next_id() {  # <traps file>
  local id n max=0
  while IFS= read -r id; do
    n="${id#T-}"
    case "$n" in ''|*[!0-9]*) continue ;; esac
    n=$((10#$n)); [ "$n" -le "$max" ] || max="$n"
  done <<EOF_IDS
$(learn_trap_ids "${1-}")
EOF_IDS
  printf 'T-%03d\n' $((max + 1))
}

# The insert point's END block runs after the parsers' END, which has set L[] (the lines, CR dropped),
# n, fl[] (in a fence or a fence line) and mk (the marker's line, 0 when none); with op=where the
# parsers print nothing. Its own names (keep, pre, post, first, nl) are none of the parsers'.
LEARN_WHERE_AWK='
END {
  keep = 0; pre = 0; post = 0; nl = n + 0
  if (mk) {
    if (mk < nl && trim(L[mk + 1]) == "") keep = mk + 1; else { keep = mk; pre = 1 }
  } else {
    first = 0
    for (i = 1; i <= nl; i++) if (!fl[i] && L[i] ~ /^##([ \t]|$)/) { first = i; break }
    if (first) { keep = first - 1; if (keep > 0 && trim(L[keep]) != "") pre = 1 }
    else { keep = nl; if (nl > 0 && trim(L[nl]) != "") pre = 1 }
  }
  if (keep < nl) post = 1
  print keep " " pre " " post
}'
learn_trap_insert_point() {  # <traps file>
  local f="${1-}"
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  head -c 1048576 "$f" 2>/dev/null | LC_ALL=C tr '\0' ' ' |
    LC_ALL=C awk -v op=where -v kind=traps -v marker="$LEARN_TRAPS_MARKER" "$LEARN_AWK$LEARN_WHERE_AWK" 2>/dev/null
}

learn__sha() {  # stdin -> <64 hex>; status 1 when no tool gave one
  local LC_ALL=C o=""
  if command -v sha256sum >/dev/null 2>&1; then o="$(sha256sum 2>/dev/null)" || o=""
  else o="$(shasum -a 256 2>/dev/null)" || o=""; fi
  o="${o%% *}"
  [[ $o =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$o"
}

learn_hash() {  # <file>
  local f="${1-}" h
  if [ ! -e "$f" ] && [ ! -L "$f" ]; then echo missing; return 0; fi
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  h="$(learn__sha < "$f")" || return 1
  printf 'sha256:%s\n' "$h"
}

# The manifest of what learn_tree_fingerprint covers, NUL separated, on stdout; run in the root. Each
# path of a list: a link "L <path> <target>", a regular file "R <path>" with its hash in the batch that
# follows the list (git hash-object, in list order), an odd name "F <path> <hash>", anything else "O",
# nothing there "A". Every status is checked: the caller runs it on the left of ||, where set -e is off.
learn__fp_list() {  # <NUL list file> <tmp dir>
  local f t
  : > "$2/reg" || return 1
  while IFS= read -r -d '' f; do
    if [ -L "$f" ]; then
      t="$(readlink "$f" 2>/dev/null)" || t=""
      printf 'L\0%s\0%s\0' "$f" "$t"
    elif [ -f "$f" ]; then
      case "$f" in
        *$'\n'*|\"*) t="$(learn__sha < "$f")" || t=unreadable; printf 'F\0%s\0%s\0' "$f" "$t" ;;
        *) printf 'R\0%s\0' "$f"; printf '%s\n' "$f" >> "$2/reg" || return 1 ;;
      esac
    elif [ -e "$f" ]; then printf 'O\0%s\0' "$f"
    else printf 'A\0%s\0' "$f"; fi
  done < "$1"
  if [ -s "$2/reg" ]; then git hash-object --no-filters --stdin-paths < "$2/reg" || return 1; fi
  return 0
}
learn__tree_manifest() {  # <access path> <traps path> <tmp dir>
  local a="$1" b="$2" t="$3" head f x
  local D="--no-color --no-ext-diff --no-textconv --no-renames --binary"
  head="$(git rev-parse --verify --quiet HEAD 2>/dev/null)" || head=none
  printf 'asdlc tree v1\0head %s\0diff\0' "$head"
  if [ "$head" != none ]; then
    git diff $D HEAD -- . ':(exclude)plans' ':(exclude)prds' || return 1
  else
    git diff $D --cached -- . ':(exclude)plans' ':(exclude)prds' || return 1
    git diff $D -- . ':(exclude)plans' ':(exclude)prds' || return 1
  fi
  printf '\0untracked\0'
  git ls-files -z --others --exclude-standard -- . ':(exclude)plans' ':(exclude)prds' > "$t/u" || return 1
  learn__fp_list "$t/u" "$t" || return 1
  printf '\0always\0'
  : > "$t/w" || return 1
  for f in .claude .asdlc; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    find "$f" -path .claude/worktrees -prune -o \( -type f -o -type l \) -print0 >> "$t/w" || return 1
  done
  x="$(git rev-parse --git-path hooks 2>/dev/null)" || return 1
  if [ -d "$x" ] && [ ! -L "$x" ]; then find "$x" \( -type f -o -type l \) -print0 >> "$t/w" || return 1; fi
  LC_ALL=C sort -z "$t/w" > "$t/ws" || return 1
  x="$(git rev-parse --git-path info/exclude 2>/dev/null)" || return 1
  printf '%s\0' CLAUDE.md CLAUDE.local.md "$a" "$b" "$x" >> "$t/ws" || return 1
  x="$(git rev-parse --git-common-dir 2>/dev/null)" || return 1
  printf '%s\0' "$x/config" >> "$t/ws" || return 1
  learn__fp_list "$t/ws" "$t" || return 1
  return 0
}
learn_tree_fingerprint() {  # <access path> <traps path> [<root>]
  local a="${1-}" b="${2-}" root="${3:-}" t h="" rc=0
  [ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ -n "$root" ] || return 1
  t="$(mktemp -d "${TMPDIR:-/tmp}/learn-fp.XXXXXX")" || return 1
  ( cd "$root" 2>/dev/null && learn__tree_manifest "$a" "$b" "$t" ) > "$t/m" 2>/dev/null || rc=1
  if [ "$rc" -eq 0 ]; then h="$(learn__sha < "$t/m")" || rc=1; fi
  rm -rf "$t"
  [ "$rc" -eq 0 ] || return 1
  printf 'sha256:%s\n' "$h"
}

# The record's value shapes (a path: the characters of the path rule, relative, no '', '.' or '..' part,
# at most 400 bytes).
learn__key_ok() { asdlc_is_key64 "$@"; }
learn__causes_ok() {   # a list form of the key rule (ASDLC_KEY_RE in key-lib.sh); it adds no 64-byte cap per key
  local LC_ALL=C re="^${ASDLC_KEY_RE}(,${ASDLC_KEY_RE}){0,10}\$"
  [ "${1-}" = unknown ] || [[ ${1-} =~ $re ]]
}
learn__rpath_ok() {
  local LC_ALL=C
  case "${1-}" in ''|/*|-*|*[!A-Za-z0-9._/-]*|.|..|./*|../*|*/.|*/..|*/./*|*/../*|*//*|*/) return 1 ;; esac
  [ ${#1} -le 400 ]
}
learn__dochash_ok() { local LC_ALL=C; [ "${1-}" = missing ] || [[ ${1-} =~ ^sha256:[0-9a-f]{64}$ ]]; }

learn_record_write() {  # <file> <bug> <id> <date> <causes> <access path> <access hash> <traps path> <traps hash> <tree>
  local LC_ALL=C f="${1-}" d tmp
  [ $# -eq 10 ] || return 1
  learn__key_ok "$2" && [[ $3 =~ ^T-[0-9]{3,10}$ ]] && [[ $4 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] &&
    learn__causes_ok "$5" && learn__rpath_ok "$6" && learn__dochash_ok "$7" && learn__rpath_ok "$8" &&
    learn__dochash_ok "$9" && [[ ${10} =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  [ ! -L "$f" ] || return 1
  [ ! -e "$f" ] || [ -f "$f" ] || return 1
  d="${f%/*}"; [ "$d" != "$f" ] || d=.
  tmp="$(mktemp "$d/.record.XXXXXX")" || return 1
  if printf '%s\nbug %s\nid %s\ndate %s\ncauses %s\naccess-rules %s %s\nknown-traps %s %s\ntree %s\n' \
       "$LEARN_RECORD_HEAD" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "${10}" > "$tmp" && mv -f "$tmp" "$f"; then
    return 0
  fi
  rm -f "$tmp"; return 1
}

learn_record_read() {  # <file>
  local LC_ALL=C f="${1-}" l="" n=0
  LR_BUG=""; LR_ID=""; LR_DATE=""; LR_CAUSES=""; LR_ACCESS_PATH=""; LR_ACCESS_HASH=""
  LR_TRAPS_PATH=""; LR_TRAPS_HASH=""; LR_TREE=""
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  [ "$(( $(wc -c < "$f") ))" -le 4096 ] || return 1
  while IFS= read -r l; do
    n=$((n + 1))
    case "$n" in
      1) [ "$l" = "$LEARN_RECORD_HEAD" ] || return 1 ;;
      2) [[ $l =~ ^bug\ ([^ ]+)$ ]] && learn__key_ok "${BASH_REMATCH[1]}" || return 1; LR_BUG="${l#bug }" ;;
      3) [[ $l =~ ^id\ T-[0-9]{3,10}$ ]] || return 1; LR_ID="${l#id }" ;;
      4) [[ $l =~ ^date\ [0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1; LR_DATE="${l#date }" ;;
      5) [[ $l =~ ^causes\ ([^ ]+)$ ]] && learn__causes_ok "${BASH_REMATCH[1]}" || return 1; LR_CAUSES="${l#causes }" ;;
      6) [[ $l =~ ^access-rules\ ([^ ]+)\ ([^ ]+)$ ]] || return 1
         LR_ACCESS_PATH="${BASH_REMATCH[1]}"; LR_ACCESS_HASH="${BASH_REMATCH[2]}"
         learn__rpath_ok "$LR_ACCESS_PATH" && learn__dochash_ok "$LR_ACCESS_HASH" || return 1 ;;
      7) [[ $l =~ ^known-traps\ ([^ ]+)\ ([^ ]+)$ ]] || return 1
         LR_TRAPS_PATH="${BASH_REMATCH[1]}"; LR_TRAPS_HASH="${BASH_REMATCH[2]}"
         learn__rpath_ok "$LR_TRAPS_PATH" && learn__dochash_ok "$LR_TRAPS_HASH" || return 1 ;;
      8) [[ $l =~ ^tree\ sha256:[0-9a-f]{64}$ ]] || return 1; LR_TREE="${l#tree }" ;;
      *) return 1 ;;
    esac
  done < "$f"
  [ "$n" -eq 8 ] && [ -z "$l" ] || return 1   # eight whole lines, nothing after the last newline
  return 0
}

learn_since_gather() {  # <record> <access path> <traps path> [<root>]
  local rec="${1-}" a="${2-}" b="${3-}" root="${4:-}" out="" h fp
  learn_record_read "$rec" || return 2
  [ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null)" || return 2
  h="$(cd "$root" 2>/dev/null && learn_hash "$a")" || h=unreadable
  [ "$a" = "$LR_ACCESS_PATH" ] && [ "$h" = "$LR_ACCESS_HASH" ] || out="the access-rules file"
  h="$(cd "$root" 2>/dev/null && learn_hash "$b")" || h=unreadable
  [ "$b" = "$LR_TRAPS_PATH" ] && [ "$h" = "$LR_TRAPS_HASH" ] || out="${out:+$out, }the known-traps file"
  fp="$(learn_tree_fingerprint "$a" "$b" "$root")" || return 2
  [ "$fp" = "$LR_TREE" ] || out="${out:+$out, }the working tree"
  [ -n "$out" ] || return 0
  printf '%s\n' "$out"
  return 1
}

# The draft's format, line by line (bytes, LC_ALL=C; the caller has refused a NUL byte). -v bug, id,
# date, causes: the record's values. Prints "draft: <problem>" lines (at most 20) and, for a Path value
# of path-rule characters, one "Q <path>" line for the caller's walk. Never a byte of the draft.
LEARN_DRAFT_AWK='
function prob(m) { if (np < 20) print "draft: " m; np++ }
function ctrl(s,   x, i) {
  x = s; gsub(/[\t -~]/, "", x)
  for (i = 1; i <= length(x); i++) if (!(substr(x, i, 1) in HI)) return 1
  return 0
}
function value(i, key,   s, v) {
  s = L[i]
  if (s == key ":") { prob("\"" key ":\" is empty"); return "" }
  if (index(s, key ": ") != 1) { prob("line " i " is not \"" key ": <value>\""); return "" }
  v = substr(s, length(key) + 3)
  if (v == "") prob("\"" key ":\" is empty")
  else if (length(v) > 400) prob("\"" key ":\" is over 400 bytes")
  if (v ~ /^<.*>$/) prob("\"" key ":\" is a template hint")
  if (index(v, "<!--") || index(v, "-->")) prob("\"" key ":\" holds \"<!--\" or \"-->\"")
  if (substr(v, 1, 2) == "##") prob("\"" key ":\" starts with \"##\"")
  return v
}
BEGIN { for (i = 128; i < 256; i++) HI[sprintf("%c", i)] = 1 }
{ L[NR] = $0; n = NR }
END {
  m1 = "<!-- asdlc trap draft v1 | bug " bug " | id " id " -->"
  if (L[1] != m1) prob("line 1 is not \"" m1 "\"")
  for (i = 1; i <= 9; i++) if (L[i] ~ /[^ -~]/) prob("line " i " has a byte outside printable ASCII")
  h = L[2]
  if (substr(h, 1, 3) != "## ") prob("line 2 is not the entry heading \"## " id " | " date " | " bug " (caused by <key>)\"")
  else {
    # the key regexes below are literal copies of ASDLC_KEY_RE (key-lib.sh); awk keeps them literal
    k = split(substr(h, 4), P, / \| /)
    if (k != 3 || P[3] !~ /^[A-Z][A-Z0-9_]*-[0-9]+ \(caused by [^()]*\)$/) prob("line 2 is not \"## " id " | " date " | " bug " (caused by <key>)\"")
    else {
      if (P[1] != id) prob("the heading id is not " id)
      if (P[2] != date) prob("the heading date is not " date)
      sp = index(P[3], " "); hb = substr(P[3], 1, sp - 1)
      hc = substr(P[3], sp + 12); hc = substr(hc, 1, length(hc) - 1)
      if (hb != bug) prob("the heading bug is not " bug)
      if (hc != "unknown" && hc !~ /^[A-Z][A-Z0-9_]*-[0-9]+$/) prob("the heading cause is not a ticket key or unknown")
      else if (!index("," causes ",", "," hc ",")) prob("the heading cause is not one the record allows (" causes ")")
    }
  }
  K[3] = "Trap"; K[4] = "How to spot it"; K[5] = "Rule"; K[6] = "Test"
  for (i = 3; i <= 6; i++) V[i] = value(i, K[i])
  if (L[7] != "") prob("line 7 is not blank")
  if (L[8] != "## Guard test") prob("line 8 is not \"## Guard test\"")
  if (index(L[9], "Path: ") != 1) prob("line 9 is not \"Path: <path>\"")
  else {
    p = substr(L[9], 7)
    if (p == "" || length(p) > 200 || p !~ "^[A-Za-z0-9._/-]+$") prob("\"Path:\" is refused by the path rule")
    else print "Q " p
    if (V[6] != "" && index(V[6], p "::") != 1) prob("\"Test:\" does not start with \"<Path>::\"")
  }
  fc = ""
  if (L[10] ~ "^```[A-Za-z0-9_+.#-]*$") fc = "```"
  else if (L[10] ~ "^~~~[A-Za-z0-9_+.#-]*$") fc = "~~~"
  else prob("line 10 does not open a code fence")
  if (fc != "") {
    cl = 0
    for (i = 11; i <= n; i++) if (L[i] == fc) { cl = i; break }
    if (!cl) prob("the guard test fence is not closed")
    else {
      if (cl == 11) prob("the guard test is empty")
      if (cl - 11 > 200) prob("the guard test has more than 200 lines")
      for (i = 11; i < cl; i++) if (ctrl(L[i])) { prob("line " i " (the guard test) has a control character"); break }
      for (i = cl + 1; i <= n; i++) if (L[i] != "") { prob("line " i " is after the guard test fence"); break }
    }
  }
}'

learn_draft_check() {  # <draft> <record> [<root>]
  local d="${1-}" rec="${2-}" root="${3:-}" out p nx nl=$'\n'
  if ! learn_record_read "$rec"; then echo "draft: the record cannot be read"; return 1; fi
  [ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null)" || root="$PWD"
  if [ ! -f "$d" ] || [ -L "$d" ]; then echo "draft: no draft (a regular file) at the draft path"; return 1; fi
  if [ "$(( $(wc -c < "$d") ))" -gt 65536 ]; then echo "draft: over 64 KiB"; return 1; fi
  if [ "$(( $(LC_ALL=C tr -dc '\000' < "$d" | wc -c) ))" -gt 0 ]; then echo "draft: a NUL byte"; return 1; fi
  out="$(LC_ALL=C awk -v bug="$LR_BUG" -v id="$LR_ID" -v date="$LR_DATE" -v causes="$LR_CAUSES" \
         "$LEARN_DRAFT_AWK" "$d" 2>/dev/null)" || { echo "draft: the check could not run"; return 1; }
  p="$(printf '%s\n' "$out" | LC_ALL=C sed -n 's/^Q //p')"
  out="$(printf '%s\n' "$out" | LC_ALL=C grep '^draft: ')" || out=""
  if [ -n "$p" ]; then
    if ! learn_guard_path_ok "$p" "$root"; then out="${out:+$out$nl}draft: \"Path:\" is refused by the path rule"
    elif [ -e "$root/$p" ] && [ ! -f "$root/$p" ]; then out="${out:+$out$nl}draft: \"Path:\" is not a regular file"; fi
  fi
  # The second fence behind learn_since_gather: a known-traps file edited after gather is refused there.
  nx="$(learn_next_id "$root/$LR_TRAPS_PATH")"
  [ "$nx" = "$LR_ID" ] || out="${out:+$out$nl}draft: $LR_ID is not the next id now ($nx)"
  [ -n "$out" ] || return 0
  printf '%s\n' "$out" | awk 'NR <= 20'   # not head: it would close the pipe early (SIGPIPE under pipefail)
  return 1
}
