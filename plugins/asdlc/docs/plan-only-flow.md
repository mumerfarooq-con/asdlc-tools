# Plan-only flow

`/asdlc:implement-prd` (Plan-only mode, its default, and Pipeline mode up to the *Approval stop*) and
`/asdlc:jira-run` Phase B read this file and follow it.
The caller passes the PRD path (for a Jira ticket, `./plans/<KEY>/context.md`). Where a step says STOP,
the flow ends there and the caller carries on.
Run each `${CLAUDE_PLUGIN_ROOT}/scripts/` command on its own, as one plain command with literal arguments: no `;`, `&&`, pipes, `echo $?` or shell variables. A pre-approval matches only that, and a session that cannot ask (headless) denies anything else, so the step never runs. Read the exit code from the tool result.
Start every agent with `run_in_background: false`: Claude Code can run an agent in the background by default, the turn then ends while it works, and the command's pre-approved tools no longer apply, so later steps stall on permission prompts (or a headless run stops with its claims left behind). Agents that run in parallel are started together in one message, each with `run_in_background: false`, and the command waits for all of them in that same turn before it goes on. Never end a turn waiting for an agent. This covers every agent this flow starts: the planner (steps `terms`, `plan` and `revise`, and the second `plan` after a `RESCAN`) and `plan-critic`.

## Plan-only flow — produce a plan and STOP
Inputs: the PRD path (for a Jira ticket, `./plans/<KEY>/context.md`); optionally the `.prev` plan and
`./plans/<ID>/changes.md` of a re-plan, which step 1 finds.
Nothing is implemented in this flow. Approval is never yours and never interactive: the user answers
the open questions in the plan file, then approves with `/asdlc:plan approve <ID>`.
You write files only where a step says so. Never edit the plan except to insert the critic's rows
in step 5; every other change to it is the planner's.
1. Pick the plan id `<ID>`: for a PRD at `./plans/<KEY>/context.md` it is `<KEY>`; otherwise the
   ticket key in the PRD's title if it has one (e.g. `PROJ-142`), else the PRD file's basename. A
   review file `./plans/<slug>.review.md` (from `--review-only`) always uses its basename, `<slug>.review`,
   so its plan never takes the reviewed plan's id. The
   plan path is `./plans/<ID>.plan.md`. If that plan already exists, never write over it, whatever its
   state: run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check ./plans/<ID>.plan.md` and report the word it prints.
   If it is `PENDING`, the plan is waiting for approval: say "answer its open questions, then
   `/asdlc:plan approve <ID>` and `/asdlc:implement-prd ./plans/<ID>.plan.md`; or build it unapproved with
   `/asdlc:implement-prd ./plans/<ID>.plan.md --pipeline`". In every case also say "to re-plan it instead, run
   `/asdlc:plan replan <ID>` first", and STOP. If `./plans/<ID>.plan.prev.md` exists, this is a re-plan:
   pass that path to the planner as earlier context (its answered questions are reused). If
   `./plans/<ID>/changes.md` also exists (the ticket changed), pass it with the `.prev` path.
2. Invoke `prd-planner` (`run_in_background: false`) with step `terms`, the PRD path, `<ID>`, and the `.prev` path if there is one.
   It writes `./plans/<ID>/terms.txt` and no plan.
3. Run the impact scan from the repo root: `${CLAUDE_PLUGIN_ROOT}/scripts/impact-scan.sh <ID>`,
   adding `--reset` if this is a re-plan (a `.prev` exists). If it exits non-zero, report its
   message and STOP.
4. Invoke `prd-planner` (`run_in_background: false`) with step `plan`, the PRD path, `<ID>`, the template path
   `./plans/<ID>/plan-template.md` (step 3 copied it there; subagents may not be allowed to read the
   plugin dir), and the exact output path `./plans/<ID>.plan.md`
   (plus the `.prev` path, and `changes.md` if there is one, on a re-plan).
   - If it replies `RESCAN`, run `${CLAUDE_PLUGIN_ROOT}/scripts/impact-scan.sh <ID>` again (pass 2,
     no `--reset`); if it exits non-zero, report its message and STOP. Otherwise invoke step `plan` once more. A second `RESCAN` is not allowed: report it and STOP.
5. Invoke `plan-critic` (`run_in_background: false`) with only these paths: the plan, the PRD (`context.md` for a Jira ticket),
   `./plans/<ID>/impact.md`, the access-rules and known-traps paths from impact.md's header, and
   `./plans/<ID>/changes.md` on a re-plan that has one. Pass nothing else, and never the
   planner's notes. Insert its rows, unchanged, into the plan's "Critic notes" table with Edit
   (replace the placeholder row if the table has one). Do not touch any other line. Neither caller
   pre-approves Edit, so this insert prompts for confirmation on purpose: a human sees what goes into the plan.
6. Invoke `prd-planner` (`run_in_background: false`) with step `revise` and the plan path. It fixes the plan for each critic row
   and fills each row's Planner response.
7. Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate <ID>` and show the result. INVALID is
   expected while open questions remain; it is not an error here.
8. Stamp it: `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh stamp ./plans/<ID>.plan.md <ID>`
   (writes the header block, `status: pending` plus a stamp hash of the plan, and adds an empty Progress
   section after a `<!-- asdlc:progress -->` line. Hashes cover only what's above that line, so
   what a run logs there never voids the approval. The stamp hash is not an approval: only
   `/asdlc:plan approve` writes the approval hash, and editing the `status:` line approves nothing. Stamp adds that line itself and refuses a plan
   that already contains one, so the plan must not have it). Exit 10 → another Claude Code session holds this plan's
   claim (it names the holder): report it and STOP; nothing was stamped.
9. **Approval stop:** tell the user the plan is written and awaiting their approval, and what to do:
   - read the plan;
   - answer each open question in the file: `- [x] <question> -> Answer: <answer>`;
   - for any critic blocker the planner disagreed with, add `human accepted: <reason>` to its
     Planner response, or fix the plan;
   - then run `/asdlc:plan approve <ID>`, and run the approved plan with
     `/asdlc:implement-prd ./plans/<ID>.plan.md --execute` (a calling command that runs approved plans
     itself, such as `/asdlc:jira-run`, does so on its next run).
   STOP.
