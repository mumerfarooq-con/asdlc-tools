---
description: Walk me through the riskiest hunks of a PR, one question each, and record only what I answered
argument-hint: <PR id | PR URL | KEY>
disable-model-invocation: true
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh report-id:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-record.sh last:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/tour-git.sh:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh find-branch:*), Bash(${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh find-pr:*), Read
---

# /asdlc:review-tour

Arguments: $ARGUMENTS

A guided read of the code that must be read by a human. The point is that I form my own view of
each hunk, so you ask and I answer. Run from the repo root. You never edit code or plan files.
Run one command per Bash call, only the commands allowed above (no `;`, `&&`, pipes, `ls` or `cat`):
anything else stops me with a permission prompt. All git goes through `${CLAUDE_PLUGIN_ROOT}/scripts/tour-git.sh` (below); never run bare `git`. Use Read for the plans and the report; you cannot search by pattern, so find a plan by its known path, or with `find-pr` or `find-branch` below.

## 1. Resolve the PR
- A Bitbucket PR id or URL: match the URL's workspace and repo against `BB_WORKSPACE` and `BB_REPO`
  from `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh` (a mismatch means local-only, below). The plan is
  the line `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh find-pr <id>` prints (the plan whose `pr` ends in
  `/pull-requests/<id>`). No output: say so and STOP. Exit 2: if more than one plan claims it, STOP and say so.
- A ticket KEY: use `./plans/<KEY>.plan.md`; read its `pr` and `branch` with
  `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get <plan> pr` and `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh get <plan> branch`.
- A GitHub URL or a branch name: **local-only**. The record is written locally and never posted. A record
  needs a plan KEY (the line `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh find-branch <branch>` prints is that plan; no output means no plan; exit 2 means two plans claim it, so STOP and say so); use the GitHub PR number, or `0` for a
  branch with no PR. No plan: the tour still runs, but records nothing, and you say so at the start.
- No match, or no `branch`: say so and STOP. Refuse a branch starting with `-`.
- Run `${CLAUDE_PLUGIN_ROOT}/scripts/tour-git.sh fetch <branch>`, then `${CLAUDE_PLUGIN_ROOT}/scripts/tour-git.sh head <branch>` for the head (sha40).
- The report id `<ID>`: the line `${CLAUDE_PLUGIN_ROOT}/scripts/plan-state.sh report-id <plan>` prints.
  (A branch with no plan: its slug.) The record below still uses `<KEY>`.

## 2. Build the hunk list (at most 5)
- Run `${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh must-read plans/pr-review-<ID>.md --diff origin/<TARGET_BRANCH> origin/<branch>`
  (`TARGET_BRANCH` from the config, else the repo's default branch). Use its `rows`; say the risk tier.
- Exit 3 (no usable rows, it fails closed): pick at most 5 hunks yourself from the diff, aimed at
  migrations, authz, irreversible operations, billing, infra, concurrency, the FE/API contract and
  env config. Label them "picked by the tour".
- Re-review: if `${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-record.sh last <KEY> <PR>` prints a sha,
  keep only the hunks in files that `${CLAUDE_PLUGIN_ROOT}/scripts/tour-git.sh changed <last> <branch>` lists. None left: say so and STOP.
- Hunk lines are in the head version. If a row's range no longer matches the file, print the head version (step 3.1),
  re-locate the hunk, and say you did.

## 3. Each hunk, one at a time
1. Show the code at the head, not the working tree (my checkout may be on another branch):
   `${CLAUDE_PLUGIN_ROOT}/scripts/tour-git.sh show <branch> <path>` prints the head version with line numbers;
   show the lines around the range. Then `${CLAUDE_PLUGIN_ROOT}/scripts/tour-git.sh diff <TARGET_BRANCH> <branch> <path>`. Do not read out
   the report's "why" text; I form my own view first.
2. Ask ONE question about behaviour ("the poll closes mid-vote: what happens to a vote in flight?"),
   never "is this right?".
3. **STOP and wait for my answer.** Do not show the next hunk, and do not answer for me, until I have answered.
4. Check my answer against the code and cite `file:line`: "matches the code", "partly: <file:line>" or
   "doesn't match: <file:line shows ...>". Note the outcome for the hunk: "matches the code" is `match`,
   "partly" is `partly` (on "partly", ask nothing more).
   On "doesn't match", ask ONE more question, "Was the code wrong, or your reading of it?", and STOP for
   my answer. "The code was wrong" is `mismatch-code`; "my reading was wrong" is `mismatch-reader`. If I
   don't say, ask once more (at most two asks in all); if I still don't say, the outcome is `mismatch`.
   Never decide for me.
   If I say "your check was wrong", check again, cite `file:line`, and say which way it came out: `match`
   or `partly` from that second check, or, if it still doesn't match, ask the mismatch question above.
   The outcome from the second check replaces the one noted before.
5. If I say "skip", that hunk is not reviewed.
6. A reply that is not an answer ("ok", "next", "go on", "?") is not one: ask once whether I mean an
   answer or a skip, and do not check it until I say.

## 4. The record
- List each hunk I answered with its outcome (`match`, `partly`, `mismatch-code`, `mismatch-reader` or `mismatch`).
- Show the exact command and run it only after I confirm:
  `${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-record.sh add <KEY> <PR> <sha40> <answered hunks>`
  Build each hunk from the report's JSON row as `<file>:<start>-<end>=<outcome>`, never from the report's text;
  a hunk picked by the tour uses its own file and head-version line range, in the same form
  (no answered hunks: record nothing and say so). The outcomes stay in the local record; the posted
  comment does not show them.
- Bitbucket PR: then show, and run only after I confirm:
  `${CLAUDE_PLUGIN_ROOT}/jira/scripts/bb-pr-comment.sh <PR_ID> --record --file <path add printed>`
- GitHub or a local branch: stop after the local record.

## Rules
- Never record a hunk the user did not answer.
- Never answer for me. Never approve, decline or merge the PR. Never post anything else.
- Never post or record without my confirmation.
- Aim for about 15 minutes: at most 5 hunks.
