# ASDLC

Agentic SDLC workflows for Claude Code. ASDLC takes a spec or a Jira ticket, writes a reviewed plan, builds it once you approve it, reviews the pull request, and checks the whole codebase before release. Specialised subagents do the work, and nothing runs without your approval.

## Use it

| Command | What it does |
|---|---|
| `/asdlc:implement-prd <prd>` | Plans, builds, reviews and tests a spec. On its own it stops for your approval after planning; given a plan file, it runs it once approved. `--pipeline` builds without stopping for approval. Each task's tests are compared with a baseline taken before the build, and UI tasks are checked with screenshots. |
| `/asdlc:plan approve <ID>` | Approves a plan, after checking that it is complete. Only you can run it. `replan` and `validate` are also available. |
| `/asdlc:jira-run` | Builds the Jira tickets whose plans you approved, opens a Bitbucket PR for each and reviews it, then plans your new tickets. |
| `/asdlc:jira-setup` | Sets up `/asdlc:jira-run` in a repository. |
| `/asdlc:jira-trap <BUG>` | After an escaped bug, drafts a known-traps entry and a guard test, shows them, and writes the entry only after you say yes. Only you can run it. |
| `/asdlc:review-pr <pr>` | Reviews a GitHub or Bitbucket PR, or a local branch. With no flag it picks one reviewer, or the security depth (the security lens, then the reviewer) when the change touches security-relevant code. `--solo`, `--security` or `--council` (a security, correctness and architecture panel with a chair) chooses. `--brief` writes a reviewer brief after an approval, with or without Jira. `--tests` runs the PR's tests in a separate tree and gives the reviewers the results; it asks you once first; a headless run (the replay harness) can pass `--tests-consent <head sha>` instead, and a wrong sha means code only. |
| `/asdlc:review-tour <PR>` | Walks you through the riskiest hunks of a PR, one question each, and records what you answered, with an outcome per hunk. Never approves or merges. |
| `/asdlc:ship [pr]` | Branches, commits and pushes the session's work, and opens the PR with `pr`. Only you can run it. |
| `/asdlc:merged [PR]` | After a merge: moves the ticket to Testing and removes the branch's worktree, local branch and test databases. |
| `/asdlc:pdqc` | Runs a pre-delivery quality check across the whole codebase and produces findings and remediation work items. |

ASDLC is built for Claude Code: the terminal, an IDE, or the desktop app's Code tab. Its workflows run shell scripts and `git` in your repository. In regular chat, commands load only as skills, and the subagents are ignored.

**Test commands and permissions.** In a worktree, the build's tester and `/asdlc:review-pr --tests` run each test command as `cd '<tree>' && <cmd>`. Claude Code checks each part of a compound command on its own, and a `cd` inside the project needs no permission, so a rule for the command alone covers it: for example `Bash(npm test:*)` or `Bash(python -m pytest:*)`. A rule that holds `&&` never matches.

## Data

- Plans, reviews and reports are written to your repository (`plans/`, `prds/`), and so are test baselines and UI screenshots (`plans/<ID>/`).
- Plan claims and run registrations (`plans/<ID>/.run.lock`, `plans/.runs/`) record the Claude Code session id, its process id and start time, the machine's host name and a hashed machine id, so sessions sharing a checkout don't build the same plan. Since 1.16.0 the record keeps only `machine_h`: the first 32 hex digits of the SHA-256 of `asdlc-machine:` followed by the macOS IOPlatformUUID or Linux `/etc/machine-id`, never the raw id. A record written by 1.14 or 1.15 still holds the raw id under `machine`; it is read and compared with the raw id, and the next rewrite of the record replaces it with `machine_h`.
- The Jira workflow reads and writes Jira through the Atlassian MCP connector when it is connected, else through the Jira Cloud API with a token from your shell environment. Bitbucket Cloud is called through its API with a token (a Bitbucket MCP server is an opt-in alternative). The Jira token, when used, is sent only to your configured Jira URL.
- Over MCP, a plugin hook captures the response of the Jira (and, if enabled, Bitbucket) tool call into `plans/` and shows the model only a receipt, so ticket text does not enter the orchestrating model's context. The hook does nothing unless a script has opened a request, and it never receives other MCP servers' calls.
- Planning a Jira ticket downloads its description, comments, parent ticket and linked tickets' titles, and its raster image attachments (png, jpeg, gif, webp, within size caps), into `plans/<KEY>/`. Keep `plans/` out of git; `jira-setup` warns if it isn't ignored.
- `/asdlc:review-pr` reads PRs through the `gh` CLI or a Bitbucket MCP server with pull-request tools (the claude.ai Atlassian connector has none), or reviews a local branch with `git`.
- `/asdlc:ship` pushes to your git remote and opens the PR on GitHub (through `gh`) or Bitbucket (through its API). `/asdlc:merged` reads the PR's state from the same host.
- The plugin sends nothing anywhere else.

Full documentation: https://github.com/mumerfarooq-con/asdlc-tools
