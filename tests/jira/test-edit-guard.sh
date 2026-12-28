#!/usr/bin/env bash
# The optional edit guard (hooks/edit-guard.sh, D-P11 part 2): a PreToolUse hook fed synthetic
# hook input on stdin. Synthetic sessions only, as in test-claims.sh: session A is this test shell
# ($$, alive for the whole test), session B is a "holder" process (a cat blocked on a FIFO, killed by
# the trap), and a dead PID is a finished `true`. Claims are taken with plan-state.sh and given a
# recorded tree the way test-env.sh write records it (a "tree: <path>" line in the owner record).
# No sleeps, no network.
. "$(dirname "$0")/helpers.sh"
PS="$SHARED/plan-state.sh"; HOOK="$ROOT/plugins/asdlc/hooks/edit-guard.sh"
ps_() { "$BASH" "$PS" "$@"; }

HOLDERS=()
guard_cleanup() {
  local p
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do wait "$p" 2>/dev/null; done
  cleanup
}
trap guard_cleanup EXIT

SID_A="aaaa1111-test-session-a"; SID_B="bbbb2222-test-session-b"
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A"
unset ASDLC_SESSION_COMM CLAUDE_PROJECT_DIR

sandbox; MAIN="$SB"; mkdir plans src
echo a > src/a.txt; echo r > README.md
git add -A >/dev/null; git commit -qm init
mkdir .worktrees
git worktree add -q -b feat/k1 .worktrees/K1 >/dev/null 2>&1 || nok "setup: worktree add"
git worktree add -q -b feat/k2 .worktrees/K2 >/dev/null 2>&1 || nok "setup: worktree add K2"
WT="$MAIN/.worktrees/K1"; WT2="$MAIN/.worktrees/K2"
OUTSIDE="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$OUTSIDE")
mkfifo "$OUTSIDE/hold"
new_holder() { cat "$OUTSIDE/hold" >/dev/null 2>&1 & HOLDERS+=($!); HOLDER=$!; }
new_holder; PID_B="$HOLDER"
DEAD="$(dead_pid)"   # helpers.sh: a PID the kernel never hands out

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }
body() { printf '# %s: plan\n\n## Changes\n### Task 1\n1. do it\n' "$1"; }
mk() { body "$1" > "plans/$1.plan.md"; ps_ stamp "plans/$1.plan.md" >/dev/null; }
OWN() { printf '%s' "$MAIN/plans/$1/.run.lock/owner"; }
rec_set() {  # <ID> <key> <value>: set (or add) one key of the owner record
  K="$2:" V="$3" awk '$1 == ENVIRON["K"] {next} {print} END {print ENVIRON["K"] " " ENVIRON["V"]}' \
    "$(OWN "$1")" > "$OUTSIDE/rec.tmp" && mv "$OUTSIDE/rec.tmp" "$(OWN "$1")"
}
rec_del() { K="$2:" awk '$1 != ENVIRON["K"]' "$(OWN "$1")" > "$OUTSIDE/rec.tmp" && mv "$OUTSIDE/rec.tmp" "$(OWN "$1")"; }

# The hook input for a tool call. tool: Write (default), Edit, MultiEdit or NotebookEdit.
input() {  # <path> [tool] [session_id] [cwd]
  jq -nc --arg p "$1" --arg tn "${2:-Write}" --arg sid "${3:-$SID_A}" --arg cwd "${4:-$MAIN}" '
    {session_id: $sid, transcript_path: "/x.jsonl", cwd: $cwd, permission_mode: "default",
     hook_event_name: "PreToolUse", tool_name: $tn, tool_use_id: "toolu_x",
     tool_input: (if $tn == "NotebookEdit" then {notebook_path: $p, new_source: "x"}
                  elif $tn == "Edit" then {file_path: $p, old_string: "a", new_string: "b"}
                  elif $tn == "MultiEdit" then {file_path: $p, edits: [{old_string: "a", new_string: "b"}]}
                  else {file_path: $p, content: "x"} end)}'
}
# Run the hook as Claude Code would: the input on stdin, the project dir set, under this test's bash.
# Session A ($$, an ancestor of the hook) needs no opt-in; a forged CLAUDE_PID (session B) counts only
# with ASDLC_TEST_FIXTURE_CHECK=1 (D6), which as_b and each B call below set.
hook_raw() {  # <stdin text> [VAR=value...]: as session A unless the assignments say otherwise
  local in="$1"; shift
  run env CLAUDE_PROJECT_DIR="$MAIN" CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@" \
    "$BASH" -c 'printf "%s" "$1" | "$0" "$2"' "$BASH" "$in" "$HOOK"
}
hook() { local p="$1"; shift; hook_raw "$(input "$p")" "$@"; }   # <path> [VAR=value...]
MSG="asdlc edit guard: this build works in $WT; write there, not in the main checkout"
expect_allow() {  # <what>
  assert_eq "$CODE" "0" "$1: exit"; assert_eq "$ERR" "" "$1: stderr"; assert_eq "$OUT" "" "$1: stdout"
}
expect_deny() {  # <what> [tree]
  assert_eq "$CODE" "2" "$1: exit"
  assert_eq "$ERR" "asdlc edit guard: this build works in ${2:-$WT}; write there, not in the main checkout" "$1: reason"
  assert_eq "$OUT" "" "$1: stdout"
}

# Session A builds K1 in its plan worktree.
mk K1; as_a ps_ claim K1 build >/dev/null || nok "setup: claim K1"
rec_set K1 tree "$WT"

t "guard off allows: no EDIT_GUARD line, off, a value other than on, on then off, no config"
hook "$MAIN/src/a.txt"; expect_allow "no EDIT_GUARD line (the default)"
conf_set EDIT_GUARD off; hook "$MAIN/src/a.txt"; expect_allow "EDIT_GUARD=off"
conf_set EDIT_GUARD onx; hook "$MAIN/src/a.txt"; expect_allow "EDIT_GUARD=onx"
conf_set EDIT_GUARD on; conf_set EDIT_GUARD off; hook "$MAIN/src/a.txt"; expect_allow "on then off: the last line wins"
mv .asdlc/jira.conf "$OUTSIDE/conf.saved"
hook "$MAIN/src/a.txt"; expect_allow "no config"
hook_raw "not json"; expect_allow "no config: the input is never read"
mv "$OUTSIDE/conf.saved" .asdlc/jira.conf
conf_set EDIT_GUARD on
hook "$MAIN/src/a.txt"; expect_deny "on: the same write is refused"
conf_set EDIT_GUARD '"on"'; hook "$MAIN/src/a.txt"; expect_deny "a quoted on"

t "a write in this build's worktree is allowed"
hook "$WT/src/a.txt"; expect_allow "an existing file"
hook "$WT/src/new/deep/b.txt"; expect_allow "a new file in new directories"
hook_raw "$(input "$WT/README.md" Edit)"; expect_allow "Edit"
hook "$WT" ; expect_allow "the tree itself"

t "a write in the main checkout outside plans/ and prds/ is refused, naming the tree"
hook "$MAIN/src/a.txt"; expect_deny "Write on a tracked file"
hook_raw "$(input "$MAIN/src/a.txt" Edit)"; expect_deny "Edit"
hook_raw "$(input "$MAIN/src/a.txt" MultiEdit)"; expect_deny "MultiEdit"
hook_raw "$(input "$MAIN/nb/n.ipynb" NotebookEdit)"; expect_deny "NotebookEdit (notebook_path)"
hook "$MAIN/README.md"; expect_deny "a file at the top"
hook "$MAIN/src/new/c.txt"; expect_deny "a new file in a new directory"
hook "$MAIN/.asdlc/jira.conf"; expect_deny ".asdlc"
hook "$WT2/src/a.txt"; expect_deny "another plan's worktree"
hook "$WT/../../src/a.txt"; expect_deny "a .. path out of the worktree"
hook "$MAIN/plans/../src/a.txt"; expect_deny "a .. path out of plans"
hook_raw "$(input "src/a.txt" Write "$SID_A" "$MAIN")"; expect_deny "a relative path from the input's cwd"
hook "$MAIN/src/a.txt" CLAUDE_CODE_SESSION_ID=; expect_deny "the session id from the input alone"
[ "$(cat src/a.txt)" = a ] && ok || nok "the hook wrote to the file"

t "plans/ and prds/ are allowed"
hook "$MAIN/plans/K1.plan.md"; expect_allow "the plan"
hook "$MAIN/plans/K1/review/notes.md"; expect_allow "a new file under plans/"
hook "$MAIN/prds/new.md"; expect_allow "a new prd"
hook "$MAIN/plansx/a.md"; expect_deny "plansx is not plans/"

t "a path outside the main checkout is allowed"
hook "$OUTSIDE/x.txt"; expect_allow "another directory"
hook "/nonexistent-root-dir/a/b.txt"; expect_allow "a path under a missing directory"
hook "$(dirname "$MAIN")/$(basename "$MAIN")x/a.txt"; expect_allow "a sibling with the same prefix"

t "a symlinked path that resolves into the main checkout is refused"
ln -s "$MAIN/src" "$OUTSIDE/srclink"; ln -s "$MAIN/src/a.txt" "$OUTSIDE/filelink"
mkdir -p "$OUTSIDE/d"; ln -s ../filelink "$OUTSIDE/d/rel"
ln -s "$MAIN/src" "$WT/shared"
hook "$OUTSIDE/srclink/new.txt"; expect_deny "through a symlinked directory"
hook "$OUTSIDE/filelink"; expect_deny "a symlinked file"
hook "$OUTSIDE/d/rel"; expect_deny "a relative symlink to a symlink"
hook "$WT/shared/a.txt"; expect_deny "a link in the worktree that points into main"
ln -s "$OUTSIDE" "$MAIN/outlink"
hook "$MAIN/outlink/x.txt"; expect_allow "a link in main that points outside"
rm -f "$MAIN/outlink" "$WT/shared"
t "a .. after a symlinked part climbs out of the link's target, as the OS walks it (1.17.0)"
# $WT/deep -> $MAIN/src: the OS reads $WT/deep/../README.md as $MAIN/README.md; folded first, it reads $WT/README.md.
ln -s "$MAIN/src" "$WT/deep"
hook "$WT/deep/../README.md"; expect_deny "a planted link, then .., lands in the main checkout"
hook "$WT/deep/../new/x.txt"; expect_deny "the same, for a file that does not exist yet"
ln -s ".." "$WT/src/up"                     # relative: $WT/src/up -> $WT, so up/../.. is the main checkout
hook "$WT/src/up/../../src/a.txt"; expect_deny "a relative link, then .., out of the worktree"
hook "$WT/src/../README.md"; expect_allow "a .. with no link before it stays in the worktree"
hook "$WT/src/./new/../b.txt"; expect_allow "a . and a .. through a directory that does not exist yet"
hook "$WT/src/up/README.md"; expect_allow "a link inside the worktree that stays in it"
# The other way round: physically in the worktree, but folded first it is the main checkout. Both readings
# must be allowed, so it is refused.
ln -s "$WT/src" "$MAIN/wlink"
hook "$MAIN/wlink/../README.md"; expect_deny "either reading in the main checkout is refused"
rm -f "$WT/deep" "$WT/src/up" "$MAIN/wlink"

t "another session's claim does not affect this session"
mk K3; as_b ps_ claim K3 build >/dev/null || nok "setup: claim K3"; rec_set K3 tree "$WT2"
hook "$MAIN/src/a.txt"; expect_deny "A is still guarded by its own claim, naming its own tree"
as_a ps_ release K1 >/dev/null
hook "$MAIN/src/a.txt"; expect_allow "A, no claim of its own while B builds"
hook "$MAIN/src/a.txt" ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B"
expect_deny "B is guarded by its claim" "$WT2"
hook_raw "$(input "$WT2/x.txt" Write "$SID_B")" ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B"
expect_allow "B writes in its tree"
rec_set K3 pid "$DEAD"
hook "$MAIN/src/a.txt" ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B"
expect_allow "a dead build claim guards nothing"
rm -rf plans/K3

t "no live build claim, or a claim that is not a plan worktree, allows"
as_a ps_ claim K1 plan >/dev/null; rec_set K1 tree "$WT"
hook "$MAIN/src/a.txt"; expect_allow "a planning claim"
as_a ps_ claim K1 build >/dev/null; rec_set K1 tree "$WT"
hook "$MAIN/src/a.txt"; expect_deny "build again: guarded"
rec_set K1 tree "$MAIN"
hook "$MAIN/src/a.txt"; expect_allow "legacy mode (tree = the main checkout)"
rec_del K1 tree
hook "$MAIN/src/a.txt"; expect_allow "no tree recorded yet"
rec_set K1 tree "$OUTSIDE"
hook "$MAIN/src/a.txt"; expect_allow "a tree outside .worktrees"
rec_set K1 tree "$WT"
mk K4; as_a ps_ claim K4 build >/dev/null; rec_set K4 tree "$MAIN"
hook "$MAIN/src/a.txt"; expect_allow "one of this session's builds is legacy"
rec_del K4 tree
hook "$MAIN/src/a.txt"; expect_deny "a second build with no tree recorded yet does not lift the first one's guard"
rec_set K4 tree "$OUTSIDE"
hook "$MAIN/src/a.txt"; expect_deny "nor does a second build whose tree is outside .worktrees"
rec_set K4 tree "$WT2"
hook "$WT2/a.txt"; expect_allow "two plan-worktree builds: either tree"
hook "$MAIN/src/a.txt"; expect_deny "two plan-worktree builds: main is refused, naming the first"
as_a ps_ release K4 >/dev/null
rec_set K1 tree "$MAIN/.worktrees/REMOVED"
hook "$MAIN/src/a.txt"
assert_eq "$CODE" "2" "a removed worktree's recorded path still guards: exit"
assert_eq "$ERR" "asdlc edit guard: this session's build claim on K1 names the worktree $MAIN/.worktrees/REMOVED, which no longer exists; if that build is over, run plan-state.sh release K1, then write again" \
  "a removed worktree: the message says how to end the claim"
hook "$MAIN/.worktrees/REMOVED/x.txt"; expect_allow "a write into the removed worktree's path"
rec_set K1 tree "$WT"

t "fail open: a malformed input, or a claim that cannot be read, allows with one warning"
for bad in "not json" "" "[1,2]" '{"session_id": '; do
  hook_raw "$bad"
  assert_eq "$CODE" "0" "input [$bad]: exit"
  assert_contains "$ERR" "asdlc edit guard: could not read the hook input" "input [$bad]: warning"
  assert_contains "$ERR" "the edit is allowed" "input [$bad]: says allowed"
  assert_eq "$(printf '%s\n' "$ERR" | grep -c .)" "1" "input [$bad]: one line"
done
hook_raw '{"session_id":"x","tool_name":"Write","tool_input":{}}'; expect_allow "no path in the input"
# plans as a symbolic link makes claim_each die 2: an internal error, never a deny.
mv plans "$OUTSIDE/realplans"; ln -s "$OUTSIDE/realplans" plans
hook "$MAIN/src/a.txt"
assert_eq "$CODE" "0" "symlinked plans: exit (a die 2 is not a deny)"
assert_contains "$ERR" "could not read the build claims" "symlinked plans: warning"
rm plans; mv "$OUTSIDE/realplans" plans
hook "$MAIN/src/a.txt"; expect_deny "restored"
# An error the hook does not handle itself (here its libraries are missing, so set -e stops it):
# the EXIT trap turns it into exit 0 and one warning.
mkdir -p "$OUTSIDE/lonely/hooks"; cp "$HOOK" "$OUTSIDE/lonely/hooks/edit-guard.sh"
run env CLAUDE_PROJECT_DIR="$MAIN" "$BASH" -c 'printf "%s" "$1" | "$0" "$2"' "$BASH" "$(input "$MAIN/src/a.txt")" "$OUTSIDE/lonely/hooks/edit-guard.sh"
assert_eq "$CODE" "0" "unhandled error: exit"
assert_contains "$ERR" "asdlc edit guard: internal error" "unhandled error: warning"
assert_contains "$ERR" "the edit is allowed" "unhandled error: says allowed"

t "the guard is registered for the edit tools and is fast on the off path"
HJ="$ROOT/plugins/asdlc/hooks/hooks.json"
M="$(jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | contains("edit-guard.sh")) | .matcher' "$HJ")"
assert_eq "$M" "Edit|Write|MultiEdit|NotebookEdit" "matcher"
conf_set EDIT_GUARD off
# The off path never reads the claims: a claim lookup would die on this symlinked plans (and warn).
mv plans "$OUTSIDE/realplans"; ln -s "$OUTSIDE/realplans" plans
hook "$MAIN/src/a.txt"; expect_allow "off exits before the claim lookup"
rm plans; mv "$OUTSIDE/realplans" plans

finish
