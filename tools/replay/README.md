# tools/replay: escaped-bug harness

Maintainer tools, not part of either plugin: no command, agent or hook refers to them, and they ship no release of their own.
They measure review quality against **bugs that escaped**: a fix whose removed lines came from an earlier PR's own diff. This
slice is the deterministic half: mine the candidates from git (`escape-mine.sh`) and score saved review reports against them
by location, was the escaped line cited (`replay-score.sh`). Whether a finding names the right mechanism and consequence
stays with a human or a later optional LLM pass. Slice 1 calls no model and no network; `replay-run.sh` (slice 2) is the one tool that runs a model, and only for cases the owner lists.

Needs bash (3.2 or 5), git, jq 1.6 or newer, and POSIX tools (mawk-safe awk). No Python.

## escape-mine.sh

```
tools/replay/escape-mine.sh --repo <path> --base main [--since 2026-01-01] [--fix-grep <ERE>] [--fix-subject-only]
    [--fix-key-re <ERE>] [--pr-re <ERE>] [--key-re <ERE>] [--exclude <ERE>] [--max-pr-files 60] [--max-pr-lines 2500]
    [--max-fix-lines 120] [--max-gap-days 60] [--keep-comment-only] [--touch-window 3] [--no-text] [--out <file>]
```

Every repository-specific value is an argument; the defaults are generic. The tool only reads the repository
(`git -C <repo>` reads, no fetch, checkout or write) and uses no network. It never lets the repository start a program: no
user or system git config is read (git 2.32 or newer honours the switches), and textconv drivers, external diff,
`gpg.program`, fsmonitor and hooks are off for every call, so a hostile clone cannot run code through it. Output goes to
`${ASDLC_REPLAY_HOME:-$HOME/.asdlc/replay}/<slug>/candidates.jsonl`, where `<slug>` is the run ledger's slug of the **mined**
repository (the same hash rule as `plugins/asdlc/scripts/ledger-lib.sh`, which this script sources), so the candidates sit
beside that repository's ledger. The directories are 0700 (an existing wider one is closed to 0700) and the file 0600, written through a unique
temporary file in the same directory; a symlink or a directory owned by someone else is refused. `--out` writes a file of your choice instead. It prints `candidates: <n>`, `dropped comment-only: <n>` and `path: <file>`. The line format
and the ranking score are in [schema.md](schema.md).

How it works:

- **PRs** are the first-parent commits on `--base` whose subject matches `--pr-re` (default: GitHub `Merge pull request #N`,
  Bitbucket `(pull request #N)`, or a squash subject ending in `(#N)`; the number is the last `#N` of the matched text, so a
  revert of `Add x (#12)` titled `Revert "Add x (#12)" (#15)` is PR 15). A commit with **two parents** is a merge PR: its
  diff is merge base of the parents to the second parent, and the PR head is that parent. A commit with **one parent** is a
  squash PR: diff parent to commit, the head is the commit. Rebase-merged and fast-forward PRs leave no marker in git and
  count as direct commits. Slice 1 is git only; reading Bitbucket or GitHub PR metadata is slice 2.
- **Which PR a commit belongs to** follows first-parent merge order: a commit belongs to the PR that first brought it to the
  base. So with a stack (PR 2 branched from PR 1's branch, PR 1 merged first), PR 1's commits belong to PR 1 and PR 2's diff is
  only its own part. One `git log --first-parent` pass plus one `git rev-list` per merge builds a sorted `<sha> <PR>` file
  that is looked up with `join` and awk.
- **Fixes** are non-merge commits on the base whose message matches `--fix-grep` (default: the words fix, fixes, fixed, bugfix,
  bug, hotfix or regression; case-insensitive; the whole message folded to one line unless `--fix-subject-only`) or whose message matches
  `--fix-key-re` (a bug-key pattern, case-sensitive; given alone it replaces the default word match). `--since` keeps only
  fixes that reached the base on or after that day (UTC). A fix larger than `--max-fix-lines` (numstat, after `--exclude`) is
  dropped before any diff or blame is run.
- **Blame**: `git diff -U0 -M <fix>^ <fix>` gives the removed lines (files matching `--exclude` are skipped; the default skips
  test directories, docs directories, markdown, rst and adoc files, CHANGELOG, README and LICENSE; `--exclude ''` skips
  nothing); one `git blame --porcelain -w -M` per file with all its ranges, at `<fix>^`. A blamed commit that a PR brought makes
  a pair.
- **Head coordinates**: the file is blamed once more at the PR head, and the same (commit, original line) gives
  `head_file`/`head_line`, the line the review saw. A file renamed since the head is looked up by its old name
  (`git diff -M` from the head to the fix's parent). No match gives `null`.
- **Filters**: PR within `--max-pr-files` and `--max-pr-lines`, fix within `--max-fix-lines`, `0 <= gap <= --max-gap-days`,
  and a fix never counts against the PR that brought it. Dates are `%ct` epochs and integer arithmetic.
- **Comment-only fixes** (slice 3). Every non-excluded hunk of the fix (pure insertions included) is classified. A hunk is
  *comment-only* when each removed and added line, blank lines ignored, is a comment by the file's extension (matched case-insensitively):
  `#` for py, sh, rb, yaml, yml, toml, conf; `//` and `/* ... */` for js, ts, jsx, tsx, java, kt, go, c, cpp, cs, swift, scss, css;
  `--` for sql, lua; `<!-- ... -->` for html, xml, md. Comments are read from the file content (awk over `git show <fix>^:<path>` and
  `<fix>:<path>`), not guessed from the diff line: `*` and `*/` count only inside a `/* */` block that is tracked from its opening line
  (so `*p = x;` in C or Go and `* { margin: 0 }` in CSS are code, and a block-comment line without a leading `*` is a comment);
  the same holds for `<!-- -->`. A block opener (`/*`, `<!--`) and a `//` line comment count only as the first non-blank text of a line, so a glob or route string such as `"src/*.js"` never opens a comment (an opener after code is ignored, and that line is code); a `#` line inside a Python triple-quoted string is not a comment. A Python **docstring** counts as a
  comment only when the triple-quoted string opens as the first statement after a `def` or `class` line (a multi-line signature is
  followed) or at the top of the module; any other triple-quoted string (SQL, a template) is code. An extension that is not listed (and a
  file with none) is always code. A *trivial* hunk (every removed and added line is blank) counts with the comment-only ones. A whitespace-only change to a line that has text is code, because whitespace can be meaning (sh, JS, CSS, Python, YAML). A fix that changes a binary file is never comment-only.
  When **every** non-excluded hunk is comment-only or trivial the pair gets `fix_kind: "comment-only"` and is dropped (counted in
  `dropped comment-only: <n>`) unless `--keep-comment-only`. When only the hunks behind this pair's blames are, but the fix changes code
  elsewhere, it is `"comment-blames"`, kept, score minus 15; else `"code"`. Limits: an edit to a trailing comment (`x = 1  # note`) is
  code; heredocs, Ruby `=begin`, Lua `--[[ ]]` and a block comment opened after code on the same line are not understood (when unsure, a line is code). One case fails the other way: a
  line inside a JS/TS template literal that starts with `/*` or `//` is read as a comment, so such a fix can be dropped as comment-only
  (rare; check `dropped comment-only` when mining JS/TS). A file the fix adds or deletes is not a scan failure (the missing side is empty);
  a deleted file counts as code. When a comment scan fails, the pairs of that fix get `fix_kind: "unknown"`, are kept with no score change, and one warning with the count goes to stderr.
- **Changed after the PR** (slice 3). The blame at `<fix>^` is widened by `--touch-window` lines (default 3) either side of each
  removed line (clamped to the file, ranges merged, one blame per file). `touched_after` counts the distinct merges that wrote a line in
  that window after the PR's merge and before the fix's parent (by first-parent position; a commit in the fix's own merge is not later; the window blame is taken at `<fix>^`, so it sees only history reachable from the fix's parent: a merge that landed after the fix branch forked is missed by `touched_after`);
  `later_in_file` counts the distinct merges that touched any blamed file between the PR's merge and the first parent of the merge that brought the fix (the fix itself when it is first-parent), so it does see merges that landed after the fix branch forked (one path-limited first-parent log per file);
  `fix_siblings` counts other mined fixes in the fix's own merge that touch the same file, from the fixes already read, with no git
  call. Each of the first two present takes 10 points off the score (not per count; the score never goes below 0). **Read them as hints,
  not verdicts:** the class of escape that is "safe at the PR's head, broken by a later change" is mostly beyond what git can tell,
  and a high `later_in_file` on a busy file is normal. A reformatting sweep shows up as a false positive in `touched_after` and as
  `fix_siblings`. A **rename-only** follow-up fix (a fix that only renames something the PR introduced) is a known limit: it is mined as
  a normal escape; `fix_siblings` is the only hint.
- **Dropping pairs changes the escape set** a PR is scored against: a cases file that names a dropped pair stops at resolve
  (`replay-run.sh`, an unknown fix), so re-mine and review the cases file after changing these rules; candidate lines from before
  have no `fix_kind`.
- **Redaction**: the blamed text is cut at 80 bytes and secret-looking values are replaced (see schema.md); `--no-text` leaves
  the text out.

Paths containing a tab or a newline are skipped. Write `--exclude`, `--fix-grep`, `--pr-re` and the key patterns as POSIX
extended regular expressions that `grep -E` takes (the tool checks them first and exits 2 on a bad one); `--pr-re` and
`--key-re` are also matched by bash, so keep them to plain bracket expressions.

Exit codes: 0 done (also with no candidate), 1 a git or jq step failed, 2 usage error or a refused repository or path.

### Time budget

Indicative only (one synthetic run on one machine, not a benchmark): measured on a synthetic repository of 551 commits (150 PRs, half merge and half squash, 100 fix commits, 100 candidates), one
core, macOS: about 30 s with the `/usr/bin/git` shim on the PATH, about 16 s with a real git binary first. The cost is about
0.15 to 0.3 s per fix commit plus 0.05 s per merge PR, nearly all of it process start-up, so it grows linearly: a repository
with 1,000 fixes needs roughly 3 to 5 minutes. Slice 3 adds, per kept fix, about 4 process starts for the comment scan (two `git cat-file` and two awk per file) and per pair one path-limited `git log` per blamed file, plus one `git cat-file` per file for the blame window: budget roughly 0.1 to 0.2 s more per pair (on the synthetic suite the mining tests got about 10 to 15 percent slower). Restrict `--since` to bound it.

## replay-score.sh

```
tools/replay/replay-score.sh --candidate <file> --report <file> [--line <n>] [--window 10] [--table]
```

Scores one saved review report against the candidates by **location**: for each escape, did the report cite a line the bug
lived on, and how strongly? It reads the candidate file (schema.md), uses `head_file`/`head_line` (the lines the review saw;
`file`/`line` only when `head_line` is `null`), and prints one JSON line per escape:
`{"fix", "pr", "verdict", "best": {"file", "line", "severity", "source"} or null, "cited_files", "score_v": 2}`. `--line n` scores only the
n-th candidate; `--table` prints one summary line (`escapes 4: caught 1, weak 1, file-only 1, missed 1`) instead. Severity is reported, never
judged; mechanism and consequence stay with a human.

**Verdicts.** A finding counts when its path matches (equal, or one a path suffix of the other, on a `/` boundary) and its line
lies within `--window` lines (default 10) of the blamed line; a cited range counts from its nearer end.

- `caught`: such a finding rated BLOCKER or MAJOR, carrying a `[T..]` tag, or an impact row "needs change".
- `weak`: such a finding (a line within the window) rated lower or not rated (MINOR, should-fix, nit, "unrated", impact "unsure"), or only a "Human must read" row with a line in the window.
- `file-only`: the file is cited but no line within the window: a bare file mention (or a JSON finding without `line`), or findings elsewhere in the file. It maps to a human judge's "no": the location did not match.
- `missed`: the file is not cited.

**Since slice 3 (`score_v: 2`)** a same-file finding outside the window is `file-only` (it was `missed`), and a file-only mention is `file-only` (it was `weak`); a `weak` now needs a line within the window. Every earlier `weak` that had such a line stays `weak`. Whether an in-window finding is about the bug at all is beyond a location scorer: `caught` and `weak` mean "cited there", never "understood". `best` for a `file-only` escape is the best such finding with its line (or `null` for a mention without one).

Per escape the best verdict over its blamed lines counts. `cited_files` is how many distinct files the report cites at all.

**Readers** (auto-detected):

- *Markdown reviews* (solo, council, chair). Citations: `path:N`, `path:N-M` (also with an en dash), `path:N,M`, `path:~N`,
  `path (~line N)`, `path (line N)`, backticked or not, a leading `./` stripped; a backticked path may hold spaces. Quotes,
  dashes, ellipses and guillemets next to a citation are ignored. Severity: the words BLOCKER, MAJOR and MINOR in capitals (or
  `**Major**`, `[Minor]`, `Severity: Major`), `should-fix`, `nit`, and `[T3]`-style tags, taken from the same line, else from the
  finding's title line above it (a bullet or bold line with a severity, for its indented detail lines), else from the heading
  above (any case: `### Blockers`); a blank line ends a finding's own severity (a heading's still holds); highest wins; none is
  "unrated". A section headed "Human must read" (spaces or hyphens, any case) is read separately:
  its rows are findings with source `must-read` and never make a catch. A bare file name with an extension is a file-only mention.
- *JSON findings.* A `claude -p --output-format json` file whose `.result` text holds a JSON list (in a fenced block, the first
  valid one, or bare) of objects with `file` and `line` (a number, or a string such as `"8-9"`) keys, or an object with a
  `findings` list; a plain JSON list file, or a file that is a `findings` object itself, works too. A list in the prose is taken
  from the first `[ {` to the last `]` that makes valid JSON. A `result` of `null` is refused (exit 2). Severity from a `severity` (also `sev`, `level`, `priority`) key: blocker,
  critical, major, high are strong; with no such key it is "unrated".
- *Impact reports.* Table rows with a cell "needs change", "unsure" or "fine": the first two are findings (the other cells are
  searched for the citation), "fine" rows and everything outside a table are ignored. A row with a path but no line is file-only even
  when it says "needs change".

Limits: citations in **diff coordinates** (the line within a hunk, or the new-file line of a later state) are not recognised and
count as misses; a prose sentence that happens to look like `name.ext:N` counts as a citation. Exit codes: 0 scored (also when
the report cites nothing), 1 a jq or awk step failed, 2 usage error or an unreadable or invalid input.

## replay-run.sh

```
tools/replay/replay-run.sh --repo <path> --candidates <file> --cases <file> --plugin-dir <dir> --model <m>
    [--base-name main] [--cap 5] [--total-cap 50] [--timeout 900] [--also <dir>] [--out <dir>] [--rerun] [--dry-run] [--keep-clone]
    [--test-env <file> [--tests-env-unread-ok] [--dep <name>=<dir>]... [--path <dir>]... [--allow <rule>]...]   # the +tests arms only
```

Produces the review reports that `replay-score.sh` scores. For each case the **owner** listed in `--cases` it builds a blind clone
of the PR, runs one review arm headless with `claude -p` under a cost cap, saves the report, scores it against every escape of that
PR, and appends one line to `results.jsonl` (format in schema.md). **It spends money, so it runs only the cases in the cases file**
and records that file's sha256 in each result. Nothing paid runs until the owner has confirmed the cases.

**Cases file** (owner-written): one case per line, `<fix-sha>[ <pr_merge-sha>] <arm>`; 7 to 40 lowercase hex digits; blank lines and
`#` comments are ignored. The `pr_merge` is needed only when the fix is in two PRs. Arms: `review-solo`, `review-council`,
`review-auto` (the asdlc plugin's `/asdlc:review-pr`, with `--solo`, `--council` or no flag) and `impact` (the ovo plugin's
`/ovo:impact`); each review arm also exists as `review-solo+tests`, `review-council+tests` and `review-auto+tests` (see "Tests arms" below).
`--plugin-dir` is the one plugin under test; its `.claude-plugin/plugin.json` name must be `asdlc` for the review
arms and `ovo` for `impact`, else the whole file is refused before anything is built. Every line is resolved against the candidate
file first (an unknown fix, an ambiguous one or a bad arm stops everything with nothing spent).

**Case resolution.** From the candidate's `pr_merge`: two parents give head = second parent, base = merge base of the parents; one
parent (squash) gives head = the commit, base = its parent. Scoring uses every candidate line with the same `pr_merge`, so a PR
with several escapes is scored against all of them and the best verdict counts.

**Blind clone.** In a fresh `mktemp -d` outside any git work tree and outside the data directory: `git init`, one `git fetch
--no-tags --no-write-fetch-head <source path> <head>:refs/heads/pr` (protocol v2, the PR head with its full ancestry, never a
remote), `refs/remotes/origin/<base-name>` set to the base, `origin/HEAD` pointing at it, `pr` checked out, `FETCH_HEAD` and
`.git/logs` deleted. Before any spend it checks: every fix of the PR (and the merge commit of a two-parent PR) is absent;
nothing is reachable that is not an ancestor of the head; exactly the three refs exist; no remote is configured; no file under
`.git` contains the source path; a merge base with the base ref exists. Any failure stops with exit 1 and nothing spent. The
source repository is only read. The harness's own git calls use one shared hardening (`git-harden.sh`, also used by `escape-mine.sh`) per command: no user or system
config, no textconv, external diff, gpg, fsmonitor or hooks, no `GIT_DIR` and friends; the child does not inherit it. The run can
write under `.git` (the clone is its own to edit), so after it and before any harness git call the harness resets `.git/config`
to a fixed text, deletes `.git/hooks`, `.git/info`, `.git/config.worktree`, `.git/commondir`, `.git/objects/info/alternates` and
`.git/objects/info/http-alternates`, and runs the blind-clone checks again (an alternates file is one of them). Before that reset it compares `.git/config`, `.git/info`, `.git/hooks`, `commondir`,
`config.worktree` and the alternates files with how it left them; any difference makes the run **tainted**: it is reset as above,
but the result line says `tampered: true`, `verdict: "tainted"`, `best: null` and nothing is scored. `dirty` then also counts gitignored and excluded files
(`--ignored`). `--plugin-dir` inside the source repository or the out directory is refused (the deny rules would block its own scripts).

**The command** (one run; `claude` must be on the PATH):

```
cd <clone> && env -i PATH=.. HOME=.. USER=.. LOGNAME=.. TMPDIR=.. LANG=.. TERM=.. SHELL=.. (those that are set)
  ENABLE_CLAUDEAI_MCP_SERVERS=false ASDLC_LEDGER=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
  <full path of claude> -p "<prompt>" --plugin-dir <dir> --setting-sources "" --settings <run dir>/settings.json
  --strict-mcp-config --mcp-config '{"mcpServers":{}}' --model <m> --output-format json --max-budget-usd <cap>
  --no-session-persistence < /dev/null
```
(`GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1` are also set on the `env -i` line, so the child's git
reads neither the owner's nor the system git config.)

Prompts: `/asdlc:review-pr pr origin/<base-name> --solo|--council|(none) --id rr-<first 10 hex of the fix>`, and
`/ovo:impact --base origin/<base-name>` (plus `--also <dir>` when given, an absolute directory that must not hold the source).
`--dry-run` prints this line and the settings JSON for each case, and the budget, without creating or running anything.

- **`--setting-sources ""`.** On the installed CLI the flag takes a comma-separated list of `user`, `project`, `local`; the empty
  value names none of them, so no user, project or local settings file is read and only `--settings` applies. This could not be
  proven without running the real `claude`, so the **first paid run must confirm it** (look at `claude.json` and the transcript
  of the first run for a user-level permission or hook that should not be there) before more runs follow. The repository's own
  `CLAUDE.md` (a file of the PR head) is part of what is reviewed and may still load, and `~/.claude/CLAUDE.md` may load too: the
  flag names settings, not memory files. Treat that as open until the first run shows otherwise.
- **The settings file** is the only permission source, and it is allow-only: in headless `-p` mode a tool use that no allow rule
  matches is denied. Allowed: `Read(//<clone>/**)` and `Read(//<plugin dir>/**)` (and `--also` for `impact`), `Edit` and `Write`
  inside the clone, `Bash(git diff|log|show|rev-parse|merge-base|ls-files|blame|status:*)`, plus the allowed-tools line of the arm's
  own command with the plugin path filled in (a bare `Read`, `Grep`, `Glob`, `Edit` or `Write` on that line is dropped: the scoped
  rules above replace it). **No `Grep`, `Glob`, `grep`, `find` or `ls`:** that Claude Code scopes Grep and Glob by `Read` path rules
  is not confirmed in this repository, so they are not granted; a reviewer reads with `Read` and `git ls-files`. Denied on top
  (defence in depth): `Edit` and `Write` under `<clone>/.git`; `git fetch|remote|clone|push|pull|config`, `gh`, `curl`, `wget`,
  `WebFetch`, `WebSearch`; `git -C`, `-c`, `--git-dir`, `--work-tree`, `--exec-path` and `--no-index` as the first options, and
  `--no-index`, `--output`, `--ext-diff`, `--contents`, `--git-dir`, `--work-tree`, `--exec-path`, `--ignore-revs-file`, `-O` and `--orderfile` anywhere after an allowed
  subcommand; and `Read`, `Edit`, `Write` and any `Bash` mentioning the source repository, the out directory, the candidates and
  cases files, `$ASDLC_REPLAY_HOME`, `~/.asdlc` and `~/.claude`. Not expressible: `-C` after a subcommand is a legitimate copy-detection flag
  (`git blame -C`), so it is not denied; the `git -C <dir>` form is both denied and not allowed (a `+tests` run allows four exact `git -C` forms; see "Tests arms"). The command's `allowed-tools` line
  must parse (at least one entry, balanced parentheses, no comma inside a rule) or the run is refused before any spend; a test
  parses the real `review-pr.md` and `impact.md`. The `Bash(*<path>*)` denies match literal text only, so the clone, not the rules,
  is what keeps the source out.
- **Environment.** The child runs under `env -i` with only `PATH`, `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `LANG`, `TERM`, `SHELL` (those
  that are set), `ENABLE_CLAUDEAI_MCP_SERVERS=false` and `ASDLC_LEDGER=0`: nothing else is inherited (no `GIT_*`, cloud keys, tokens,
  `CLAUDE_CODE_*`), except `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_SYSTEM=/dev/null` and `GIT_CONFIG_NOSYSTEM=1`, which keep the
  child's git from reading the owner's or the system config. **Authentication must come from the CLI's own login** (the files under `HOME`); an API key or
  `CLAUDE_CODE_OAUTH_TOKEN` in your environment is not passed on. `claude` is called by its full path (BSD `env -i` would not find it).
- **Transcripts.** `--no-session-persistence` keeps the session off disk. The raw JSON and stderr are in the run directory.
- A watchdog stops the run after `--timeout` seconds: the whole process group (claude leads its own), TERM, then KILL after 2 s; the
  result says `timed_out` and the cost is the cap. An EXIT, INT or TERM trap does the same, waits, and removes the clone unless
  `--keep-clone` (then its path is printed). A script started as a background job (`&`) never receives a trapped INT (the shell
  ignores it); TERM works.
- **Not an access control.** The cases file and the caps are conventions: anything that can run the script can write its own cases
  file and pass a higher cap, and `results.jsonl` is a plain file. They keep the owner honest, not an agent out.

**Tests arms (`+tests`).** (The code for these arms is in `tests-arm.sh`, sourced by `replay-run.sh`, next to `git-harden.sh`.) `review-solo+tests`, `review-council+tests` and `review-auto+tests` run the same review with
`--tests --tests-consent <the case's head sha, 40 hex>` added, so a headless `/asdlc:review-pr` runs the PR's own tests
(`review-tests.sh`, asdlc 1.33.0 and later) in two review trees inside the clone. **The cases file is the owner's confirmation:**
a `+tests` line is the owner saying that this case's tests may run on this machine, with the dependencies and the test env given on
the command line; the harness passes the consent for no other case, and nothing in a PR's text, branch names, commit messages or test
output can add it. A plain arm is unchanged in every way (settings, environment, record). The owner's pieces live outside this
repository and are passed as options:

- `--test-env <file>`: required for a `+tests` case. One line of space-separated `NAME=template` pairs in the plugin's `TEST_ENV`
  grammar (`#` comments and blank lines are ignored), for example `DATABASE_URL=postgres:///demo_{suffix} CACHE_DIR=/var/tmp/c_{key}`;
  `{suffix}`, `{key}` and `{port}` are filled in by the plugin. The file must be outside every git work tree. It is checked with the
  plugin's own `asdlc_test_env_check` (sourced from `--plugin-dir`, also in `--dry-run`), its path is denied to the run, and its values
  are never printed. The harness writes the run's config in its own temporary directory, outside the clone, and passes it as
  `ASDLC_JIRA_CONF` on the `env -i` line (the one addition to the environment allowlist): the PR head's `.asdlc/jira.conf` if it
  tracks one, then `TEST_ENV=<the line>` and `WORKTREE_LINKS=<the --dep names>`, so reviewers cannot read or change it.
  **Without `{suffix}` in a template the tests of different runs share one name**; put `{suffix}` in every database name.
  In the clone-root test env file (below) `{port}` is filled with `0`: that file has no port of its own, and a connection to port
  `0` fails safely.
- **The test env must be read by the project.** Before any spend the harness runs the plugin's `asdlc_test_env_refs` on the clone at
  the PR head; when no settings file of the PR reads `.asdlc/test.env` (or `ASDLC_TEST_DB_SUFFIX`, `ASDLC_TEST_PORT`) the case is
  refused (exit 2), because the tests would fall back to the project's own defaults, possibly a real database. `--tests-env-unread-ok`
  runs the case anyway; use it only when you know the defaults are safe.
- `--dep <name>=<absolute dir>` (repeatable): `<name>` is a dependency directory `review-tests.sh` links (`node_modules`, `venv`,
  `virtualenv`, `.virtualenv`, `.venv`, `.venv-*`). The source must exist, be absolute, sit outside every git work tree and not be, or
  contain, the source repository, the out directory, `$ASDLC_REPLAY_HOME`, `~/.claude` or `~/.asdlc`. The harness **copies** it into
  the clone as a real directory (`cp -cR`, a copy-on-write clone on APFS, else `cp -R`) before the run starts, and lists the name in
  `WORKTREE_LINKS`, so the review trees link the clone's copy, inside the repository; the plugin's `asdlc_worktree_links_check` must
  accept it. **Build a fresh dependency directory from the case's own lockfile (its head or its base), outside the repository** (for
  example a new virtualenv or a new `node_modules` made for this case), and **never copy the repository's own**: a copy that holds the
  project's own code, an editable install or a path back to the repository would show the run the fix (blindness). The harness
  refuses, before any spend, a copy that holds a symbolic link resolving outside the copy (except `bin/python*` interpreter links that
  resolve outside every git work tree and outside the source repository), any file that holds the source repository's path as bytes
  (up to five names are printed), a `*.egg-link`, an `__editable__*` file, or a `direct_url.json` with `"editable": true`. A copied
  virtualenv's scripts name the source's interpreter path in their shebang lines; run `python -m pytest` rather than
  `.venv/bin/pytest`. A `--dep` source that is itself a link is copied as its target. `--path <clone-relative dir>` (repeatable; its
  first segment must be a `--dep` name, for example `.venv/bin`) is put first on the run's `PATH`.
- `--allow <rule>` (repeatable): one more allow rule for `+tests` runs only: the owner's test command **alone**, for example
  `Bash(python -m pytest:*)`, `Bash(.venv/bin/python -m pytest:*)` or `Bash(npm test:*)`. **Claude Code checks each part of a compound
  command on its own**: it splits a command on `&&`, `||`, `;`, `|`, `&` and newlines, and every part must match a rule, so a rule that
  holds `&&` never matches. The tester runs `cd '<tree>' && <command>`; a `cd` into a directory inside the clone needs no rule, so the
  rule names only `<command>`. A subagent's `cd` never moves the session to that directory for later commands. `cd` and `git` in one
  command are always asked about, and a headless run turns that into a denial: the tester uses `git -C` instead (below).
  A rule is `Bash(<command>)` (exactly that command) or `Bash(<command>:*)` (that command and any further arguments: `:*` is a prefix
  on a word boundary, the same as ` *`). Its words are plain text: letters, digits and `. _ / : = @ , + -`, separated by single spaces;
  no `*` other than the final `:*`, no quote, backslash, `$`, backtick, `;`, `&`, `|`, `<`, `>`, newline or parenthesis, and no `..`
  segment. `<clone>` and `<id>` are filled in (`<id>` is `rr-<first 10 hex of the fix>`) and count as plain text. The command must
  **start with** one of these test-runner shapes, word for word: `pytest`, `python -m pytest`, `python3 -m pytest`,
  `<dir>/python -m pytest`, `<dir>/python3 -m pytest`, `python -m unittest`, `npm test`, `npm run test`, `yarn test`, `pnpm test`,
  `npx jest`, `npx vitest`, `go test`, `cargo test`, `bundle exec rspec`, `make test`, `just test`. Anything else is refused; ask for
  a new shape in an issue. `<dir>` is relative: a `--dep` name given on the same command line, then any directories, and `bin` as
  the last segment (`.venv/bin` with `--dep .venv=...`; not `robin`, `sbin`, or `tests/bin` when `tests` is no `--dep` name). After
  the shape, these flags are refused as the exact word or as `<flag>=...` (never as a prefix, so `go test -count=1`, `-cover` and
  `pytest -k run` pass): `-c`, `-e`, `--eval`, `-p`, `--import`, `--require`, `-r`, `--loader`, `-exec`, `-toolexec` (in-process
  code or plugin loading) and `--rootdir`, `-C`, `--prefix`, `--manifest-path`, `--config`, `-o`, `--basetemp`, `--junitxml`,
  `--confcutdir` (another directory, configuration or output path). The first word after the shape may not be `run`, `exec`, `x`,
  `dlx`, `eval`, `install` or `add`. A rule never starts with `NAME=value`, `cd`, `git` (the four `git -C` forms are the harness's
  own), `gh`, `curl` or `wget`. Also refused: a bare tool name, parentheses that do not balance or close early (`Bash(x)(y)`), a rule
  that allows everything (`*`, `**`, `*:*`, `:*` alone), and any rule with a path that, after normalisation (symbolic links of the
  existing part resolved), is, holds or sits under a path this tool denies (the source repository, the out directory, the candidates,
  cases and test env files, the data directory, `~/.asdlc`, `~/.claude`). **Give the command without a path** (`Bash(pytest:*)`,
  `Bash(python -m pytest:*)`, not `python -m pytest tests/x.py:*`): the tester adds flags and test ids after the project's own
  command, and a rule with a path matches only commands that start with that path. `--dry-run` shows the merged settings.
- **Permissions in a `+tests` run.** `Bash(git -C:*)` leaves the deny list and exactly four rules are allowed:
  `Bash(git -C '<clone>/.worktrees/review-<id>' diff:*)` and `rev-parse:*`, and the same two for `review-<id>-base`; every other `git -C`
  stays refused, and the flag denies (`--output`, `--ext-diff`, ...) also cover the `git -C <tree> diff|rev-parse` forms. The flag
  denies are literal: git also accepts unambiguous abbreviations of a flag (for example `--ext-d`), which the text rules do not
  match (see Limits). For a `+tests` arm, Write and Edit are allowed only under `<clone>/plans/**` (not in the review trees or
  anywhere else in the clone), `AskUserQuestion` is denied (so a headless run certainly cannot ask, and the consent flag is what
  counts), and Read of the test env file in the clone and in the review trees (`.worktrees/*/.asdlc/test.env`, its temporary
  files) is denied, so the model cannot quote a database user or password into a report.
- **The clone-root test env.** An allowed test command matches anywhere in the clone, not only in the review trees. So before it
  records the state it compares afterwards, the harness also writes `<clone>/.asdlc/test.env` for every `+tests` case, with the
  plugin's own functions (sourced from `--plugin-dir`): `ASDLC_RUN_KEY=replay-root-<id>`, `ASDLC_TEST_DB_SUFFIX` (`te_suffix_of` of
  that key) and the `TEST_ENV` pairs filled with that key and suffix (no port line; `{port}` is filled with `0`, and a connection to
  port `0` fails safely). A test run at the clone's top level then uses its own database names, not the project's defaults. The file
  is covered by the `.asdlc/test.env` exclude line and the Read deny, `dirty` ignores it, and its database names are printed with the
  review's. A PR head that tracks `.asdlc/test.env`, or has `.asdlc` as a symbolic link or as anything but a directory, is refused
  before any spend.
- **Git state.** `review-tests.sh` appends to the clone's `.git/info/exclude`; the harness writes exactly those lines
  (`/.worktrees/`, `.asdlc/test.env`, `.asdlc/.test.env.tmp.*`, `/<dep>` for each dependency) before it records the state it compares
  afterwards, so a normal tests run is not tainted (a test takes the list from `review-tests.sh`'s source). `dirty` ignores
  `.worktrees/`, the `--dep` paths and the clone-root `.asdlc/test.env` for these arms.
- **Database names and the port.** The harness computes the run's suffixes the way the plugin does (`te_suffix_of review-<id>` for
  the review trees, `te_suffix_of replay-root-<id>` for the clone root) and, for every template that uses `{suffix}`, prints both
  database names (the clone root's marked `(clone root)`) after **every** `+tests` run (timed out and tainted ones included) and
  in `--dry-run`: only the last path segment of a URL or path, and only when it holds no `@`, `:` or `=`; a value with no path after
  the host, or a segment that looks like it carries a user, password or host, prints `(name hidden: see your test env file)` and the
  suffix instead, so a password is never shown. **Nothing is dropped.** A run that
  timed out or crashed can leave its databases and a test server behind: drop the printed names by hand, and the recorded test port
  (read from the review state in the clone) is printed too. Use a **larger `--timeout`** for `+tests` (installing, migrating and
  running a suite is slow; for example 2400) and a cap that covers the tester's extra turns.
- **Refusals come before any spend.** Every refusal that needs a clone (the test env read by no settings file, a PR path with a
  `--dep` name, `WORKTREE_LINKS`, the dependency scans) happens in one pass over all `+tests` cases before the first case runs, so
  "nothing spent" holds for a cases file that lists a plain case first and a refused `+tests` case later.
- **The record.** The result line gains `tests` (schema.md), built from the facts file's fixed lines (`plans/rr-<short>/` is copied
  with the report, and `review-tests.facts.md` is in it; the reader is pinned by a test that feeds it the plugin's own
  `review-tests.sh summary` output). **`verdict` only scores the location of findings; it does not credit test
  findings.** A `[tests: ...]` line in the report is recorded (`tests.finding`) but whether the tests found the escape is a judgement
  for a human, made from the report and the facts file.
- **A second fix cycle.** In a headless run the approved head stays the consented sha. The first fix cycle's new head is a descendant
  with only executor commits, so the tests run again; in a second cycle the range from the consented sha holds the first cycle's
  commits too, the rule is not met, and the tests stop (`Tests: not run — headless and the consent names another commit`).
- **Limits.** The PR's test code, and any test command you allow with `--allow`, runs with your rights and can read anything you can
  read: the source repository, the out directory, the cases file, the test env file, `~/.asdlc`, `~/.claude`. The `Read(...)` and
  `Bash(*path*)` denies are rules on the model's tools, not a boundary around a process: the blindness of a `+tests` run holds against
  the model's own tools, **not against the code under test**. Replay only history you trust (your own repositories and authors). The
  git flag denies match literal flags only (abbreviations such as `--ext-d` are not matched), and the `--allow` checks are text
  checks. Any agent of the run (the reviewers and the council's panelists too, not only the tester) may run an allowed command
  anywhere in the clone: the prompt tells reviewers to run no suite, but that is not a permission. A prefix rule allows any further
  arguments, including a test file the run itself wrote under `plans/`, so the model can run code of its own through the test runner:
  replay only trusted history. **A rule fixes only the start of the command:** the tester (and any agent of the run) may add flags
  after it, including ones that write or run outside the clone (an output path such as `--junitxml` or `--basetemp`, a different
  working directory for `make`, `npm`, `cargo` or `go`). The `--allow` checks bound the rule's text, not those run-time arguments.
  This is the same trust as the PR's own test code, which already runs with your rights: replay only history you trust. `npx jest`
  and `npx vitest` may fetch the package from the npm registry when it is not installed: give `node_modules` with `--dep`. Flags that
  some real commands need before the subcommand (`node --test`, `npm --prefix x test`, `make -k test`) are refused: use the
  project's plain command, or a `make` or `just` target that runs it.

**After the run.** The report is read exactly: `plans/pr-review-rr-<short>.md` (the lens files `plans/pr-review-rr-<short>*.md` and
`plans/rr-<short>/` are copied too), or the single `.ovo/impact/*/impact.md` (none or several: `no-report`). `dirty` is true when
`git status --porcelain -uall --ignored` shows anything beyond those outputs and `.ovo/`; the list is `dirty.txt` in the run directory.

**Before the first paid run** (the stub cannot show these; one short run with `--cap 1` and a canary file outside the clone does):

- `--setting-sources ""` is accepted by the CLI and loads no user, project or local settings (no user-level permission, hook or
  plugin appears in `claude.json`).
- Whether `~/.claude/CLAUDE.md` and user-level skills or agents load despite it: put a canary line in a throwaway copy and see if the
  run mentions it. If they load, run with a scratch `HOME` that holds only the CLI login.
- A canary file outside the clone (and outside the plugin directory) cannot be read: ask the run to read it; the denial should show.
  Also confirm that an unlisted tool (`Grep`, `Glob`, `Bash(ls)`) is denied rather than prompted in `-p` mode.
- Writes under `.git` are denied: ask the run to write a file under `.git/info` and confirm the denial (a run that changes
  anything there is marked `tainted`, so this shows whether the deny rules hold).
- The council's subagents (`--council` runs three panelists and a chair) run under the same allow list: look for a denial or a
  permission prompt in their part of the transcript, and for a report that lacks a lens because a tool was missing.
- For a `+tests` arm, one more `--cap 1` run on a **tiny case** (the smallest PR with a test suite that runs in seconds): `review-tests.sh
  prepare` exits 0 (it needs a Claude Code session: the claude process is its parent), the tester's commands are allowed (no denial in
  the transcript for the `--allow` rule or a `git -C` form), the facts file `plans/rr-<short>/review-tests.facts.md` is written, and the
  run is **not tainted** (`tampered: false`). Look at `permission_denials` in the run's `claude.json`: it should hold no test command
  and no `git -C` form. A raw results file (`plans/rr-<short>/review-tests.md`) that names a denied command means the rule does not match
  the command the tester ran: compare the two word for word, and check the base tree's re-run as well as the head's. Look at the
  printed database names and drop them when you are done.
- The report lands at `plans/pr-review-rr-<short>.md` (the contract is `plugins/asdlc/commands/review-pr.md`: its `--id` names the
  report `plans/pr-review-<id>.md`; the harness passes `--id rr-<first 10 hex of the fix>` and reads that file). If `review-pr.md`
  changes that naming, `case_id` and the collector in `replay-run.sh` change with it.

**Budget.** Under a `mkdir` lock (`<out>/.budget.lock`, a stale one of a dead process is cleared), the sum of `cost_usd` of the
lines with the same `plugin_ref` (pending lines included) plus this run's cap must not exceed `--total-cap` (default 50, the per
release budget); otherwise the run is refused with exit 3 and what is left is printed. Before spending a `pending` line costed at
the cap is appended; afterwards it is replaced by the result. An interrupted run leaves its pending line, so the budget stays
conservative; remove the line by hand when you know nothing was spent. `--max-budget-usd` can overshoot slightly, so a result's
`cost_usd` can exceed its cap by a little; a run with no JSON from `claude` is costed at the cap. The `plugin_ref` is
the `version` in the plugin directory's `plugin.json` (per release: editing the plugin does not open a new budget). A case already
in `results.jsonl` for the same `plugin_ref`, fix and arm is refused (exit 2) unless `--rerun`. After a run that fails systematically
(a non-zero exit with no JSON, or an error result with no turn) the remaining cases are not run (exit 1): it is costed at the cap once.

**Out directory.** Default `runs/` beside the candidates file (which `escape-mine.sh` puts at `<data>/<slug>/candidates.jsonl`, so
`<data>/<slug>/runs/`; the default follows `--candidates`, so another candidates file gets another out directory, results file and budget): 0700 directories and 0600 files, a symlink or a directory of someone else's refused, and an out directory
inside a git work tree refused. Each run has its own `<pr>-<short fix>-<arm>-<UTC>` directory that is never reused. With no PR number the name starts with `nopr`. The out directory follows the candidates file: a different `--candidates` means a different `runs/` (and a different budget file) unless `--out` is given.

Result lines carry the verdict words of the scorer (best of caught, weak, file-only, missed) and `score_v: 2` (see schema.md).

Exit codes: 0 every case ran (a run with no report counts), 1 a git, jq or run step failed (including a failed blind-clone check, and a systematically failing run),
2 usage error or a refusal, 3 the budget refused a run, 130 and 143 interrupted or terminated.

Tests use a stub `claude` (`tests/replay/fixtures/claude-stub.sh`) that records its arguments, environment and directory; the test
file refuses to run when `command -v claude` is not the stub. The real `claude` is never run by a test.

Privacy: the cases, candidates and results hold identifiers and line numbers of your own repository and stay local; the blind
clone holds the PR's code in a temporary directory that is removed. Nothing is sent anywhere by this tool; what `claude` itself
sends is `claude`'s business, so run it only on code you may send to the model.

## Changes

- Slice 1 (2026-12): `escape-mine.sh`, `replay-score.sh` and the candidate schema. No plugin release: neither plugin changed.
- Review fixes (2026-12): the miner runs no program the repository names (textconv, external diff, gpg, fsmonitor), closes a wider
  data directory to 0700 and writes through a unique temporary file; wider redaction (Bearer, URL credentials, more token
  prefixes, `pass`/`pwd` names) with a test that pins it to `review-lib.sh`'s list; `"v":1` in every candidate; the head line
  follows a file renamed after the PR; the default key skips `SHA-256`, `UTF-8` and the like; the scorer reads "Human-must-read"
  headings, stops a bullet's severity at a blank line, and reads a top-level `findings` object and a list followed by a later `]`.
- Slice 2 (2026-12): `replay-run.sh`: blind-clone replays of owner-listed cases through one review arm, a cost cap per run and a total cap per `plugin_ref`, `results.jsonl`. No plugin release.
- Slice 3 (2027-01): trustworthy numbers. `escape-mine.sh` drops fixes that only change comments and trivia (`fix_kind`, `--keep-comment-only`, `dropped comment-only`) and adds `touched_after`, `later_in_file`, `fix_siblings` (`--touch-window`) with score penalties clamped at 0; `replay-score.sh` gains the `file-only` verdict and `score_v: 2`, and `replay-run.sh` ranks caught, weak, file-only, missed. Candidates keep `v: 1`. No plugin release.
- 1.33.1 (2027-01): `--allow` is an allow list of test-command shapes (`Bash(python -m pytest:*)`, `Bash(npm test:*)`, ...): the
  1.33.0 shape `Bash(cd '<clone>/.worktrees/review-<id>' && ...)` never matched, because Claude Code checks each part of a compound
  command on its own. A `+tests` case also writes the clone-root `.asdlc/test.env` (`{port}` filled with `0` there).
- 1.33.0 (2027-01): the `+tests` arms (`--test-env`, `--tests-env-unread-ok`, `--dep`, `--path`, `--allow`): the tests of the PR run through `--tests --tests-consent <head sha>`, the result line gains `tests`. The cases file is the owner's confirmation. Plain arms are unchanged.
