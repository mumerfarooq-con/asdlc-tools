---
description: After a PR merges, move its ticket to Testing, clean up its worktree and branch, and list its test databases to drop
argument-hint: "[PR ids or ticket keys] [what to do next, e.g. 'then run jira-run']"
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh slice:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh find-branch:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh find-pr:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh cleanup-plan:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh gc), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh trap-hint:*)
---

# /asdlc:merged

Arguments: $ARGUMENTS

Post-merge closeout for the PR(s) I just merged. Typing `/asdlc:merged` means "PR merged, move its ticket to Testing, clean up". Numbers in the arguments are PR ids, `PROJ-123`-style words are ticket keys, and any other text is a follow-up to do after the closeout (for example `then run jira-run` or `proceed with slice 2`).

Treat the checkout as **shared**: I and other sessions switch branches and merge PRs between turns. Re-read state in the same command that acts on it. Every step checks before it acts, so running this twice for the same PR is safe and the second run reports "nothing to do".

Never: `git stash`, `git worktree remove` (with or without `--force`: `run-state.sh cleanup-plan` removes a plan worktree, only when it is clean), `git push --force`, `run-state.sh gc --remove`, drop a database, merge a PR, delete a remote branch, or move a ticket anywhere but Testing, unless I say so in this conversation.

## 1. Confirm the merge

**Bitbucket remote:** take `<ws>/<repo>` from `git remote get-url origin`, authenticate with `Authorization: Bearer $BITBUCKET_TOKEN` (with `BB_AUTH=basic` in the project config, `-u "$BITBUCKET_EMAIL:$BITBUCKET_TOKEN"`), and keep the token out of all output.
- **PR id given:** `GET https://api.bitbucket.org/2.0/repositories/<ws>/<repo>/pullrequests/<id>` → `state`, `merge_commit.hash`, `source.branch.name`, `source.commit.hash` (the merged head; Bitbucket gives a short hash), `destination.branch.name`, `title`, `updated_on`.
- **Ticket key given, or nothing:** find the PR by source branch (the branch named with the key, or the current branch) with `q=source.branch.name="<branch>"`, newest first. `plan-state.sh find-branch <branch>` and `find-pr <id>` map between a branch or PR and its plan.

**GitHub remote:** `gh pr view <id or branch> --json state,mergeCommit,headRefName,headRefOid,baseRefName,title,updatedAt`.

A mistyped id (an extra digit) returns 404 or an unrelated PR: look for the PR among recently merged ones whose title or branch carries the ticket key, and say which PR you picked.

If the PR is not merged, stop: report its state and last update time. The host can lag a minute behind the merge button, so I may just retry.

Then `git fetch -q --prune origin` and check `git merge-base --is-ancestor <merge sha> origin/<dest>`.

Done when you can name, per PR: merge sha, merged head sha, source branch, destination branch, and ticket key(s) (none for a docs-only PR).

## 2. Ticket → Testing

Only when the project has a Jira config (`${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh STATUS_TESTING` prints a status). Without one, skip this step and say so.

Ticket keys come from the branch name and the PR title; one PR can close several tickets. A PR without a key (a docs-only follow-up) has nothing to move: say so.

Skip a ticket when:
- **More slices to come:** find its plan with `plan-state.sh find-branch <branch>` or `find-pr <id>` (from a worktree they also look in the main checkout's `plans/`), then run `plan-state.sh slice <the path printed>`. `SLICE k/n` with k < n → the ticket stays In Progress; the next slice starts with `/asdlc:jira-run`.
- **More than one plan claims it:** `find-branch`/`find-pr` exit 2 (two different plans carry it, or another refusal such as a symlinked plans/ or a bad branch or PR id; relay the error line; a plan tracked in git and present in both the worktree and the main checkout counts once). Do not move the ticket. Report "<KEY>: not moved — more than one plan claims this PR", naming the plans (the error line lists their file names), and say to fix the plans' branch or pr headers, or move it yourself.
- **No plan found from a worktree:** `find-branch`/`find-pr` exit 3 (a linked worktree, no plan in either place). Do not move the ticket: I can't tell if more slices remain. Report "<KEY>: not moved — run from a worktree and no plan was found, so I can't tell if more slices remain; run /asdlc:merged from the main checkout, or move it yourself". From the main checkout, a PR with no plan moves as before.
- **A paired PR is still open:** the same fix went to two branches (a hotfix to a release branch and its twin to the main line, same branch slug) and only one has merged. Move the ticket once, and remind me to merge the other.

Jira's on-merge automation may or may not have moved the ticket already, so never assume either way. Move it with `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-transition.sh <KEY> :testing`: it reads the status first and prints `already in` when there is nothing to do. When `jira-conf.sh JIRA_TRANSPORT` is `mcp`, use the MCP form described in `/asdlc:jira-run` ("Jira over MCP", Transition), including its read-back of the status (`--verify-args`, then `--verify-from-mcp`): report the move only on `MOVED`. On `NOT MOVED` (exit 3) report "not moved" with the status and never repeat the move: the transition call was made, and Jira automation may have moved the ticket on. Fall back to the REST form only when MCP is unavailable or a call failed before the transition call. The REST form reads the status back too; its exit 3 is also reported as "not moved". If the script lists the available transitions and exits 1 (the ticket is in To Do, Done or another status with no path to Testing), don't force it: report the status.

Done when each ticket is reported as moved, already there, not moved (with its status), or skipped with the reason.

## 2b. Trap suggestion

Only when the project has a Jira config (as in step 2). For each ticket key of a merged PR, run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-context.sh trap-hint <KEY>`. It reads only the ticket that `/asdlc:jira-run` saved under `plans/<KEY>/raw/`, with no network, and prints at most one line:
- `TRAP <KEY> cause <CAUSE>`: the ticket is a bug with a "caused by" link. Add this line to the report, with the full merge sha from step 1: `<KEY>: a bug with a "caused by" link. To record the lesson, run /asdlc:jira-trap <KEY> --fix <merge sha>`. The cause comes from the link, so the command has no `--cause`.
- `TRAP <KEY> recorded <T-n>`: add `<KEY>: already in the known-traps file as <T-n>; no suggestion`.
- Nothing: no line. The ticket is not a bug, has no cause link, or was not saved (the bug was not built with `/asdlc:jira-run`).

This is a suggestion: never run /asdlc:jira-trap (a person runs it). Never read the saved ticket files yourself.

Done when each ticket key has been checked, and each `TRAP` line is in the report.

## 3. Clean up the merged branch

Run for each merged source branch.

1. **The plan's cleanup:** find the plan as step 2 does (`plan-state.sh find-branch <branch>` or `find-pr <id>`; it prints the plan's path). Then run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh cleanup-plan <the path printed>` from the main checkout, after the ticket step and before the branch is deleted. It clears the plan's test env file, removes the plan's `WORKTREE_LINKS` links and its worktree (only when clean, never `--force`; the branch stays for step 3), reaps a dead claim on the plan, and prints the test database names the run used. Relay every line it prints:
   - `cleared …`, `removed link …`, `removed worktree …`, `reaped claim …`, `released claim …`: done; one line in the report. `kept claim <ID>: this session holds it …` → say so in the report; nothing to do unless that build is over.
   - `test database to drop: <name>` and `test database suffix: <suffix>`: asdlc never drops a database. List them in the report as "to drop by hand", with any other test database whose name ends with the suffix.
   - Exit 12, `kept dirty worktree <wt>: …` → the worktree has changes (or a real file where a link was, or a test env file that was not cleared). Report the line and the files (`git -C <wt> status --porcelain`); never remove it yourself. Keep the branch too (step 3: git refuses to delete a branch checked out in a worktree). Exit 12 with only `kept test env file <path>: …` (no worktree, or legacy mode) → report that line; the rest was done.
   - Exit 10 → another Claude Code session holds the plan: nothing was done. Report its message, and keep the branch.
   - Exit 2 → relay the message and keep the branch. A plan that is not `done` or `waiting` (failed, skipped, blocked) keeps its worktree for me: say that `run-state.sh gc` lists it. A `waiting` plan that records no `pr` is refused too (no PR of it can have merged): report it for me (its message says how to record the PR).
   - Never remove the worktree this command is running in (the current directory is inside it): `cleanup-plan` refuses it (exit 2). Report it, and tell me to run `/asdlc:merged` from the main checkout.
   - No plan (`find-branch`/`find-pr` exit 1, 2 or 3): skip `cleanup-plan` and say why. A worktree that still has the branch checked out (`git worktree list --porcelain`) is reported and left for me.
2. **Main checkout on the merged branch** (`# LEGACY(1.13/1.14):` only a plan started under asdlc 1.13 or 1.14, which built in the main checkout; `cleanup-plan` prints `legacy mode: …` for it; since 1.15.0 the main checkout never switches to a plan's branch): with no tracked changes, `git switch <dest>` and `git merge --ff-only origin/<dest>`. With tracked changes, leave it and report.
3. **Local branch:** delete it with `git branch -D <branch>` (plain `-d` refuses when it compares against a HEAD that lacks the merge) when either holds:
   - `git merge-base --is-ancestor <branch> origin/<dest>` (a merge commit or fast-forward);
   - `git rev-parse <branch>` starts with the PR's merged head sha (a squash or rebase merge, where the branch's commits never reach `<dest>`).

   Otherwise keep it: it has commits the PR didn't merge. Show `git log --oneline <merged head sha>..<branch>` (or `origin/<dest>..<branch>` when the host gave no head sha).
4. **Remote branch:** `git ls-remote --heads origin <branch>`. The host usually closed it on merge. If it's still there, report it and offer to delete.
5. **Per-branch local resources:** the test databases `cleanup-plan` printed, and any containers or caches created for this ticket or worktree, named the way the repo's CLAUDE.md, test settings or test runner name them (usually after the ticket number, the worktree directory or the test database suffix). List them for me to remove by hand; never drop a database or remove a container yourself.
6. **Local `<dest>` ref:** if a clean checkout has it checked out, `git -C <that checkout> merge --ff-only origin/<dest>`. If none has it checked out, `git fetch -q origin <dest>:<dest>`.
7. **Dependencies:** if the merge changed a lockfile or dependency manifest (`git diff --name-only <merge sha>^1 <merge sha>`), say so, and sync the shared environment only the way the repo's docs or memory describe, dry-run first. A plain sync in a checkout that is behind `<dest>` can uninstall packages.
8. **Leftovers:** run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/run-state.sh gc` (exactly that, read-only) and relay its findings (`orphan-worktree …`, `dirty-worktree …`, `dead-claim …`, and the rest), if any. Suggest I look at them; removing one is `run-state.sh gc --remove <kind> <target>`, which only I run.

Done when `git worktree list` and `git branch --list <branch>` no longer show the branch, or the report says why one is kept.

## 4. Ripple effects

- **Open PRs now in conflict:** for each other open PR into `<dest>` updated in the last 30 days (older ones are parked; ignore them), run `git merge-tree --write-tree --name-only origin/<dest> origin/<its branch>`; a non-zero exit means a conflict. List each conflicting PR with its files; shared status or changelog lines are the usual clash. Resolve only when I ask: then merge `origin/<dest>` into that branch, keep both sides' lines, run its targeted tests, and ask before pushing.
- **Docs that track the ticket:** search the repo's guides and status docs for the ticket key or the PR id. Where a line still says the work is open, pending or unmerged, update it to merged with the merge sha. If the repo publishes that doc somewhere (its CLAUDE.md says where), republish it to the same place.
- **Memory:** if a memory tracks this ticket or feature, record the merge there (PR, merge sha, ticket status).
- **Deploy notes:** from the merge diff, name new database migrations (they run on the next deploy of `<dest>`). From the PR description and the spec, copy any post-deploy checks or deploy prerequisites. Don't watch a pipeline unless I ask.

## 5. Follow-up

Do whatever else the arguments or my message asked for (for example `/asdlc:jira-run`, the next slice, or a guide for another team) after the closeout.

## 6. Report

Keep it short: one line per ticket (`PROJ-123 → Testing (moved)` / `(already there)` / `(skipped: slice 1/2)`), the step 2b lines (a trap suggestion or "already in the known-traps file"), if any, one line for the cleanup (worktree, branch, `<dest>` at `<sha>`), one line "to drop by hand:" with the test database names `cleanup-plan` printed, then only what needs me: anything kept and why, `gc` findings, conflicting PRs, a paired PR to merge, post-deploy checks. When everything was clean, the whole report is three lines.
