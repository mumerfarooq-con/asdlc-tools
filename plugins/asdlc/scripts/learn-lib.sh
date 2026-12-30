# shellcheck shell=bash
# Access rules and known traps, one library: the path rule for ACCESS_RULES_PATH and KNOWN_TRAPS_PATH,
# the entry parsers, and the match of a change's terms against the entries. Sourced, never run; it sets
# no shell option. Written for bash 3.2 and mawk-safe awk. Everything that reads or writes either file
# goes through it (jira-setup.sh, tree-lib.sh, impact-scan.sh, plan-lib.sh validate, known-traps.sh,
# scripts/review-traps.sh, jira/scripts/jira-context.sh trap-hint and
# the human-only writer of a confirmed entry). The known-trap draft's pieces (the next id, the hashes,
# the tree fingerprint, the gather record and the draft check) are in learn-draft-lib.sh, which sources
# this file.
# The reviewer prompts keep a prose copy of the allowlist (they read the config at the merge base); LEARN_PATH_RE is
# that same regex, and a pin keeps the two equal. It sources key-lib.sh (the key check, asdlc_plain_walk
# through jira/scripts/review-lib.sh) and reaches the topic matcher through scripts/impact-core.sh (a
# link to shared/scripts/impact-core.sh).
#
# Constants
#   LEARN_PATH_RE        '^[A-Za-z0-9._/-]+$'
#   LEARN_ACCESS_MARKER  '<!-- Entries start below this line. -->'                 (the template's line)
#   LEARN_TRAPS_MARKER   '<!-- Entries start below this line, newest first. -->'   (the template's line)
#   LEARN_ASK_MISSING    'access rules missing for'  (the open question's words: planner rule, critic
#                        check, template and the validate warning all say it this way)
#   LEARN_SHOWN_MAX      20  (learn_match lists at most this many entries, then "(+<n> more)")
#   LEARN_TERM_ENTRIES_MAX 2 (route (a): a term that meets more entries than this names none of them)
#   LEARN_CORE           the path of impact-core.sh (a test may point it elsewhere after sourcing)
#
# Paths. No output; a refused value is never read and the default is never used in its place.
#   learn_path_ok <path> [<root>]
#       status 0 when <path> may be read or written under <root> (default: the git top level, else the
#       current directory), else 1. It must match LEARN_PATH_RE, not start with / or -, end in .md (any
#       case), and its first component must not be .git, .worktrees, plans, prds, .asdlc or .claude, nor
#       the whole path CLAUDE.md (all compared case-insensitively, for case-folding file systems). Then
#       asdlc_plain_walk from <root>: every component a real name ('', '.', '..' refused) and none a
#       symbolic link. The file need not exist.
#   learn_paths_ok <access path> <traps path> [<root>]
#       status 0 when both pass learn_path_ok and differ (case-insensitively); 1 the access path is
#       refused; 2 the traps path is refused; 3 both pass but name the same file.
#   learn_guard_path_ok <path> [<root>]
#       learn_path_ok without the .md ending: the path of a drafted guard test (a test file).
#
# Parsers. An entry is a "## " heading outside a code fence (``` or ~~~), after the marker line when the
# file has one outside a fence, else anywhere. Its fields are the "Key: value" lines (first one wins)
# before the next entry. Input is read as bytes (LC_ALL=C), at most 1 MiB, CR dropped, NUL read as a
# space. A missing file, a symbolic link or a non-regular file gives no output. Entry text is
# printable ASCII only (tab counts as a space): an entry whose heading is not, is skipped (the check
# says so). Every parser returns 0 and prints nothing else, to stdout only, whatever the file holds
# (learn_trap_entries also returns 2 on a bad argument, printing nothing).
#   learn_traps <file>        one line per valid entry, tab separated: <id> <date> <bug> <cause>
#                             Valid heading: "## T-<nnn> | <YYYY-MM-DD> | <KEY-n> (caused by <KEY-n>|unknown)"
#                             with 3 to 9 digits. <cause> is the key or "unknown".
#   learn_trap_entries <file> <id>...
#                             for each valid entry (as learn_traps decides) whose id is listed, in the
#                             file's order: "## <heading>", then "Trap: ", "How to spot it: ", "Rule: " and
#                             "Test: " with their values (a missing or empty value gives "Rule:" alone),
#                             then one empty line. A byte outside printable ASCII in a value (tab too)
#                             is printed as a space. Each id must match ^T-[0-9]{3,9}$ and at least one
#                             is needed, else status 2 and nothing printed.
#   learn_trap_tests <file>   one line per valid entry with a non-empty "Test:" value, tab separated:
#                             <id> <Test value> (the value cleaned as above). jira-setup.sh check reads it.
#   learn_trap_ids <file>     one id per line: every "## T-<digits>" heading (also "t-", valid or not: a
#                             near miss, a hand edit), as T-<digits>. More than 9 digits print as
#                             T-999999999. Ids are never reused, so a next id starts from the largest.
#   learn_access <file>       one line per entry, tab separated: <heading> <check files>
#                             <check files>: the paths from "Where the check lives:", comma separated
#                             (empty when none). The value is split at , and ;, each item cut at its FIRST
#                             ":" (a/b.py::f and views.py:BadgeView.get give a/b.py and views.py), and
#                             kept only if it is one word of LEARN_PATH_RE characters with a "." or "/",
#                             not starting with / or -, and no '', '.' or '..' component.
#   learn_count <file> traps|access
#                             the number of entries (every "## " heading counted, valid or not)
#   learn_traps_check <file>  problem lines, one per problem, none when clean. A line is
#                             <label> <problem>; <label> is T-<digits> or "entry <n>":
#                               T-002 lacks "Rule:"        T-002 "Rule:" is empty
#                               T-004 heading is not "T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)"
#                               T-004 text has a byte outside printable ASCII      T-002 id used twice
#                             Fields checked: Trap, How to spot it, Rule, Test.
#   learn_access_check <file> the same, <label> being the heading in double quotes (at most 80 bytes;
#                             "entry <n>" when it is not printable ASCII): lacks "<Key>:", "<Key>:" is
#                             empty, "Last checked:" is not YYYY-MM-DD, heading used twice (ignoring
#                             case). Fields: Who can access, What grants it, Where the check lives,
#                             Also shown on screen as, Last checked.
#
# The match (the contract impact-scan.sh's header lines and plan-state.sh validate are built on)
#   learn_match <terms file> <topics csv> <doc> traps|access [all]
#       <terms file>   plans/<ID>/terms.txt: one term per line, blank and # lines ignored, at most 200
#       <topics csv>   words of letters, comma separated, as impact.md's "Sensitive topics" or the
#                      scan's topic list: the shared-topic route. May be empty (route (a) only).
#       <doc>          the access-rules or known-traps file; read with the parsers' rules
#       all            list every match; without it at most LEARN_SHOWN_MAX
#     Which text of an entry is matched: traps, the "Trap:" and "How to spot it:" values; access, the
#     heading and the "What grants it:", "Where the check lives:" and "Also shown on screen as:" values.
#     Field keys are never matched. Only valid trap entries (see learn_traps) and printable access
#     entries take part. The text is cut to tokens on whitespace and on punctuation other than _ - .
#     and each token is one line to impact-core.sh --topic-hits-all, which reports every word a line
#     names, in list order. Line order is text order, so an entry names the first term or topic its text
#     names (two on one token: the first in list order).
#     Route (a), on the ACCESS rules only, a term of one identifier part names no entry (Gadget, email, join, HTML: no _ - . or
#       space inside and no lower-to-upper or acronym-to-word camel boundary, so my_quota, OrderLineItem,
#       HTTPServer, is-visible, a.b still count). It is judged on the raw term, before lower-casing and
#       before the same-word de-dup, in both modes (all is only the display cap's absence, so the
#       planner's W1/W2 runs and impact-scan agree). A term line with a space counts as one term whose
#       space is a separator (so "badge level" has two parts, as before it formed the word badgelevel).
#       Known-trap entries keep matching one-part terms (their spot lines are hand-picked words; a real trap's
#       spot line named a one-part word, and the rule would have lost it). Route (b) topics are unchanged: a
#       one-part term still names a topic.
#     Route (a), a term: the term's letters, lower-cased, separators dropped, form a word of 2 to 40
#       letters (a term with a digit is skipped); an entry token that contains _ - or . is first joined
#       in camel case (badge_level_id -> BadgeLevelId, because the matcher splits at _), then the
#       matcher's 1 to 3 consecutive parts rule applies. So the term badge_level matches badge_level,
#       BadgeLevel, badge_levels and badge_level_id, not badgelevelx. A term that meets more than
#       LEARN_TERM_ENTRIES_MAX entries of <doc> counts for none of them: a core model name (Badge) that
#       most entries name says nothing about which one the change touches. Such an entry can still match
#       through another term or route (b). The cap counts every (entry, word) pair the matcher reports,
#       every word on every token, so a capped word (Badge) never hides a narrower one on the same token
#       (BadgeLevelAdmin), and the order of the terms does not change which entries match. The entry
#       names its first uncapped word.
#     Route (b), a shared topic: a word of <topics csv> that the entry's text names AND some term names.
#       On the access rules the topics access and permission do not count: every entry is about them.
#       A token that names two topics reports both, so on the access rules a token naming access and
#       payment still meets payment.
#     Output, to stdout: one line per matched entry, in the file's order, tab separated:
#         <key> <kind> <what>
#       <key>   the trap's id (T-003), or the access entry's heading (printable ASCII)
#       <kind>  "term" (what: the term, only characters of [A-Za-z0-9_.-], at most 40) or "topic"
#               (what: the topic word, lower-case); an entry matched by route (a) is listed once, as "term"
#       without "all" and with more than LEARN_SHOWN_MAX matches: the first LEARN_SHOWN_MAX, then a last line
#       "(+<n> more)" for the rest. Nothing is printed for no match, a missing or non-regular terms
#       file or <doc> (the caller says which of those it was).
#     Status: 0 matches or none; 1 the match could not run: impact-core.sh missing or not executable,
#       its --topic-hits-all failed (a bad topic word), or it printed a line that is not "<n><TAB><word>";
#       2 wrong arguments (a fifth argument other than "all", a kind other than traps or access).
#     Nothing else reaches stdout or stderr: not a line of the entry, not a byte of the terms file.
#
# Exit codes: the library never exits on its own. The one literal exit 1 is in learn__die, which only
# ever runs in the subshell that walks a path (it makes that subshell fail). Statuses: learn_path_ok 0 or
# 1; learn_paths_ok 0, 1, 2 or 3; the parsers and learn_count 0 (learn_trap_entries 0 or 2); learn_match
# 0, 1 or 2.
# Functions: learn_path_ok, learn_paths_ok, learn_guard_path_ok, the parsers, learn_count, learn_match (all
# above); helpers learn__die, learn__path_rule, learn__awk, learn__match_run. A second sourcing does nothing.
if declare -F learn_path_ok >/dev/null 2>&1; then return 0; fi

LEARN_PATH_RE='^[A-Za-z0-9._/-]+$'
LEARN_ACCESS_MARKER='<!-- Entries start below this line. -->'
LEARN_TRAPS_MARKER='<!-- Entries start below this line, newest first. -->'
LEARN_ASK_MISSING='access rules missing for'
LEARN_SHOWN_MAX=20
LEARN_TERM_ENTRIES_MAX=2
_ll="${BASH_SOURCE[0]%/*}"; [ "$_ll" != "${BASH_SOURCE[0]}" ] || _ll=.
LEARN_CORE="$_ll/impact-core.sh"
. "$_ll/key-lib.sh"   # asdlc_is_key64, asdlc_plain_walk (through review-lib.sh)
unset _ll

# ---- paths ----------------------------------------------------------------------------------------
learn__die() { exit 1; }   # only ever runs in the subshell of learn_path_ok's walk

# The case-insensitive tests are written as patterns (no process, no shopt) so a check costs no fork
# but the walk's subshell.
learn_path_ok() { learn__path_rule "${1-}" "${2:-}" md; }        # <path> [<root>]
learn_guard_path_ok() { learn__path_rule "${1-}" "${2:-}" any; }  # <path> [<root>]: any ending
learn__path_rule() {  # <path> <root> md|any
  local LC_ALL=C p="${1-}" root="${2:-}"
  [[ $p =~ $LEARN_PATH_RE ]] || return 1
  case "$p" in /*|-*) return 1 ;; esac
  if [ "${3-}" != any ]; then case "$p" in *.[Mm][Dd]) ;; *) return 1 ;; esac; fi
  case "$p" in
    [Pp][Ll][Aa][Nn][Ss]/*|[Pp][Rr][Dd][Ss]/*|.[Gg][Ii][Tt]/*|.[Ww][Oo][Rr][Kk][Tt][Rr][Ee][Ee][Ss]/*) return 1 ;;
    .[Aa][Ss][Dd][Ll][Cc]/*|.[Cc][Ll][Aa][Uu][Dd][Ee]/*|.[Gg][Ii][Tt][Hh][Uu][Bb]/*) return 1 ;;
    [Cc][Ll][Aa][Uu][Dd][Ee].[Mm][Dd]|*/[Cc][Ll][Aa][Uu][Dd][Ee].[Mm][Dd]) return 1 ;;
    [Aa][Gg][Ee][Nn][Tt][Ss].[Mm][Dd]|*/[Aa][Gg][Ee][Nn][Tt][Ss].[Mm][Dd]) return 1 ;;
    */.[Gg][Ii][Tt]/*|*/.[Cc][Ll][Aa][Uu][Dd][Ee]/*) return 1 ;;
  esac
  [ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null)" || root="$PWD"
  ( cd "$root" 2>/dev/null && asdlc_plain_walk "$p" learn__die ) >/dev/null 2>&1 || return 1
  return 0
}

learn_paths_ok() {  # <access path> <traps path> [<root>]
  local a="${1-}" b="${2-}" root="${3:-}" same=1 nc=1
  learn_path_ok "$a" "$root" || return 1
  learn_path_ok "$b" "$root" || return 2
  shopt -q nocasematch && nc=0
  shopt -s nocasematch
  [[ $a == "$b" ]] && same=0     # both passed LEARN_PATH_RE, so no pattern character is in $b
  [ "$nc" -eq 0 ] || shopt -u nocasematch
  [ "$same" -ne 0 ] || return 3
  return 0
}

# ---- parsers --------------------------------------------------------------------------------------
# One awk program reads a file and prints what op asks for. kind is traps or access, marker is that
# kind's marker line. mawk-safe (no intervals, no gensub), byte semantics (the caller runs it under LC_ALL=C).
LEARN_AWK='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function bad(s) { return (s ~ /[^\t -~]/) }
function isdate(s) { return (s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) }
# awk keeps a literal copy of ASDLC_KEY_RE in key-lib.sh (an empty -v would silently reject every trap); the twin of asdlc_is_key64, same 64-byte cap
function iskey(s) { return (length(s) <= 64 && s ~ /^[A-Z][A-Z0-9_]*-[0-9]+$/) }
# The id a "## T-<digits>" heading names, as T-<digits> ("" when it names none).
function headid(   dg) {
  if (!match(h, /^[Tt]-[0-9]+/)) return ""
  dg = substr(h, 3, RLENGTH - 2)
  if (length(dg) > 9) return "T-999999999"
  return "T-" dg
}
# Sets tvalid, tid, tdate, tbug, tcause from the heading h.
function tparse(   n, P, d, p, tc) {
  tvalid = 0
  if (bad(h)) return
  n = split(h, P, / \| /)
  if (n != 3) return
  if (P[1] !~ /^T-[0-9]+$/) return
  d = length(P[1]) - 2
  if (d < 3 || d > 9) return
  if (!isdate(P[2])) return
  if (P[3] !~ /^[A-Z][A-Z0-9_]*-[0-9]+ \(caused by .*\)$/) return
  p = index(P[3], " ")
  tbug = substr(P[3], 1, p - 1)
  tc = substr(P[3], p + 1)
  tcause = substr(tc, 12, length(tc) - 12)
  if (!(iskey(tcause) || tcause == "unknown")) return
  tid = P[1]; tdate = P[2]; tvalid = 1
}
# The check files of a "Where the check lives:" value, comma separated.
function checks(v,   n, A, j, it, c, nq, Q, k, ok, out, seen) {
  out = ""; seen = ","
  n = split(v, A, /[,;]/)
  for (j = 1; j <= n; j++) {
    it = trim(A[j]); gsub(/`/, "", it)
    c = index(it, ":"); if (c > 0) it = substr(it, 1, c - 1)
    c = match(it, /[ \t]/); if (c > 0) it = substr(it, 1, c - 1)
    it = trim(it)
    if (it == "" || it ~ /[ \t]/ || it !~ "^[A-Za-z0-9._/-]+$" || it ~ "^[/-]" || it !~ "[./]") continue
    nq = split(it, Q, "/"); ok = 1
    for (k = 1; k <= nq; k++) if (Q[k] == "" || Q[k] == "." || Q[k] == "..") ok = 0
    if (!ok || index(seen, "," it ",")) continue
    seen = seen it ","; out = out (out == "" ? "" : ",") it
  }
  return out
}
function anybad(   j) {
  if (bad(h)) return 1
  for (j = 1; j <= nk; j++) if (bad(V[j])) return 1
  return 0
}
function flush(   hd, lab, j, dg, text, lh) {
  cnt++
  if (op == "ids") { if (headid() != "") print headid(); return }
  if (kind == "traps") {
    if (op == "traps" || op == "text" || op == "entries" || op == "tests") {
      tparse(); if (!tvalid) return
      if (op == "traps") print tid "\t" tdate "\t" tbug "\t" tcause
      else if (op == "text") { text = V[1] " " V[2]; gsub(/[^ -~]/, " ", text); print tid "\t" text }
      else if (op == "tests") { text = V[4]; gsub(/[^ -~]/, " ", text); if (text != "") print tid "\t" text }
      else if (index(ids, "," tid ",")) {
        text = h; gsub(/\t/, " ", text); print "## " text
        for (j = 1; j <= nk; j++) { text = V[j]; gsub(/[^ -~]/, " ", text); print K[j] ":" (text == "" ? "" : " " text) }
        print ""
      }
    } else if (op == "check") {
      lab = headid(); if (lab == "") lab = "entry " cnt
      tparse()
      if (!tvalid) print lab " heading is not \"T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)\""
      if (anybad()) print lab " text has a byte outside printable ASCII"
      for (j = 1; j <= nk; j++) {
        if (!S[j]) print lab " lacks \"" K[j] ":\""
        else if (V[j] == "") print lab " \"" K[j] ":\" is empty"
      }
      if (headid() != "") {
        dg = substr(headid(), 3); sub(/^0+/, "", dg); if (dg == "") dg = "0"
        if (dg in seenid) print lab " id used twice"
        seenid[dg] = 1
      }
    }
    return
  }
  hd = h; gsub(/\t/, " ", hd)
  if (op == "access" || op == "text") {
    if (hd == "" || bad(h)) return
    if (op == "access") print hd "\t" checks(V[3])
    else { text = hd " " V[2] " " V[3] " " V[4]; gsub(/[^ -~]/, " ", text); print hd "\t" text }
  } else if (op == "check") {
    if (hd == "" || bad(h)) lab = "entry " cnt; else lab = "\"" substr(hd, 1, 80) "\""
    if (hd == "") print lab " heading is empty"
    if (anybad()) print lab " text has a byte outside printable ASCII"
    for (j = 1; j <= nk; j++) {
      if (!S[j]) print lab " lacks \"" K[j] ":\""
      else if (V[j] == "") print lab " \"" K[j] ":\" is empty"
    }
    if (S[5] && V[5] != "" && !isdate(V[5])) print lab " \"Last checked:\" is not YYYY-MM-DD"
    lh = tolower(hd)
    if (hd != "") { if (lh in seenh) print lab " heading used twice"; seenh[lh] = 1 }
  }
}
BEGIN {
  if (kind == "traps") { nk = 4; K[1] = "Trap"; K[2] = "How to spot it"; K[3] = "Rule"; K[4] = "Test" }
  else { nk = 5; K[1] = "Who can access"; K[2] = "What grants it"; K[3] = "Where the check lives"; K[4] = "Also shown on screen as"; K[5] = "Last checked" }
}
{ s = $0; sub(/\r$/, "", s); L[NR] = s; n = NR }
END {
  infence = 0; fch = ""
  for (i = 1; i <= n; i++) {
    s = L[i]; fl[i] = infence
    if (s ~ /^ ? ? ?```/ || s ~ /^ ? ? ?~~~/) {
      c = substr(trim(s), 1, 1)
      if (!infence) { infence = 1; fch = c; fl[i] = 1 }
      else if (c == fch) { infence = 0; fl[i] = 1 }
    }
  }
  mk = 0
  for (i = 1; i <= n; i++) if (!fl[i] && trim(L[i]) == marker) { mk = i; break }
  nent = 0; cnt = 0
  for (i = (mk ? mk + 1 : 1); i <= n; i++) {
    if (fl[i]) continue
    s = L[i]
    if (s ~ /^##([ \t]|$)/) {
      if (nent) flush()
      nent++; h = trim(substr(s, 3))
      for (j = 1; j <= nk; j++) { V[j] = ""; S[j] = 0 }
      continue
    }
    if (!nent) continue
    for (j = 1; j <= nk; j++) if (!S[j] && index(s, K[j] ":") == 1) { S[j] = 1; V[j] = trim(substr(s, length(K[j]) + 2)); break }
  }
  if (nent) flush()
  if (op == "count") print cnt + 0
}'

learn__awk() {  # <op> <kind> <file> [<ids>]: the parsers' one reader; prints nothing for a file it will not read
  local marker="$LEARN_ACCESS_MARKER"
  [ "$2" != traps ] || marker="$LEARN_TRAPS_MARKER"
  [ -f "$3" ] && [ ! -L "$3" ] || return 0
  head -c 1048576 "$3" 2>/dev/null | LC_ALL=C tr '\0' ' ' |
    LC_ALL=C awk -v op="$1" -v kind="$2" -v marker="$marker" -v ids="${4-}" "$LEARN_AWK" 2>/dev/null || true
  return 0
}
learn_traps() { learn__awk traps traps "${1-}"; }
learn_trap_ids() { learn__awk ids traps "${1-}"; }
learn_trap_tests() { learn__awk tests traps "${1-}"; }
learn_trap_entries() {  # <file> <id>...: ids are checked before the file is read, so awk gets only T-<digits>
  local LC_ALL=C f="${1-}" id list=","
  [ $# -ge 2 ] || return 2
  shift
  for id in "$@"; do
    [[ $id =~ ^T-[0-9]{3,9}$ ]] || return 2
    list="$list$id,"
  done
  learn__awk entries traps "$f" "$list"
}
learn_access() { learn__awk access access "${1-}"; }
learn_count() {  # <file> traps|access
  case "${2-}" in traps|access) learn__awk count "$2" "${1-}" ;; esac
  return 0
}
learn_traps_check() { learn__awk check traps "${1-}"; }
learn_access_check() { learn__awk check access "${1-}"; }

# ---- the match ------------------------------------------------------------------------------------
# Entry text in (lines "<key><TAB><text>"), tokens out: rawf the tokens one per line, camf the same with
# a token that holds _ - or . joined in camel case (the matcher splits at those, so a word made of two
# parts would never meet them), mapf the entry number of each line.
LEARN_TOK_AWK='
function camel(t,   n, S, k, seg, out) {
  n = split(t, S, /[_.-]+/); out = ""
  for (k = 1; k <= n; k++) {
    seg = S[k]; if (seg == "") continue
    if (length(seg) > 1 && seg ~ /^[A-Z]+$/) seg = substr(seg, 1, 1) tolower(substr(seg, 2))
    if (out != "") seg = toupper(substr(seg, 1, 1)) substr(seg, 2)
    out = out seg
  }
  return out
}
{
  ne++; t = $2
  gsub(/[^A-Za-z0-9_.-]+/, " ", t)
  nt = split(t, W, " ")
  for (i = 1; i <= nt; i++) {
    w = W[i]; sub(/^[_.-]+/, "", w); sub(/[_.-]+$/, "", w)
    if (w == "") continue
    if (length(w) > 80) w = substr(w, 1, 80)
    print w > rawf
    print ((w ~ /[_.-]/) ? camel(w) : w) > camf
    print ne > mapf
  }
}'
# The terms file in; wordsf out: "<word><TAB><term>" for each term that makes a route (a) word; ttf: the
# term tokens, one per line, for route (b).
LEARN_TERM_AWK='
{
  t = $0; sub(/\r$/, "", t); sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t)
  if (t == "" || t ~ /^#/) next
  if (++n > 200) exit
  u = t; gsub(/[^A-Za-z0-9_.-]+/, " ", u)
  nt = split(u, W, " ")
  for (i = 1; i <= nt; i++) {
    w = W[i]; sub(/^[_.-]+/, "", w); sub(/[_.-]+$/, "", w)
    if (w != "") print substr(w, 1, 80) > ttf
  }
  if (t ~ /[0-9]/) next
  # On the access rules only (kind): one identifier part (no _ - . or space inside, no camel boundary) names no entry on route (a). Judged on
  # the raw term, before lower-casing and the seen[] de-dup, so email does not hide e_mail.
  p = t; gsub(/[^A-Za-z0-9_.-]+/, " ", p); sub(/^[ _.-]+/, "", p); sub(/[ _.-]+$/, "", p)
  # The rule below: one part = no separator (space _ - .) and no camel boundary (aA or AAa) in the raw term.
  if (kind == "access" && p !~ /[ _.-]/ && p !~ /[a-z][A-Z]/ && p !~ /[A-Z][A-Z][a-z]/) next
  w = t; gsub(/[^A-Za-z]/, "", w); w = tolower(w)
  if (length(w) < 2 || length(w) > 40 || (w in seen)) next
  d = t; gsub(/[^A-Za-z0-9_.-]/, "", d); d = substr(d, 1, 40)
  if (d == "") next
  seen[w] = 1; print w "\t" d > wordsf
}'
# The join. Stdin: tagged lines, in this order: M (entry number of each token line), W (word, term), A
# (route a: token line, word), B (route b: token line, topic), T (topics the terms name: token line,
# topic), E (entry: key, text). Prints the matches, or exits 3 on a line that is not what the matcher
# prints. -v cap (0 = all), ntok, ntt, tmax (LEARN_TERM_ENTRIES_MAX), skipb (",access,permission," on the
# access rules, else empty: route (b) topics that do not count). A and B come in line order, a line's
# words in list order, so an entry's first uncapped word or counted topic is the first its text names.
LEARN_JOIN_AWK='
function badn(v, max) { return (v !~ /^[0-9]+$/ || v + 0 < 1 || v + 0 > max) }
BEGIN { FS = "\t" }
$1 == "M" { M[++nm] = $2; next }
$1 == "W" { WT[$2] = $3; next }
$1 == "A" {
  if (NF != 3 || badn($2, ntok) || $3 !~ /^[A-Za-z]+$/ || !(tolower($3) in WT)) { bad = 1; next }
  e = M[$2 + 0]; w = tolower($3)
  if (!((e, w) in EW)) { EW[e, w] = 1; DF[w]++; WS[e] = WS[e] w "," }
  next
}
$1 == "B" {
  if (NF != 3 || badn($2, ntok) || $3 !~ /^[A-Za-z]+$/) { bad = 1; next }
  e = M[$2 + 0]; w = tolower($3)
  if (index(skipb, "," w ",")) next
  if (index(BL[e], "," w ",") == 0) BL[e] = (BL[e] == "" ? "," : BL[e]) w ","
  next
}
$1 == "T" {
  if (NF != 3 || badn($2, ntt) || $3 !~ /^[A-Za-z]+$/) { bad = 1; next }
  TT[tolower($3)] = 1; next
}
$1 == "E" { K[++ne] = $2; next }
END {
  if (bad) exit 3
  shown = 0; extra = 0
  for (i = 1; i <= ne; i++) {
    line = ""
    nw = split(WS[i], A, ",")
    for (j = 1; j <= nw; j++) if (A[j] != "" && DF[A[j]] <= tmax) { line = K[i] "\tterm\t" WT[A[j]]; break }
    if (line == "" && (i in BL)) {
      nb = split(BL[i], B, ","); 
      for (j = 1; j <= nb; j++) if (B[j] != "" && (B[j] in TT)) { line = K[i] "\ttopic\t" B[j]; break }
    }
    if (line == "") continue
    if (cap > 0 && shown >= cap) { extra++; continue }
    print line; shown++
  }
  if (extra) print "(+" extra " more)"
}'

learn_match() {  # <terms file> <topics csv> <doc> traps|access [all]
  local terms="${1-}" topics="${2-}" doc="${3-}" kind="${4-}" mode="${5-}" tmp rc=0
  [ $# -ge 4 ] && [ $# -le 5 ] || return 2
  case "$kind" in traps|access) ;; *) return 2 ;; esac
  case "$mode" in ''|all) ;; *) return 2 ;; esac
  [ -f "$terms" ] && [ ! -L "$terms" ] && [ -f "$doc" ] && [ ! -L "$doc" ] || return 0
  [ -f "$LEARN_CORE" ] && [ -x "$LEARN_CORE" ] || return 1
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/learn.XXXXXX")" || return 1
  learn__match_run "$terms" "$topics" "$doc" "$kind" "$mode" "$tmp" || rc=$?
  rm -rf "$tmp"
  return "$rc"
}

learn__match_run() {  # <terms> <topics> <doc> <kind> <mode> <tmp dir>
  local terms="$1" topics="$2" doc="$3" kind="$4" mode="$5" t="$6" csv cap=0 ntok ntt jrc=0 tab=$'\t' skipb=""
  [ "$mode" = all ] || cap="$LEARN_SHOWN_MAX"
  [ "$kind" = access ] && skipb=",access,permission,"
  learn__awk text "$kind" "$doc" > "$t/entries"
  : > "$t/raw"; : > "$t/cam"; : > "$t/map"; : > "$t/words"; : > "$t/tt"; : > "$t/ra"; : > "$t/rb"; : > "$t/rt"
  LC_ALL=C awk -F'\t' -v rawf="$t/raw" -v camf="$t/cam" -v mapf="$t/map" "$LEARN_TOK_AWK" "$t/entries" || return 1
  head -c 1048576 "$terms" 2>/dev/null | LC_ALL=C tr '\0' ' ' |
    LC_ALL=C awk -v wordsf="$t/words" -v ttf="$t/tt" -v kind="$kind" "$LEARN_TERM_AWK" || return 1
  csv="$(LC_ALL=C awk -F'\t' '{ printf "%s%s", (NR > 1 ? "," : ""), $1 }' "$t/words")"
  # Every word each token names, in list order: the join counts the cap over all of them (a capped
  # word never hides a narrower one on the same token) and keeps the text order for the chosen word.
  case "$LEARN_TERM_ENTRIES_MAX" in ''|*[!0-9]*) return 1 ;; esac
  if [ -n "$csv" ] && [ -s "$t/cam" ]; then
    "$LEARN_CORE" --topic-hits-all "$csv" "$t/cam" > "$t/ra" 2>/dev/null || return 1
  fi
  if [ -n "$topics" ] && [ -s "$t/raw" ] && [ -s "$t/tt" ]; then
    "$LEARN_CORE" --topic-hits-all "$topics" "$t/raw" > "$t/rb" 2>/dev/null || return 1
    "$LEARN_CORE" --topic-hits-all "$topics" "$t/tt" > "$t/rt" 2>/dev/null || return 1
  fi
  ntok=$(( $(wc -l < "$t/map") )); ntt=$(( $(wc -l < "$t/tt") ))
  {
    sed "s/^/M$tab/" "$t/map"; sed "s/^/W$tab/" "$t/words"; sed "s/^/A$tab/" "$t/ra"
    sed "s/^/B$tab/" "$t/rb"; sed "s/^/T$tab/" "$t/rt"; sed "s/^/E$tab/" "$t/entries"
  } | LC_ALL=C awk -v cap="$cap" -v ntok="$ntok" -v ntt="$ntt" -v tmax="$LEARN_TERM_ENTRIES_MAX" \
    -v skipb="$skipb" "$LEARN_JOIN_AWK" > "$t/out" || jrc="${PIPESTATUS[1]}"
  [ "$jrc" -eq 0 ] || return 1
  cat "$t/out"
  return 0
}

