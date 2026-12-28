#!/usr/bin/env bash
# The tester's mapping of a plan's "Must still work" items (and, on the last slice, its "Example:" lines) to tests,
# decided by a script, not by the tester's word. The rules and the table format are in msw-lib.sh.
# Usage:
#   must-still-work.sh init <plan> [--all-slices]  write plans/<ID>/must-still-work.md (atomic, under the claim guard) with one row
#                                  per item and a hint in each Test and Result cell; prints
#                                  "ITEMS <n>: <m> must still work, <e> examples". Example rows only on the last slice
#                                  (or a plan with no slices); --all-slices (the pipeline's call) always includes them.
#                                  No items: refused, and an older table removed.
#   must-still-work.sh check <plan>                prints one line, read-only: "MSW PASS <n> items: <t> tested, <m> manual" or
#                                  "MSW FAIL <k> of <n>: no test <ids>; failing <ids>; bad row <ids>; examples <m> of <x>"
#                                  (empty groups left out; "no table" when there is none). Exit 0 for either line:
#                                  route on the words, never on the exit status alone.
#   must-still-work.sh files <plan>                the test paths the table references (valid ones only), one per line,
#                                  sorted, no duplicates, relative to the build tree; read-only; nothing when there is
#                                  no table
# <plan> is a path ending .plan.md, or a bare ticket id meaning ./plans/<ID>.plan.md. Called from a plan worktree it
# works in the main checkout. Test paths are looked up in the tree the plan's build claim records, else the
# repository root. Stdout holds ids, counts, fixed words and paths of test files only: never a plan line, a table
# cell or a test name.
# Exit codes: 0 a line was printed (ITEMS, MSW PASS, MSW FAIL) or the files list (possibly empty); 2 refused (usage,
# no such plan, a symbolic-link plan or table, no header block, no Must still work items, more than 50 items,
# a recorded tree that does not exist, a plan worktree whose main checkout it cannot enter); 10 init, while another
# session holds the plan's claim live (nothing written); 1 an unexpected failure.
set -euo pipefail
HERE="$(dirname "${BASH_SOURCE[0]}")"
. "$HERE/plan-lib.sh"
. "$HERE/worktree-lib.sh"
. "$HERE/claim-lib.sh"     # sources session-lib.sh
. "$HERE/msw-lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
export LC_ALL=C

usage() { die 2 "usage: must-still-work.sh init <plan> [--all-slices] | check <plan> | files <plan>"; }
# Explicit tests, not ${1:?}: under bash 3.2 the EXIT trap in plan-lib.sh turns that failure into exit 0.
[ "$#" -ge 2 ] && [ -n "$1" ] && [ -n "$2" ] || usage
cmd="$1"; plan="$2"
case "$cmd" in init|check|files) ;; *) usage ;; esac
all=0
if [ "$cmd" = init ] && [ "$#" -eq 3 ] && [ "$3" = --all-slices ]; then all=1
elif [ "$#" -ne 2 ]; then usage; fi
case "$plan" in
  */*|*.md) ;;
  *) if has_eol "$plan" || ! re_ok "$plan" '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
       die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
     fi
     plan="./plans/$plan.plan.md" ;;
esac

case "$cmd" in
  init)
    claim_guard   # exit 10 when another session holds the plan's claim live
    rc=0
    msw_prepare "$all" || rc=$?
    if [ "$rc" -ne 0 ]; then
      # No items: an older table must not stand in for this plan.
      if [ "${MSW_ZERO:-0}" = 1 ] && [ -f "$MSW_TABLE" ] && [ ! -L "$MSW_TABLE" ]; then rm -f "$MSW_TABLE"; fi
      exit 2
    fi
    pdir="$(dirname "$MSW_TABLE")"
    [ ! -L "$pdir" ] || die 2 "refusing: $pdir is a symbolic link"
    [ -d "$pdir" ] || mkdir "$pdir" 2>/dev/null || [ -d "$pdir" ] || die 2 "refusing: could not create $pdir"
    { [ ! -L "$MSW_TABLE" ] && [ ! -d "$MSW_TABLE" ]; } || die 2 "refusing: $MSW_TABLE is a symbolic link or a directory"
    otmp="$(mktemp "$pdir/.must-still-work.md.tmp.XXXXXX")"
    { printf '%s\n' "$MSW_H1"
      printf '%s\n' '| # | Item | Test | Result |'
      printf '%s\n' '|---|---|---|---|'
      printf '%s\n' "$MSW_ITEMS" | awk '
        function rep(s, from, to,   out, p) {
          out = ""
          while ((p = index(s, from)) > 0) { out = out substr(s, 1, p - 1) to; s = substr(s, p + length(from)) }
          return out s
        }
        { p = index($0, "\t"); id = substr($0, 1, p - 1)
          print "| " id " | " rep(substr($0, p + 1), "|", "\\|") " | <test " id "> | <result " id "> |" }'
    } > "$otmp"
    plan_guard_final   # the claim again, right before the move (exit 10, the temp file removed)
    mv "$otmp" "$MSW_TABLE"
    echo "ITEMS $((MSW_NM + MSW_NE)): $MSW_NM must still work, $MSW_NE examples"
    ;;
  check)
    rc=0
    msw_check || rc=$?
    [ "$rc" -le 1 ] || exit 2
    ;;
  files)
    msw_files
    ;;
esac
