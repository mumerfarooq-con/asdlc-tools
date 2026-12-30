---
description: Branch, commit and push this session's work; add "pr" to also open the PR
argument-hint: "[pr] [ticket key or branch hint]"
disable-model-invocation: true
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh:*)
---

# /asdlc:ship

Arguments: $ARGUMENTS

Ship the work from this conversation: branch, commit, push, and open a PR when the arguments contain `pr` (or my message asked for one). Typing `/asdlc:ship` is my explicit instruction to commit and push, which satisfies any repo rule that requires one. Any other text in the arguments is a hint for the ticket key or branch name.

Treat the checkout as a **shared checkout**: I and other sessions switch branches, merge PRs, and edit files in it between turns. Facts from earlier turns are stale. Re-read state in the same command that acts on it.

## 1. Snapshot

Run in one command from the repo root:

```bash
git fetch -q origin; git branch --show-current; git rev-parse --short HEAD; git status --short
git remote get-url origin
git log --no-merges --format='%s' -12
git branch -a --sort=-committerdate --format='%(refname:short)' | head -15
"${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh" TARGET_BRANCH 2>/dev/null
for b in $(git for-each-ref --format='%(refname:lstrip=3)' refs/remotes/origin | grep -vx HEAD); do echo "$(git log "origin/$b" --since=60.days --merges -i --grep='pull request' --oneline | wc -l) $b"; done | sort -rn | head -3
```

**Base**, in order: a base branch named in the repo's CLAUDE.md or memory; else `TARGET_BRANCH` from the project's `.asdlc/jira.conf` (the `jira-conf.sh` line; it prints nothing without a config); else the top line of the last loop (the branch that receives the most PR merges).

Done when you can name: the current branch, the base, the commit and branch-name conventions, and which changed files are this session's work. When the conversation does not show who made a change (a fresh session, or edits you don't recognise), list those files and ask me once which to include.

## 2. Branch

- On the base branch or detached HEAD: `git switch -c <name>` (it carries the working changes). Build `<name>` from the recent branch names: their prefix set (`feature/`, `fix/`, `feat/`, `docs/`, `chore/`), the ticket key from the arguments or the conversation (e.g. `PROJ-123`), then a short kebab slug.
- On a branch that belongs to this work: stay on it.
- On a branch that belongs to other work: stop and ask me where this work goes.

## 3. Stage and commit

Stage this session's files by explicit path. Leave every other change in place, unstaged, and list it in the report.

Write the message in the style of the recent subjects (for example `PROJ-123: send one retry reminder` or `fix(billing): send one retry reminder`). Add a body only when the why isn't obvious. End with the commit attribution trailer from this session's instructions.

If a pre-commit hook fails, fix the cause, re-stage, and make a new commit with the hooks running.

Done when `git log -1 --stat` shows exactly the intended files. Record that commit's sha as the **reviewed sha**.

## 4. Push

Run in one command: `git branch --show-current`, then `git log --oneline <reviewed sha>..HEAD`, which must print nothing, then `git push -u origin <branch>`. If HEAD has moved past the reviewed sha, stop: show the extra commits and get my go-ahead.

If the push is rejected as non-fast-forward, show `git log --oneline HEAD..origin/<branch>` (often a "merge base into branch" made on the PR page), merge `origin/<branch>` in, and push again. Force-push only when I say so in this conversation.

Done when `git rev-parse HEAD` equals `git rev-parse origin/<branch>`.

## 5. PR (only with `pr`)

Write the title from the ticket key and summary. The description covers what changed, why, and how it was tested (commands run this session and their results). Use the headings `## Why`, `## What changed` and `## How it was tested`, as `/asdlc:jira-run` does (pr-description.sh repeats these headings: change both together). End it with the PR attribution line from this session's instructions.

**GitHub remote:** `gh pr view <branch>` first. If a PR exists, the push already updated it. Otherwise `gh pr create --base <base> --head <branch> --title ... --body-file <file>`.

**Bitbucket remote:** take `<ws>/<repo>` from the remote URL. Authenticate with `Authorization: Bearer $BITBUCKET_TOKEN` (with `BB_AUTH=basic` in the project config, `-u "$BITBUCKET_EMAIL:$BITBUCKET_TOKEN"` instead) and keep the token value out of all output.

```bash
SCRATCH=<session scratchpad dir>; branch=<branch>; base=<base>; title=<title>; desc=<description>
slug=$(git remote get-url origin | sed -E 's#.*bitbucket\.org[:/]##; s#\.git$##')
api="https://api.bitbucket.org/2.0/repositories/$slug/pullrequests"
auth="Authorization: Bearer $BITBUCKET_TOKEN"
existing() { curl -sG -H "$auth" "$api" --data-urlencode "q=source.branch.name=\"$branch\" AND state=\"OPEN\"" | jq -r '.values[]? | "\(.id) \(.links.html.href)"'; }
existing    # a hit means the PR exists and the push updated it
jq -n --arg t "$title" --arg d "$desc" --arg s "$branch" --arg b "$base" \
  '{title:$t, description:$d, source:{branch:{name:$s}}, destination:{branch:{name:$b}}, close_source_branch:true}' > "$SCRATCH/pr.json"
curl -s -X POST -H "$auth" -H 'Content-Type: application/json' "$api" -d @"$SCRATCH/pr.json" -o "$SCRATCH/pr-resp.json" -w '%{http_code}\n'
existing    # the PR URL comes from this GET, not from parsing the create response
```

If the create call returns 401, 403 or 404 (the token can't reach this repo), give me the prefilled link `https://bitbucket.org/<slug>/pull-requests/new?source=<branch>&dest=<base>` instead.

Done when a GET returns the PR URL, or I have the prefilled link.

## 6. Report

Report the branch, the reviewed sha, the base, and the PR URL, plus any files left unstaged and why. The run ends at an open PR. Merging is my click; after it, `/asdlc:merged` closes the ticket and cleans up.
