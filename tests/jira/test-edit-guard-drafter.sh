#!/usr/bin/env bash
# The edit guard's drafter rule (hooks/edit-guard.sh, M6 S3): a write by the trap-drafter agent (the hook
# input's agent_type is "trap-drafter" or "<plugin>:trap-drafter") is allowed only at
# <MAIN>/plans/<KEY>/trap/draft.md of a gathered bug. Always on (no config needed), fails closed once the
# input names the drafter, and touches no other call. Synthetic hook input on stdin; no claims, no sleeps,
# no network. A fixture ticket key is PROJ-<n>.
. "$(dirname "$0")/helpers.sh"
HOOK="$ROOT/plugins/asdlc/hooks/edit-guard.sh"
. "$ROOT/plugins/asdlc/scripts/learn-lib.sh"   # asdlc_is_key64, the shared key rule
unset ASDLC_SESSION_COMM CLAUDE_PROJECT_DIR CLAUDE_CODE_SESSION_ID

sandbox; MAIN="$SB"
mkdir -p plans/PROJ-1/trap plans/PROJ-2/trap plans/PROJ-3 plans/_nokey/trap docs src
: > plans/PROJ-1/trap/record; : > plans/PROJ-2/trap/record; : > plans/PROJ-1/trap/inputs.md
: > docs/known-traps.md; : > docs/access-rules.md; : > "plans/PROJ-1.plan.md"; : > plans/PROJ-1/trap/draft.md
: > plans/PROJ-2/trap/draft.md
OUTSIDE="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$OUTSIDE")
mkdir -p "$OUTSIDE/trap"; : > "$OUTSIDE/trap/draft.md"; : > "$OUTSIDE/real.md"
# links: a trap dir that is a link, a draft.md that is a link, a plans/<KEY> that is a link
mkdir -p plans/PROJ-4 plans/PROJ-5/trap plans/PROJ-6/trap
: > plans/PROJ-4/record
ln -s "$OUTSIDE/trap" plans/PROJ-4/trap
: > plans/PROJ-5/trap/record; ln -s "$OUTSIDE/real.md" plans/PROJ-5/trap/draft.md
ln -s PROJ-1 plans/PROJ-7
: > plans/PROJ-6/trap/record
ln -s PROJ-2/trap plans/PROJ-3/trap   # PROJ-3/trap -> PROJ-2/trap: lands on another gathered draft
mkdir plans/PROJ-8; mkdir plans/PROJ-8/trap   # no record: not gathered
ln -s "$MAIN" "$OUTSIDE/proj-link"

input() {  # <path> <agent_type|-> [tool] [cwd]
  jq -nc --arg p "$1" --arg at "$2" --arg tn "${3:-Write}" --arg cwd "${4:-$MAIN}" '
    {session_id: "s1", cwd: $cwd, hook_event_name: "PreToolUse", tool_name: $tn, tool_use_id: "toolu_x"}
    + (if $at == "-" then {} else {agent_type: $at, agent_id: "ag1"} end)
    + {tool_input: (if $tn == "NotebookEdit" then {notebook_path: $p, new_source: "x"}
                    elif $tn == "Edit" then {file_path: $p, old_string: "a", new_string: "b"}
                    elif $tn == "MultiEdit" then {file_path: $p, edits: [{old_string: "a", new_string: "b"}]}
                    else {file_path: $p, content: "x"} end)}'
}
hook_raw() {  # <stdin text> [VAR=value...]
  local in="$1"; shift
  run env CLAUDE_PROJECT_DIR="$MAIN" "$@" "$BASH" -c 'printf "%s" "$1" | "$0"' "$HOOK" "$in"
}
DRAFT="$MAIN/plans/PROJ-1/trap/draft.md"
allow_() { assert_eq "$CODE" "0" "$1: exit"; assert_eq "$ERR" "" "$1: stderr"; assert_eq "$OUT" "" "$1: stdout"; }
deny_() {  # <what> <path as shown>
  assert_eq "$CODE" "2" "$1: exit"
  assert_eq "$ERR" "asdlc edit guard: the trap drafter may write only plans/<KEY>/trap/draft.md; refused $2" "$1: reason"
}
dr() { hook_raw "$(input "$@")"; }   # <path> <agent_type> [tool] [cwd]

t "allowed: the draft of a gathered bug, with and without a config, with a build claim"
dr "$DRAFT" trap-drafter; allow_ "draft.md, existing file, agent trap-drafter"
dr "$DRAFT" asdlc:trap-drafter; allow_ "agent asdlc:trap-drafter"
rm -f plans/PROJ-1/trap/draft.md
dr "$DRAFT" asdlc:trap-drafter; allow_ "draft.md absent"
: > plans/PROJ-1/trap/draft.md
dr "plans/PROJ-1/trap/draft.md" asdlc:trap-drafter Write "$MAIN"; allow_ "relative path with cwd"
dr "trap/draft.md" asdlc:trap-drafter Write "$MAIN/plans/PROJ-1"; allow_ "relative path from a deeper cwd"
dr "$DRAFT" asdlc:trap-drafter Edit; allow_ "Edit of the draft"
dr "$MAIN/plans/PROJ-2/trap/draft.md" asdlc:trap-drafter; allow_ "another gathered key's draft (trap-write's hash binding covers it)"
printf 'EDIT_GUARD=on\n' > .asdlc/jira.conf
mkdir -p plans/PROJ-9/.run.lock; printf 'state: x\npurpose: build\ntree: %s\n' "$MAIN/.worktrees/PROJ-9" > plans/PROJ-9/.run.lock/owner
dr "$DRAFT" asdlc:trap-drafter; allow_ "EDIT_GUARD=on and a build claim"
rm -rf plans/PROJ-9 .asdlc/jira.conf
dr "$DRAFT" asdlc:trap-drafter; allow_ "no config at all"
# the project dir and the path both through a symlinked parent
hook_raw "$(input "$OUTSIDE/proj-link/plans/PROJ-1/trap/draft.md" asdlc:trap-drafter)" CLAUDE_PROJECT_DIR="$OUTSIDE/proj-link"
allow_ "CLAUDE_PROJECT_DIR and the path through a symlinked parent"

t "refused: every other path"
dr "$MAIN/docs/known-traps.md" asdlc:trap-drafter; deny_ "known-traps file" "$MAIN/docs/known-traps.md"
dr "$MAIN/docs/access-rules.md" trap-drafter; deny_ "access-rules file" "$MAIN/docs/access-rules.md"
dr "$MAIN/plans/PROJ-1/trap/record" asdlc:trap-drafter; deny_ "the record" "$MAIN/plans/PROJ-1/trap/record"
dr "$MAIN/plans/PROJ-1/trap/inputs.md" asdlc:trap-drafter; deny_ "inputs.md" "$MAIN/plans/PROJ-1/trap/inputs.md"
dr "$MAIN/plans/PROJ-1.plan.md" asdlc:trap-drafter; deny_ "a plan file" "$MAIN/plans/PROJ-1.plan.md"
dr "$DRAFT"$'\n' asdlc:trap-drafter; deny_ "a trailing newline in file_path" "$DRAFT"
dr "$MAIN/plans/PROJ-1/trap/draft.md.bak" asdlc:trap-drafter; deny_ "draft.md.bak" "$MAIN/plans/PROJ-1/trap/draft.md.bak"
dr "$MAIN/plans/PROJ-1/draft.md" asdlc:trap-drafter; deny_ "draft.md one level up" "$MAIN/plans/PROJ-1/draft.md"
dr "$MAIN/src/a.txt" asdlc:trap-drafter; deny_ "code" "$MAIN/src/a.txt"
dr "$OUTSIDE/real.md" asdlc:trap-drafter; deny_ "outside the project" "$OUTSIDE/real.md"
dr "$MAIN/plans/x/trap/draft.md" asdlc:trap-drafter; deny_ "a key that is not a key (x)" "$MAIN/plans/x/trap/draft.md"
dr "$MAIN/plans/_nokey/trap/draft.md" asdlc:trap-drafter; deny_ "a key that is not a key (_nokey)" "$MAIN/plans/_nokey/trap/draft.md"
dr "$MAIN/plans/PROJ-8/trap/draft.md" asdlc:trap-drafter; deny_ "no record: not gathered" "$MAIN/plans/PROJ-8/trap/draft.md"
dr "$MAIN/plans/PROJ-1/trap/../trap/draft.md" asdlc:trap-drafter; allow_ "dot-dot through real dirs folds to the draft"
dr "$MAIN/plans/PROJ-4/trap/../trap/draft.md" asdlc:trap-drafter; deny_ "..'s after a symlinked trap dir" "$MAIN/plans/PROJ-4/trap/../trap/draft.md"
dr "$MAIN/plans/PROJ-4/trap/draft.md" asdlc:trap-drafter; deny_ "a symlinked trap dir" "$MAIN/plans/PROJ-4/trap/draft.md"
dr "$MAIN/plans/PROJ-5/trap/draft.md" asdlc:trap-drafter; deny_ "draft.md itself a symlink" "$MAIN/plans/PROJ-5/trap/draft.md"
dr "$MAIN/plans/PROJ-7/trap/draft.md" asdlc:trap-drafter; deny_ "plans/<KEY> a symlink" "$MAIN/plans/PROJ-7/trap/draft.md"
dr "$MAIN/plans/PROJ-3/trap/draft.md" asdlc:trap-drafter; deny_ "a trap dir linked to another gathered key" "$MAIN/plans/PROJ-3/trap/draft.md"
mkdir -p plans/PROJ-6/trap/draft.md
dr "$MAIN/plans/PROJ-6/trap/draft.md" asdlc:trap-drafter; deny_ "draft.md a directory" "$MAIN/plans/PROJ-6/trap/draft.md"
dr "$MAIN/docs/known-traps.md" asdlc:trap-drafter NotebookEdit; deny_ "NotebookEdit to a refused path" "$MAIN/docs/known-traps.md"
dr "$MAIN/docs/known-traps.md" asdlc:trap-drafter MultiEdit; deny_ "MultiEdit to a refused path" "$MAIN/docs/known-traps.md"
dr "$MAIN/docs/known-traps.md" asdlc:trap-drafter Edit; deny_ "Edit to a refused path" "$MAIN/docs/known-traps.md"
dr "$DRAFT" asdlc:trap-drafter NotebookEdit; allow_ "NotebookEdit of the draft path (notebook_path)"
dr "" asdlc:trap-drafter; deny_ "an empty path" ""
L65="PROJ_$(printf 'A%.0s' $(seq 1 60))-1"; mkdir -p "plans/$L65/trap"; : > "plans/$L65/trap/record"
dr "$MAIN/plans/$L65/trap/draft.md" asdlc:trap-drafter; deny_ "a key of 66 bytes" "$MAIN/plans/$L65/trap/draft.md"
dr "$MAIN/plans/proj-1/trap/draft.md" asdlc:trap-drafter; deny_ "a lower-case key" "$MAIN/plans/proj-1/trap/draft.md"
# the deny line: control bytes dropped, 200 bytes at most
long="$MAIN/docs/$(printf 'x%.0s' $(seq 1 300))"
dr "$long" asdlc:trap-drafter
pfx="asdlc edit guard: the trap drafter may write only plans/<KEY>/trap/draft.md; refused "
assert_eq "$CODE" "2" "a long path: exit"; assert_eq "${#ERR}" "$((${#pfx} + 200))" "a long path: cut to 200 bytes"
dr "$MAIN/docs/a"$'\x01'"b" asdlc:trap-drafter; deny_ "a control byte" "$MAIN/docs/ab"

t "other agents and the main session are unaffected"
for at in trap-drafter-x my-trap-drafter asdlc:other xtrap-drafter; do
  dr "$MAIN/docs/known-traps.md" "$at"; allow_ "agent $at, a docs file, no config"
done
dr "$MAIN/docs/known-traps.md" -; allow_ "the main session, a docs file"
# today's rule still applies to them: a build claim in a plan worktree refuses a main-checkout write
git add -A >/dev/null 2>&1; git commit -qm init >/dev/null 2>&1
mkdir -p .worktrees; git worktree add -q -b feat/k1 .worktrees/K1 >/dev/null 2>&1 || nok "setup: worktree"
printf 'EDIT_GUARD=on\n' > .asdlc/jira.conf
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="s1"
mkdir -p plans/K1; printf '# K1: plan\n\n## Changes\n### Task 1\n1. do it\n' > plans/K1.plan.md
"$BASH" "$SHARED/plan-state.sh" stamp plans/K1.plan.md >/dev/null 2>&1 || true
"$BASH" "$SHARED/plan-state.sh" claim plans/K1.plan.md build >/dev/null 2>&1 || nok "setup: claim K1"
printf 'tree: %s\n' "$MAIN/.worktrees/K1" >> "plans/K1/.run.lock/owner" 2>/dev/null || true
dr "$MAIN/src/a.txt" trap-drafter-x; assert_eq "$CODE" "2" "trap-drafter-x falls through to the build rule"
assert_contains "$ERR" "this build works in" "the build rule's reason"
dr "$MAIN/src/a.txt" -; assert_eq "$CODE" "2" "the main session falls through to the build rule"
dr "$MAIN/src/a.txt" asdlc:trap-drafter; deny_ "the drafter, src, with a build claim" "$MAIN/src/a.txt"
dr "$MAIN/.worktrees/K1/src/a.txt" -; allow_ "the main session in its worktree"
rm -f .asdlc/jira.conf

t "a mention of the drafter is not the drafter"
mention='{"cwd":"/x","tool_name":"Write","tool_input":{"file_path":"/x/docs/known-traps.md","content":"\"agent_type\": \"asdlc:trap-drafter\""}}'
hook_raw "$mention"; allow_ "a main-session edit whose content quotes agent_type (jq)"
SHIM="$TEST_TMP/shim"; mkdir -p "$SHIM"
for c in bash cat grep readlink tr head dirname sed mktemp; do p="$(command -v "$c")" && ln -s "$p" "$SHIM/$c"; done
assert_eq "$(env PATH="$SHIM" "$BASH" -c 'command -v jq || echo none')" "none" "the shim PATH has no jq"
hook_raw "$mention" PATH="$SHIM"; allow_ "the same, without jq"

t "fail closed"
hook_raw '{"agent_type": "asdlc:trap-drafter", "tool_input": {"file_path": "'"$MAIN"'/docs/known-traps.md"' ; assert_eq "$CODE" "2" "bad JSON that names the drafter: exit"
assert_eq "$ERR" "asdlc edit guard: could not check a trap drafter write (bad hook input); refused" "bad JSON: line"
hook_raw '{"agent_type":"trap-drafter",,}'; assert_eq "$CODE" "2" "bad JSON, bare trap-drafter: exit"
hook_raw '{"tool_input": {"file_path": "x"'" trap-drafter"; allow_ "bad JSON that only mentions trap-drafter (not the key)"
hook_raw "$(input "$DRAFT" asdlc:trap-drafter)" PATH="$SHIM"
assert_eq "$CODE" "2" "no jq, a drafter input: exit"
assert_eq "$ERR" "asdlc edit guard: could not check a trap drafter write (jq is not installed); refused" "no jq: line"
# an error that is not a decision (head missing: a failed command under set -e) fails closed too
SHIM2="$TEST_TMP/shim2"; mkdir -p "$SHIM2"
for c in bash cat grep readlink tr jq; do p="$(command -v "$c")" && ln -s "$p" "$SHIM2/$c"; done
assert_eq "$(env PATH="$SHIM2" "$BASH" -c 'command -v head || echo none')" "none" "the second shim PATH has no head"
hook_raw "$(input "$DRAFT" trap-drafter)" PATH="$SHIM2"
assert_eq "$CODE" "2" "an internal error in the drafter rule: exit"
assert_contains "$ERR" "could not check a trap drafter write (internal error, exit" "internal error: line"
hook_raw "$(input "$MAIN/src/a.txt" trap-drafter-x)" PATH="$SHIM2"; assert_eq "$CODE" "0" "the same error for another agent stays open"
hook_raw "$(input "$DRAFT" trap-drafter)" CLAUDE_PROJECT_DIR="$MAIN/nonexistent"
assert_eq "$CODE" "2" "a project dir that cannot be entered: exit"
assert_contains "$ERR" "could not check a trap drafter write (the project directory is not readable); refused" "unreadable project dir: line"
hook_raw '[{"agent_type":"trap-drafter"}]'; allow_ "valid JSON that is not an object falls through"
hook_raw ''; allow_ "empty input"

t "the rule fits the hook's own pins"
hs="$(cat "$HOOK")"
assert_contains "$hs" 'case "$IN" in *trap-drafter*) drafter_guard ;; esac' "the plain substring pre-filter"
assert_eq "$(grep -c 'drafter_guard()' "$HOOK")" "1" "one drafter function"
dg="$(sed -n '/^drafter_guard()/,/^}/p' "$HOOK")"
assert_eq "$(printf '%s\n' "$dg" | grep -c 'jq -j')" "1" "one jq call in the drafter rule"
assert_eq "$(printf '%s\n' "$dg" | grep -v '^[[:space:]]*#' | grep -cE 'lib\.sh|git |plan-lib|claim-lib')" "0" "no lib.sh, no git in the drafter rule"
# the key regex: the hook's copy and the shared one (asdlc_is_key64, learn-lib.sh) accept and refuse the same samples
for k in PROJ-1 A_B-12 proj-1 PROJ- -1 PROJ1 PROJ-1x "$(printf 'A%.0s' $(seq 1 62))-1" "$(printf 'A%.0s' $(seq 1 63))-1"; do
  mkdir -p "plans/$k/trap" 2>/dev/null && : > "plans/$k/trap/record"
  dr "$MAIN/plans/$k/trap/draft.md" asdlc:trap-drafter
  hook_says="$CODE"
  if asdlc_is_key64 "$k"; then want=0; else want=2; fi
  assert_eq "$hook_says" "$want" "key sample [$k]: the hook agrees with the key rule"
done
finish
