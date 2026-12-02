---
description: Review a PR (GitHub or Bitbucket) — single reviewer by default, or a 3-panelist council with --council
argument-hint: <pr-number | pr-url | branch> [base-branch] [--council] [--contract <path>]... [--id <name>]
---

You are coordinating a PR review for: $ARGUMENTS

Parse arguments:
- A GitHub URL → **GitHub mode**. A Bitbucket URL → **Bitbucket mode**. A bare number → detect the provider from `git remote get-url origin` (github.com → GitHub mode, bitbucket.org → Bitbucket mode; ask the user if neither). A branch name → **local mode** (second token = base branch, defaulting to the repo's default branch).
- `--id <name>` (`[A-Za-z0-9._-]+`; refuse anything else) → use `<name>` as the id/slug in every report path below and pass it to each agent. Without it, the id or slug is the PR number or branch slug, as before.
- `--contract <path>` (repeatable) → a contract source (a spec, PRD or contract doc) for the reviewers. Check every path BEFORE any agent runs, by its text only, and refuse the whole command, naming the path, unless it matches `^[A-Za-z0-9._/-]+$`, is not absolute, has no `..` segment and does not start with `-`. Anything else (spaces, quotes, `$`, backticks, `;`, `|`, a newline) is refused. Do not open the files yourself, by any tool or command: a contract path may be a ticket context file, and this session must not load ticket text. Pass the accepted paths unchanged to every agent you invoke: the solo reviewer, and all three council panelists. The agents read them (at the merge base, through git) and report a missing source as a scope line, never as a finding. The chair gets nothing new: it reads the panelists' reports.
- `--council` present → **Council mode** (3 panelists + chair). Absent → **Solo mode** (single `pr-reviewer`).

## Preflight
- GitHub mode: confirm `gh` is authenticated (`gh auth status`). If not, tell the user to run `gh auth login`, and offer local mode.
- Bitbucket mode (a PR URL, or a PR number on a bitbucket.org remote) needs a Bitbucket MCP server with pull-request tools. If `ASDLC_BB_MCP_SERVER` is set in the user's environment, only that server's tools count; if it is unset, any connected server's do. A connected server is not enough: the claude.ai Atlassian connector has Jira and Confluence tools and no pull-request tool. Before starting, look for a pull-request tool (one that gets a PR or its diff) among the MCP tools available to you, deferred ones included. If there is none, say: "Reviewing a Bitbucket PR by URL or number needs a Bitbucket MCP server with pull-request tools; the claude.ai Atlassian connector has none. If you have such a server, connect it with `/mcp`. Otherwise review the PR's source branch (shown on the PR page): `/asdlc:review-pr <branch> <base>`." Then offer local mode, and start no reviewer. A disconnected server shows no tools, so this message covers that case too.
- Local mode: `git rev-parse --verify` the branch and base; try `origin/<branch>` after a fetch if missing; ask the user if still missing.

## Solo mode (default — cheap, for routine PRs)
1. Invoke `pr-reviewer` with the PR id/URL and provider mode, or branch + base, plus each `--contract` path.
2. Relay verdict, severity counts, report path and the risk tier from its `## Human must read` section.
3. Continue to "Handle verdict".

## Council mode (--council — for critical / high-risk PRs)
1. Invoke these THREE panelists IN PARALLEL, each with the same PR id/URL and provider mode, or branch + base, plus each `--contract` path:
   - `pr-reviewer-security`
   - `pr-reviewer-architecture`
   - `pr-reviewer-correctness`
   Each writes its own lens report to `./plans/pr-review-<id-or-slug>.<lens>.md`. Do not review code yourself.
2. After all three return, invoke `pr-review-chair` with the same id/slug. The chair reads the three reports, reconciles them, and writes the canonical `./plans/pr-review-<id-or-slug>.md`.
3. Relay the chair's authoritative verdict, must-fix count, canonical report path, top 3 must-fixes and the risk tier from its `## Human must read` section.
4. Continue to "Handle verdict" using the CHAIR's verdict (panelist verdicts are inputs, not the decision).
   The chair returns `REQUEST_CHANGES` for a standing BLOCKER, and also for a confirmed floored MAJOR (`[T1]`, `[T3]`, `[T4]`, `[T8]`, `[contract: …]`, `[contract-edit: …]`, or a `[P…]` item marked `(floor: MAJOR)`). Other MAJORs still allow `APPROVE`.

## Handle verdict
- `REQUEST_CHANGES`: ask the user what to do —
  - fix findings now via `prd-executor` (must-fixes first; in council mode re-run only the chair after fixes unless a fix changed scope enough to warrant re-running a panelist — max 2 cycles, then escalate), or
  - post findings as comments on the PR (GitHub: `gh pr comment`; Bitbucket: MCP) — ONLY with explicit user approval, comment-posting only, never approve/decline/merge, or
  - leave the report local.
- `APPROVE`: list remaining MAJOR/MINOR notes. Offer (don't do) posting an approval summary.

## Rules
- Never modify code in this session; route fixes through `prd-executor` only with explicit user approval.
- Never perform any provider write action (comment, review, approve, decline, merge — GitHub or Bitbucket) without the user approving that specific action here.
- Council mode costs ~4x solo in tokens (3 fresh-context panelists + chair). Use it for high-stakes PRs; solo is fine for routine ones.
