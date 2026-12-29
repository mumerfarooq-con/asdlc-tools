# shellcheck shell=bash
# Access rules and known traps, one library: the path rule for ACCESS_RULES_PATH and KNOWN_TRAPS_PATH,
# the entry parsers, and the match of a change's terms against the entries. Sourced, never run; it sets
# no shell option. Written for bash 3.2 and mawk-safe awk. Everything that reads or writes either file
# goes through it (jira-setup.sh, tree-lib.sh, impact-scan.sh, plan-lib.sh validate, known-traps.sh and
# the human-only writer of a confirmed entry). It also holds the known-trap draft's pieces: the next id,
# the hashes, the tree fingerprint, the gather record and the draft check (below). The reviewer prompts
# keep a prose copy of the allowlist (they read the config at the merge base); LEARN_PATH_RE is that same
# regex, and a pin keeps the two equal. It sources jira/scripts/review-lib.sh (asdlc_plain_walk) and
# reaches the topic matcher through scripts/impact-core.sh (a link to shared/scripts/impact-core.sh).
#
# Constants
#   LEARN_PATH_RE        '^[A-Za-z0-9._/-]+$'
#   LEARN_ACCESS_MARKER  '<!-- Entries start below this line. -->'                 (the template's line)
#   LEARN_TRAPS_MARKER   '<!-- Entries start below this line, newest first. -->'   (the template's line)
#   LEARN_ASK_MISSING    'access rules missing for'  (the open question's words: planner rule, critic
#                        check, template and the validate warning all say it this way)
#   LEARN_SHOWN_MAX      20  (learn_match lists at most this many entries, then "(+<n> more)")
#   LEARN_TERM_ENTRIES_MAX 2 (route (a): a term that meets more entries than this names none of them)
#   LEARN_TERM_PASSES    8   (route (a): at most this many matcher passes to drop capped words)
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
# says so). Every parser returns 0 and prints nothing else, to stdout only, whatever the file holds.
#   learn_traps <file>        one line per valid entry, tab separated: <id> <date> <bug> <cause>
#                             Valid heading: "## T-<nnn> | <YYYY-MM-DD> | <KEY-n> (caused by <KEY-n>|unknown)"
#                             with 3 to 9 digits. <cause> is the key or "unknown".
#   learn_trap_ids <file>     one id per line: every "## T-<digits>" heading (also "t-", valid or not: a
#                             near miss, a hand edit), as T-<digits>. More than 9 digits print as
#                             T-999999999. Ids are never reused, so a next id starts from the largest.
#   learn_access <file>       one line per entry, tab separated: <heading> <check files>
#                             <check files>: the paths from "Where the check lives:", comma separated
#                             (empty when none). The value is split at , and ;, each item cut at its FIRST
#                             ":" (a/b.py::f and views.py:CourseView.get give a/b.py and views.py), and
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
#     and each token is one line to impact-core.sh --topic-hits (which reports the first word per line).
#     Route (a), on the ACCESS rules only, a term of one identifier part names no entry (Gadget, email, join, HTML: no _ - . or
#       space inside and no lower-to-upper or acronym-to-word camel boundary, so my_quota, OrderLineItem,
#       HTTPServer, is-visible, a.b still count). It is judged on the raw term, before lower-casing and
#       before the same-word de-dup, in both modes (all is only the display cap's absence, so the
#       planner's W1/W2 runs and impact-scan agree). A term line with a space counts as one term whose
#       space is a separator (so "badge level" has two parts, as before it formed the word badgelevel).
#       Known-trap entries keep matching one-part terms (their spot lines are hand-picked words; the S1 eval
#       lost a real trap match to the rule). Route (b) topics are unchanged: a one-part term still names a topic.
#     Route (a), a term: the term's letters, lower-cased, separators dropped, form a word of 2 to 40
#       letters (a term with a digit is skipped); an entry token that contains _ - or . is first joined
#       in camel case (badge_level_id -> BadgeLevelId, because the matcher splits at _), then the
#       matcher's 1 to 3 consecutive parts rule applies. So the term badge_level matches badge_level,
#       BadgeLevel, badge_levels and badge_level_id, not badgelevelx. A term that meets more than
#       LEARN_TERM_ENTRIES_MAX entries of <doc> counts for none of them: a core model name (Course) that
#       most entries name says nothing about which one the change touches. Such an entry can still match
#       through another term or route (b). The matcher names one word per token (the first in the
#       term list), so a capped word is dropped and the match run again, at most LEARN_TERM_PASSES
#       times; a word hidden behind an uncapped one on a token is not counted there, so with
#       overlapping terms the result can depend on their order. Route (b) has the same one word per
#       token: on the access rules a token naming access and payment reports access, which is skipped.
#     Route (b), a shared topic: a word of <topics csv> that the entry's text names AND some term names.
#       On the access rules the topics access and permission do not count: every entry is about them.
#     Output, to stdout: one line per matched entry, in the file's order, tab separated:
#         <key> <kind> <what>
#       <key>   the trap's id (T-003), or the access entry's heading (printable ASCII)
#       <kind>  "term" (what: the term, only characters of [A-Za-z0-9_.-], at most 40) or "topic"
#               (what: the topic word, lower-case); an entry matched by route (a) is listed once, as "term"
#       without "all" and with more than LEARN_SHOWN_MAX matches: the first LEARN_SHOWN_MAX, then a last line
#       "(+<n> more)" for the rest. Nothing is printed for no match, a missing or non-regular terms
#       file or <doc> (the caller says which of those it was).
#     Status: 0 matches or none; 1 the match could not run: impact-core.sh missing or not executable,
#       its --topic-hits failed (a bad topic word), or it printed a line that is not "<n><TAB><word>";
#       2 wrong arguments (a fifth argument other than "all", a kind other than traps or access).
#     Nothing else reaches stdout or stderr: not a line of the entry, not a byte of the terms file.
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
# Exit codes: the library never exits on its own. The one literal exit 1 is in learn__die, which only
# ever runs in the subshell that walks a path (it makes that subshell fail). Statuses: learn_path_ok 0 or
# 1; learn_paths_ok 0, 1, 2 or 3; the parsers and learn_count 0; learn_match 0, 1 or 2; the draft
# functions as listed above.

LEARN_PATH_RE='^[A-Za-z0-9._/-]+$'
LEARN_ACCESS_MARKER='<!-- Entries start below this line. -->'
LEARN_TRAPS_MARKER='<!-- Entries start below this line, newest first. -->'
LEARN_ASK_MISSING='access rules missing for'
LEARN_SHOWN_MAX=20
LEARN_TERM_ENTRIES_MAX=2
LEARN_TERM_PASSES=8
_ll="${BASH_SOURCE[0]%/*}"; [ "$_ll" != "${BASH_SOURCE[0]}" ] || _ll=.
LEARN_CORE="$_ll/impact-core.sh"
if ! declare -F asdlc_plain_walk >/dev/null 2>&1; then
  . "$_ll/../jira/scripts/review-lib.sh"   # asdlc_plain_walk
fi
unset _ll

# ---- paths ----------------------------------------------------------------------------------------
learn__die() { exit 1; }   # only ever runs in the subshell of learn_path_ok's walk

# The shared helpers of the trap scripts (known-traps.sh, trap-write.sh) and of the record parser. They live
# here, not in jira/scripts/lib.sh, because this library is sourced alone (the tests, impact-scan's matcher)
# and its own record parser needs the key check. The key rule exists in four named copies that cannot call
# each other: this function (bash), LEARN_AWK's iskey (awk), learn__causes_ok (a list form) and the regex in
# hooks/edit-guard.sh (that hook sources no lib). Each names this one; test-learn.sh and
# test-edit-guard-drafter.sh run one sample set over those four. There are more copies: the inline awk key
# regexes in this file (grep for A-Z0-9_]*-[0-9]), which that sample set does not cover, and asdlc_is_key
# in jira/scripts/lib.sh, which has no 64-byte cap. Do not swap one for another.
#   asdlc_is_key64 <s>      status 0 for a ticket key: [A-Z][A-Z0-9_]*-[0-9]+, at most 64 bytes, byte rules (LC_ALL=C)
#   asdlc_plain_file <path> status 0 for a regular file (not a link) with no symlink and no '', '.', '..' part on the way
#   asdlc_hex_of <h>        prints the 64 lower-case hex of <h> or sha256:<h>; status 1 otherwise
asdlc_is_key64() { local LC_ALL=C; [[ ${1-} =~ ^[A-Z][A-Z0-9_]*-[0-9]+$ ]] && [ ${#1} -le 64 ]; }
asdlc_plain_file() { ( asdlc_plain_walk "$1" learn__die ) >/dev/null 2>&1 && [ -f "$1" ] && [ ! -L "$1" ]; }
asdlc_hex_of() {
  local h="${1#sha256:}"
  [[ $h =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$h"
}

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
# awk cannot call bash: the twin of asdlc_is_key64 (same rule, same 64-byte cap; the cap is new here)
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
    if (op == "traps" || op == "text") {
      tparse(); if (!tvalid) return
      if (op == "traps") print tid "\t" tdate "\t" tbug "\t" tcause
      else { text = V[1] " " V[2]; gsub(/[^ -~]/, " ", text); print tid "\t" text }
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

learn__awk() {  # <op> <kind> <file>: the parsers' one reader; prints nothing for a file it will not read
  local marker="$LEARN_ACCESS_MARKER"
  [ "$2" != traps ] || marker="$LEARN_TRAPS_MARKER"
  [ -f "$3" ] && [ ! -L "$3" ] || return 0
  head -c 1048576 "$3" 2>/dev/null | LC_ALL=C tr '\0' ' ' | LC_ALL=C awk -v op="$1" -v kind="$2" -v marker="$marker" "$LEARN_AWK" 2>/dev/null || true
  return 0
}
learn_traps() { learn__awk traps traps "${1-}"; }
learn_trap_ids() { learn__awk ids traps "${1-}"; }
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
# access rules, else empty: route (b) topics that do not count).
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
  local terms="$1" topics="$2" doc="$3" kind="$4" mode="$5" t="$6" csv cap=0 ntok ntt jrc=0 tab=$'\t' skipb="" over pass
  [ "$mode" = all ] || cap="$LEARN_SHOWN_MAX"
  [ "$kind" = access ] && skipb=",access,permission,"
  learn__awk text "$kind" "$doc" > "$t/entries"
  : > "$t/raw"; : > "$t/cam"; : > "$t/map"; : > "$t/words"; : > "$t/tt"; : > "$t/ra"; : > "$t/rb"; : > "$t/rt"
  LC_ALL=C awk -F'\t' -v rawf="$t/raw" -v camf="$t/cam" -v mapf="$t/map" "$LEARN_TOK_AWK" "$t/entries" || return 1
  head -c 1048576 "$terms" 2>/dev/null | LC_ALL=C tr '\0' ' ' |
    LC_ALL=C awk -v wordsf="$t/words" -v ttf="$t/tt" -v kind="$kind" "$LEARN_TERM_AWK" || return 1
  csv="$(LC_ALL=C awk -F'\t' '{ printf "%s%s", (NR > 1 ? "," : ""), $1 }' "$t/words")"
  # The matcher reports one word per token, the first in list order, so a capped word (Course) would
  # hide a narrower one on the same token (CourseReviewAdmin). Drop the capped words and match again
  # until none is left to drop, at most LEARN_TERM_PASSES passes (the join applies the cap either way).
  case "$LEARN_TERM_ENTRIES_MAX" in ''|*[!0-9]*) return 1 ;; esac
  pass=0
  while [ -n "$csv" ] && [ -s "$t/cam" ]; do
    pass=$((pass + 1))
    "$LEARN_CORE" --topic-hits "$csv" "$t/cam" > "$t/ra" 2>/dev/null || return 1
    over="$(LC_ALL=C awk -F'\t' -v tmax="$LEARN_TERM_ENTRIES_MAX" 'NR == FNR { M[NR] = $1; next }
      !((M[$1], $2) in S) { S[M[$1], $2] = 1; if (++DF[$2] == tmax + 1) printf ",%s", $2 }' "$t/map" "$t/ra")"
    [ -n "$over" ] && [ "$pass" -lt "$LEARN_TERM_PASSES" ] || break
    csv="$(printf '%s\n' "$csv" | LC_ALL=C awk -v over="$over," '{ n = split($0, W, ","); o = ""
      for (i = 1; i <= n; i++) if (!index(over, "," W[i] ",")) o = o (o == "" ? "" : ",") W[i]; print o }')"
    : > "$t/ra"
  done
  if [ -n "$topics" ] && [ -s "$t/raw" ] && [ -s "$t/tt" ]; then
    "$LEARN_CORE" --topic-hits "$topics" "$t/raw" > "$t/rb" 2>/dev/null || return 1
    "$LEARN_CORE" --topic-hits "$topics" "$t/tt" > "$t/rt" 2>/dev/null || return 1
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
learn__causes_ok() {   # a list form of the key rule, its own copy (the shared one is asdlc_is_key64 above); it adds no 64-byte cap per key
  local LC_ALL=C
  [ "${1-}" = unknown ] || [[ ${1-} =~ ^[A-Z][A-Z0-9_]*-[0-9]+(,[A-Z][A-Z0-9_]*-[0-9]+){0,10}$ ]]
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
  printf '%s\n' "$out" | head -n 20
  return 1
}
