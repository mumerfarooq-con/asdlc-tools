#!/usr/bin/env bash
# replay-run.sh on synthetic repositories with a stub `claude` (tests/replay/fixtures/claude-stub.sh). The real claude is never
# run: the stub goes first on PATH, and this file refuses to go on when `command -v claude` is anything else.
# All this file's scratch space lives in one private directory, so the temp-dir count another test file takes is not disturbed.
_PRIV="$(mktemp -d)" || exit 1; export TMPDIR="$_PRIV"
. "$(dirname "$0")/helpers.sh"
SANDBOXES+=("$_PRIV")
TEST_TMP="$(cd "$TEST_TMP" && pwd -P)"   # the physical path: the tool prints physical paths
RR="$RT/replay-run.sh"   # run with the shell running this test, so /bin/bash (3.2) covers the tool too

STUBBIN="$TEST_TMP/stubbin"; mkdir -p "$STUBBIN"; cp "$RFIX/claude-stub.sh" "$STUBBIN/claude"; chmod +x "$STUBBIN/claude"
export PATH="$STUBBIN:$PATH"
if [ "$(command -v claude)" != "$STUBBIN/claude" ]; then echo "refusing to run: claude on the PATH is not the stub" >&2; exit 1; fi
unset LC_ALL
export CLAUDE_CODE_FOO=1 JIRA_TOKEN=secret-j BITBUCKET_TOKEN=secret-b CLAUDECODE=1 AWS_SECRET_ACCESS_KEY=secret-c ANTHROPIC_API_KEY=secret-k
unset ASDLC_LEDGER   # the Jira helpers export it; the tool must set it itself
SD="$TEST_TMP/stub"
export STUB_DIR="$SD"
# The tool's scratch directories go here, so the test can see that none is left behind.
stubn() { find "$SD" -name 'argv.*' 2>/dev/null | wc -l | tr -d ' '; }
stub_reset() { rm -rf "$SD"; }

# ---- synthetic source repository: a merge PR, a squash PR, a merge PR with two escapes, a later commit ----
R="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$R"); cd "$R"
git init -q -b main .; nlines 3 base > base.txt; ci "init"
git checkout -q -b p1; mkdir src; nlines 10 x > src/x.txt; ci "add x"; edit src/x.txt 's/^x 3$/x 3 b/'; ci "tweak x"; P1HEAD="$(head_sha)"
git checkout -q main; days 1; merge_pr p1 "Merge pull request #11 from o/p1"; M1="$(head_sha)"
days 1; edit src/x.txt 's/^x 4$/x 4 fixed/'; ci "fix: x"; F1="$(head_sha)"
days 1; git checkout -q -b p2; nlines 10 y > src/y.txt; ci "add y"; git checkout -q main; days 1; squash_pr p2 "Add y (#12)"; S2="$(head_sha)"
days 1; edit src/y.txt 's/^y 5$/y 5 fixed/'; ci "fix: y"; F2="$(head_sha)"
days 1; git checkout -q -b p3; nlines 10 z > src/z.txt; ci "add z"; git checkout -q main; days 1; merge_pr p3 "Merge pull request #13 from o/p3"; M3="$(head_sha)"
days 1; edit src/z.txt 's/^z 2$/z 2 fixed/'; ci "fix: z a"; F3A="$(head_sha)"
days 1; edit src/z.txt 's/^z 7$/z 7 fixed/'; ci "fix: z b"; F3B="$(head_sha)"
days 1; echo later > later.txt; ci "later work"; LATER="$(head_sha)"
# a PR branched from an older main, with main moving on before the merge: the merge base is not the first parent
days 1; git checkout -q -b p4; nlines 10 w > src/w.txt; ci "add w"; P4HEAD="$(head_sha)"; git checkout -q main; days 1; echo adv > adv.txt; ci "main moves on"; ADV="$(head_sha)"
days 1; merge_pr p4 "Merge pull request #14 from o/p4"; M4="$(head_sha)"
days 1; edit src/w.txt 's/^w 3$/w 3 fixed/'; ci "fix: w"; F4="$(head_sha)"
cand() {  # <fix> <pr_merge> <pr> <file> <line>
  jq -n -c --arg f "$1" --arg m "$2" --argjson pr "$3" --arg file "$4" --argjson l "$5" \
    '{pr: $pr, pr_merge: $m, pr_time: 1, pr_files: 1, pr_lines: 10, key: null, fix: $f, fix_time: 2, fix_lines: 1, gap_days: 1,
      blames: [{file: $file, line: $l, head_file: $file, head_line: $l, sha10: "0123456789"}], score: 10, v: 1}'
}
CAND="$TEST_TMP/cand.jsonl"
{ cand "$F1" "$M1" 11 src/x.txt 4; cand "$F2" "$S2" 12 src/y.txt 5; cand "$F3A" "$M3" 13 src/z.txt 2; cand "$F3B" "$M3" 13 src/z.txt 7; } > "$CAND"
CAND4="$TEST_TMP/cand4.jsonl"; cand "$F4" "$M4" 14 src/w.txt 3 > "$CAND4"
SRC_STATE="$(git rev-parse HEAD)/$(git for-each-ref | tr '\n' ' ')/$(git status --porcelain)"
TMPD="$TEST_TMP/tmpd"; mkdir -p "$TMPD"; export TMPDIR="$TMPD"

# ---- synthetic plugins ----
PA="$TEST_TMP/plug-asdlc"; PO="$TEST_TMP/plug-ovo"
mkdir -p "$PA/.claude-plugin" "$PA/commands" "$PO/.claude-plugin" "$PO/commands"
printf '{"name":"asdlc","version":"0.0.1"}\n' > "$PA/.claude-plugin/plugin.json"; printf '{"name":"ovo","version":"0.0.2"}\n' > "$PO/.claude-plugin/plugin.json"
printf -- '---\ndescription: x\nallowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh:*), Bash(git worktree list --porcelain)\n---\nbody\n' > "$PA/commands/review-pr.md"
printf -- '---\ndescription: x\nallowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/impact.sh:*), Read\n---\nbody\n' > "$PO/commands/impact.md"
mkdir -p "$TEST_TMP/lnk"

CASES="$TEST_TMP/cases.txt"
cases() { printf '%s\n' "$@" > "$CASES"; }
k=0; RRENV=""
newout() { k=$((k + 1)); OUTD="$TEST_TMP/out$k"; }
# rr <extra args>: a real (stubbed) run against $CAND with $CASES
stub_env() { printf 'STUB_DIR=%q\nSTUB_MODE=%q\nSTUB_REPORT=%q\n' "$SD" "${1:-ok}" "${STUB_REPORT-}" > "$STUBBIN/stub.env"; }
rr() { stub_env "${MODE:-ok}"; run env $RRENV "$BASH" "$RR" --repo "$R" --candidates "${CANDF:-$CAND}" --cases "$CASES" --plugin-dir "${PLUG:-$PA}" --model stub-model --out "$OUTD" "$@"; }
res() { jq -c "$1" "$OUTD/results.jsonl"; }
short() { printf '%s' "${1:0:10}"; }
export ASDLC_REPLAY_LOCK_TRIES=3

t "usage and refusals (nothing runs)"
run "$BASH" "$RR" --help; assert_eq "$CODE" "0" "help"; assert_contains "$OUT" "--cases" "help lists --cases"; assert_contains "$OUT" "Arms:" "help lists the arms"
run "$BASH" "$RR"; assert_eq "$CODE" "2" "no arguments"
newout; cases "$F1 review-solo"
run "$BASH" "$RR" --repo "$R" --candidates "$CAND" --plugin-dir "$PA" --model m --out "$OUTD"; assert_eq "$CODE" "2" "a paid run needs --cases"; assert_contains "$ERR" "--cases is required" "says so"
run "$BASH" "$RR" --repo "$R" --candidates "$CAND" --cases "$CASES" --plugin-dir "$PA" --out "$OUTD"; assert_eq "$CODE" "2" "a paid run needs --model"
rr --cap 0; assert_eq "$CODE" "2" "a zero cap"
rr --cap abc; assert_eq "$CODE" "2" "a cap that is not a number"
rr --timeout 0; assert_eq "$CODE" "2" "a zero timeout"
rr --bogus; assert_eq "$CODE" "2" "an unknown option"
cases "$F1 review-bogus"; rr; assert_eq "$CODE" "2" "an unknown arm"
cases "$F1 impact"; rr; assert_eq "$CODE" "2" "plugin and arm mismatch: impact with the asdlc plugin"; assert_contains "$ERR" "does not match the plugin" "says so"
cases "$F1 review-solo"; PLUG="$PO" rr; assert_eq "$CODE" "2" "plugin and arm mismatch: review with the ovo plugin"
cases "deadbeefdeadbeef review-solo"; rr; assert_eq "$CODE" "2" "a case that is not a candidate"; assert_contains "$ERR" "no such escape" "says so"
cases "zzzzzzz review-solo"; rr; assert_eq "$CODE" "2" "a bad sha"
cases "# only a comment"; rr; assert_eq "$CODE" "2" "no case"
cases "$F1 $M1 $M1 review-solo"; rr; assert_eq "$CODE" "2" "too many fields"
cases "$F1 $S2 review-solo"; rr; assert_eq "$CODE" "2" "a pr_merge that does not carry that fix"
assert_eq "$(stubn)" "0" "claude was never run by a refusal"; [ ! -e "$OUTD" ] && ok || nok "a refusal created the out directory"
cases "$F1 review-solo"; ln -s "$TEST_TMP/lnk" "$TEST_TMP/outlink"; OUTD="$TEST_TMP/outlink"; rr; assert_eq "$CODE" "2" "an out directory that is a symlink"
OUTD="$R/runs"; rr; assert_eq "$CODE" "2" "an out directory inside a git work tree"; assert_contains "$ERR" "git work tree" "says so"; [ ! -e "$R/runs" ] && ok || nok "created runs inside the repository"
assert_eq "$(stubn)" "0" "still nothing ran"

t "a merge PR, solo: the run, the result line, the report copy"
newout; cases "# the owner's cases" "$F1 review-solo"
printf 'data on the caller\x27s stdin\n' > "$TEST_TMP/stdin-data"
rr < "$TEST_TMP/stdin-data"; assert_eq "$CODE" "0" "exit ($ERR)"; assert_eq "$(stubn)" "1" "claude ran once"
assert_eq "$(wc -l < "$OUTD/results.jsonl" | tr -d ' ')" "1" "one result line"
assert_eq "$(res '[.v, .fix, .pr_merge, .pr, .arm, .model, .cost_usd, .subtype, .is_error, .num_turns, .exit, .timed_out, .dirty, .verdict]')" "$(jq -n -c --arg f "$F1" --arg m "$M1" '[1, $f, $m, 11, "review-solo", "stub-model", 0.42, "success", false, 4, 0, false, false, "caught"]')" "the line's fields"
assert_eq "$(res '.models')" '["stub-helper","stub-model"]' "modelUsage keys"
assert_eq "$(res '.best | [.file, .line, .severity]')" '["src/x.txt",4,"MAJOR"]' "the best finding"
assert_eq "$(res '.best.fix')" "\"$F1\"" "best names the fix it matched"
assert_eq "$(res '.cases_sha256')" "\"$(shasum -a 256 "$CASES" | cut -d' ' -f1)\"" "the cases file's sha256"
assert_eq "$(res '.plugin_ref')" '"0.0.1"' "plugin_ref falls back to the plugin.json version"
assert_eq "$(res 'select(.status == "pending")' | wc -l | tr -d ' ')" "0" "no pending line is left"
RUND="$(ls -d "$OUTD"/11-"$(short "$F1")"-review-solo-* | head -n 1)"
assert_file "$RUND/report/plans/pr-review-rr-$(short "$F1").md"; assert_file "$RUND/report/plans/pr-review-rr-$(short "$F1")-lens1.md"; assert_file "$RUND/report/plans/rr-$(short "$F1")/lens-a.md"
assert_file "$RUND/settings.json"; assert_file "$RUND/score.jsonl"
assert_eq "$(ls -ld "$OUTD" | cut -c1-10)" "drwx------" "the out directory is 0700"; assert_eq "$(ls -l "$OUTD/results.jsonl" | cut -c1-10)" "-rw-------" "results.jsonl is 0600"
assert_eq "$(ls -l "$RUND/claude.json" | cut -c1-10)" "-rw-------" "the run files are 0600"
assert_contains "$OUT" "caught" "the summary line"

t "the command line, the settings and the environment the child gets"
A="$SD/argv.1"
assert_eq "$(sed -n 1p "$A")" "-p" "-p first"; assert_eq "$(sed -n 2p "$A")" "/asdlc:review-pr pr origin/main --solo --id rr-$(short "$F1")" "the prompt"
ARGS="$(cat "$A")"
for f in --plugin-dir --setting-sources --settings --strict-mcp-config --mcp-config --model --output-format --max-budget-usd --no-session-persistence; do assert_contains "$ARGS" "$f" "argv has $f"; done
assert_not_contains "$ARGS" "--add-dir" "no --add-dir"
assert_eq "$(awk '$0 == "--setting-sources" {getline; print "[" $0 "]"}' "$A")" "[]" "--setting-sources has the empty value (no settings source loads)"
assert_eq "$(awk '$0 == "--mcp-config" {getline; print}' "$A")" '{"mcpServers":{}}' "an empty MCP config"
assert_eq "$(awk '$0 == "--max-budget-usd" {getline; print}' "$A")" "5" "the default cap"
assert_eq "$(awk '$0 == "--output-format" {getline; print}' "$A")" "json" "json output"
assert_eq "$(awk '$0 == "--plugin-dir" {getline; print}' "$A")" "$PA" "the plugin dir"
assert_eq "$(cat "$SD/stdin.1")" "stdin bytes: 0" "stdin is /dev/null (the caller's stdin had data and the child read none)"
E="$SD/env.1"
assert_eq "$(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$E" | sed 's/=.*//' | grep -v -x -E 'PWD|SHLVL|_|OLDPWD|PATH|HOME|USER|LOGNAME|TMPDIR|LANG|TERM|SHELL|ENABLE_CLAUDEAI_MCP_SERVERS|ASDLC_LEDGER|GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_NOSYSTEM' || true)" "" "the child's environment holds only the allowlist (no secret, Claude Code, Jira, Bitbucket, cloud or git variable)"
assert_contains "$(cat "$E")" "PATH=" "PATH is passed"; assert_contains "$(cat "$E")" "HOME=" "HOME is passed (the CLI login lives there)"
assert_contains "$(cat "$E")" "ENABLE_CLAUDEAI_MCP_SERVERS=false" "claude.ai MCP off"; assert_contains "$(cat "$E")" "ASDLC_LEDGER=0" "the ledger off"
assert_contains "$(cat "$E")" "GIT_CONFIG_GLOBAL=/dev/null" "no user git config"; assert_contains "$(cat "$E")" "GIT_CONFIG_SYSTEM=/dev/null" "no system git config"; assert_contains "$(cat "$E")" "GIT_CONFIG_NOSYSTEM=1" "git ignores the system config"
assert_eq "$(res '[.tampered, .verdict]')" '[false,"caught"]' "a clean run is not tampered and is scored"
assert_eq "$(grep -c -E '^(LC_ALL=C|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_0|GIT_OPTIONAL_LOCKS)' "$E" | tr -d ' ')" "0" "the harness's git hardening is not inherited by the child"
CWD="$(cat "$SD/cwd.1")"
case "$CWD" in "$OUTD"*|"$R"*) nok "the clone is inside the data or source tree: $CWD" ;; *) ok ;; esac
[ ! -e "$CWD" ] && ok || nok "the clone was not removed"
S="$RUND/settings.json"
assert_eq "$(jq -r '.permissions.allow | index("Bash(git diff:*)") != null' "$S")" "true" "git diff is allowed"
assert_eq "$(jq -r --arg p "Bash($PA/scripts/review-report.sh:*)" '.permissions.allow | index($p) != null' "$S")" "true" "the command's own script is allowed, with the real plugin path"
assert_eq "$(jq -r '.permissions.allow | map(select(test("^Bash\\((git fetch|gh|curl|wget)|^Web"))) | length' "$S")" "0" "no fetch, gh or web in the allow list"
assert_eq "$(jq -r '.permissions.deny | (index("Bash(git fetch:*)") != null) and (index("WebFetch") != null) and (index("WebSearch") != null)' "$S")" "true" "fetch and web are denied"
assert_eq "$(jq -r --arg p "Read(/$R/**)" '.permissions.deny | index($p) != null' "$S")" "true" "the source repository is denied"
assert_eq "$(jq -r --arg p "Read(/$OUTD/**)" '.permissions.deny | index($p) != null' "$S")" "true" "the data directory is denied"
assert_eq "$(jq -r --arg p "Read(/$CAND)" '.permissions.deny | index($p) != null' "$S")" "true" "the candidates file is denied"
assert_eq "$(jq -r '.permissions.allow | map(select(startswith("Edit(//"))) | length' "$S")" "1" "Edit is allowed inside the clone only"
assert_contains "$(jq -r '.permissions.allow[]' "$S" | grep '^Edit(')" "$(basename "$CWD")" "that is the clone"
CLN="$CWD"
assert_eq "$(jq -c '[.permissions.allow[] | select(startswith("Read"))]' "$S")" "$(jq -n -c --arg c "$CLN" --arg p "$PA" '["Read(/\($c)/**)", "Read(/\($p)/**)"]')" "reads: the clone and the plugin directory only, no bare Read"
assert_eq "$(jq -r '.permissions.allow | map(select(. == "Read" or . == "Grep" or . == "Glob" or startswith("Bash(grep") or startswith("Bash(find") or startswith("Bash(ls"))) | length' "$S")" "0" "no bare Read, Grep, Glob, grep, find or ls"
assert_eq "$(jq -r --arg c "$CLN" '.permissions.deny | (index("Edit(/\($c)/.git/**)") != null) and (index("Write(/\($c)/.git/**)") != null)' "$S")" "true" "Edit and Write under the clone's .git are denied"
assert_eq "$(jq -r '.permissions.deny | (index("Bash(git -C:*)") != null) and (index("Bash(git -c:*)") != null) and (index("Bash(git --git-dir*)") != null) and (index("Bash(git diff *--no-index*)") != null) and (index("Bash(git blame *--contents*)") != null) and (index("Bash(git log *--output*)") != null)' "$S")" "true" "git -C, -c, --git-dir, --no-index, --output and --contents forms are denied"
assert_eq "$(jq -r '.permissions.deny | (index("Bash(git blame *--ignore-revs-file*)") != null) and (index("Bash(git diff *-O*)") != null) and (index("Bash(git log *--orderfile*)") != null)' "$S")" "true" "--ignore-revs-file, -O and --orderfile are denied after an allowed subcommand"
assert_eq "$(jq -r --arg p "Read(/${HOME%/}/.claude/**)" '.permissions.deny | index($p) != null' "$S")" "true" "the user's ~/.claude is denied"
assert_eq "$(jq -r --arg p "Bash(*$R*)" '.permissions.deny | index($p) != null' "$S")" "true" "a Bash rule denies the source path"
assert_eq "$(jq -r --arg p "Bash(*$OUTD*)" '.permissions.deny | index($p) != null' "$S")" "true" "a Bash rule denies the data directory"

t "the blind clone (kept for inspection)"
newout; cases "$F1 review-solo"; rr --keep-clone; assert_eq "$CODE" "0" "exit ($ERR)"
CL="$(printf '%s\n' "$OUT" | sed -n 's/^clone: //p')"; [ -d "$CL/.git" ] && ok || nok "no kept clone: $OUT $ERR"
case "$CL" in "$OUTD"*|"$R"*) nok "the clone is in the data or source tree" ;; *) ok ;; esac
cg() { git -C "$CL" "$@"; }
assert_eq "$(cg for-each-ref --format='%(refname)' | sort | tr '\n' ' ')" "refs/heads/pr refs/remotes/origin/HEAD refs/remotes/origin/main " "exactly three refs"
assert_eq "$(cg symbolic-ref refs/remotes/origin/HEAD)" "refs/remotes/origin/main" "origin/HEAD is the base"
assert_eq "$(cg rev-parse origin/main)" "$(git -C "$R" rev-parse "$M1^1")" "the base is the merge base (the first parent here)"
assert_eq "$(cg rev-parse pr)" "$P1HEAD" "pr is the second parent"
assert_eq "$(cg branch --show-current)" "pr" "pr is checked out"
assert_eq "$(cg config --get-regexp '^remote\.' || true)" "" "no remote"
assert_eq "$(cg rev-list --all --not pr | wc -l | tr -d ' ')" "0" "nothing outside the PR head"
for x in "$F1" "$M1" "$LATER" "$S2"; do if cg cat-file -e "$x^{commit}" 2>/dev/null; then nok "$x is in the clone"; else ok; fi; done
assert_eq "$(cg merge-base pr origin/main)" "$(cg rev-parse origin/main)" "ancestry is present: merge-base works"
{ [ ! -e "$CL/.git/FETCH_HEAD" ] && [ ! -e "$CL/.git/logs" ]; } && ok || nok "FETCH_HEAD or logs are left"
if grep -rlF "$R" "$CL/.git" >/dev/null 2>&1; then nok "the source path is under .git"; else ok; fi
assert_eq "$(cg ls-files | tr '\n' ' ')" "base.txt src/x.txt " "the PR head's files"
assert_eq "$(cd "$R" && git rev-parse HEAD)/$(git -C "$R" for-each-ref | tr '\n' ' ')/$(git -C "$R" status --porcelain)" "$SRC_STATE" "the source repository is unchanged"
rm -rf "$(dirname "$CL")"

t "a squash PR"
newout; cases "$F2 review-solo"; printf -- '- MINOR: src/y.txt:6 hmm\n' > "$TEST_TMP/rep-y.md"; export STUB_REPORT="$TEST_TMP/rep-y.md"; rr --keep-clone; assert_eq "$CODE" "0" "exit ($ERR)"
CL="$(printf '%s\n' "$OUT" | sed -n 's/^clone: //p')"
assert_eq "$(git -C "$CL" rev-parse pr)" "$S2" "the squash commit is the head"; assert_eq "$(git -C "$CL" rev-parse origin/main)" "$(git -C "$R" rev-parse "$S2^")" "the base is its parent"
if git -C "$CL" cat-file -e "$F2^{commit}" 2>/dev/null; then nok "fix in clone"; else ok; fi
assert_eq "$(res '[.pr, .verdict, .best.severity]')" '[12,"weak","MINOR"]' "a weak catch"
rm -rf "$(dirname "$CL")"; unset STUB_REPORT

t "a PR branched from an older main: the base is the merge base, not the first parent"
newout; cases "$F4 review-solo"; CANDF="$CAND4" rr --keep-clone; assert_eq "$CODE" "0" "exit ($ERR)"
CL="$(printf '%s\n' "$OUT" | sed -n 's/^clone: //p')"
[ "$LATER" != "$ADV" ] && [ "$(git -C "$R" rev-parse "$M4^1")" = "$ADV" ] && ok || nok "the fixture is not what the test needs"
assert_eq "$(git -C "$CL" rev-parse origin/main)" "$LATER" "the base is the merge base (where the PR branched), not the first parent"
assert_eq "$(git -C "$CL" rev-parse pr)" "$P4HEAD" "pr is the second parent"
if git -C "$CL" cat-file -e "$ADV^{commit}" 2>/dev/null; then nok "the later main commit is in the clone"; else ok; fi
assert_eq "$(git -C "$CL" diff --name-only origin/main...HEAD | tr '\n' ' ')" "src/w.txt " "the reviewed diff is the PR's own"
rm -rf "$(dirname "$CL")"

t "a PR with two escapes is scored against both"
newout; cases "$F3A review-solo"; printf -- '- BLOCKER: src/z.txt:8 wrong\n' > "$TEST_TMP/rep-z.md"; export STUB_REPORT="$TEST_TMP/rep-z.md"
rr; assert_eq "$CODE" "0" "exit ($ERR)"
RUND="$(ls -d "$OUTD"/13-*-review-solo-* | head -n 1)"
assert_eq "$(wc -l < "$RUND/score.jsonl" | tr -d ' ')" "2" "both escapes of the PR are scored"
assert_eq "$(jq -s -c 'map(.fix) | sort' "$RUND/score.jsonl")" "$(jq -n -c --arg a "$F3A" --arg b "$F3B" '[$a, $b] | sort')" "the two fixes"
assert_eq "$(res '[.fix, .verdict, .best.line]')" "$(jq -n -c --arg f "$F3A" '[$f, "caught", 8]')" "the best verdict over the escapes (line 8 is within 10 lines of both)"
printf -- '- BLOCKER: src/z.txt:40 far\n' > "$TEST_TMP/rep-z2.md"; export STUB_REPORT="$TEST_TMP/rep-z2.md"; newout; rr; assert_eq "$(res '.verdict')" '"file-only"' "a citation far from both: same file, outside the window"
assert_eq "$(res '[.verdict, .best.line, .best.fix == null, .score_v, (keys_unsorted | last)]')" '["file-only",40,false,2,"run"]' "file-only keeps best (with its line), score_v 2 before run"
unset STUB_REPORT

t "only the listed cases run; several cases; arms"
newout; stub_reset; cases "$F1 review-solo" "$F2 $S2 review-council"; rr; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(stubn)" "2" "two cases, two runs (the PR 13 candidates were not listed)"; assert_eq "$(wc -l < "$OUTD/results.jsonl" | tr -d ' ')" "2" "two lines"
assert_eq "$(sed -n 2p "$SD/argv.2")" "/asdlc:review-pr pr origin/main --council --id rr-$(short "$F2")" "the council prompt"
newout; cases "$F1 review-auto"; stub_reset; rr --base-name trunk; assert_eq "$(sed -n 2p "$SD/argv.1")" "/asdlc:review-pr pr origin/trunk --id rr-$(short "$F1")" "auto: no mode flag; the base name is used"
newout; cases "$F1 review-solo"; stub_reset; rr --model other-model --cap 3 --total-cap 60; assert_eq "$(awk '$0 == "--model" {getline; print}' "$SD/argv.1")" "other-model" "--model"; assert_eq "$(awk '$0 == "--max-budget-usd" {getline; print}' "$SD/argv.1")" "3" "--cap"

t "the impact arm"
newout; cases "$F1 impact"; stub_reset; printf '| File | Status | Note |\n| --- | --- | --- |\n| src/x.txt:4 | needs change | x |\n' > "$TEST_TMP/rep-i.md"; export STUB_REPORT="$TEST_TMP/rep-i.md"
PLUG="$PO" rr --also "$TEST_TMP/lnk"; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(sed -n 2p "$SD/argv.1")" "/ovo:impact --base origin/main --also $(cd "$TEST_TMP/lnk" && pwd -P)" "the impact prompt with --also"
assert_eq "$(res '[.arm, .verdict, .dirty, .plugin_ref]')" '["impact","caught",false,"0.0.2"]' "the impact result; .ovo is an expected output"
RUND="$(ls -d "$OUTD"/11-*-impact-* | head -n 1)"; assert_file "$RUND/report/.ovo/impact/20260101-x1/impact.md"
if jq -r '.permissions.allow[]' "$RUND/settings.json" | grep -F "$PO/scripts/impact.sh" >/dev/null; then ok; else nok "the impact script is allowed"; fi
PLUG="$PO" rr --also "$R"; assert_eq "$CODE" "2" "--also pointing at the source repository is refused"
PLUG="$PO" rr --also relative/dir; assert_eq "$CODE" "2" "--also must be absolute"
unset STUB_REPORT

t "no JSON, no cost, no report, dirty, timeout"
newout; cases "$F1 review-solo"; MODE=nojson rr; assert_eq "$CODE" "0" "exit"
assert_eq "$(res '[.cost_usd, .subtype, .is_error, .num_turns, .models, .verdict]')" '[5,null,null,null,[],"caught"]' "no JSON: the cost is the cap"
newout; MODE=nocost rr --cap 2; assert_eq "$(res '[.cost_usd, .models]')" '[2,["stub-model"]]' "JSON without a cost: the cap"
newout; MODE=noreport rr; assert_eq "$CODE" "0" "exit"; assert_eq "$(res '[.verdict, .best, .cost_usd]')" '["no-report",null,0.42]' "no report: verdict no-report, the cost claude reported"
newout; cases "$F1 impact"; PLUG="$PO" MODE=noreport rr; assert_eq "$(res '.verdict')" '"no-report"' "impact with no report"
newout; cases "$F1 review-solo"; MODE=dirty rr; assert_eq "$(res '.dirty')" "true" "a stray file makes the run dirty"
RUND="$(ls -d "$OUTD"/11-* | head -n 1)"; assert_eq "$(LC_ALL=C sort "$RUND/dirty.txt")" "$(printf '%s\n' '!! hidden.log' '?? .gitignore' '?? hidden2.log' '?? plans/other.md' "?? plans/pr-review-rr-$(short "$F1").bak" '?? stray.txt')" "dirty lists a stray file, a .bak and another .md under plans/, a gitignored file and one the run excluded in .git/info (the report, lens files and plans/<id>/ are allowed)"
newout; SECONDS=0; MODE=hang rr --timeout 1; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(res '[.timed_out, .verdict, .cost_usd]')" '[true,"no-report",5]' "a timeout: timed_out, no report, the cost is the cap"
if [ "$SECONDS" -lt 20 ]; then ok; else nok "the timeout took $SECONDS s"; fi
assert_eq "$(res '.exit')" "143" "exit status of the killed run"

t "the budget: refusal with spent and pending lines, the lock"
newout; cases "$F1 review-solo"; mkdir -p "$OUTD"; stub_reset
printf '%s\n' '{"v":1,"plugin_ref":"0.0.1","cost_usd":44,"run":"old"}' '{"v":1,"plugin_ref":"other","cost_usd":99,"run":"o2"}' > "$OUTD/results.jsonl"
rr; assert_eq "$CODE" "0" "44 + 5 <= 50 runs (another plugin_ref does not count)"
newout; mkdir -p "$OUTD"; stub_reset; printf '%s\n' '{"v":1,"plugin_ref":"0.0.1","cost_usd":45,"run":"old"}' > "$OUTD/results.jsonl"
rr; assert_eq "$CODE" "0" "the boundary: 45 + 5 == 50 runs"
newout; mkdir -p "$OUTD"; stub_reset; printf '%s\n' '{"v":1,"plugin_ref":"0.0.1","cost_usd":45.01,"run":"old"}' > "$OUTD/results.jsonl"
rr; assert_eq "$CODE" "3" "just over the boundary: 45.01 + 5 > 50 refuses"
newout; mkdir -p "$OUTD"; stub_reset
printf '%s\n' '{"v":1,"plugin_ref":"0.0.1","cost_usd":40,"run":"old"}' '{"v":1,"status":"pending","plugin_ref":"0.0.1","cost_usd":6,"run":"p"}' > "$OUTD/results.jsonl"
rr; assert_eq "$CODE" "3" "pending lines count: 40 + 6 + 5 > 50"; assert_contains "$ERR" "spent 40 + pending 6 of 50" "says what is spent"; assert_contains "$ERR" "left 4" "and what is left"
assert_eq "$(stubn)" "0" "claude did not run"; assert_eq "$(wc -l < "$OUTD/results.jsonl" | tr -d ' ')" "2" "results unchanged"; [ ! -e "$OUTD/.budget.lock" ] && ok || nok "the lock was left behind"
rr --total-cap 60; assert_eq "$CODE" "0" "a higher --total-cap lets it run"
newout; mkdir -p "$OUTD/.budget.lock"; echo "$$" > "$OUTD/.budget.lock/pid"; stub_reset
rr; assert_eq "$CODE" "2" "a lock held by a live process refuses"; assert_contains "$ERR" "lock is held" "says so"; assert_eq "$(stubn)" "0" "nothing ran"
echo "$(dead_pid)" > "$OUTD/.budget.lock/pid"; rr; assert_eq "$CODE" "0" "a stale lock is cleared ($ERR)"; [ ! -e "$OUTD/.budget.lock" ] && ok || nok "lock left"
newout; stub_reset; rr --total-cap 4; assert_eq "$CODE" "3" "a cap above the total refuses"; [ ! -s "$OUTD/results.jsonl" ] && ok || nok "a refused run left a line"

t "dry run: spends and creates nothing"
newout; stub_reset; cases "$F1 review-solo" "$F3A review-council"
rr --dry-run; assert_eq "$CODE" "0" "exit ($ERR)"; assert_eq "$(stubn)" "0" "claude not run"; [ ! -e "$OUTD" ] && ok || nok "dry run created the out directory"
assert_contains "$OUT" "dry run" "says so"; assert_contains "$OUT" "command: (cd <clone> && env" "the command line"; assert_contains "$OUT" "--setting-sources ''" "the empty --setting-sources shows"
assert_contains "$OUT" "settings: {" "the settings JSON"; assert_contains "$OUT" "budget 0.0.1: spent 0 + pending 0 of 50" "the budget"; assert_contains "$OUT" "arm review-council" "both cases"
assert_contains "$OUT" "escapes 2" "the PR with two escapes"; assert_not_contains "$OUT" "secret" "no secret in the output"
run "$BASH" "$RR" --repo "$R" --candidates "$CAND" --plugin-dir "$PA" --dry-run --out "$OUTD"; assert_eq "$CODE" "0" "a dry run needs no cases file and no model"; assert_contains "$OUT" "pr_merge $M1" "it resolves every candidate"

t "blind-clone checks stop with nothing spent"
newout; stub_reset
BADC="$TEST_TMP/bad.jsonl"; cand "$P1HEAD" "$M1" 11 src/x.txt 4 > "$BADC"
cases "$P1HEAD review-solo"; run "$BASH" "$RR" --repo "$R" --candidates "$BADC" --cases "$CASES" --plugin-dir "$PA" --model m --out "$OUTD"
assert_eq "$CODE" "1" "a fix that is in the PR's own history stops the run"; assert_contains "$ERR" "is in the clone" "says so"; assert_eq "$(stubn)" "0" "nothing ran"
[ ! -s "$OUTD/results.jsonl" ] && ok || nok "a line was written"

t "no program named by the source repository's config runs"
MARK="$TEST_TMP/marks"; mkdir -p "$MARK"; printf '#!/bin/sh\n: > "%s/$1"\nexit 0\n' "$MARK" > "$TEST_TMP/hook.sh"; chmod +x "$TEST_TMP/hook.sh"
git -C "$R" config core.fsmonitor "$TEST_TMP/hook.sh fsmon"; git -C "$R" config diff.external "$TEST_TMP/hook.sh extdiff"; git -C "$R" config core.hooksPath "$TEST_TMP/hooks-none"
git -C "$R" config core.sshCommand "$TEST_TMP/hook.sh ssh"; git -C "$R" config diff.evil.textconv "$TEST_TMP/hook.sh textconv"; git -C "$R" config log.showSignature true; git -C "$R" config gpg.program "$TEST_TMP/hook.sh gpg"
mkdir -p "$TEST_TMP/hooks-none"; printf '#!/bin/sh\n: > "%s/hook-ran"\n' "$MARK" > "$TEST_TMP/hooks-none/post-checkout"; chmod +x "$TEST_TMP/hooks-none/post-checkout"
newout; cases "$F1 review-solo" "$F2 review-solo"; rr --dry-run; assert_eq "$CODE" "0" "dry run exit"; rr; assert_eq "$CODE" "0" "run exit ($ERR)"
assert_eq "$(ls "$MARK" | tr '\n' ' ')" "" "no planted program ran (fsmonitor, external diff, ssh, textconv, gpg, hooks)"

t "a program the run plants in the clone's config does not run when the harness reads the clone"
newout; cases "$F1 review-solo"; stub_reset; MODE=config rr; assert_eq "$CODE" "0" "exit ($ERR)"; [ ! -e "$SD/planted-ran" ] && ok || nok "the planted fsmonitor ran"
assert_eq "$(res '[.tampered, .verdict, .best]')" '[true,"tainted",null]' "a changed .git/config taints the run"

t "case resolution refusals: a fix in two PRs, two fixes that share a prefix"
AMB="$TEST_TMP/amb.jsonl"; { cand "$F1" "$M1" 11 src/x.txt 4; cand "$F1" "$S2" 12 src/y.txt 5; } > "$AMB"
newout; stub_reset; cases "$F1 review-solo"; CANDF="$AMB" rr; assert_eq "$CODE" "2" "a fix in two PRs needs the pr_merge"; assert_contains "$ERR" "more than one PR" "says so"; assert_eq "$(stubn)" "0" "nothing ran"
cases "$F1 $M1 review-solo"; CANDF="$AMB" rr; assert_eq "$CODE" "0" "the pr_merge picks one ($ERR)"
PFX="$TEST_TMP/pfx.jsonl"; { cand "abcdef1000000000000000000000000000000001" "$M1" 11 src/x.txt 4; cand "abcdef1ffffffffffffffffffffffffffffffffe" "$M1" 11 src/x.txt 4; } > "$PFX"
newout; stub_reset; cases "abcdef1 review-solo"; CANDF="$PFX" rr; assert_eq "$CODE" "2" "a prefix of two fixes"; assert_contains "$ERR" "more than one fix" "says so"; assert_eq "$(stubn)" "0" "nothing ran"

t "each blind-clone check fires (a test-only seam spoils the clone), with nothing spent"
tamp() {  # <seam name> <message>
  newout; stub_reset; cases "$F1 review-solo"; RRENV="ASDLC_REPLAY_TEST_TAMPER=$1" rr
  assert_eq "$CODE" "1" "$1: the run stops"; assert_contains "$ERR" "$2" "$1: names the check"; assert_eq "$(stubn)" "0" "$1: claude did not run"
  [ ! -s "$OUTD/results.jsonl" ] && ok || nok "$1: a line was written"
}
tamp alternates "has an alternates file"; tamp fix "blind clone check: the fix"; tamp merge "the merge commit is in the clone"; tamp unrelated-base "no merge base"
tamp extra-commit "outside the PR head"; tamp extra-ref "unexpected refs"; tamp remote "has a remote"; tamp source-path "source path is written"

t "what the run plants under .git is removed before the harness runs git on the clone"
newout; cases "$F1 review-solo"; stub_reset; MODE=plant rr --keep-clone; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(res '[.tampered, .verdict, .best]')" '[true,"tainted",null]' "planted hooks, alternates, info and config taint the run (reset, not scored)"
CL="$(printf '%s\n' "$OUT" | sed -n 's/^clone: //p')"
[ ! -e "$SD/hook-ran" ] && [ ! -e "$SD/textconv-ran" ] && ok || nok "a planted program ran"
for p in hooks info config.worktree objects/info/alternates; do if [ -e "$CL/.git/$p" ]; then nok "$p is left under .git"; else ok; fi; done
assert_eq "$(cat "$CL/.git/config")" "$(printf '[core]\n\trepositoryformatversion = 0\n\tfilemode = true\n\tbare = false')" "the config is reset to the clean one"
rm -rf "$(dirname "$CL")"

t "a PR with two escapes, one caught and one missed: best names the fix it matched"
CANDZ="$TEST_TMP/candz.jsonl"; { cand "$F3A" "$M3" 13 src/z.txt 2; cand "$F3B" "$M3" 13 src/z.txt 30; } > "$CANDZ"
newout; cases "$F3A review-solo"; printf -- '- BLOCKER: src/z.txt:30 wrong\n' > "$TEST_TMP/rep-z3.md"; export STUB_REPORT="$TEST_TMP/rep-z3.md"; CANDF="$CANDZ" rr; assert_eq "$CODE" "0" "exit ($ERR)"
RUND="$(ls -d "$OUTD"/13-* | head -n 1)"; assert_eq "$(jq -s -c 'map(.verdict) | sort' "$RUND/score.jsonl")" '["caught","file-only"]' "one escape caught, the other (same file, far) file-only"
assert_eq "$(res '[.verdict, .best.fix, .best.line]')" "$(jq -n -c --arg f "$F3B" '["caught", $f, 30]')" "best.fix is the escape that was caught"
unset STUB_REPORT

t "a PR with two escapes, one weak and one file-only: the run verdict ranks weak over file-only"
newout; cases "$F3A review-solo"; printf -- '- MINOR: src/z.txt:3 hmm\n' > "$TEST_TMP/rep-z4.md"; export STUB_REPORT="$TEST_TMP/rep-z4.md"; CANDF="$CANDZ" rr; assert_eq "$CODE" "0" "exit ($ERR)"
RUND="$(ls -d "$OUTD"/13-* | head -n 1)"; assert_eq "$(jq -s -c 'map(.verdict) | sort' "$RUND/score.jsonl")" '["file-only","weak"]' "one escape weak, the other file-only"
assert_eq "$(res '.verdict')" '"weak"' "weak outranks file-only (the ranks are in replay-score.sh)"
unset STUB_REPORT

t "a link at plans does not feed the scorer; a run that fails systematically stops the rest"
newout; cases "$F1 review-solo"; MODE=symlinkplans rr; assert_eq "$CODE" "0" "exit ($ERR)"; assert_eq "$(res '.verdict')" '"no-report"' "a report behind a plans link is not scored"
newout; stub_reset; cases "$F1 review-solo" "$F2 $S2 review-solo"; MODE=crash rr; assert_eq "$CODE" "1" "no JSON and a non-zero exit stops the loop"; assert_contains "$ERR" "remaining cases are not run" "says so"
assert_eq "$(stubn)" "1" "the second case did not run"; assert_eq "$(res '[.cost_usd, .exit, .verdict]')" '[5,3,"no-report"]' "costed once, at the cap"
newout; stub_reset; MODE=iserr rr; assert_eq "$CODE" "1" "an error before any turn stops the loop"; assert_eq "$(stubn)" "1" "the second case did not run"
newout; stub_reset; MODE=nojson rr; assert_eq "$CODE" "0" "no JSON with exit 0 does not stop the loop"; assert_eq "$(stubn)" "2" "both cases ran"

t "the timeout and the cleanup stop the whole process group"
dead() { local st; st="$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')"; case "$st" in ''|Z*) return 0 ;; *) return 1 ;; esac; }
newout; stub_reset; cases "$F1 review-solo"; MODE=hangkid rr --timeout 1; assert_eq "$CODE" "0" "exit ($ERR)"; dead "$(cat "$SD/kid.pid")" && ok || nok "the child of the run survived the timeout"
newout; stub_reset; SECONDS=0; MODE=hangterm rr --timeout 1; assert_eq "$CODE" "0" "exit ($ERR)"; assert_eq "$(res '[.timed_out, .exit]')" '[true,137]' "a run that ignores TERM is killed"
dead "$(cat "$SD/kid.pid")" && ok || nok "the child of the run survived the kill"; if [ "$SECONDS" -lt 25 ]; then ok; else nok "took $SECONDS s"; fi
newout; stub_reset; cases "$F1 review-solo"
stub_env hangkid
"$BASH" "$RR" --repo "$R" --candidates "$CAND" --cases "$CASES" --plugin-dir "$PA" --model stub-model --out "$OUTD" --timeout 100 >/dev/null 2>&1 < /dev/null &
RRPID=$!; w=0; while [ ! -s "$SD/kid.pid" ] && [ "$w" -lt 100 ]; do sleep 0.1; w=$((w + 1)); done   # bounded wait for the stub to start
kill -TERM "$RRPID"; wait "$RRPID" && RC=0 || RC=$?
assert_eq "$RC" "143" "TERM to the tool: exit 143"; dead "$(cat "$SD/kid.pid")" && ok || nok "the run's child survived the tool's cleanup"

t "a case already in results.jsonl for this plugin version is refused unless --rerun"
newout; stub_reset; cases "$F1 review-solo"; rr; assert_eq "$CODE" "0" "first run ($ERR)"
rr; assert_eq "$CODE" "2" "the same case again"; assert_contains "$ERR" "already in" "says so"; assert_eq "$(stubn)" "1" "it did not run"
rr --rerun; assert_eq "$CODE" "0" "--rerun runs it"; assert_eq "$(wc -l < "$OUTD/results.jsonl" | tr -d ' ')" "2" "two result lines"

t "a candidate with no PR number: pr is null and the run name says nopr"
NOPR="$TEST_TMP/nopr.jsonl"; cand "$F1" "$M1" null src/x.txt 4 > "$NOPR"; newout; cases "$F1 review-solo"; CANDF="$NOPR" rr; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(res '.pr')" "null" "pr is null"; ls -d "$OUTD"/nopr-"$(short "$F1")"-* >/dev/null 2>&1 && ok || nok "no nopr run directory"

t "a plugin directory inside the source repository or the out directory is refused"
git init -q "$TEST_TMP/r2"; cp -R "$PA" "$TEST_TMP/r2/plug"
run "$BASH" "$RR" --repo "$TEST_TMP/r2" --candidates "$CAND" --plugin-dir "$TEST_TMP/r2/plug" --dry-run --out "$TEST_TMP/o2"; assert_eq "$CODE" "2" "inside the source repository"; assert_contains "$ERR" "must not be inside" "says so"
newout; mkdir -p "$OUTD"; cp -R "$PA" "$OUTD/plug"; cases "$F1 review-solo"; PLUG="$OUTD/plug" rr; assert_eq "$CODE" "2" "inside the out directory"

t "allowed-tools: the real command files parse; a path with & and a backslash is kept; unusable front matter stops before any spend"
settings_of() { printf '%s\n' "$OUT" | sed -n 's/^settings: //p' | sed -n 1p; }
RA="$(cd "$ROOT/plugins/asdlc" && pwd -P)"; RO="$(cd "$ROOT/plugins/ovo" && pwd -P)"
newout; cases "$F1 review-solo"; PLUG="$RA" rr --dry-run; assert_eq "$CODE" "0" "asdlc dry run ($ERR)"
assert_eq "$(settings_of | jq -c '.permissions.allow[-7:]')" "$(jq -n -c --arg r "$RA" '["Bash(\($r)/jira/scripts/review-mode.sh:*)", "Bash(git worktree list --porcelain)", "Bash(\($r)/scripts/review-traps.sh:*)", "Bash(\($r)/scripts/review-brief.sh:*)", "Bash(\($r)/scripts/review-report.sh:*)", "Bash(\($r)/jira/scripts/jira-conf.sh:*)", "Bash(\($r)/scripts/review-tests.sh:*)"]')" "review-pr.md: its seven allowed-tools entries (a front-matter change fails here: update this list on purpose)"
cases "$F1 impact"; PLUG="$RO" rr --dry-run; assert_eq "$CODE" "0" "ovo dry run ($ERR)"
assert_eq "$(settings_of | jq -c '.permissions.allow[-3:]')" "$(jq -n -c --arg r "$RO" '["Bash(\($r)/scripts/ovo-dir.sh:*)", "Bash(\($r)/scripts/base.sh:*)", "Bash(\($r)/scripts/impact.sh:*)"]')" "impact.md: its three Bash entries"
assert_eq "$(settings_of | jq -c '.permissions.allow | index("Read")')" "null" "impact.md's bare Read is not passed on"
cases "$F1 impact"; PLUG="$RO" rr --dry-run --also "$TEST_TMP/lnk"; assert_contains "$(settings_of | jq -r '.permissions.allow[]')" "Read(/$(cd "$TEST_TMP/lnk" && pwd -P)/**)" "--also is readable for the impact arm"
AMP="$TEST_TMP/a&b\\c dir/plug"; mkdir -p "$(dirname "$AMP")"; cp -R "$PA" "$AMP"; cases "$F1 review-solo"; PLUG="$AMP" rr --dry-run; assert_eq "$CODE" "0" "dry run with & and a backslash in the plugin path ($ERR)"
assert_eq "$(settings_of | jq -r --arg p "Bash($AMP/scripts/review-report.sh:*)" '.permissions.allow | index($p) != null')" "true" "the script rule holds the real path"
bad_plugin() {  # <name> <command file text>: a copy of the asdlc plugin whose review-pr.md has that front matter
  local d="$TEST_TMP/bad-$1"; mkdir -p "$d"; cp -R "$PA/.claude-plugin" "$PA/commands" "$d/"; printf -- "$2" > "$d/commands/review-pr.md"
  newout; stub_reset; cases "$F1 review-solo"; PLUG="$d" rr; assert_eq "$CODE" "2" "$1: refused"; assert_eq "$(stubn)" "0" "$1: claude did not run"; [ ! -e "$OUTD/results.jsonl" ] && ok || nok "$1: a result was written"
}
bad_plugin none '---\ndescription: x\n---\nbody\n'; assert_contains "$ERR" "no allowed-tools entry" "no allowed-tools line: says so"
bad_plugin yamllist '---\nallowed-tools:\n  - Bash(x)\n---\nbody\n'; assert_contains "$ERR" "no allowed-tools entry" "a YAML list: says so"
bad_plugin comma '---\nallowed-tools: Bash(a, b), Read\n---\nbody\n'; assert_contains "$ERR" "unbalanced parentheses" "a comma inside a rule: says so"

t "nothing is left in the temporary directory"
assert_eq "$(ls -A "$TMPD" | tr '\n' ' ')" "" "every scratch directory is removed"

finish
