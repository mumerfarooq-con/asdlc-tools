---
description: Orchestrate PRD implementation (plan → execute → review → test). By default plan a PRD and stop for file-based approval; execute an approved plan; build without approval only with --pipeline; or run a retrospective review of an already-completed PRD
argument-hint: <path-to-prd | path-to-plan> [--plan-only | --execute | --pipeline | --review-only] [--claimed]
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh stamp:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh progress:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh log:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh slice:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh reset-executing:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claim:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh release:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claimed:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh holds-build:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh write:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh clear:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh show:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/impact-scan.sh:*), Bash(git status:*), Read
---

You are orchestrating work for: $ARGUMENTS

Parse the arguments and pick a mode. The mode flags are `--plan-only`, `--execute`, `--pipeline` and `--review-only`;
if more than one is present, say so and STOP.
- `--review-only` → **Retrospective mode** (arg is a PRD).
- `--execute`     → **Execute mode** (arg is a PLAN file).
- `--pipeline`    → **Pipeline mode** (arg is a PRD, or a PLAN file to resume a run).
- `--plan-only`   → **Plan-only mode** (arg is a PRD).
- no mode flag    → **Execute mode** if the arg ends in `.plan.md`, otherwise **Plan-only mode** (arg is a PRD).
  Without a flag nothing is built from a plan nobody approved: Execute's gate refuses one.

`--claimed` is not a mode flag. The caller (`/asdlc:jira-run`) passes it when this session already holds the plan's build
claim; see *Build claim* below.

You coordinate only — route all planning, coding, review, and testing through subagents to keep your context small.

## Plan-only mode (the default, or --plan-only) — produce a plan and STOP
Read `${CLAUDE_PLUGIN_ROOT}/docs/plan-only-flow.md` and follow it, with the PRD path from the arguments. Nothing is implemented in
this mode, and approval is never yours. Never go on to build: if the user wants to build without approval, they re-run
the command with `--pipeline` themselves.

## Execute mode (--execute, or a plan file with no flag) — run an approved plan
1. **Gate:** run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check <plan>` and
   `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate <plan>`.
   - `check` prints `RUNNABLE` AND `validate` prints `VALID` → go to step 2.
   - Anything else → report it and STOP. `check` can print `PENDING` `EDITED` `STALE` `NEEDS_INFO`
     `BLOCKED` `EXECUTING` `WAITING` `DONE` `FAILED` `SKIP` `MISSING`. `PENDING` means nobody approved the plan yet:
     say "approve it with `/asdlc:plan approve <ID>`, then run this again". `WAITING` means an earlier slice's PR is still open: after it
     merges, `run-state.sh next-slice <plan>` (or `/asdlc:jira-run`) moves the plan to its next slice. On `INVALID`, relay the problems and say
     the plan was written before 1.3.0 or is incomplete, and must be re-planned (`/asdlc:plan replan <ID>`,
     then `/asdlc:implement-prd <prd>`). On `EXECUTING`, also run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claimed <plan>`:
     `live <label> <host>` or `other-host <label> <host>` means session `<label>` is building it now, so say so; otherwise
     a crashed run left it, and `plan-state.sh reset-executing <plan>` (or `/asdlc:jira-run --reset-executing`) puts it back to approved. Never implement a plan that is not RUNNABLE and VALID.
   - If `plan-state.sh get <plan> ticket_fingerprint` prints a value, warn the user, without stopping:
     "this plan records a ticket fingerprint and no stale check ran; use `/asdlc:jira-run` to check
     the ticket first." Then continue.
   - Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh slice <plan>`. It prints `SLICE <k>/<n> tasks <list|all>`: the slice
     to run now (`all` = the plan has no `## PR slices` section, so every task). Keep `<k>`, `<n>` and the task list.
     A non-zero exit → report it and STOP.
   - Take the *Build claim* below.
   - Write the *Test env file* below.
   - Run the *Test baseline* below. `BASELINE ENVIRONMENT` → STOP there: the plan is still approved.
2. **Start:** run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set <plan> status executing`.
   This command owns that transition, so the caller never sets it first. If it refuses, report why and STOP.
3. **Execute → Review → Test loop** — run the *Build loop* below against this plan, with
   three rules of Execute mode:
   - Run only the tasks of the current slice (the list from step 1). Tasks of a later slice are never started
     in this run, even when they look independent: each slice is its own branch and PR, merged first.
   - Resuming after a crashed run: run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh progress <plan>`; it prints the
     latest entry per task as `Task <n>: <ROLE> <VERDICT>`. A task whose line says `TEST PASS` is
     finished — skip it. Restart every other task from the executor; it finds that run's partial
     work in place.
   - The log only ever describes the plan's recorded branch: a re-stamp clears it, and
     `run-state.sh start-branch` refuses to cut a fresh branch for a plan whose log has entries.
4. **Wrap up** — the *Wrap-up* below, for this slice's tasks. Leave the status `executing`, as before,
   and say "slice <k> of <n>" in the summary. The caller opens this slice's PR and only then sets the status:
   `waiting` when a later slice exists (`plan-state.sh set <plan> status waiting`), `done` after the last slice.
   Never set `waiting` here: a crash before the PR exists must stay a resumable `executing` plan.

## Pipeline mode (--pipeline only) — plan and build without approval
Only the user's own `--pipeline` runs this mode; never choose it yourself. The plan is stamped and logged like an
approved one, but nobody approved it: its status stays `pending`, and nothing in this mode sets it.
1. **Plan:**
   - The arg is a PRD: read `${CLAUDE_PLUGIN_ROOT}/docs/plan-only-flow.md` and follow every step before its *Approval stop*
     with the PRD path (it stops when the plan already exists). Skip the *Approval stop*: do not stop for approval. Where an earlier step says STOP, stop here too.
     The plan is `./plans/<ID>.plan.md`, stamped `pending`.
   - The arg ends in `.plan.md` (resuming a run): skip planning. Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check <plan>`.
     `PENDING` → go on. `RUNNABLE` → say "this plan is approved: run it with `--execute`" and STOP. `MISSING` → the plan has
     no header block (written by the pipeline before 1.11.0, or no such file): say to re-plan it and STOP. Anything else → report it and STOP.
2. **Gate:** run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate <plan>`. `INVALID` → relay every problem line, then say:
   "answer the open questions in the plan file (and resolve any critic blocker), then either approve it with `/asdlc:plan approve <ID>`
   and run it with `--execute`, or build it unapproved with `/asdlc:implement-prd ./plans/<ID>.plan.md --pipeline`". STOP.
   `VALID` → run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh progress <plan>`: a task whose line says `TEST PASS` is finished —
   skip it (a fresh plan has no lines). Restart every other task from the executor. Take the *Build claim* below.
   Write the *Test env file* below. Then run the *Test baseline* below.
3. **Execute → Review → Test loop** — run the *Build loop* below on every task above the plan's progress line, in dependency order.
   A `## PR slices` section is ignored here: every slice is built on the current branch.
4. **Wrap up** — the *Wrap-up* below, for all tasks. Say "built with `--pipeline`: nobody approved this plan". If
   `plan-state.sh slice <plan>` prints `SLICE <k>/<n>` with `<n>` above 1, also say "the plan lists <n> PR slices; all were built on this branch".
   Leave the status `pending`.

## Build claim (Execute and Pipeline modes)
A build holds this session's claim on the plan (`plans/<ID>/.run.lock`), so no other Claude Code session builds, resets or
writes the plan meanwhile. Take it after the gate and before the *Test baseline*:
- With `--claimed`: the caller (`/asdlc:jira-run`) already holds the build claim in this session. Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claimed <plan>`: it must print `mine`; anything else → report it and STOP. Never run `claim` or `release` in this run: the caller holds the claim through its commit, PR and review, and releases it.
- Without `--claimed`: run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claim <plan> build`.
  - Exit 0 → the claim is this session's. If it prints "took over a dead claim from <label>" or "resumed claim", say so.
  - Exit 10 → another session holds the plan: report the holder it names and STOP. Nothing is logged.
  - Exit 2 → report what it says and STOP.
- One build per checkout, until plan worktrees (asdlc 1.15.0): run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh holds-build`.
  It prints one line `<ID> mine|live|other-host <label> <host>` per build claim. A line for another plan whose second word
  is not `mine` → say "another session is building <ID> in this checkout; parallel builds need 1.15.0" and STOP. A non-zero
  exit → report it and STOP.
- Release: without `--claimed`, once the claim is taken, run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh release <plan>` before every
  STOP of this run (the one-build refusal above, every *Test baseline* stop, a refused `set`, an environment `TEST FAIL`, a
  refused `log`) and at the end of the *Wrap-up*. A BLOCKED task or an escalation keeps the claim while you wait for the
  user; release it if the run ends there. With `--claimed`, never release. Once this run has written the *Test env file*,
  every one of these releases runs `${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh clear` just before it.

## Test env file (Execute and Pipeline modes)
A build's tests get their own test database name and port from `<tree>/.asdlc/test.env` (`<tree>` is the repository root):
`KEY=value` lines (`ASDLC_RUN_KEY`, `ASDLC_TEST_DB_SUFFIX`, `ASDLC_TEST_PORT`, then the project's `TEST_ENV` lines) that the
project's own test settings read. Write it after the *Build claim* and before the *Test baseline*:
- The caller holds the claim (`--claimed`): the caller wrote the file and clears it, so never run `test-env.sh write` or
  `clear` in this run. Run `${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh show` and keep its `ASDLC_RUN_KEY` and
  `ASDLC_TEST_PORT`. Exit 1 (no file) → say "no test env file: the tests use the project's own settings" and go on.
- This run took the claim: run `${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh write <plan>`.
  - Exit 0 → it prints `path: <file>`, `key: <key>` and `port: <port>`; keep the key and port. A fourth line starting
    `warn:` → repeat it once, as it is, and go on.
  - Exit 10 or 2 → report what it says, release the build claim (no `clear`: this run wrote nothing) and STOP. Nothing is logged.
- Clear: every later release of the claim runs `${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh clear` first (see *Build claim*),
  so a test run after the build never reads a stale key. Exit 10 (the file names another session's build) or 2 → report
  what it says and release all the same.
- **Test env file:** if `<tree>/.asdlc/test.env` exists (`<tree>` is the repository root), the project's test settings read it. Never export or prefix variables for a command (no `NAME=value <cmd>`, `env NAME=value <cmd>` or `export`), and never edit or delete the file.

## Test baseline (Execute and Pipeline modes)
Every STOP in this section clears the test env file and releases the build claim first, unless `--claimed` (see *Build claim*).
Before the first task of a run, record how the test suite behaves before the build, so each task is compared with it:
- If `./plans/<ID>/test-baseline.md` exists, reuse it, always: never take the baseline again or overwrite it, whether or not
  `plan-state.sh progress <plan>` printed lines. Say "reusing the test baseline from <its commit line>". To take a new
  baseline, a person deletes the file.
- If there is no file, run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh progress <plan>` here if this run has not yet, then check the
  working tree with one command: `git status --porcelain --untracked-files=no -- . ':(exclude)plans' ':(exclude)prds'`. In Pipeline mode started from a PRD
  outside `prds/` but inside the repository, add `':(exclude)<that PRD path>'` too. Untracked files are ignored, as `run-state.sh start-branch` ignores them; the accepted limit is that files a crashed task only created are not detected, so delete the baseline file to retake it after cleaning up.
  If the command fails or is denied (for example, not a git repository), report what it printed and STOP; never treat it as a clean tree.
  - It prints nothing AND `plan-state.sh progress <plan>` printed no line → invoke `prd-tester` in baseline mode with the
    plan path and `<ID>`. It writes `./plans/<ID>/test-baseline.md` and returns `BASELINE OK` or `BASELINE ENVIRONMENT`.
    Never log its reply with `plan-state.sh log`.
  - Otherwise STOP before building anything; nothing is logged. Say why: "the working tree already has changes outside
    `plans/` and `prds/`, so a baseline taken now would count them as pre-existing. Commit them, stash them with `git stash push -- . ':(exclude)plans' ':(exclude)prds'`, or move them, then run this again".
    When progress printed a line, say instead: "this run already logged progress and its baseline file is gone, so a baseline
    taken now would count the earlier tasks' changes as pre-existing. Restore the baseline file, or re-approve the plan (a re-stamp
    empties its progress log) and run it again on a clean tree".
    In Pipeline mode, also name the resume command `--pipeline ./plans/<ID>.plan.md`, because running the PRD again stops at "plan already exists".
    This check runs before `set executing` in Execute mode, like the baseline, so the plan stays approved and nothing needs resetting.
- `BASELINE ENVIRONMENT` → report the missing tool and say: "install it, or, if this skip is expected on this machine, add
  `- Expected skip: <reason>` under `## Test environment` in root `CLAUDE.md`; then run this again". STOP: nothing was built.

## Build loop (Execute and Pipeline modes)
For each task in dependency order:
   a. Invoke `prd-executor` with the plan path and task name.
      - If BLOCKED, surface to the user and pause.
   b. Invoke `prd-reviewer` in task mode on the same task, passing the PRD as a contract source: in Pipeline mode the PRD argument, when the run started from a PRD.
      In Execute mode (`<ID>` is the plan file's name without `.plan.md`, as in `plans/<ID>.plan.md`), and in Pipeline mode resumed from a plan file: pass the candidate paths `plans/<ID>/context.md` and the PRD `prds/<ticket>.md` (`plan-state.sh get <plan> ticket`) as text; if the ticket field is empty, pass only `plans/<ID>/context.md`. Do not open them yourself, by any tool or command: they may be ticket text, which this session must not load. `prd-reviewer` reports a missing source as a scope line.
      In Pipeline mode, also tell `prd-reviewer`: "this plan is not approved (`--pipeline`), so it cannot approve a contract edit".
      - On `REVIEW: CHANGES_REQUESTED`, re-invoke `prd-executor` with the findings. Max 2 fix attempts, then escalate to the user.
   c. On `REVIEW: APPROVED`, invoke `prd-tester` on the task.
      - A `TEST FAIL` whose note starts with `environment:` (a missing tool or browser, or a denied command) is not the
        code's fault: do not re-invoke `prd-executor`. Log it, report the tool and the fix (install it or allow its command;
        for a test skip that is expected on this machine, add an `- Expected skip: <reason>` line under `## Test environment`
        in root `CLAUDE.md`, but never for the UI screenshot check, which is never skipped), and STOP the run. In Execute mode,
        first run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh reset-executing <plan>`, so the plan is approved again and
        a re-run after the fix resumes it, skipping the tasks that passed; if it refuses, report what it says. Then, without
        `--claimed`, clear the test env file and release the build claim.
      - On any other `TEST: FAIL`, re-invoke `prd-executor` with the failure report, then re-run the reviewer ONLY if the fix touched files beyond the original task scope; otherwise go straight back to the tester. Max 2 fix attempts, then escalate.
   d. On `TEST: PASS`, proceed to the next task.

   **Logging:** the plan is stamped in both modes, so the agents never write it. The tasks are only those above the plan's
   `<!-- asdlc:progress -->` line; the Progress section below it is the run's log, never a source of work. After each agent
   returns, you run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh log <plan> <n> <ROLE> <VERDICT> "<note>"` once, with the verdict it returned,
   where `<ROLE> <VERDICT>` is exactly one of `EXECUTOR DONE`, `EXECUTOR BLOCKED`, `REVIEW APPROVED`, `REVIEW CHANGES_REQUESTED`,
   `TEST PASS`, `TEST FAIL` (two arguments: the role, then the verdict), and `<note>` is the one-line note from its verdict line.
   Entries have exactly the form `- Task <n>: <ROLE> <VERDICT> — <note>`. A `REVIEW` note always starts with
   `code read only, no tests run;`: if `prd-reviewer`'s note does not, add that start yourself.
   If `log` exits 16 ("no header block") or refuses because the plan has no progress line, the plan is not stamped:
   report it and STOP, because a restarted run could not tell which tasks passed. Never run `plan-state.sh stamp` here. Any other refusal means a wrong argument,
   so fix it. Never edit the plan file yourself.

   Independent tasks (no shared files, no dependency edge) may execute in parallel; review and test steps still run per task.

## Wrap-up (Execute and Pipeline modes)
When the tasks of this run are DONE + APPROVED + PASS:
   - Run the full test suite once from the main session as a sanity check, with skip reasons shown, and compare its
     counts with `./plans/<ID>/test-baseline.md`: a test failing that passed at baseline, more skips that are not accepted
     skips (`Expected skip:` in root `CLAUDE.md`), or fewer tests run each break the run. **Test env file:** if `<tree>/.asdlc/test.env` exists (`<tree>` is the repository root), the project's test settings read it. Never export or prefix variables for a command (no `NAME=value <cmd>`, `env NAME=value <cmd>` or `export`), and never edit or delete the file.
   - Summarize: tasks completed, files changed, tests added, review findings deferred (MINORs), anything flagged, and
     `Test env: <key>, port <port>` when there was a test env file.
   - Say where the test signal came from, as one line: `Test signal: <passed>/<failed>/<skipped> now vs baseline
     <passed>/<failed>/<skipped>; pre-existing failures: <n>; accepted skips: <n>. Reviews were code-reading only; the tests
     were run by prd-tester and this wrap-up.`
   - If the tester saved screenshots (`./plans/<ID>/screens/`), list every path under "Look at these yourself": the
     tester's eye is a first pass, and a person judges the layout.
   - Suggest a commit message (do not commit unless asked), unless the wrap-up counts break the run: then say so plainly
     and suggest none.
   - End with: "Before merging, run `/asdlc:review-pr <branch> <base> --contract <PRD path>`", where `<PRD path>` is relative to the repo root: in Pipeline mode started from a PRD, the PRD path. In Execute mode, or Pipeline mode resumed from a plan file, you do not know which candidate exists, so suggest both, as `--contract plans/<ID>/context.md --contract prds/<ticket>.md` (`--contract` is repeatable; a missing source is only a scope line). If the plan's ticket field is empty, suggest only `--contract plans/<ID>/context.md`. `review-pr` refuses an absolute path, and any path with characters outside `A-Za-z0-9._/-`: if the path you were given is absolute, convert it to a repo-relative path; if it lies outside the repo or has other characters, leave `--contract` out and tell the user why.
   - Last, without `--claimed`: clear the test env file, `${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh clear`, then release the build claim, `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh release <plan>`. With `--claimed`, keep both: the caller clears the file and releases the claim after its PR and review.

## Retrospective mode (--review-only, already-completed PRD)

1. Invoke `prd-reviewer` in retrospective mode with the PRD path, which is also its contract source (pass the plan file path too if one exists in ./plans/).
2. Relay the report location (`./plans/<slug>.review.md`) and a severity summary (counts of BLOCKER/MAJOR/MINOR).
3. Do NOT auto-invoke the executor on findings — ask the user whether to:
   - plan the "Suggested follow-up tasks": `/asdlc:implement-prd ./plans/<slug>.review.md` plans them from the review file as `./plans/<slug>.review.plan.md` and stops for approval (with `--pipeline` it also builds them, but only if the user asks for that), or
   - stop here.

## Rules
- Plan-only mode, the default, never implements and never approves. Only the user's own `--pipeline` builds a plan nobody approved. Execute mode never runs a plan that is not RUNNABLE and VALID.
- Never implement code yourself in this session; all changes go through `prd-executor`.
- A build (Execute or Pipeline mode) runs only under this session's build claim, and releases it at every stop and at the end, unless `--claimed`; once its test env file is written, it clears the file just before each release. Never run `plan-state.sh force-release`: it is the user's alone.
- Run subagents in the foreground and wait for each result (parallel calls in one message are fine). Don't background them: a turn that ends while a subagent works drops the calling command's pre-approved tools, and later steps stall on permission prompts.
- Run each `${CLAUDE_PLUGIN_ROOT}/scripts/` command on its own, as one plain command with literal arguments: no `;`, `&&`, pipes, `echo $?` or shell variables. A pre-approval matches only that, and a session that cannot ask (headless) denies anything else, so the step never runs. Read the exit code from the tool result.
- Keep per-task commentary to 2–3 lines; plan and review files in ./plans/ are the source of truth for state.
- If context grows large mid-run, /compact and resume from `plan-state.sh progress <plan>`.
