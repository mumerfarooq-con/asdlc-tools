---
description: Execute approved Jira plans, then plan new tickets (batched, file-based approval)
argument-hint: "[PROJECT] | --key K (since 1.13.0: builds and plans only K) | --sprint active|<id>|\"Name\" | --status \"A,B\" | --plan-only | --execute-only | --reset-executing"
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-mine.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh run:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh sections:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh pending:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh moved:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh stamp:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh stub-kind:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh report-id:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh diff-approved:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh progress:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh log:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh slice:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh reset-executing:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claim:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh release:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claimed:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh write:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh clear:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh show:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/impact-scan.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/must-still-work.sh init:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/must-still-work.sh check:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/must-still-work.sh files:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh lock:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh unlock:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh reset-executing:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh start-branch:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh tree-path:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh tree-status:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh main-status:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh stage:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh next-slice:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-mode.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-queue.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-brief.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-traps.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/pr-description.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-record.sh last:*), Bash(git status:*), Bash(git worktree list --porcelain), Bash(ls:*), Skill(asdlc:implement-prd), Skill(asdlc:review-pr), Read, mcp__claude_ai_Atlassian__getJiraIssue, mcp__claude_ai_Atlassian__searchJiraIssuesUsingJql, mcp__claude_ai_Atlassian__getTransitionsForJiraIssue, mcp__claude_ai_Atlassian__transitionJiraIssue
---

# /asdlc:jira-run

One run does two phases: first it EXECUTES plans I've already approved, then it PLANS new tickets
and leaves them for me to approve. Approval is never something you do — it only ever comes from me
running `/asdlc:plan approve <KEY>` on a plan file.

Atlassian MCP rule, for every step below: call an Atlassian MCP tool ONLY with the args a script
printed (or that the capture hook's receipt tells you to use), unchanged, and never read its raw
output. While a request is open, the plugin's hook stores the response and shows you a receipt
(counts, no ticket text); the scripts read what was stored. The only Atlassian write you may make is the
one a script printed (`transitionJiraIssue`, or one of the two comments of "Jira over MCP" with my confirmation);
never call `editJiraIssue`, `createJiraIssue` or a worklog tool here.
(The capture protocol is written once, in `jira/README.md` under "Capture protocol".)

Scripts live in `${CLAUDE_PLUGIN_ROOT}/jira/scripts/`. Always call them by that full path, as written
below; run them from the repo root. They read the project's `.asdlc/jira.conf` and the token env vars.

## 0. Config, lock, args
- **Every agent runs in the foreground.** Start every agent with `run_in_background: false` and wait for it in the same turn; never end a turn on an agent (why: `${CLAUDE_PLUGIN_ROOT}/docs/foreground-agents.md`). This covers the planner and critic that `plan-only-flow.md` starts, `implement-prd`'s executor, reviewer and tester, the review agents and `review-brief`.
- Run each `${CLAUDE_PLUGIN_ROOT}/scripts/` command on its own, as one plain command with literal arguments: no `;`, `&&`, pipes, `echo $?` or shell variables. A pre-approval matches only that, and a session that cannot ask (headless) denies anything else, so the step never runs. Read the exit code from the tool result.
- Read the config: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh`. If it fails, relay its message exactly
  (it says when this is a git worktree and where the config is), then STOP. Suggest `/asdlc:jira-setup`
  only when the message doesn't mention a worktree. Note `TARGET_BRANCH` — every `<TARGET_BRANCH>` below is that value.
- Resolve the transport: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh transport` (no network)
  prints `transport=<auto, mcp or rest> mcp_server=<name> rest_ready=yes|no(<reason>)`. Keep `<TRANSPORT>`
  (`mcp` or `rest`) for the run. `mcp_available` means `mcp__<mcp_server>__getJiraIssue` is among
  your tools (if the tool list is deferred, load it with ToolSearch first). Exit 2 → relay and STOP.
  - `rest` → `<TRANSPORT>` is `rest`.
  - `mcp` → `<TRANSPORT>` is `mcp`. If MCP is not available, STOP and say "connect the Atlassian MCP (/mcp)".
  - `auto` → `mcp` if MCP is available, else `rest` if `rest_ready=yes`, else STOP and say
    "connect the Atlassian MCP (/mcp), or set JIRA_EMAIL and JIRA_TOKEN".
  - The tool pre-approvals below name the default server (`claude_ai_Atlassian`); for another
    `mcp_server` I will be asked to approve the calls.
- Register the run: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh lock`. It prints this session's run id, a label like
  `1a2b3c4d@host`: keep it as `<RUN_ID>`. It does not exclude other runs: several sessions may run `/asdlc:jira-run` in this
  checkout at once, and each plan is claimed by one session (see *Claim the plan*).
  - If it warns "plans/.runs/ is not git-ignored", pass the warning on once, in this run's first report, and go on.
  - `run-state.sh lock` exit 2 (a git worktree, or another refusal) → relay it and STOP.
  - `run-state.sh lock` exit 17 means an older asdlc run (1.12.x or earlier) holds the repo lock. Show me the holder it names
    (who, since when) and STOP. I finish that run first; if it crashed, I clear it myself, or I tell you to run
    `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh force-unlock` — never run that on your own.
  - `run-state.sh lock` exit 10 means this session's id is registered to another live process (the session was resumed
    twice). Relay it and STOP.
  - Always end the run with `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh unlock <RUN_ID>`, including on error. It removes
    this session's registration and releases this session's other plan claims, never another session's. It keeps a claim on a
    plan that is still `executing`, so another session's `reset-executing` stays off that build (see *Report*).
- Read the phase flags from the arguments: `--plan-only` (Phase B only), `--execute-only`
  (Phase A only), `--reset-executing` (before Phase A, run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh reset-executing`: every plan a
  crashed run left `executing` goes back to `approved`, if its approved part is unchanged — what
  the run logged under the plan's Progress section doesn't count — and a crashed run's dead claim on it is released. Relay what it
  prints; a plan it refuses needs a re-stamp and my re-approval. A `skipped <ID>` line is a plan another session holds live, so it
  may be building it: it was not reset, and that is not a refusal; report it as "<ID>: claimed by another session").
  Everything else is a *selection* to hand to jira-mine in Phase B. `--key K` is also read by Phase A: with it, Phase A builds
  only K's plan (a change in 1.13.0).

## Phase A — execute approved plans   (skip if --plan-only)
Phase A has seven parts, in this order: *Review queue*, *Which plans run*, *Claim the plan*, *Stale check*, *Run a plan*,
*After APPROVE: brief, then AI summary* and *Release the plan*. Each part says where to go next.
Other sessions may run `/asdlc:jira-run` in this checkout at the same time. A plan is built only by the session that holds its
claim (`plans/<ID>/.run.lock`), and a plan another session claims is skipped. Since asdlc 1.15.0, each plan builds in its own
git worktree, `<WT>` (see *Run a plan*), so several sessions can build different plans at once. The main checkout is never switched.
With `--key K`, Phase A builds only K's plan, if it is runnable. This is a change in 1.13.0: before, `--key` only chose what
Phase B plans, and Phase A ran every approved plan.

### Review queue
First the review queue, before any claim or `start-branch`: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-queue.sh` (read-only; keep
its output for the Report). It prints `QUEUE <n>/<max>`, one `PR <id> <KEY> ...` line per PR still waiting for my human
review, and one `BUILDING <ID> <mine|live|other-host> <label>` line per plan a session is building (a build claim, no PR yet).
`<n>` is the waiting PRs plus the builds (`REVIEW_QUEUE_MAX`, default 3, 0 = no cap).
- `review-queue.sh` exit 18 (the waiting PRs plus other sessions' builds are at or over the cap) → execute NOTHING this run: the
  plans stay approved. Report "Review queue full (<n>/<max>): review these first — /asdlc:review-tour <PR>", one line per waiting
  PR, then go to Phase B.
- `review-queue.sh` exit 2 → relay the message and skip Phase A: it fails closed (a bad `REVIEW_QUEUE_MAX` is mine to fix, and
  build claims it could not list are never guessed). Phase B still runs.
- `review-queue.sh` exit 0 → carry on. It runs again for each plan, once this session holds the plan's claim (*Claim the plan*).

### Which plans run
List plan files: `ls ./plans/*.plan.md`. With `--key K`, take only `./plans/<K>.plan.md` (for each key it names); if there is
no such file, report "<K>: no plan to build". For each plan, run
`${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh check <plan>` and act on the word it prints:
- `RUNNABLE` → go to *Claim the plan*.
- `WAITING` → the plan is split into PR slices and an earlier slice's PR is open. Read `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get <plan> pr`:
  empty → skip; report "<KEY>: slice <k> is done but has no PR recorded — open it, or re-stamp" (never open one yourself here).
  Otherwise go to *Claim the plan*: it moves the plan to its next slice once the claim is this session's.
- `EDITED` → skip; report "<KEY>: plan edited since approval — read the change (`plan-state.sh diff-approved <KEY>`; `/asdlc:plan approve <KEY>` shows it before you confirm), then re-approve".
- `STALE` → skip; report "<KEY>: ticket changed since approval — re-plan". Phase B re-plans it (in this run, or in the next planning run under `--execute-only`).
- `NEEDS_INFO` `BLOCKED` → skip. The second line `check` printed (on stderr) says which kind it is, so no other step is needed.
  `a stub, not a plan` → it is a stub the ticket check wrote; Phase B re-checks it each planning run. Report "<KEY>: needs info (stub; re-checked each planning run)" for
  `NEEDS_INFO` and "<KEY>: blocked by another ticket (stub; re-checked each planning run)" for `BLOCKED`, both under "waiting on
  the ticket". `set by hand, not a stub` → the status was set by hand: report "<KEY>: <word> (set by hand: re-plan it, or set skip)". An executor that
  stopped BLOCKED is never this: it is reported "failed (executor blocked)".
- `EXECUTING` → skip. Run `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claimed <plan>`: `live <label> <host>` or
  `other-host <label> <host>` → report "<KEY>: claimed by <label>" (another session is building it); anything else → report
  "<KEY>: executing, left by a crashed run — `--reset-executing` puts it back".
- `SKIP` → skip, and say nothing about it: not in the report, not even under "Skipped" (a parked ticket stays parked).
- `PENDING` `DONE` `FAILED` `MISSING` → skip (mention FAILED, stay quiet on the rest). One exception: a `PENDING` whose
  `check` stderr says the header says approved but the plan was never approved → report "<KEY>: status set to approved by hand,
  not approved — run `/asdlc:plan approve <KEY>`".

### Claim the plan
This session claims each plan before `next-slice`, the stale check or anything else is done for it:
1. `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claim <plan> build`.
   - Exit 0 → the plan is this session's. If it prints "took over a dead claim from <label>" or "resumed claim", report that
     line. From here on, every way out of this plan ends in *Release the plan*.
   - Exit 10 → another session holds it: skip; report "<KEY>: claimed by <label>", with the label it names. Nothing to release.
   - Exit 2 → skip; report what it says. Nothing to release.
2. The cap, now that this claim counts as a build: run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-queue.sh` again.
   - Exit 0 → go on.
   - Exit 18 → *Release the plan*. Report this plan and every plan not yet run as "<KEY>: not run — review queue full", and
     stop Phase A (go to Phase B).
   - Exit 2 → *Release the plan*. Relay the message and stop Phase A: it fails closed. Phase B still runs.
3. A plan that was `WAITING`: run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh next-slice <plan>` (read-only against Bitbucket; it moves the plan
   on only if Bitbucket says that PR is MERGED, and never otherwise):
   - `next-slice` exit 0 → the plan is on its next slice and `check` now prints `RUNNABLE`. Treat it as RUNNABLE from here: step 4,
     the *Stale check* below (it runs before EVERY slice), then *Run a plan* (`<k>` = its new slice).
   - `next-slice` exit 19 → report "<KEY>: slice <k> PR not merged yet" (with the reason it printed); *Release the plan*.
   - `next-slice` exit 11 → report "<KEY>: plan edited since approval — read the change (`plan-state.sh diff-approved <KEY>`; `/asdlc:plan approve <KEY>` shows it before you confirm), then re-approve"; *Release the plan*.
   - `next-slice` exit 10 → another session holds the plan's claim: report "<KEY>: claimed by <label>"; *Release the plan*.
   - Any other exit → report what it says; *Release the plan*.
4. `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh validate <plan>`. `VALID` → the *Stale check*. `INVALID` → report
   "<KEY>: plan doesn't validate — re-plan"; *Release the plan*.

### Stale check
For each plan that this session has claimed and that is RUNNABLE and VALID, before anything else is done for it:
- If the plan's source is `mcp` (`${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get <plan> fingerprint_source`),
  first do the "Check read" of "Jira over MCP" for `<KEY>`.
  A plan whose source is `rest` is checked over REST as always, whatever `<TRANSPORT>` is.
- Then run
`${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh check <plan>`. It prints one verdict line, never ticket
text. Never run a plan unless it is RUNNABLE, VALID and FRESH.
- `jira-context.sh check` `FRESH` (exit 0) → implement it: continue at *Run a plan*.
- `jira-context.sh check` `STALE <summary>` (exit 17) → the plan is now `stale` and its `.prev` and `changes.md` exist. Do not
  run it. Report "<KEY>: ticket changed since approval — <summary>", adding the `branch: <name>` line if
  the check printed one (work was already done on it). Queue the plan for Phase B (under `--execute-only`
  it stays `stale` on disk and the next planning run re-plans it). *Release the plan*.
- `jira-context.sh check` `UNCHECKED <reason>` (exit 21) → do not run it; report "<KEY>: not run — <reason>". The plan is
  untouched. *Release the plan*.
- `jira-context.sh check` exit 2 → do not run it; relay the message. A plan with no fingerprint (approved before 1.4.0, or not
  a Jira plan) is reported as "<KEY>: no ticket fingerprint — re-plan". *Release the plan*.

### Run a plan
To implement a plan that this session has claimed and that is RUNNABLE, VALID and FRESH (KEY = its `ticket` field, read with `plan-state.sh get <plan> ticket`):
0. Read the slice: `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh slice <plan>` prints `SLICE <k>/<n> tasks <list|all>`. Keep `<k>` and `<n>`.
   `<ID>` is the line `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh report-id <plan>` prints: it names the review report, `plans/pr-review-<ID>.md`.
   A plan with no slices section is `1/1`, exactly as before. One run does ONE slice per plan: one branch, one PR.
1. `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh start-branch <plan> "<summary>"` → prints the branch on line 1: keep it as `<BRANCH>`.
   Line 2 is `WORKTREE <path>`: keep `<path>` as `<WT>`, the plan's git worktree, where its code, git and tests run. The
   path may hold a space (the repository's own path): put `<WT>` in single quotes wherever you pass it (`--tree '<WT>'`) or
   run a command with it (`git -C '<WT>' …`). A line 3
   `LEGACY` means `<WT>` is this main checkout (a build started before 1.15.0 resumed in place; `# LEGACY(1.13/1.14):` removed in 2.0): say so; everything below
   still uses `<WT>`.
   - A plan with no branch yet gets a new `feature/<KEY>-<slug>` (`feature/<KEY>-<slug>-s<k>` for slice 2 and later) off a freshly
     fetched `origin/<TARGET_BRANCH>`, recorded in the plan, in a new worktree `.worktrees/<ID>`. A plan whose earlier run crashed
     resumes on the branch it recorded, in its worktree, with that run's work.
   - `start-branch` exit 12 (uncommitted changes in the plan's worktree, on another branch) → report it; *Release the plan*, next plan.
   - `start-branch` exit 20 (a worktree is in the way: `<WT>` exists but is not this plan's, or the branch is checked out in
     another worktree) → report what it says; *Release the plan*, next plan. Never remove, reset or switch a worktree yourself.
   - `start-branch` exit 13 (the branch exists but this plan didn't create it) or 14 (the plan's branch is gone)
     → report what it says; *Release the plan*, next plan. Never delete, reset or reuse a branch yourself.
   - `start-branch` exit 15 (progress logged on a gone or cleared branch) → report it; *Release the plan*, next plan. The plan needs
     a re-stamp and my re-approval; never clear its log or branch yourself.
   - `start-branch` exit 10 (another session claims this plan live) → report "<KEY>: claimed by <label>"; *Release the plan*, next plan.
   - `start-branch`, any other non-zero exit (2 refusal, 1 git failure) → report what it says; *Release the plan*, next plan.
   - `start-branch` exit 0 → write the build's test env file, `<WT>/.asdlc/test.env`:
     `${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh write <plan> --tree <WT>`, which also records the tree in the claim. It runs
     here, after *Claim the plan* and its cap check, once `next-slice` has fixed the slice, and before implement-prd's test
     baseline. It prints `path:`, `key:` and `port:` lines;
     report a fourth line starting `warn:` once, as it is. Exit 10 or 2 → report "<KEY>: test env not written — <what it
     says>"; *Release the plan*, next plan.
   - Then, unless `LEGACY`, record the main checkout's fingerprint for this plan's *Drift check* (implement-prd's *Build
     tree*): run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh main-status` and keep its whole output as `<MAIN_STATUS>`.
     A non-zero exit → report "<KEY>: drift check unavailable — <what it says>"; *Release the plan*, next plan.
2. Move the ticket to In Progress (under `mcp`, use the "Transition" of "Jira over MCP"):
   `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh <KEY> :in-progress`. A failed move (exit 1, or exit 3
   `NOT MOVED`) → report "<KEY>: not moved", with what it printed, and go on with step 3; never mark the plan `failed` for it.
3. Run `/asdlc:implement-prd <plan> --execute --claimed --tree <WT>` (Skill tool). `--tree <WT>` makes it build in the plan's
   worktree: its agents get its tree rule, and it runs its drift check after each executor, reviewer and tester. `--claimed` tells it
   that this session already holds the plan's build claim: it checks the claim is `mine` and never claims or releases it,
   and it neither writes nor clears the test env file (you do: step 1 and *Release the plan*). It re-runs the gate and itself sets the
   plan to `executing`; you don't set it. It runs only the current slice's tasks and leaves the plan `executing`
   (you set `waiting` or `done` in step 6, once the PR exists). On a resumed plan it skips the tasks its Progress
   section already shows as passed.
   - Gate failure (it reports a status other than RUNNABLE, or a claim that is not `mine`, and STOPs) → report it;
     *Release the plan*, next plan.
   - Drift stop (it says "drift: an agent changed the main checkout" and names the paths) → report "<KEY>: drift: <paths> —
     check and clean the main checkout, then run again"; *Release the plan*; stop Phase A (the main checkout is no longer
     what other builds started from) and go on to Phase B. It put the plan back to approved itself; never `failed`.
   - Test environment stop before it started (`BASELINE ENVIRONMENT`: a tool the tests need is missing) → report
     "<KEY>: test environment: <reason>"; *Release the plan*, next plan. The plan is still approved.
   - Test baseline stop before it started (the plan's worktree already has changes outside `plans/` and `prds/`, or progress exists with no
     baseline file) → report "<KEY>: test baseline: <reason>", *Release the plan*, next plan; never `failed`. The plan is still approved.
   - Test environment stop after it started (a `TEST FAIL` whose note starts with `environment:`) → report
     "<KEY>: test environment: <reason>"; *Release the plan*, next plan. It put the plan back to approved itself, so the next run resumes it;
     this is never BLOCKED, and never `failed`.
   - BLOCKED after it started (a task's, or the must-still-work fix mode's) → `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set <plan> status failed`
     (allowed because the status is `executing`), report; *Release the plan*, next plan.
   - Must still work escalated (its last `must-still-work.sh check` line starts `MSW FAIL`, after the tester's retry or two fix cycles) →
     report `<KEY>: must still work: <that line>`, keep the claim and wait for me, as for an escalated review. Never stage or commit.
     A line with an `examples` group escalates at once, with no tester retry: tell me "re-plan: add `Example:` lines under Tests to match the ticket,
     then re-approve".
   - Must still work could not start (it reports a `must-still-work.sh init` refusal, exit 10 or 2, and STOPs; it put the plan back to
     approved itself) → report "<KEY>: must still work: <what it says>"; *Release the plan*, next plan. The plan is approved again.
     Keep the tester's `Files:` list it reports, for step 4.
   On success, unless `LEGACY`, run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh main-status` and compare its output with
   `<MAIN_STATUS>`: a difference, or a failed or denied run, → report "<KEY>: drift: <the status lines that differ> — check and
   clean the main checkout", keep the claim and wait for me, as for an escalated review.
   On success, keep the claim through steps 4, 5 and 6 (commit, push, PR, review): the plan stays `executing` until step 6,
   and the claim is what keeps another session's `reset-executing` off it. If I decline a commit, push or PR, or a review
   escalates, keep the claim while you wait for me.
4. Commit, push, open PR (confirm each first). Every part checks first, so this step is safe to
   re-run after a crash at any point. Staging goes through `run-state.sh stage`; every other git command here runs in the
   plan's worktree as `git -C <WT> …`, never as plain `git` (that is the main checkout) and never as `cd <WT> && git`:
   - Read `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get <plan> pr`. If it is non-empty, the PR
     already exists (a resumed run that crashed past PR creation): never call `bb-open-pr.sh`
     again, take `<PR_ID>` from the recorded URL (its last path segment) and `<PR_URL>` from the
     plan, and apply only the commit and push checks below before continuing at step 5.
   - Stage only the files the executor reported creating or modifying, plus their tests, plus every path
     `${CLAUDE_PLUGIN_ROOT}/scripts/must-still-work.sh files <plan>` prints (the tests the must-still-work table names; one path per
     line, relative to `<WT>`) and the tester's `Files:` list from the must-still-work step, by their paths relative to `<WT>`:
     `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh stage <plan> -- <path> ...`. It stages in the plan's tree only (the
     main checkout in `LEGACY` mode), and refuses (exit 2, nothing staged) an absolute path, `..`, a leading `-`, a directory, a
     path that is not there, and anything under `plans/`, `prds/` or `.asdlc/`: report what it says and fix the list. Exit 23
     (the plan's must-still-work check is not `MSW PASS`; nothing staged) → report "<KEY>: not staged — <what it says>", keep the
     claim and wait for me; never stage by another route. Never
     stage everything (no `-A`, no `.`), and never stage `.env*`. Then commit only if `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh tree-status <plan>` shows something
     staged (a line whose first column is a letter): `git -C <WT> commit -m "<KEY> <summary>"`.
   - Push only if `git -C <WT> status -sb` shows the branch ahead of its upstream (or with none yet):
     `git -C <WT> push -u origin <BRANCH>`.
   - Only when no PR is recorded, first write the description:
     `${CLAUDE_PLUGIN_ROOT}/jira/scripts/pr-description.sh <plan> origin/<TARGET_BRANCH> <BRANCH>` (local, writes only
     `plans/<KEY>/pr-description.md`, prints counts). Exit 0 → open the PR with it:
     `${CLAUDE_PLUGIN_ROOT}/jira/scripts/bb-open-pr.sh --description-file plans/<KEY>/pr-description.md <BRANCH> "<KEY> <summary>"`.
     Any other exit → open it without the flag, `bb-open-pr.sh <BRANCH> "<KEY> <summary>"`, and report
     "<KEY>: PR opened without a description (<reason>)". In the confirm, show me the command and say the description
     file is there for me to read. Never Read `plans/<KEY>/pr-description.md` yourself.
     Capture `<PR_ID> <PR_URL>` from the open, then at once
     `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set <plan> pr <PR_URL>`
5. Decide review depth from the DIFF, not a guess. First get the ticket's type and labels:
   `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh meta <KEY>` prints `<issue_type>`, a tab, then `<labels_csv>` (an empty line
   = nothing saved: use empty strings). Use them as they are; it prints no other ticket text. Then:
   `${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-mode.sh --plan ./plans/<KEY>.plan.md <TARGET_BRANCH> <BRANCH> "<issue_type>" "<labels_csv>"` (the branch, never `HEAD`: `HEAD` is the main checkout's)
   → prints `council`, `security` or `solo` (council when many files/lines changed, a sensitive path is
   touched, the ticket is Epic/Story/large, or a sensitive topic word is in a line the diff adds or removes or in the
   plan's `Topics:` line; security when a line the diff adds matches `REVIEW_SECURITY_CONTENT`) and, on stderr,
   `review-mode: <mode> — <reason>`. A non-zero exit, or any other output, means `council`. Report
   `Depth: <mode> — <reason>` in the run report (the reason from that stderr line; it names a word and a place, never line text). Run `/asdlc:review-pr <BRANCH> <TARGET_BRANCH> --id <ID> --no-hints --contract plans/<KEY>/context.md --tree <WT>`,
   always appending exactly one depth flag: ` --solo` when the mode is `solo`, ` --security` when it is `security`,
   ` --council` when it is `council` or anything else. Never run review-pr without a depth flag: its automatic
   depth would run `review-mode.sh` again without the ticket's type and labels. (`--id` names the report `plans/pr-review-<ID>.md`.
   `--no-hints` keeps review-pr from printing the tier-high lines and the `--brief` hint: step 6 prints this run's own line, and
   the brief comes from *After APPROVE*. Review-pr still runs its known-traps step and relays the tier. Never pass `--tests` or `--tests-consent`: the build already runs the suite.)
   - Unless `LEGACY`, after every `review-pr` run returns (its reviewers and chair), run its *Drift check*: run
     `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh main-status` and compare its output with `<MAIN_STATUS>`.
   - REQUEST_CHANGES → executor fixes on the SAME plan (max 2 cycles), commit, push, re-run the review with the same depth flag.
     Give `prd-executor` the tree rule of implement-prd's *Build tree* for `<WT>`, and, unless `LEGACY`, run its *Drift check*
     after the executor returns: `run-state.sh main-status`, compared with `<MAIN_STATUS>`. A drift (after an executor or a
     review) → report it with the status lines that differ, keep the claim and wait for me, as for an escalated review.
   - APPROVE → do *After APPROVE: brief, then AI summary* (below, after step 6), then step 6.
6. Status: if `<k>` < `<n>`, `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set <plan> status waiting` (the PR is recorded, and the
   next slice waits for its merge), and do NOT set `done`. Otherwise (the last slice, or no slices)
   `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh set <plan> status done`.
   Get the tier: `${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh must-read plans/pr-review-<ID>.md --diff origin/<TARGET_BRANCH> <BRANCH>`
   prints one JSON line (`tier`, `reasons`; it never prints the report's own wording; exit 3 means tier high). No report → tier `unknown`.
   Report: `<KEY> — <PR_URL> — AI-approved, awaiting your human review (tier <t>: <reasons>)`, with `<reasons>` the
   comma-joined `reasons` (or `none`). For tier `high`, add: "Before merge, a person reads these rows: a teammate's approval where the team has one; working alone, read them yourself with /asdlc:review-tour."
   When `<n>` > 1 add ` — slice <k> of <n>`; for `<k>` < `<n>` also "next slice starts in a later run, after this PR is merged".
   The ticket moves to Testing on MERGE (Jira automation), not here.
   Only now, with the status `waiting` or `done`, *Release the plan*; then the next plan.

### After APPROVE: brief, then AI summary
Reached from step 5 of *Run a plan* on APPROVE. The reviewer brief first, then the AI summary. The brief must be the FIRST PR comment: nothing
earlier in this run posts a comment on the PR. Never Read the brief or the diff; pass them as paths only.
1. Diff file: `${CLAUDE_PLUGIN_ROOT}/scripts/review-brief.sh diff <KEY> origin/<TARGET_BRANCH> <BRANCH>`. On a resumed plan
   that already has a human-review record, add `--since <sha>` with the sha from
   `${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-record.sh last <KEY> <PR_ID>` (nothing printed = no record, no `--since`).
   It prints the path and counts, no diff text.
2. Run the `review-brief` agent (`run_in_background: false`) with only these paths: the plan, `./plans/<KEY>/context.md`, `./plans/pr-review-<ID>.md`
   (it may be missing), `./plans/<KEY>/review.diff`, `./plans/<KEY>/must-still-work.md` (the build's table) and, with `--since`, that sha. Then
   `${CLAUDE_PLUGIN_ROOT}/scripts/review-brief.sh check <KEY>` (add `--rereview` when you used `--since`). It prints counts, never the brief.
   Exit 2 → run the agent once more (`run_in_background: false`), then check again; still exit 2 → report "<KEY>: reviewer brief invalid — not posted" and post nothing.
3. (confirm) post the brief: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/bb-pr-comment.sh <PR_ID> --file plans/<KEY>/review-brief.md`.
4. (confirm) post the AI summary. It is an AI review, not a human one, and it says so:
   `${CLAUDE_PLUGIN_ROOT}/jira/scripts/bb-pr-comment.sh <PR_ID> "[asdlc] AI review (not a human review): <summary>"`.
(`bb-pr-comment.sh` refuses text that does not start with `[asdlc] `.) Never run `review-record.sh add`: only my own
`/asdlc:review-tour` records a human review.

Then go on to step 6 of *Run a plan*.

### Release the plan
Every way out of a plan this session claimed ends here, once. It is the Release that implement-prd defines in its
*Build claim*: clear the test env file, then release the claim. First clear the file:
`${CLAUDE_PLUGIN_ROOT}/scripts/test-env.sh clear <plan>`, on every path. It works on the tree the claim records, and removes the
file only when this session's build wrote it, or no live build owns it, so a test run after the build never reads a stale
key; it prints "cleared …" or "nothing to clear …". Exit 10 (the file belongs to another session's live build) or 2 → if
this run wrote the plan's file (step 1 of *Run a plan*), report "<KEY>: test env file left — <what it says>"; otherwise say
nothing about it. Go on either way; never delete or edit the file yourself. Then release:
`${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh release <plan>`.
It removes only this session's own claim. Exit 10 → another session holds the claim: report "<KEY>: claim held by <label>,
not released" and go on; never run `force-release`: only the user runs it. Then go to the next plan, or to Phase B where the
path stops Phase A. Never release a plan that reached step 4 before step 6 has set it `waiting` or `done`: until then it is
`executing`, and only the claim keeps another session's `reset-executing` off it.
The paths that reach it:
- review queue full: *Claim the plan* step 2, exit 18 (stops Phase A).
- review queue error: *Claim the plan* step 2, exit 2 (stops Phase A).
- `next-slice` not moved: *Claim the plan* step 3, any non-zero exit.
- `INVALID`: *Claim the plan* step 4.
- `STALE`: the *Stale check*, exit 17.
- `UNCHECKED`: the *Stale check*, exit 21.
- stale-check exit 2: the *Stale check*.
- every `start-branch` exit other than 0: step 1; 12, 13, 14, 15, 10, 20, 2 and 1.
- test env not written: step 1, `test-env.sh write` exit 10 or 2.
- drift check unavailable: step 1, `run-state.sh main-status` failed.
- gate failure: step 3, implement-prd stopped at its gate or its claim check.
- drift stop: step 3, implement-prd found main-checkout changes after an agent (stops Phase A).
- `BASELINE ENVIRONMENT`: step 3.
- test-baseline stop: step 3.
- environment `TEST FAIL` reset: step 3, after implement-prd put the plan back to approved.
- `BLOCKED`: step 3, after setting `failed`.
- must-still-work could not start: step 3, after implement-prd reported an `init` refusal (the plan is approved again).
- `failed`: any other plan this run marks `failed`.
- `waiting` after a PR: step 6, a slice before the last.
- `done`: step 6, the last slice.

The run's final `run-state.sh unlock <RUN_ID>` (*Report*) also releases, as a safety net, any claim this session still holds on a
plan that is not `executing`; it keeps the claim on a plan still `executing`.

## Phase B — plan new tickets   (skip if --execute-only)
- Fetch tickets, where `<selection>` is the arguments with the phase flags removed. (No selection →
  my `STATUS_DEFAULT` tickets in `JIRA_PROJECT_KEY`.)
  - `rest`: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-mine.sh <selection>`.
  - `mcp`: do the "Search" of "Jira over MCP", with this selection.
- Pending moves first (strict mode leaves some: a cleared or answered ticket whose move back to To Do did not happen): run
  `${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh pending`. It prints one line `<KEY> :todo` per undone move back to To Do whose
  plan is still before the build (no plan yet, or pending, runnable, stale, or edited while approved or pending) and whose ticket
  Jira does not already show outside Needs info; a plan that is a stub, or is already being built or done, prints nothing (a move to Needs info is never pending: it waits for the questions comment and step 1b asks for it); no output =
  nothing to do. With `--key K`, handle only K's line. For each line: claim the key
  (`plan-state.sh claim ./plans/<KEY>.plan.md plan`; exit 10 or 2 → skip it, say "<KEY>: claimed by <label>" for 10), do the
  transition of step 1b.2 below with that target, run `ticket-check.sh moved <KEY> <target>` on success, release the claim
  (step 4). Report each: "<KEY>: moved to <status>" or "<KEY>: not moved to <status> — <what it says>; retried next run".
  Never re-post a comment here. A failed move never stops Phase B.
- The work list is every plan that is STALE (from Phase A, or any `./plans/*.plan.md` for which
  `plan-state.sh check` prints `STALE`), whatever the selection says, plus every plan that is a stub (`plan-state.sh stub-kind <plan>`
  prints `needs-info` or `blocked`; `check` prints `NEEDS_INFO` or `BLOCKED` and `a stub, not a plan` on stderr), plus each jira-mine ticket
  whose plan file `./plans/<KEY>.plan.md` does NOT exist. With `--key K`, the work list is only K, when its plan is STALE, a stub
  or missing (a change in 1.13.0): other STALE plans and stubs wait for a run without `--key`. A `NEEDS_INFO` or `BLOCKED` plan
  that is not a stub (`check` says `set by hand, not a stub`) is not on the list: Phase A reports it.
- For EACH key on the work list:
  0. Claim it for planning: `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claim ./plans/<KEY>.plan.md plan`.
     Exit 10 → another session is planning or building it: skip it; report "<KEY>: claimed by <label>". Exit 2 → report
     what it says, next key. Exit 0 → this session holds it until step 4.
  1. Fetch the ticket → `./plans/<KEY>/context.md` (the script prints the path and counts, no ticket
     text). A STALE plan is moved to `.prev` and its `changes.md` kept; a stub is left in place by the fetch; `ticket-check.sh` removes it only on a PLAN verdict. Exit 2 → skip it quietly: a
     plan that is neither STALE nor a stub already exists. Exit 4 → the ticket templates are invalid, which fails every
     ticket the same way: report "ticket templates invalid: <what it says> — fix .asdlc/ticket-templates/
     (jira-setup check)", release the claim (step 4) and STOP Phase B; never skip it quietly. Any other
     failure → report it. Either way, go to step 4.
     - `rest`: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh fetch <KEY>`.
     - `mcp`: do the "Fetch" of "Jira over MCP".
  1b. Ticket check: run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh run <KEY>` (it reads what step 1 saved,
     over REST or MCP, and prints one verdict line, then `NEXT` lines: no ticket text). It never needs a new MCP call.
     Verdicts: `PLAN pass`, `PLAN warn <n> missing: <names>`, `PLAN unblocked` or `PLAN cleared` (a stub's ticket is now fine; the
     script cleared it), or `PLAN answered <n> missing, <m> new comments` (strict: a needs-info ticket got new comments; the script
     cleared the stub) → step 2; keep `<n>` for the step 3 report (each gap becomes an open question in the plan).
     `NEEDS_INFO new <names>`, `NEEDS_INFO changed <names>` or `NEEDS_INFO same` (strict: the ticket is incomplete; the script wrote
     or kept the needs-info stub) → do not plan it; do the `NEXT` lines below, then step 4 (release). `BLOCKED <KEY>, <KEY>` → the
     script wrote or refreshed the blocked stub: report "<KEY>: blocked by <keys> (re-checked each run)", do the `NEXT` lines
     (a cleared needs-info stub may still print `NEXT transition :todo`), then step 4 (release).
     Exit 10 → another session holds the plan claim, and nothing was written: read the holder with
     `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh claimed ./plans/<KEY>.plan.md`, report "<KEY>: claimed by <label>", go to step 4.
     Exit 2 or 1, or a first word that is not `PLAN`, `NEEDS_INFO` or `BLOCKED` → report "<KEY>: ticket check failed —
     <what it says>", go to step 4 (release); never plan an unchecked ticket.
     The `NEXT` lines come after the verdict, in this order; do each one that is printed, in this order (a `NEXT` line is never
     run on its own initiative, and no step runs `stub` or `unstub`):
     1. `NEXT comment` → the questions comment. Show me the command and wait for my go (the comment is confirm-each).
        REST: `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-notify.sh --questions <KEY>`. MCP: the "Questions comment" of "Jira over MCP".
        Only `COMMENT <id>` or `ALREADY_POSTED <id>` means the questions are posted. Then run
        `${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh run <KEY>` again (offline; it prints `NEEDS_INFO same` and now the
        `NEXT transition :needs-info` line, which `run` never prints before the comment is posted) and do that transition (step 2).
        On that re-run do only the transition: if it prints `NEXT comment` again (the id was not recorded), never post again — at
        most one questions comment per ticket per run; the next run finds the posted comment by its tag.
        Anything else (I declined, it was denied, an exit code, no output) → report "<KEY>: needs info — questions not posted (<why>)",
        do not re-run, and SKIP the `NEXT transition :needs-info` line, if one is printed (second guard: the move is never done without the posted
        questions). Exit 1 (HTTP 000: the comment may have been posted): never post it again by hand; the next run finds it by its tag
        and then prints the transition. Exit 2: nothing to ask; report it.
     2. `NEXT transition :needs-info` or `NEXT transition :todo` (`run` prints the `:needs-info` line only once the questions comment is posted or found: with the re-run of step 1, or on a later run) → the move, automatic (strict mode's standing authorization, below):
        under `mcp` the "Transition" of "Jira over MCP" with that target, under `rest`
        `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh <KEY> :needs-info|:todo`. On `MOVED`, `ALREADY` or REST success:
        `${CLAUDE_PLUGIN_ROOT}/jira/scripts/ticket-check.sh moved <KEY> <target>`, then report "<KEY>: moved to <status>". On a failure
        or `NOT MOVED` → report "<KEY>: not moved to <status> — <what it says>; retried next run", and go on (never repeat it with
        another form; never mark anything `failed`).
     3. Then: a `PLAN …` verdict → step 2 (a `:todo` move after `PLAN answered` or `PLAN cleared` is done before planning); a
        `NEEDS_INFO …` or `BLOCKED …` verdict → step 4. Report a needs-info ticket as "needs info: <KEY> (<n> gaps, questions posted,
        moved)", or as "<KEY>: needs info — questions not posted (<why>)" when the comment step did not post.
  2. Read `${CLAUDE_PLUGIN_ROOT}/docs/plan-only-flow.md` and follow it (its agents run with `run_in_background: false`), with the PRD `./plans/<KEY>/context.md`
     (it writes + stamps ./plans/<KEY>.plan.md, then stops; on a re-plan it reuses the `.prev` answers and
     handles `changes.md`). Where the flow says STOP, it ends for this key: go on to step 3.
  3. Report: `<KEY> planned — answer open questions, then /asdlc:plan approve <KEY>`
     (a re-plan: `<KEY> re-planned after ticket change — ...`). After `PLAN answered`, add "answered in comments, planned, moved to
     To Do: <KEY>" (or "not moved" as above); after `PLAN cleared` (a needs-info stub whose ticket is fixed), "back to To Do and planned: <KEY>". When step 1b counted gaps, say so:
     `<KEY> planned — <n> ticket gaps became open questions — answer them, then /asdlc:plan approve <KEY>`.
  4. Release it, after the stamp or on any way out of steps 1-3 (1b included):
     `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh release ./plans/<KEY>.plan.md`. Then the next key.
- A plan that is neither STALE nor a stub is left alone, whatever its status — planning never clobbers an approval.
- Never read `./plans/<KEY>/raw/`, `context.md`, `changes.md`, `review-brief.md` or `review.diff` yourself, nor `pr-description.md` or the build's `must-still-work.md`: ticket text is for the
  planner, critic, brief writer and reviewers. Report from what the scripts print (counts, verdict lines) only. Never read
  `plans/<ID>/review-traps.md` either: review-pr passes its path to the reviewers.

## Jira over MCP
Only when `<TRANSPORT>` is `mcp` (the "Check read" also when a plan's source is `mcp`); under `rest` the plain scripts
(`jira-transition.sh <KEY> <target>`, `jira-notify.sh <KEY> [note]`, `jira-mine.sh <selection>`,
`jira-context.sh fetch <KEY>`) do the work, as before. Same rule as above: use the printed args
unchanged, never read raw output. The steps above name the part they use.
- Check read (for the *Stale check*): run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh mcp-request <KEY> --for check`. It prints one
  JSON line `{"tool":…,"args":{…}}`; call that tool once with those args. (If MCP is not available,
  skip both: the check then gives UNCHECKED. A plan made over MCP is never checked over REST.)
- Search (Phase B, the ticket list): `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-mine.sh --mcp-args <selection>` prints one
  `{"tool":…,"args":{…}}` line; call that tool once with those args, then run
  `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-mine.sh --from-mcp <selection>` (the same selection). It
  prints the same JSON list as the `rest` form, and warns on stderr about a second page or an empty
  result (relay the warning).
- Fetch (Phase B, one ticket): run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh mcp-request <KEY> --for fetch`,
  call the tool it prints once with those args. The receipt names the ticket's parent when there
  is one, with the exact args for it: make that one call too (only then). Then run
  `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh fetch <KEY> --source mcp`.
  Exit 3 (the comment thread was cut off by the connector) → run the plain REST fetch
  `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh fetch <KEY>` instead. Exit 1 (for example
  a capture that was rejected or has expired) → report it, next key; a retry needs a new request.
- Transition (step 2 of *Run a plan*, step 1b's `NEXT transition` and the pending moves; may run automatically, like the REST form):
  1. `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh --mcp-args <KEY>` prints two
     `{"tool":…,"args":{…}}` lines. Call each tool once with its args (the first reads the status, the
     second the available transitions; the hook shows you receipts only).
  2. `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh --from-mcp <KEY> <target>` (same target as the
     REST form, `:in-progress` and the other aliases included) prints one of:
     - `ALREADY "<status>"` → nothing to do.
     - `TRANSITION <id>` and a `{"tool":…,"args":{…}}` line → call that tool once with those args, then do step 3.
     - the available transitions on stderr and exit 1 → report it, as for the REST form.
  3. Read the status back (only after a `TRANSITION`; the transition call's answer proves nothing).
     `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh --verify-args <KEY>` prints one `{"tool":…,"args":{…}}`
     line (`getJiraIssue`, status only). Call it once with those args, then run
     `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh --verify-from-mcp <KEY> <target>` (the same target):
     - `MOVED "<status>"` → the ticket moved. Report the move only now.
     - `NOT MOVED: status is "<status>", expected "<target>"` on stderr and exit 3 → the ticket is not in the
       target now. The transition call was made, and a Jira automation may already have moved it on, so never
       repeat the move (not even with the REST form, which could move it backwards). Report "<KEY>: not moved",
       with the status, and go on; never mark the plan `failed` for this alone.
  4. If MCP is not available or a call fails before the transition call was made, run the REST form
     `jira-transition.sh <KEY> <target>` instead (it checks the status first, so it is safe to repeat, and it
     reads the status back itself: exit 3 and `NOT MOVED` there too means the move failed). Say so only if that
     fails too: report "<KEY>: not moved", with the status, and go on; a failed Jira write is never a reason to
     mark the plan `failed`.
- Comment with a mention (a Jira write to other people: only when I ask for it, and I confirm the call):
  1. `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-notify.sh --adf <KEY> ["note"]` makes no network call. It
     opens a comment request and prints the ADF comment body on stdout (its stderr line shows the
     tool and `cloudId`). Call `addCommentToJiraIssue` with `{cloudId, issueIdOrKey, contentFormat: "adf",
     commentBody: <that JSON, as a string>}`. This tool is never pre-approved: I am asked each time. The
     plugin blocks an edit of an existing comment, `editJiraIssue`, and a body that does not start with the
     pipeline marker, while the request is open.
  2. Then run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-notify.sh --from-mcp <KEY>`; it prints `COMMENT <id>`.
     Keep the id and never post a second comment for the same step.
  3. Watchers have no MCP tool: run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-notify.sh --watchers <KEY>`
     (REST when a Jira login is ready, otherwise it says "watchers skipped": relay that).
  4. If the `addCommentToJiraIssue` tool is not in your tools, run the REST form
     `jira-notify.sh <KEY> ["note"]` instead. If the call FAILED or was blocked, do NOT fall back: the comment may
     already be posted. Tell me what happened and ask me what to do.

- Questions comment (step 1b's `NEXT comment`; a Jira write to other people, and I confirm the call). It has no watchers step and
  no mention; the comment is the questions the ticket check asked and nothing else:
  1. `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-notify.sh --questions-adf <KEY>`. If it prints `ALREADY_POSTED <id>` (exit 0, no
     request opened), the questions are already posted: done. Otherwise it prints the ADF comment body on stdout (and the call on
     stderr): call `addCommentToJiraIssue` with `{cloudId, issueIdOrKey, contentFormat: "adf", commentBody: <that JSON, as a
     string>}`. This tool is never pre-approved: I am asked each time. Any failure of the script keeps its exit code with nothing
     on stdout: report it, do not call the tool.
  2. Then run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-notify.sh --from-mcp <KEY>`; it prints `COMMENT <id>`. Only after that line
     may the `NEXT transition :needs-info` of step 1b run; the transition's own request is opened after this step, never before.
  3. If the `addCommentToJiraIssue` tool is not in your tools, use the REST form `jira-notify.sh --questions <KEY>` when a Jira
     login is ready (`rest_ready=yes`); otherwise report "<KEY>: questions not posted (no comment tool, no Jira login)". Never the
     plain `jira-notify.sh <KEY>` here. If the call FAILED or was blocked, do NOT retry and do NOT fall back: the comment may
     already be posted (the next run finds it by its tag). Report it.

## Standing authorization (this run)
- Moving a ticket to In Progress (`:in-progress`) may happen automatically.
- In strict mode, moving a ticket to Needs info (after its questions comment is posted) and back to To Do happens automatically,
  and is reported. The comment itself stays confirm-each.
- On REQUEST_CHANGES you MAY re-run the executor on the same plan automatically, up to 2 cycles, then escalate.
- The plugin pre-approves no commit, push or Bitbucket write. You MUST pause and show me the exact
  command before every commit, push and Bitbucket write (open PR, post comment), then wait for my go.
  The harness also prompts for them unless my own permission settings allow them.
- The plugin pre-approves no `git -C` command either. A rule for `git -C <WT>` needs a wildcard before the subcommand, and
  that wildcard would also approve any git option put there, such as `-c`, which can run a command. Staging needs none:
  `run-state.sh stage` does it. The ahead check (`git -C <WT> status -sb`) prompts, as commit and push do, unless my own
  settings allow it. A rule like `Bash(git push:*)` in my settings does not match `git -C <WT> push`.
- `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh force-unlock` is mine alone: never run it unless I tell you to.
  So is `plan-state.sh force-release`, which drops another session's claim.
- Plan approval is NEVER yours to give — Phase A only runs plans that already check RUNNABLE and validate VALID.

## Report
Finish with a summary. Always start with the review queue lines from `review-queue.sh` (`QUEUE <n>/<max>`, each
waiting PR and each `BUILDING` line), run again at the end of Phase A so it includes the PRs this run opened (under `--plan-only`, run it once for the report). Then: executed (with PR links), newly planned (awaiting approval), skipped
(edited / stale / unchecked / invalid / executing / claimed by another session / waiting for a slice PR to merge / failed (executor blocked)), then waiting on the ticket (needs info or blocked by another ticket: stubs, re-checked each planning run; a hand-set one says so). If both phases did nothing, say so. Then end the run:
`${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh unlock <RUN_ID>`. It removes this session's registration and, as a safety
net, releases the plan claims this session still holds (every plan should already have gone through *Release the plan*),
clearing a build's test env file first. It keeps a claim on a plan still `executing`, and leaves its test env file: relay each
`kept the claim on <ID>: still executing (finish or reset it)` line it prints in the report, as it is.
