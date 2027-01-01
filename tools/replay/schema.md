# Candidate file format (schema version 1)

`escape-mine.sh` writes one candidate per line (JSON Lines, UTF-8, no blank lines; an empty file means no candidate).
`replay-score.sh` reads it. A candidate is one pair: a fix commit that removed or changed lines which an earlier PR's own
diff had added. Readers must ignore keys they do not know; writers add new keys just before `score`, so that `score` then `v` stay last (`v` is the last key always).
A line with no `fix_kind` was mined before the comment-only and later-change rules (slice 3); `v` stays 1 because the change only adds keys.

```json
{"pr":12,"pr_merge":"<40 hex>","pr_time":1700000000,"pr_files":3,"pr_lines":58,"key":"PROJ-31","fix":"<40 hex>",
 "fix_time":1700432000,"fix_lines":6,"gap_days":5,
 "blames":[{"file":"src/calc/total.txt","line":34,"head_file":"src/calc/total.txt","head_line":4,"sha10":"9f8e7d6c5b","text":"total = price * qty"}],
 "fix_kind":"code","touched_after":0,"later_in_file":1,"fix_siblings":0,
 "score":58,"v":1}
```

Keys appear in this order; `v` is last. All integers are JSON numbers without a fraction.

| key | type | meaning |
| --- | --- | --- |
| `pr` | integer or `null` | the PR number read from the subject of the commit that brought the PR to the base (the last `#N` of the matched text); `null` when `--pr-re` matched a subject with no number |
| `pr_merge` | string, 40 hex | that commit: the merge commit (two parents) or the squash commit (one parent) |
| `pr_time` | integer | its committer time, epoch seconds |
| `pr_files` | integer | files the PR changed (`git diff --numstat -M`, merge base to PR head; for a squash PR, parent to commit; nothing excluded) |
| `pr_lines` | integer | lines added plus removed in that diff (binary files count 0) |
| `key` | string or `null` | the first match of `--key-re` in the fix message (default: a Jira-style key, two or more capitals then a dash and digits, such as `PROJ-12`, without the look-alikes `SHA-256`, `UTF-8`, `ISO-8601`, `RFC-`, `CVE-` and a few more; `--fix-key-re` when that was given and `--key-re` was not, with no such list), else `null`; a match holding a tab or a newline is `null` |
| `fix` | string, 40 hex | the fix commit |
| `fix_time` | integer | when the fix reached the base: the committer time of the first-parent commit that brought it (the commit itself when it was committed directly), epoch seconds |
| `fix_lines` | integer | lines added plus removed by the fix in files that `--exclude` did not skip |
| `gap_days` | integer | `(fix_time - pr_time) / 86400`, rounded down, never negative |
| `blames` | array, at least one | the removed or changed lines of the fix that the PR's own commits wrote, ordered by `file` then `line` |
| `fix_kind` | string | `"code"`, `"unknown"` (the comment scan failed; kept, no score change), `"comment-blames"` (the hunks that produced this pair's blames only change comments, but the fix changes code elsewhere) or `"comment-only"` (every non-excluded hunk of the fix, pure insertions included, is a comment or trivial; such a pair is dropped unless `--keep-comment-only`). How a comment is told is in README.md; a fix that only touches files whose extension is not listed there is always `code` |
| `touched_after` | integer | distinct merges on the base after the PR's and before the fix's own that wrote a line within `--touch-window` (default 3) lines of a blamed line, in the file as it was at the fix's parent, so it sees only history reachable from the fix's parent (0 = none); a hint that the code may have been broken later |
| `later_in_file` | integer | distinct merges on the base after the PR's and before the fix's own that touched any blamed file at all, counted up to the first parent of the merge that brought the fix (so a merge that landed after the fix branch forked counts) |
| `fix_siblings` | integer | other mined fix commits in the fix's own merge that touch the same file (a fix series; a reformatting sweep also shows up here); counted from the mined fixes, no git call |
| `score` | integer 0 to 100 | the ranking score below; higher means a more probable real escape |
| `v` | integer | the schema version of this line, `1`; a reader that meets another value must not guess |

Each element of `blames`:

| key | type | meaning |
| --- | --- | --- |
| `file` | string | the path at the fix's parent (the fix's own diff, old side). Raw UTF-8: no quoting of non-ASCII characters |
| `line` | integer, 1 based | the line number at the fix's parent (old side of the fix) |
| `head_file` | string or `null` | the same file at the PR head; `null` when `head_line` is `null` |
| `head_line` | integer or `null` | the number of that same line (same commit and original line) in the file at the PR head, which is the line the review saw; `null` when it was not found there (the file was absent at the head and no rename to it was found, or the line was changed by a later commit of the PR itself). A file renamed between the PR head and the fix is followed (`git diff -M` from the head to the fix's parent), so `head_file` can differ from `file` |
| `sha10` | string, 10 hex | the first 10 characters of the commit that wrote the line |
| `text` | string, optional | the line, at most 80 bytes cut on a UTF-8 boundary, with secret-looking values replaced by `[redacted]`; absent with `--no-text` |

**Which coordinates to use.** A review report cites the lines of the PR as it was reviewed, so a scorer uses `head_file` and
`head_line`, and falls back to `file` and `line` only when `head_line` is `null`. Those fall-back numbers describe a later
state of the file and may be off by a few lines.

**One line per (PR, fix) pair.** A fix touching lines of two PRs gives two lines (same `fix`, different `pr_merge`). A PR
with several fixes gives several lines (same `pr_merge`). Lines of the same fix that belong to different PRs are separate
candidates.

**Ranking and the score.** The file is sorted by `score` descending, then `gap_days` ascending, then `fix`, then `pr_merge`.

    score = 25 if key is not null
          + 8 * min(number of blames, 5)
          + 20 if fix_lines <= 20, else 10 if fix_lines <= 60, else 0
          + 15 if gap_days <= 14,  else  5 if gap_days <= 30, else 0
          - 15 if fix_kind is "comment-blames"
          - 10 if touched_after > 0
          - 10 if later_in_file > 0       (per signal present, not per count)
    score is clamped at 0 (the sum can go negative)

A named bug key, several removed lines of the PR, a small fix and a quick fix are each a reason to believe the fix repaired a
real bug of that PR; a fix that only rewrote the PR's comments, or a blamed spot that later merges also touched, is a reason to doubt it. The score is a hint for ordering a list for a human, not a measure of review quality.

**Redaction.** Before the 80-byte cut, these are replaced by `[redacted]`: a PEM private key header, an AWS access key id,
GitHub tokens (`ghp_`, `gho_`, `ghs_`, `ghu_`, `ghr_`, `github_pat_`), GitLab (`glpat-`), npm (`npm_`), Google API (`AIza`) and
`sk-` / `sk_live_` keys, Slack tokens, Atlassian tokens (`ATATT`, `ATBB`), JWTs, `Bearer <token>`, the user and password of a
URL (`scheme://user:pass@host`), and the value of any assignment (`=` or `:`) to a name containing `key`, `secret`, `token`,
`password`, `passwd`, `pass` or `pwd` (any case). Every shape that `review-lib.sh` looks for is in the list (a test fails when
one is added there and not here). It is a **best effort** for common shapes, not a guarantee, and the file paths and the `key`
are not redacted: keep the candidate file private (it stays local, 0700/0600) and use `--no-text` when even that is too much.

# Cases file (written by the owner, read by `replay-run.sh`)

Plain text, one case per line: `<fix-sha>[ <pr_merge-sha>] <arm>`. The shas are 7 to 40 lowercase hex digits matching the start of
a candidate's `fix` and `pr_merge`; give `pr_merge` only when the same fix appears in two PRs. `arm` is `review-solo`,
`review-council`, `review-auto` or `impact`; a review arm may end in `+tests` (`review-solo+tests`, ...), which adds `--tests --tests-consent <the
case's head sha>`. **A `+tests` line is the owner's confirmation that the tests of that case may run.** Blank lines and text after `#` are
ignored. Only cases listed here run.

# Result line (`results.jsonl`, schema version 1)

`replay-run.sh` appends one JSON line per run to `<out>/results.jsonl`. Keys in this order; readers ignore unknown keys.

| key | meaning |
| --- | --- |
| `v` | `1` |
| `fix`, `pr_merge`, `pr` | the case (full shas; `pr` is a number or `null`) |
| `arm` | the arm that ran |
| `cases_sha256` | sha256 of the cases file that allowed the run |
| `plugin_ref` | the `version` in the plugin directory's `plugin.json` (`unknown` when it has none) |
| `model` | the model pinned with `--model` |
| `models` | the keys of `modelUsage` in claude's JSON (`[]` when there is no JSON) |
| `cost_usd` | claude's `total_cost_usd`, or the cap when claude gave none |
| `subtype`, `is_error`, `num_turns` | from claude's JSON, else `null` |
| `wall_s`, `exit`, `timed_out` | seconds, the exit status of `claude`, whether the watchdog killed it |
| `dirty` | the run left files beyond the arm's expected outputs |
| `tampered` | the run changed what git reads or runs under `.git` (config, info, hooks, commondir, config.worktree, alternates); it was reset and not scored |
| `verdict` | the best `caught` / `weak` / `file-only` / `missed` over the PR's escapes, in that order, `no-report` when no report was written, `tainted` when `tampered`, or `score-error` |
| `best` | the best finding (replay-score.sh's `best`) plus `fix`, the escape it matched, or `null` |
| `score_v` | `2`: the scorer's verdict rules of slice 3 (below); a line without it was scored by the first rules |
| `tests` | only for a `+tests` arm (the key is absent otherwise): the run's own tests, from the fixed lines of the copied `review-tests.facts.md` (below) |
| `run` | the run directory name, last |

`verdict` and `best` score the **location** of findings only. **They do not credit test findings:** a failing test the report names is not
a `caught`. Whether the tests found the escape is a human's judgement, made from the report and the facts file.

`tests` (only for `+tests` arms): `{"consent": true, "facts": <bool: the facts file was written>, "result": "ran"|"environment"|"none"|"not-run"|null,
"passed", "failed", "skipped", "errored": <sums over the Command lines, or null without facts>, "new_failures": <n or null>, "new_failing": [<test ids,
at most 50; "unnamed" for an id the plugin would not keep>], "pre_existing": <n or null>, "environment": "dependencies changed"|"other"|null,
"changed_setup": <bool or null>, "finding": <bool: the report holds "[tests: ">, "finding_setup": <bool: the report holds "[tests-setup]">}`.
Only the facts file's fixed lines are read (anchored line shapes, digits and the plugin's id pattern); nothing else from the run's files is copied
into the record. `consent` is `true` for every `tests` object: the harness passes the consent only for a `+tests` case of the owner's cases file.

While a run is in flight the file holds a pending line instead: `{"v":1,"status":"pending","run","plugin_ref","arm","fix","cost_usd":<cap>}`;
the result replaces it. The budget counts both.

# Score line (`replay-score.sh` output, score version 2)

One JSON line per escape: `{"fix","pr","verdict","best","cited_files","score_v":2}`. `verdict` is `caught`, `weak`, `file-only` or
`missed` (rules in README.md); `best` is the best finding of that verdict, or `null` for `missed`: its `line` is `null` for a
`file-only` mention with no line. `score_v` is `2` since slice 3: version 1 had no `file-only` (a finding in the file but outside the
window was `missed`, a bare file mention was `weak`), so readers that compare runs must check `score_v`. The result line of
`replay-run.sh` carries the same `score_v`.
