# asdlc-tools: Ovo and ASDLC for Claude Code

[![validate](https://github.com/mumerfarooq-con/asdlc-tools/actions/workflows/validate.yml/badge.svg)](https://github.com/mumerfarooq-con/asdlc-tools/actions/workflows/validate.yml)
[![asdlc](https://img.shields.io/github/v/tag/mumerfarooq-con/asdlc-tools?label=asdlc&filter=asdlc--v*)](CHANGELOG.md)
[![ovo](https://img.shields.io/github/v/tag/mumerfarooq-con/asdlc-tools?label=ovo&filter=ovo--v*)](plugins/ovo/CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Two Claude Code plugins in one marketplace. This repository is both their source and the marketplace. Start with Ovo; add ASDLC when you want the whole pipeline.

## Two plugins

| Plugin | For | Commands |
|---|---|---|
| **[Ovo](plugins/ovo/README.md)** | Everyone, in the chat you already use. Zero setup. | `/ovo:impact` |
| **[ASDLC](#asdlc)** | The full pipeline: approved plans, the Jira leg, a PR review council, a pre-delivery check. | `/asdlc:implement-prd`, `/asdlc:plan`, `/asdlc:jira-run`, `/asdlc:jira-setup`, `/asdlc:jira-trap`, `/asdlc:review-pr`, `/asdlc:review-tour`, `/asdlc:ship`, `/asdlc:merged`, `/asdlc:pdqc` |

### Ovo: for everyone

Don't count your PRs before they hatch. `/ovo:impact` shows what else uses the code you are about to change, including in other repos such as the frontend. Pair it with the built-in `/code-review` before you open the PR. No config, no token, and it never edits code or posts anywhere.

```
/plugin marketplace add mumerfarooq-con/asdlc-tools
/plugin install ovo@asdlc-tools
/reload-plugins
```

Examples, requirements and the FAQ are in the [Ovo README](plugins/ovo/README.md).

### ASDLC: the full pipeline

ASDLC is a Claude Code plugin that runs the delivery loop with specialised subagents and a human approval gate. It takes a spec or a Jira ticket, writes a reviewed plan, builds the plan once you approve it, reviews the pull request, and checks the whole codebase before release.

- **Plans you can trust before any code is written.** Every plan lists what else the change touches, what must keep working, and what a fresh-context critic found. Only a human can approve one, and the approval is bound to a hash of what you read.
- **Review from several angles.** Security, correctness and architecture panelists each review the PR, and a chair reconciles their findings into one verdict.
- **Stack-agnostic.** Your repo's own `CLAUDE.md` and standards docs always win. Stack-specific heuristics live in swappable profiles (Django, FastAPI, Node/Express, React).

```
/plugin marketplace add mumerfarooq-con/asdlc-tools
/plugin install asdlc@asdlc-tools
/reload-plugins
```

The rest of this page is about ASDLC.

## ASDLC

### Contents

- [Commands](#commands)
- [Requirements](#requirements)
- [Install](#install)
- [Quick start](#quick-start)
- [How approval works](#how-approval-works)
- [Human review](#human-review)
- [Subagents](#subagents)
- [Examples](#examples)
- [Troubleshooting](#troubleshooting)
- [Contributing and releases](#contributing-and-releases)

### Commands

| Command | What it does |
|---|---|
| `/asdlc:implement-prd <prd>` | **PRD Implementor.** Plans, builds, reviews and tests a spec, one task at a time. On its own it writes a plan and stops for your approval; given a plan file, it runs it once approved (`--execute`). `--pipeline` plans and builds without stopping for approval; `--review-only` reviews work that is already done. |
| `/asdlc:plan approve\|replan\|validate <ID>` | Approves, re-plans or validates a plan file. Human-only: the model never runs it on its own. |
| `/asdlc:jira-run` | **Jira leg.** Runs every plan you have approved (implement, open a Bitbucket PR, review, fix), then plans your new tickets and stops for approval. Flags: `--key` (since 1.13.0 it limits both phases to that ticket), `--sprint`, `--status`, `--plan-only`, `--execute-only`, `--reset-executing`. |
| `/asdlc:jira-setup` | One-time setup for `/asdlc:jira-run` in a repo: writes the project config, checks your tokens with test calls, and adds the docs templates. |
| `/asdlc:jira-trap <BUG> [--cause <KEY>] [--fix <commit>]` | **Known traps.** After an escaped bug, drafts a known-traps entry (what looked safe, how to spot it, the rule, the test) and a guard test from the bug's context, the causing ticket's plan and the fix diff. Shows both, and writes the entry into your known-traps file only after you say yes; the guard test stays in the draft. Only you can run it. |
| `/asdlc:review-pr <pr>` | **PR Review.** Picks the depth from the diff: a single reviewer, or the security depth (a security lens, then the reviewer) when the PR adds security-relevant code. `--solo`, `--security` or `--council` (three panelists plus a chair) chooses. `--brief` adds a reviewer brief after an approval. `--tests` runs the PR's tests in a separate tree and gives the reviewers the results (it asks you first; a headless run, such as the replay harness, can pass `--tests-consent <head sha>` instead, and a wrong sha means code only). Works with GitHub PRs, Bitbucket PRs (through a Bitbucket MCP server with pull-request tools), or a local branch. |
| `/asdlc:review-tour <PR id \| PR URL \| KEY>` | **Human review.** Walks you through the riskiest hunks of a PR, one behaviour question each, and records the hunks you answered, with an outcome per hunk. Never approves or merges. |
| `/asdlc:ship [pr]` | **Ship.** Branches, commits and pushes the session's work, and opens the PR with `pr`. Only you can run it. |
| `/asdlc:merged [PR]` | **After the merge.** Confirms the PR merged, moves its ticket to Testing, and removes the branch's worktree, local branch and test databases. Lists open PRs the merge put in conflict. |
| `/asdlc:pdqc` | **Pre-Delivery Quality Check.** Five inspectors and a QA chair review the whole codebase for the cross-cutting issues that per-PR review can't see. It produces findings and remediation work items, and never edits code. |

### Requirements

- **Claude Code**: the terminal, an IDE extension, or the Code tab of the Claude desktop app.
- **All workflows:** `bash` and `git`. [ripgrep](https://github.com/BurntSushi/ripgrep) is optional; the impact scan falls back to `grep` with identical output.
- **`/asdlc:review-pr`:** the [`gh`](https://cli.github.com/) CLI, signed in, for GitHub PRs. For Bitbucket PRs by URL or number, a Bitbucket MCP server with pull-request tools; the claude.ai Atlassian connector has none. Without these, review the PR's source branch as a local diff: `/asdlc:review-pr <branch> <base>`.
- **Jira leg:** Jira Cloud and Bitbucket Cloud, `curl` and `jq`. For Jira, either the Atlassian MCP connector (connected in Claude Code, no token needed) or an API token in your shell environment (`JIRA_EMAIL`, `JIRA_TOKEN`); with the connector the token is optional and only adds image downloads, watchers, sprints and status-name checks. For Bitbucket, `BITBUCKET_TOKEN`. Tokens never go in a file. See the [Jira leg guide](plugins/asdlc/jira/README.md).
- **Worktrees:** run `/asdlc:jira-run`, `/asdlc:jira-setup` and `/asdlc:review-tour` from the repo's main checkout, not a git worktree (turn off worktree isolation in the desktop app): plans, their claims and review reports live in its `plans/`, which is not in git. For several builds at once, run several sessions in the main checkout, not one per worktree: plans are claimed per session, and since 1.15.0 each build gets its own worktree under `.worktrees/` (see [Parallel builds](#parallel-builds)). Commit `.asdlc/jira.conf`, because a worktree gets only tracked files. `/asdlc:ship` and `/asdlc:merged` work from a worktree. A repo kept as a bare clone with only worktrees works as before.
- **`/asdlc:ship` and `/asdlc:merged`:** `gh`, signed in, for GitHub; `curl`, `jq` and `BITBUCKET_TOKEN` for Bitbucket. `/asdlc:merged` moves tickets only when the repo has a Jira config.
- **PDQC calibration (optional):** Python 3.

### Install

New to the setup? The [install guide](docs/install-guide.md) walks through prerequisites, tokens and the Jira setup step by step for zsh, bash and PowerShell.

#### Claude Code (terminal, IDE, or the desktop app's Code tab)

Run these in a Claude Code session:

```
/plugin marketplace add mumerfarooq-con/asdlc-tools
/plugin install asdlc@asdlc-tools
/reload-plugins
```

The terminal, the IDE extensions and the desktop app's **Code** tab share one plugin install on each machine, so installing in any of them makes ASDLC available in all three. In the desktop app, open the Code tab and run the commands above, or click **+** next to the prompt and choose **Plugins**.

If adding the marketplace fails with an authentication or SSH error, use the HTTPS URL:

```
/plugin marketplace add https://github.com/mumerfarooq-con/asdlc-tools.git
```

#### Claude desktop app: Customize → Plugins

ASDLC is not listed in Anthropic's plugin directory, so it does not appear under **Discover** until you add this repository as a marketplace:

1. Open **Customize** in the left sidebar and go to **Plugins**.
2. Click **Add**, then **Add marketplace**, then **Add from a repository**.
3. Enter `mumerfarooq-con/asdlc-tools`.
4. Find **ASDLC** in the list and click **Add**.

A plugin added this way is saved to your claude.ai account and also reaches Claude Code as a synced plugin. Install ASDLC one way on each machine, either here or with `/plugin`, so you don't end up with two copies.

> [!NOTE]
> ASDLC is built for Claude Code. Its workflows run shell scripts and `git` in your repository, so use them from the terminal, an IDE, or the desktop app's Code tab. In regular chat, commands load only as skills and the subagents are ignored. If your organization restricts which marketplaces members can add, the app refuses the repository: ask an Owner to allow `mumerfarooq-con/asdlc-tools`.

#### Update

```
/plugin marketplace update asdlc-tools
/reload-plugins
```

A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

### Quick start

#### Build from a spec

```
/asdlc:implement-prd prds/checkout-v2.md
```

1. The plan lands in `plans/<ID>.plan.md`, with an impact scan, a "Must still work" list and the critic's notes.
2. Read it and answer each open question in the file.
3. Approve it: `/asdlc:plan approve <ID>`.
4. Build it: `/asdlc:implement-prd plans/<ID>.plan.md`.

Every task goes through executor, reviewer and tester before the next one starts, and each verdict is logged in the plan, so a run that stops can be resumed. To plan and build in one go with no approval stop, add `--pipeline`; the plan stays unapproved, and `--pipeline` on the plan file resumes the run. Up to 1.10.0, a plain `/asdlc:implement-prd <prd>` did this.

Before the first task, the tester runs your test suite once and records its counts in `plans/<ID>/test-baseline.md`. An existing baseline is always reused; with none, the run needs a clean working tree outside `plans/` and `prds/` (untracked files are ignored; commit changes, stash them with `git stash push -- . ':(exclude)plans' ':(exclude)prds'`, or move them). After each task it compares: a new failure, more skipped tests, fewer tests run, or a missing tool fails the task.
- **A missing tool stops the run** and tells you, without asking the executor to fix it. Install the tool, or, if the skip is expected on your machine, add a line to root `CLAUDE.md`:
  ```
  ## Test environment
  - Expected skip: needs postgres
  ```
  A skip whose reason contains that text is counted and reported, but never fails a task. After the fix, run the same command again: the run resumes and skips the tasks that passed.
- **UI tasks get a screenshot check.** The tester takes screenshots at 1280×800 and 390×844 (with the project's Playwright, or else a headless Chrome or Chromium), checks the task's layout criteria, and saves them in `plans/<ID>/screens/`. The summary lists them under "Look at these yourself". With no browser, the task fails. The screenshots are build artifacts and may show whatever the page shows: if your project commits `plans/`, add `plans/*/screens/` to `.gitignore`, or look at them before committing. In a run that can't ask for permission, allow a scoped browser rule in `.claude/settings.json`, for example `Bash(chromium --headless=new --screenshot=* --window-size=* http://localhost:*)` (on macOS, the rule must use the same quoted Chrome path the tester runs, in place of `chromium`). `*` matches anything after it, so this narrows the command but does not seal it. Do not allow the bare browser binary: that would also allow remote debugging and reading local files.
- **Reviewers say what they ran.** `prd-reviewer` has no shell, so its notes start "code read only, no tests run". Each `/asdlc:review-pr` report has a `Tests run:` line; with `--tests` it reads `Tests run: by the review tester — <Result>, <p>/<f>/<s>/<e>, <n> new failing (<path>)`, where `<path>` is the facts file `review-tests.sh summary` writes from the tester's results (fixed lines only; reviewers never read the tester's free text). When the tests did not run, the Tests line says why (declined, cannot ask, base or head not resolved, a bad results file). The summary ends with `Test signal:`, the final counts against the baseline.
- **Per-run test settings.** Since 1.14.0 a build writes `.asdlc/test.env` (since 1.15.0, in the build's worktree), with its own test database suffix (`ASDLC_TEST_DB_SUFFIX`) and port (`ASDLC_TEST_PORT`), and removes it when the build ends. No agent exports or prefixes variables: your test settings read the file. Add a short recipe to get a test database per build (Django, pytest and Node recipes are in the [Jira guide](plugins/asdlc/jira/README.md#per-run-test-settings)); without one, nothing changes. `TEST_ENV` in `.asdlc/jira.conf` adds your own names.

#### Drive it from Jira

```
/asdlc:jira-setup        # once per repo
/asdlc:jira-run          # plans your new tickets, then stops
/asdlc:plan approve PROJ-142
/asdlc:jira-run          # builds approved plans and opens PRs; plans anything new
```

Each approved ticket gets its own `feature/<KEY>-<slug>` branch, a Bitbucket PR and a review. You merge it yourself. Before each plan runs, the ticket is checked: if it changed after you approved the plan, the plan is marked stale and re-planned in the same run, and you approve it again. Each plan is claimed by one Claude Code session, so several sessions can share the main checkout, and since 1.15.0 each can build a different plan at the same time (see [Parallel builds](#parallel-builds)). Runs resume after a crash, and a crashed session's claims are taken over on the same machine. The [Jira leg guide](plugins/asdlc/jira/README.md) covers configuration, crash recovery and the merge-to-Testing automation.

Since 1.18.0 each ticket is also checked against a bug or feature template (`jira-setup.sh templates` copies them to `.asdlc/ticket-templates/` for your team's wording). In the default `warn` mode the ticket is planned and each gap becomes an open question; `strict` (since 1.20.0) plans nothing for an incomplete ticket: it posts one questions comment (you confirm it) and moves the ticket to Needs info, and a human answer in a comment brings it back; turn it on only after a Jira admin adds the status and `jira-setup.sh check` has confirmed it with a Jira login. Since 1.19.0 a ticket blocked by an unfinished one gets a stub instead of a plan and is re-checked on every run. See [The ticket check](plugins/asdlc/jira/README.md#the-ticket-check).

Since 1.23.0 the planner also reads two per-project files, `docs/access-rules.md` (what grants access to what) and `docs/known-traps.md` (bugs that looked safe); you fill them, and the plan must cite the entries that apply. See [Access rules and known traps](plugins/asdlc/jira/README.md#access-rules-and-known-traps-since-1230).

Since 1.24.0, after a bug escaped, `/asdlc:jira-trap <BUG>` drafts its known-traps entry and a guard test from the bug's context, the causing ticket's plan and the fix diff, shows them, and writes the entry only after you say yes (you then commit the file). See [Drafting a known trap](plugins/asdlc/jira/README.md#drafting-a-known-trap-asdlcjira-trap-since-1240).

Since 1.25.0 the edit guard, always on, also refuses any write by the trap drafter except `plans/<BUG>/trap/draft.md` of a gathered bug, and `/asdlc:jira-trap` pre-approves its one Jira read. An access-rules entry is no longer named by a ticket term that is a single identifier part.

#### Parallel builds

Since 1.15.0 two or more sessions can build different approved plans at once. Open a second Claude Code session in the same main checkout and run `/asdlc:jira-run` in each (or `--key PROJ-142` to pick the plan). Each session claims the next plan nobody else holds.

- **Each build is apart.** It gets its own git worktree, `.worktrees/<id>`, on its own branch cut from a freshly fetched `origin/<TARGET_BRANCH>`, with its own test env file (`.worktrees/<id>/.asdlc/test.env`) and its own test port and database suffix. `.worktrees/` is git-excluded.
- **Untracked files.** A worktree is a fresh checkout, so it has no `.venv`, `node_modules` or `.env`. List them in `.asdlc/jira.conf`, for example `WORKTREE_LINKS=.venv,.env,node_modules`, and each is symlinked from the main checkout into every new worktree. The links share one copy across branches.
- **The main checkout is never switched.** Plans, claims and config stay there. After every executor, reviewer and tester, a drift check (`run-state.sh main-status`) compares the main checkout with how it was when the build started, new files and repeat edits included; any change (an agent that wrote to the wrong tree) stops the build and names the paths. The plugin's scripts always act on the main checkout's `plans/`, even when the session's directory was left inside a plan worktree.
- **Legacy mode.** A plan started under 1.13 or 1.14 resumes in the main checkout if it has uncommitted work there (one build per checkout until it is committed), or moves into its worktree if the main checkout is clean. While a legacy build changes the main checkout, every other session's drift check sees those changes and stops its build. Finish or commit legacy plans before you build in parallel.
- **Cleanup after a merge.** `/asdlc:merged` runs `run-state.sh cleanup-plan` for the merged plan. It clears the plan's test env file, removes its `WORKTREE_LINKS` links and its worktree (only when clean; a dirty one is kept and reported), reaps a dead claim, and prints the test database names the run used. asdlc never drops a database: the report lists them for you to drop by hand.
- **Leftovers.** `run-state.sh gc` (read-only) lists what crashed or finished builds left behind: orphan and dirty worktrees, dead claims, claims and registrations from another machine, stale runs, temp files and orphan test env files. `/asdlc:merged` shows its findings. You remove one finding at a time with `run-state.sh gc --remove <kind> <target>`, which the plugin never runs or pre-approves.
- **Optional edit guard.** With `EDIT_GUARD=on` in `.asdlc/jira.conf`, a session building in a plan worktree cannot Edit or Write a file of the main checkout outside `plans/`, `prds/` and its worktree; the refusal names the worktree. A write through a `WORKTREE_LINKS` link resolves into the main checkout and is refused too. It is off by default, lets edits through on any error of its own, and never affects other sessions or a legacy build. The drift check stays the required check.
- **One machine, one id.** A claim records a hashed machine id (macOS IOPlatformUUID, Linux `/etc/machine-id`), so a crashed session's claim is taken over only on the same machine. Containers that share one `/etc/machine-id` and one `plans/` look like one machine, and one container cannot see another's processes, so a live build there could be judged dead and taken over. Give each container its own machine id, or don't share `plans/` between them.

Update every session to the same asdlc version (1.15.0 or later) before building in parallel. The [Jira leg guide](plugins/asdlc/jira/README.md#run-it) has the details, and its [exit-code table](plugins/asdlc/jira/README.md#exit-codes) lists every script's codes.

#### Review a pull request

```
/asdlc:review-pr 128                  # depth picked from the diff: solo or security
/asdlc:review-pr 128 --solo           # single reviewer, the old default
/asdlc:review-pr 128 --security       # security lens first, then the reviewer
/asdlc:review-pr 128 --council        # security, correctness and architecture panel, plus a chair
/asdlc:review-pr feature/x main       # local branch against a base
/asdlc:review-pr feature/x main --contract docs/spec.md   # also check it against your spec
/asdlc:review-pr 128 --brief          # after an APPROVE, a reviewer brief for the person who reads the PR
/asdlc:review-pr 128 --tests          # asks first, then runs the PR's tests in a separate tree; new failures are findings
# headless only: --tests --tests-consent <40-hex head sha> stands in for the answer; the replay harness is the one scripted caller
```

| Depth | Flag | What runs | Cost | Verdict |
|---|---|---|---|---|
| solo | `--solo` | `pr-reviewer` | 1x | `REQUEST_CHANGES` on any BLOCKER or MAJOR |
| security | `--security` | `pr-reviewer-security` first, then `pr-reviewer`, which carries the lens's BLOCKERs and MAJORs into one report | ~2x | as solo, so stricter than the council |
| council | `--council` | three panelists in parallel, then a chair | ~4x | `REQUEST_CHANGES` on a standing BLOCKER or a floored MAJOR |
| automatic | none | `review-mode.sh --cap security` reads the diff and picks solo or security, never the council | 1x or ~2x | that depth's |

With no flag, the review resolves the PR's head to a commit and picks **security** when a line the PR adds, outside tests and docs, matches `REVIEW_SECURITY_CONTENT` (cookies, CSRF and host checks, subprocess and shell calls, auth and route declarations, and the like), or when a council rule fires (many files or lines, a sensitive path), since the automatic depth never runs the council; otherwise **solo**. It says which depth it picked and why before it starts. It works without a Jira config; to change the pattern, set the key in `.asdlc/jira.conf` (see the [Jira leg guide](plugins/asdlc/jira/README.md#tune)). `/asdlc:jira-run` picks its own depth and always passes a flag.

Sensitive topics: the built-in topics are `access,permission,payment,billing,pii,secret,migration`, and `SENSITIVE_TOPICS` in `.asdlc/jira.conf` adds your own single words on top. In `/asdlc:jira-run` a topic in an added or removed line (a deleted file's lines too; not tests or docs) or in the plan's `Topics:` line makes the review a council, even when `REVIEW_SECURITY_CONTENT` is empty, and the run report says `Depth: council — topic "<word>" in <path>:<line>`. A word matches inside names and plurals (`user_<word>`, `<Word>Service`, plurals such as `payments`), case-insensitively. A topic that cannot be checked is a council too. The automatic depth above never runs the council: a topic hit there becomes **security**, with the topic named. The impact scan marks lines with `[topic: <word>]` by the same list and matching. This is a rule that sends a review to the council, not a fifth depth.

The reviewer and the security lens (and `prd-reviewer` in `/asdlc:implement-prd`) check the change against a generic [threat checklist](plugins/asdlc/docs/threat-checklist.md) (T1–T9; a confirmed hit on T1, T3, T4 or T8, or a contract mismatch, is at least MAJOR) and against your project's own items in `docs/review-checklist.md`, if you add one ([sample](examples/review-checklist.md)). The reviewers also check it against your written contract: name your spec's file in root CLAUDE.md, or pass `--contract`.

Every review, at every depth, also checks the change against your project's known traps (`docs/known-traps.md`, or `KNOWN_TRAPS_PATH` in `.asdlc/jira.conf`, read at the merge base): a diff that breaks an entry's Rule is at least a MAJOR finding. This needs no Jira config.

Reports are written to `plans/pr-review-<id>*.md`. Nothing is posted to the PR unless you ask. Without Jira, add `plans/` and `prds/` to `.gitignore` yourself: the brief and the known-traps step write files with plan or ticket text under `plans/<id>/`, and `jira-setup` checks this only when Jira is set up.

#### Check a codebase before release

```
/asdlc:pdqc
```

PDQC builds a codebase map and runs five inspectors in parallel: contract consistency, error handling and edge cases, documentation, maintainability and debt, and operability. A QA chair then triages their findings with an evidence-gated rubric. The output is a QA report, a technical-debt register and remediation work items for the PRD Implementor.

**Optional calibration:** to bias PDQC toward your project's past defects, generate a seed checklist from a Jira CSV export:

```bash
curl -fsSL https://raw.githubusercontent.com/mumerfarooq-con/asdlc-tools/main/plugins/asdlc/pdqc/calibration/extract_seed_checklist.py -o extract_seed_checklist.py
python3 extract_seed_checklist.py bugs.csv -o pdqc/seed-checklist.md
```

Then set `use_seed_checklist: true` and the `seed_checklist` path in your repo's `pdqc.config.yaml`. The checklist is your project's data and never ships with the plugin; the format is in [`seed-checklist.sample.md`](plugins/asdlc/pdqc/calibration/seed-checklist.sample.md).

### How approval works

- **Plans are approved in the file, by a person.** `/asdlc:plan approve` checks that the plan is complete: required sections filled, open questions answered, critic blockers answered. It then records a hash of the approved part and keeps a copy of it. No command pre-approves that step, so Claude Code always asks you to confirm it. Only that step makes a plan runnable: editing a plan's `status:` line to `approved` does nothing (the plan stays `PENDING`).
- **An edited plan no longer runs.** If the approved part changes after approval, the plan reports `EDITED` and stops until it is re-approved. Before you confirm the re-approval, `/asdlc:plan approve` shows you the diff between the text you approved and the text now. If a Jira ticket changes after approval, the plan reports `STALE` and is re-planned, and `approve` refuses a stale plan. Agents log progress below a marker that the hash doesn't cover, so a run's own logging never voids the approval.
- **What the approval gate stops, and what it doesn't.** It stops an honest agent and an accidental edit. It is not a security control against an agent that deliberately forges an approval with its own shell (for example, by recomputing the approval hash): the hash is a checksum, not a signature. Against that, Claude Code's permission prompts are the control. Plans stamped by 1.16.0 or earlier and still pending can still be approved by editing their status line; re-plan or approve them after upgrading. Details are in the [Jira leg guide](plugins/asdlc/jira/README.md#planning-and-approving-a-plan).
- **No silent writes to shared systems.** Commits, pushes and Bitbucket writes are not pre-approved; each one is shown to you first.
- **Tokens stay in your environment.** The Jira token, when you use one, is sent only to your configured Jira URL. Over the Atlassian MCP connector, no token is used and a plugin hook keeps ticket text out of the orchestrator's context.
- **A local run ledger, off with `ASDLC_LEDGER=0`.** Since 1.28.0 each run appends a few counts and times (no ticket text) to `~/.asdlc/<hash>/ledger.jsonl` on your machine; `plugins/asdlc/scripts/ledger.sh digest` shows where time goes. Nothing is sent anywhere. Details are in the [Jira leg guide](plugins/asdlc/jira/README.md#run-ledger-since-1280).

### Human review

AI review is not a human review. When several tickets run in parallel it is easy to read only the PR description and the review summary, so the plugin tries to make the human read the code, or to make skipping it visible. None of it blocks a merge: `/asdlc:jira-run` never merges.

- **A review queue.** The queue counts the PRs this plugin opened (plans with a recorded `pr`) that still wait for you: open, with no human-review record at the current head and no approval from someone other than the PR's author. When `REVIEW_QUEUE_MAX` of them wait (default 3; `0` turns the cap off), `/asdlc:jira-run` executes nothing, lists the waiting PRs, and still plans new tickets. Builds in progress count toward the cap too, and the queue is checked again for each plan right after a session claims it. Every run prints the queue.
- **A must-read list and a risk tier.** Every review report has a `## Human must read` section: at most 5 hunks, each with a reason from a fixed list (`migration`, `authz`, `irreversible`, `billing`, `infra`, `concurrency`, `api-contract`, `env-config`, `other`). The tier is `high` if any hunk has a reason other than `other`, `normal` if not, and `skim` only for a docs-only or tests-only diff, which is checked against the changed paths. A diff that changes only docs is `skim` whatever the report says (a `.md`, `.rst` or `.adoc` file; not `CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md`, `GEMINI.md`, other tools' rule folders, commands, agents, prompts or the rules files). The tier says where a person must look, not whether the review found defects. For `high`, every mode says the same line: "Before merge, a person reads these rows: a teammate's approval where the team has one; working alone, read them yourself with /asdlc:review-tour."
- **A reviewer brief.** After the AI review approves, a read-only `review-brief` agent writes a short brief for you: the intent, which tests assert what the ticket asked, the must-read hunks, deviations from the plan, a reading order and three things to check on a dev environment. `/asdlc:jira-run` posts it as the first PR comment, then the AI summary, each only after you confirm. Without Jira, run `/asdlc:review-pr --brief` (and `--brief-plan plans/<ID>.plan.md` to compare with a plan): it posts the brief after you confirm, or leaves it in `plans/<id>/review-brief.md`. The orchestrator never reads the brief.
- **Known traps in every review.** Before the reviewers start, the names the diff adds are matched against your known-traps file at the merge base. The reviewers get the matching entries and check the diff against each Rule.
- **`/asdlc:review-tour <PR>`.** One must-read hunk at a time, it asks you one question about what the code does, waits for your answer, and checks it against the code. It records only the hunks you answered, each with an outcome (match, partly, or a mismatch: the code's fault or your reading), kept local. On Bitbucket it can post the record as a PR comment (after you confirm); for a GitHub PR or a local branch the record stays local. After new commits, the next tour covers only what changed since your last reviewed commit. The record is an honesty aid, not a security control: a model could forge it.
- **Smaller PRs.** A plan may split its tasks into at most 3 PR slices under `## PR slices` (migrations first). `/asdlc:jira-run` runs one slice per branch and PR, and starts the next only after Bitbucket says the previous PR is merged. One approval covers all slices. A plan without that section is one slice, as before.

Every PR comment the plugin posts starts with `[asdlc] `. Details, exit codes and the trust model are in the [Jira leg guide](plugins/asdlc/jira/README.md#human-review).

### Subagents

All 18 subagents ship inside the asdlc plugin.

| Workflow | Subagents |
|---|---|
| PRD Implementor | `prd-planner`, `plan-critic`, `prd-executor`, `prd-reviewer`, `prd-tester` |
| PR Review | `pr-reviewer`, `pr-reviewer-security`, `pr-reviewer-correctness`, `pr-reviewer-architecture`, `pr-review-chair`, `review-brief` |
| Known traps | `trap-drafter` |
| PDQC | `inspector-contract-consistency`, `inspector-error-edge`, `inspector-documentation`, `inspector-maintainability-debt`, `inspector-operability`, `qa-chair` |

### Examples

[Unedited reports](examples/) from running the workflows on well-known open-source projects:

- **PDQC on [healthchecks](https://github.com/healthchecks/healthchecks):** 25 standing findings and 1 verified blocker. It also shows a false positive retracted in the open rather than removed.
- **Review council on [wagtail#14411](https://github.com/wagtail/wagtail/pull/14411):** three lenses and a reconciled verdict.

### Troubleshooting

| Symptom | Fix |
|---|---|
| ASDLC isn't under **Discover** in the desktop app | Add the repository as a marketplace first; see [Customize → Plugins](#claude-desktop-app-customize--plugins). |
| The app refuses the repository | Your organization restricts marketplaces. Ask an Owner to allow `mumerfarooq-con/asdlc-tools`. |
| `Permission denied (publickey)` or another clone error | Add the marketplace with the HTTPS URL, or set `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1`. |
| `git` not found | Install Git, open a new terminal, and check `git --version`. |
| Commands are missing after an update | Run `/plugin marketplace update asdlc-tools`, then `/reload-plugins`. |
| `/asdlc:jira-run` says there is no config | Run `/asdlc:jira-setup` from the repo root. |
| `/asdlc:jira-run` says it is in a git worktree, or finds no config in one | Run from the main checkout; commit `.asdlc/jira.conf`. |
| `/asdlc:jira-run` says an older asdlc run holds the repo lock (exit 17) | A 1.12.x run is still going, or crashed. Let it finish, or run `run-state.sh force-unlock` yourself; then update asdlc in every session. See [Recovering a crashed run](plugins/asdlc/jira/README.md#recovering-a-crashed-run). |
| A session on asdlc 1.12.x says the repo is locked by "asdlc 1.13.0 or later" | Update asdlc in that session: every session in a checkout must run 1.13.0 or later. |
| A plan is reported "claimed by <label>" and no session is running | On the same machine a dead claim is taken over by the next run. A claim from another host needs `plan-state.sh force-release <ID>`, run by you. |
| `/asdlc:jira-run` reports `not staged` (`stage` exit 23) or `must still work: MSW FAIL …` | A "Must still work" item has no named test, a failing one, or the plan lists fewer `Example:` lines than the ticket. Fix the named rows, or add the lines and re-approve; a plan that was executing before 1.22.0 has no table, so run `/asdlc:jira-run` again. See [Must still work](plugins/asdlc/jira/README.md#must-still-work-since-1220). |

## Contributing and releases

See [CONTRIBUTING.md](CONTRIBUTING.md) for the local test loop, validation and the release process. Changes are listed in [CHANGELOG.md](CHANGELOG.md) for ASDLC and [plugins/ovo/CHANGELOG.md](plugins/ovo/CHANGELOG.md) for Ovo. Each plugin has its own version and tags, and releases follow [semantic versioning](https://semver.org/).

Licensed under the [MIT License](LICENSE).
