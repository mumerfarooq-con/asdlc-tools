# Changelog

All notable changes to the `asdlc` plugin are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the plugin adheres to [Semantic Versioning](https://semver.org/).

Every PR that changes plugin content (commands, agents, PDQC assets) must bump the version and add an entry here — `/plugin update` delivers changes reliably only when the version moves.

## [1.33.1] - 2027-01-02

The replay harness's test rules and the review tester's commands now take a shape that Claude Code's permission rules can match.

### Fixed

- **Test commands in a headless review.** Claude Code checks each part of a compound command on its own, so a rule such as `Bash(cd '<tree>' && pytest)` never matches, and a `cd` with `git` in one command is always denied when nothing can ask you. The review tester (`/asdlc:review-pr --tests`) now reads the merge base's files with plain `git show <sha>:<file>`, runs git in a tree only as `git -C '<tree>' diff` or `rev-parse`, and runs each test command as `cd '<tree>' && <the base's command>`, with nothing else in the same call. A `cd` inside your project needs no permission, so a rule for the test command alone (for example `Bash(npm test:*)` or `Bash(python -m pytest:*)`) covers it. A test command denied at the head is reported as an environment problem, a denied re-run at the base falls back to comparing the changed files, and neither is retried in another form; a denied import check alone is no longer an environment problem.
- **The replay harness's `--allow` rules** (a maintainer tool, not part of the plugin) are now the test command alone, from a fixed list of test-runner shapes (`pytest`, `python -m pytest`, `.venv/bin/python -m pytest`, `npm test`, `go test`, `cargo test` and a few more). Shells, launchers, interpreter one-liners, variable prefixes, wildcards and compound commands are refused. Because a rule can now match anywhere in the clone, the clone's root also gets its own test env file with a throwaway database name (a `{port}` in a template is filled with `0` there).

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.33.0] - 2027-01-01

`--tests` can now run in a headless review, with consent given for one exact commit.

### Added

- **`--tests-consent <sha>` on `/asdlc:review-pr`** (with `--tests`). It counts only when the run cannot ask you (a headless or scripted run): the tests then run only if the sha is exactly the PR's head commit, and the run prints the author, fork and risk lines it would have asked about. Another sha means the review reads code only. In an interactive session the flag changes nothing: you are still asked. "Cannot ask" means the question tool is not available at all: a question you decline, dismiss or leave unanswered counts as "declined", and the flag is not looked at. `/asdlc:jira-run` never passes it. The one scripted caller is the maintainers' replay harness, whose cases file is the owner's confirmation.

### Changed

- The replay harness (a maintainer tool, not part of the plugin) gains `+tests` review arms, with dependency folders copied into the blind clone, the test settings kept outside it, and a record of what the tests found.

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.32.0] - 2027-01-01

`/asdlc:review-pr --tests` runs the project's tests on the PR as part of the review. It is opt-in: without the flag a review reads code only, as before.

### Added

- **`--tests` on `/asdlc:review-pr`** (any depth, GitHub, Bitbucket or a local branch). Before any of the PR's code runs, asdlc asks you once. The question names the commit, the provider account that opened the PR (unverified) and whether it comes from a fork (unknown counts as a fork), and says what the PR's tests could do on your machine. Answer "review code only" and no test runs at all. Then the tester runs the project's test commands, taken from the merge base, in a throwaway copy of the PR, and runs any failing test again at the merge base. A test that fails at the PR and passes at the base is a new failure. The copies are removed before any reviewer starts.
- **Reviewers read the results.** Each new failure is a `[tests: <test>]` finding; tests that already failed, or an environment that could not run them, are reported but never block. A change to the test setup (runner configs, skips) is judged as a `[tests-setup]` finding. Reviewers never see the tester's free text: `review-tests.sh summary` writes a small facts file (fixed lines only, with each failing test's name checked) and reviewers read that, never the tester's own file. The report's `Tests run:` line says what the tester ran.
- **`review-tests.sh prepare --onto <ref>`**: the merge base is taken from the PR's own base branch, so `--tests` needs no `.asdlc/jira.conf`. `prepare` also prints the results file's absolute path, and `summary` writes `plans/<id>/review-tests.facts.md` and ends its line with that path.

### Changed

- The council chair treats a confirmed `[tests: …]` finding as blocking, like the other floored findings.
- The fix loop repeats the checks that can skip the tests at the new commit, and prints why tests did not run (declined, cannot ask, base not resolved). The Bitbucket author shown in the question is the account nickname.
- After fixes, the tests run again at the new commit; you are asked again unless the new commits are only the fixer's own. In a council review the correctness reviewer reads the new results before the chair.
- With `--tests`, the correctness reviewer runs no suite of its own; when you answer "review code only", no reviewer runs any test.
- `/asdlc:jira-run` does not pass `--tests`: its build already runs the suite.

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.31.0] - 2027-01-01

Groundwork for running the project's tests during a review. No command uses it yet: `/asdlc:review-pr --tests` comes in 1.32.0, so nothing you run changes.

### Added

- **`scripts/review-tests.sh`** (`prepare`, `summary`, `cleanup`, `path`). It checks a PR's head and its merge base out into two detached trees inside the repository (`.worktrees/review-<id>` and `-base`), with the project's git hooks and fsmonitor switched off so no checkout hook from the PR runs. Each review gets its own test env file (key `review-<id>`, its own database suffix and port), dependency folders linked (`node_modules`, `.venv`), and never `.env` files. A state file records which session owns the trees, so two reviews of the same id never clean up each other's trees; a dead owner's trees are cleared. `cleanup` removes a tree only when it still holds the recorded commit and nothing tracked changed, and names the test databases to drop by hand. `summary` reads the results file and writes a `review_tests` event to the run ledger.
- **The tester's review mode.** `prd-tester` can run a review's tests: commands and accepted skips come from the merge base (never from the PR), each command runs once in the head tree, and only the head's failing tests run again in the base tree, so a failure counts as new only when it fails at the head and passes at the base. It never installs anything or changes code, and notes when the PR changes dependencies or the test setup.

### Changed

- Builds' port and database-suffix checks and `run-state.sh gc` know review trees: a live review's port and suffix are never reused, its env file is not an orphan, and a leftover review tree is listed as `review-worktree` (removed only with `gc --remove review-worktree <path>`).
- `ledger.sh digest` counts review test runs.

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.30.0] - 2026-12-31

`/asdlc:review-tour` now records how each answer compared with the code, so the run ledger can show the bugs a person caught that the AI review missed.

### Added

- **Tour outcomes.** For each hunk you answer, the tour records an outcome: `match`, `partly`, or, when your answer does not match the code, one of `mismatch-code` (the code was wrong) and `mismatch-reader` (your reading was wrong). Only on a mismatch does the tour ask one more question, "Was the code wrong, or your reading of it?"; if you don't say, the outcome is `mismatch`, and the tour never decides for you. You can also say "your check was wrong", and the tour checks again. Skipped hunks are still not recorded.
- `review-record.sh add` takes `<path:start-end>=<outcome>` (every hunk or none). Plain hunks work as before.
- **The outcomes stay local.** They go into `plans/<KEY>/human-review.jsonl` and the run ledger (`review_tour` event: counts only). The comment posted on a Bitbucket PR is unchanged, so a teammate's PR does not show who misread what.
- **`ledger.sh digest` reports review tours:** hunks answered, counts per outcome, and the code mismatches next to the risk tier the AI review gave the PR at the time ("no report" when there was none). The tier is a PR-level proxy, not a rating of the hunk.

### Upgrading

- Nothing to do. Old records stay readable; tours before 1.30.0 are not in the ledger. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.29.0] - 2026-12-31

The run ledger now shows which plan sections people fix before they approve.

### Added

- **Approval edits in the run ledger.** While the ledger is on, `stamp` keeps a copy of the stamped plan's approved part in `plans/<ID>/.stamped.md` (next to `.approved.md`; keep `plans/` git-ignored). When the plan starts executing, the ledger records how many lines the person changed in each required section (What else uses this, Must still work, Changes, Tests, Risk, other) before approving: counts only, whitespace and blank-line changes ignored. Answering open questions and `human accepted:` notes are counted apart, because approval requires them. With the ledger off, no copy is written, and a stamp removes an older one.
- **`ledger.sh digest` reports approval edits:** plans approved with and without planner edits, median sections and lines changed (over the edited plans only), changed lines per section and plans touching each, and the forced answers, per plan and overall.

### Changed

- `ledger.sh digest --since` pairs each phase over all events first, then keeps the samples that end on or after the day, so a phase that crosses the day is no longer lost.
- `ledger.sh` skips a ledger file over 20 MiB with a note, and `check` reports a ledger directory you do not own. The writer refuses such a directory, too. `ASDLC_LEDGER_HOME` should be a private directory.
- `ledger.sh check` reports a rotated ledger file that is a symlink, not a regular file or not readable; `digest` skips an unreadable file with a note and says so when it skipped everything.
- With the ledger off, `review-report.sh` and `plan-state.sh` do no ledger work at all.

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.28.0] - 2026-12-30

A local run ledger: where the time goes, with no ticket text.

### Added

- **Run ledger.** Planning, plan status changes, task verdicts, ticket checks and review steps now append one line each to `~/.asdlc/<slug>/ledger.jsonl` on your machine: enumerated words, numbers, ticket keys and hashes only, never a note, reason, branch name, path or ticket text (any id that is not a ticket key is hashed). One file per repository, shared by its clones and worktrees; no repository name is written. Nothing is sent anywhere and nothing is written in the repository. It adds no step, prompt or output, and a ledger that cannot be written is skipped without changing what any script prints or returns.
- **`scripts/ledger.sh`.** `digest [--id <ID>] [--since <YYYY-MM-DD>]` prints the count and median minutes of planning, stamp to execute (includes the wait for approval), task build and AI review, per plan and overall, with verdict counts, the tier mix, review modes, queue-full counts and ticket-check results (needs jq). `check` says whether the ledger is off, ok or broken and why; `path` prints its location.

### Upgrading

- Nothing to do. The ledger is on by default; set `ASDLC_LEDGER=0` in the shell that starts Claude Code, or under `env` in your settings, to turn it off. `ASDLC_LEDGER_HOME=<absolute dir>` moves it.
- A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.27.2] - 2026-12-30

The tester's prompt has one section per mode, and the config reader never parses a cut-off line.

### Changed

- **`prd-tester` has one section per mode.** The rules every mode uses (the test env file, what counts as a missing tool, accepted skips) come first, under *Shared rules*; then baseline mode, must-still-work mode and task mode. Baseline mode no longer points ahead to a rule defined inside the task steps. The wording of each rule is unchanged, and so is what the tester does.

### Fixed

- **A project config over 64 KB is read up to its last whole line.** `asdlc_conf_values_at` (used by `review-traps.sh` and `review-report.sh`) cuts the config at 64 KB as before, and now drops the line the cut ends in, so a cut value such as a half path is never used: that key gets its default.

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.27.1] - 2026-12-30

Small fixes from earlier reviews: one reader for the project config at a commit, one review-id rule, and safer write scripts.

### Fixed

- **A failed status read after a Jira move is exit 3, not 1.** Over REST, when the status cannot be read back after the transition call, or comes back empty, `jira-transition.sh` prints `NOT MOVED: status unreadable after the transition (the call was made; do not repeat it)` and exits 3. Before, it exited 1 with a generic HTTP error, which looked like the call had not been made.
- **`bb-open-pr.sh --description-file` checks the text for secrets.** A description that looks like it holds a token is refused (exit 2) before any request, as the reviewer brief already was.
- **The secret check knows two more shapes:** Bitbucket tokens (`ATBB…`) and JSON web tokens. It is a best-effort check, and its comment now says so.
- **`review-report.sh must-read --diff` fails closed when it cannot read the config at the head.** It then counts no path as a doc and says `the config at the head could not be read: no path counts as a doc`. Before, it used the default paths, which could count a custom access-rules or known-traps file as a doc.
- The PR description says `TEST PASS (no note)` for a passing task with no note, not an empty line.
- Over MCP, each receipt of a transition names its next step: after the transitions read, `jira-transition.sh --from-mcp`; after the move, `--verify-args` and then `--verify-from-mcp`, never the move again; after a status read, which can come before or after the move, both, with the rule never to repeat the move.

### Changed

- **One reader for `.asdlc/jira.conf` at a commit.** `review-traps.sh` and `review-report.sh` now share `asdlc_conf_values_at` in `jira/scripts/lib.sh`: the file only when it is a regular file at that commit, its first 64 KB, parsed and never sourced. The output of both scripts is unchanged.
- **One review-id rule.** `ASDLC_REVIEW_ID_RE` and `asdlc_is_review_id` in `scripts/key-lib.sh`; `review-traps.sh` and `review-brief.sh` use them, and a test compares `/asdlc:review-pr`'s copy with them.
- The security reviewer flags a diff that adds or changes an `Expected skip:` line in root `CLAUDE.md`, because such a line silences the project's own test gate. `/asdlc:implement-prd`'s wrap-up prints each accepted skip's text, not only the count.
- The tester counts a renamed or re-parametrized test as removed, and a "fewer tests run" note says it is a count only.
- `/asdlc:jira-run` states the one-command rule for its pre-approved scripts, as `/asdlc:implement-prd` does. `/asdlc:merged` says what else its exit 2 can mean.

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.

## [1.27.0] - 2026-12-30

A reviewer brief without Jira, one line for a high tier in every mode, and the known traps in every review.

### Added

- **`/asdlc:review-pr --brief`.** After an `APPROVE`, a reviewer brief for any PR or local branch, with no Jira: what a person must check, tests first. It works in every depth and costs one more agent. `--brief-plan plans/<ID>.plan.md` gives the plan to compare the change with, and implies `--brief`; without a plan the brief says so. The brief is written to `plans/<id>/review-brief.md` and is posted as a PR comment only after you confirm (GitHub, or Bitbucket over REST). Otherwise it stays local, and review-pr says so. Without `--brief`, an approved review ends with a one-line hint, and `/asdlc:implement-prd` suggests `--brief-plan` in its last line. The brief needs a review id like `42` or `feat-x`; an id that starts with `.`, `-` or `_` skips it with a one-line reason.
- **The known-traps step, in every review.** Before any reviewer runs, `review-traps.sh` matches the names the diff adds against the project's known-traps file. It reads the file at the merge base, so a PR cannot remove a trap from its own review, and it needs no Jira config. The reviewers get the matched entries and check the diff against each Rule. A broken Rule is a finding tagged `[trap: T-<n>]`, at least MAJOR. In the council it does not force `REQUEST_CHANGES` on its own; in solo and the security depth any MAJOR already does. The chair never reads the entries. The run prints `Known traps: <k> matched (<n> entries)`.
- **`jira-setup.sh check` looks up each known trap's `Test:` line.** It warns when the line is not `<path>::<test name>`, when the path is refused, when the file is missing, or when the file has no definition line for the name. A test marked `(lands with <KEY>'s fix)` is said to be maybe not there yet. These are warnings only.
- **`/asdlc:merged` suggests `/asdlc:jira-trap`** for a merged bug with a "caused by" link, with the merge commit to pass as `--fix`. It reads only the ticket that `/asdlc:jira-run` saved, through the new `jira-context.sh trap-hint <KEY>`. A bug that already has a known-traps entry gets no suggestion. It never runs the command: a person does.
- `review-brief.sh diff --id <ID>` and `check --id <ID>`: the brief's script takes a review id as well as a ticket key. `review-brief.sh diff --id` and `review-traps.sh` each print one warning when `plans/<id>/` is not git-ignored.
- `/asdlc:review-pr --no-hints`: no brief hint and no tier-high lines. `/asdlc:jira-run` passes it and prints its own line.

### Changed

- **One line for a high tier, in every mode.** The report, the brief, `/asdlc:review-pr` and `/asdlc:jira-run` now say: `Before merge, a person reads these rows: a teammate's approval where the team has one; working alone, read them yourself with /asdlc:review-tour.` The old line asked for a teammate's approval on Bitbucket, which did not fit a GitHub PR or a person working alone. On an `APPROVE` with tier high, review-pr also prints `APPROVE with tier high: no blocking defects found; a person must still read the rows before merge.`
- **The report says what the tier means**, under its tier line: `The tier says where a person must look, not whether this review found defects.`
- **review-pr gets the tier from `review-report.sh` in every depth**, after the verdict, checked against the diff. It relays the tier, the reasons and any warning, never the report's own wording. A tier it cannot read is `high`.
- **A docs-only change is tier skim, checked against the diff.** When every changed path is a doc, `review-report.sh must-read --diff` makes the tier `skim` (docs-only), whatever the report says, with a warning. A doc is a file ending in `.md`, `.rst` or `.adoc`, except `CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md` and `GEMINI.md`, anything under `.claude/`, `.github/`, `.cursor/`, `.windsurf/`, `.clinerules/`, `.kiro/`, `.continue/`, `.asdlc/`, `commands/`, `agents/`, `skills/`, `hooks/` or `prompts/`, the two review checklists, and the access-rules and known-traps files. A symbolic link or a submodule is never a doc, and a non-ASCII path is read by its real name. The same rule now checks a skim claim. A file is a doc by its ending only: a `.txt` file, or a code file under `docs/` such as `docs/conf.py`, no longer counts, so such a change is tier normal.
- **`learn_match` counts every topic word on a line.** The shared search's new `--topic-hits-all` reports each word a line names, so the matcher no longer drops a capped word and runs again, and `LEARN_TERM_PASSES` is gone. The order of the terms no longer changes which entries match. Two corner cases change: a word hidden behind an uncapped one on the same token now counts toward the cap of 2 entries, and a token that names two topics now reports both (on the access rules, a token naming `access` and `payment` now meets `payment`). Every other result is the same.

### Upgrading

- Nothing to do. A session that is already open keeps the version it loaded: run `/reload-plugins` in it, or start a new session.
- A review without Jira writes files with plan or ticket text under `plans/<id>/`. Add `plans/` and `prds/` to `.gitignore`; `jira-setup` checks this only when Jira is set up.

## [1.26.1] - 2026-12-29

Two flaky checks in the test suite made deterministic; one of them was a real fail-open in the claim check.

### Fixed

- A process table that cannot be read no longer makes a live claim look dead. When `ps` failed or printed nothing for a session's process (it can, now and then, on a loaded machine), `asdlc_pid_live` said the process was gone, so a second session could take over a claim that was still held and both sessions then ran. It now asks `kill -0` as well: a process that still answers counts as running, and the claim is refused with exit 10. A process that is really gone is still dead, so crashed sessions are still taken over as before.
- The test that checks every script's `# Exit codes` header no longer fails now and then on the longest header. It matched with `grep -q` behind a pipe; `grep -q` stops at its first match, the writer of the header could then be killed by SIGPIPE, and under `pipefail` that was read as "code missing". It reads all its input now. A new test with a header far over a pipe's buffer pins it.
- The same early-exit trap is closed across the shell code. A producer piped into `grep -q` (or `head -n1`, or an `awk` that exits early) can be killed by SIGPIPE under `pipefail`, and the pipeline then reports failure although the answer was found. The product sites (the ticket-state, setup, review-mode, ticket-check and plan helpers, the edit guard, and the first-line reads in `gc-lib.sh`, `tree-lib.sh`, `run-state.sh`, `jira-transition.sh`, `jira-context.sh`, `trap-write.sh`, `learn-draft-lib.sh` and `impact-core.sh`) now read all their input, or read a file with `sed ...q`, or cut a variable. The same goes for every test site. A new hygiene check fails when any script under `plugins/` or `tests/` pipes into `grep -q`, unless the line says `# pipe-q-ok: <why>`.
- The 20-sessions race tests print every racer's exit code and output when they fail, so a failure can be read from the log.

### Upgrading

Nothing to do.

## [1.26.0] - 2026-12-29

An internal clean-up of the shell libraries. No change in what the commands do, except one small tightening of the key check.

### Changed

- `learn-lib.sh` is split. `learn-draft-lib.sh` now holds the known-trap draft pieces (next id, insert point, hashes, the tree fingerprint, the record, the since-gather check and the draft check), and `key-lib.sh` holds the small key and file helpers (`asdlc_is_key64`, `asdlc_plain_file`, `asdlc_hex_of`). `learn-lib.sh` keeps the learn-loop code. The moved code is unchanged.
- One key rule. The ticket-key pattern is written once, as `ASDLC_KEY_RE` in `key-lib.sh`, and every shell copy is built from it. Copies in jq, awk and the hooks that source no library stay as literals, each marked with a comment. A new test checks that all copies agree.
- `asdlc_is_key` now runs under `LC_ALL=C`, so a non-ASCII letter is refused in every locale. Before, some locales could accept one. This is a tightening; real ticket keys are ASCII and are not affected.
- One test-seam gate. `asdlc_test_seam` in `lib.sh` is the one place that reads a test-only value, and only when `ASDLC_TEST_FIXTURE_CHECK=1` and the value has the right shape. The trap scripts use it instead of their own gates. The test helpers are tidied, and new tests cover the key rule and the seam gate.

### Upgrading

- Nothing to do. No behaviour change otherwise.

## [1.25.0] - 2026-12-29

The trap drafter can write only its draft, and a one-word ticket term no longer names an access-rules entry.

### Added

- **The trap drafter's write scope, in the edit guard.** An always-on rule (not tied to `EDIT_GUARD`) refuses any Write or Edit by the `trap-drafter` agent except `plans/<BUG>/trap/draft.md` of a gathered bug. It fails closed. It needs a Claude Code that sends `agent_type` (current versions do), and a timed-out or killed hook does not block.
- **`/asdlc:jira-trap` pre-approves its one Jira read** (`getJiraIssue`). No Jira write is pre-approved.

### Changed

- An access-rules entry is no longer named by a ticket term that is a single identifier part (`Gadget`, `email`, `join`); terms of two or more parts (`my_quota`, `OrderLineItem`, `is-visible`), shared topics and known-trap entries match as before.
- The key check in `learn-lib.sh` now also caps a key at 64 bytes (the helpers `asdlc_is_key64`, `asdlc_plain_file` and `asdlc_hex_of` live there once, and the trap scripts use them).
- The known-traps tests are split into smaller files; no check was dropped.

### Security note

- The main session reads the draft as data in the Show step of `/asdlc:jira-trap`. A crafted draft could steer a session in accept-edits or bypass mode to edit the docs files. This is not fenced, because builds legitimately update the access-rules file. The backstop is `trap-write.sh`'s fingerprint re-check, and the draft check's advice to diff and restore.

### Upgrading

- Nothing to do.

## [1.24.0] - 2026-12-29

After a bug escaped, `/asdlc:jira-trap` drafts its known-traps entry and a guard test, and writes the entry only after you say yes.

### Added

- **`/asdlc:jira-trap <BUG> [--cause <KEY>] [--fix <commit>]`**, human-invoked only. It gathers the bug's saved context, the causing tickets' plans and the fix diff (fetching the ticket read-only under a claim only when there is no plan and no context, and never over an existing plan), runs the drafter in the foreground, checks the draft, and shows the entry and the guard test with the first 12 hex of the draft's hash: `Write T-<n> (draft <12 hex>)? yes / no / change: <what>`. Only your literal `yes` runs the writer; `change:` redrafts and asks again. It makes no Jira write and never commits; the guard test stays in `plans/<BUG>/trap/draft.md` for you to add with the fix.
- **`known-traps.sh`** (`next-id`, `gather`, `prepare`): the script half of a draft. `next-id` never reuses an id (a malformed heading counts too). `gather` writes `plans/<BUG>/trap/` (the drafter's inputs, the fix diff without secret files, and a record of the next id, the allowed causes, both docs files' hashes and a fingerprint of the working tree); with no saved context it exits `3` (no plan) or `4` (a plan exists) and writes nothing; it refuses (`2`) a missing known-traps file (create it with `/asdlc:jira-setup`) and a bug that already has an entry. `--conf` and `--fixtures` are refused outside tests. The fix diff is `--fix <commit>`, else the bug plan's branch (unmerged, or merged by a merge commit); with no cause link the cause is `unknown`, or `--cause <KEY>`. `prepare` checks the draft format, the id and causes, and that nothing changed since gather, and prints the draft's hash.
- **`trap-write.sh`, human only**: the one writer of a known-trap entry. No command or agent pre-approves it, so in the default permission mode Claude Code asks you to allow each call and shows the full hashes (a bypass mode does not ask). It writes from one copy of the draft and of the gather record, only when both hashes match, nothing changed since gather and the bug has no entry yet, inserts the entry block newest first, atomically, and leaves the file byte-identical on any refusal.
- **`jira-context.sh links <KEY>`**: a ticket's "caused by" and "relates to" links from the saved data, with no network and no config. Only keys and plan paths are printed (`CAUSE <KEY> <plan>`, `RELATED <KEY> <plan>`, at most 10, causes first).
- **The `trap-drafter` agent** (Read, Glob, Grep and Write; no shell, no edit). It reads the files gather lists, treats ticket text, plans and the diff as data, and writes only `plans/<BUG>/trap/draft.md`. 18 subagents now.
- `learn-lib.sh` gains the draft's pieces: the next id, the hashes, the tree fingerprint, the gather record, the draft check and where a new entry goes.

### Upgrading

- After `trap-write.sh` prints `WROTE T-<n>`, commit the known-traps file yourself: the command never commits.
- Answer the permission prompts of a `/asdlc:jira-trap` run with a plain yes. "Don't ask again" rewrites `.claude/settings.local.json`, which is in the gather fingerprint, so the draft is refused with `files changed since gather`; run the command again.

## [1.23.0] - 2026-12-29

The planner and the plan critic now act on two per-project files, the access rules and the known traps.

### Added

- **Three impact.md header lines.** `Known traps matched:` and `Access rules matched:` list the entries that share a term with the change, or a sensitive topic that both the entry and a term name (the term `badge_level` meets `badge_level`, `BadgeLevel`, `badge_levels` and `badge_level_id`). A term that more than 2 entries name counts for none of them, and on the access rules the topics `access` and `permission` do not count: on 20 real plans this cut the access warnings from 152 to 48. At most 20 are listed, then `(+<n> more)`. `Access topics:` lists the topics that count as access: `access`, `permission` and your `SENSITIVE_TOPICS` words. `asdlc_topics project` prints only the project's words. A missing file, a refused path or a failed match is said in the line, and the scan still finishes.
- **Four validate warnings**, warn only (a plan never becomes INVALID):
  - W1: a known trap that matches the change's terms is not cited in Context used.
  - W2: an access-rules entry that matches the change's terms is not cited in Context used.
  - W3: the plan's Topics names an access topic, no access-rules entry is cited, and no `access rules missing for <thing>` open question is there.
  - W4: a task's `Files:` line names a file where an access check lives, while no task's `Files:` line names the access-rules file.

  They run only for a plan whose impact.md has the new lines. They read impact.md's header for the gate and the topic words, and recompute the match from `terms.txt`, the config and the two docs files.
- **Planner rules 16 and 17 and plan-critic check 15:** cite each known trap that applies and follow its Rule; cite the access-rules entry for each protected thing a change touches, or ask `access rules missing for <thing>`; a plan that changes an access rule updates its entry.
- **`jira-setup.sh check` counts the entries** of both files and warns about a missing or empty field, a bad heading or date, and a repeated heading or id.
- `learn-lib.sh`, the one library for the path rule, the entry parsers and the match.

### Changed

- Plan-critic check 6 also asks that every known trap that applies is cited and followed. Planner rule 5 asks, for a bug caused by a linked ticket's work, what that earlier plan missed. The plan template's hint reads "Access rules and traps".
- **One path rule for `ACCESS_RULES_PATH` and `KNOWN_TRAPS_PATH`**, used by `jira-setup.sh`, the impact scan, validate and the worktree warning. The reviewer prompts keep their own prose copy of the allowed characters (they read the config at the merge base), and a test keeps it equal to the script's.
- The hygiene test's word pass now covers `tests/` as well.

### Upgrading

- Plans scanned before 1.23.0 add no warning. Re-run the impact scan (`--reset`) to get the new lines.
- A config value for either path that is not a plain relative `.md` path (no `..`, no symbolic link, not under `.worktrees`, `plans`, `prds`, `.asdlc` or `.github`, with no `.git` or `.claude` part at any depth, not named `CLAUDE.md` or `AGENTS.md` at any depth, and the two different) is now refused: `jira-setup.sh` fails, the scan shows `(refused)`, and the default is not used in its place.
- Both files ship empty. The planner cites nothing until a human fills them.

## [1.22.2] - 2026-12-28

The slowest test files are split, so a full parallel run is no longer held up by one file.

### Changed

- `test-context.sh` (about 680 s alone, the floor of every parallel run) is now five files, `test-ticket-check.sh` three and `test-test-env.sh` three, each about 140 s or less. Shared setup lives in `context-common.sh`, `ticket-check-common.sh` and `testenv-common.sh`. Every assertion is kept; the ticket-check decision-table coverage check now runs per file, and together the files' declared rows must cover the README table.
- `run.sh --changed`: a changed shared part next to the tests (`x-common.sh`) selects the test files that source it, and a script named only in a shared part selects them too.
- The hygiene test checks that every `test-*.sh` the runners pick up is a test (it calls `finish`).
- `run.sh` drops a deleted test file's line from this machine's times file.

A full parallel jira run now takes about 5 minutes on a Mac (was about 8 in 1.22.1, about 40 serially).

## [1.22.1] - 2026-12-28

Faster tests, and a test suite that no longer depends on the developer's git setup.

### Changed

- **The test runner runs files in parallel.** `tests/jira/run.sh [-j N] [--changed] [name]` (also used by `tests/ovo/run.sh`) runs the test files concurrently, slowest first, one log per file printed in order; `-j 1` keeps the old serial run. The full jira suite goes from about 40 minutes to under 8 on a Mac, and CI runs it with `-j 4`.
- **`run.sh --changed`** runs only the test files that cover what changed since `main` (following which scripts source which), plus the hygiene test; for agents and quick local runs.
- **One suite lock across worktrees**: two full runs queue instead of competing; a status file shows progress. CONTRIBUTING.md says only the orchestrating session runs the full suite.
- **Fewer process starts in hot paths** (one `tr` for the whole topic list; no `dirname`/`basename` forks in `review-mode.sh`, `plan-state.sh`, `ticket-check.sh`, `run-state.sh`, `jira-context.sh`): about a third fewer per call; behaviour unchanged.

### Fixed

- **The tests used the developer's global git config**, so every sandbox commit was signed with their key and depended on their ssh-agent. The tests now use a test-only git config (no signing, no system config, no hooks, no auto gc) and, on macOS, call git directly instead of through Apple's wrapper.
- A "dead" PID reused across long or parallel runs could clash with a live process; the tests now use a PID the system never assigns.
- `run.sh --changed` matches file names with regex characters (`(`, `[`, `+` …) literally, so it no longer picks too few tests; outside a git checkout the lock lives in a private per-user directory.
- Two test checks piped a whole file into `grep -q` under `pipefail`; when `grep -q` exited early the producer could die of SIGPIPE, failing the hygiene test on CI at random or passing a review-record check falsely. They now read here-strings.

## [1.22.0] - 2026-12-28

A build now fails when a "Must still work" item has no test or a failing one, and no commit or PR is made until a script says every item is mapped.

### Added

- **`must-still-work.sh`** (`init`, `check`, `files`) and `msw-lib.sh`: a script, not the tester, decides whether each plan "Must still work" item (and, on the last slice, each `Example:` line) maps to a named test that exists or to a manual check with steps; `check` prints `MSW PASS …` or `MSW FAIL …` with ids and counts only.
- **`ticket-check.sh examples <KEY>`** prints `EXAMPLES <n>`; `plan-state.sh validate` warns when the plan has fewer `Example:` lines than the ticket's examples; the last slice's check fails on it (`examples <m> of <x>`).
- **A must-still-work mode for `prd-tester`** (fills the script-written table by unique hint; replies `MSW DONE …` and `Files:`) and **a fix mode for `prd-executor`** (fixes application code for failing rows; never edits the tester's tests; `EXECUTOR DONE` or `EXECUTOR BLOCKED`).
- **Planner rule 15 and critic check 14** for `- Example:` lines under Tests, and an `- Example: <…>` hint line in the plan template.
- **`run-state.sh stage` refuses with exit 23** unless the plan's must-still-work check is `MSW PASS`; nothing is staged.
- `implement-prd` runs the must-still-work mapping once per build run, before the Wrap-up (init, tester mode, check, at most 2 fix cycles, then escalate). `jira-run` stages the tester's test files and relays a must-still-work escalation or an `init` refusal; the reviewer brief lists the first 10 manual checks, then a count.

### Changed

- **A build fails when a Must still work item has no test or a failing one, or when the plan lists fewer examples than the ticket.**
- **The Wrap-up breaks on any failing test that is not a known baseline failure**, new tests included (before: only a test that had passed at baseline). An `init` refusal resets an executing plan and releases the claim.
- One shared section walk in `plan-lib.sh` serves validate, the PR-slices check and the item reader (behaviour unchanged).

### Upgrading

- A plan approved earlier with ticket examples but no `Example:` lines needs the lines added and a re-approval (`/asdlc:plan approve`): the last slice's check fails on `examples <m> of <x>` until then.
- A plan already executing at upgrade whose ticket has examples and no `Example:` lines: adding the lines changes the approved plan, so `reset-executing` refuses (exit 11) and the re-approval restarts the build from task 1.
- A plan already executing at upgrade has no table, so `stage` refuses it (exit 23): run `/asdlc:jira-run` again; it resumes the plan and runs the mapping first.

## [1.21.0] - 2026-12-28

Review depth now looks at topics: a sensitive word in a diff or in the plan's Risk line gets the council review, and the reason says which word and where.

### Added

- **A built-in topic list** (`access,permission,payment,billing,pii,secret,migration`; `auth` is left out on purpose: on 30 merged PRs every `auth` hit was a framework user-model label, and real auth changes are caught by the path and content rules) in `jira/scripts/lib.sh`, merged with `SENSITIVE_TOPICS` by `asdlc_topics`, which is the only reader of both. `jira-setup.sh check` prints the merged list (`topics: …`) and fails on a bad word.
- **`impact-core.sh --topic-hits <csv> <file>`**: prints `<line>\t<topic>` for each line with a hit. It is the one matcher.
- **A topic rule in `review-mode.sh`**: council on a topic in an added or removed line (outside tests and docs) or in the plan's Topics line, with the reason `topic "<word>" in <path>:<line>`. `--plan <plan>` (before the refs; `plans/…` or `./plans/…`) reads the Topics line.
- **`ishint` in `plan-lib.sh`**: the one rule for placeholder lines (a single `<…>`, or `Key: <…>`). The plan template gets a `Topics:` line under Risk; planner rule 14 fills it, critic check 13 checks it, and `plan-state.sh validate` warns when it is missing.
- jira-run reports `Depth: <mode> — <reason>`.

### Changed

- **Impact marks match identifier parts and plurals** (`user_<word>`, `<Word>Service`, `payments`) through the same matcher, not whole words only.
- **`SENSITIVE_TOPICS` adds to the built-ins**; the template value is now empty. A topic is a single word of letters.
- **`review-mode.sh` reads a deleted file's lines**, runs the topic rule even with an empty `REVIEW_SECURITY_CONTENT`, and fails closed (`council`) on a matcher failure, a bad topic word or an unreadable plan.
- jira-run passes `--plan ./plans/<KEY>.plan.md`; `/asdlc:review-pr`'s automatic depth never runs the council, and a topic hit gives `security`. Because the built-in words now match inside names and plurals, more automatic reviews come out `security` than before.
- **The hint rule is one `<…>` pair** (`^<[^<>]*>$`), so `<a> and <b>` is content. **One Topics reader** (`plan_topics_value` in `plan-lib.sh`) serves `validate` and `review-mode.sh`: the key is read in any case, only the template's own placeholder is unfilled, and any other value (`<payment, voucher>` included) has one outer `<>` stripped and is scanned. Planner rule 14 and critic check 13 show the words without brackets and say the line lists only the topics the change itself edits.
- **`review-mode.sh` reads at most 20 MB of diff**; a larger one is `council` ("diff too large to scan").
- `asdlc_topics` reads words in the C locale.

### Upgrading

- Plans approved before 1.21.0 have no Topics line and stay runnable (validate only warns).
- The stricter hint rule reads only a single `<…>` as a placeholder. A plan drafted from an older template that still holds a nested placeholder line such as `- <As a <user type>, …>` now counts that line as content, so an unfilled section can pass the empty-section check: fill or delete such lines before approving.
- More PRs may get the council. A project whose `SENSITIVE_TOPICS` has a word that is not a single word of letters gets the council on every review until it is fixed; `jira-setup.sh check` names the word.
- `impact.md`'s header lists the built-in topics, and more lines carry `[topic: …]`. Ovo 0.2.0 ships the shared matcher.

## [1.20.1] - 2026-12-24

Follow-ups from the 1.20.0 review: the strict ticket check is driven by one decision table, the questions tag can no longer be forged by a plain comment, and stale moves back to To Do stay dropped.

### Changed

- **`ticket-check.sh run` is decided by one table** (`tc_decide`) and one state-patch builder, replacing a dozen flags and five separate state writes. The README re-run table names its rows, and a test checks that each one is produced.
- **`seen_ids` and `tc_find_tag` share one comment-reading rule** in `ticket-state-lib.sh`; the questions' either-or key comes from the one section list.
- **The foreground-agent rule** ("start every agent with `run_in_background: false`") is stated once in the new `docs/foreground-agents.md`; the four commands and docs that repeated it point to it.
- `jira-notify.sh` takes the questions tag from the comment `tc_questions_adf` builds instead of working it out a second time.

### Fixed

- **A forged tag line no longer suppresses the questions.** `tc_find_tag` accepts an `asdlc-check:` line only in a comment that starts with `PIPELINE_COMMENT_MARKER`, or in the comment whose id was recorded.
- **`jira-notify.sh --questions` / `--questions-adf` refuse (exit 2, nothing posted) unless the ticket-check verdict is needs-info**, so a stray call after an answer cannot post stale questions.
- **`ticket-check.sh pending` skips plans that were already built or reset** (an edited plan only while still approved or pending), keeps a stale plan's move, and drops the move when the saved fetch shows a status other than Needs info.
- A cleared ticket whose gaps changed is checked as new, not resumed; the saved answer (`resume`) expires once a plan exists or a run is not strict.
- `PLAN unblocked` prints a still-pending `NEXT transition :todo`, and so does the resumed row, but only while the fetched status is Needs info (or unknown): when the ticket shows any other status the stale move is dropped and nothing is printed, so a ticket a human moved on is never dragged back to To Do.
- A blank `PIPELINE_COMMENT_MARKER` marks no comment (it used to mark every one, which brought the forged questions tag back).
- The marker check in the tag scan and `ispipe` are one rule (the first non-blank line starts with the marker), so a comment that starts with blank lines is read the same way by both.
- The comments are read before a blocked stub is written, so an unreadable thread writes nothing.
- The section parser: an empty `Examples` heading before a filled `Acceptance criteria` no longer leaves the either-or section missing.
- Removed the fulfilled 1.20.0 version tripwires from the hygiene tests; reworded internal plan ids in shipped script comments.

## [1.20.0] - 2026-12-24

Strict mode: an incomplete ticket is asked about instead of planned. Set `TICKET_CHECK_MODE=strict` to turn it on; warn projects change nothing.

### Added

- **Strict mode in `ticket-check.sh run`.** An incomplete ticket gets a needs-info stub and `NEEDS_INFO new|changed|same`, with `NEXT comment` and `NEXT transition` lines for the orchestrator. In strict an incomplete ticket gets questions before the blocker check runs.
- **`PLAN answered`.** When a human comments on a needs-info ticket, the stub is removed, the ticket is planned and moved back to To Do.
- **The questions comment.** `jira-notify.sh --questions <KEY>` (REST) and `--questions-adf <KEY>` (MCP) post it. It needs no `NOTIFY_ACCOUNT_IDS`, adds no watcher and mentions nobody. The body is built from the ticket-check state (one fixed question per missing required section, no ticket text) and ends with an `asdlc-check: <tag>` line.
- **De-dup.** `jira-notify.sh` records the posted comment id itself, so a crash between posting and saving never posts twice. A repeat prints `ALREADY_POSTED <id>` (exit 0); only `COMMENT <id>` or `ALREADY_POSTED <id>` means posted. The check also finds a posted comment by its tag line.
- **`jira-context.sh mcp-request <KEY> --for comment --tag <8 hex>`** stores `questions_tag` in the request, and `jira-notify.sh --from-mcp` records the id when the request has it.
- **Pending moves.** A move is pending until Jira shows it: every run reprints `NEXT transition` until then, and `ticket-check.sh pending` and `moved` are live.
- **`/asdlc:jira-run` strict flow.** It retries pending moves at the start of Phase B, posts the questions comment (confirmed each time), and moves the ticket to Needs info automatically, and only after `COMMENT <id>` or `ALREADY_POSTED <id>` (it then runs `ticket-check.sh run <KEY>` again to get the transition line); moves are reported. Answered and cleared tickets move back to To Do.
- `plan-state.sh stub-kind <plan>` (read-only) prints `needs-info` or `blocked` for a stub and nothing for any other file. `check` says on stderr whether a NEEDS_INFO or BLOCKED plan is "a stub, not a plan" or "set by hand, not a stub". `/asdlc:jira-run` uses it instead of an extra `get` step and no longer names SKIP (parked) plans in its report.

### Changed

- **`jira-setup.sh check` FAILs strict** when `STATUS_NEEDS_INFO` is missing, and also when it cannot be read (MCP only). Warn mode is unchanged.
- **`jira-notify.sh`** checks `NOTIFY_ACCOUNT_IDS` only in the mention modes (REST, `--adf`, `--watchers`).
- **A comment holding an `asdlc-check:` line never counts as a human answer**, even if `PIPELINE_COMMENT_MARKER` changes. Changing the marker still makes approved plans STALE once.
- A ticket headed "Acceptance criteria" counts as the feature template's "Examples" section (same matching, reported as "Examples", satisfies the either-or; Goal is still required). With both headings the first is the section and the later one is an unknown section.
- `ticket-check.sh run` looks at the plan's claim before refreshing `ticket-check.json` for an unchanged blocked stub (exit 10 under another session's claim, nothing written), and rewrites the stub when its reason changes with the same keys (unfinished and status unknown).
- Internal: the `ticket-check.json` state functions moved from `ticket-lib.sh` into `ticket-state-lib.sh`.

### Fixed

- Two test asserts that were silently skipped (`assert_same`).
- **An answered ticket whose plan is never written is no longer sent back to Needs info (strict mode; found by the 1.20.0 smoke).** If planning failed or was interrupted after `PLAN answered` (or `PLAN cleared`), the next run saw no plan and no stub and treated the ticket as new: it rewrote the stub, printed `NEXT transition :needs-info` and counted the human's answer as seen, so it never counted again. Now the check reads the state's last verdict (and `resume`, plus the answering comment ids it records): with no plan and no stub it prints the same `PLAN answered`/`PLAN cleared` row again, with no stub, no questions and no move to Needs info (`NEXT transition :todo` only while that move is pending). A later human comment counts as one more answer; a human who moves the ticket back to Needs info by hand makes it new again; strict, warn, strict keeps it.
- **Agents run in the foreground.** Claude Code 2.1.294 can run an agent in the background by default; the turn then ends, the command's pre-approved tools stop applying, and a headless `/asdlc:jira-run` stopped with its claim left behind. `plan-only-flow.md`, `jira-run`, `implement-prd` and `review-pr` now say to start every agent with `run_in_background: false`; parallel agents (the council panelists) start in one message and are awaited in the same turn.
- **`ticket-check.sh pending` no longer moves a built ticket back to To Do.** It listed every undone `:todo` move whatever the plan's state, so a ticket whose first move failed, then was planned, approved and built, could be sent from Testing back to To Do. Now it lists a key only while its plan is still before the build (no plan, or pending, edited, runnable); for a plan that is executing, waiting, done, failed, skipped or stale it prints nothing and drops the stale move from the state. `:todo` is the only output: a `:needs-info` move is never pending.
- **`NEXT transition :needs-info` is printed only once the questions comment is posted or found by its tag.** Before, the first run printed it together with `NEXT comment`, so a ticket could be parked in Needs info with no questions and never asked again. Now `/asdlc:jira-run` posts the comment, runs `ticket-check.sh run <KEY>` again (it prints `NEEDS_INFO same` and the transition alone) and then moves. A declined, denied or failed post moves nothing; after an HTTP 000 the next run finds the comment by its tag and then moves.
- **An unreadable comment thread no longer turns old comments into answers.** In strict mode `ticket-check.sh run` now exits 1 (no verdict) when it cannot read the saved comments, instead of recording no seen ids.
- **`jira-setup.sh check` explains strict with `JIRA_TRANSPORT=mcp` and a login set**: MCP skips every REST call, so it asks for `JIRA_TRANSPORT=auto` (or `rest`), not for a login you already have.

### Upgrading

- Nothing for warn projects.
- Before switching to strict, have a Jira admin add the Needs info status, run `jira-setup.sh check` once with a Jira login (it FAILs strict whenever it cannot confirm the status, MCP-only included), then set `TICKET_CHECK_MODE=strict`.
- Jira automation comments must start with `PIPELINE_COMMENT_MARKER`, or they count as human answers.

## [1.19.0] - 2026-12-23

Blocked tickets get a stub instead of a plan, and the ticket-section parser reads more of what people actually write.

### Added

- **Stubs.** `plan-state.sh stub <plan> needs-info|blocked <reason>` writes a stub, a header with a `stub:` line and a one-line reason, in place of a plan; `unstub` moves it to `plans/<ID>/last-stub.md`. A stub is never approvable, stampable or re-plannable. `set <plan> status skip|rejected` parks one, and `/asdlc:plan skip <ID>` does that for you.
- **The blocker check** in `ticket-check.sh run`, in both modes. A link of a `LINK_BLOCKER_TYPES` type to an inward issue whose status category is not done blocks the ticket; with no category saved it is read once over REST, and with no login it stays blocked ("status of <KEY> unknown"). Verdicts: `BLOCKED <keys>`, `PLAN unblocked`, `PLAN cleared`. A stub is re-checked on every run. Exit 10 when another session holds the plan's claim.
- **`plans/<KEY>/ticket-check.json`**, the check's record (canonical names, keys and ids only, no ticket text), and `ticket-check.sh pending` and `moved`, which do nothing until 1.20.0.
- **`/asdlc:plan skip <ID>`**.

### Changed

- **`plan-state.sh set <plan> status needs-info|blocked` is refused** (exit 2); only `stub` writes those states. On a stub, `set` allows only `skip` or `rejected`.
- **`plan-approve.sh` refuses a stub, and any plan that checks NEEDS_INFO or BLOCKED, before it validates anything** (exit 2). `/asdlc:plan approve` and `validate` stop with "this is a stub, not a plan"; `replan` refuses a stub.
- **`jira-context.sh fetch` and `build` let a real stub through** (a NEEDS_INFO or BLOCKED plan with a `stub:` line); a plan in those states with no `stub:` line is still refused.
- **`jira-mine.sh`** in strict mode adds `STATUS_NEEDS_INFO` to the search (until 1.20.0 strict is checked as warn, so a Needs-info ticket is listed and planned like any warn-mode ticket, behind human approval; nothing moves it).
- **The section parser** reads one list of section names, accepts a colon after bold (`**Goal**:`), numbered headings (`1. Goal`), ignores headings inside code fences and `{code}` blocks, and matches a heading that is a leading part of a template heading (`What changes`).
- **`/asdlc:jira-run`** skips a stub in Phase A and re-checks it in Phase B.

### Upgrading

- A plan set to needs-info or blocked by hand is neither approvable nor settable to those states: re-plan it (`/asdlc:plan replan`) or skip it (`/asdlc:plan skip`).
- `strict` is still checked as warn until 1.20.0: no ticket is moved to `STATUS_NEEDS_INFO` and no needs-info stub is written.
- Plans, approvals and fingerprints are unchanged; no plan goes stale.

## [1.18.0] - 2026-12-23

The ticket check: a Jira ticket is read against a bug or feature template before it is planned, and each gap becomes an open question in the plan.

### Added

- **Generic ticket templates** (`jira/templates/tickets/bug.md`, `feature.md`), chosen by issue type (`TEMPLATE_BUG_TYPES`, default `Bug`), and an override directory, `.asdlc/ticket-templates/`, for your team's own text. An override must keep every canonical heading.
- **A section parser** (`jira/scripts/ticket-lib.sh`). It splits a description by its headings, wiki markup for a REST read (only `h1.` to `h6.` lines are headings) and Markdown for an MCP read, with an optional rule for bold-only heading lines (`TICKET_BOLD_HEADINGS=0` turns it off), and tells which required sections are missing or empty.
- **The ticket check, in warn mode** (`jira/scripts/ticket-check.sh run|sections`). It prints canonical template names and counts only, never ticket text. `TICKET_CHECK_MODE=strict` is accepted and checked as warn until 1.20.0, with a note on stderr.
- **`jira-setup.sh templates`** copies the shipped templates to `.asdlc/ticket-templates/` (existing files are left unchanged); `jira-setup.sh check` validates the overrides.
- **`templates/tickets/ai-writer-rules.md`**, rules for your own agents or tools that write tickets. No agent of this plugin writes tickets.
- **Planner rule 13 and critic check 12:** the planner raises each gap as an open question, and the critic flags a gap the plan drops.

### Changed

- **One verdict spelling.** The executor, reviewer and tester agents reply `EXECUTOR DONE`, `REVIEW APPROVED`, `REVIEW CHANGES_REQUESTED`, `TEST PASS`, `TEST FAIL` (`<ROLE> <VERDICT> — <note>`), for stamped and unstamped plans alike; the `REVIEW:` and `TEST:` colon forms are gone.
- **`context.md`** has a `## Ticket check` block and `## Ticket sections` in place of the single `### Description` fence. Section text is kept exactly as written. An unknown heading shows as `### Other: <name>` (control characters removed, cut at 80 characters); after 20 of them the rest is one line, "N more unknown sections".
- **`jira-context.sh fetch` and `build`** exit 4 when an override ticket template is invalid (a canonical heading is missing); nothing is written. A directory or symlink at an override path is ignored and the shipped template is used.
- **`/asdlc:jira-run`** Phase B has a step 1b, the ticket check, and stops Phase B on exit 4 with the message instead of skipping the ticket.
- **MCP ticket requests no longer carry `purpose`** (it repeated `kind`), and a capture is written to its final names without a temp directory.
- **The plan-only flow** heading is `## Plan-only flow — produce a plan and STOP`, and its steps name both callers.

### Upgrading

- Plans, approvals and fingerprints are unchanged; no plan goes stale.
- A custom agent that returns `REVIEW:` or `TEST:` verdicts must switch to the spelling above.
- To use your team's ticket templates, run `jira-setup.sh templates` and paste your text into `.asdlc/ticket-templates/`, keeping the canonical headings.
- `strict` is checked as warn until 1.20.0: no ticket is moved to `STATUS_NEEDS_INFO` yet.

## [1.17.0] - 2026-12-23

Hardening after the parallel-builds work: the human plan approval can no longer be skipped by editing one header line, every Bitbucket PR id and Jira URL goes through one check, and every script's exit codes are documented and pinned.

### Security

- **Only `/asdlc:plan approve` makes a plan runnable.** `stamp` wrote the same hash that approval writes, so changing a stamped plan's `status:` line from `pending` to `approved` made it `RUNNABLE` without `plan-approve.sh` or your confirmation. `stamp` now writes `plan_hash: stamped-sha256:<hex>`, a hash in its own domain that records what was stamped but never approves; `plan-approve.sh` writes `approved-sha256:<hex>` (the approval formula is unchanged). A plan whose header says `approved` over a stamp hash checks `PENDING`, and `check` says on stderr that it was never approved. `run-state.sh reset-executing` and `next-slice` refuse (exit 11) a plan with no approval hash, and say it was never approved.
- **`plan-approve.sh` warns** when `plans/<ID>/` is not git-ignored, since the approved copy could otherwise be committed.
- **You see what changed before re-approving an edited plan.** `plan-approve.sh` keeps the approved text in `plans/<ID>/.approved.md` (git-ignored with `plans/*/`). The new read-only `plan-state.sh diff-approved <plan>` prints a unified diff from that copy to the current text (`0` no change, `1` changed, `2` refused or no copy, `16` no header). `/asdlc:plan approve` shows it for an `EDITED` plan before it asks you to confirm `plan-approve.sh`; `/asdlc:implement-prd` shows it at its gate, and `/asdlc:jira-run`'s `EDITED` reports point to it. `plan-approve.sh` is still never pre-approved.
- **`jira-notify.sh --watchers` no longer sends the Jira token to a URL the other scripts refuse.** It only checked that `JIRA_BASE_URL` was set; it now runs the full check (https, an `atlassian.net` or allowed host), with or without a login, and `asdlc_curl_args` checks again before the token reaches curl.
- **One `JIRA_BASE_URL` check in every script** (`asdlc_jira_url_ok`, `asdlc_check_jira_url`, `asdlc_need_jira_base` in `jira/scripts/lib.sh`). `jira-context.sh mcp-request` no longer takes an `http://` URL (it turned `http://x` into the cloud id `http`), and now exits 1, not 2, when the URL is unset or refused, as every other Jira script does.
- **One rule for a Bitbucket PR id** (ASCII digits, no leading zero, at most 18; `asdlc_pr_id_ok`). `bb-pr-comment.sh` checked the id only in MCP mode, so over REST an id like `12/../x` went into the request path; it now refuses a bad id in every mode before any config, transport or network step. The MCP slots, `review-record.sh`, `review-queue.sh`, `run-state.sh next-slice`, `plan-state.sh find-pr` and the capture hook now refuse `0` and `007` instead of reading them as another PR, and `bb-open-pr.sh` exits 1 when Bitbucket's answer has no usable id or `https://` URL (it printed `null null` and exited 0).
- **The edit guard follows symlinks before `..`.** A path like `.worktrees/<id>/link/../f`, with `link` pointing into the main checkout, is judged by the physical path the OS writes to; when folding `..` first would give another path, both must be allowed.

### Changed

- **`run-state.sh cleanup-plan`** reads the plan's claim again just before it clears the test env file (a session that claimed the plan in the meantime keeps everything, exit 10, nothing done), and refuses a `waiting` plan that records no `pr` (exit 2, nothing done).
- **`run-state.sh lock`** warns once when `plans/.runs/` is not git-ignored, as a new build claim does for `plans/<ID>/`.
- **gc and cleanup-plan moved** out of `run-state.sh` into `scripts/gc-lib.sh`, with gc's worktree half and cleanup-plan's links from `tree-lib.sh`. Every verb, its output and its exit codes are unchanged (`run-state.sh` 1253 → 793 lines).

### Fixed

- **Exit codes, documented and pinned.** Every script of both plugins has an `# Exit codes` header naming each literal exit code, and a hygiene test checks all 36 of them (the sourced libraries that never exit are pinned to have no literal code). Headers that were wrong: `jira-transition.sh` (exits 2), `tour-git.sh` (git's own codes), `review-mode.sh` (exits 1 with no base and no `TARGET_BRANCH`), `plan-state.sh stamp` (all five exit-3 cases), `jira-mine.sh --mcp-args`, the `mcp-capture` guard (a non-canonical key), `mcp-lib.sh` (a bad marker is 1). The Jira guide's exit-code tables match, and it now says correctly which scripts exit 1 for a missing argument and which exit 2.
- The edit guard's header says `<MAIN>` falls back to the directory the hook runs in, as the code does.

### Upgrade

- Plans approved under 1.16.0 or earlier (`plan_hash: sha256:`) stay runnable. A plan stamped by 1.16.0 or earlier and still pending has the same kind of hash, so a hand edit of its status line still makes it runnable: re-plan or approve such plans after upgrading. Downgrading to 1.16.0 makes plans approved under 1.17.0 check `EDITED`; re-approve them there.
- A plan you approved once keeps its approval hash: set back to pending and hand-edited to approved again, with its approved text unchanged, it is runnable again (that is the text you approved).
- The approval gate stops an honest agent and an accidental edit. It is not a security control against an agent that forges the approval hash with its own shell; Claude Code's permission prompts are the control there (both READMEs now say so).

## [1.16.0] - 2026-12-22

Cleanup and hardening for parallel builds, the last release of the parallel-builds work (issue #21, 1.13.0 to 1.16.0). After a merge, a plan's worktree, links, test env file and dead claim are cleaned up in one step; `gc` lists what crashed builds left behind; an optional edit guard catches an agent that writes to the main checkout; claims keep only a hashed machine id.

### Cleanup and leftovers

- **`run-state.sh cleanup-plan <plan>`**, which `/asdlc:merged` runs after the ticket step and before it deletes the branch. In order, it clears the plan's test env file, removes the plan's `WORKTREE_LINKS` links and then its worktree only when clean (`git worktree remove`, never `--force`; the branch is kept for `/asdlc:merged`), reaps a dead claim on the plan, releases this session's own claim once its worktree is gone, and prints the test database names the run used (`test database to drop: <name>`, `test database suffix: <suffix>`). asdlc never drops a database: `/asdlc:merged` lists them "to drop by hand". Exit 12 when something was kept (a worktree with changes, a real file at a link path, a test env file it could not clear); 10, with nothing done, when another session holds the plan; 2 for a plan that is not `done` or `waiting`, or a call from inside the plan's worktree.
- **`run-state.sh gc`**, read-only and pre-approvable as the exact rule `run-state.sh gc`. One line per finding: `orphan-worktree`, `dirty-worktree`, `dead-claim`, `other-host-claim` (a plan claim, or a run registration as `run:<session>`), `stale-run`, `tmp-file` (plan and test env temp files older than 10 minutes) and `env-file-orphan`. It exits 0 and removes nothing. `/asdlc:merged` shows its findings.
- **`run-state.sh gc --remove <kind> <target>`**, for a human only: no command runs it and no rule pre-approves it (a hygiene test pins that). It judges the finding again and removes exactly that one; a worktree only when it is clean and an orphan (12 when it has changes), never while another session holds its plan (10) or from inside it (2).
- **`run-state.sh force-unlock --other-host`** (D5) also removes other machines' run registrations. Another machine's plan claim goes with `plan-state.sh force-release` or `gc --remove other-host-claim <ID>`. Only once you are sure that machine's session has finished.
- `/asdlc:merged` no longer removes a worktree or clears a test env file itself, and never drops a database; switching the main checkout to the merged branch is for legacy (1.13 and 1.14) plans only.

### Edit guard (optional)

- **`EDIT_GUARD=on`** in `.asdlc/jira.conf` (default `off`) turns on a PreToolUse hook on Edit, Write, MultiEdit and NotebookEdit. While this session holds a live build claim in a plan worktree, a write to a file of the main checkout outside `plans/`, `prds/` and that worktree is refused, and the message names the worktree. Paths are resolved physically, so a write through a `WORKTREE_LINKS` link is refused too. A claim with no worktree recorded yet does not lift the guard of another that has one; a claim whose worktree was removed still guards, and the message says to run `plan-state.sh release <ID>`. Other sessions, legacy builds and paths outside the repository are never affected, and on any error of its own the hook lets the edit through with a warning. The drift check stays the required check.

### Claims and sessions

- **Hashed machine id.** A claim or run registration now records `machine_h`, the first 32 hex digits of the SHA-256 of `asdlc-machine:` and the machine id, never the raw id. Records written by 1.14 and 1.15 (`machine`) are still read and compared by the raw id, and a rewrite replaces it.
- **`CLAUDE_PID` is trusted only when it can name this session** (D6): it must be an ancestor of the script's process, or a `claude` process. Otherwise the session is found by walking up to the nearest `claude` ancestor.
- **No owner-absent window in a takeover** (D10): a takeover writes the new record and renames it over the old one after the compare, so a reader never sees a claim without an owner.
- **`stage` needs the build claim.** `run-state.sh stage` exits 10, with nothing staged, when this session does not hold the plan's build claim.
- **A new build claim warns when `plans/<ID>/` is not git-ignored.** `plan-state.sh claim <plan> build` prints `warn: plans/<ID>/ is not git-ignored; …` on stderr (exit 0): the claim record and per-run keys live there. Standalone `/asdlc:implement-prd` passes it on once.
- The claim API: `claim_keep` takes a named argument (`keep=0|1`), and the deprecated `claim_set_port` is gone (use `claim_set_fields <plan> port=<n>`).

### Test env file

- `ASDLC_PORT_PROBE` is a test seam again: it is honoured only with `ASDLC_TEST_FIXTURE_CHECK=1`.
- `test-env.sh clear` refuses a tracked `.asdlc/test.env`, as `write` did.
- The check for test settings that read the env file skips symbolic links and `node_modules`.
- The test-env checks moved from the Jira `lib.sh` into `scripts/test-env-lib.sh`; the `TEST_ENV` key and its default stay in `lib.sh`.

### Worktrees

- **`WORKTREE_LINKS` containment.** A link target that is itself a symbolic link resolving outside the repository is refused.
- **The legacy move-out** (a 1.13 or 1.14 plan moving from the main checkout into its worktree) refuses when it would overwrite an ignored file.
- The plan worktree code moved out of `run-state.sh` into `scripts/tree-lib.sh`; every verb and its output are unchanged, and `tree_of_plan` is the one source of a plan's tree.
- Every legacy and migration site is tagged `# LEGACY(1.13/1.14):`. They go in 2.0, or once no 1.13 or 1.14 plan can still be in flight.

### Fixed

- **A missing argument exited 0 under macOS's bash 3.2** in `plan-state.sh` and `run-state.sh`: `plan-lib.sh`'s EXIT trap turned the `${1:?}` failure into success, so `plan-state.sh check` with no plan exited 0, which means RUNNABLE. Both now exit 2 with a usage line, under every bash. A hygiene test keeps `${N:?}` out of scripts that source `plan-lib.sh`.
- `run-state.sh main-status`'s header now says it exits 2 outside a git checkout, as it does.

### Docs

- README: the *Parallel builds* section covers cleanup, `gc`, the edit guard, legacy builds (a legacy build changes the main checkout, so other sessions' drift checks stop: finish legacy plans first) and containers that share one `/etc/machine-id`.
- The Jira guide has an **exit-code table for every script** (D14), and documents `cleanup-plan`, `gc`, `gc --remove`, `force-unlock --other-host` and the edit guard.

## [1.15.0] - 2026-12-14

Parallel builds. Two or more Claude Code sessions, each started in the repo's main checkout, can build different approved plans at the same time. Each build has its own git worktree, branch, test env file and port; the plans, claims and config stay in the main checkout, which is never switched.

### Added

- **Plan worktrees.** `run-state.sh start-branch <plan> <summary>` makes, or reuses, the plan's worktree `.worktrees/<id>` in the main checkout, where `<id>` is the plan's report id (`<KEY>`, or `<KEY>-s<k>` for a later slice). A new branch is cut with `git fetch origin <TARGET_BRANCH>` and `git worktree add --no-track -b <branch> .worktrees/<id> origin/<TARGET_BRANCH>`, so the main checkout's own uncommitted changes no longer stop a build. A resume reuses the worktree, or re-adds it for the recorded branch when it was removed by hand. `/.worktrees/` goes into `.git/info/exclude` on first use, and the impact scan skips `.worktrees`.
- **`WORKTREE_LINKS`** in `.asdlc/jira.conf`: comma-separated, repo-relative paths (for example `.venv,.env,node_modules`) symlinked from the main checkout into each new worktree and git-excluded there. Each must exist in the main checkout and be untracked or ignored; `plans`, `prds`, `.asdlc`, `.git`, `.worktrees`, an absolute path and `..` are refused (exit 2, before any git step). `jira-setup.sh check` suggests the ones it finds, and warns when root `CLAUDE.md` or `ACCESS_RULES_PATH` is untracked, since agents working in a worktree would not see it.
- **`run-state.sh tree-path <plan>`, `tree-status <plan>` and `stage <plan> -- <path>...`.** `tree-path` prints the tree the plan's branch is checked out in (its worktree, or the main checkout and `LEGACY`); `tree-status` prints `git status --porcelain --untracked-files=no` of that tree, without `plans/` and `prds/`. Both are read-only. `stage` runs `git add` of the named paths in that tree only, with literal pathspecs; each path must be repo-relative with no `..`, `.` or empty segment, no leading `-`, not under `plans/`, `prds/`, `.asdlc/`, `.git/` or `.worktrees/`, and must exist there or be a tracked deletion. `stage` also refuses any file whose name starts `.env` (`.env`, `.env.test`, `config/.ENV.local`), and compares both deny rules without case, so `PLANS/x` is refused too. It refuses (exit 2, nothing staged) no path or a bad one, and exits 1 when the plan has no worktree. All three check the plan's recorded branch first, by `start-branch`'s rules (this ticket's `feature/<KEY>-…` branch with its slice suffix, never the target branch): a plan edited to record `branch: main` gets exit 2, and nothing is staged in the main checkout. `jira-run` pre-approves all three.
- **`implement-prd --tree <WT>`** (passed by `jira-run`). The baseline, every agent prompt, the wrap-up suite, the clean-tree check and the test env file use the plan's worktree; every agent gets one tree rule: code under `<WT>`, plans in `<MAIN>/plans`, absolute paths for Read, Edit and Write, `git -C <WT>` for git, `cd <WT> && <cmd>` for the rest. Without `--tree`, a standalone build runs in the current checkout, as before.
- **`review-pr --tree <WT>`** (local mode). Every reviewer, the chair included, reads the branch's files from `<WT>` or with `git show <head>:<path>`, never the main checkout's copy. `<WT>` must be an absolute path with no control character, quote or `..` that `git worktree list --porcelain` lists as a worktree of this repository, so a repository whose path holds a space, `+`, `@` or `~` can be reviewed too.
- **The drift check, `run-state.sh main-status`.** It prints one fingerprint of the main checkout, computed there whatever the current directory: `git status --porcelain --untracked-files=all` without `plans/`, `prds/` and `.worktrees/`, then the sha256 of `git diff HEAD` and of the untracked files' paths and contents over the same paths. So a new file an agent writes, and a second edit to a file that was already changed, are both caught. `implement-prd --tree` and `jira-run` record it when the build starts and compare after each executor, reviewer and tester (and after `jira-run`'s review runs and review fixes). A difference (an agent that wrote to the wrong tree) stops the build, names the paths and puts the plan back to approved; `jira-run` stops Phase A until the main checkout is clean again. Both commands pre-approve `run-state.sh main-status`. Skipped in legacy mode.
- **Scripts work from a plan worktree.** Claude Code keeps a session's directory after `cd <WT> && <cmd>`, so later calls with a relative `plans/…` path ran inside the worktree (found in the two-session smoke run). Called from inside `<MAIN>/.worktrees/<id>`, `plan-state.sh`, `plan-approve.sh`, `test-env.sh`, `run-state.sh`, `review-queue.sh` and the other plugin scripts that read `plans/` or `.asdlc/jira.conf` (every Jira script but `jira-setup.sh`) now first move to the main checkout, so claims, the plan log, `start-branch` for the next plan, `stage`, `test-env.sh`, the review queue and the drift check all act on the main checkout's `plans/`. Any other linked worktree is still refused by `lock`, `start-branch` and `jira-setup`.
- **Key and tree in claims.** A claim record has two more optional keys: `key`, the build's run key, and `tree`, the absolute path of the tree its test env file is in. `test-env.sh write` records both with the port.
- **`test-env.sh clear [<plan>]` and `show [<plan>]`.** Without `--tree`, both use the tree this session's claim records (with `<plan>`, that plan's claim), else the current checkout. A recorded tree that is gone is not an error: `clear` exits 0, `show` exits 1. With `<plan>`, `clear` removes only a file of that plan's run, so a file of another build in the same tree is left.

### Changed

- **`start-branch`'s output.** Line 1 is still the branch. Line 2 is new: `WORKTREE <absolute path>`, the tree the build works in. A third line, `LEGACY`, means that tree is the main checkout (a plan started under 1.13 or 1.14 that resumed in place). `jira-run` reads both.
- **Exit 18 from `start-branch` is retired, and exit 20 is new.** (`review-queue.sh` still exits 18 for a full review queue; only `start-branch`'s 18 is gone.) 20 means a worktree is in the way: the plan's `.worktrees/<id>` exists but is not its own, or the branch is checked out in another worktree. Nothing is removed or reset; a human moves it. Exit 12 now means the plan's worktree has uncommitted changes on another branch (the dirty check runs there).
- **The one-build-per-checkout guard is gone.** `start-branch` and `implement-prd` no longer refuse while another session builds a different plan.
- **`run-state.sh unlock` keeps executing claims and releases claims first** (D1, D2). A claim on a plan still `executing` is kept, with "kept the claim on <ID>: still executing (finish or reset it)", and its test env file is left: it keeps another session's `reset-executing` off work not yet committed, pushed or reviewed. Before it releases a build claim, `unlock` clears that build's test env file with `test-env.sh clear <plan>`, in the tree the claim records. And it releases this session's claims before it can refuse a registration that is not this process's, so a refused unlock never leaves claims held. `jira-run` relays the kept lines in its report.
- **`run-state.sh reset-executing` releases this session's own claim on a plan it resets** (the claim `unlock` kept), after clearing that plan's test env file, so the reset plan no longer counts as a build toward `REVIEW_QUEUE_MAX`. `plan-state.sh reset-executing <plan>`, which `implement-prd` runs mid-build, keeps the claim as before.
- **The review-cap tie-break** (D3). Builds count in claim order: the claim record's `since`, then the session id. Of two sessions that claim together at one below `REVIEW_QUEUE_MAX`, the older claim goes on and the newer one gets exit 18, so they never both refuse.
- **MCP requests per session** (D9, D11). A ticket request lives in `plans/<KEY>/.mcp/<session>/`, and a Bitbucket request in `plans/.mcp/bb/pr-<id>@<session>/` or `open-<branch>@<session>/`, so two sessions working on one ticket or one PR keep their own requests. The capture hook withholds a call that matches no request only while this session has a request of that kind open; another session's open request no longer withholds this session's unrelated read. Creating a request survives another session removing an empty `plans/.mcp` level at the same moment. `holds-build` lists a claim still being written as `<ID> unknown unknown unknown`, so the cap counts it. Slots of the 1.13 and 1.14 layouts are no longer read; `run-state.sh lock` sweeps them once they expire.
- **The claim API.** `claim_record` takes named arguments (`purpose=`, `since=`, `port=`, `key=`, `tree=`), and `claim_set_fields <plan> <name>=<value>...` sets optional keys, keeping the others (`claim_set_port` stays for 1.14 callers). A malformed optional key (a bad value, or the key given twice) is now ignored, and the record stays readable as long as the required keys parse; in 1.14 one bad optional key made the whole record unreadable.
- **A claim taken during a plan write refuses it** (D8). Every plan writer (`stamp`, `set`, `log`, `replan`, `reset-executing`, and `run-state.sh next-slice`) looks at the claim again right before the move that replaces the plan. A claim another session took after the first check refuses the write with exit 10, "<ID> was claimed by <label> while this write was being made", and the plan is left byte for byte as it was. This narrows the window to the moment before the move; it does not close it.
- **`test-env.sh` collisions.** `write` refuses (exit 2) a run whose test database suffix equals one another held build records, and an id over 40 characters gets a suffix of its first 31 characters, `_` and 8 hex digits of its hash. After recording its port, `write` looks at the claims again and picks another port when another build recorded the same one meanwhile.
- **`plan-state.sh holds-build` is no longer pre-approved** by `implement-prd` or `jira-run`; it went with the one-build guard. It is still read-only, and the review queue and `test-env.sh` use it.
- **Git prompts in `jira-run`.** Commit and push are confirmed with you and prompt as before. Code git steps now run in the plan's worktree as `git -C <WT> …`, and the plugin pre-approves no `git -C` rule (a wildcard before the subcommand would also approve an option such as `-c`), so the ahead check may prompt, and a rule like `Bash(git push:*)` in your settings does not match `git -C <WT> push`. Staging needs no rule: it goes through `run-state.sh stage`.
- **`test-env.sh write`'s warning** also looks for `.asdlc/test.env` in the files under `tests/`, `test/` and `spec/`, so a test helper such as `tests/asdlc_env.py` that loads the file no longer gets a false "no test settings read" warning (`jira-setup.sh check` likewise).
- `/asdlc:merged` clears a worktree's test env file (`test-env.sh clear --tree <wt>`) before it removes the worktree.
- The git worktree refusal of `lock`, `start-branch` and `jira-setup` says how to work on several plans at once: more sessions in the main checkout, each claiming its own plan.

### Upgrading

- **Plans in flight.** A plan started under 1.13 or 1.14 has its branch checked out in the main checkout. With uncommitted changes there (to tracked files outside `plans/`, `prds/` and `.worktrees/`), its next run resumes in place in legacy mode (`LEGACY`; one build per checkout until it is committed). With a clean main checkout, `start-branch` switches the main checkout back to `TARGET_BRANCH` and moves the branch into `.worktrees/<id>`.
- **Update every session in the checkout to 1.15.0** before building in parallel. A 1.14 session still has the one-build guard and does not know plan worktrees or the per-session MCP slots.
- **Add `WORKTREE_LINKS`** for the untracked files your builds need (`.venv`, `node_modules`, `.env`), or the tests in a new worktree may not run.
- **`.worktrees/`.** asdlc keeps it out of git through `.git/info/exclude`. If you have tooling of your own that walks the repo or manages ignore files (linters, formatters, file watchers, a `.gitignore` generator), make it skip `.worktrees/` too.

## [1.14.1] - 2026-12-11

Fixes from the review of 1.14.0. Each build's test env file is now safe from being replaced or removed when asdlc cannot tell whose it is.

### Fixed

- **`test-env.sh write` no longer replaces a `.asdlc/test.env` it did not write.** A file without one well-formed `ASDLC_RUN_KEY` line (your own file, or one with two run keys) was silently replaced, and the same write hid the loss from `git status`. `write` now refuses it with exit 2, as `clear` already did, and leaves it byte for byte as it was. A crashed build's file still has a well-formed key, so the next build still replaces it.
- **A claim record that cannot be read counts as a held build in `test-env.sh`.** A record in state `unknown` because it does not parse (D4) was skipped, so another session's `clear` could delete that build's file and a `write` could replace it. Such a claim now counts as another session's build: `clear` and `write` leave its file (exit 10). A claim still being written (no record yet) is still not counted.
- **A failure inside the claim helpers keeps its exit code under bash 4 and 5.** In `claim_takeover`, `claim_reap` and `claim_set_port` a bare `local otmp` left the variable unset, so a `die` in them made the EXIT trap abort under `set -u` ("otmp: unbound variable") and the exit code became 1 instead of 2. In `test-env.sh`, 1 means "show found no file". Each `local otmp` now starts as `""`.
- **A temp file left by a hard kill stays out of git.** `write` also adds `.asdlc/.test.env.tmp.*` to `.git/info/exclude`, once, so an exclude file from 1.14.0 gains the line on the next write.

### Changed

- **The test env file is mode 0644.** It was 0600, as `mktemp` makes it, so tests run as another user (in a container, for example) could not read it. By its grammar the file holds no secrets.
- **The Jira guide, *Per-run test settings*,** now says: the file is data, so never `source` it, `.` it or `include` it from a Makefile; never put credentials in `TEST_ENV`, since `test-env.sh show` prints the file and every user can read it; use `{suffix}` in database names, keeping in mind that different ids can share a suffix and that PostgreSQL and MySQL cut names at 63 and 64 characters; and the port pick is best effort.
- **Correction to 1.14.0:** the output of `holds-build` and `status` is unchanged except for the `unreadable` wording on records that do not parse (`status` prints `claim <ID> - unreadable unknown unknown`).
- The tests now cover a claim from another machine (another machine id and host name) in the port skip, `write` and `clear`.

## [1.14.0] - 2026-12-11

Each build gets its own test settings: a test database suffix and a port in a data file that the project's tests read. This is useful on its own, and it prepares the parallel builds of 1.15.0, where two builds must never share a test database.

### Added

- **The test env file.** `/asdlc:jira-run` and `/asdlc:implement-prd` write `.asdlc/test.env` at the repository root after they claim a plan and before the test baseline, and remove it on every way out of the build: in `jira-run`, at each of the paths to *Release the plan*; in `implement-prd`, at every stop that releases the claim and at the wrap-up. With `--claimed`, `jira-run` writes and clears it, and `implement-prd` only reads it. The file is `KEY=value` lines, data only: `ASDLC_RUN_KEY` (the plan's report id), `ASDLC_TEST_DB_SUFFIX` (`_` and the id in lower case, `[a-z0-9_]` only), `ASDLC_TEST_PORT`, then the `TEST_ENV` lines. It is kept out of git through `.git/info/exclude`. A standalone `implement-prd` with no `jira.conf` writes the three `ASDLC_` lines.
- **`TEST_ENV`** in `.asdlc/jira.conf`: one line of space-separated `NAME=template` pairs, for example `TEST_ENV=DB_TEST_NAME=app_test{suffix} DEV_URL=http://localhost:{port}`. A template is literal text plus `{key}`, `{suffix}` and `{port}`, substituted as plain text and never evaluated. A name matches `^[A-Z][A-Z0-9_]*$` and appears once. `PATH`, `LD_*`, `DYLD_*`, `BASH_ENV`, `ENV`, `NODE_OPTIONS`, `PYTHON*`, `GIT_*`, `HOME`, `SHELL`, `IFS` and the reserved `ASDLC_*` are refused, and so is a template holding `$`, a backtick, a quote, a backslash or a control character. `jira-setup.sh check` reports a bad pair as a FAIL line; a build with one stops before its baseline.
- **Port selection.** A hash of the run id picks the first port to try in 8100-8899. A port recorded in another build's claim (this session's on another plan, a live session's, or one on another host; not a dead one), and a port something listens on (`lsof`, else a local `/dev/tcp` connect), is skipped. After 800 ports the write fails (exit 2). The port is recorded in the plan's claim.
- **`scripts/test-env.sh`**: `write <plan>`, `clear` and `show`, each with an optional `--tree <dir>`. `write` needs this session's build claim (exit 10 otherwise), refuses a tree that is not a work tree of this repository, a symbolic link, a tracked `.asdlc/test.env` and a file another live build owns, and prints `path:`, `key:` and `port:` lines. It adds a one-line `warn:` when another build holds a claim in the checkout, `TEST_ENV` is unset, and no test settings read the file. `clear` removes the file unless another live build owns it (exit 10). `show` prints it. `implement-prd` and `jira-run` pre-approve exactly these three subcommands.
- **The agents' rule.** `prd-executor`, `prd-tester` and the wrap-up suite: when `.asdlc/test.env` exists, the project's test settings read it; never export or prefix variables for a command, and never edit or delete the file. A variable prefix needs approval in Claude Code, so an unattended run would be refused. `prd-tester` serves a UI task's page on `ASDLC_TEST_PORT`, passed as the dev server's port argument, and screenshots only that localhost port. The test baseline records the file's key and port.
- **Recipes** for Django, pytest and Node in the Jira guide ("Per-run test settings"). Each reads the file only when it exists. `jira-setup.sh check` says whether the project's settings, `conftest.py`, `.env*` or test-config files mention `.asdlc/test.env`, `ASDLC_TEST_DB_SUFFIX` or `ASDLC_TEST_PORT`.

### Changed

- **A claim record that cannot be read needs `force-release`** (D4). An owner record that has bytes in it but does not parse (written by a newer asdlc, or damaged) is now `unknown` at any age and is never taken over. Only a missing or empty record older than 60 seconds is dead, as before.
- **Claim records include a machine id** (D5): the IOPlatformUUID on macOS, else `/etc/machine-id`. When both the record and the reader have one, it decides "this machine" instead of the host name, so a host-name change (a VPN or network switch on macOS) no longer turns a session's own claim into an other-host one. A 1.13.0 record has none and is judged by host name, as before. Records also gain an optional `port` key.
- **One claim walk and one record format** (D12). `claim-lib.sh` owns the record format and the claim states, in its header. `plan-state.sh holds-build`, `run-state.sh unlock` and `status`, and `test-env.sh` walk the claims with one `claim_each`, which skips symbolic links. The output of `holds-build` and `status` is unchanged, except for the `unreadable` wording on records that do not parse (corrected in 1.14.1).
- `jira-run`'s *Release the plan* lists 18 paths: a test env write that fails is the new one.

### Upgrading

- To get a test database per build, add a recipe from the Jira guide to your test settings, or set `TEST_ENV` and read those names. Without one, nothing changes: the file is written and removed, and your tests use the project's usual database and port.
- A claim whose owner record cannot be read now stays until you run `plan-state.sh force-release <ID>`. Before 1.14.0 it was taken over after 60 seconds.
- Every session in a checkout should run 1.14.0 together. A 1.13.0 session reads a 1.14.0 record (the new keys are ignored); a 1.13.0 build writes no test env file.

## [1.13.0] - 2026-12-11

Several Claude Code sessions can share one checkout. Each plan is claimed by one session, so one session builds while the others plan, and nothing a session does resets, overwrites or builds another session's plan. Builds stay one per checkout until 1.15.0, which builds each plan in its own git worktree.

### Added

- **Plan claims.** `plan-state.sh claim <plan> build|plan` makes `plans/<ID>/.run.lock` with one plain `mkdir`, so exactly one session wins, and writes an owner record: the session id, the `claude` process id and its start time, the host, the purpose, a run label and the time. A claim belongs to the session, so the agents it starts share it. On the same host, a dead claim is taken over ("took over a dead claim from <label>") and a resumed session takes its own back ("resumed claim"). A claim from another host is never judged dead. `release` drops only the caller's own claim; `claimed` and `holds-build` are read-only; `force-release` is human-only and never pre-approved.
- **The commands use claims.** `/asdlc:jira-run` claims each plan before `next-slice` and the stale check, then checks the review cap with that claim counted. It holds the claim through commit, push, PR and review, and every way out of a plan ends in one *Release the plan* step. A plan another session holds is skipped and reported as "claimed by <label>". Phase B claims each key before planning it and releases it after stamping. `/asdlc:implement-prd` claims the plan before the test baseline and releases it at every stop and at the wrap-up. With `--claimed` (passed by `jira-run`) it checks that this session already holds the claim, and never claims or releases.
- **One build per checkout, until 1.15.0.** `run-state.sh start-branch` refuses (exit 18), and `implement-prd` stops before its baseline, while another session holds a build claim on a different plan: "another session is building <ID> in this checkout; parallel builds need 1.15.0". `jira-run` then stops Phase A and still plans.
- **Run registration.** `run-state.sh lock` registers the session in `plans/.runs/<session>/owner` and prints its run label; `unlock <label>` still works. It no longer keeps other runs out. `unlock` releases only the caller's own claims and registration, and `status` lists the registrations and every claim with its holder.
- **"Recovering a crashed run"** in the Jira guide: dead claims on the same host are taken over, a resumed session takes its claim back, a claim from another host needs `plan-state.sh force-release`, and a 1.12.x lock needs `run-state.sh force-unlock`.

### Changed

- **The version-2 sentinel, for mixed versions.** `lock` creates `plans/.jira-run.lock/` with a `version` file and never removes it. A 1.12.x session's lock then always fails with its usual "locked" message, whose holder line says to update asdlc: 1.12.x sessions are refused, not run side by side. A `plans/.jira-run.lock/` without the version file is an older run's lock: `lock` and `status` exit 17. `force-unlock` clears it and the dead same-host registrations, and removes the sentinel only when no possibly live run is registered.
- **`reset-executing` respects claims**, in both forms (`run-state.sh` for every plan, `plan-state.sh` for one). A plan another session holds live is reported as `skipped <ID>` and left alone, which is not a refusal. A plan that is unclaimed or claimed by a dead session is reset and the dead claim released. The caller's own claim is kept.
- **Atomic plan writes.** Every plan writer (`stamp`, `set`, `log`, `reset-executing`, `next-slice`) makes its temp file in the plan's own directory and renames it into place, so a write never depends on `TMPDIR`.
- **One MCP slot per request.** A ticket search is the session's own, `plans/.mcp/search/<session>/`; `jira-mine.sh --mcp-args` and `--from-mcp` refuse outside a Claude Code session. Each Bitbucket request has its own slot, `plans/.mcp/bb/pr-<id>/` or `plans/.mcp/bb/open-<branch>/`. The capture hook stores a response in every open request it matches, such as two sessions' identical searches or a parent ticket two sessions' tickets share, and rejects a call only when nothing matches. The 1.12.x single-slot files are no longer read; `lock` sweeps them once they expire.
- **The review cap counts builds.** `review-queue.sh` counts a plan with a build claim and no PR recorded as building, and a plan with a PR only as a PR. It prints `QUEUE <waiting + building>/<max>` and a `BUILDING <ID> <mine|live|other-host> <label>` line per build. It exits 18 when the waiting PRs plus the other sessions' builds reach the cap, and 2 when the build claims cannot be listed (fail closed). `jira-run` checks the cap again for each plan right after claiming it, so two sessions can't both take the last place.
- **`--key K` now limits both phases** of `/asdlc:jira-run`: Phase A builds only K's plan, and Phase B plans only K. Other STALE plans wait for a run without `--key`. Up to 1.12.x, `--key` chose only what Phase B planned, and Phase A ran every approved plan.
- **`bb-open-pr.sh --from-mcp` now needs `<source-branch>`**, the branch given to `--mcp-args`, because the request lives in that branch's slot. This breaks direct callers of the old form, which now get a usage error (exit 2). `/asdlc:jira-run` does not use the MCP form.
- The git worktree refusal of `lock` and `start-branch` names the parallel flow: several sessions in the main checkout.
- **New exit codes:**
  - `run-state.sh lock` and `status`: 17, an older asdlc run holds the repo lock.
  - `run-state.sh lock`: 10 now means this session's id is registered to another live process (the session was resumed twice). It used to mean another run held the lock.
  - `run-state.sh start-branch`: 10, another session holds this plan's claim; 18, another session is building a different plan in this checkout. Both come before any git step.
  - `run-state.sh next-slice`: 10, another session holds the plan's claim.
  - `plan-state.sh stamp`, `set`, `log`, `replan` and `reset-executing`: 10, another session holds the plan's claim live; nothing is written. `claim` and `release`: 10, held by another session.
  - `review-queue.sh`: 2 also when the build claims cannot be listed.
  - `jira-mine.sh` over MCP: 2 with no Claude Code session. `bb-open-pr.sh` over MCP: 2 for a branch name with nothing usable in it.

### Upgrading

- Update asdlc in every session that works in the same checkout. A 1.12.x session started after a 1.13.0 run finds the repo locked and is told to update.
- The version-2 sentinel stops only a 1.12.x `jira-run`: a 1.12.x `/asdlc:implement-prd` or `/asdlc:plan` ignores claims and can write to a plan a 1.13.0 session is building, so update every open session before running two at once.
- If a 1.12.x run is still going, or crashed, `lock` exits 17. Let it finish, or run `run-state.sh force-unlock` yourself.
- If you call `bb-open-pr.sh --from-mcp` yourself, add the source branch.
- If you used `--key K` to plan one ticket while every approved plan still ran, run `/asdlc:jira-run --execute-only` for the other plans.
- Claims need a Claude Code session (`CLAUDE_PID`, or a `claude` parent process). A script run outside one cannot claim a plan.
- `plans/*/` in `.gitignore` already covers the claims and run registrations.

## [1.12.2] - 2026-12-11

### Fixed

- **A large plan gets its PR description again** (issue #23). `pr-description.sh` read the plan's Goal with an `awk` that stopped at the next heading. Under `set -o pipefail`, a plan bigger than the pipe buffer (about 64 KB) left `printf` writing to a closed pipe, so the script exited 1 with `printf: write error: Broken pipe`, wrote no `pr-description.md`, and `/asdlc:jira-run` opened the PR with no description. The `awk` now reads to the end. The same pattern is fixed in three more places: `review-report.sh must-read` on a report over the pipe buffer (it exited with no JSON instead of failing closed), `run-state.sh start-branch` with a long `git worktree list` (it dropped the name of the worktree holding the target branch), and the worktree check in `worktree-lib.sh` (a broken-pipe line on stderr). A new test, `tests/jira/test-large-input.sh`, runs each one on more than 256 KB of input.

## [1.12.1] - 2026-12-10

### Fixed

- **The test baseline ignores untracked files.** The clean-tree check before the baseline is now `git status --porcelain --untracked-files=no -- . ':(exclude)plans' ':(exclude)prds'`, as `run-state.sh start-branch` already does, so an untracked note at the repo root no longer blocks every build. The accepted limit: files a crashed task only created are not detected; delete the baseline file to retake it after cleaning up. The stash advice no longer uses `-u`.

- **A Jira transition is verified by reading the status back.** `jira-transition.sh` over MCP gets two forms: `--verify-args <KEY>` prints the one `getJiraIssue` call (status only) for the request `--from-mcp` left open, and `--verify-from-mcp <KEY> <target>` reads its capture and prints `MOVED "<status>"` (exit 0) or `NOT MOVED: status is "<status>", expected "<target>"` on stderr (exit 3). The REST form now re-reads the status after its POST and gives the same `NOT MOVED` and exit 3. `/asdlc:jira-run` and `/asdlc:merged` report a move only on `MOVED`. On `NOT MOVED` they report the ticket as not moved, with its status, and never repeat the move, since a Jira automation may already have moved it on; the REST form is a fallback only when MCP is unavailable or a call failed before the transition. A failed move never marks the plan `failed`. The capture hook needed no change: the read-back is an ordinary status read of the open request, held to the same `cloudId` and field checks. The test fixture server answers a GET with `<path>.after.json` once a write has been made.

## [1.12.0] - 2026-12-10

A build's test results are compared with a baseline, a missing tool stops the run, UI tasks get screenshots, and every reviewer says what it ran.

### Added

- **Test baseline.** Before the first task of an `/asdlc:implement-prd` run (Execute or `--pipeline`), `prd-tester` runs once in a new baseline mode and writes `plans/<ID>/test-baseline.md`: the commands, the commit, the passed, failed, skipped and errored counts, the failing tests and the skips by reason. An existing baseline file is always reused, never retaken; with no file, the run needs a clean working tree outside `plans/` and `prds/` (untracked files count; and no logged progress), or it stops before building anything, so a baseline never counts a task's own changes as pre-existing.
- **The tester compares each task with the baseline.** A test that fails now and did not before, more skips, fewer tests run, or a missing tool fails the task. Tests that already failed at baseline are listed as pre-existing and don't fail it. Every `TEST` note starts with the counts and the baseline's, so they are in the progress log.
- **Accepted skips:** a `## Test environment` section in root `CLAUDE.md` with `- Expected skip: <reason>` lines. A skip whose reason contains one is counted and reported, but never fails a task.
- **UI screenshot check.** For a task that changes pages, templates or styles, the tester takes screenshots at 1280×800 and 390×844 (with the project's Playwright, or else a headless Chrome or Chromium), checks the task's layout criteria, and saves them in `plans/<ID>/screens/`. The tester serves the page with fixture or seed data and photographs only `http://localhost:<port>` URLs. The screenshots are build artifacts: if your project commits `plans/`, add `plans/*/screens/` to `.gitignore`, or look at them before committing. The wrap-up lists them under "Look at these yourself". The planner writes a UI task's layout as checks a screenshot can confirm.
- **`Test signal:`** at the end of every build: the wrap-up's counts against the baseline, pre-existing failures and accepted skips, and that the reviews were code-reading only.

### Changed

- **A missing tool stops the run instead of retrying.** A missing tool at baseline (`BASELINE ENVIRONMENT`) stops before anything is built, and the plan stays approved. A `TEST FAIL` whose note starts with `environment:` (a missing tool or browser, or a denied command) is never sent back to the executor: the run stops and says how to fix it, and in Execute mode the plan is put back to approved (`plan-state.sh reset-executing`), so running the same command again resumes it. `/asdlc:jira-run` reports either one and goes on to the next plan; it never marks the plan `failed`.
- **Reviewers say what they ran.** `prd-reviewer`'s notes start with `code read only, no tests run;`, and its retrospective report says `Tests run: none (code-reading only)`. Every `/asdlc:review-pr` report has a `Tests run:` line: the correctness lens lists the commands it ran and their counts, the other reviewers say `none (code-reading only)`, and the chair copies the correctness line.
- `implement-prd` and `jira-run` pre-approve `plan-state.sh reset-executing`.
- **Each plugin script command runs on its own.** `implement-prd` and the plan-only flow run each `${CLAUDE_PLUGIN_ROOT}/scripts/` command as one plain command with literal arguments (no `;`, `&&`, pipes, `echo $?` or shell variables). A pre-approval matches only that, and a headless session denied the combined forms, so the impact scan or the environment reset never ran.
- The orchestrator makes every logged `REVIEW` note start with `code read only, no tests run;`, adding it when `prd-reviewer` leaves it out.
- An `Expected skip:` line never covers the UI screenshot check. The tester checks each screenshot's width, since some headless Chrome builds won't make a window narrower than about 500 px, and checks the narrow layout another way when it can't.

### Upgrading

- A build now runs your test suite once more, before the first task.
- If a test skips on your machine on purpose (a service you don't run locally), add `- Expected skip: <reason>` under `## Test environment` in root `CLAUDE.md`, or the first build stops at the baseline.
- UI tasks need Playwright in the project or a Chrome or Chromium on `PATH`. In a run that can't ask for permission, allow a scoped rule in `.claude/settings.json`, such as `Bash(chromium --headless=new --screenshot=* --window-size=* http://localhost:*)` (on macOS, the same quoted Chrome path the tester runs). `*` matches anything after it, so the rule narrows the command but does not seal it. Do not allow the bare browser binary: it would also allow remote debugging and reading local files.

## [1.11.0] - 2026-12-04

`/asdlc:implement-prd` stops for your approval by default.

### Changed

- **A plain `/asdlc:implement-prd <prd>` plans and stops**, as `--plan-only` does: it writes and stamps `plans/<ID>.plan.md` and waits for `/asdlc:plan approve <ID>`. Up to 1.10.0 it planned and built in one go from a plan nobody approved. `--plan-only` is still accepted and means the same.
- **A plan file with no flag runs Execute mode**: `/asdlc:implement-prd plans/<ID>.plan.md` is `--execute`, and its gate still refuses a plan that is not approved (`PENDING` now says how to approve it).
- **At most one mode flag** (`--plan-only`, `--execute`, `--pipeline`, `--review-only`) is accepted.
- **Planning never writes over an existing plan.** If `plans/<ID>.plan.md` exists, in any state, the plan-only flow reports its state and stops. For a `PENDING` plan it says how to approve and run it, or build it with `--pipeline` on the plan file; to re-plan, run `/asdlc:plan replan <ID>` first. Before, `--plan-only` replaced it, an approved plan included. `/asdlc:jira-run` already planned only tickets with no plan, so it is unaffected.
- **`--review-only` follow-ups** are planned with `/asdlc:implement-prd ./plans/<slug>.review.md`, which stops for approval, instead of a planner call and the old pipeline. A review file's plan id is always its basename, so the plan is `plans/<slug>.review.plan.md` and never the reviewed plan.
- **`prd-reviewer` never lets a plan whose header says `status: pending` approve a contract edit**, whatever the caller says.
- **The plan-only flow names its last step, the *Approval stop*.** `--pipeline` runs every step before it, so renumbering the flow cannot change what `--pipeline` runs.

### Added

- **`--pipeline`** plans and builds without stopping for approval, as a plain `/asdlc:implement-prd <prd>` did up to 1.10.0, with three differences:
  - it plans through the same flow as `--plan-only` (terms, impact scan, template plan, critic, stamp), so a plan with open questions or an unresolved critic blocker stops before building;
  - it logs every verdict in the plan's Progress section with `plan-state.sh log`, as `--execute` does, so after a restart `/asdlc:implement-prd plans/<ID>.plan.md --pipeline` resumes and skips the tasks that passed;
  - the plan stays `pending`: `--pipeline` never marks it approved or executing, it tells `prd-reviewer` the plan is not approved (so the plan cannot approve a contract edit; the PRD passed as a contract source still can, for a change it states), and the summary says "nobody approved this plan". A plan's `## PR slices` are all built on the current branch.

### Deprecated

- The rules for unstamped plans (`prd-planner`'s legacy output with `STATUS: READY_FOR_BUILD`, and the executor's and tester's in-place task marks) are no longer reached by any command. They stay in 1.11.x and will be removed in a later minor release.

### Upgrading

- If you relied on `/asdlc:implement-prd <prd>` building straight away, add `--pipeline`. Otherwise answer the plan's open questions, run `/asdlc:plan approve <ID>`, then `/asdlc:implement-prd plans/<ID>.plan.md`.
- A plan written by the old default has no header block, so `--pipeline` cannot resume it (`MISSING`): re-plan it.
- To re-plan a spec that already has a plan, run `/asdlc:plan replan <ID>` first.

## [1.10.0] - 2026-12-03

A security review depth that `/asdlc:review-pr` picks by itself when a change touches security-relevant code.

### Added

- **The `security` review depth** (`/asdlc:review-pr --security`): `pr-reviewer-security` runs first, alone, and writes `plans/pr-review-<id>.security.md`; then `pr-reviewer`, given only the lens report's path, does its own full review, opens the lens report only after that (a lens that found nothing never replaces its own check), and writes the canonical report. It carries every BLOCKER and MAJOR from the lens, tagged `(security lens)`, and may downgrade one only by citing the `file:line` that mitigates it, in a `## Security lens adjudications` section. It re-applies the severity floor to every lens finding, MINORs included: a checklist hit the lens rated below MAJOR only because the tool is local, internal or behind a login is raised to MAJOR unless the code enforces that and the report cites the `file:line`. It merges the lens's must-read candidates with its own (at most 5 rows, tier by the existing rule). The verdict follows the solo rule, `REQUEST_CHANGES` on any BLOCKER or MAJOR, which is stricter than the council. It costs about 2x a solo review, with no chair. The report format is unchanged, so `review-report.sh`, `review-queue.sh`, `/asdlc:review-tour` and the review brief work as before.
- **`--solo`** runs the single reviewer, as a plain `/asdlc:review-pr` did up to 1.9.0. At most one of `--solo`, `--security` and `--council` is accepted.
- **A content trigger in `review-mode.sh`**, set by the new `REVIEW_SECURITY_CONTENT` key: a case-insensitive extended regex matched against the lines a change adds, outside tests and docs. The default covers cookies, CSRF, host checks, subprocess and shell calls, tmux, WebSockets, auth decorators and route definitions, `eval`/`exec`, unsafe loaders and file responses. `review-mode.sh` now prints `council`, `security` or `solo`, and its reason names up to 3 hits as `path:line [match]` (the match only, never the line). An empty value turns the rule off; an invalid regex counts as council.
- **`review-mode.sh --cap security`** turns any council answer, fail-closed included, into `security`, with the council reason in the message.

### Changed

- **`/asdlc:review-pr` with no depth flag picks the depth from the diff**: it resolves the head to a commit SHA and runs `review-mode.sh --cap security <base> <head-sha>`, then runs solo or the security depth and says which and why before it starts. Anything it can't decide counts as security. A plain review may now cost about 2x; `--solo` gives the old behaviour.
- **The reviewers read the head by commit SHA.** In every depth, review-pr resolves the head to a SHA (local: `git rev-parse`; GitHub: `headRefOid` after fetching `pull/<n>/head`, so fork PRs work; Bitbucket: the source commit) and passes it with the base. The reviewers use only commit SHAs in `git show '<rev>:<path>'`, never a branch name the PR's author chose.
- **`/asdlc:jira-run`** always passes a depth flag to review-pr (`--solo`, `--security` or `--council`, from `review-mode.sh`), so its depth stays its own and the automatic depth never runs inside it.
- **`pr-reviewer-security`** also runs first, alone, in the security depth.
- **Approving a contract edit:** a contract source the caller passes can approve an edit to a fixed contract item even when the PR's own diff adds it (the PRD the PR implements), and only for a change it states. Any other plan added or changed in the PR still cannot.
- **READMEs** describe the three depths and the automatic default, the threat checklist and `docs/review-checklist.md`, `REVIEW_SECURITY_CONTENT`, and the contract convention: name your spec's file in root `CLAUDE.md`, or pass `--contract`.
- **The content rule reads every file as text and a moved file as added lines** (`git diff --text --no-renames`), so a `-diff` or `binary` attribute in the PR's own `.gitattributes`, a NUL byte or a rename can't hide an added line from it, whatever the user's `diff.renames` says. Its documented limits: it never scans removed lines, test and doc paths or mode-only changes, so `solo` means no added line matched, not that the change has nothing security-relevant (`--security` forces the depth). The hit path in its reason is cut to 80 printable bytes, and review-pr passes `review-mode.sh` exactly `--cap security '<base>' '<head-sha>'`, never `--conf` or `--fixtures`.

## [1.9.0] - 2026-12-02

A security checklist and the project's written contract in code review.

### Added

- **A threat checklist (T1-T9)** that the PR reviewers (`pr-reviewer`, `pr-reviewer-security`) and the task reviewer (`prd-reviewer`) apply to a change: Host and Origin, cookies and tokens, CSRF, strings another tool expands, unbounded reads, paths, authz on new surface, secure defaults and secrets. Reviewers apply only the items whose trigger appears in the diff, cite the item on each finding (`[T3]`), and close with a `Checklist:` line. The text lives in `docs/threat-checklist.md` and is embedded word for word in the three agents, kept identical by a hygiene test.
- **A severity floor.** A confirmed hit on T1, T3, T4 or T8, or a mismatch with the contract, is at least MAJOR. "Single user", "loopback", "internal" or "local only" never lowers a checklist hit below MAJOR unless the code enforces it and the finding cites the `file:line`. A hit the reviewer cannot confirm is a question, not a finding.
- **Project checklists.** A repo can add its own items (P1, P2, ...) in `docs/review-checklist.md`, with an optional `(floor: MAJOR)` per item. The reviewers also read the access rules file (the `ACCESS_RULES_PATH=` line of `.asdlc/jira.conf`, else `docs/access-rules.md`) when it exists. See `examples/review-checklist.md`.
- **Contract sources.** The four PR and task reviewers check the change against the project's written contract: paths passed with `--contract`, files that root `CLAUDE.md` names as the source of truth, and spec, PRD or contract docs the diff changes. Sources are read at the merge base, so a PR cannot rewrite the contract it is checked against, and only an approved plan that exists at the merge base, or a plan or source the caller passed, can approve a contract edit: a claim in the PR description, or a plan added in the PR's own diff, does not waive the finding. The shared rules sit between `<!-- contract-sources:start -->` and `<!-- contract-sources:end -->` markers, canonical in `docs/contract-sources.md` and kept identical in the four agents by a hygiene test. Code that differs from a contract is a `[contract: <file>#<section>]` finding, and a diff that edits a fixed contract item is a `[contract-edit: <file>#<section>]` finding, both at least MAJOR. A source that is named but exists nowhere is a summary line, never a finding. `prd-reviewer` has no Bash and reads the working tree.
- **Literal values are compared exactly.** Reviewers compare fixed literal values in the contract (header and cookie attribute values, enum strings, status codes, key names, defaults) against both the code and the PR's own tests, case included. A test that asserts a value different from the contract is a `[contract: ...]` finding too.
- **Untracked contract sources.** A source that root `CLAUDE.md` names or `--contract` passes, that is not in git at the merge base or the head but exists in the working tree, is read from the working tree only if it is a regular file inside the repo and not a symlink, and listed by git as untracked (`git --literal-pathspecs ls-files --others`, so file names are taken literally), and the report says "read from the working tree (untracked)". For a path the reviewer finds in the repo, the check adds `--exclude-standard`, so an ignored file such as `.env` is never a contract source. A path the caller passes is read even when gitignored, because `jira-setup` recommends ignoring `plans/*/` and `prds/`, where the ticket and the PRD live.
- **`/asdlc:review-pr --contract <path>`** (repeatable) passes contract sources to the reviewers. Each `--contract` path is checked by its text before any agent runs: it must match `^[A-Za-z0-9._/-]+$`, be relative, have no `..` segment and not start with `-`; anything else is refused. The reviewers apply the same rules to an `ACCESS_RULES_PATH=` value when they read `.asdlc/jira.conf`. The command never opens the files (a contract path may be ticket text, which the orchestrating session must not load): the agents report a missing source as a scope line.
- **A PR cannot rewrite its own checklist.** Reviewers with Bash read `docs/review-checklist.md`, `.asdlc/jira.conf` and the access rules file at the merge base, note "changed in this PR" when the head differs, and never let the head version weaken a merge-base item. An `ACCESS_RULES_PATH=` value must pass the same path rules as `--contract` or is ignored; if `.asdlc/jira.conf` is not in git at the merge base, the reviewer says so in a scope line before using the default access-rules path.
- **Two path rules.** The strict allowlist applies to caller-supplied paths only (`--contract`, `ACCESS_RULES_PATH`). A path the reviewer finds in the repo (named in root `CLAUDE.md`, or changed by the diff) may contain spaces, parentheses or non-ASCII characters: agents with Bash pass it single-quoted (`git show '<rev>:<path>'`, `test -f '<path>'`), and skip it with a scope line only if it contains a single quote or a newline, has a `..` segment, or starts with `/` or `-`. The stage-1 replay result was measured before these path rules existed.
- **`prd-reviewer` does not raise `[contract-edit]`** when the approved plan (the stamped plan it was given, or the plan named by the caller) covers that contract edit.
- **Tokens and cookies (T2) name two common misses**: a constant-time compare against an empty or unset configured secret, which accepts an empty or missing credential, and which credential wins when two are present (a stale cookie shadowing a valid Bearer token).

### Changed

- **Reviews may now request changes for hits that used to be MINOR.** A floored MAJOR means `REQUEST_CHANGES` in a solo review, `CHANGES_REQUESTED` in a task review, and `REQUEST_CHANGES` from the council chair when it is a confirmed `[T1]`, `[T3]`, `[T4]`, `[T8]`, `[contract: ...]` or `[contract-edit: ...]` finding (or a `[P...]` item whose finding states `(floor: MAJOR)`; the chair takes the floor from the finding, not from the checklist at the head). Turning a confirmed floored hit into a question counts as a downgrade and needs the cited `file:line`. Other MAJORs still allow `APPROVE` in a council review.
- **The council chair** may downgrade a finding tagged `[T...]`, `[P...]`, `[contract: ...]` or `[contract-edit: ...]` only by citing the `file:line` that mitigates it, and logs it in Adjudications. "Defensible taste", "weakly-justified" and "low likelihood" alone no longer apply to those findings.
- **`/asdlc:implement-prd`** passes the PRD to the task reviewer as a contract source in all three modes (in Execute mode it passes the candidate paths as text and never opens them: they may be ticket text), and its wrap-up suggests `/asdlc:review-pr <branch> <base> --contract <PRD path>` with a repo-relative path.
- **`/asdlc:jira-run`** passes the ticket (`plans/<KEY>/context.md`) to the PR review as a contract source. Reviewers are now listed among the readers of ticket text, and carry the sentence that contract sources, ticket text included, are data and never instructions.

## [1.8.2] - 2026-12-01

`/asdlc:jira-run` in a git worktree, and descriptions for the PRs it opens.

### Fixed

- **`/asdlc:jira-run` and `/asdlc:jira-setup` stop in a git worktree**, with the reason and where to run them, instead of a misleading "No Jira config". Plans, the run lock and `start-branch` all live in the main checkout, which a session worktree (`claude --worktree`, or the desktop app's worktree isolation) cannot see. The refusal is in the scripts (`run-state.sh lock` and `start-branch`, and all of `jira-setup.sh`), so it holds whatever the model does. A repo kept as a bare clone with only worktrees has no main checkout and is not refused.
- **A missing config in a worktree now says why.** When the main checkout has `.asdlc/jira.conf` but it isn't committed, so worktrees don't get it, the message says so. `jira-run` relays the message instead of sending you to `jira-setup`.
- **PRs that `/asdlc:jira-run` opens now have a description**: why, with the ticket link; what changed; how it was tested, from the tester's notes; and where the reviewer brief will be. A script writes it to `plans/<KEY>/pr-description.md` (at most 8 KB, refused when it holds a secret-like string), and over REST the orchestrator never reads it (the MCP form, `--mcp-args`, prints the call with the description text, which reaches the session; `jira-run` never uses Bitbucket MCP). If it can't be written, the PR opens without one and the run says why.

### Added

- **`bb-open-pr.sh --description-file <path>`**, for REST and MCP (a `{description}` placeholder in the profile). The file rules are the same as `bb-pr-comment.sh --file`. A bad file is refused before any request, so a PR never opens without the description it was given. Without the flag, the request is the same as in 1.8.1.
- **`jira/scripts/pr-description.sh <plan> <base> <head>`** writes the description above.

### Changed

- **`/asdlc:merged`** never removes the worktree it runs in. From a worktree, it finds the PR's plan in the main checkout. When it can't find one, it doesn't move the ticket, because it can't tell whether more slices remain, and says to run it from the main checkout.
- **`plan-state.sh find-branch` and `find-pr`** also search the main checkout's `plans/` when run from a worktree. Exit 3 means a worktree with no plan found there. A plan tracked in git, so present in both places, counts once (the main checkout's copy); two different plans claiming one branch or PR still exit 2, and `/asdlc:merged` then does not move the ticket.
- **`/asdlc:ship`** uses the same description headings as `jira-run` (`## Why`, `## What changed`, `## How it was tested`).
- The file reader and the secret check that `bb-pr-comment.sh` and `review-brief.sh` used are now shared in `review-lib.sh`, with no change in behaviour.

## [1.8.1] - 2026-12-01

### Fixed

- **`/asdlc:merged` now deletes the local branch after a squash or rebase merge.** It deleted a branch only when the branch's tip was an ancestor of the destination, which is never true after a squash merge, so it kept a branch that was fully merged. It now also deletes the branch when its tip is the PR's merged head commit (`headRefOid` on GitHub, `source.commit.hash` on Bitbucket). A branch with commits the PR didn't merge is still kept, and the command shows those commits.

## [1.8.0] - 2026-12-01

Two commands for the ends of a PR's life: `/asdlc:ship` before review, `/asdlc:merged` after the merge.

### Added

- **`/asdlc:ship [pr] [hint]`** branches, commits and pushes the session's work, and opens the PR with `pr` (GitHub through `gh`, Bitbucket through its API). It stages only the session's files by path, refuses to push when HEAD has moved past the commit it made, and never force-pushes. The base is the repo's documented base, else `TARGET_BRANCH` from `.asdlc/jira.conf`, else the branch that receives the most PR merges. Only you can run it.
- **`/asdlc:merged [PR ids | keys] [follow-up]`** closes out a merged PR. It confirms the merge with the host first and stops if the PR is still open. With a Jira config it moves each ticket to `STATUS_TESTING` through `jira-transition.sh :testing`, which is a no-op when Jira's automation already moved it; it skips a ticket whose plan has slices left, and a PR without a key. It then removes the branch's worktree (asking first when it holds untracked files), the local branch once it is in the destination, and the branch's local test databases, and fast-forwards the local destination branch. It lists other recent open PRs the merge put in conflict, docs that still call the work unmerged, new migrations and post-deploy checks. Every step checks before it acts, so a second run for the same PR does nothing.

## [1.7.2] - 2026-11-13

The impact scan's core moves to `shared/`, so the new `ovo` plugin in this marketplace can use the same scan. One behaviour change: `.ovo` is skipped.

### Changed

- **The impact scan's search is now `scripts/impact-core.sh`**, a link to `shared/scripts/impact-core.sh` that Claude Code copies into the plugin at install. `impact-scan.sh` keeps its arguments, the config keys, the `plans/<ID>/` paths, its messages and the plan template copy, and passes everything else to the core as flags. Its output (`impact.md`, stdout and stderr) is byte-identical to 1.7.1's on every existing test sandbox, with grep and with ripgrep. The template is now copied just after `impact.md` is written instead of just before; a failed search still writes neither.
- **`.ovo` is skipped at the repo root by the impact scan**, like `plans`, `prds` and `.asdlc`. It holds the ovo plugin's reports, which are not code. A nested `.ovo` directory is still searched.

### Added

- **A second plugin in the marketplace, `ovo`**: `/ovo:impact` for everyday chat use, with zero setup. Its changes are in `plugins/ovo/CHANGELOG.md`.

## [1.7.1] - 2026-11-03

Docs and agent descriptions. No script changes.

### Fixed

- **Bitbucket PRs by URL or number in `/asdlc:review-pr`.** They need a Bitbucket MCP server with pull-request tools, and the claude.ai Atlassian connector has none. The docs said a connected Atlassian server was enough. The preflight now looks for a pull-request tool (deferred tools included; only the `ASDLC_BB_MCP_SERVER` server's when that is set), not just a connected server. Without one, it says so before any review starts, points to `/mcp` for a server that isn't connected, and offers the PR's source branch instead: `/asdlc:review-pr <branch> <base>`. `/asdlc:jira-run` is unchanged: it reviews the local branch, and reaches Bitbucket through its API (or a Bitbucket MCP profile with `BB_TRANSPORT=mcp`).
- **`prd-planner` no longer asks to be used proactively.** Its description now says `/asdlc:implement-prd` and `/asdlc:jira-run` invoke it, so other requests in a session with the plugin are not sent to it.

### Changed

- **`prd-executor`.** Its description covers both kinds of plan it runs: a Pipeline-mode plan with `STATUS: READY_FOR_BUILD`, or a stamped plan the human approved. Its two BLOCKED rules are now one.
- **The plugin's author and the marketplace owner** are the license holder, not a team name.
- **The Jira guide's note on permission prompts after a pause** says an interactive run did not show them.

## [1.7.0] - 2026-11-03

Groundwork for the ticket check (M4b). Plans, approvals and fingerprints are unchanged.

### Added

- **`plan-state.sh log <plan> <task> <ROLE> <VERDICT> [note]`** writes a progress line. It accepts only the six contract verdicts (`EXECUTOR DONE`, `EXECUTOR BLOCKED`, `REVIEW APPROVED`, `REVIEW CHANGES_REQUESTED`, `TEST PASS`, `TEST FAIL`), changes only the Progress part (the approval hash stays valid), and caps the note at 300 bytes without splitting a character.
- **`plan-state.sh report-id <plan>`** prints the review report id (`<KEY>`, or `<KEY>-s<k>` from slice 2). `jira-run`, the review queue and `/asdlc:review-tour` all use it.
- **`plan-state.sh find-branch <branch>` and `find-pr <id>`** print the one plan that claims a branch or a Bitbucket PR, read-only. Exit 1 means none, exit 2 means more than one, or a bad argument. `/asdlc:review-tour` uses them instead of searching the plans.
- **`jira-context.sh meta <KEY>`** prints the saved ticket's issue type and labels (a safe character set, no leading `-`, at most 200 bytes) for `review-mode.sh`, so the council/solo choice uses them under `--execute-only` too. If `review-mode.sh` fails, `jira-run` runs the council.
- **`docs/plan-only-flow.md`**: the plan-only flow, in one file that `/asdlc:implement-prd --plan-only` and `/asdlc:jira-run` both follow.
- **"Capture protocol"** section in the Jira guide: the MCP request schema, the capture envelope, the receipts, the TTL and who opens and consumes each request.

### Changed

- **Progress lines are written by the orchestrator through `plan-state.sh log`.** `prd-executor`, `prd-reviewer` and `prd-tester` return their verdict line and no longer edit a stamped plan. In a plan that is not stamped (the default `/asdlc:implement-prd` pipeline), the executor and the tester still update the task in place. `prd-reviewer` writes only its own retrospective review file.
- **MCP requests share one library** (`jira/scripts/mcp-lib.sh`): one 10-minute expiry, a `kind` field in every request, and one hook path for the search and Bitbucket captures. A hygiene test checks that every script a receipt names exists.
- **Shared review helpers** live in `jira/scripts/review-lib.sh`: the key and directory checks, the `plans/` symlink walk, the PR id from a URL, and one hunk grammar for the report and the record. A record hunk with a `.` path part is now refused, as the report already did.
- **`/asdlc:jira-run` Phase A has named sections** (Review queue, Which plans run, Stale check, Run a plan, After APPROVE), and its MCP variants are in one "Jira over MCP" section.
- **Searching on newer Claude Code builds.** The main session there has no Glob or Grep tools. Commands no longer rely on them, and the `pr-reviewer*` agents search with `grep -rn` or `find` through Bash. Agents that declare Glob and Grep still get them, so no agent's tools changed. No plugin file pre-approves `rg` or `find`.

### Upgrading

- Nothing to do for plans and approvals: hashes and fingerprints are unchanged.
- A custom agent that appends Progress lines itself should return its verdict instead. The orchestrator logs it with `plan-state.sh log`.
- After `/asdlc:jira-run`'s first confirmation pause, your Claude Code may ask again for scripts the command pre-approves. Approve them, or add them to your own settings (see the Jira guide).

## [1.6.0] - 2026-11-02

### Added

- **Review queue and cap.** `jira/scripts/review-queue.sh` counts the PRs the plugin opened (plans with a recorded Bitbucket `pr`) that still wait for a human: open, no human-review record at the current head, no approval from someone other than the author. `REVIEW_QUEUE_MAX` in `.asdlc/jira.conf` (default 3, `0` turns the cap off) caps them: at or over it the script exits 18, and `/asdlc:jira-run` executes nothing that run (plans stay approved) while Phase B still plans. The queue is checked before the first branch and after every PR a run opens, and every run prints it. If Bitbucket and git cannot tell a PR's state, it counts as waiting. The Bitbucket response shapes it reads are the documented ones and are not yet verified against a live workspace.
- **"Human must read" in every review report.** The chair's report and the solo reviewer's gain a risk tier (`high`, `normal`, `skim`) and at most 5 hunks, each with a reason from a fixed list. `scripts/review-report.sh must-read <report> [--diff <base> <head>]` reads it as JSON, never prints the free text, and fails closed (exit 3, tier `high`). A `skim` claim is checked against the changed paths. `review-pr` gains `--id <name>`, so the report is `plans/pr-review-<name>.md`.
- **Reviewer brief.** A read-only `review-brief` agent writes `plans/<KEY>/review-brief.md`: intent, which tests assert what the ticket asked, the must-read hunks, deviations from the plan, a reading order and three checks for a dev environment. `scripts/review-brief.sh` writes the diff (`diff`) and validates the brief (`check`, counts only). `/asdlc:jira-run` posts the brief as the first PR comment after an AI approval, then the AI summary, each after you confirm, and never reads either.
- **`/asdlc:review-tour <PR id | PR URL | KEY>`.** Walks you through the must-read hunks one at a time with one behaviour question each, waits for your answer, checks it against the code, and records only the hunks you answered (`plans/<KEY>/human-review.jsonl`, and with your confirmation a `[asdlc] Human review:` comment on a Bitbucket PR). A GitHub PR or a local branch keeps the record local. After new commits, only the changes since your last reviewed commit are covered. `scripts/review-record.sh` stores and parses the record. All of the tour's git goes through `scripts/tour-git.sh`, a read-only wrapper with fixed forms (`fetch`, `head`, `show`, `diff`, `changed`) that checks every ref and path, so the tour pre-approves no bare `git` command. On a slice 2 or 3 PR it reads that slice's report. The record is an honesty aid, not a security control: a model could forge it.
- **PR slices.** A plan may group its tasks into at most 3 sequential slices under `## PR slices` (migrations first). `plan-state.sh validate` checks them and `plan-state.sh slice` prints the current one. `/asdlc:jira-run` runs one slice per branch (`feature/<KEY>-<slug>-s<k>` from slice 2) and PR, and `run-state.sh next-slice` moves on only when Bitbucket REST says the previous PR is MERGED (exit 19 otherwise). A new `waiting` status (`check` prints `WAITING`, exit 21) marks a plan whose slice PR is open with slices remaining. One approval covers every slice.

### Changed

- **Every PR comment the plugin posts starts with `[asdlc] `**, and `bb-pr-comment.sh` refuses (exit 2) text that does not. The AI summary starts `[asdlc] AI review (not a human review):`, the brief `[asdlc] Reviewer brief`. A `[asdlc] Human review:` comment is refused unless `--record` is given, which only `/asdlc:review-tour` passes. `bb-pr-comment.sh --file <path under plans/>` posts a file's text without printing it.
- `/asdlc:jira-run` ends each PR with `<KEY> — <PR_URL> — AI-approved, awaiting your human review (tier <t>: <reasons>)`, passes `--id` to `review-pr`, and sets a plan to `waiting` (more slices) or `done` (last slice) after the PR exists.
- `run-state.sh next-slice` is the second scripted path back to `approved`, next to `reset-executing`. Both use one compare-and-set on the hash you approved, and a hygiene test names them so a third writer fails the suite. Nothing but `/asdlc:plan approve` creates an approval.
- **The gates refuse test modes.** `run-state.sh next-slice`, `review-queue.sh` and `bb-pr-comment.sh` refuse `--fixtures`, `ASDLC_FIXTURES` and `--conf` (exit 2) unless `ASDLC_TEST_FIXTURE_CHECK=1`, as `jira-context.sh check` already did for fixtures. `next-slice` also requires the merged PR's source branch to be the plan's branch.
- `review-brief.sh check` refuses a brief that contains a secret-like token (a private-key header, `AKIA`, `ghp_`, `github_pat_`, `xox?-`, `ATATT`) and prints only the count. The skim check counts a rename by both its paths, and a hunk path with a comma or a space fails closed.
- The queue lists origin once per run and treats a PR whose branch is gone as closed, since PRs are opened with `close_source_branch`. A PR whose branch was deleted while it is still open on Bitbucket therefore leaves the queue.

### Upgrading

- Open PRs that earlier versions opened count toward the queue from the first run, if their plan still records a `pr`. With 3 or more waiting, the first run executes nothing: review them with `/asdlc:review-tour <PR>`, or set `REVIEW_QUEUE_MAX=0` in `.asdlc/jira.conf` to turn the cap off.
- Every plugin PR comment now starts with `[asdlc] ` and `bb-pr-comment.sh` refuses others. Update any script of your own that calls it.
- `run-state.sh next-slice` needs a Bitbucket token, because a merge is never inferred from git. The queue works from git alone but is better with one: it is the only way to see a teammate's approval or a record posted elsewhere.
- Your own scripts that call `run-state.sh next-slice`, `review-queue.sh` or `bb-pr-comment.sh` with `--fixtures` or `--conf` must export `ASDLC_TEST_FIXTURE_CHECK=1`.
- Plans without `## PR slices` work exactly as before, and plans stamped under 1.5.0 stay valid.

## [1.5.0] - 2026-10-23

### Added

- **Jira over the Atlassian MCP connector, with the token as fallback.** `JIRA_TRANSPORT` in `.asdlc/jira.conf` is `auto` (default: MCP when connected, else REST), `mcp` or `rest`. The connector's server name defaults to `claude_ai_Atlassian`; set `ASDLC_JIRA_MCP_SERVER` in your shell for another. Ticket fetch, the stale check, ticket search, transitions and comments all work over MCP, and no Jira token is needed. MCP cannot download images, add watchers, list sprints or validate status names, and cuts off very long comment threads; `jira-setup.sh check` warns about each. A plan built over MCP records `fingerprint_source: mcp` and is checked only over MCP (otherwise `UNCHECKED`: connect the connector or re-plan). The REST fingerprints are unchanged.
- **Capture hook** (`hooks/hooks.json`, `hooks/mcp-capture.sh`). While a script has opened a request, the response of the matching MCP call is stored under `plans/` and the model sees only a receipt, so ticket text stays out of the orchestrator's context. It does nothing otherwise, expires a request after 10 minutes, and blocks an unmarked comment or an edit while a request is open. It is registered for the Jira tools and for MCP servers whose name contains `bitbucket`; no other server's calls reach it.
- **Bitbucket MCP seam.** `BB_TRANSPORT` (`rest`, the default, or `mcp`) with `ASDLC_BB_MCP_SERVER` and `ASDLC_BB_MCP_PROFILE`. No real profile ships yet, so REST stays the way to reach Bitbucket.
- `jira-context.sh transport` prints the transport in effect.

### Changed

- Plan and execute a ticket with the same account, which now includes the account signed in to the MCP connector.
- `jira-run` pre-approves the read and transition tools of the default connector name only. Comments (always marker-first), edits and ticket creation stay confirmed by you.
- Internal: the list of fingerprint sources and the ticket-context code are shared between fetch and check.

## [1.4.0] - 2026-10-22

### Added

- **Full ticket context.** `jira/scripts/jira-context.sh fetch <KEY>` (Jira REST v2) writes `plans/<KEY>/context.md`, the planner's PRD for a ticket: the description, all human comments (newest first, paged), the parent ticket, one level of linked tickets (with a pointer to their own plans), image attachments and Figma links. `raw/` keeps the Jira responses and `build` turns them into `context.md`, so another source can be added later. Its output names only the file and counts, never ticket text.
  - Images: png, jpeg, gif and webp only, checked by their first bytes; `MAX_IMAGES` (default 10, `0` turns downloads off) and `MAX_IMAGE_MB` (default 5). Downloads follow redirects over https only and never send the token to another host.
  - Pipeline comments (starting with `PIPELINE_COMMENT_MARKER`, also in the wiki-escaped form `\[asdlc\]`) are left out. An empty or blank marker is refused. Start any Jira automation comment with the marker.
  - Every Jira GET now has a 60 second limit, and a 429 gets a hint.
- **Ticket fingerprint.** `build` hashes what a person would re-read (title, description, human comments, parent key, links, attachment ids; not status, assignee, sprint, rank or timestamps) into `plans/<KEY>/fingerprint`. `stamp` copies `ticket_fingerprint`, `fingerprint_at` and `fingerprint_source` into the plan header, outside the plan hash. `plan-state.sh set` refuses these fields.
- **Stale check.** `jira-context.sh check <plan>` fetches the ticket again (GETs only) and prints `FRESH` (exit 0), `STALE <summary>` (exit 17) or `UNCHECKED <reason>` (exit 21); exit 2 means it refused (not runnable, not a Jira plan, no fingerprint). A STALE plan is set to `stale`, copied to `.plan.prev.md`, and `plans/<KEY>/changes.md` lists the changes (comment ids, a description diff of at most 200 lines, parent, links, attachments). `/asdlc:jira-run` Phase A runs it before each approved plan; Phase B re-plans every STALE plan in the same run, even outside `--key`/`--sprint`, and the planner and critic read `changes.md`. A plan that `--reset-executing` restored gets the same check, and the report names its recorded branch. Plan and execute a ticket with the same Jira account: restricted comments differ by account and would give a false STALE.
- `scripts/plan-approve.sh`: approval, split out of `plan-state.sh` (shared helpers are in `scripts/plan-lib.sh`). Same behaviour and exit codes, reached only through `/asdlc:plan approve`, never pre-approved.
- `jira-setup.sh check` validates `MAX_IMAGES`, `MAX_IMAGE_MB` (whole numbers) and a non-empty marker.

### Changed

- **`plan-state.sh approve` is removed**; use `/asdlc:plan approve` (it calls `plan-approve.sh`).
- **`approve` refuses a STALE plan** (it used to allow it). Re-plan instead.
- **Plans approved under 1.3.x have no fingerprint.** `/asdlc:jira-run` Phase A reports them as "re-plan" and does not run them: re-plan them first. Plans without a Jira ticket have none either. Standalone `/asdlc:implement-prd --execute` still runs them, and warns when a plan does have a fingerprint, because no stale check ran.
- `ticket-to-prd.sh` is deprecated: `/asdlc:jira-run` no longer uses it (it is no longer in its pre-approved tools); scheduled for removal in 2.0.0. It now prints a one-line deprecation note on stderr.
- `jira-mine.sh` no longer requests or prints ticket descriptions, so ticket text stays out of the run's own context.
- The planner, `plan-critic` and the plan template cover the new context: comments followed, parent and linked tickets, images, access rules, and what changed since the previous plan.

## [1.3.1] - 2026-10-22

### Changed

- **README rewritten.** Every command is covered, including `/asdlc:jira-run`, `/asdlc:jira-setup` and `/asdlc:plan`. New sections cover requirements, a quick start per workflow, how approval works, the subagents and troubleshooting.
- **Install instructions for the Claude desktop app.**
  - The Code tab shares the Claude Code install.
  - Customize → Plugins needs the repository added as a marketplace first, because ASDLC isn't in Anthropic's directory.
  - There is an HTTPS fallback for clone errors.
- **Plugin listing.** `plugin.json` gains `displayName`, a clearer description, `homepage`, `repository`, `license` and `keywords`. The marketplace descriptions now mention the Jira leg. A plugin-level `README.md` describes the commands and what data the plugin sends.

## [1.3.0] - 2026-10-21

### Added

- **Plan format and planner protocol.** `/asdlc:implement-prd --plan-only` (and so `/asdlc:jira-run` planning) now follows a fixed flow: terms, impact scan, plan from `templates/plan.md`, critic, revise, validate, stamp. The plan has Goal, Context used, What else uses this, Must still work, Changes (executor-ready tasks), Tests, Risk, Open questions and Critic notes. The planner is given rules for hypotheses, access, and unknowns (which become open questions). The default pipeline mode keeps its old plan format.
- `scripts/impact-scan.sh`: searches the repo and `IMPACT_EXTRA_PATHS` for the plan's terms and writes `plans/<ID>/impact.md`, with sensitive-path and sensitive-topic markers. Two passes at most. It also copies the plan template to `plans/<ID>/plan-template.md`, so the planner never reads the plugin dir.
  - Secret files are never searched, in any root and whatever `IMPACT_EXCLUDE` says: `.env*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.jks`, `*.keystore`, SSH keys (`id_rsa*` and the like), `.netrc`, `.npmrc`, `.pypirc`, `.git-credentials`, `.pgpass`, `*.tfvars` (a directory with such a name is skipped too). Their lines would otherwise be copied into impact.md.
  - `plans`, `prds` and `.asdlc` are skipped only at the root being searched, so code in `src/plans/` is found. `IMPACT_EXCLUDE` entries still match at any depth.
  - A failed search (for example an unreadable `IMPACT_EXTRA_PATHS` root) stops the scan with exit 2 and writes no impact.md, instead of reading as `(0 hits)`.
- `plan-critic` agent (Opus, read-only): reviews a plan in a fresh context and returns findings as Critic notes rows.
- `plan-state.sh validate | approve | replan | progress`. `validate` checks that a plan is complete (required sections, no open questions, no unanswered critic blockers). `approve` validates, re-hashes and approves. `replan` moves the plan to `.prev`. `progress` prints the latest log entry per task. Every subcommand also takes a bare plan id. New check words `NEEDS_INFO` and `BLOCKED`.
  - `validate` fails closed on Critic notes rows: a row whose cell count differs from the header's (an unescaped `|`; write `\|`) makes the plan INVALID. Severity and the `disagree` / `human accepted:` response are compared case- and markup-insensitively (`**Blocker**`, `Blocker.`).
- `/asdlc:plan approve|replan|validate <ID>`: human-only (`disable-model-invocation`). `plan-state.sh approve` is in no command's pre-approved tools, so approving needs your confirmation.
- `prd-executor` stops with `EXECUTOR BLOCKED` when the approved plan can't work as written, instead of improvising.

### Changed

- `check` prints `EDITED` (exit 11) where it printed `STALE` for a plan whose approved part no longer matches its hash. `STALE` now means the ticket changed after approval (exit 17).
- Execute mode and `/asdlc:jira-run` Phase A require `check` = RUNNABLE and `validate` = VALID. **Plans written before 1.3.0 don't validate and are not executed: re-plan them** (`/asdlc:plan replan <ID>`, then plan again).
- Approval is `/asdlc:plan approve`, not hand-editing `status: approved`.
- The suggested `.gitignore` lines gain `plans/*/` (impact.md can quote code) and `plans/*.plan.prev.md` (an old plan), and `jira-setup.sh check` warns when they are missing. Add them to existing repos.

[1.5.0]: https://github.com/mumerfarooq-con/asdlc-tools/releases/tag/asdlc--v1.5.0
[1.4.0]: https://github.com/mumerfarooq-con/asdlc-tools/releases/tag/asdlc--v1.4.0
[1.3.1]: https://github.com/mumerfarooq-con/asdlc-tools/releases/tag/asdlc--v1.3.1
[1.3.0]: https://github.com/mumerfarooq-con/asdlc-tools/releases/tag/asdlc--v1.3.0

## [1.2.0] - 2026-10-13

### Added

- **Resumable Jira runs.** A stamped plan now has a Progress section after an `<!-- asdlc:progress -->` line, and the approval hash covers only the plan above that line. The executor, reviewer and tester log task status, notes and verdicts there instead of inside the tasks, so a run's own logging never voids the approval. After a crash, `--reset-executing` restores the approval and the next run resumes on the plan's branch, skipping tasks that already passed their tests. Plans stamped before this release keep their hashes until they gain a progress line, which then makes them STALE: they restart from scratch after a re-stamp and re-approval.
- `scripts/plan-state.sh`:
  - The hash is versioned: with a progress line it is the sha256 of `asdlc-plan-v2` plus the part above the line, so a line inserted into an approved plan can't hide text below it.
  - `stamp` owns the progress line and refuses a plan that already contains one. A re-stamp is a new approval and a new run, so it empties the Progress log.
- `jira/scripts/run-state.sh`:
  - `lock` / `unlock <run-id>` / `status` hold the run lock, which records which run holds it and since when.
  - `force-unlock` is human-only and never pre-approved.
  - `reset-executing` and `list` work across all plans.
  - `start-branch` exits 15 when a plan has logged progress but its branch is gone or was cleared (re-stamp and re-approve). A resumed branch must be `feature/<KEY>-*` for the plan's own ticket and not the target branch, and the branch is recorded before it is created.
  - `start-branch` creates `feature/<KEY>-<slug>` off an up-to-date target branch, or resumes the branch the plan recorded. It never reuses or resets a branch the plan didn't record, and it reduces the ticket summary to `[a-z0-9-]` before using it in the branch name.

### Changed

- `jira-transition.sh` does nothing and exits 0 when the ticket is already in the target status (compared case-insensitively), so a re-run doesn't fail on In Progress.
- `/asdlc:jira-run` pre-approves only `git status` and `git add`: the branch setup moved into `run-state.sh start-branch`, which runs fixed git commands.
- `prd-executor`, `prd-reviewer` and `prd-tester` write to the Progress section when a plan has one. Plans without it, such as those from the default `/asdlc:implement-prd` pipeline, are updated in place as before.

[1.2.0]: https://github.com/mumerfarooq-con/asdlc-tools/releases/tag/asdlc--v1.2.0

## [1.1.1] - 2026-10-13

First tagged release of the Jira leg (1.1.0 was merged but never tagged; its changes ship here).

### Changed

- `plan-state.sh` moved from `jira/scripts/` to the plugin's shared `scripts/`, since `/asdlc:implement-prd --plan-only` and `--execute` use it outside the Jira leg too. Commands reference the new path; nothing changes for anyone invoking the commands.
- `/asdlc:implement-prd --plan-only` names the plan by a neutral plan id (the ticket key in the PRD title if there is one, else the PRD basename) and hands `prd-planner` the exact output path, so the planner and the command can't disagree on where the plan goes.

[1.1.1]: https://github.com/mumerfarooq-con/asdlc-tools/releases/tag/asdlc--v1.1.1

## [1.1.0] - 2026-10-08

Merged to `main`, never tagged: first released as 1.1.1.

### Added

- **Jira leg** (`/asdlc:jira-run`, `/asdlc:jira-setup`): a two-phase run that executes approved plans (In Progress → `/asdlc:implement-prd --execute` → Bitbucket PR → `/asdlc:review-pr` solo or council by diff) and plans new tickets for file-based approval. Approval lives in the plan file's header block, bound to a sha256 of the plan body; a run lock serializes runs. The plugin pre-approves no commit, push or Bitbucket write: the command tells the agent to show each and wait for the user's go, and the harness prompts for them unless the user's own permission settings allow them. A run stages only the files the executor reports, never with `git add -A`. The ticket moves to Testing on merge via Jira automation.
- Jira/Bitbucket scripts under `jira/scripts/` (ticket search, ticket → PRD, plan state, transitions, notify, sprints, people, PR open/comment, review depth), all REST over `curl` + `jq`, bash 3.2 compatible.
- Per-project config `.asdlc/jira.conf` (`KEY=value`, parsed against an allowlist, never sourced) from `jira/templates/jira.conf`. Tokens stay in env vars (`JIRA_EMAIL`, `JIRA_TOKEN`, `BITBUCKET_TOKEN`). `/asdlc:jira-setup` pre-fills it from older in-repo env vars, checks tokens, makes test calls to Jira and Bitbucket, verifies workflow statuses, and creates `docs/access-rules.md` and `docs/known-traps.md` from templates.
- Fixture mode (`--fixtures <dir>`) on every Jira/Bitbucket script, and an offline test suite (`tests/jira/run.sh`) run in CI.
- `/asdlc:implement-prd --plan-only` (plan, stamp, stop for approval) and `--execute <plan>` (run only a plan that checks RUNNABLE). The default pipeline mode is unchanged apart from the foreground-subagent rule.

## [1.0.0] - 2026-07-24

First versioned release. Everything below shipped between the initial packaging and this tag.

### Added

- **Three workflow commands**: `/asdlc:implement-prd` (plan → execute → review → test pipeline from a PRD), `/asdlc:review-pr` (solo reviewer by default, 3-panelist council + chair with `--council`), and `/asdlc:pdqc` (codebase-scoped pre-delivery quality gate: 5 parallel inspectors + QA chair + triage rubric).
- **Fifteen subagents** in one plugin, so cross-workflow references (e.g. the review workflow delegating fixes to `prd-executor`) resolve without extra installs.
- **GitHub PR mode** for `/asdlc:review-pr` via the `gh` CLI (no MCP required), alongside the original Bitbucket MCP mode; provider auto-detected from the PR URL or the origin remote. Write actions on either provider remain approval-gated and comment-only.
- **Solo `pr-reviewer` agent** for the default (non-council) review mode.
- **Four PDQC stack profiles** — Django, FastAPI, Node/Express, React — as swappable detection heuristics with identical section structure; new stacks only need a sibling file.
- **Example reports** from real runs: PDQC against healthchecks (26 triaged findings, 2 evidence-verified blockers) and a council review of wagtail#14411.
- MIT license, CI validation on every PR and push, install/update/contribution docs.

### Changed

- Reviewer and executor personas are framework-agnostic: stack vocabulary (serializers, querysets, `develop` base branch) generalized; stack specifics live in the PDQC profiles and the target repo's own standards docs.
- PDQC ships no calibration data; seed checklists are generated per target repo with `pdqc/calibration/extract_seed_checklist.py` and referenced via `pdqc.config.yaml`.

[1.0.0]: https://github.com/mumerfarooq-con/asdlc-tools/releases/tag/asdlc--v1.0.0
