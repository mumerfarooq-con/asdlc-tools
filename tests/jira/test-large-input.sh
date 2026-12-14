#!/usr/bin/env bash
# Inputs bigger than the pipe buffer (issue #23). Under `set -o pipefail`, a reader that exits early
# (awk's exit, head, grep -q) leaves the writer with a closed pipe, and the whole pipeline fails.
# Small inputs fit in the buffer, so only large ones show it. Each case feeds more than 256 KB.
# SIGPIPE is ignored, as it is under Claude Code, so a write to a closed pipe is an error the script
# sees on every machine. Synthetic fixtures only.
. "$(dirname "$0")/helpers.sh"
PS="$SHARED/plan-state.sh"; PD="$S/pr-description.sh"; RR="$SHARED/review-report.sh"; RS="$S/run-state.sh"
nopipe() { bash -c 'trap "" PIPE; exec "$@"' nopipe "$@"; }
pad() { head -c "$1" /dev/zero | tr '\0' 'x' | fold -w 100; printf '\n'; }   # <bytes> of 100-byte lines
REAL_GIT="$(command -v git)"

# A git shim on PATH: `worktree list --porcelain` prints git's real list, then 3000 made-up stanzas
# (over 256 KB). Every other git command is the real one.
fake_git() {  # <dir>
  mkdir -p "$1"
  local i=0
  while [ "$i" -lt 3000 ]; do
    printf 'worktree /nonexistent/pad-%04d\nHEAD %040d\nbranch refs/heads/pad-%04d\n\n' "$i" 0 "$i"; i=$((i + 1))
  done > "$1/pad.txt"
  printf '#!/bin/sh\ncase " $* " in *" worktree list --porcelain "*) "%s" "$@" || exit; exec cat "%s/pad.txt" ;; esac\nexec "%s" "$@"\n' \
    "$REAL_GIT" "$1" "$REAL_GIT" > "$1/git"
  chmod +x "$1/git"
}

t "pr-description: a plan over 256 KB (Goal first, a long Tests section) gets its description"
sandbox; mkdir plans
printf 'a\n' > a.txt; git add a.txt; git commit -qm init
git checkout -qb feature/PROJ-1-x; printf 'b\n' >> a.txt; git commit -qam change
{
  printf '# PROJ-1: plan\n\n## Goal\nShip the large plan.\n\n## Context used\n- Ticket sections: all\n\n'
  printf '## What else uses this\n| Usage | What it does | Verdict | Why |\n|---|---|---|---|\n| a.py:1 | reads it | fine | read only |\n\n'
  printf '## Must still work\n- As a user, when I log in, I still can.\n\n## Changes\n### Task 1: step 1\n- Goal: do step 1\n\n'
  printf '## Tests\n- a test\n'; pad 300000
  printf '\n## Risk\nLow.\n\n## Open questions\nNone\n\n## Critic notes\n| # | Severity | Finding | Evidence | Planner response |\n|---|---|---|---|---|\n| 1 | note | none | n/a | n/a |\n'
} > plans/PROJ-1.plan.md
"$PS" stamp plans/PROJ-1.plan.md >/dev/null
[ "$(wc -c < plans/PROJ-1.plan.md | tr -d ' ')" -gt 262144 ] && ok || nok "the fixture plan is not over 256 KB"
run nopipe "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; assert_eq "$ERR" "" "stderr (no broken pipe)"
assert_contains "$OUT" "pr-description: plans/PROJ-1/pr-description.md bytes=" "stdout"
assert_file plans/PROJ-1/pr-description.md
assert_contains "$(cat plans/PROJ-1/pr-description.md 2>/dev/null)" "Ship the large plan." "the Goal is under Why"
assert_not_contains "$(cat plans/PROJ-1/pr-description.md 2>/dev/null)" "xxxx" "nothing past the Goal is taken"

t "review-report: a report over 256 KB after its Human must read section is read"
sandbox
{ printf '# Review\n\n## Human must read\nRisk tier: high\n| # | Hunk | Reason | Why |\n|---|---|---|---|\n'
  printf '| 1 | `app/settings.py:7` | env-config | x |\n\n## Findings\n'; pad 300000; } > big.md
run nopipe "$RR" must-read big.md
assert_eq "$CODE" "0" "exit"; assert_eq "$ERR" "" "stderr (no broken pipe)"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, reasons, n: (.rows | length)}' 2>/dev/null)" \
  '{"tier":"high","reasons":["env-config"],"n":1}' "parsed"

t "asdlc_linked_worktree: a worktree list over 256 KB still finds the main checkout, silently"
sandbox; echo base > README; git add README; git commit -qm base; M="$SB"
WT="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$WT"); git worktree add -q "$WT/wt" -b wt 2>/dev/null
FG="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$FG"); fake_git "$FG"
got="$(cd "$WT/wt" && PATH="$FG:$PATH" nopipe bash -c \
  '. "$1/lib.sh"; if asdlc_linked_worktree; then echo "0:$ASDLC_MAIN_CHECKOUT"; else echo "1:"; fi' x "$S" 2>&1)"
assert_eq "$got" "0:$M" "main reported, nothing on stderr"

t "start-branch: the worktree holding the target branch is named with a long worktree list"
# A plan started under 1.14 in the main checkout (its branch checked out there, clean) moves into its
# worktree, which needs the main checkout back on the target branch; another worktree holds it.
sandbox; echo base > README; git add README; git commit -qm base; mkdir plans
git checkout -qb feature/PROJ-2-big-list
WT="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$WT"); git worktree add -q "$WT/held" main 2>/dev/null
printf '# PROJ-2: plan\n\n## Changes\n### Task 1\nDo it.\n' > plans/PROJ-2.plan.md
"$PS" stamp plans/PROJ-2.plan.md >/dev/null
sed "1,/^-->/s/^status: .*/status: approved/" plans/PROJ-2.plan.md > plans/t && mv plans/t plans/PROJ-2.plan.md
"$PS" set plans/PROJ-2.plan.md branch feature/PROJ-2-big-list >/dev/null
FG="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$FG"); fake_git "$FG"
OLDPATH="$PATH"; PATH="$FG:$PATH"
run nopipe "$RS" start-branch plans/PROJ-2.plan.md "big list"
PATH="$OLDPATH"
assert_eq "$CODE" "1" "exit"
assert_contains "$ERR" "main is checked out in the worktree $WT/held" "names the worktree"
assert_eq "$(git symbolic-ref --short HEAD)" "feature/PROJ-2-big-list" "the main checkout is still on its branch"

finish
