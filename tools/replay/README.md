# tools/replay: escaped-bug harness (slice 1)

Maintainer tools, not part of either plugin: no command, agent or hook refers to them, and they ship no release of their own.
They measure review quality against **bugs that escaped**: a fix whose removed lines came from an earlier PR's own diff. This
slice is the deterministic half: mine the candidates from git (`escape-mine.sh`) and score saved review reports against them
by location, was the escaped line cited (`replay-score.sh`). Whether a finding names the right mechanism and consequence
stays with a human or a later optional LLM pass; slice 2 adds paid blind-clone runs. Nothing here calls a model or the network.

Needs bash (3.2 or 5), git, jq 1.6 or newer, and POSIX tools (mawk-safe awk). No Python.

## escape-mine.sh

```
tools/replay/escape-mine.sh --repo <path> --base main [--since 2026-01-01] [--fix-grep <ERE>] [--fix-subject-only]
    [--fix-key-re <ERE>] [--pr-re <ERE>] [--key-re <ERE>] [--exclude <ERE>] [--max-pr-files 60] [--max-pr-lines 2500]
    [--max-fix-lines 120] [--max-gap-days 60] [--no-text] [--out <file>]
```

Every repository-specific value is an argument; the defaults are generic. The tool only reads the repository
(`git -C <repo>` reads, no fetch, checkout or write) and uses no network. It never lets the repository start a program: no
user or system git config is read (git 2.32 or newer honours the switches), and textconv drivers, external diff,
`gpg.program`, fsmonitor and hooks are off for every call, so a hostile clone cannot run code through it. Output goes to
`${ASDLC_REPLAY_HOME:-$HOME/.asdlc/replay}/<slug>/candidates.jsonl`, where `<slug>` is the run ledger's slug of the **mined**
repository (the same hash rule as `plugins/asdlc/scripts/ledger-lib.sh`, which this script sources), so the candidates sit
beside that repository's ledger. The directories are 0700 (an existing wider one is closed to 0700) and the file 0600, written through a unique
temporary file in the same directory; a symlink or a directory owned by someone else is refused. `--out` writes a file of your choice instead. It prints `candidates: <n>` and `path: <file>`. The line format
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
with 1,000 fixes needs roughly 3 to 5 minutes. Restrict `--since` to bound it.

## replay-score.sh

```
tools/replay/replay-score.sh --candidate <file> --report <file> [--line <n>] [--window 10] [--table]
```

Scores one saved review report against the candidates by **location**: for each escape, did the report cite a line the bug
lived on, and how strongly? It reads the candidate file (schema.md), uses `head_file`/`head_line` (the lines the review saw;
`file`/`line` only when `head_line` is `null`), and prints one JSON line per escape:
`{"fix", "pr", "verdict", "best": {"file", "line", "severity", "source"} or null, "cited_files"}`. `--line n` scores only the
n-th candidate; `--table` prints one summary line (`escapes 3: caught 1, weak 1, missed 1`) instead. Severity is reported, never
judged; mechanism and consequence stay with a human.

**Verdicts.** A finding counts when its path matches (equal, or one a path suffix of the other, on a `/` boundary) and its line
lies within `--window` lines (default 10) of the blamed line; a cited range counts from its nearer end.

- `caught`: such a finding rated BLOCKER or MAJOR, carrying a `[T..]` tag, or an impact row "needs change".
- `weak`: such a finding rated lower or not rated (MINOR, should-fix, nit, "unrated", impact "unsure"); or a finding that names
  the file without a line (a bare file name, or a JSON finding without `line`); or only a "Human must read" row.
- `missed`: nothing. A finding in the same file but outside the window is nothing.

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
  searched for the citation), "fine" rows and everything outside a table are ignored. A row with a path but no line is weak even
  when it says "needs change".

Limits: citations in **diff coordinates** (the line within a hunk, or the new-file line of a later state) are not recognised and
count as misses; a prose sentence that happens to look like `name.ext:N` counts as a citation. Exit codes: 0 scored (also when
the report cites nothing), 1 a jq or awk step failed, 2 usage error or an unreadable or invalid input.

## Changes

- Slice 1 (2026-12): `escape-mine.sh`, `replay-score.sh` and the candidate schema. No plugin release: neither plugin changed.
- Review fixes (2026-12): the miner runs no program the repository names (textconv, external diff, gpg, fsmonitor), closes a wider
  data directory to 0700 and writes through a unique temporary file; wider redaction (Bearer, URL credentials, more token
  prefixes, `pass`/`pwd` names) with a test that pins it to `review-lib.sh`'s list; `"v":1` in every candidate; the head line
  follows a file renamed after the PR; the default key skips `SHA-256`, `UTF-8` and the like; the scorer reads "Human-must-read"
  headings, stops a bullet's severity at a blank line, and reads a top-level `findings` object and a list followed by a later `]`.
