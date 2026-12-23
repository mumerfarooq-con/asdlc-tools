---
description: Approve, re-plan, validate or skip a plan file (human-only; approval is never done by the model on its own)
argument-hint: approve|replan|validate|skip <ID>
disable-model-invocation: true
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh replan:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh diff-approved:*)
---

# /asdlc:plan

Arguments: $ARGUMENTS

The first word is the action (`approve`, `replan`, `validate` or `skip`), the second is the plan id `<ID>`
(a ticket key or PRD basename; the plan is `./plans/<ID>.plan.md`). If either is missing or the
action is anything else, say so and STOP. Run from the repo root. You never edit the plan file
yourself, whatever the action.

## stubs
A ticket that waits on the ticket (needs info) or on another ticket (blocked) has a stub file instead of a plan.
`approve` and `validate` first run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check <ID>`. If it prints
`NEEDS_INFO` or `BLOCKED`, say this and STOP (do not run the other steps):
"this is a stub, not a plan: fix the ticket in Jira (or `/asdlc:plan skip <ID>` to park it); the next /asdlc:jira-run re-checks it"

## validate
Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate <ID>`. Relay `VALID` or `INVALID` and
every problem line it prints, word for word. Nothing else.

## approve
1. Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate <ID>` and show the result with every problem line.
2. `INVALID` → STOP. Tell me what to fix in the plan file (answer open questions, resolve critic
   blockers), then run this again. Do not fix it for me.
3. `VALID` → run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check <ID>`. If it prints `EDITED` (the plan
   was approved, then edited), show me what changed BEFORE anything else: run
   `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh diff-approved <ID>` and show its whole output to me, word
   for word, in a `diff` code block, never summarised or cut.
   - Exit 1 → that output is the diff from the text I approved to the text I would approve now.
   - Exit 0 → say "the approved text is unchanged (only the header changed)".
   - Exit 2 → relay its reason and say: there is no approved copy to compare with (the plan was approved
     before 1.17.0, or the copy is missing or does not match), so read the whole plan before confirming.
   For any other word, go straight to step 4. Run each command on its own; do not chain them.
4. Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-approve.sh <ID>`. This is not
   pre-approved on purpose: the harness asks me to confirm it, and only my confirmation approves
   (for an `EDITED` plan, the text shown in step 3). Report what it prints (the new hash). If it refuses,
   relay the reason. It refuses a plan whose ticket changed after approval (STALE): tell me to `replan` it instead.
   Never approve any other way: editing the `status:` line does not approve a plan (`check` keeps saying
   `PENDING`), and you never edit the plan file.

## replan
Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh replan <ID>`. It moves the plan to
`./plans/<ID>.plan.prev.md`. Relay its output, then say: the next `/asdlc:jira-run` or
`/asdlc:implement-prd <prd>` re-plans this one, reusing the answers kept in `.prev`.
It refuses a stub (relay the refusal: there is no plan to redo, the ticket needs fixing in Jira), while the plan is executing, and (exit 10) while another Claude Code session holds its claim;
relay that if so.

## skip
Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set <ID> status skip`. It parks the plan or stub: the ticket
leaves the work list and stays parked. It is not pre-approved: the harness asks me to confirm it. Relay its output, or its refusal (exit 10: another session holds the claim).
