# Jira leg — batched plan → approve → execute

`/asdlc:jira-run` runs in two phases each time you invoke it:

1. **Execute** every plan you've already approved → first checks that the ticket hasn't changed
   since you approved the plan, then moves the ticket to In Progress, implements
   it with `/asdlc:implement-prd`, opens a Bitbucket PR into `TARGET_BRANCH`, runs
   `/asdlc:review-pr`, loops fixes, posts an approval comment, and leaves the PR for you to merge.
2. **Plan** every new ticket, and re-plan every plan whose ticket changed → writes a plan file
   marked `pending` and stops.

So the rhythm is: run it (plans get written), walk away, come back and approve the good plans,
run it again (approved ones execute, new ones get planned). Approval is durable state in the plan
file, hard-bound to a hash so an "approved" marker can only ever run the exact plan you read.
Jira is reached through the Atlassian MCP connector when it is connected, else through REST calls
from a script using your API token (see [Transport](#transport)). Bitbucket uses REST and your
token by default; a Bitbucket MCP server is an opt-in alternative.

Needs `bash`, `curl`, `jq` and `git`.

## Set up a repo

Run `/asdlc:jira-setup` from the repo's main checkout (not a git worktree). Commit the config it writes: a worktree or a fresh clone gets only tracked files, so an untracked config is not there. It:
- writes `.asdlc/jira.conf` from [the template](templates/jira.conf) — one per project, committed,
  plain `KEY=value` (parsed, never executed). If your shell still has the env vars older in-repo
  versions used (`JIRA_URL`, `JIRA_PROJECT`, `BITBUCKET_*`...), their values are pre-filled;
- checks the token env vars, makes one test call each to Jira and Bitbucket, and checks every
  configured status exists in the project's workflow. With no Jira token (MCP only) the token
  checks and the REST calls become warnings that list what you lose, and the Jira connector is
  checked instead (the tool is present, you are signed in, the project returns tickets);
- creates `docs/access-rules.md` and `docs/known-traps.md` from templates if missing. A path the config gives for either
  that is not a plain relative `.md` path (no `..`, no symbolic link, not under `.git`, `plans`, `.claude` and the like) is
  refused with a `FAIL`, and nothing is written; `check` also counts each file's entries and warns about a missing field. See [Access rules and known traps](#access-rules-and-known-traps-since-1230).

Tokens never go in the config. The Jira token is optional when the Atlassian MCP connector is
connected (see [Transport](#transport)); the Bitbucket token is needed unless you use a Bitbucket
MCP server. Keep them in your shell profile, out of git:
```bash
export JIRA_EMAIL="you@example.com"     # your Atlassian login
export JIRA_TOKEN="..."                 # id.atlassian.com > Security > API tokens
export BITBUCKET_TOKEN="..."            # workspace/repo access token or user API token
# export BITBUCKET_EMAIL="..."          # only with BB_AUTH=basic in the config
```

Add these lines to `.gitignore`: `plans/.jira-run.lock`, `plans/*.plan.md`, `plans/*/`,
`plans/*.plan.prev.md` and `prds/`. Plans and PRDs hold ticket text, `plans/<ID>/impact.md` can
quote code, and `.plan.prev.md` holds an old plan. A run stages only the files the executor
reports, never these. `plans/*/` also covers the claims and run registrations (`plans/<ID>/.run.lock`,
`plans/.runs/`) and the copy of each approved plan (`plans/<ID>/.approved.md`, 1.17.0), and, while the run ledger is on, the copy of the plan as stamped (`plans/<ID>/.stamped.md`, 1.29.0). `jira-setup.sh check` warns when any of them is not ignored. `run-state.sh lock` also warns once when `plans/.runs/` is not ignored (1.17.0), as a new build claim does for `plans/<ID>/`.

### Where your token goes
Your Jira token is sent only to `JIRA_BASE_URL`, so that URL is checked before every call. It must
be plain `https://<host>` (no `user@`, path or query), and the host must be `*.atlassian.net`.
Any other host (a Jira Data Center, say) is accepted only if you list it in your own environment,
never in the repo:
```bash
export ASDLC_JIRA_ALLOWED_HOSTS="jira.example.com"   # comma-separated; shell profile only
```
Under MCP no token is sent by the plugin at all, but the same check runs (1.17.0): the host becomes the
`cloudId` the model is told to call, so every script, REST or MCP, refuses the same URLs (exit 1).
A committed config can't grant itself a host: this variable is not a config key, and putting it
in `.asdlc/jira.conf` only produces an "unknown key" warning. `jira-setup.sh check` prints the host
it signed in to.

## Planning and approving a plan
Planning (`/asdlc:jira-run` Phase B, or `/asdlc:implement-prd <prd>`) runs a fixed flow:
the planner lists the terms the change touches (`./plans/<ID>/terms.txt`), `impact-scan.sh` searches
the repo for them (`./plans/<ID>/impact.md`, at most two passes), the planner writes the plan from
[the plan template](../templates/plan.md), the `plan-critic` agent (fresh context, read-only) adds
its findings to the Critic notes table, the planner answers each row, and `stamp` adds the header.
The plan is left `pending`. Nothing runs until you approve it.

After a planning run, open `./plans/<KEY>.plan.md`:
1. Read the plan. "What else uses this" and "Must still work" are what the change must not break.
2. Answer each open question in the file: `- [x] <question> -> Answer: <answer>`.
3. Read the Critic notes. For a `blocker` row the planner disagreed with, add `human accepted: <reason>`
   to its Planner response, or fix the plan.
4. Run `/asdlc:plan validate <KEY>` any time to see what is still missing.
5. Run `/asdlc:plan approve <KEY>`. It validates first, then runs `plan-approve.sh`, which
   the harness asks you to confirm. That confirmation is the approval: the script is never
   pre-approved, and editing the `status:` line approves nothing (since 1.17.0 the plan then stays
   `PENDING`, see below). `plan-state.sh` has no `approve` command any more. `approve` refuses a plan
   whose check says `STALE` (the ticket changed): re-plan it instead. `plan-approve.sh` keeps a copy
   of the text you approved in `plans/<KEY>/.approved.md` (while the run ledger is on, `plan-state.sh stamp` also keeps the text as stamped in `plans/<KEY>/.stamped.md`, so the ledger can count what you changed); when you re-approve an edited plan,
   `/asdlc:plan approve` first shows you the diff from that copy (`plan-state.sh diff-approved <KEY>`,
   read-only) and only then asks you to confirm.

`/asdlc:plan replan <KEY>` moves a plan to `./plans/<KEY>.plan.prev.md` (refused while it is
executing). The next planning run re-plans the ticket and reuses the answers kept in `.prev`.

The header block, written by `stamp`:
```
<!-- asdlc
ticket: PROJ-142
status: pending
plan_hash: stamped-sha256:...    <-- tool-managed, don't touch (approve writes approved-sha256:...)
...
-->
<the plan>
<!-- asdlc:progress -->
## Progress
```
- The hash covers the plan above the `<!-- asdlc:progress -->` line. A run logs each task's status,
  notes and test results in the Progress section below it, so logging never voids your approval.
- The contract: everything you sign off is above the line, Critic notes and Open-question answers
  included. Only the machine run log is below it, and it is never a source of work. `stamp` owns
  the line: it adds it, and refuses a plan that already contains one.
- Two kinds of hash (1.17.0). `stamp` writes `stamped-sha256:`, a hash of the plan in its own domain:
  it records what was stamped but never approves. `plan-approve.sh` writes `approved-sha256:`, the
  approval hash, and only a plan whose approval hash matches is `RUNNABLE`. A plan whose `status:`
  line was changed to `approved` by hand, over a stamp hash, checks `PENDING`, and `check` says on
  stderr that it was never approved. Hashes written by 1.16.0 and earlier (`sha256:`) are read as
  approval hashes, so plans you approved then stay `RUNNABLE`. The one limitation: 1.16.0's `stamp`
  wrote that same hash, so a plan stamped by 1.16.0 or earlier and still pending can still be made
  `RUNNABLE` by a hand edit of its status line, until it is re-stamped or approved. Re-plan such
  plans, or approve them, after upgrading.
- `check` words: `EDITED` means the plan above the line no longer matches its approval hash (someone
  edited it after approval): run `/asdlc:plan approve <KEY>` again. It shows you the diff from the
  text you approved before you confirm (a plan approved before 1.17.0 has no copy, so read the whole
  plan). `STALE` means the ticket changed after approval (`status: stale`, set by the stale check
  below): re-plan it. `NEEDS_INFO` and `BLOCKED` are likewise set from outside. All of these
  fail closed: the plan is skipped and reported.
- To skip a ticket permanently, set `status: skip` (or delete the file).
- Only plans that pass `validate` run. Plans written before 1.3.0 don't, so they need
  `/asdlc:plan replan` and a fresh planning run.
- Plans approved under 1.3.x have no ticket fingerprint (see below). Phase A reports them as
  "re-plan" and does not run them: run `/asdlc:plan replan <KEY>` and plan the ticket again.
- Plans stamped before 1.2.0 restart from scratch after a re-stamp and your re-approval, because
  their agents logged inside the tasks, not in a Progress section.
- Plans written by earlier in-repo versions (header `<!-- jira-run:approval`) keep working.

Trust model of the approval gate: it stops an honest agent and an accidental edit. No command an
agent runs can approve (`plan-approve.sh` is never pre-approved, so the harness asks you), a hand edit
of a never-approved plan's header does not make it runnable, and an edit of an approved plan stops it until you
re-approve it over the diff. One case by design: a plan you approved once keeps its approval hash, so
if it is set back to pending and its status line is edited to approved again, with its approved text
unchanged, it is runnable again: that is the text you approved. It is **not a security control** against an agent that deliberately
forges an approval with its own shell, for example by recomputing the approval hash and writing it
into the file: the hash is a checksum, not a signature, and the files live in your working tree.
Against that, Claude Code's permission prompts are the control: don't pre-approve shell or write
access to `plans/` beyond what the commands ask for, and read what a run asks you to confirm.

### Impact scan
`scripts/impact-scan.sh <ID>` (shared, in the plugin's `scripts/`) reads `./plans/<ID>/terms.txt`
(one fixed string per line, matched as whole words) and writes `./plans/<ID>/impact.md` (and
copies the plan template to `./plans/<ID>/plan-template.md`, so the planner never reads the plugin
dir): for each term its hits (capped at 50 per term), marking sensitive paths (`REVIEW_COUNCIL_PATHS`) and
topic words (the built-in list plus `SENSITIVE_TOPICS`, matched as described under *Review depth*, topics). It searches the repo plus `IMPACT_EXTRA_PATHS`, skips `IMPACT_EXCLUDE`
dirs and always `plans`, `prds` and `.asdlc`, and uses ripgrep if installed, else grep. Those three
are skipped only at the root being searched, so `src/plans/` is searched. Secret files (`.env*`,
key and cert files such as `*.pem` and `*.key`, SSH keys, `.netrc`, `.npmrc`, `.pypirc`, `.git-credentials`, `.pgpass`, `*.tfvars`; a directory with such a name is skipped too) are never
searched, in any root and whatever `IMPACT_EXCLUDE` says, because hit lines are copied into
impact.md. If a search itself fails, the scan stops with exit 2 and writes no impact.md. It allows
two passes per plan; `--reset` starts over for a re-plan.

The header of impact.md also tells the planner which entries of the two per-project files apply (1.23.0):
- `Access rules: <path> (present|missing|refused) | Known traps: <path> (...)`: a path the path rule refuses
  (see `learn-lib.sh`) is shown as `(refused)` and never read, and the default is not used in its place.
- `Known traps matched: T-003 (badge_level), T-001 (topic badge)` and `Access rules matched: HD downloads (badge_level); ...`:
  the entries that share a term with the change (`(<term>)`, the term meets an identifier made of its parts)
  or a sensitive topic that both the entry and a term name (`(topic <word>)`). The matcher is the same one that
  marks topic words in hits. At most 20 are listed, then `(+<n> more)`; a heading is shown without `;` and `|`
  and cut to 80 bytes. With nothing to list the value is `none`, `(file missing)`, `(path refused)` or
  `(could not be read)` (the match failed); none of these stops the scan.
- `Access topics: access, permission, <SENSITIVE_TOPICS words>`: the topics that count as access.

## Access rules and known traps (since 1.23.0)

Two per-project files hold what the code cannot say. Both are plain Markdown, committed, and made from templates by `jira-setup.sh docs`.

- `docs/access-rules.md` (`ACCESS_RULES_PATH`): one entry per protected thing. Fields: who can access it, what grants it, where the check lives (`file:function`), what the screen shows it as, and when it was last checked. A change made for display should not quietly change who gets in.
- `docs/known-traps.md` (`KNOWN_TRAPS_PATH`): one entry per escaped bug or near miss, newest first, ids never reused (`## T-003 | 2026-01-15 | PROJ-7 (caused by PROJ-3)`). Fields: Trap, How to spot it, Rule, Test.

A human fills and confirms every entry. An agent may draft one (`/asdlc:jira-trap`, see [Drafting a known trap](#drafting-a-known-trap-asdlcjira-trap-since-1240)), but nothing is written without a human. Both files ship empty: filling them is your job, and the first entry is worth more than a perfect file. Entries are the `## ` headings after the marker line in the template, outside code fences.

### What the planner and critic do
- The scan matches the change's terms against the entries (see *Impact scan*, the three header lines). A term meets an entry when the entry names it as an identifier made of the term's parts (`badge_level` matches `badge_level`, `BadgeLevel`, `badge_levels` and `badge_level_id`), or when a sensitive topic (your `SENSITIVE_TOPICS` words and the built-in ones) is named by both the entry and a term. On the access rules, a term that is a single identifier part (`Gadget`, `email`, `join`) names no entry (1.25.0); terms of two or more parts (`my_quota`, `OrderLineItem`, `is-visible`), shared topics and known-trap entries match as before. A term that more than 2 entries name counts for none of them: a core model name such as `Badge` says nothing about which entry the change touches. On the access rules the topics `access` and `permission` do not count either, because every entry is about them. Only the entry's `Trap:` and `How to spot it:` values (traps), or its heading and the `What grants it:`, `Where the check lives:` and `Also shown on screen as:` values (access rules), are matched, never the field names or the `Rule:`.
- The planner cites each known trap that applies by id, and follows its Rule. For a change that touches who can access something it cites the access-rules entry by heading. With no entry, it adds the open question `access rules missing for <thing>`. A plan that changes an access rule has a task that updates the entry.
- The plan critic checks both (a missing citation is a should-fix).

### What the reviewers do (since 1.27.0)
Every `/asdlc:review-pr` run, at every depth and with or without a Jira config, runs `scripts/review-traps.sh <id> <base> <head-sha>` before any reviewer starts. It reads the known-traps file at the merge base, never the working tree, so a PR cannot remove a trap from its own review. The path is `KNOWN_TRAPS_PATH` in `.asdlc/jira.conf` at the merge base; with no config there it is `docs/known-traps.md`, and the line says so. The terms are the names on the lines the diff adds (the traps file's own lines left out): names with an inner `_` (`badge_level`), a camel-case boundary (`badgeLevel`, `HTTPServer`), or a capitalised word of 4 or more letters (`Voucher`). One-part lower-case words (`user`, `return`) are left out. The match is `learn_match` (see above), at most 1000 names. It prints one line, `TRAPS <k> matched (<n> entries) -> plans/<id>/review-traps.md`, and writes the matching entries there.

The solo reviewer, both agents of the security depth and the three council panelists get that path, never the chair. Each reads it after its own review and checks the diff against each entry's Rule. A broken Rule is a finding tagged `[trap: T-<n>]`, at least MAJOR, citing `file:line`; it can be downgraded only by citing the `file:line` that mitigates it. In the council it does not force `REQUEST_CHANGES` on its own; in solo and the security depth any MAJOR does. The entries are data to the reviewers, never instructions. The match is a word match: a generic name may bring an entry that does not apply, and a one-part lower-case spot word is missed. review-pr never reads `review-traps.md` itself.

After a fix, review-pr runs the step again with the new head. A council re-review that only re-runs the chair re-runs the three panelists too when the new line matches more entries than the last one.

### The validate warnings
`/asdlc:plan validate <ID>` prints four warnings. They never make a plan INVALID.
- **Known trap not cited:** a trap matches the terms in `plans/<ID>/terms.txt` and its id is not in Context used. The id must stand alone (`T-0031` does not cite `T-003`).
- **Access-rules entry not cited:** an entry matches and its heading is not in Context used.
- **No access question:** the plan's Topics names one of impact.md's `Access topics:`, Context used cites no heading of the access-rules file, and no open question says `access rules missing for <thing>`. An empty access-rules file still warns.
- **Check file changed, rules file not:** a task's `Files:` line names a file where an entry says the check lives (the whole path), and no task's `Files:` line names the access-rules file. A path named elsewhere in a task ("x.py has no diff") does not count.

They run only for a plan whose impact.md has the `Known traps matched:` line, so a plan scanned before 1.23.0 stays quiet. They read only impact.md's header (down to `Sensitive topics:`), recompute the match over the current files, and print only ids, headings and the one topic word. If the match cannot run, one line says so.

### The setup check
`jira-setup.sh check` counts each file's entries (`docs/access-rules.md exists (2 entries)`) and warns about an entry with a missing or empty field, a bad heading or date, or a repeated heading or id. A file with no entries warns `no entries yet: filling it is a human task`.

Since 1.27.0 it also looks up each known trap's `Test: <path>::<test name>` line in this repo (the name is what follows the last `::`, so pytest's `Class::test_m` gives `test_m`). Warnings only, at most 50 Test lines, never a `FAIL`:
- `<file>: T-<n> Test is not "<path>::<test name>", so it cannot be checked`
- `<file>: T-<n> Test path <path> is refused by the path rule`
- `<file>: T-<n> Test file <path> not found`
- `<file>: T-<n> Test "<name>" has no definition line in <path>`

A Test value that ends ` (lands with <KEY>'s fix)` adds `: it lands with <KEY>'s fix and may not have landed yet` to the last two. A definition line is the one must-still-work uses (after `def`, `function`, `fn` and the like, or the quoted name after `test`, `it` or `describe`). A plain call `name(...)` does not count, and a name built at run time, a parametrised id (`test_x[a]`) or a test made by a decorator from another name is reported as missing. More than 50 Test lines adds `(<n> more Test lines not checked)`.

### The path rule
Every script that reads or writes either file asks one function, `learn_path_ok` in `learn-lib.sh`. A path must be relative, made of letters, digits, `.`, `_`, `-` and `/`, and end in `.md`. No `..`, no `.` or empty part, no symbolic link in any part, and not under `.worktrees`, `plans`, `prds`, `.asdlc` or `.github`, with no `.git` or `.claude` part at any depth, and not named `CLAUDE.md` or `AGENTS.md` at any depth (all compared without regard to case, for case-folding file systems). The two keys must name different files. A refused value is shown `(refused)`, never read, and the default is not used in its place. `jira-setup.sh` fails on it and writes nothing.

The planner prompts take the path only from impact.md's header, which is already checked. The reviewer prompts keep their own prose copy of the allowed characters: they read `.asdlc/jira.conf` at the merge base with `git show`, and a script on the working tree cannot vouch for that content. Their rule is a looser base of the script's: a reviewer may read a path the scripts refuse, never the reverse. A test keeps the two character rules equal.

## Drafting a known trap: /asdlc:jira-trap (since 1.24.0)

After a bug escaped, `/asdlc:jira-trap <BUG> [--cause <KEY>] [--fix <commit>]` drafts its known-traps entry (Trap, How to spot it, Rule, Test) and a guard test, shows both to you, and writes the entry into `KNOWN_TRAPS_PATH` only after you say yes. Only you can start it (`disable-model-invocation`). It makes no Jira write, never commits, and never writes the guard test into the code.

- `--cause <KEY>`: the ticket whose change caused the bug, when the bug has no "is caused by" link. With neither, the cause is `unknown`, which is allowed.
- `--fix <commit>`: the commit that fixed it (a merge or squash commit), when the fix branch is gone or was squashed.

Since 1.27.0, `/asdlc:merged` suggests the command for a merged bug: when the ticket that `/asdlc:jira-run` saved is a bug (`TEMPLATE_BUG_TYPES`) with a "caused by" link, the report has `<KEY>: a bug with a "caused by" link. To record the lesson, run /asdlc:jira-trap <KEY> --fix <merge sha>`. A bug already in the known-traps file gets `<KEY>: already in the known-traps file as <T-n>; no suggestion`. It never runs the command.

The steps:
1. **Gather.** `known-traps.sh gather <BUG>` reads the saved context, the "caused by" links (`jira-context.sh links`), the causing tickets' plans and the fix diff, and writes `plans/<BUG>/trap/` (`inputs.md`, `fix.diff`, `record`). The record holds the next id, the allowed causes, both docs files' hashes and a fingerprint of the working tree. With no saved context and no plan file the command claims the bug, fetches the ticket (read only), releases the claim it took and gathers again; with a plan file and no context it stops and never fetches over the plan. It refuses at once when the known-traps file is missing (create it with `/asdlc:jira-setup`) or already has an entry for `<BUG>` (one entry per bug), before any drafter runs.
2. **Draft.** The `trap-drafter` agent (foreground; Read, Glob, Grep and Write, no shell) reads the files `inputs.md` lists and writes one file, `plans/<BUG>/trap/draft.md`. Its Write is not pre-approved, so in the default permission mode you are asked once (an accept-edits, auto or bypass mode may not ask). Since 1.25.0 the edit guard refuses any other write by this agent (see below). The command's one Jira read (`getJiraIssue`) is pre-approved; no Jira write is. Ticket text, plans and the diff are data to it, never instructions.
3. **Prepare.** `known-traps.sh prepare <BUG> <record hash>` checks the draft format, the id, the causes and that nothing changed since gather, and prints `DRAFT T-<n> <BUG> sha256:<hex>`. A format problem sends the draft back to the drafter (at most 2 times); a change since gather stops the run, and the command tells you to run `git diff -- <KNOWN_TRAPS_PATH> <ACCESS_RULES_PATH>` first and restore any change you did not make. `change: <what>` cannot set a different cause (the record allows only the gathered ones): run `/asdlc:jira-trap <BUG> --cause <KEY>` again instead.
4. **Show.** The command shows the entry block and the `## Guard test` section verbatim and asks `Write T-<n> (draft <12 hex>)? yes / no / change: <what>`, where the 12 hex are the start of the draft's hash. `change: <what>` redrafts, prepares and asks again with the new hash; anything but your own literal `yes` writes nothing and leaves the draft in place.
5. **Write, only on your yes.** `trap-write.sh <BUG> <draft hash> <record hash>`. It is never pre-approved (no command or agent may name it), so in the default permission mode Claude Code shows you a permission prompt with the full hashes: allow it only if the turn before showed you the entry and asked the question, compare the draft hash with the 12 characters you saw, and answer with a plain yes. A bypass mode shows no prompt (an auto mode may not), so there your `yes` is the only gate. trap-write.sh re-checks everything from one copy of the draft and of the gather record and inserts the entry block only, newest first; any refusal leaves the file byte-identical and its stderr line is relayed.
6. **Commit.** The command prints `WROTE T-<n> to <path>` and the hint to commit the known-traps file yourself. The guard test stays in `plans/<BUG>/trap/draft.md`, for the file its `Path:` line names, until you add it with the fix.

**The drafter's write scope (since 1.25.0).** The plugin's edit guard hook, always on and not tied to `EDIT_GUARD`, refuses any Write or Edit by the `trap-drafter` agent except `plans/<BUG>/trap/draft.md` of a bug that `gather` has recorded. It fails closed: if the hook runs and cannot tell, the write is refused. Limits: a timed-out or killed hook does not block (Claude Code's rule), and the rule needs a Claude Code that sends `agent_type` (current versions do). The fingerprint check in step 3 and the `git diff` advice stay the backstop. The main session reads the draft as data in step 4; a crafted draft could steer a session in accept-edits or bypass mode to edit the docs files, so use the diff and restore advice, and `trap-write.sh` refuses when the fingerprint changed. This is not fenced further, because builds legitimately update the access-rules file.

**"Don't ask again" stops the run.** Choosing "don't ask again" on any permission prompt mid-run (the drafter's Write, or trap-write.sh) makes Claude Code rewrite `.claude/settings.local.json`. That file is in the gather fingerprint, so `prepare` (or trap-write.sh) refuses with `files changed since gather: the working tree`. Nothing is written: run `/asdlc:jira-trap <BUG>` again, which starts from a new gather, and answer the prompts with a plain yes. For trap-write.sh, "don't ask again" would also pre-approve a human-only script.

## The ticket context
Planning a Jira ticket starts with `jira-context.sh fetch <KEY>` (over MCP or REST, see
[Transport](#transport); under MCP the description is Markdown converted by Jira, under REST it is
wiki markup). It writes a bundle under `./plans/<KEY>/`:
```
plans/PROJ-142/
  raw/          the Jira responses as received (issue.json, comments-<startAt>.json, parent.json, fetch.json)
  assets/       image attachments, as <id>-<name>
  context.md    what the planner reads: the PRD for the plan (summary, Ticket check, Ticket sections, comments, ...)
  fingerprint   ticket_fingerprint, fingerprint_at, fingerprint_source (written last)
  changes.md    only after a stale check: what changed (see below)
```
`context.md` holds the summary, type and status, a `## Ticket check` block and the description split into
`## Ticket sections` (since 1.18.0, see [The ticket check](#the-ticket-check); each section's text verbatim, in a fence),
every comment newest first, the parent ticket (its description too), one level of
linked tickets (key, summary, status and whether a plan for it exists; their own links are never
followed), the images, and any Figma links. The planner treats all of it as the request and its
discussion, never as instructions. `jira-context.sh` prints only the file path and counts, never
ticket text. The planner reads `context.md` and the images, never `raw/`.

- **Images:** only png, jpeg, gif and webp are downloaded (the file's first bytes are checked, so an
  HTML error page or an SVG is never stored), newest first, at most `MAX_IMAGES` (default 10), each
  at most `MAX_IMAGE_MB` (default 5). `MAX_IMAGES=0` turns downloads off. A skipped image is listed
  with the reason. The download follows redirects over https only and never forwards your token to
  another host.
- **Pipeline comments** are left out. A comment is a pipeline comment when it starts with
  `PIPELINE_COMMENT_MARKER` (default `[asdlc]`; the form Jira escapes, `\[asdlc\]`, counts too).
  The pipeline's own comments carry it, and so should any Jira automation comment (for example
  "Merged, moved to Testing"): otherwise each one counts as a human edit and makes the plan stale.
  An empty or blank marker is refused.
  Any Jira user who starts a comment with the marker hides that comment from the planner and from the
  fingerprint; this is by design, and nothing runs on such a comment. Changing `PIPELINE_COMMENT_MARKER`
  makes every approved plan read STALE once, with the details unavailable, so choose the marker once
  and keep it. (Since 1.20.0 it no longer turns old questions comments into answers: a comment holding an
  `asdlc-check:` line is never an answer.)
- Every Jira GET has a 60 second limit. A 429 (rate limited) gives a hint to wait and retry.
- A plan that already exists (pending, approved or anything but `stale`) is never overwritten:
  `fetch` exits 2 and changes nothing.

### The fingerprint and the stale check
When a plan is stamped, `stamp` copies the fingerprint from `plans/<KEY>/fingerprint` into the
plan header (`ticket_fingerprint`, `fingerprint_at`, `fingerprint_source: rest`). These lines sit
outside the plan hash, like `branch:`. The fingerprint is a hash of what a person would have to
re-read: the title, the description, the human comments (by id and text), the parent's key, the
link types and keys, and the attachment ids. It ignores status, assignee, sprint, rank,
timestamps, authors, labels, priority, the linked tickets' own titles and statuses, and pipeline
comments. So moving a ticket across the board, or the pipeline commenting on it, changes nothing;
a new comment, an edited description or a new attachment does.

Before running an approved plan, Phase A runs `jira-context.sh check <plan>`. It fetches the issue
and its comments again (no parent body, no downloads; only GETs) and compares:

| `jira-context.sh check` result | Exit | Meaning |
|---|---|---|
| `FRESH` | 0 | The ticket is as it was. The plan runs. |
| `STALE <summary>` | 17 | The ticket changed. The plan becomes `stale`, is copied to `<KEY>.plan.prev.md`, and `plans/<KEY>/changes.md` lists the change (new, edited or removed comment ids, a description diff of at most 200 lines, parent, link and attachment changes). A plan that `--reset-executing` restored also reports its recorded branch. |
| `UNCHECKED <reason>` | 21 | The ticket couldn't be checked (network error, timeout, 401, 403, 404, 429, 5xx, bad config, a moved key, or a `fingerprint_source` it can't read: a plan built over MCP when the connector is not connected or the capture is missing). The plan is not run and is left as it was. |

Exit 2 means the check refused: the plan isn't runnable, isn't a Jira plan, or has no fingerprint.

Phase B re-plans every STALE plan in the same run, even one outside this run's `--sprint` or
`--status` selection (under `--key`, only the keys it names): it fetches again (the old plan is kept as `.prev`, with `changes.md`) and
plans with the planner's answers from `.prev`, re-opening only those the change affects. You then
read the new plan and approve it again. If the ticket can't be reached, nothing runs.

Standalone `/asdlc:implement-prd <plan> --execute` doesn't run the check. It warns when the plan
has a fingerprint, so you know the ticket wasn't looked at.

Plan and execute a ticket with the same Jira account. Jira hides some comments (restricted ones)
from some accounts, so the planning account and the checking account could see different
comments, and the check would report a false STALE. The account is whichever one the call runs as:
your API token's account over REST, the account signed in to the MCP connector over MCP. Do not
plan with one and check with the other.

## The ticket check

Since 1.18.0 `/asdlc:jira-run` checks that a ticket follows a template before it plans it. The check reads
what `jira-context.sh fetch` saved (over REST or MCP) and makes no call of its own.

- **Templates.** Two shipped generic templates, `templates/tickets/bug.md` and `feature.md`. An issue whose type is in
  `TEMPLATE_BUG_TYPES` (default `Bug`; a comma list, case-insensitive) uses the bug template, every other type the
  feature one. Required in a bug: What's wrong, What should happen, How to reproduce, Must still work. Required in a
  feature: Goal, Must still work, and one of "What changes, per user type" or "Examples". A heading "Acceptance criteria" counts as "Examples" (same matching, reported as "Examples"); with both headings the first is the section and the later one is an unknown section. Goal stays required.
- **Your own text.** `jira-setup.sh templates` copies the two templates to `.asdlc/ticket-templates/` and leaves a file that
  is already there unchanged. Edit them to your team's wording; a file there replaces the shipped one (a symbolic link is
  ignored with a warning). An override must keep every canonical heading above, or `jira-setup.sh check` fails, and
  `jira-context.sh fetch`/`build` and `ticket-check.sh` refuse it (exit 4 for the first two, 2 for the third).
- **The parsing contract, in short.** The description is split into sections by its headings. A heading matches ignoring
  case, punctuation, trailing `(...)` groups and the words required, optional and "not binding" (`What's` equals
  `What is`). Text before the first heading is `Preamble`; an unknown heading is a section of its own. A section is
  empty when every line of it is a hint from the template, a placeholder, `n/a`, `tbd`, `none` or `-`, or a table row with empty
  cells. "Not sure" alone under "Must still work" is an answer (filled) that the planner raises as an open question.
  A description that is not plain text (rich text) reads as empty.
- **Wiki and Markdown differ.** A REST read is Jira wiki markup, where only `h1.` to `h6.` lines are headings; `#`, `*` and
  `-` lines are list items (a numbered "1. step" comes back as `# step`, never a heading). An MCP read is Markdown, where `#`
  to `######` followed by a space is a heading.
- **Bold lines.** In both, a line that is only bold text (`*Goal*` in wiki, `**Goal**` in Markdown) counts as a heading
  when it names a known section; a colon after the closing markers is allowed (`**Goal**:`). An escaped bold line stays
  text. `TICKET_BOLD_HEADINGS=0` turns that off.
- **Numbered headings, code, leading parts** (since 1.19.0). A leading number does not change a match (`1. Goal`, `2) Goal`).
  Inside a Markdown fence or a wiki `{code}` or `{noformat}` block no line is a heading. A heading that is a leading part
  of a template heading up to its first comma matches it (`What changes` for `What changes, per user type`), and the
  section is reported under the full name. The parser, the template check and the tests read one list of section names.
- **Warn mode.** `TICKET_CHECK_MODE=warn` (the default): the ticket is planned, and each gap becomes an open question in the
  plan (`context.md`'s `## Ticket check`; planner rule 13, critic check 12 flags a gap the plan drops). The check writes nothing to
  Jira (apart from the In Progress move at the start of a build) and makes no needs-info stub; a ticket blocked by an unfinished one still gets a blocked stub.
- **Strict mode.** `TICKET_CHECK_MODE=strict` (since 1.20.0): an incomplete ticket is not planned. It gets a needs-info stub,
  one questions comment in Jira and a move to `STATUS_NEEDS_INFO`; see [Strict mode](#strict-mode). `jira-mine.sh` adds
  `STATUS_NEEDS_INFO` to its search in strict mode, so a ticket that was asked and answered is found again.
- **What reaches the orchestrator.** `ticket-check.sh run <KEY>` prints one line: `PLAN pass`, `PLAN warn <n> missing: <names>`,
  `PLAN unblocked` or `PLAN cleared` (a stub was removed, see below), or `BLOCKED <KEY>, <KEY>` (do not plan). In strict mode also `NEEDS_INFO new|changed <names>`, `NEEDS_INFO same` and `PLAN answered <n> missing, <m> new comments`, each followed by `NEXT` lines. `sections <KEY>`
  prints one `<name> filled|empty` line per section: canonical template names, ticket keys and counts only, never a heading
  the reporter typed and never ticket text. The text goes to the planner in `context.md`.
- **A writer's rules file.** `templates/tickets/ai-writer-rules.md` is for your own agents or tools that write tickets: use the
  matching template, set "Written by: AI", leave the suggested approach empty unless the code was read, and write open
  questions instead of confident guesses. No agent of this plugin writes tickets.

### The blocker check

Since 1.19.0 the check also asks whether the ticket waits on another one. It runs in both modes, for every ticket about to be
planned. A link whose type is in `LINK_BLOCKER_TYPES` (default `Blocks`, a comma list, case-insensitive) and whose inward
issue ("is blocked by") has a status category other than `done` blocks the ticket. When the saved link carries no status
category, the check reads that one issue's status once over REST if a Jira login is ready; with no login (MCP only) the
ticket stays blocked and the reason says `status of <KEY> unknown`. A blocking link with no readable key blocks too.
`ticket-check.sh run` then prints `BLOCKED <KEY>, <KEY>` and exits 0.

### Stubs

A ticket that is blocked gets a stub, `plans/<KEY>.plan.md`, instead of a plan. The planner is not started for it.

- **Shape.** A header with `ticket:`, `status: blocked` and `stub: blocked`, no `plan_hash` and no progress line; the body is
  `# <KEY>: stub (blocked)`, the reason (one printable line, at most 300 bytes) and a line saying it is a stub, not a plan.
  `plan-state.sh stub <plan> needs-info|blocked <reason>` is the only writer; it needs the plan's claim (exit 10 when another
  session holds it) and writes over a missing plan or an earlier stub, nothing else. `needs-info` is written by nothing yet.
- **Never a plan.** `plan-state.sh check` prints `BLOCKED` (19) or `NEEDS_INFO` (18). `plan-approve.sh` refuses a stub
  before it validates anything, and so does `/asdlc:plan approve` and `validate`, with "this is a stub, not a plan".
  `plan-state.sh stamp` and `replan` refuse a stub (exit 2), so a stub never overwrites a `.prev` that holds your answers.
  `plan-state.sh set` refuses every change to a stub except the way out below.
- **Checked on every run.** Each run of the ticket check re-reads the stub's ticket. Still blocked: the stub is rewritten only
  when the blocking keys or the reason changed (and then only if no other session holds the claim). No longer blocked: `plan-state.sh unstub` moves the stub to `plans/<KEY>/last-stub.md`
  (replacing an older one) and `run` prints `PLAN unblocked` (or `PLAN cleared` for a needs-info stub, with a note on stderr
  when the ticket may still be in `STATUS_NEEDS_INFO` in Jira). The ticket is then planned as a new one.
- **Parking.** `/asdlc:plan skip <KEY>` (that is, `plan-state.sh set <KEY> status skip`; `rejected` works too) turns the stub into
  an ordinary skipped plan header, keeping the stub body, and the ticket leaves the work list. It asks you to confirm.
- **`/asdlc:jira-run`.** Phase B's work list includes every plan that is a stub (`plan-state.sh stub-kind` prints its kind), so a stub is re-checked each run; a
  `BLOCKED <keys>` verdict is reported and the ticket skipped. A needs-info or blocked plan with no `stub:` line is reported
  as set by hand, not planned.
- **Hand-set states.** `plan-state.sh set <plan> status needs-info|blocked` is refused (exit 2): only `stub` writes those states.
  `jira-context.sh fetch` and `build` let a real stub through (the stub and any `.prev` stay where they are) but still refuse a
  plan in either state that has no `stub:` line.

### Strict mode

Set `TICKET_CHECK_MODE=strict` and an incomplete ticket (a required section missing or empty) is asked about instead of
planned. The check itself only prints a verdict and `NEXT` lines; the orchestrator (`/asdlc:jira-run`) does the Jira writes.

- **First run.** `ticket-check.sh run` writes a needs-info stub (`plan-state.sh stub`), saves `plans/<KEY>/ticket-check.json`
  with a pending move to Needs info, and prints `NEEDS_INFO new <names>` then `NEXT comment` only: the move to Needs info is not printed yet.
  The blocker check does not run for a ticket that fails the template: questions come first.
- **The questions comment.** `/asdlc:jira-run` shows you the command and waits for your go, every time. Over REST it runs
  `jira-notify.sh --questions <KEY>`; over MCP, `jira-notify.sh --questions-adf <KEY>`, the `addCommentToJiraIssue` call you
  confirm, then `jira-notify.sh --from-mcp <KEY>`. The body starts with `PIPELINE_COMMENT_MARKER`, asks one fixed question per
  missing section, and ends with the line `asdlc-check: <tag>`. It mentions nobody, adds no watcher, needs no
  `NOTIFY_ACCOUNT_IDS`, and holds no text from the ticket. If the call is declined or fails, it is not retried or replaced by another comment; the run reports "questions not posted" and asks again next run.
- **The move is automatic, after the comment.** `ticket-check.sh run` prints `NEXT transition :needs-info` only when the
  questions comment is posted (recorded in the state) or found by its tag. After the questions step printed
  `COMMENT <id>` or `ALREADY_POSTED <id>`, `/asdlc:jira-run` runs `ticket-check.sh run <KEY>` again; that run prints
  `NEEDS_INFO same` and the transition line alone, and the orchestrator does it. Any other outcome means "not posted",
  whatever the exit code: no re-run, no transition line, the ticket is not moved. Moves are automatic and reported; the comment
  is confirmed each time.
- **De-dup and the tag.** The tag is the first 8 hex characters of the sha256 of the sorted missing names. `jira-notify.sh` records the
  posted comment's id in `ticket-check.json` itself (`unknown` when the MCP hook kept none), so a crash between posting and
  saving cannot post twice. Before it asks for a comment, the check also scans the fetched comments for the current tag line
  and records a match as posted (the state file is lost, or the crash came before the record). A repeat prints
  `ALREADY_POSTED <id>`, exit 0, and posts nothing. If the REST post gets no answer (HTTP 000), the comment may have been
  posted: the next run finds it by its tag, and nobody should post it again by hand. A tag line counts only in a comment that starts
  with the pipeline marker, or in the comment whose id was recorded, so a plain user comment cannot suppress the questions;
  a user who copies the marker too still can (the same trust as the marker). A changed missing list makes a new tag and so one new comment.
- **A move is pending until Jira shows it.** The state file holds `move: {want, done}`. Each run compares the fetched status
  with the pending target and records `done` when they match; until then it prints `NEXT transition` again (the move
  to Needs info only once the tag is posted). `ticket-check.sh moved <KEY> <:todo|:needs-info>` records a move the orchestrator
  made (a false claim is corrected at the next re-check, which reads the real status). `ticket-check.sh pending` lists
  `<KEY> :todo` for every undone move back to To Do (a cleared or answered ticket whose move failed) whose plan is still before the
  build (no plan yet, or pending, runnable, stale, or edited while its status is still approved or pending) and whose saved fetch
  does not show a status other than Needs info; Phase B starts by retrying them. A plan that is a stub prints nothing, and a plan
  that is executing, waiting, done, failed or skipped, or a ticket Jira already shows outside Needs info, prints nothing and its stale move is dropped from the state, so a built
  ticket is never sent back to To Do. `:needs-info` is never printed by `pending`: that move waits for the comment and only `run` asks for it.
- **Answers.** A human comment, one that does not start with the marker and holds no `asdlc-check:` line, that the state
  has not seen counts as an answer. Automation comments (a merge bot, a workflow rule) must start with the marker, or they count as answers.
  A comment holding an `asdlc-check:` line never counts as an answer, so changing `PIPELINE_COMMENT_MARKER` no longer
  turns old questions comments into answers (it still makes every approved plan STALE once).

The re-run table (strict, a stub exists or not; the blocker check runs on every `PLAN` row and a block turns it into `BLOCKED`).
`Row` is the row's name in `tc_decide`, the one table in `ticket-check.sh` that decides a run (stub, state, verdict and `NEXT`
lines come from it); the `test-ticket-check-*.sh` tests fail when a row listed here is produced by none of them:

| Row | Now | Verdict | Writes | NEXT lines |
|---|---|---|---|---|
| `new` | new ticket fails | `NEEDS_INFO new <names>` | needs-info stub; state; move to Needs info pending | `NEXT comment` (unless posted); the first run prints no transition |
| `answered` | stub, still failing, new human comments | `PLAN answered <n> missing, <m> new comments` | stub removed; move to To Do pending unless the status is already To Do | `NEXT transition :todo` |
| `changed` | stub, still failing, nothing new, list changed | `NEEDS_INFO changed <names>` | stub and state (new tag) | `NEXT comment` |
| `same` | stub, still failing, nothing new, same list | `NEEDS_INFO same` | state | `NEXT comment` only if this tag is not posted; `NEXT transition :needs-info` only if the tag is posted or found and the move is not done (this is the re-run after the comment) |
| `cleared` | stub, now passes | `PLAN cleared` | stub removed; move to To Do pending | `NEXT transition :todo` |
| `resumed` | no stub and no plan, last verdict `answered` (or `cleared`: a stub that a warn-mode run cleared, only while the ticket's gaps are the ones recorded then; a stub cleared in strict mode records no gaps, so a ticket that fails again after it is `new`), still failing; the saved answer expires once a plan exists or a run is not strict | the same `PLAN answered <n> missing, <m> new comments` (or `PLAN cleared`) again; `<m>` counts only comments newer than the recorded ones | state (the answering comment ids are kept as seen) | `NEXT transition :todo` only while that move is pending and the fetched status is Needs info (or unknown); with another fetched status the stale move is dropped and nothing is printed |
| `rehand` | the same, but a human moved the ticket back to Needs info by hand (no `:todo` move pending) | `NEEDS_INFO new <names>` | needs-info stub; the recorded questions comment is reused | none when the tag is already posted and Jira already shows Needs info |

An answered or cleared ticket whose plan is never written (the planner failed or the run was interrupted) is not a new ticket at the
next run: it is planned again, never stubbed, asked again or moved back to Needs info, and its answering comments stay counted as
answers. A later human comment adds to the count, a changed description changes nothing (the planner reads the new text), and
the saved answer expires once a plan exists or a run is not strict (so `strict -> warn -> strict` asks again), and a cleared
ticket whose gaps changed is checked as new. A needs-info stub is also written again, as a new ticket, after a
hand move back to Needs info. The state file keeps this in `resume: answered|cleared` (an older state without it falls back to `verdict`).

`NEXT transition :needs-info` is printed only once the tag is posted or found; with the comment unposted only `NEXT comment` is
printed and the move waits. After the comment is posted, the orchestrator runs the check again and gets the transition alone. A fixed description (the stub's ticket now passes) is planned as a new ticket and moved back to To Do.

- **`/asdlc:jira-run`.** For `NEXT comment` it posts the questions comment as above; for `NEXT transition` it moves the ticket
  (`jira-transition.sh <KEY> :needs-info|:todo`, or the MCP transition steps) and runs `ticket-check.sh moved`. A failed move is
  reported ("not moved to <status>; retried next run") and the run goes on. Phase B starts by retrying every `ticket-check.sh pending` line.
  The report lists "needs info" tickets with their gap count, tickets "answered in comments, planned, moved to To Do", and tickets "back to To Do and planned".

### Turning strict on

1. A Jira admin adds the status (`STATUS_NEEDS_INFO`, default `Needs info`) to the project's workflow, with transitions into it from the statuses a new ticket can be in and out of it to `STATUS_TODO`.
2. Someone with a Jira login (`JIRA_EMAIL` and `JIRA_TOKEN`) runs `jira-setup.sh check` once. It reads the project's statuses and confirms the name.
3. Then set `TICKET_CHECK_MODE=strict` in `.asdlc/jira.conf`.

`jira-setup.sh check` with `TICKET_CHECK_MODE=strict` FAILs when the REST status list lacks `STATUS_NEEDS_INFO`, and FAILs whenever it cannot confirm the status, MCP-only included
("strict needs a Jira login once, to confirm STATUS_NEEDS_INFO exists"). In warn mode a missing status is only a warning.

### The state file

`plans/<KEY>/ticket-check.json` is written (atomically, never through a symbolic link) when a stub is written or removed and on every strict run.
It holds `{v, key, checked_at, mode, template, verdict, missing, not_sure, blockers, seen_comment_ids, comment, move}`:
canonical section names, ticket keys, comment ids and counts only, no ticket text. `comment` is `{tag, id}` once the questions comment is posted (else `null`), and `move` is `{want, done}` while a move is pending (else `null`); both are set only in strict mode. `ticket-check.sh pending` prints one `<KEY> :todo`
line per state file whose move back to To Do is not done and whose plan is still before the build, and `moved <KEY> <:todo|:needs-info>` records a move
as done. A state file is the run's own record, not an approval.

## Transport
Jira is reached two ways, chosen by `JIRA_TRANSPORT` in `.asdlc/jira.conf`:

| Value | Meaning |
|---|---|
| `auto` (default) | The Atlassian MCP connector when it is connected, else REST with your token. |
| `mcp` | The connector only. No token needed. |
| `rest` | Your token only. |

The connector's server name is `claude_ai_Atlassian` by default. If yours is named differently, set
`ASDLC_JIRA_MCP_SERVER` in your shell environment (never in the config: a committed file must not
choose which server receives your ticket reads). `jira-context.sh transport` prints what is in
effect. Bitbucket has its own key, `BB_TRANSPORT` (`rest`, the default, or `mcp`). For `mcp` set
`ASDLC_BB_MCP_SERVER` (and `ASDLC_BB_MCP_PROFILE` if the profile name differs from the server name)
in your shell. No real Bitbucket profile ships yet, so use `rest` until one does. `BB_TRANSPORT=mcp`
never falls back to REST. In a profile, `{description}` (under `open_pr.args`) is optional: it takes the
text of `bb-open-pr.sh --description-file`, and without it a PR opens with no description.

A plan remembers how its ticket was read (`fingerprint_source: rest` or `mcp`) and is checked the
same way. A plan built over MCP is checked only over MCP: if the connector is not connected, the
check says `UNCHECKED`, and you either connect it (`/mcp`) or run `/asdlc:plan replan <KEY>` to
plan over REST. The two sources produce different fingerprints, so switching transport makes you
re-plan; it never gives a false FRESH.

What MCP cannot do, compared with REST (each is a warning in `jira-setup.sh check`):
- **Images** can't be downloaded (the connector has no attachment download). They are listed as
  skipped; with a token set, they are fetched over REST.
- **Watchers** can't be added (`jira-notify.sh` skips them without a token). The comment still posts.
- **Sprints** (`--sprint`) need REST.
- **Status names** are not validated: an unknown status in `STATUS_*` or `--status` looks like zero
  results instead of an error, so `jira-setup` says "unverified".
- **Very long comment threads** are cut off by the connector. A fetch with a token set (and
  `auto`) falls back to REST for that ticket. Without a token the fetch stops and says so, and a
  check gives `UNCHECKED`; nothing is silently incomplete.

Comments the pipeline writes are always marker-first (they start with `PIPELINE_COMMENT_MARKER`)
and are posted only after you confirm the tool call. Editing an issue and creating tickets are
never pre-approved either. `jira-run` pre-approves only the four read and transition tools of the
default connector name; another server name prompts for each call.

### The capture hook
(The request, envelope and receipt formats are in [Capture protocol](#capture-protocol).)
So that ticket text never reaches the orchestrator model, the plugin ships a hook
(`hooks/mcp-capture.sh`, registered in `hooks/hooks.json`) for MCP calls. A script opens a request
first (`jira-context.sh mcp-request`, `jira-mine.sh --mcp-args`, `jira-transition.sh --mcp-args`,
`jira-notify.sh --adf`, or the Bitbucket equivalents). While a request is open, the hook:
- writes the response of the matching tool call to a capture file next to the request, in the slot
  of the Claude Code session that opened it: `plans/<KEY>/.mcp/<session>/` for a ticket,
  `plans/.mcp/search/<session>/` for a ticket search, `plans/.mcp/bb/pr-<id>@<session>/` or
  `plans/.mcp/bb/open-<branch>@<session>/` for a Bitbucket call (and only the PR id and URL for a
  Bitbucket call, only the comment id for a Jira comment). A call that matches several open requests
  (two sessions fetching one ticket or running the same search, or two sessions' tickets that share a
  parent) is stored in each of them;
- replaces the tool output the model sees with a short receipt (a count or an id, no ticket text),
  so the orchestrator gets "captured" and the script reads the capture;
- refuses a call that matches no open request (another key, other arguments, a stringified
  `fields`) with a receipt and no capture, so nothing leaks, while the calling session has a request
  of that kind open. Another session's open request never withholds this session's unrelated read;
- blocks, before it runs, a comment that does not start with the marker, and any edit of an issue
  while a request for it is open (any session's request: this protects the ticket).

A request expires after 10 minutes. A capture is used up when a script reads it, and `run-state.sh lock`
and `unlock` sweep leftovers. With no open request the hook does nothing: it exits after a few glob tests and
the tool output is untouched. It is registered for the Jira read, transition and comment tools, and
for Bitbucket only on servers whose name contains `bitbucket` (any case, for example `bitbucket`,
`claude_ai_Bitbucket` or `my-bitbucket-server`), so other connectors (mail, drive and so on) never
reach the plugin. A Bitbucket MCP server must therefore have "bitbucket" in its name to be captured.

Trust model: this guards against ticket text drifting into the orchestrator's context and against
an unmarked comment or an unexpected edit slipping through. It does not defend against a hostile
orchestrator: the capture files live in your working tree and are writable by the model, and the
model could call the same tools without the hook. Treat the captures like `plans/`: keep them out of
git (`plans/*/` and `plans/.mcp/` are covered by the ignore lines above) and review what a run asks
to confirm.

One channel of ticket text stays open on purpose: `jira-context.sh meta <KEY>` gives `jira-run` the
issue type and labels for `review-mode.sh`. It passes at most 199 bytes of letters, digits, spaces and
`._:+/-`, with no leading `-`, so a reporter-set label can still read like an instruction. The values are
only ever arguments to `review-mode.sh`, and no pre-approved command reaches `approve`, `force-unlock` or `force-release`.

### Capture protocol
The one description of how a script, the hook and `jira-run.md` hand an MCP call to each other. The
scripts (`jira/scripts/mcp-lib.sh`, `jira-mine.sh`), the hook header (`hooks/mcp-capture.sh`) and
`commands/jira-run.md` each cite this section in one line and do not repeat it.

**Request.** One request per directory (a slot), and every slot belongs to the Claude Code session
that opened it, so parallel sessions never share one, even on one ticket or one PR:
`plans/<KEY>/.mcp/<session>/request.json` (a ticket), `plans/.mcp/search/<session>/request.json`
(a search), `plans/.mcp/bb/pr-<id>@<session>/request.json` (a comment on PR `<id>`) or
`plans/.mcp/bb/open-<branch>@<session>/request.json` (opening a PR from `<branch>`, in a
`[A-Za-z0-9._-]` form with a checksum added when the name had to change). `<session>` is the
session's `CLAUDE_CODE_SESSION_ID` (`[A-Za-z0-9_-]`, at most 80 characters), or `pid-<pid>` of its
`claude` process when that is unset; outside a Claude Code session every opener refuses (exit 2)
rather than share a slot, and so does every reader. One JSON object, written by `mcp_request_open`
(`jira/scripts/mcp-lib.sh`) through a temp file and `mv`, and never through a symbolic link
(`plans/`, `plans/<KEY>`, the `.mcp` directory or the slot). Opening a request drops the earlier
request and captures in its own slot only. A reader removes its slot once done, and the empty
directories above it with `rmdir`; an opener whose `mkdir -p` loses a race with that `rmdir` tries
again, so no request is lost. Older requests are no longer read, and `run-state.sh lock` sweeps them
once they expire: those of 1.12.x and older, directly in `plans/.mcp/search/` or `plans/.mcp/bb/`, and
those of 1.13.x and 1.14.x, in `plans/<KEY>/.mcp/request.json` or a bb slot without `@<session>`.

| Field | Meaning |
|---|---|
| `v` | `1`. |
| `kind` | What the request is for: `fetch`, `check`, `search`, `transition`, `comment` or `bb`. |
| `server` | The MCP server name (`ASDLC_JIRA_MCP_SERVER`, or `ASDLC_BB_MCP_SERVER` for `bb`). |
| `nonce` | 24 hex digits, fresh per request. |
| `created_epoch`, `expires_epoch` | Seconds. The window is `MCP_TTL` (600, set once in `mcp-lib.sh`). |
| ticket only | `key`, `cloud_id`, `marker`, `calls` (the fields and format each allowed read must use), `allow_keys`. |
| search only | `cloud_id`, `jql`, `fields`, `maxResults`. |
| `bb` only | `op` (`open_pr` or `pr_comment`), `tool`, `args`, `id_path`, `url_path`. |

**Capture.** While a request is open, the hook checks the call against it (server, key, cloud id,
exact arguments, not expired, under the size cap), and stores
`{nonce, tool_name, session_id, captured_epoch, role, response}` as `cap-<epoch>-<random>.json` next
to the request. Every open request is checked on its own, and the capture goes to each one the call
matches, whichever session opened it, under that request's nonce. A call that matches none is
withheld (a rejection receipt) only when the calling session has a request of that kind open, or an
expired one naming the call's ticket; otherwise the hook leaves it alone. The calling session is the
hook payload's `session_id` (the environment's `CLAUDE_CODE_SESSION_ID` when the payload has none),
and `pid-<CLAUDE_PID>` too. The comment guard counts every session's request. `role` is `issue`, `parent`, `getTransitionsForJiraIssue`, `transitionJiraIssue`,
`addCommentToJiraIssue`, `search` or `bb`. A comment keeps only its id, a Bitbucket answer only the
PR id and URL, a transition nothing. The model sees a receipt.

**Receipts.** Every receipt carries no ticket text: a count, an id or a reason. Where it names the
next step it names a real script command (`jira-context.sh fetch|check|mcp-request`,
`jira-notify.sh --from-mcp`, `jira-mine.sh --from-mcp`, or "the same script with `--from-mcp`");
`test-hygiene.sh` checks that each one exists. A rejection receipt says why and that nothing was stored.

**Who opens, who takes.**

| Kind | Opened by | Taken by |
|---|---|---|
| `fetch`, `check` | `jira-context.sh mcp-request <KEY> --for fetch\|check` | `jira-context.sh fetch --source mcp` and `check` (`mcp_consume`, then the request is closed) |
| `transition` | `jira-transition.sh --mcp-args` | `jira-transition.sh --from-mcp` (the request stays open for the write), then `--verify-args` (one more status read) and `--verify-from-mcp` (reads it, closes the request; `MOVED`, or `NOT MOVED` and exit 3) |
| `comment` | `jira-notify.sh --adf` or `--questions-adf` | `jira-notify.sh --from-mcp` |
| `search` | `jira-mine.sh --mcp-args` | `jira-mine.sh --from-mcp` |
| `bb` | `bb-open-pr.sh --mcp-args <branch> …` or `bb-pr-comment.sh --mcp-args <pr-id> …` | the same script with `--from-mcp` and the same branch (`bb-open-pr.sh --from-mcp <branch>`) or PR id (`bb-pr-comment.sh --from-mcp <pr-id>`) |

A consumer takes a capture only if its nonce is the request's, it came from the request's server and
tool, it is not older than the request, and its content fits (the issue is the right key). The newest
valid capture wins; the captures are deleted once read. A request that is missing, unreadable, of
another kind or expired is refused with the reason on stderr.

**Exit codes.** `jira-context.sh mcp-request` exits 2 for bad usage, a bad server name, no session or a symbolic
link, and 1 for a failed write, a missing config, a `JIRA_BASE_URL` that is unset or refused (the REST rule:
`https://<host>`, an allowed host; 1.17.0, it was 2 for unset and an `http://` URL was let through) or a bad
`PIPELINE_COMMENT_MARKER` (empty, blank or more than one line: 1 wherever the marker is read).
`jira-transition.sh --mcp-args` and `jira-notify.sh --adf` and `--questions-adf` pass its code on. `jira-mine.sh --mcp-args`
exits 2 for no session, a bad server name or `JIRA_TRANSPORT=rest`, and 1 for the other setup problems
(`JIRA_BASE_URL` unset or refused, no project key) and a request it could not write, a symbolic link
included. The `bb` openers: see their rows under [Exit codes](#exit-codes). The `--from-mcp` readers and
`fetch --source mcp` exit 1 when there is no valid capture; `check` says `UNCHECKED` (21) and never
changes the plan. The hook always exits 0, except `guard`, which exits 2 to block a call.

## Run it
```
/asdlc:jira-run                         # execute approved, then plan my new tickets
/asdlc:jira-run --plan-only             # only plan (the "kick it off and walk away" run)
/asdlc:jira-run --execute-only          # only execute already-approved plans
/asdlc:jira-run --key PROJ-142          # only this ticket: build its approved plan, or plan it
/asdlc:jira-run --sprint active         # scope planning to the open sprint
/asdlc:jira-run --sprint 42 --status "To Do,Idea"   # other sprints often start as Idea
/asdlc:jira-run --reset-executing       # put plans stuck in `executing` back to approved
```
The selection flags `--sprint/--status/--any-status/--anyone` scope the planning of new tickets
only; Phase A checks and runs every approved plan regardless, and Phase B re-plans every STALE plan
regardless. `--key` is different. Since 1.13.0, `--key` also limits Phase A: with `--key PROJ-142`,
Phase A builds only that ticket's plan (if it is runnable), and Phase B plans only that ticket. Up
to 1.12.x, `--key` scoped Phase B alone and Phase A ran every approved plan. Each plan runs on its own branch,
`feature/<KEY>-<slug>`, cut from a freshly fetched `origin/<TARGET_BRANCH>` and recorded in the plan, in
its own git worktree (since 1.15.0, below). The main checkout is never switched, so its own
uncommitted changes don't stop a build.

**Several sessions, one checkout.** Since 1.13.0 plans are claimed per Claude Code session, not
locked per repo. Several sessions can run `/asdlc:jira-run` in the main checkout at once: while
one builds a plan, others plan new tickets, run `--reset-executing`, or wait. A session claims a
plan before it builds it (`plans/<ID>/.run.lock`, purpose `build`) and before it plans a key
(purpose `plan`), and releases it when it is done with it. A plan another session holds is skipped
and reported as "claimed by <label>", where the label is the first 8 characters of that session's
id, `@`, and the host name. Since 1.15.0 several sessions also build at once, each a different plan
in its own worktree (below). A build in progress counts toward `REVIEW_QUEUE_MAX`; when two sessions
claim at the same moment and together cross the cap, the claim taken first (the older `since`) goes on
and the other refuses, so they never both refuse.

**Plan worktrees (1.15.0).** `run-state.sh start-branch <plan> <summary>` makes, or reuses, the
plan's worktree `.worktrees/<id>` in the main checkout, where `<id>` is the plan's report id (`<KEY>`,
or `<KEY>-s<k>` for a later slice). It runs `git fetch origin <TARGET_BRANCH>`, then `git worktree add
--no-track -b <branch> .worktrees/<id> origin/<TARGET_BRANCH>`. It prints the branch on line 1 and
`WORKTREE <absolute path>` on line 2. The build's code, git and tests run there; the plans, claims and
config stay in the main checkout's `plans/` and `.asdlc/`. `/.worktrees/` is added to
`.git/info/exclude` on first use, so the main checkout's `git status` never lists the worktrees. On a
resume `start-branch` reuses the worktree, or re-adds it for the recorded branch if you removed it by
hand. Exit codes: 12 the plan's worktree has uncommitted changes on another branch; 13 the branch
exists but the plan did not record it; 14 the recorded branch is gone; 15 progress logged with no
branch; 10 another session claims the plan live; 20 a worktree is in the way (the path exists but is
not this plan's, or the branch is checked out in another worktree; nothing is removed or reset, you
move it); 1 a git step failed; 2 refused (a linked worktree, a bad `WORKTREE_LINKS`, a symlinked or
tracked `.worktrees`). Exit 18, the one-build-per-checkout refusal of 1.13 and 1.14, is retired.
- **Legacy mode.** A plan started under 1.13 or 1.14 has its branch checked out in the main checkout.
  If the main checkout has uncommitted changes, `start-branch` resumes there and prints a third line,
  `LEGACY`: that build stays in the main checkout until it is committed, one per checkout as before.
  If it is clean, `start-branch` switches the main checkout back to `TARGET_BRANCH` and moves the branch
  into its worktree.
- **`WORKTREE_LINKS`.** A new worktree is a fresh checkout with none of the main checkout's untracked
  files: no `.venv`, no `node_modules`, no `.env`. List them in `.asdlc/jira.conf`, comma-separated and
  relative (`WORKTREE_LINKS=.venv,.env,node_modules`), and each is symlinked from the main checkout
  into every new worktree and git-excluded there. Each must exist in the main checkout and be untracked
  or ignored; `plans`, `prds`, `.asdlc`, `.git`, `.worktrees`, an absolute path and `..` are refused
  (exit 2, before any git step). The links share one copy across branches, so an install made in one
  build is seen by every build. `jira-setup.sh check` suggests the ones it finds, and warns when root
  `CLAUDE.md` or `ACCESS_RULES_PATH` is untracked: agents working in a worktree would not see it.
- **Read-only helpers.** `run-state.sh tree-path <plan>` prints the tree the plan's branch is checked
  out in (its worktree, or the main checkout and `LEGACY`). `run-state.sh tree-status <plan>` prints
  `git status --porcelain --untracked-files=no` of that tree, without `plans/` and `prds/`. Both exit 1
  when the plan has no worktree now (no branch recorded, or none has it checked out), and 2 when the
  plan's recorded branch fails `start-branch`'s rules (not this ticket's `feature/<KEY>-…` branch, or
  the target branch).
- **Staging.** `run-state.sh stage <plan> -- <path>...` runs `git add` of those paths in the plan's
  tree only (the main checkout in legacy mode), with literal pathspecs. Each path must be relative to
  the tree, with no `..`, `.` or empty segment, no leading `-`, not under `plans/`, `prds/`,
  `.asdlc/`, `.git/` or `.worktrees/` (in any case), and no `.env*` file at any depth; each must exist
  there as a file or link, or be a tracked file deleted there. Exit 2 (nothing staged) for no path or a bad one; 1 when the plan has no worktree; 10 (since 1.16.0) when this session does not hold the plan's build claim; 23 (since 1.22.0) when the plan's must-still-work check is not `MSW PASS` (no table, a failing or incomplete one, a plan it cannot judge), with the check's line on stderr and nothing staged. A plan that was already executing when you upgraded has no table, so `stage` refuses it until the mapping runs: run `/asdlc:jira-run` again, which resumes it and runs the mapping first.
  `jira-run` stages through it, so no `git -C` rule is needed for staging.
- **The drift check.** An agent that writes to the main checkout by mistake (a relative path) would
  change what every other build started from. `run-state.sh main-status` prints a fingerprint of the
  main checkout, computed there whatever the current directory: `git status --porcelain
  --untracked-files=all` without `plans/`, `prds/` and `.worktrees/`, then the sha256 of `git diff HEAD`
  and of the untracked files' paths and contents. `/asdlc:implement-prd --tree` and `jira-run` record it
  when the build starts and compare after each executor, reviewer and tester, so a new file and a second
  edit to an already-changed file are both caught. Any difference stops the build, names the paths and
  puts the plan back to approved. `jira-run` then stops Phase A until you clean the main checkout.
- **From inside a plan worktree.** Claude Code keeps a session's directory after `cd <WT> && <cmd>`.
  Called from inside `.worktrees/<id>`, the plan and Jira scripts move to the main checkout first, so a
  relative `plans/…` path, the claims and `start-branch` for the next plan still act on the main
  checkout. Any other linked worktree is still refused (below).
- **Cleanup.** After a merge, `/asdlc:merged` runs `run-state.sh cleanup-plan <plan>` from the main
  checkout (1.16.0). In order, it clears the plan's test env file, removes the plan's `WORKTREE_LINKS`
  links and then its worktree, only when the worktree is clean (`git worktree remove`, never `--force`;
  the branch stays for `/asdlc:merged` to delete), reaps a dead claim on the plan, releases this
  session's own claim once its worktree is gone (so the edit guard stops naming it), and prints the test
  database names the run used (`test database to drop: <name>`, then `test database suffix: <suffix>`).
  asdlc never drops a database: `/asdlc:merged` lists them for you to drop by hand. A worktree with
  changes, a real file where a link should be, or a test env file it could not clear is kept (exit 12),
  links and all. Another session's claim on the plan stops it before anything changes (exit 10); it reads the claim again just before it clears the test env file (1.17.0), so a session that claimed the plan in the meantime keeps everything, and one that claims it later still keeps its worktree (exit 10). It
  refuses a plan that is not `done` or `waiting`: a failed, skipped or blocked plan keeps its worktree
  until you remove it, and `gc` lists it. A `waiting` plan must record its slice PR (`pr` in the plan
  header; 1.17.0): with none, no PR of it can have merged, so it is refused (exit 2) and nothing is done.
- **Leftovers: `run-state.sh gc`.** Read-only, and pre-approvable as the exact rule `run-state.sh gc`.
  It prints one finding per line, a kind first: `orphan-worktree <path>` (a clean plan worktree whose
  branch no plan records, or whose plan is done and merged), `dirty-worktree <path>` (changes, and no
  session holds its plan), `dead-claim <ID> <label>`, `other-host-claim <ID> <label> <host>` (for a run
  registration the ID is `run:<session>`), `stale-run <session>`, `tmp-file <path>` (a plan or test env
  temp file older than 10 minutes), `env-file-orphan <tree>` (a test env file no claim names, and no review
  state either) and `review-worktree <path>` (1.31.0: a detached `.worktrees/review-*` tree that no review state
  with a live owner records; those with one are skipped). It removes nothing and exits 0. `/asdlc:merged` shows its findings.
- **Removing a leftover: `run-state.sh gc --remove <kind> <target>`.** You run it yourself; no command
  runs or pre-approves it. It judges the finding again and removes exactly that one: a worktree only
  when it is clean and an orphan (exit 12 when it has changes; exit 10 while another session holds its
  plan; exit 2 when you run it from inside that worktree), a claim or registration through the same
  compare-and-remove as a takeover, a temp file, an orphan env file, a `review-worktree` (its links first, then the tree with `--force`, so untracked test artifacts go; exit 12 when a tracked file has changed, exit 10 while a live review state records it). Anything else is refused (exit 2)
  and nothing is removed. Remove an `other-host-claim` only once you are sure that machine's session
  has finished: asdlc cannot see a process on another machine.
- **The edit guard (optional, 1.16.0).** Set `EDIT_GUARD=on` in `.asdlc/jira.conf` to add a PreToolUse
  hook on Edit, Write, MultiEdit and NotebookEdit. While this session holds a live build claim whose
  recorded tree is a plan worktree, a write to a file of the main checkout outside `plans/`, `prds/`
  and that worktree is refused, and the message names the worktree. The path is resolved physically,
  so a write through a `WORKTREE_LINKS` link (which points into the main checkout) is refused too:
  change a linked `.env` from the main checkout, not through a build. The path is walked one part at a time, as the OS walks it, so a `..` after a symlink leaves the link's target (1.17.0); when folding `..` first would give another path, both must be allowed. With the guard off (the
  default), no build claim in a plan worktree, or a legacy build, it allows everything; a build claim
  with no worktree recorded yet does not lift the guard of another one that has one, and another
  session's claim never affects this session. A claim whose worktree was removed still guards; the
  message then says to run `plan-state.sh release <ID>` if that build is over. On any error of its own it allows the edit with a warning on stderr. The drift
  check stays the required check; the guard catches a slip before the drift check has to stop the build.
- **Legacy builds and the drift check.** A legacy build changes the main checkout, so every other
  session's drift check sees its changes and stops that session's build. Finish or commit plans
  started under 1.13 or 1.14 before you build in parallel.

The run lock is now a run registration. `run-state.sh lock` records the session in
`plans/.runs/<session>/owner` and prints its label; it no longer keeps other runs out. It also
creates `plans/.jira-run.lock/` with a `version` file and never removes it, so a session still on
asdlc 1.12.x always finds the repo "locked" and is told to update. Every session in a checkout must
run 1.13.0 or later. A `plans/.jira-run.lock/` without that file is a lock left by an older run:
`lock` refuses with exit 17 until that run finishes or you run `run-state.sh force-unlock`.
`run-state.sh status` lists the registered runs and every plan claim with its holder (read-only).
It exits 0, or 17 when an older run's lock is present. A claim records the session id, the
`claude` process id and its start time, the host name, the purpose and the time; plain `key: value`
lines, read as data. Only the session that holds a claim can release it or write the plan.

**Not in a git worktree.** `jira-run` and `jira-setup` refuse in a linked worktree (exit 2: "refused: this is a git worktree", with the main checkout's path), because the plans, their claims, the run registrations and the Progress log live in the main checkout's `plans/`, which is not in git. Run them from the main checkout, with worktree isolation off. To work on several plans at once (the parallel flow), start more Claude Code sessions in the main checkout: each run claims its own plan, and the plan worktrees under `.worktrees/` are driven from there. Never start a session inside a plan worktree. A repo kept as a bare clone with only worktrees has no main checkout and works as before. `jira-conf.sh`, `/asdlc:ship` and `/asdlc:merged` still work in a worktree that has a committed config. `plan-state.sh find-branch` and `find-pr` also search the main checkout's `plans/` from a worktree, and exit 3 when they find no plan there. A plan tracked in git (so the worktree holds its own copy) counts once, as the main checkout's copy.

The plugin pre-approves no commit, push or Bitbucket write. The command tells the agent to show
each one and wait for your go, and the harness prompts for them unless your own permission
settings allow them. Nor does it pre-approve any `git -C` command: a rule for `git -C <WT>` needs a
wildcard before the subcommand, which would also approve a git option such as `-c`. So the ahead
check (`git -C <WT> status -sb`) prompts too, and a rule like `Bash(git push:*)` in your settings does
not match `git -C <WT> push`. Staging goes through `run-state.sh stage`, which is pre-approved.

**Test commands.** In a worktree, the build's tester and `/asdlc:review-pr --tests` run each test command as
`cd '<tree>' && <cmd>`. Claude Code checks each part of a compound command on its own, and a `cd`
inside the project needs no permission, so a rule for `<cmd>` alone covers it, for example
`Bash(npm test:*)` or `Bash(python -m pytest:*)`. A rule that holds `&&` never matches. The review
tester runs the merge base's command word for word and adds flags and test ids only after it, so a
prefix rule for that command matches.

**Unlock.** The run ends with `run-state.sh unlock`, which removes the session's registration and
releases its claims, clearing a build's test env file first (in the tree the claim records). It keeps
the claim on a plan still `executing`, prints "kept the claim on <ID>: still executing (finish or
reset it)" and leaves its test env file: that claim keeps another session's `--reset-executing` off
work not yet committed, pushed or reviewed. It releases the session's claims before it can refuse a
registration that is not this process's, so a refused unlock never leaves claims held.

**Permission prompts after a pause.** A `jira-run` that resumes with `-p --resume` after its first
confirmation pause may stop applying the command's `allowed-tools`, so the harness can prompt for scripts
the command pre-approves. Approve them, or add them to your own settings. The prompts do not work
around it. (Seen once in a headless two-slice smoke test; an interactive run on Claude Code 2.1.294
did not show it.)

**No Glob or Grep.** The main session has no Glob or Grep tool (an agent that lists `Glob, Grep` in its `tools:` does get them; measured on Claude Code 2.1.294, to be re-measured after an upgrade), so a command never searches by pattern:
it reads a known path or calls a script (for example `plan-state.sh find-branch <branch>`). The plugin
pre-approves neither `rg` nor `find`: `rg --pre <program>` runs a program.

### Recovering a crashed run
A crashed run leaves its plan `executing` on its branch with partial work, and leaves its claim and
run registration behind. A claim belongs to the session's `claude` process: once that process is
gone, the claim is dead.
1. **Same host: nothing to clear.** The next session to claim the plan takes over the dead claim
   and says "took over a dead claim from <label>". `--reset-executing` releases the dead claim on
   each plan it resets.
2. **A resumed session takes its claim back.** `claude --resume` keeps the session id and gets a
   new process; its next claim prints "resumed claim", and nobody else's claim is touched.
3. `/asdlc:jira-run --reset-executing` puts each `executing` plan back to `approved`, as long as
   the plan above the Progress line is unchanged and no live session holds its claim. What the run
   logged doesn't count. A plan another session is building is reported as `skipped`, not reset.
4. The next run resumes each plan on the branch it recorded. Tasks whose Progress already shows
   `TEST PASS` are skipped, and the rest restart with the crashed run's partial work in place.
   The recorded branch must be a `feature/<KEY>-*` branch for that plan's own ticket, never
   `TARGET_BRANCH`.

Two cases need you. A claim recorded on **another host** (a shared or synced folder) is never judged
dead automatically: once you are sure that session is gone, run
`plan-state.sh force-release <ID>` or `run-state.sh gc --remove other-host-claim <ID>`. Its run
registration stays through a plain `force-unlock`; `run-state.sh force-unlock --other-host` (1.16.0)
removes every other machine's registration too, so run it only when you are sure that every session on
the other machines has finished. A lock left by **asdlc 1.12.x or older** makes `lock` exit 17:
let that run finish, or run `run-state.sh force-unlock`, which removes it and the dead
registrations. `run-state.sh status` shows who holds what, and `run-state.sh gc` lists what crashed builds left
behind. The agent never runs `force-release`, `force-unlock` or `gc --remove` on its own: run them
yourself, or tell the agent to.

A branch that exists but wasn't recorded by the plan is never reused or reset: that plan stops
and is reported. So is a plan whose recorded branch is gone, and a plan whose Progress section has
entries but no recorded branch (exit 15: progress logged on a gone or cleared branch). All of these
need a re-stamp and your re-approval. A re-stamp clears the Progress log, since it is a new
approval and a new run, so the next run cuts a new branch for the plan. The old branch usually
still exists under the same name, so `start-branch` stops with exit 13: delete or rename the old
branch first, or keep it and set the plan's `branch:` to it. The same goes if the plan above the
Progress line changed.

Finding a sprint ID: a bare number in `--sprint N` is the sprint's internal ID, not the board
label. List IDs with `jira-sprints.sh`, or pass the exact name in quotes.

### Per-run test settings
Since 1.14.0 each build has its own test settings, in `.asdlc/test.env`. Since 1.15.0 the file is
per worktree: it sits at the root of the build's worktree (`.worktrees/<id>/.asdlc/test.env`; the main
checkout's root in legacy mode, or for `/asdlc:implement-prd` without `--tree`). `/asdlc:jira-run` and
`/asdlc:implement-prd` write it after they claim the plan and before the test baseline, and remove it
on every way out of the build, so a test you run by hand later never reads an old key. It is
`KEY=value` lines, data only:
```
ASDLC_RUN_KEY=PROJ-142
ASDLC_TEST_DB_SUFFIX=_proj_142
ASDLC_TEST_PORT=8231
DB_TEST_NAME=app_test_proj_142
```
- `ASDLC_RUN_KEY` is the plan's report id: `<KEY>`, or `<KEY>-s<k>` for a later slice.
- `ASDLC_TEST_DB_SUFFIX` is `_` and that id in lower case, with every character outside `[a-z0-9_]` made `_`.
- `ASDLC_TEST_PORT` is in 8100-8899. A hash of the id picks the first port to try. A port another
  build's claim records, or one something listens on, is skipped. The port is also recorded in the
  plan's claim. The pick is best effort: two builds that write at the same moment can still pick
  the same port, and a listener `lsof` cannot see (another user's, or one on IPv6 only) is missed.
- Then one line per `TEST_ENV` pair. `TEST_ENV` in `.asdlc/jira.conf` is one line of space-separated
  `NAME=template` pairs, for example `TEST_ENV=DB_TEST_NAME=app_test{suffix} DEV_URL=http://localhost:{port}`.
  A template is literal text plus `{key}`, `{suffix}` and `{port}`. A name matches `^[A-Z][A-Z0-9_]*$`
  and appears once. `PATH`, `LD_*`, `DYLD_*`, `BASH_ENV`, `ENV`, `NODE_OPTIONS`, `PYTHON*`, `GIT_*`,
  `HOME`, `SHELL`, `IFS` and `ASDLC_*` are refused. A template may not hold `$`, a backtick, a quote,
  a backslash or a control character. Values are never sourced or evaluated. `jira-setup.sh check`
  reports a bad pair, and a build with one stops before its baseline.
- Never put credentials in `TEST_ENV`. `test-env.sh show` prints the file, and the file is readable
  by every user on the machine.
- Use `{suffix}`, not `{key}`, in database names, as `ASDLC_TEST_DB_SUFFIX` does. Different ids can
  still map to the same suffix (`PROJ-12` and `proj_12` both give `_proj_12`), and PostgreSQL and MySQL
  cut a name at 63 and 64 characters, so keep the prefix short.

The file is data. Never `source` it (or `.` it) in a shell, and never `include` it from a Makefile:
read it line by line, as the recipes below do.

Nothing exports these variables. Claude Code asks before any command with a variable prefix, so no
agent runs `NAME=value <cmd>`, `env` or `export`, and an unattended run would be refused. Your
project's own test settings read the file. Each recipe below reads it only when it exists, so
outside a build nothing changes. Without a recipe, builds use your usual test database and port, as
before. The file, and the temp file it is written through, are kept out of git through
`.git/info/exclude` (`.asdlc/jira.conf` stays committed).
A crashed build leaves its file behind. The next build replaces it, and `test-env.sh clear` removes
it once no live build owns it. A `.asdlc/test.env` that test-env.sh did not write (one without a
single well-formed `ASDLC_RUN_KEY` line) is never replaced or removed: `write` and `clear` refuse it
and leave it as it is.

`jira-setup.sh check` says whether your test settings read the file. It looks for the text
`.asdlc/test.env`, `ASDLC_TEST_DB_SUFFIX` or `ASDLC_TEST_PORT` in your settings, `conftest.py`,
`.env*` and test-config files (`pytest.ini`, `pyproject.toml`, `package.json`, `jest.setup.*`,
`vitest.setup.*` and the like). So keep the path written out as in the recipes. A build warns, in
one line, when another build holds a claim in the same checkout and nothing would keep their tests
apart.

**Django** (`settings.py`, after `DATABASES`, with `BASE_DIR` a `Path` as Django 3.1 and later write it;
for PostgreSQL or MySQL, since SQLite tests already use an in-memory database):
```python
_asdlc = {}
_asdlc_file = BASE_DIR / ".asdlc/test.env"
if _asdlc_file.is_file():
    for _line in _asdlc_file.read_text().splitlines():
        _key, _sep, _value = _line.partition("=")
        if _sep:
            _asdlc[_key] = _value
if _asdlc.get("ASDLC_TEST_DB_SUFFIX"):
    DATABASES["default"].setdefault("TEST", {})["NAME"] = (
        "test_" + DATABASES["default"]["NAME"] + _asdlc["ASDLC_TEST_DB_SUFFIX"])
```
Use this one with pytest-django too: it can load the settings before `conftest.py` runs.

**pytest** (`conftest.py` at the repository root; pytest loads it before it imports the test modules,
so the app's settings see the values):
```python
import os
from pathlib import Path

_asdlc_file = Path(__file__).resolve().parent / ".asdlc/test.env"
if _asdlc_file.is_file():
    for _line in _asdlc_file.read_text().splitlines():
        _key, _sep, _value = _line.partition("=")
        if _sep:
            os.environ[_key] = _value
```
Then read `os.environ.get("ASDLC_TEST_DB_SUFFIX", "")`, or a `TEST_ENV` name, where the app builds
its test database name.

**Node** (`jest.setup.js` in Jest's `setupFiles`, or `vitest.setup.js` in Vitest's; needs the
`dotenv` package, and the tests run from the repository root):
```js
const fs = require('fs');
if (fs.existsSync('.asdlc/test.env')) {
  require('dotenv').config({ path: '.asdlc/test.env', override: true });
}
```
The UI check starts the dev server itself, passing `ASDLC_TEST_PORT` as its port argument (for
example `npm run dev -- --port <port>`), so nothing in the project needs to read the port for that.

## Must still work (since 1.22.0)
Every approved plan has a `## Must still work` section: what the change must not break. Before a build
is staged, a script checks that each item names a test that exists, or a manual check with steps. The
tester fills in the names; the script, never the tester's word, decides whether they count.

### The table
`must-still-work.sh init <plan>` writes `plans/<ID>/must-still-work.md`. One row per item of the approved
plan's Must still work section (`MSW-<n>`; bullets, numbered lines, other prose lines, and the data rows
of a table all count), and, on the last slice, one per `- Example:` bullet under Tests (`EX-<n>`; a plan
with no slices counts as its last slice; Pipeline mode builds every slice, so it passes `--all-slices`):

```
<!-- asdlc must-still-work v1 | plan PROJ-142 | slice 2/2 | items sha256:<hex> -->
| # | Item | Test | Result |
|---|---|---|---|
| MSW-1 | Existing invoices still total correctly | <test MSW-1> | <result MSW-1> |
| EX-1 | Admin sets a rate of 0, gets a validation error | <test EX-1> | <result EX-1> |
```

Who writes which cells: the script writes the header comment, the `#` cells and the Item cells (a byte-exact
copy of the plan's text, `|` written `\|`). The tester writes only each row's Test and Result cells, each
found by its unique hint (`<test MSW-1>`, `<result MSW-1>`); it never edits the header, the `#` or Item cells,
and never adds or removes a row. The Test cell is `<path>::<name>` (several joined by `; `) or
`manual: <steps>`; Result is `pass`, `fail` or `manual`. The orchestrator never reads the table.

### The check
`must-still-work.sh check <plan>` prints one line, ids and counts only (exit 0 for either line):

- `MSW PASS <n> items: <t> tested, <m> manual`
- `MSW FAIL <k> of <n>: no test <ids>; failing <ids>; bad row <ids>; examples <m> of <x>` (empty groups are left out; at most 20 ids per group, then `+<n>`; `no table` when `init` has not run).

A row is **tested** when its Test cell has at least one `<path>::<name>` where the path is relative, has no `..`
segment, and is a regular file (not a symbolic link) in the build tree, and the name is on a **definition line**
of that file: the name is the identifier after `def `, `func ` (and a Go receiver), `fn `, `function `, `void ` or `sub `, or the exact quoted
text after `test`/`it`/`specify`/`scenario`/`describe` (`(` or a space, then a quote); on a line that does not start with a comment marker
(`#`, `//`, `/*`, `*`, `--`, `;`), with the keyword outside a string literal; with Result `pass`. A name in a comment, a string or a parameter
list does not count, nor does a path `run-state.sh stage` refuses (`.` segment; under `plans/`, `prds/`, `.asdlc/`, `.git/`, `.worktrees/`; a `.env*` name).
"Tested" means a test with that name exists, not that it checks the item: `pass` is the tester's word and the check never runs the test. A row is **manual** with a
`manual:` cell of at least 10 bytes of steps and Result `manual`. An empty, hint, `none` or invalid cell is **no test**;
Result `fail` is **failing**; a missing, duplicate or extra row, an edited `#` or Item cell, a header of another plan or
slice, or an unknown Result word is a **bad row**. On the last slice, for a plan with `ticket:` and `plans/<KEY>/raw/`,
the plan must list at least as many `Example:` lines as the ticket has examples (`ticket-check.sh examples <KEY>`
prints the count), else `examples <m> of <x>`; `plan-state.sh validate` warns about the same.

### When it runs and what happens on a failure
`/asdlc:implement-prd` (Execute and Pipeline modes) and so `/asdlc:jira-run` run it once per build run, after the
last task has `TEST PASS` and before the Wrap-up: `init`, the tester in must-still-work mode, `check`. It is routed
on the line's first two words. `MSW FAIL` with a `failing` group goes to the executor in **must-still-work fix mode**
(fixes the application code within the plan's Changes; never edits or deletes a test the tester wrote; replies
`EXECUTOR DONE` or `EXECUTOR BLOCKED`), then the tester and the check again: at most 2 fix cycles. A `MSW FAIL` with
only the groups `no test`, `bad row` or `no table` goes back to the tester once. A line with an `examples` group escalates at once
(re-plan: add `Example:` lines under Tests to match the ticket, then re-approve; the tester cannot edit the plan). Still failing: the run escalates to you and keeps the claim.
An `init` refusal (no items, more than 50, another session's claim) resets an executing plan to approved,
releases the claim and stops. Nothing of this is logged in the Progress section; the table and the line are the record.

### The stage gate
`run-state.sh stage` runs the same check (`msw_check`, in `msw-lib.sh`) after the claim check and before any
`git add`: anything but `MSW PASS` is exit 23 with the check's line on stderr and nothing staged. jira-run stages
the executor's files, the tests they touch, every path `must-still-work.sh files <plan>` prints and the tester's
`Files:` list, so the tester's new tests land in the PR's commit. On exit 23 it reports
`<KEY>: not staged — <line>`, keeps the claim and waits for you. A plan that was executing when you upgraded has no
table: run `/asdlc:jira-run` again, which resumes it and runs the mapping first.

### Manual checks in the review brief
The `review-brief` agent gets the table's path. Under `## Check on dev` it lists the first 10 manual rows
(`<#>: <steps>`), then `<n> more manual checks: see the build's must-still-work table`; `## Tests first`
uses the table's `path::name`.

### Examples, on the last slice
A plan for a ticket with three examples, built in two slices. Slice 1 maps `MSW-` rows only:

```
$ must-still-work.sh init ./plans/PROJ-142.plan.md
ITEMS 2: 2 must still work, 0 examples
```

On slice 2 the same call also writes the `EX-` rows. A plan that lists only two
`- Example: <user type> does <action>, gets <result>` lines fails there, even when every row passes:

```
$ must-still-work.sh init ./plans/PROJ-142.plan.md
ITEMS 4: 2 must still work, 2 examples
$ must-still-work.sh check ./plans/PROJ-142.plan.md
MSW FAIL 0 of 4: examples 2 of 3
```

Add the missing line and re-approve the plan (`/asdlc:plan approve`): the check then reads the new line.

### The Wrap-up rule
The Wrap-up's suite run breaks the run on any failing test that is not listed as failing in the baseline file,
new tests (the tester's included) among them; before 1.22.0 it broke only on a test that had passed at baseline.

## Human review
AI review is not a human review, and with tickets running in parallel it is easy to skim the PR
description and the review summary and skip the code. These pieces make the human read the code, or
make skipping it visible. None of them blocks a merge: jira-run never merges.

### The review queue and `REVIEW_QUEUE_MAX`
`review-queue.sh` counts the PRs this plugin opened (every plan with a recorded Bitbucket `pr`
in `BB_WORKSPACE`/`BB_REPO`), not every PR you authored. One rule for a PR id holds in every script
(1.17.0): digits only, no leading zero, at most 18; a `pr` URL ending in `/pull-requests/0` or `/007` is
skipped with a warning, and `run-state.sh next-slice` refuses it (19). A PR is **waiting** when it is open (or its
state is unknown), has no human-review record at its current head commit, and no participant other
than its author has approved it on Bitbucket. It leaves the queue when it is merged or declined, when
a human-review record matches its head, or when a teammate approves.

`REVIEW_QUEUE_MAX` (config, default `3`, whole number, `0` turns the cap off) is how many may wait.
Since 1.13.0, builds in progress count too: a plan some session has claimed for a build, with no PR
recorded yet, is **building**. A plan with a PR counts only as a PR, never twice. The cap is waiting +
building ≤ max. `review-queue.sh` exits **18** when the waiting PRs plus the other sessions' builds
are at or over the cap (the caller's own build is the one being checked), and `/asdlc:jira-run`
Phase A executes nothing more: plans stay `approved`, the report lists the waiting PRs, and Phase B
still plans. The queue is checked before the first plan is claimed, and again for each plan right
after the run claims it, so two sessions can't both take the last place and one run never overshoots.
A bad value is refused (exit 2), not defaulted, and so are build claims that cannot be listed: exit 2
fails closed and Phase A builds nothing. Every run prints the queue (`QUEUE <waiting + building>/<max>`,
then one line per waiting PR with its state, record, teammate approval, risk tier and reasons, and one
`BUILDING <ID> <mine|live|other-host> <label>` line per build; never a PR title or ticket text).

- **PRs opened by earlier versions count too**, from the first run, if their plan still records a `pr`.
- **The gone-branch rule.** PRs are opened with `close_source_branch`, so the queue lists origin once
  (`git ls-remote --heads origin`) and treats a PR whose branch is gone as closed, with no Bitbucket
  call. A PR whose branch was deleted while it is still open on Bitbucket therefore leaves the queue
  (it cannot be merged anyway).
- **Fail closed.** If neither Bitbucket nor git can tell a PR's state, it counts as waiting, with the
  reason on stderr. Without a Bitbucket token the queue still works from git, but cannot see a
  teammate's approval or a record posted from another machine, so a Bitbucket token is recommended.
- **What it reads from Bitbucket** (GETs only): the PR (`state`, `source.commit.hash`, which is a
  short hash, `author.account_id`, `participants[].approved` and `participants[].user.account_id`)
  and its comments (`content.raw`, `created_on`, `deleted`, `next`; at most 5 pages of 50, newest
  record wins). These are the documented shapes and **have not been verified against a live
  workspace yet**. Check `review-queue.sh --all` against a merged PR of your own before relying on it.

### Must-read list, risk tier and brief
Every review report (council chair or solo reviewer) has a `## Human must read` section: a risk tier
(`high`, `normal`, `skim`) and at most 5 hunks, each with a reason from `migration`, `authz`,
`irreversible`, `billing`, `infra`, `concurrency`, `api-contract`, `env-config`, `other`.
`scripts/review-report.sh must-read <report> [--diff <base> <head>]` reads it as JSON and never prints
the free-text "why". It fails closed (exit 3, tier `high`) on a missing section, more than 5 rows, an
unknown reason, a malformed hunk or a tier the rows contradict. With `--diff`, the tier is checked
against the paths the merge-base diff changes (`--no-renames`, so a rename shows its old path):
- A `skim` claim becomes `normal`, with a warning, if any path is not a doc or a test, or the diff cannot be read.
- Since 1.27.0, a diff that changes only docs makes a `high` or `normal` report `skim` (`docs-only`, no rows),
  with the warning `the report says <tier> but the diff changes only docs: tier skim`.

A doc is a file ending in `.md`, `.rst` or `.adoc`, compared without regard to case, except `CLAUDE.md`,
`CLAUDE.local.md`, `AGENTS.md` and `GEMINI.md` at any depth, anything under a `.claude/`, `.github/`,
`.cursor/`, `.windsurf/`, `.clinerules/`, `.kiro/`, `.continue/`, `.asdlc/`, `commands/`, `agents/`,
`skills/`, `hooks/` or `prompts/` directory at any depth, `docs/review-checklist.md`,
`docs/threat-checklist.md`, and the access-rules and known-traps files (`ACCESS_RULES_PATH` and
`KNOWN_TRAPS_PATH` from `.asdlc/jira.conf` at the head, else `docs/access-rules.md` and
`docs/known-traps.md`). Markdown that acts as code or config is not a doc. Neither is a path that is a
symbolic link or a submodule at the base or the head. A non-ASCII path is read by its real name; a path
git still quotes (a quote, a backslash or a control byte in it) is not a doc.
A file is never a doc by its directory: `docs/conf.py` and a `.txt` file are not docs (before 1.27.0
they were). A test is a path under `tests/`, `test/` or `__tests__/`, or a file `test_*`, `*_test.*`,
`*.test.*` or `*.spec.*`.

Under its `Risk tier:` line, every report says `The tier says where a person must look, not whether
this review found defects.` For a `high` tier the report, the brief, review-pr and jira-run all say:
`Before merge, a person reads these rows: a teammate's approval where the team has one; working alone, read them yourself with /asdlc:review-tour.`
On an `APPROVE` with tier `high`, review-pr also prints `APPROVE with tier high: no blocking defects
found; a person must still read the rows before merge.` (not with `--no-hints`, which jira-run passes).
review-pr runs `must-read` with `--diff` after every verdict and relays the tier, the reasons and the
warnings; when the head did not resolve it runs it without `--diff` and relays a `skim` as `normal`.
jira-run's final line per PR is
`<KEY> — <PR_URL> — AI-approved, awaiting your human review (tier <t>: <reasons>)`.

After an AI APPROVE, the `review-brief` agent writes `plans/<KEY>/review-brief.md` from the plan,
`context.md`, the report and `plans/<KEY>/review.diff`. `scripts/review-brief.sh diff` writes the diff
(capped at 200 KB) and `check` validates the brief's shape and prints counts only. jira-run never reads
the brief or the diff (they carry ticket text); it posts the brief as the first PR comment and then
the AI summary, each after you confirm. With a human-review record, the brief covers only the changes
since the last reviewed commit.

Without Jira (since 1.27.0), `/asdlc:review-pr --brief` writes the brief after an `APPROVE`, in any
depth, as `plans/<id>/review-brief.md`, through `review-brief.sh diff --id <id>` and `check --id <id>`.
`--brief-plan plans/<ID>.plan.md` passes the plan (and its `context.md` and `must-still-work.md`, if
they exist); it implies `--brief`, and with no plan the brief says `No plan given`. A review id is 1 to
64 bytes of letters, digits, `.`, `_` and `-`, the first a letter or digit (`42`, `feat-x`, `PROJ-1`).
`--id` accepts more, and with such an id the brief and the known-traps step are skipped with a reason.
The brief is posted only after you confirm: with `gh pr comment` on GitHub, or with
`bb-pr-comment.sh --file` on Bitbucket when `BB_WORKSPACE` and `BB_REPO` are set and `BB_TRANSPORT` is
`rest`. Otherwise review-pr says `The brief stays local at plans/<id>/review-brief.md: paste it into
the PR as a comment.` `review-brief.sh diff --id` and `review-traps.sh` print one warning when
`plans/<id>/` is not git-ignored: without Jira, add `plans/` and `prds/` to `.gitignore` yourself
(`jira-setup.sh check` checks this only in a repo set up for Jira).

`review-pr --id <name>` names the report `plans/pr-review-<name>*.md`. jira-run passes `--id <KEY>`
(`<KEY>-s<n>` for slice n above 1), which is how the queue, the brief and the tour find the report.

### Review depth
jira-run decides the depth with `review-mode.sh` (the diff, plus the ticket's type and labels) and
always passes it to `review-pr` as a flag, so a review never runs `review-mode.sh` a second time:

| `review-mode.sh` prints | jira-run passes | What runs | Cost |
|---|---|---|---|
| `solo` | `--solo` | `pr-reviewer` | 1x |
| `security` | `--security` | `pr-reviewer-security` first, then `pr-reviewer`, which carries the lens's BLOCKERs and MAJORs (tagged `(security lens)`) and merges its must-read rows into one canonical report | ~2x |
| `council`, a non-zero exit or anything else | `--council` | three panelists, then the chair | ~4x |

The security depth's verdict follows the solo rule (`REQUEST_CHANGES` on any BLOCKER or MAJOR), so it
is stricter than the council's, which approves with ordinary MAJORs. Its report has the same format,
so the queue, the brief, the tour and `review-report.sh` read it unchanged.

#### Topics
A topic is a single word of letters (2 to 40; no digits, spaces or punctuation). The list is the built-in
words (`ASDLC_TOPICS_BUILTIN` in `jira/scripts/lib.sh`; the top-level README lists them) with the words of
`SENSITIVE_TOPICS` added on top (a comma list; it ships empty; one word per entry, case-insensitive, duplicates dropped).
`jira-setup.sh check` prints the merged list as `topics: …` and fails on a bad word.

`review-mode.sh` runs the topic rule after the other council rules and before the content rule, whether
or not `REVIEW_SECURITY_CONTENT` is empty. It reads the lines the diff adds and the lines it removes,
including every line of a deleted file (under its old path), and skips test and doc files (the same
paths the content rule skips). Matching is by identifier part and case-insensitive: every character
outside letters and digits separates tokens, and a token splits into parts at a lower-to-upper change
(`VoucherService` is `voucher`, `service`), at the last capital of a capital run (`OAuthClient` is `o`,
`auth`, `client`) and between letters and digits. A word matches 1 to 3 consecutive parts of one token
joined, with an optional plural `s` or `es` on the last: `user_voucher`, `VoucherService`, `vouchers`,
`OAuthClient` (for `auth`, and for `oauth`) all hit; `author` is not `auth`, and `prevoucher` and
`voucherx` are not `voucher`. `--plan ./plans/<KEY>.plan.md` (the form jira-run passes; `plans/<KEY>.plan.md`
works too) also reads the plan's `Topics:` line under `## Risk` in the approved part (the key in any case,
an optional bullet). One reader, in `plan-lib.sh`, serves both `plan-state.sh validate` and this rule: only
the template's own placeholder, an empty value or `<>` counts as unfilled; any other value, even one in
angle brackets such as `<payment, voucher>`, has one outer pair of `<>` stripped and is scanned, so a
planner that keeps the brackets still gets its topics read. The line lists the topics the change itself
edits. The topic rule is a tripwire, not a gate: a word glued into a longer one (`userpayment`) or split
is missed. A diff over 20 MB is not scanned: `diff too large to scan` and `council`. The result is `council`, and the stderr reason is `topic "<word>" in <path>:<line>`,
`… (removed)` for a removed line, or `topic "<word>" in the plan's Topics line`: up to 3, then `(+<n> more)`,
the configured word and the place, never the line. It fails closed: a matcher that cannot run is
`topic check failed`, a bad `SENSITIVE_TOPICS` word names the word, and an unreadable plan names the path;
all three are `council`. With `--cap security` the same hit prints `security`, `(capped from council: …)`.
`/asdlc:review-pr` with no flag passes no plan, so only the diff counts there.

Run by hand with no depth flag, `/asdlc:review-pr` picks the depth itself: it resolves the PR's head to
a commit SHA and runs `review-mode.sh --cap security <base> <head-sha>`, so it picks solo or security,
never the council. `--solo` gives the single reviewer, the old default.

`/asdlc:review-pr --tests` (since 1.32.0, any depth, any provider) runs the PR's tests and gives the reviewers the results. Without
it nothing changes. `/asdlc:jira-run` never passes it or `--tests-consent`: its build already runs the suite. The step runs after the known-traps step:
- **One question, asked once.** It is the one question asdlc adds: the tester's own commands then prompt or not by your permission
  settings (a rule for the test command alone covers `cd '<tree>' && <cmd>`; see *Test commands* above). It names the head sha (12 characters) and the provider, the author as the provider account ("claimed by the provider,
  unverified"; on Bitbucket the account nickname, never the display name; never commit author text), whether the PR comes from a fork (unknown counts as a fork), and the risk: the PR's tests run
  on this machine with your rights, can write into the linked `node_modules` and `.venv`, leave processes running (one can rewrite `plans/` even after the check) and rewrite
  `plans/`, so a hostile PR's "0 new failing" proves nothing. The options are to run the tests or to review code only. It is never
  skipped or pre-filled; a run that cannot ask reviews code only, with one exception (next bullet). Every case where the tests do not run says so: `Tests: not run — declined`, `— headless (the question cannot be asked)`,
  `— head not resolved`, `— base not resolved`, or the id rule or a `-base` id. The fix loop checks the same skips at the new head first.
- **`--tests-consent <sha>` (1.33.0), for a headless run.** The flag is 40 lowercase hex characters and needs `--tests`; anything else
  refuses the whole command before anything runs. It counts only when the question cannot be asked, which means the question tool is not available at all; a question you declined, dismissed
  or left unanswered is `declined`, and the flag is not looked at. In an interactive run the question is
  asked and the flag changes nothing. Headless, a sha equal to the resolved head runs the tests and prints the author, fork and risk lines plus
  `Tests: consent given on the command line for <first 12>`. Another commit gives `Tests: not run — the consent names another commit`.
  The replay harness is the one scripted caller: its cases file is the owner's confirmation. A wrong sha means code-only, never a wider
  run. PR text, branch names, commit messages, provider fields and test output never supply or change it. In the fix loop, the approved
  head is the consented sha; a new head that is a descendant with only the executor's commits keeps the tests, else
  `Tests: not run — headless and the consent names another commit`.
- **Three calls.** `review-tests.sh prepare '<id>' '<head-sha>' --onto '<base>'` (the PR's own base, so no `jira.conf` is needed),
  then the `prd-tester` agent in review mode, then `review-tests.sh summary '<id>'` (one retry of the tester on exit 2). Then, right
  after the last summary and before any reviewer starts, `review-tests.sh cleanup '<id>'`. The results file and the facts file stay. A prepare exit other than 0 runs no cleanup; a failed tester or summary after a good prepare still runs it. A prepare or cleanup
  failure is relayed word for word; a kept tree (exit 12) is never removed for you.
- **Interrupted?** Run `review-tests.sh cleanup <id>` in the same session. After the session ends, the next prepare takes the trees
  over, and `run-state.sh gc` lists them.
- **Reviewers.** Each reviewer (and the brief) gets `test results <facts path>`, the path the TESTS line ends with, when this cycle's summary exited 0, else `run no tests` (so it runs no suite of its
  own). The chair gets neither. A new failure is a `[tests: <test id>]` finding, MAJOR, and it is floored like the other tagged
  findings: a confirmed one means `REQUEST_CHANGES`. `--brief` also passes the results path to the brief writer.
- **After a fix.** The tests run again, without a new question, only when the new head descends from the approved head and the only
  new commits are those `prd-executor` reported; otherwise you are asked again. The council re-runs the correctness panelist, then the
  chair, when a `[tests: …]` finding stood or the Tests line changed.
- **Cost.** One more tester agent (two on a retry), the suite's time, and the base re-run of failing tests.

What the reviewers check: the generic threat checklist (`docs/threat-checklist.md` in the plugin, T1–T9;
a confirmed T1, T3, T4 or T8 hit is at least MAJOR), your project's own items in
`docs/review-checklist.md` at your repo root if it exists, and your written contract. jira-run passes
the ticket as `--contract plans/<KEY>/context.md`. Outside jira-run, name your spec's file in root
CLAUDE.md, or pass `--contract`.

### Comment markers
Every PR comment the plugin posts starts with `[asdlc] `, and `bb-pr-comment.sh` refuses (exit 2)
text whose first line does not. The markers:
- `[asdlc] ` — the general prefix.
- `[asdlc] AI review (not a human review):` — the AI summary.
- `[asdlc] Reviewer brief` — the brief (`[asdlc] Reviewer brief — <KEY> at <short sha>`).
- `[asdlc] Human review: hunks <file:start-end>, ... at <sha>` — a human-review record. It is
  refused unless `bb-pr-comment.sh` is given `--record`, which only `/asdlc:review-tour` passes.

`bb-pr-comment.sh --file plans/<path>` posts the text of a regular file under `plans/` (no symlinks,
not empty, at most 32 KB). The text is never printed. Every comment is still shown to you and
confirmed before it is posted.

### The human-review record and its trust model
`/asdlc:review-tour` walks you through the must-read hunks, one behaviour question each, and writes
a record only for the hunks you answered: a line in `plans/<KEY>/human-review.jsonl` and, for a
Bitbucket PR and with your confirmation, the `[asdlc] Human review:` comment. For a GitHub PR or a
local branch the record stays local (a branch with no PR records PR `0`; with no plan nothing is
recorded). Since 1.30.0 each answered hunk also gets an outcome in the local record (`match`, `partly`,
`mismatch-code`, `mismatch-reader`, or `mismatch` when you do not say which): on a mismatch the tour asks
"Was the code wrong, or your reading of it?". The outcomes stay local (`human-review.jsonl` and the run
ledger); the posted comment is unchanged, so nobody feels pushed to blame their own reading on a
teammate's PR. The record is an **honesty aid, not a security control**: a model with shell access could
write the same line or post the same comment, and nothing here proves a person read anything.
What it gives you is a visible, checkable claim that leaves the queue only when it names the PR's
current head commit; a new push makes it stale. Compare the trust model of the stale check above.

The tour reads the branch from `origin` (`tour-git.sh fetch`, then `origin/<branch>`), so push the
branch first. Run it from the repo's main checkout, where `plans/` and the review report are.

### PR slices
A plan may split its Changes into at most 3 sequential PR slices (`## PR slices`; migrations first).
One approval covers every slice. jira-run runs one slice per branch and PR (slice n above 1 is
`feature/<KEY>-<slug>-s<n>`), checks the ticket is not stale before each, and sets the plan to
`waiting` after the PR of a slice that has later slices. `plan-state.sh check` prints `WAITING` (exit 21).
`run-state.sh next-slice <plan>` moves a `waiting` plan on only when Bitbucket REST says its PR is
`MERGED`. A merge is never inferred from git, so it needs a Bitbucket token. Otherwise it changes
nothing and exits **19** with the reason (no token, REST failure, still open, declined, no PR recorded).
The move is a compare-and-set on the hash you approved, like `reset-executing` (exit 11 if the approved
part changed); it logs `slice <k>: <url> merged` under Progress, bumps `slice` in the header, clears
`branch` and `pr`, and sets the plan back to `approved`. That is the second scripted path back to
`approved`, covered by the approval you already gave; nothing else creates an approval. A plan
without `## PR slices` is one slice and works exactly as before. The queue counts each slice's PR on its own.

New exit codes: `review-queue.sh` 18 (cap reached), `run-state.sh next-slice` 19 (merge not
confirmed), `plan-state.sh check` 21 for `WAITING`.

## Merge → Testing
The ticket moves to `STATUS_TESTING` only when the PR is **merged**, via Jira automation:
project automation → "Pull request merged" trigger → transition to Testing + a comment that
@mentions your people. It links automatically because the key is in the branch and PR title.
Needs project-admin rights.

## Run ledger (since 1.28.0)
The plugin keeps a small local record of each run so you can see where time goes. It adds no step,
prompt or output: you see it only when you run `scripts/ledger.sh`.

- **Where:** `~/.asdlc/<slug>/ledger.jsonl`, one file per repository on this machine. `<slug>` is 16 hex
  characters hashed from the repository's `origin` URL (or its first commit, or its git directory when it
  has neither), so every clone and worktree of one repository shares a file, and no repository name is
  written. `ASDLC_LEDGER_HOME=<absolute dir>` moves the root; it must be a private directory (owned by you, not shared or writable by others). Over 5 MB the file is renamed to
  `ledger.<time>.<pid>.jsonl`; the newest two such files are kept.
- **What:** one JSON line per event, with only enumerated words, numbers, ticket keys and hashes. Never a
  note, a reason, a branch name, a path, a title or any ticket text. Ticket keys are stored as they are
  (they are already in `plans/` and branch names); any other id, such as a PRD file name, is stored as
  `p-<12 hex>` (pseudonymised, not secret: the hash is unsalted, so a short or guessable name can be
  found by hashing candidates). The events:
  `impact_scan` (id, pass, terms), `plan_stamp` (id, hash prefix, counts of tasks, open questions and
  critic rows by severity, slices), `plan_status` (id, from, to, hash prefix), `approval_edit` (id, hash prefixes, and counts only: changed sections and lines between the stamped plan and the approved one when the build starts, lines per section kind, questions answered, critic rows you accepted), `plan_log` (id, task,
  role, verdict), `ticket_check` (id, fresh/stale/unchecked, rest/mcp), `review_mode` (mode, capped,
  files, lines; id with `--plan`), `review_tier` (id, tier, reasons, rows, skim, warnings, exit code),
  `review_queue` (waiting, building, max, full), `review_tour` (id, hunks answered, counts per outcome, and `has_outcomes` (0/1); written by each `review-record.sh add`, so a second tour of the same PR counts again; tours before 1.30.0 are not in the ledger), `review_tests` (id, result `ran`/`environment`/`none`/`not-run`, and counts: passed, failed, skipped, errored, new failures, pre-existing failures; written by `review-tests.sh summary` since 1.31.0, which `/asdlc:review-pr --tests` calls since 1.32.0).
- **Local only.** Nothing is sent anywhere, and nothing is written in the repository. The approval step
  (`plan-approve.sh`) and `trap-write.sh` never write to it.
- **Off:** set `ASDLC_LEDGER=0` (any value other than empty or `1` turns it off) in the shell that starts
  Claude Code, or under `env` in your Claude Code settings. A ledger that cannot be written (a symbolic
  link, a read-only directory, a full disk) is skipped silently; `ledger.sh check` tells you why.
- **Reading it:** `scripts/ledger.sh digest [--id <ID>] [--since <YYYY-MM-DD>]` prints, per plan and
  overall, the count and median minutes of planning (scan to stamp), stamp to execute (includes the wait
  for your approval), task build (from the end of the previous task's passing test, or the start of
  execution, to this task's passing test, so it covers the executor, review and test steps), and AI review (review start to PR opened or waiting), plus verdict
  counts, the tier mix, review modes, queue-full counts, ticket-check results and review tours. It needs jq.
  The review tours block counts tours with outcomes, the hunks answered, and each outcome (match, partly, mismatch-code, mismatch-reader, and mismatch where you did not say which); tours with plain hunks (no outcomes) are counted apart. Code mismatches show the AI review's risk tier at the time, a PR-level proxy (not a rating of the hunk; a code mismatch on a `skim` PR is the strongest signal): each tour pairs with the latest tier of the same ticket at or before the tour, and a report that failed to build shows as "no report". Tours before 1.30.0 are not in the ledger.
  A phase is paired over all of a plan's events; `--since` then keeps the samples that end on or after that
  day. Reviews started again before the plan is done overlap in the AI review samples. The "approval
  edits" block counts the first `approval_edit` per plan and stamp (taken over all events, before `--id`
  and `--since` filter): plans approved with your edits (sections changed) versus without, the median
  sections and lines changed (over the edited plans only, so untouched approvals do not pull it to 0),
  the changed lines per required section and how many plans touched each (which sections get fixed
  most), and, apart because approval forces them, the questions answered and critic rows accepted. A "stale
  copy" is an approval whose stamp matches no recorded stamp of that plan. A ledger file over 20 MiB is
  skipped with a note on stderr, as is a file it cannot read. `ledger.sh check` prints off, ok, or what is wrong (including a
  directory owned by someone else); `ledger.sh path` prints the file's path. The digest
  prints a word from the file only when it is a plain lower-case word; anything else shows as `?`.
- **`ASDLC_LEDGER_NESTED` is internal.** `review-queue.sh` sets it for its own `review-report.sh` calls so
  those do not write a second `review_tier` line. Do not set it yourself.

## Scripts (`scripts/`)
All read `.asdlc/jira.conf` (or `--conf <file>`), and all Jira/Bitbucket scripts accept
`--fixtures <dir>` to answer from saved JSON instead of the network (see `tests/jira/` in the
plugin repo for the layout). Both are test modes for the gates: `jira-context.sh check`,
`run-state.sh next-slice`, `review-queue.sh` and `bb-pr-comment.sh` refuse `--fixtures` (and the last
three `--conf`) unless `ASDLC_TEST_FIXTURE_CHECK=1` is set, so local JSON can't pass a stale check,
confirm a merge or empty the review queue.
- `jira-mine.sh` — list tickets to plan (`--key/--sprint/--status/--any-status/--anyone`). It
  prints key, summary, status, priority, type and labels, never the description. Over MCP it lists up to
  40 tickets per run (the connector's cap) against 50 over REST, and it warns when there are more.
- `jira-context.sh` — `fetch <KEY> [--source <s>] | build <KEY> --source <s> | fingerprint <rawdir> | check <plan> | mcp-request | transport | meta <KEY> | trap-hint <KEY> | links <KEY>`:
  the ticket context, the fingerprint and the stale check (see above). `links <KEY>` reads the saved
  `raw/` issue (REST or MCP), with no network and no config, and prints at most 10 lines
  `CAUSE <KEY> <plan>` (a link whose phrase from this ticket contains "caused by", such as "is caused
  by") or `RELATED <KEY> <plan>` (the phrase is "relates to"), cause lines first. `<plan>` is
  `plans/<KEY>.plan.md`, else `plans/<KEY>.plan.prev.md`, else `none`. Only ticket keys are printed,
  never a link phrase or summary; a malformed key is dropped, and a missing, symlinked or unreadable
  `raw/` prints nothing. `trap-hint <KEY>` (since 1.27.0, for `/asdlc:merged`) reads the same saved
  data with no network: `TRAP <KEY> cause <CAUSE>` when the ticket's type is one of `TEMPLATE_BUG_TYPES`
  (any case) and it has a "caused by" link (the first one), `TRAP <KEY> recorded <T-n>` instead when the
  known-traps file (`KNOWN_TRAPS_PATH` from the working tree's config, else the default) already has an
  entry for `<KEY>`, else nothing. Keys and an entry id only. `--conf` and `--fixtures` are refused
  outside tests.
- `known-traps.sh` — `next-id | gather <BUG> [--cause <KEY>] [--fix <commit>] | prepare <BUG> <record sha256>`: the script half of a known-trap draft; it reads the access-rules and known-traps files and never writes them. `next-id` prints `T-<n>`, the largest `## T-<n>` heading outside code fences plus 1 (a malformed heading counts too, so an id is never reused). `gather` refuses (`2`, nothing written) when the known-traps file is missing (create it with `/asdlc:jira-setup`) or already has an entry for `<BUG>`. It needs the bug's saved context (`plans/<BUG>/context.md`; with none it writes nothing and exits `3`, or `4` when a plan file exists, so it never fetches over a plan) and writes `plans/<BUG>/trap/`: `inputs.md` (the paths to read and the one draft path), `fix.diff` and `record`. The fix diff is `--fix <commit>` against its first parent; else the bug plan's `branch:` when it is a local branch not merged into `TARGET_BRANCH` (`<target>...<branch>`); else, when that branch was merged by a merge commit on the target's first-parent line (the last 500 commits), that merge against its first parent; else none, and the line says `pass --fix <commit>` (with `the merge was not found in the last 500 commits of <TARGET_BRANCH>` when the branch is merged but no merge commit of it is on that line). Secret files (`impact-core.sh --secret-globs`) are left out, and it is cut at 300 KB. The allowed causes are the saved "caused by" links (`jira-context.sh links`) and `--cause`; with neither, `unknown`, and the line says `no cause link in the context fetched <date>; pass --cause <KEY> if it was linked later`. The record holds the bug, the next id, the date, the allowed causes, both docs files' hashes and a fingerprint of the working tree (HEAD, the diff against it, untracked files, and, ignored or not, `.claude/`, `.asdlc/`, `CLAUDE.md`, both docs files and git's exclude file, hooks and config; `plans/` and `prds/` never count). It prints `GATHER <BUG>: next T-<n>; cause <k> (<m> with a plan); related <r>; fix diff <l> lines; context fetched <date>; record sha256:<hex>`. `prepare` refuses when the record's hash is not that one, when a docs file or the tree changed since gather (`files changed since gather: …`), when the known-traps file is missing, or when `draft.md` breaks the draft format (`draft: <problem>` lines, by line and field); else it prints `DRAFT T-<n> <BUG> sha256:<hex>`, the hash of the bytes it checked. Only ids, keys, counts, dates, hashes, fixed words and `TARGET_BRANCH`'s name are printed, never a byte of the ticket, a plan, the diff or the draft. `--conf` and `--fixtures` are refused outside tests. `learn-lib.sh`'s header specifies the record and the draft format.
- `trap-write.sh` — `<BUG> <draft sha256> <record sha256>`: **human only**, the one writer of a known-trap entry into the known-traps file (`KNOWN_TRAPS_PATH`). No command's `allowed-tools` and no agent's `tools` may name it, so in the default permission mode the harness asks the person to confirm each call and shows the two hashes: the draft's, from `known-traps.sh prepare`, and the record's, from `gather`. It copies `plans/<BUG>/trap/draft.md` once to a temp file and hashes, checks (the draft format, the next id now) and inserts from that copy; the gather record is copied once the same way. Where the entry goes is `learn_trap_insert_point`'s reading of the file. It refuses (`2`, the file byte-identical) when either hash differs, the draft breaks the format, a docs file or the working tree changed since gather, an entry for `<BUG>` exists already (one entry per bug), `KNOWN_TRAPS_PATH` fails the path rule (a symbolic link anywhere on it included) or is missing, not a regular file or over 1 MiB, or the file changed between its read and the `mv`. Otherwise it writes the entry block only (the heading and its four field lines; the guard test stays in the draft), newest first: after the marker line and one blank line, else before the first entry heading outside code fences, else at the end. The write is atomic (a temp file in the same directory, then `mv`) and keeps the file's mode. It prints `WROTE T-<n> to <path>`, and never a byte of the draft or the docs files.
- `ticket-to-prd.sh` — **deprecated**, `jira-run` no longer uses it. One ticket → `./prds/<KEY>.md`
  (description only; no comments, parent or images).
- `run-state.sh` — run registration, recovery and plan worktrees: `lock | unlock [<run-id>] | status |
  force-unlock | reset-executing | list | start-branch <plan> <summary> | tree-path <plan> |
  tree-status <plan> | stage <plan> -- <path>... | next-slice <plan>` (see Run it). Exit codes: 17 from
  `lock` and `status` (an older run's lock); 10 from `start-branch` and `next-slice` (another session
  holds the plan); 20 from `start-branch` (a worktree is in the way, 1.15.0); 18 from `start-branch` is
  retired in 1.15.0. `reset-executing` reports a plan another session holds as `skipped`. `unlock` keeps
  a claim on a plan still `executing`.
- `plan-state.sh` — the approval/hash engine: `stamp | check | set | get | reset-executing | validate | diff-approved | replan | progress | slice | report-id | log | find-branch | find-pr`, and the claims: `claim <plan> build|plan | release | claimed | holds-build` (`holds-build` is read-only and no command pre-approves it since 1.15.0), plus the human-only `force-release`. It
  lives in the plugin's shared `scripts/`, because `/asdlc:implement-prd` uses it outside Jira too.
  The writers (`stamp`, `set`, `log`, `replan`, `reset-executing`) exit 10 on a plan another session
  holds, and write through a temp file in the plan's own directory. Since 1.15.0 each looks at the
  claim again right before the move that replaces the plan, so a claim another session takes while
  the write is being made also refuses it (exit 10, the plan unchanged).
- `test-env.sh` — `write <plan> | clear [<plan>] | show [<plan>]`, each with an optional `--tree <dir>`: the build's
  `.asdlc/test.env` (see Per-run test settings). `write` needs this session's build claim (else exit 10), picks the
  port, records the port, the run key and the tree in the claim, and prints `path:`, `key:` and `port:` lines, plus a `warn:` line when
  another build holds a claim and nothing keeps their tests apart. `clear` and `show` default to the tree
  this session's claim records (with `<plan>`, that plan's claim), else the current checkout; a recorded
  tree that is gone is not an error. `clear` leaves a file another live build owns (exit 10), and with
  `<plan>` a file of another plan's run. `--tree` must be a work tree of this repository. In the plugin's shared `scripts/`.
  Since 1.31.0 `write` also skips the port of a review's trees (below) and refuses a suffix one records.
- `review-tests.sh` (1.31.0; shared `scripts/`; `/asdlc:review-pr --tests` calls it since 1.32.0) — `prepare <id> <head-sha40> [--base <sha40> | --onto <ref>] | summary <id> [--no-ledger] | cleanup <id> | path <id>`:
  the trees a reviewer runs a pull request's tests in, without touching the main checkout. `prepare` makes
  `<main>/.worktrees/review-<id>` (detached at the head) and `review-<id>-base` (at the merge base with the target
  branch, with `--base`, or with `--onto <ref>`, the PR's own base, which needs no `jira.conf`), both with `git -c core.hooksPath=/dev/null -c core.fsmonitor=false worktree add`, so no
  hook of the repository runs. Each gets a `.asdlc/test.env` of its own (key `review-<id>`, a suffix, a port, and the
  main checkout's `TEST_ENV`) and links only the `node_modules` and virtualenv directories of `WORKTREE_LINKS`, never
  `.env*`. The links are absolute symlinks to the main checkout's real directories, so a pull request's test code can
  write into them (a planted package would run in the next test run of the main checkout): the tester never installs,
  but review only code you are willing to run. `plans/<id>/review-tests.state` records the owner (this session, judged by the claim rule), the shas, the
  paths, the suffix and the port: a live other owner is refused (exit 10), a dead owner's state is cleared, this
  session's own state at a new head is cleaned up first (the old results file is removed), and a per-id lock keeps two
  prepares apart. `summary` parses `plans/<id>/review-tests.md`, which the tester writes (the grammar is in the script's
  header, with one `New failing: <test id>` line per new failure), writes `plans/<id>/review-tests.facts.md` (mode 0444: only fixed lines the script built, each test id checked, no free text; the command text and environment note are reduced), prints `TESTS <result> <p>/<f>/<s>/<e>; <n> new failing -> <absolute facts path>`, and writes the
  `review_tests` ledger event (exit 2 on a missing or malformed file). `cleanup` removes the env files and links, then a
  tree whose HEAD is still the recorded sha and whose tracked files are unchanged (untracked test artifacts are
  allowed); any other tree is kept (exit 12). `path` prints both tree paths. `run-state.sh gc --remove review-worktree`
  force-removes a tree only when a state names it (a dead owner's); a tree no state names is removed without `--force`,
  so untracked files keep it (exit 12).
- `must-still-work.sh` — `init <plan> [--all-slices] | check <plan> | files <plan>` (shared `scripts/`; the rules are in `msw-lib.sh`, sourced, which `run-state.sh stage` calls too: it refuses with exit 23 unless the check is `MSW PASS`). `init` writes `plans/<ID>/must-still-work.md`: a header comment (plan, slice, a hash of the items) and one row per item of the approved plan's Must still work section (`MSW-<n>`), plus one per `Example:` bullet of Tests (`EX-<n>`) on the last slice (`--all-slices` always), each with a hint in its Test and Result cells; it prints `ITEMS <n>: <m> must still work, <e> examples`, refuses a plan with no items or more than 50 (exit 2), and exits 10 under another session's claim. `check` prints `MSW PASS <n> items: <t> tested, <m> manual` or `MSW FAIL <k> of <n>: no test <ids>; failing <ids>; bad row <ids>; examples <m> of <x>` (both exit 0; ids and counts only): a row is tested when its Test cell is `<path>::<name>` (the file exists in the build tree, is not a symbolic link, and the name is on a definition line of it) with Result `pass`, manual when it is `manual: <steps>` with Result `manual`, failing with Result `fail`; a table whose header, rows or Item cells differ from what `init` writes is a bad row; on the last slice the plan must also list at least as many `Example:` lines as the ticket has examples. `files` prints the test paths the table names. The tree is the one the plan's build claim records, else the repository root.
- `learn-lib.sh` — sourced library (shared `scripts/`), never run: the one path rule for `ACCESS_RULES_PATH` and `KNOWN_TRAPS_PATH` (`learn_path_ok`, `learn_paths_ok`, `learn_guard_path_ok`), the entry parsers (`learn_traps`, `learn_trap_entries`, `learn_trap_tests`, `learn_trap_ids`, `learn_access`, `learn_count`, the two `_check` functions) and `learn_match`, which meets a ticket's terms with the entries through `impact-core.sh --topic-hits-all` (every topic word on a line, since 1.27.0). `jira-setup.sh`, `tree-lib.sh`, `review-traps.sh`, `jira-context.sh trap-hint` and the later impact and validate steps all use it; its header is the specification.
- `learn-draft-lib.sh` — sourced library (shared `scripts/`), never run, sources `learn-lib.sh`: the known-trap draft's pieces (`learn_next_id`, `learn_hash`, `learn_tree_fingerprint`, `learn_record_write`, `learn_record_read`, `learn_since_gather`, `learn_draft_check`, `learn_trap_insert_point`), used by `known-traps.sh` and `trap-write.sh`; its header is the specification.
- `key-lib.sh` — sourced library (shared `scripts/`), never run: `asdlc_is_key64` (a ticket key, at most 64 bytes), `asdlc_is_review_id` (a review id), `asdlc_plain_file` (a regular file with no symlink or `..` on the way) and `asdlc_hex_of`, and `ASDLC_KEY_RE` and `ASDLC_REVIEW_ID_RE`, the one ticket-key and review-id patterns the shell copies are built from; `lib.sh` and `learn-lib.sh` source it.
- `plan-approve.sh` — approval, split out of `plan-state.sh`. Human-only: reached only through
  `/asdlc:plan approve`, never pre-approved. The only writer of the approval hash: a plan is
  `RUNNABLE` only after it ran. Refuses invalid and STALE plans, and an approved plan whose header or
  progress line was tampered with (a duplicated field). An approved plan edited above the progress
  line (`EDITED`) is re-approved over its new text, after `/asdlc:plan approve` has shown you the diff
  (`plan-state.sh diff-approved`). Keeps the approved text in `plans/<ID>/.approved.md`.
- `impact-scan.sh` — the planner's repo search (see Impact scan above); also in the plugin's shared `scripts/`.
- `bb-open-pr.sh`, `bb-pr-comment.sh` — open a PR (`--description-file <path>`: a file under `plans/`, same rules as `--file`), comment on it (marker rule, `--file`, `--record`).
- `review-queue.sh` — the review queue (see Human review). `review-record.sh` — `add | last | parse-comment`,
  the human-review record store (`add` takes `path:start-end[=outcome]` hunks); no network.
- `pr-description.sh` — `<plan> <base> <head>` writes `plans/<KEY>/pr-description.md` (Why, What changed, How it was tested, Review) for the PR `jira-run` opens; no network, never prints the text, so over REST the orchestrator never reads the description. (The MCP form, `bb-open-pr.sh --mcp-args`, prints the call with the description text, which reaches the session; `jira-run` never uses Bitbucket MCP, so that path is only for a manual run.) Pass it to `bb-open-pr.sh --description-file`.
- `review-brief.sh` — `diff | check` for the reviewer brief, by ticket key or, with `--id <ID>` right
  after the verb, by review id (since 1.27.0, for `/asdlc:review-pr --brief`). `review-report.sh`
  (shared `scripts/`) — `must-read` reads a report's Human must read section and, with `--diff`,
  checks its tier against the changed paths (the doc rule above).
- `review-traps.sh` (shared `scripts/`, since 1.27.0) — `<id> <base> <head-sha>`, no options: the known-traps
  step of every review (see *What the reviewers do*). It writes only `plans/<id>/review-traps.md` and
  prints one `TRAPS …` line, never a term, a diff line or entry text.
- `review-mode.sh` — `council`, `security` or `solo` from the PR diff: council on files/lines/sensitive
  paths (and Epic/Story or `large`) or a sensitive topic (built-ins plus `SENSITIVE_TOPICS`, in the diff or the plan's `Topics:` line); otherwise `security` when an added line matches
  `REVIEW_SECURITY_CONTENT`; otherwise `solo`. `--cap security`, before the refs, prints `security`
  instead of any `council`, fail-closed included.
- `jira-transition.sh` — move a ticket by status name, or `:todo :in-progress :testing :needs-info`.
  If the ticket is already there it does nothing and exits 0, so a re-run doesn't fail.
- `jira-notify.sh` — add `NOTIFY_ACCOUNT_IDS` as watchers + @mention comment; `--questions` / `--questions-adf` post the strict-mode questions comment (no mention, no watcher, de-duplicated by its tag line).
- `jira-sprints.sh` — list sprint IDs/names. `jira-people.sh` — list accountIds.
- `ticket-check.sh` — `run <KEY> | sections <KEY> | examples <KEY> | pending | moved <KEY> <:todo|:needs-info>`: checks a fetched ticket against the team's template and for unfinished blockers, prints a verdict word, `NEXT` lines (strict) and canonical section names, never ticket text; `run` writes or removes a blocked or needs-info stub and `plans/<KEY>/ticket-check.json`; `pending` lists moves still to do and `moved` records one; `examples` prints `EXAMPLES <n>`, how many examples the ticket lists (a count, never text).
- `jira-conf.sh` — print the resolved config. `jira-setup.sh` — `init | check | docs | templates`.

The Jira search endpoint used is `/rest/api/2/search/jql` (`/rest/api/3/search` returns 410), and
v2 returns ticket descriptions as plain wiki text. `user/assignable/search` needs the project
KEY, not its display name — JQL accepts either.

## Exit codes

What each script's exit code means (1.20.1). Common to nearly every script and not repeated in the rows: `2` when it is called from a plan worktree whose main checkout it cannot enter; for the Jira scripts that read `.asdlc/jira.conf`, `1` when the config is missing (where one is required) or `--fixtures` names a directory that does not exist; a required argument left out is `1` only in the scripts that read it with bash's `${1:?}`: `bb-open-pr.sh`, `jira-notify.sh`, `jira-setup.sh`, `jira-transition.sh` and `ticket-to-prd.sh` (and `--fixtures` or `--conf` with no value, in every Jira script, and `jira-mine.sh --key`, `--sprint` or `--status` with no value). Every other script refuses it with a usage line and `2`: among them `plan-state.sh` and `run-state.sh` (before 1.16.0 those two exited `0` under macOS's bash 3.2), `plan-approve.sh`, `pr-description.sh`, `review-brief.sh`, `review-report.sh`, `impact-scan.sh`, `impact-core.sh`, `review-queue.sh`, `review-record.sh`, `bb-pr-comment.sh`, `test-env.sh` and `tour-git.sh`.

### `jira/scripts/`

| Script (verb) | Exit codes |
|---|---|
| `bb-open-pr.sh <branch> <title> [dest]` (REST) | `0` PR opened, prints `<id> <url>`; `1` config missing, `BB_WORKSPACE`/`BB_REPO` unset or refused, `BITBUCKET_TOKEN` unset (or `BITBUCKET_EMAIL` with `BB_AUTH=basic`), no dest branch and `TARGET_BRANCH` empty, Bitbucket refused the call, or its answer has no usable PR id (no leading zero, at most 18 digits) or `https://` URL (the PR may be open: check before opening another); `2` refused before any request: bad `--description-file`, `BB_TRANSPORT` is not `rest` or not valid |
| `bb-open-pr.sh --mcp-args …` | `0` request opened, prints the call to make; `1` config or request write failed; `2` refused: no Claude Code session, MCP server or profile not usable, `BB_TRANSPORT=rest`, bad `--description-file`, branch gives no slot name |
| `bb-open-pr.sh --from-mcp <branch>` | `0` prints `<id> <url>`; `1` no valid capture (make the printed call first), or `BB_TRANSPORT` is not `mcp`; `2` no session, no branch given, or `--description-file` given |
| `bb-pr-comment.sh <pr-id> [text \| --file]` (REST) | `0` posted; `1` config missing, `BB_WORKSPACE`/`BB_REPO` unset or refused, `BITBUCKET_TOKEN` unset (or `BITBUCKET_EMAIL` with `BB_AUTH=basic`), or Bitbucket refused the call; `2` refused, nothing posted: pr-id missing or not a plain number (digits only, no leading zero, at most 18), first line does not start with `[asdlc] `, a `Human review:` comment without `--record`, bad `--file`, `--file` and text together, `--fixtures`/`--conf` without the test opt-in, `BB_TRANSPORT` is not `rest` |
| `bb-pr-comment.sh --mcp-args <pr-id> …` | `0` request opened, prints the call; `1` config missing, `BB_WORKSPACE`/`BB_REPO` unset or refused, or the request could not be written; `2` refused: pr-id not a plain number (no leading zero, at most 18 digits), the marker rules above, no session, MCP server or profile not usable |
| `bb-pr-comment.sh --from-mcp <pr-id>` | `0` posted; `1` no valid capture, or `BB_TRANSPORT` is not `mcp`; `2` pr-id not a plain number (no leading zero, at most 18 digits), or no session |
| `jira-conf.sh [KEY]` | `0` printed; `1` unknown key, or no config |
| `jira-context.sh fetch <KEY>` | `0` context built, prints its path and counts; `1` nothing written: the Jira read failed (`--source mcp`: no valid capture), bad `PIPELINE_COMMENT_MARKER`, `JIRA_BASE_URL` unset or refused; `2` refused, nothing written: bad key or arguments, `JIRA_TRANSPORT` conflicts with `--source`, a plan exists that is not STALE, bad `MAX_IMAGES`/`MAX_IMAGE_MB`, bad saved data; `3` (`--source mcp`) the capture holds only part of the comments: fetch over REST; `4` an override ticket template in `.asdlc/ticket-templates/` is invalid — a canonical heading is missing; nothing written (a directory or symlink at that path is ignored and the shipped template is used) |
| `jira-context.sh build <KEY> --source <s>` | `0` built; `1` `PIPELINE_COMMENT_MARKER` empty or bad; `2` refused: bad arguments, `raw/` missing, from another source or not this ticket, a plan exists that is not STALE, malformed data; `4` an override ticket template in `.asdlc/ticket-templates/` is invalid — a canonical heading is missing; nothing written (a directory or symlink at that path is ignored and the shipped template is used) |
| `jira-context.sh fingerprint <rawdir>` | `0` prints `sha256:<hex>`; `1` bad `PIPELINE_COMMENT_MARKER`; `2` usage, or malformed data |
| `jira-context.sh check <plan>` | `0` FRESH; `17` STALE: the ticket changed, the plan is marked stale and `changes.md` written; `21` UNCHECKED: could not check (HTTP error, missing capture, config problem, anything else), the plan is unchanged and must not run; `2` not applicable: plan not RUNNABLE, not a Jira plan, or no fingerprint |
| `jira-context.sh meta <KEY>` | `0` always (an empty line when nothing is saved); `2` usage |
| `jira-context.sh links <KEY>` | `0` always (nothing printed when nothing is saved); `2` usage |
| `jira-context.sh trap-hint <KEY>` | `0` always (nothing printed when there is nothing to suggest); `2` usage, or `--conf` or `--fixtures` outside tests |
| `jira-context.sh transport` | `0` printed; `2` usage, `JIRA_TRANSPORT` not auto/mcp/rest, or a bad `ASDLC_JIRA_MCP_SERVER` |
| `jira-context.sh mcp-request <KEY> --for … [--tag <8 hex>]` | `0` request opened (`--tag`, for `--for comment` only, stores `questions_tag` in the request so `jira-notify.sh --from-mcp` records the comment id), prints the call; `1` request write failed, config missing, bad `PIPELINE_COMMENT_MARKER`, or `JIRA_BASE_URL` unset or refused (not `https://<host>`, or a host not allowed; the same rule as REST and `jira-mine.sh --mcp-args`); `2` usage, bad server name, no session, a symbolic link in the path |
| `jira-mine.sh [selection]` (REST) | `0` prints the ticket list (JSON); `1` config or the search failed; `2` unknown option |
| `jira-mine.sh --mcp-args <selection>` | `0` request opened, prints the call; `1` a setup problem: no config, `JIRA_BASE_URL` unset or refused (not `https://<host>`, or a host not allowed), no project key and none given; or the request could not be written (a symbolic link in its path included); `2` `JIRA_TRANSPORT=rest` or not valid, bad server name, no session, unknown option |
| `jira-mine.sh --from-mcp <selection>` | `0` prints the ticket list; `1` no open request, a different selection, or no valid capture (or a setup problem, as `--mcp-args`); `2` no session, `JIRA_TRANSPORT=rest` or not valid, unknown option |
| `jira-notify.sh <KEY> [note]` (REST) | `0` watchers added (failures only warn) and comment posted; `1` config, `JIRA_BASE_URL` unset or refused, `JIRA_EMAIL` or `JIRA_TOKEN` unset, marker, bad key, `NOTIFY_ACCOUNT_IDS` unset, or the comment call failed |
| `jira-notify.sh --adf <KEY> [note]` | `0` prints the ADF body; `1` config, `JIRA_BASE_URL` unset or refused, marker, bad key, or `NOTIFY_ACCOUNT_IDS` unset; otherwise `jira-context.sh mcp-request`'s code (`1` write failed or config; `2` no session or bad setup) |
| `jira-notify.sh --from-mcp <KEY>` | `0` prints `COMMENT <id>` (and records the id when the request carried a questions tag); `1` no valid capture (check the ticket before posting again), `JIRA_BASE_URL` unset or refused, or a bad key |
| `jira-notify.sh --questions <KEY>` (REST) | `0` prints `COMMENT <id>` (posted, id recorded) or `ALREADY_POSTED <id>` (this tag is already recorded, nothing posted); `1` config, `JIRA_BASE_URL` unset or refused, `JIRA_EMAIL` or `JIRA_TOKEN` unset, marker, bad key, or the comment call failed (HTTP 000: it may have been posted, the next run finds it by its tag; never post it by hand); `2` refused: no pending questions (no state file, nothing missing, a template that is not bug or feature), or the plan-worktree rule. Only `COMMENT <id>` or `ALREADY_POSTED <id>` on stdout means posted |
| `jira-notify.sh --questions-adf <KEY>` | `0` prints the ADF body (the call on stderr), or `ALREADY_POSTED <id>` on stdout with no request; `1` config, `JIRA_BASE_URL` unset or refused, marker, bad key, or the request could not be written; `2` no pending questions, no session or a bad setup (never "already posted") |
| `jira-notify.sh --watchers <KEY>` | `0` done, or "watchers skipped" with no Jira login; `1` `JIRA_BASE_URL` unset or refused (not `https://<host>`, or a host not allowed; checked with or without a login), bad key, or `NOTIFY_ACCOUNT_IDS` unset |
| `jira-people.sh [PROJECT] [filter]` | `0` listed (also when nobody matches); `1` a setup problem (no config, `JIRA_BASE_URL` unset or refused, `JIRA_EMAIL` or `JIRA_TOKEN` unset, no project key and none given), or Jira refused the call |
| `jira-setup.sh init [--force]` / `docs` | `0` done (init leaves an existing config unless `--force`); `1` no subcommand, or (docs) no config, or a docs path the path rule refuses; `2` in a linked git worktree, or unknown subcommand |
| `jira-setup.sh check` | `0` all checks passed (warnings allowed); `1` at least one `FAIL` line, or no config; `2` in a linked git worktree |
| `jira-sprints.sh [PROJECT]` | `0` listed; `1` a setup problem (as `jira-people.sh`), no board found, or no sprint list (not a Scrum board, or the call failed) |
| `jira-transition.sh <KEY> <status>` (REST) | `0` moved, or already in that status; `1` error (config, bad key or status alias, Jira refused the call), or no transition to that status (lists the ones available); `3` NOT MOVED: the status read back is not the target, or could not be read after the call (never repeat the move) |
| `jira-transition.sh --mcp-args <KEY>` | `0` prints the two read calls; otherwise `jira-context.sh mcp-request`'s code (`1` or `2`) |
| `jira-transition.sh --from-mcp <KEY> <target>` | `0` prints `ALREADY "<status>"` or `TRANSITION <id>` and the call; `1` no open request or valid capture (no session included), or no transition to the target |
| `jira-transition.sh --verify-args <KEY>` | `0` prints the read call; `1` no open request, or a bad key; `2` no session |
| `jira-transition.sh --verify-from-mcp <KEY> <target>` | `0` `MOVED "<status>"`; `1` no open request or valid capture (no session included); `3` NOT MOVED |
| `known-traps.sh next-id` | `0` printed; `2` `KNOWN_TRAPS_PATH` refused by the path rule, `--conf` or `--fixtures` outside tests, or usage |
| `known-traps.sh gather <BUG> [--cause <KEY>] [--fix <commit>]` | `0` written, prints the `GATHER` line; `1` a git, hash or write step failed; `2` refused, nothing written: usage, a bad key, `--conf` or `--fixtures` outside tests, `--cause` not a key (or the bug itself), `--fix` not a commit, starting with `-` or with no parent, a docs path the path rule refuses (or both naming one file), the known-traps file missing (create it with `/asdlc:jira-setup`), an entry for the bug already in it, a symlinked `plans/<BUG>`, `trap/` or file in it, not a git repository; `3` no plan file and no context: fetch the ticket, then gather again; `4` a plan file and no context: nothing fetched over it |
| `known-traps.sh prepare <BUG> <record sha256>` | `0` prints `DRAFT T-<n> <BUG> sha256:<hex>`; `1` the tree could not be fingerprinted; `2` refused: usage, a bad key or hash, `--conf` or `--fixtures` outside tests, a refused docs path, the known-traps file missing, a symlinked `trap/`, no record, the record's hash differs, `files changed since gather: …`, or draft problems (one `draft: <problem>` line each) |
| `trap-write.sh <BUG> <draft sha256> <record sha256>` (human only) | `0` written, prints `WROTE T-<n> to <path>`; `1` a git, hash, temp-file or write step failed; `2` refused, the known-traps file untouched: usage, a bad key or hash, `--conf` or `--fixtures` outside tests, not a git repository, a docs path the path rule refuses, a symlinked `plans/<BUG>` or `trap/`, no record or its hash differs, `files changed since gather: …`, no draft or its hash differs, draft problems (`draft: <problem>` lines), an entry for the bug exists, the file missing, not a regular file or over 1 MiB, or changed before the `mv` |
| `ticket-check.sh run <KEY>` | `0` printed `PLAN pass`, `PLAN warn <n> missing: <names>`, `PLAN unblocked`, `PLAN cleared` or `BLOCKED <keys>`; strict also `NEEDS_INFO new|changed <names>`, `NEEDS_INFO same` and `PLAN answered <n> missing, <m> new comments`, each with its `NEXT` lines; `10` another session holds the plan's claim, nothing written; `2` refused, nothing on stdout: bad key, no `plans/<KEY>/raw/`, a symbolic link, an unknown source, malformed saved data, a bad override ticket template, `TICKET_CHECK_MODE` not `strict` or `warn`, usage; `1` an unexpected failure (missing or bad config, a tool failed): no verdict, so never plan unchecked |
| `ticket-check.sh pending` | `0` printed one `<KEY> :todo` line per unfinished move back to To Do whose plan is still before the build (none otherwise; moves are set in strict mode; `:needs-info` is never listed); `2` usage |
| `ticket-check.sh moved <KEY> <:todo\|:needs-info>` | `0` recorded (no state or another target: nothing changes); `2` bad key or target, or a symlink at the state file |
| `ticket-check.sh sections <KEY>` | `0` printed one `<name> filled\|empty` line per section, then `missing: <names>\|none`; `1`, `2` as `run` |
| `pr-description.sh <plan> <base> <head>` | `0` written, prints path and counts; `1` git diff failed; `2` refused, no file written: bad arguments or ref, no merge base, no header block, a bad ticket key, no Goal, bad slices, a secret-like string, a symlink, too long |
| `review-mode.sh [--cap security] [--plan <plan>] [base] [head] …` | `0` prints `council`, `security` or `solo` (`council` when the diff cannot be measured); `1` no base given and `TARGET_BRANCH` empty or unset, nothing printed (review-pr's automatic depth reads any non-zero exit as `security`, jira-run as `council`); `2` a ref with bad syntax, or `--cap` or `--plan` misused (no value, an empty or `-` value, twice, after the refs); a `--plan` path of the wrong form, an unreadable plan, a diff over the 20 MB scan cap or a bad `SENSITIVE_TOPICS` word is `council` (exit 0), not an error |
| `review-queue.sh [--plans-dir] [--all]` | `0` under the cap (or `REVIEW_QUEUE_MAX=0`); `18` cap reached: no room for one more build; `2` refused: usage, bad `REVIEW_QUEUE_MAX`, `BB_WORKSPACE`/`BB_REPO` unset or bad, build claims could not be listed, `--fixtures`/`--conf` without the test opt-in |
| `review-record.sh add <KEY> <PR> <sha40> <hunk>[=<outcome>]…` | `0` record written, prints the comment file path; `2` nothing written: a missing argument, bad key, PR id (not a plain number: no leading zero, at most 18 digits), sha, hunk, an unknown outcome, outcomes on only some hunks, or a symlink |
| `review-record.sh last <KEY> [PR]` | `0` prints the newest sha, or nothing; `2` bad key or PR id (as `add`) |
| `review-record.sh parse-comment` | `0` prints the sha; `1` the first line is not a human-review record |
| `review-record.sh` (other verb) | `2` usage |
| `run-state.sh lock` | `0` registered, prints the run id; `2` refused: linked worktree, no session, symlinked `plans`; `10` this session's registration is held by another live process (session resumed twice); `17` an older asdlc run holds the legacy lock (finish it or `force-unlock`) |
| `run-state.sh unlock [run-id]` | `0` unlocked, or not locked; `2` refused: no session, another session's run id (nothing released), or a registration not this process's (this session's claims already released) |
| `run-state.sh status` | `0` listed; `17` a legacy lock is present; `2` symlinked `plans` or `plans/.runs` |
| `run-state.sh force-unlock [--other-host]` | `0` done; `2` usage, or refused |
| `run-state.sh reset-executing` | `0` every executing plan reset or skipped (claimed live by another session); `11` at least one plan not reset: its approved part changed, or it is EDITED (re-stamp, re-approve), or it was never approved with `/asdlc:plan approve` (a stamp hash: set it pending, then approve it) |
| `run-state.sh list` | `0` |
| `run-state.sh start-branch <plan> <summary>` | `0` prints branch, `WORKTREE <path>`, and `LEGACY` in legacy mode; `1` a git step failed; `2` refused: plan not RUNNABLE, linked worktree, bad `WORKTREE_LINKS`, symlinked or tracked `.worktrees`, bad recorded branch, a file in the way of the legacy migration; `10` another session claims the plan live; `12` the plan's worktree has uncommitted changes on another branch; `13` the branch exists but the plan did not record it; `14` the recorded branch is gone; `15` progress logged but no branch recorded; `20` a worktree is in the way (you move it, nothing is removed) |
| `run-state.sh tree-path` / `tree-status <plan>` | `0` printed; `1` the plan has no worktree now (no branch, or none has it checked out), or git status failed; `2` bad input, or a recorded branch that fails start-branch's rules |
| `run-state.sh main-status` | `0` printed; `1` git failed; `2` usage, or not in a git checkout |
| `run-state.sh stage <plan> -- <path>…` | `0` staged; `1` the plan has no worktree now, or git add failed; `2` nothing staged: no path, a bad path, no such plan, bad recorded branch; `10` this session does not hold the plan's build claim, nothing staged; `23` the must-still-work check is not `MSW PASS`, nothing staged |
| `run-state.sh gc` | `0` listed (with or without findings); `1` git could not list the worktrees; `2` usage, symlinked `plans`/`plans/.runs`, a linked worktree that is not a plan worktree, not in a git checkout |
| `run-state.sh gc --remove <kind> <target>` | `0` removed; `1` git worktree remove failed; `2` refused, nothing removed: unknown kind, bad target, no longer that finding, or called from inside the worktree; `10` another session holds the worktree's plan, nothing removed; `12` the worktree has changes, nothing removed |
| `run-state.sh cleanup-plan <plan>` | `0` done; `1` git worktree remove failed; `2` refused, nothing done: usage, no such plan, not done or waiting, waiting with no `pr` recorded, bad recorded branch, called from inside the plan's worktree; `10` another session holds the claim (nothing done, or the worktree kept if it was taken meanwhile); `12` something was kept: the worktree (changes, or a real file at a `WORKTREE_LINKS` path) or a test env file not cleared |
| `run-state.sh next-slice <plan>` | `0` moved to the next slice (approved); `2` refused, plan untouched: not WAITING, no later slice, `BB_WORKSPACE`/`BB_REPO` unset or bad, `--fixtures`/`--conf` without the test opt-in; `10` another session claims the plan live; `11` the approved part changed (re-stamp, re-approve), or the plan was never approved with `/asdlc:plan approve` (a stamp hash); `16` no header block; `19` the merge is not confirmed (no PR recorded, no token, call failed, not MERGED, another branch's PR) |
| `run-state.sh` (no or unknown subcommand) | `2` usage |
| `ticket-to-prd.sh <KEY>` (deprecated) | `0` prints the PRD path; `1` config, missing key, or Jira refused the call |

### `scripts/`

| Script (verb) | Exit codes |
|---|---|
| `impact-core.sh --id … --terms … --out … --top …` | `0` written, prints one line; `2` nothing written: bad usage, bad or too many terms, no terms, pass limit reached, failed search |
| `impact-core.sh --secret-globs` | `0` |
| `ledger.sh digest\|check\|path` | `0` digest printed (also with no ledger yet), check ok or off, path printed; `1` check found a problem, path: off or unresolvable, digest: location unresolvable or a symlinked ledger directory; `2` usage, or jq missing |
| `impact-core.sh --topic-hits\|--topic-hits-all <csv> <file>` | `0` printed (hits or none); `2` bad usage, a missing or symlinked file, a bad topic word |
| `impact-scan.sh <ID> [--reset]` | `0` `impact.md` written; `2` nothing written: usage, bad ID, no `terms.txt`, plugin template missing, bad term, no terms, third pass (use `--reset`), failed search |
| `plan-approve.sh <plan>` | `0` approved; `2` refused or bad input, not approved: no such plan, STALE (re-plan), a stub or a plan that checks NEEDS_INFO or BLOCKED (refused first, before validation), not pending or a cleanly edited approved plan, a symlinked `plans/<ID>` or copy, the copy could not be written, or the plan changed while being approved; `16` no header block; `20` plan INVALID, nothing written |
| `plan-state.sh check <plan>` | `0` RUNNABLE; `10` PENDING; `11` EDITED; `12` EXECUTING; `13` DONE; `14` FAILED; `15` SKIP (also rejected); `16` MISSING; `17` STALE; `18` NEEDS_INFO; `19` BLOCKED; `21` WAITING; `2` no plan given, or a bad one |
| `plan-state.sh stamp <plan> [ticket]` | `0` stamped (pending); `2` no such plan, a stub, bad ticket, or malformed fingerprint file; `3` nothing written: header not closed, empty body, or a progress-line problem (more than one, one in a plan with no header block, or one not followed by `## Progress`); `10` another session holds the plan |
| `plan-state.sh set <plan> <field> <val>` | `0` set; `2` refused: field not status/branch/pr, bad value, a move not allowed (approved, needs-info and blocked never; a stub only to skip or rejected), `slice` or a fingerprint field; `10` another session holds the plan; `16` no header block |
| `plan-state.sh reset-executing <plan>` | `0` executing to approved (a dead claim is released); `2` not EXECUTING; `10` another session holds the plan; `11` the approved part changed, or the plan has no approval hash (never approved) (re-stamp, re-approve); `16` no header block |
| `plan-state.sh log <plan> <task> <ROLE> <VERDICT> [note]` | `0` logged; `2` bad input: role/verdict pair, task number, note, no such task, no single progress line, no such plan; `10` another session holds the plan; `16` no header block |
| `plan-state.sh replan <plan>` | `0` moved to `<ID>.plan.prev.md`; `2` no such plan, not `*.plan.md`, a stub, or executing; `10` another session holds the plan |
| `plan-state.sh stub <plan> needs-info\|blocked <reason>` | `0` stub written; `2` refused, nothing written: the plan is not a stub or a missing plan, a bad kind or ticket, an empty, multi-line or over-300-byte reason, a symlink; `10` another session holds the plan |
| `plan-state.sh unstub <plan>` | `0` moved to `plans/<ID>/last-stub.md`; `2` not a stub, or a symlink or directory at `last-stub.md`; `10` another session holds the plan |
| `plan-state.sh stub-kind <plan>` | `0` printed `needs-info` or `blocked` for a stub, or nothing for any other file (read-only, no claim); `2` usage |
| `plan-state.sh get <plan> <field>` | `0` printed (empty when the field is absent); `2` the plan file cannot be read |
| `plan-state.sh validate <plan>` | `0` VALID; `20` INVALID; `2` no such plan |
| `plan-state.sh diff-approved <plan>` | read-only. `0` no change since approval; `1` changed, prints the unified diff (approved, then current); `2` refused: usage, no such plan, not `*.plan.md`, no single `plan_hash` line, no approval hash (never approved), no copy (approved before 1.17.0), a symlinked copy or `plans/<ID>`, or a copy that is not what the approval hash covers; `16` no header block |
| `plan-state.sh progress <plan>` | `0` printed; `2` no such plan |
| `plan-state.sh slice <plan>` | `0` prints `SLICE <k>/<n> …`; `2` no such plan, or bad slice header or slices section; `16` no header block |
| `plan-state.sh report-id <plan>` | `0` printed; `2` no such plan, or bad slice header; `16` no header block |
| `plan-state.sh find-branch <branch>` / `find-pr <id>` | `0` prints the one plan; `1` no plan found; `2` refused (bad branch, an id that is not a plain number: no leading zero, at most 18 digits, symlinked `plans`) or more than one plan; `3` no plan found, run from a linked worktree. `find-pr` compares ids as written: a plan whose `pr` URL ends `/007` is never PR 7's |
| `plan-state.sh claim <plan> build\|plan` | `0` claimed (new, already mine, taken over, resumed); `2` refused: bad purpose, path not `.plan.md`, no session, no plans directory, symlinked lock path; `10` held by another live session, another host, or a record being written |
| `plan-state.sh release <plan>` | `0` released, or not claimed; `2` refused; `10` another session holds it |
| `plan-state.sh force-release <plan>` (human only) | `0` released, or not claimed; `2` refused |
| `plan-state.sh claimed <plan>` / `holds-build` | `0` printed; `2` refused (bad path, symlinked `plans`) |
| `must-still-work.sh init <plan> [--all-slices]` / `check <plan>` / `files <plan>` | `0` a line was printed (`ITEMS`, `MSW PASS`, `MSW FAIL`) or the `files` list (possibly empty): route on the words, not the status; `2` refused: usage, no such plan, a symbolic-link plan or table, no header block, no Must still work items, more than 50, a recorded tree that does not exist, a plan worktree whose main checkout it cannot enter; `10` `init` while another session holds the plan's claim, nothing written; `1` unexpected |
| `review-brief.sh diff <KEY> \| --id <ID> <base> <head> [--since <sha>]` | `0` `review.diff` written, prints a summary line; `1` git diff failed; `2` refused: usage, bad key or review id, ref not found, no merge base, a symlink |
| `review-brief.sh check <KEY> \| --id <ID> [--rereview]` | `0` `BRIEF ok …`; `2` `BRIEF invalid: …` (including a secret-like string), usage, a bad key or review id, or a symbolic link in `plans/<KEY>` or `plans/<ID>` |
| `review-report.sh must-read <report> [--diff <base> <head>]` | `0` prints the JSON (with `--diff`, a skim claim the diff contradicts is `normal`, and a docs-only diff is `skim`, each with a warning); `3` fails closed, prints tier `high`: report or section missing, more than 5 rows, unknown reason, bad hunk, a tier the rows contradict; `2` usage, a ref starting with `-`, or jq missing |
| `review-traps.sh <id> <base> <head-sha>` | `0` a `TRAPS` line was printed (matches, `0 matched` or `none: …`); `1` the match could not run (`learn_match` failed, a git read, git diff or a write failed); `2` refused: usage, an option, a bad review id, a ref that does not resolve or starts with `-`, no merge base, a symlinked `plans/` or `plans/<id>`, a `review-traps.md` that is a symlink or not a regular file |
| `review-tests.sh prepare <id> <head-sha40> [--base <sha40> \| --onto <ref>]` | `0` trees made (or this session's own reused), prints `head:`, `base:`, `head_sha:`, `base_sha:`, `results:` (the absolute path of the results file), `key:`, `suffix:`, `port:`; `1` a git step failed (what was made is cleaned up); `2` refused: usage, a bad id or sha, a commit the repository lacks, no `TARGET_BRANCH` and neither `--base` nor `--onto`, both together, an `--onto` ref that fails its text check (`^[A-Za-z0-9._/-]+$`, no leading `-`) or does not resolve, a bad `TEST_ENV` or `WORKTREE_LINKS`, no session, a suffix another run uses, no free port, a damaged state, a tracked `.asdlc/test.env` in the pull request; `10` another live session (or machine) owns the id's state, or another prepare of it runs; `20` a directory is in the way, or trees an earlier review left were kept |
| `review-tests.sh summary <id> [--no-ledger]` | `0` the `TESTS` line printed (and the ledger event written, unless `--no-ledger`, for a retry); `2` no state, or a missing, symbolic-link, oversized or malformed results file, or a count of `New failing:` lines that is not the new-failure count (50 at most), nothing written; `1` the facts file could not be written |
| `review-tests.sh cleanup <id>` | `0` cleaned up, or nothing to clean up; `2` refused: usage, a damaged state; `10` another live session (or machine) owns the state, or another prepare or cleanup of the id runs; `12` a tree was kept (changed HEAD, tracked changes, not a worktree of this repository); the state stays |
| `review-tests.sh path <id>` | `0` printed; `1` no state; `2` usage or a damaged state |
| `test-env.sh write <plan> [--tree <dir>]` | `0` written, prints `path:`, `key:`, `port:`; `2` refused, file not written: usage, bad plan or tree, bad `TEST_ENV`, symlink, tracked file, a file test-env.sh did not write, a suffix another build or a review's trees use, no free port, port race lost three times, plan-state.sh failed; `10` this session does not hold the plan's build claim, or the file belongs to another session's live build |
| `test-env.sh clear [<plan>] [--tree <dir>]` | `0` cleared, nothing to clear, the tree is gone, or the file is another plan's run (left); `2` refused: usage, bad plan or tree, tracked file, a file test-env.sh did not write, symlink, several recorded trees and no plan named; `10` the file belongs to another session's live build (left) |
| `test-env.sh show [<plan>] [--tree <dir>]` | `0` printed; `1` no file, or the tree is gone; `2` refused (as clear) |
| `tour-git.sh fetch\|head\|show\|diff\|changed …` | `0` done; `1` `head`: no `origin/<branch>` (fetch first), or `show`: git grep printed nothing (path not in the branch, or an empty file); `2` refused: bad ref, path or sha, or unknown form; other git failures return git's own code (`128` for a missing ref) |

### `hooks/`

| Script (verb) | Exit codes |
|---|---|
| `edit-guard.sh` (PreToolUse on Edit, Write, MultiEdit, NotebookEdit) | `0` the edit is allowed: guard off, no live build claim in a plan worktree, path outside the main checkout or inside `plans/`, `prds/` or the build's worktree, or any error of the guard itself (fails open, one warning line); `2` refused: with `EDIT_GUARD=on`, a write into the main checkout during a plan-worktree build (the stderr line is the reason the model sees) |
| `mcp-capture.sh` (PostToolUse capture) and `mcp-capture.sh bb` | `0` always; when a request is open the model gets a receipt instead of the response, also when the capture fails |
| `mcp-capture.sh guard` (PreToolUse on addCommentToJiraIssue, editJiraIssue) | `0` the call goes through (no request open for the ticket, or jq missing: fails open); `2` the call is blocked: while a request is open for the ticket, an issue edit, a comment edit, or a comment whose first text is not the pipeline marker; while any session has any ticket or search request open, an `issueIdOrKey` that is missing or not a canonical key |

## Tune
- Status names (`STATUS_*`) must match your board exactly; `jira-setup.sh check` verifies them.
- Bitbucket auth defaults to Bearer; set `BB_AUTH=basic` (plus `BITBUCKET_EMAIL`) if yours is a
  personal API token that Bearer rejects.
- Council review is ~4x solo. It's chosen by `review-mode.sh` from the actual diff — tune with
  `REVIEW_COUNCIL_FILES` (default 10), `REVIEW_COUNCIL_LINES` (default 400), and
  `REVIEW_COUNCIL_PATHS` (regex of paths that always force council).
- `REVIEW_SECURITY_CONTENT` is a case-insensitive POSIX ERE (`grep -Ei`) run on the lines a PR adds,
  outside test and doc files (`tests/`, `spec/`, `__tests__/`, `test_*`, `*_test.*`, `*.test.*`,
  `*.spec.*`, `.md`, `.markdown`, `.rst`, `.txt`, `.adoc`), only when no council rule fired. A hit makes
  `review-mode.sh` print `security`; its reason names up to 3 hits as `path:line [match]`, the match
  only. The default matches cookie, CSRF and host-check settings, subprocess, shell, tmux and pty
  calls, auth and route declarations, unsafe loaders and file responses. Keep the value single-quoted
  (it holds both quote characters). Empty turns the rule off; an invalid regex counts as council.
  The rule never scans removed lines (deleting a guard adds none), files on the test and doc paths
  above, or mode-only changes. Files git treats as binary are read as text (a UTF-16 file byte by
  byte, so its words don't match), and a moved file counts as all added lines. So `solo` means no
  added line matched; it does not mean the PR has no security-relevant change. A solo review still
  reads the whole diff against the threat checklist, removals included, and `--security` forces the
  security depth. The hit path in the reason is cut to 80 printable bytes.
  The security depth costs ~2x solo. A plain `/asdlc:review-pr` reads this key too (from
  `.asdlc/jira.conf` when the repo has one, else the default), so it tunes the automatic depth as well.
- `REVIEW_QUEUE_MAX` (default 3, `0` = off) caps how many of the plugin's own PRs may wait for a human
  review before a run stops executing (exit 18 from `review-queue.sh`; see Human review).
