# Contributing to asdlc-tools

This repository holds two plugins and their marketplace: `plugins/ovo` (Ovo) and `plugins/asdlc` (ASDLC). Files both use live in `shared/`, and each plugin links to them (see [shared/README.md](shared/README.md)).

1. **Branch off `main`.** On Windows, clone with `git clone -c core.symlinks=true …`: the plugins reach `shared/` through symlinks, and without it they check out as text files.

2. **Local test loop.**

   ```
   /plugin marketplace add ./asdlc-tools
   /plugin install ovo@asdlc-tools       # and/or asdlc@asdlc-tools
   /reload-plugins
   ```

   Run the changed workflow against a scratch repo; iterate. `claude --plugin-dir plugins/ovo` (or `plugins/asdlc`) loads one plugin straight from your checkout.

3. **Validate before pushing.**

   ```
   claude plugin validate --strict .
   claude plugin validate --strict plugins/asdlc
   claude plugin validate --strict plugins/ovo
   bash tests/jira/run.sh        # asdlc's offline script tests (needs jq)
   bash tests/ovo/run.sh         # Ovo's offline script tests (needs jq)
   bash tests/replay/run.sh      # the maintainer replay tools (tools/replay; needs jq and git)
   ```

   The scripts are written for macOS's bash 3.2 as well as bash 5; run a changed test file under `/bin/bash` too. CI runs bash 5 only.

   The runners run several test files at once; see [Running the tests](#running-the-tests) for the options and the rule for agents.

4. **Bump the version and changelog of each plugin you changed.** Any change to plugin content (commands, agents, scripts, PDQC assets) bumps that plugin's `.claude-plugin/plugin.json` per semver — patch for fixes/wording, minor for new capability (agents, profiles, modes), major for breaking workflow contracts — and adds an entry to its changelog: `CHANGELOG.md` at the root for ASDLC, `plugins/ovo/CHANGELOG.md` for Ovo. A change in `shared/` changes both plugins: bump both, with an entry in each. `/plugin update` delivers changes reliably only when the version moves.

5. **Open a GitHub PR.** Reviewers nitpick inline and/or run `/code-review` or `/asdlc:review-pr` on the diff.

6. **On merge**, a maintainer tags each changed plugin from the repo root, then publishes a GitHub Release for each tag:

   ```
   claude plugin tag --push -m "asdlc %s" plugins/asdlc
   claude plugin tag --push -m "ovo %s" plugins/ovo
   ```

   The path must be the plugin directory, not `.`. Tags are `asdlc--v<version>` and `ovo--v<version>`. Teammates run `/plugin marketplace update asdlc-tools` then `/reload-plugins`.

7. **Reminders:** kebab-case names; no `../` paths at runtime (a plugin never reads `shared/` directly, only its own links); use `${CLAUDE_PLUGIN_ROOT}` for scripts and support files. This is a public repo — never commit ticket keys, internal URLs, real seed checklists, or anything mined from company project-management data.

## Running the tests

`tests/jira/run.sh`, `tests/ovo/run.sh` and `tests/replay/run.sh` take the same options:

```
bash tests/jira/run.sh                 # every file, as many at once as there are CPUs, slowest first
bash tests/jira/run.sh -j 1            # one file at a time, with live output
bash tests/jira/run.sh -j 4 claims     # only the files whose name contains "claims"
bash tests/jira/run.sh --changed       # only the files that cover what changed since origin/main, plus test-hygiene.sh
bash tests/jira/test-claims.sh         # one file on its own
```

- Run in parallel, each file's output goes to its own log, printed whole and in name order. The summary line (`<n> test file(s), <m> failed`) and the exit status are as before.
- `--changed` picks a test file when it names a changed file, or names a script that sources one (followed through). A change to `tests/jira/helpers.sh` picks every file.
- A full run takes a lock shared by every worktree of the clone (`asdlc-test.lock` in the git common dir). A second full run prints `waiting for the suite lock held by PID …` and starts when the first ends. A lock whose runner is gone is removed by the next run.
- Progress: `cat "$(git rev-parse --git-dir)/asdlc-test-status-jira"` (`-ovo` for Ovo's), one `done <k>/<n> <file> ok|FAIL` line per finished file.
- The tests never read your git config. `tests/jira/helpers.sh` gives git a test-only config (no commit signing, none of your hooks or templates, `main` as the default branch) and, on macOS, calls the real git binary rather than the `/usr/bin/git` shim.

**Agents:** a subagent (an executor, a tester, a reviewer, any fan-out agent) runs single test files or `run.sh --changed`, never the full suite. Only the orchestrating session runs the full suite, once, before it reports done. `--changed` can miss a file that covers a change indirectly; that one full run catches it.
