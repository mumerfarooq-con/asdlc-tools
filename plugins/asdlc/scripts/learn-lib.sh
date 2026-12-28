# shellcheck shell=bash
# Access rules and known traps, one library: the path rule for ACCESS_RULES_PATH and KNOWN_TRAPS_PATH,
# the entry parsers, and the match of a change's terms against the entries. Sourced, never run; it sets
# no shell option. Written for bash 3.2 and mawk-safe awk. Everything that reads or writes either file
# goes through it (jira-setup.sh, tree-lib.sh, impact-scan.sh, plan-lib.sh validate). The reviewer prompts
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
# The match (the contract Task 2's impact.md lines and Task 3's validate warnings are built on)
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
#     Route (a), a term: the term's letters, lower-cased, separators dropped, form a word of 2 to 40
#       letters (a term with a digit is skipped); an entry token that contains _ - or . is first joined
#       in camel case (badge_level_id -> BadgeLevelId, because the matcher splits at _), then the
#       matcher's 1 to 3 consecutive parts rule applies. So the term badge_level matches badge_level,
#       BadgeLevel, badge_levels and badge_level_id, not badgelevelx.
#     Route (b), a shared topic: a word of <topics csv> that the entry's text names AND some term names.
#     Output, to stdout: one line per matched entry, in the file's order, tab separated:
#         <key> <kind> <what>
#       <key>   the trap's id (T-003), or the access entry's heading (printable ASCII)
#       <kind>  "term" (what: the term, only characters of [A-Za-z0-9_.-], at most 40) or "topic"
#               (what: the topic word); an entry matched by route (a) is listed once, as "term"
#       without "all" and with more than LEARN_SHOWN_MAX matches: the first LEARN_SHOWN_MAX, then a last line
#       "(+<n> more)" for the rest. Nothing is printed for no match, a missing or non-regular terms
#       file or <doc> (the caller says which of those it was).
#     Status: 0 matches or none; 1 the match could not run: impact-core.sh missing or not executable,
#       its --topic-hits failed (a bad topic word), or it printed a line that is not "<n><TAB><word>";
#       2 wrong arguments (a fifth argument other than "all", a kind other than traps or access).
#     Nothing else reaches stdout or stderr: not a line of the entry, not a byte of the terms file.
#
# Exit codes: the library never exits on its own. The one literal exit 1 is in learn__die, which only
# ever runs in the subshell that walks a path (it makes that subshell fail). Statuses: learn_path_ok 0 or
# 1; learn_paths_ok 0, 1, 2 or 3; the parsers and learn_count 0; learn_match 0, 1 or 2.

# Interface commit: the functions below are stubs; the next commit fills them in.
LEARN_PATH_RE='^[A-Za-z0-9._/-]+$'
LEARN_ACCESS_MARKER='<!-- Entries start below this line. -->'
LEARN_TRAPS_MARKER='<!-- Entries start below this line, newest first. -->'
LEARN_ASK_MISSING='access rules missing for'
LEARN_SHOWN_MAX=20
LEARN_CORE="${BASH_SOURCE[0]%/*}/impact-core.sh"

learn__die() { exit 1; }
learn_path_ok() { return 1; }
learn_paths_ok() { return 1; }
learn_traps() { return 0; }
learn_trap_ids() { return 0; }
learn_access() { return 0; }
learn_count() { return 0; }
learn_traps_check() { return 0; }
learn_access_check() { return 0; }
learn_match() { return 1; }
