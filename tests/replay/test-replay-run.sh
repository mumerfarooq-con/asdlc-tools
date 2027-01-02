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
rr() { stub_env "${MODE:-ok}"; run env $RRENV "$BASH" "$RR" --repo "${REPOD:-$R}" --candidates "${CANDF:-$CAND}" --cases "$CASES" --plugin-dir "${PLUG:-$PA}" --model stub-model --out "$OUTD" "$@"; }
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

# ==== the +tests arms (H1-H9): a wrapper around the stub plays the review's tests side; the real claude is never run ====
# A second synthetic repository whose PR head has a settings file that reads the test env file, and a tracked .asdlc/jira.conf.
R3="$(cd "$(mktemp -d "$_PRIV/sb.XXXXXX")" && pwd -P)"; SANDBOXES+=("$R3"); cd "$R3"
git init -q -b main .; nlines 3 base > base.txt; ci "init"
git checkout -q -b p5; mkdir -p src .asdlc; nlines 10 a > src/a.txt; printf '# the settings read .asdlc/test.env\n' > conftest.py; printf 'TARGET_BRANCH=main\nJIRA_PROJECT_KEY=DEMO\n' > .asdlc/jira.conf; ci "add a"
git checkout -q main; days 1; merge_pr p5 "Merge pull request #15 from o/p5"; M5="$(head_sha)"
days 1; edit src/a.txt 's/^a 2$/a 2 fixed/'; ci "fix: a"; F5="$(head_sha)"
CAND5="$TEST_TMP/cand5.jsonl"; cand "$F5" "$M5" 15 src/a.txt 2 > "$CAND5"
cd "$R"

WRAPBIN="$TEST_TMP/wrapbin"; mkdir -p "$WRAPBIN"
cat > "$WRAPBIN/claude" <<'WRAP'
#!/usr/bin/env bash
# the review's tests side, played: notes what the clone looked like when claude started, then writes what review-tests.sh would, then the stub
d="$(cd "$(dirname "$0")" && pwd)"; . "$d/wrap.env"
mkdir -p "$STUB_DIR"
n=$(($(find "$STUB_DIR" -name 'argv.*' 2>/dev/null | wc -l) + 1))
cp .git/info/exclude "$STUB_DIR/exclude.$n" 2>/dev/null; ls -A > "$STUB_DIR/ls.$n"; ls .venv/bin > "$STUB_DIR/venvls.$n" 2>/dev/null
[ ! -L .venv ] || echo link > "$STUB_DIR/venvlink.$n"
if [ -f .asdlc/test.env ]; then cp .asdlc/test.env "$STUB_DIR/rootenv.$n"; fi
if git check-ignore -q .asdlc/test.env 2>/dev/null; then echo ignored > "$STUB_DIR/rootign.$n"; fi
[ -z "${ASDLC_JIRA_CONF-}" ] || cat "$ASDLC_JIRA_CONF" > "$STUB_DIR/conf.$n"
id="$(printf '%s' "$2" | sed -n 's/.*--id \(rr-[0-9a-f]*\).*/\1/p')"
if [ -n "${W_FACTS-}" ]; then mkdir -p "plans/$id"; cp "$W_FACTS" "plans/$id/review-tests.facts.md"; fi
if [ -n "${W_PORT-}" ]; then mkdir -p "plans/$id"; printf 'version: 1\nid: %s\nport: %s\n' "$id" "$W_PORT" > "plans/$id/review-tests.state"; fi
if [ -n "${W_REAL-}" ]; then git worktree add -q --detach ".worktrees/review-$id" HEAD; git worktree add -q --detach ".worktrees/review-$id-base" HEAD; fi
if [ -n "${W_TREES-}" ]; then mkdir -p ".worktrees/review-$id/src" ".worktrees/review-$id-base"; echo x > ".worktrees/review-$id/src/f"; echo y >> .venv/bin/extra; fi
exec "$REAL" "$@"
WRAP
chmod +x "$WRAPBIN/claude"
wrap_env() { printf 'REAL=%q\nSTUB_DIR=%q\nW_FACTS=%q\nW_PORT=%q\nW_TREES=%q\nW_REAL=%q\n' "$STUBBIN/claude" "$SD" "${W_FACTS-}" "${W_PORT-}" "${W_TREES-}" "${W_REAL-}" > "$WRAPBIN/wrap.env"; }
TENV="$TEST_TMP/te.env"; printf '# the owner'"'"'s test settings\nDATABASE_URL=postgres://demo:s3cret@localhost/demo{suffix} CACHE_DIR=/var/tmp/c_{key} PLAIN_TOKEN=hunter2\n' > "$TENV"
DEPSRC="$TEST_TMP/depsrc/venv-src"; mkdir -p "$DEPSRC/bin"; printf '#!/bin/sh\n' > "$DEPSRC/bin/pytest"; chmod +x "$DEPSRC/bin/pytest"; ln -s pytest "$DEPSRC/bin/py"
ID1="rr-$(short "$F1")"; ID5="rr-$(short "$F5")"
wr() { local oldp="$PATH"; wrap_env; PATH="$WRAPBIN:$PATH"; PLUG="$RA" rr "$@"; PATH="$oldp"; }   # a run through the wrapper, with the real asdlc plugin (its scripts are sourced)
tlines() { printf '%s\n' "$OUT" | sed -n 's/^settings: //p' | sed -n "${1:-1}p"; }

t "H1 arm parsing: +tests only on a review arm of the asdlc plugin; flags only with a +tests case"
newout; stub_reset; cases "$F1 impact+tests"; PLUG="$RO" rr --dry-run --test-env "$TENV"; assert_eq "$CODE" "2" "impact+tests is refused"
cases "$F1 review-solo+tests+tests"; PLUG="$RA" rr --dry-run --test-env "$TENV"; assert_eq "$CODE" "2" "a doubled suffix is refused"
cases "$F1 review-solo+tests"; PLUG="$RO" rr --dry-run --test-env "$TENV"; assert_eq "$CODE" "2" "+tests with the ovo plugin is refused"
cases "$F1 review-solo"; PLUG="$RA" rr --dry-run --test-env "$TENV"; assert_eq "$CODE" "2" "--test-env without a +tests case is refused"; assert_contains "$ERR" "cases file has none" "says so"
cases "$F1 review-solo+tests"; PLUG="$RA" rr --dry-run; assert_eq "$CODE" "2" "+tests needs --test-env (refused without it)"; assert_contains "$ERR" "needs --test-env" "says so"
assert_eq "$(stubn)" "0" "claude never ran"

t "H1/H4/H6 dry run: the flags carry the case's head sha, env values are hidden, names and settings are shown"
for arm in review-solo review-council review-auto; do
  newout; cases "$F1 $arm+tests"; PLUG="$RA" rr --dry-run --test-env "$TENV" --dep ".venv=$DEPSRC" --path .venv/bin --allow "Bash(python -m pytest:*)" --allow "Bash(pytest <clone>/.worktrees/review-<id>/tests:*)"; assert_eq "$CODE" "0" "$arm+tests dry run ($ERR)"
  assert_contains "$OUT" "--tests\\ --tests-consent\\ $P1HEAD" "$arm: --tests --tests-consent <the case's head sha> (the dry run prints it shell-quoted)"
done
assert_contains "$OUT" 'ASDLC_JIRA_CONF=\<work\>/jira-0.conf' "the config path is on the env -i line"
assert_contains "$OUT" 'PATH=\<clone\>/.venv/bin:' "--path comes first on PATH"
assert_contains "$OUT" "tests: review key review-$ID1, database suffix _review_rr_$(short "$F1")" "the computed suffix"
assert_contains "$OUT" "DATABASE_URL = demo_review_rr_$(short "$F1")" "the database name to drop (only the name, no user, password or host)"
assert_not_contains "$OUT" "s3cret" "the password of the env file is not printed"; assert_not_contains "$OUT" "hunter2" "a value with no {suffix} is not printed"; assert_not_contains "$OUT" "localhost" "the host is not printed"
assert_contains "$OUT" "names DATABASE_URL, CACHE_DIR, PLAIN_TOKEN" "the names are shown"
S1="$(tlines 1)"
assert_eq "$(jq -r --arg p "Bash(git -C '<clone>/.worktrees/review-$ID1' diff:*)" '.permissions.allow | index($p) != null' <<<"$S1")" "true" "git -C <head tree> diff is allowed"
for sub in diff rev-parse; do for tr in "review-$ID1" "review-$ID1-base"; do
  assert_eq "$(jq -r --arg p "Bash(git -C '<clone>/.worktrees/$tr' $sub:*)" '.permissions.allow | index($p) != null' <<<"$S1")" "true" "git -C $tr $sub is allowed"; done; done
assert_eq "$(jq -r '.permissions.allow | map(select(startswith("Bash(git -C"))) | length' <<<"$S1")" "4" "exactly four git -C rules"
assert_eq "$(jq -r '.permissions.deny | index("Bash(git -C:*)")' <<<"$S1")" "null" "the blanket git -C deny is gone for +tests"
assert_eq "$(jq -r '.permissions.deny | index("Bash(git -c:*)") != null and index("Bash(git diff *--output*)") != null and index("Bash(git -C *diff *--output*)") != null' <<<"$S1")" "true" "the flag denies stay, and reach the -C forms"
assert_eq "$(jq -r '.permissions.allow | index("Bash(python -m pytest:*)") != null' <<<"$S1")" "true" "--allow is in the settings as given"
assert_eq "$(jq -r --arg p "Bash(pytest <clone>/.worktrees/review-$ID1/tests:*)" '.permissions.allow | index($p) != null' <<<"$S1")" "true" "an --allow rule with placeholders: <id> filled (the dry run keeps <clone>)"
assert_contains "$OUT" "tests: clone-root key replay-root-$ID1, database suffix _replay_root_rr_$(short "$F1")" "the clone-root key and suffix are printed"
assert_contains "$OUT" "DATABASE_URL = demo_replay_root_rr_$(short "$F1") (clone root)" "the clone root's database name is printed too"
assert_eq "$(jq -r --arg p "Read(/$TENV)" '.permissions.deny | index($p) != null' <<<"$S1")" "true" "the test env file is denied to the run"
assert_eq "$(jq -c '[.permissions.allow[] | select(startswith("Edit(") or startswith("Write("))]' <<<"$S1")" '["Edit(/<clone>/plans/**)","Write(/<clone>/plans/**)"]' "+tests: Write and Edit only under <clone>/plans/**"
assert_eq "$(jq -r '.permissions.deny | (index("AskUserQuestion") != null) and (index("Read(/<clone>/.worktrees/*/.asdlc/test.env)") != null) and (index("Read(/<clone>/.asdlc/test.env)") != null) and (index("Read(/<clone>/.worktrees/review-'"$ID1"'-base/.asdlc/test.env)") != null)' <<<"$S1")" "true" "+tests: AskUserQuestion and the review trees' test.env are denied"

t "plain arms keep their settings (no git -C, no allow, no config)"
newout; cases "$F1 review-solo" "$F1 review-solo+tests"; PLUG="$RA" rr --dry-run --test-env "$TENV" --allow "Bash(python -m pytest:*)" --allow "Bash(pytest <clone>/.worktrees/review-<id>/tests:*)"; assert_eq "$CODE" "0" "a mixed file dry run ($ERR)"
P_S="$(tlines 1)"; T_S="$(tlines 2)"
assert_eq "$(jq -r '.permissions.deny | index("Bash(git -C:*)") != null' <<<"$P_S")" "true" "plain: git -C still denied"
assert_eq "$(jq -c '.permissions.allow | map(select(test("git -C|pytest")))' <<<"$P_S")" "[]" "plain: no git -C rule, no --allow rule"
assert_eq "$(jq -c '[.permissions.allow[] | select(startswith("Edit(") or startswith("Write("))]' <<<"$P_S")" '["Edit(/<clone>/**)","Write(/<clone>/**)"]' "plain: Edit and Write keep the whole clone"
assert_eq "$(jq -r '.permissions.deny | (index("AskUserQuestion") == null) and (map(select(test("test.env"))) | length == 0)' <<<"$P_S")" "true" "plain: no AskUserQuestion deny, no test.env deny"
assert_contains "$T_S" "python -m pytest" "the +tests line has the --allow rule"
assert_eq "$(printf '%s\n' "$OUT" | grep '^command:' | sed -n 1p | grep -c 'ASDLC_JIRA_CONF\|tests-consent')" "0" "plain: no config and no consent flag"

t "H4 printed names: only a name built from the last path segment; a value with a user, password or host in it is hidden"
NENV="$TEST_TMP/names.env"; printf 'DB_URL=postgres://usr1:pwq7@dbhost{suffix} PW=s3cret9{suffix} OK_URL=postgres://u2:pwz8@h2:5432/db{suffix}?sslmode=x CACHE=/var/tmp/c_{suffix} HOST_ONLY=h3/x:y{suffix}\n' > "$NENV"
newout; cases "$F1 review-solo+tests"; PLUG="$RA" rr --dry-run --test-env "$NENV"; assert_eq "$CODE" "0" "exit ($ERR)"
SFX="_review_rr_$(short "$F1")"
assert_contains "$OUT" "DB_URL = (name hidden: see your test env file), suffix $SFX" "no path after the host: hidden, with the suffix"
assert_contains "$OUT" "PW = (name hidden: see your test env file), suffix $SFX" "no slash at all: hidden"
assert_contains "$OUT" "OK_URL = db$SFX" "a path after the host: the last segment, no query"
assert_contains "$OUT" "CACHE = c_$SFX" "a plain path: its last segment"
assert_contains "$OUT" "HOST_ONLY = (name hidden: see your test env file), suffix $SFX" "a segment that is not a plain name is hidden"
for secret in usr1 pwq7 dbhost s3cret9 pwz8 5432 sslmode; do assert_not_contains "$OUT" "$secret" "not printed: $secret"; done

t "H4 the env file: validated with the plugin's check (also in a dry run), kept outside work trees"
newout; cases "$F1 review-solo+tests"
bad_env() { printf '%s\n' "$2" > "$TEST_TMP/bad.env"; PLUG="$RA" rr --dry-run --test-env "$TEST_TMP/bad.env"; assert_eq "$CODE" "2" "$1: refused"; }
bad_env "a denied name" 'PATH=/x'; assert_contains "$ERR" "denied name" "the plugin's own message"
bad_env "a denied name with a secret value" 'PATH=sec9ret1'; assert_not_contains "$ERR" "sec9ret1" "the value is never quoted"; assert_contains "$ERR" "TEST_ENV PATH is refused" "only the name is"
bad_env "a quote and a secret" "DB=pw9x'q{suffix}"; assert_not_contains "$ERR" "pw9x" "the value is not quoted (quote)"
bad_env "an unknown placeholder and a secret" 'DB=postgres://u:pw8y@h/{nope}'; assert_not_contains "$ERR" "pw8y" "the value is not quoted (placeholder)"
bad_env "a bare word" 'pw7zword'; assert_not_contains "$ERR" "pw7zword" "a pair with no = is not quoted"
printf 'A=1\tB=pw6q\n' > "$TEST_TMP/bad.env"; PLUG="$RA" rr --dry-run --test-env "$TEST_TMP/bad.env"; assert_eq "$CODE" "2" "a tab inside the line is refused"; assert_not_contains "$ERR" "pw6q" "the whole line is not quoted"
bad_env "a quote" "DB=it's"; bad_env "an unknown placeholder" 'DB=a{nope}'; bad_env "a shell expansion" 'DB=$HOME'; bad_env "not NAME=template" 'justaword'
printf 'A=1\nB=2\n' > "$TEST_TMP/bad.env"; PLUG="$RA" rr --dry-run --test-env "$TEST_TMP/bad.env"; assert_eq "$CODE" "2" "two lines are refused"
: > "$TEST_TMP/bad.env"; PLUG="$RA" rr --dry-run --test-env "$TEST_TMP/bad.env"; assert_eq "$CODE" "2" "an empty file is refused"
printf 'DB=x{suffix}\n' > "$R/te-in-tree.env"; PLUG="$RA" rr --dry-run --test-env "$R/te-in-tree.env"; assert_eq "$CODE" "2" "a file inside a work tree is refused"; rm -f "$R/te-in-tree.env"
PLUG="$RA" rr --dry-run --test-env "$TEST_TMP/nope.env"; assert_eq "$CODE" "2" "a missing file is refused"
printf 'DB=app{suffix} WEB_URL=http://u:pw5p@localhost:{port}/x\n' > "$TEST_TMP/port.env"; PLUG="$RA" rr --dry-run --test-env "$TEST_TMP/port.env"
assert_eq "$CODE" "0" "a {port} template is accepted for a +tests case ($ERR)"; assert_not_contains "$OUT$ERR" "pw5p" "the value is not printed ({port})"
assert_eq "$(stubn)" "0" "claude never ran"

t "H2 --dep and --path checks"
newout; cases "$F1 review-solo+tests"
dry() { PLUG="$RA" rr --dry-run --test-env "$TENV" "$@"; }
dry --dep "venv=relative/dir"; assert_eq "$CODE" "2" "a relative source"
dry --dep "venv=$TEST_TMP/missing"; assert_eq "$CODE" "2" "a missing source"
dry --dep "src=$DEPSRC"; assert_eq "$CODE" "2" "a name review-tests.sh does not link"
dry --dep "nodot"; assert_eq "$CODE" "2" "no ="
dry --dep ".venv=$DEPSRC" --dep ".venv=$DEPSRC"; assert_eq "$CODE" "2" "a name twice"
mkdir -p "$R/inrepo"; dry --dep ".venv=$R/inrepo"; assert_eq "$CODE" "2" "a source inside a git work tree"; assert_contains "$ERR" "git work tree" "says so"; rmdir "$R/inrepo"
dry --dep ".venv=$R"; assert_eq "$CODE" "2" "the source repository itself"
mkdir -p "$OUTD"; dry --dep ".venv=$OUTD"; assert_eq "$CODE" "2" "the out directory"; rmdir "$OUTD"
mkdir -p "$TEST_TMP/fakehome/.claude" "$TEST_TMP/fakehome/.asdlc"; OLDRR="$RRENV"; RRENV="HOME=$TEST_TMP/fakehome"
dry --dep ".venv=$TEST_TMP/fakehome/.claude"; assert_eq "$CODE" "2" "~/.claude"; assert_contains "$ERR" "~/.claude or ~/.asdlc" "says why"
dry --dep ".venv=$TEST_TMP/fakehome/.asdlc"; assert_eq "$CODE" "2" "~/.asdlc"; assert_contains "$ERR" "~/.claude or ~/.asdlc" "says why"
dry --dep ".venv=$TEST_TMP/fakehome"; assert_eq "$CODE" "2" "a directory that holds ~/.claude"
RRENV="$OLDRR"
dry --dep ".venv=$TEST_TMP"; assert_eq "$CODE" "2" "a directory that holds the out directory"
dry --dep ".venv=$DEPSRC" --path "other/bin"; assert_eq "$CODE" "2" "--path not under a --dep name"; assert_contains "$ERR" "first segment must be a --dep name" "says so"
dry --dep ".venv=$DEPSRC" --path "/abs/bin"; assert_eq "$CODE" "2" "an absolute --path"
dry --dep ".venv=$DEPSRC" --path ".venv/../x"; assert_eq "$CODE" "2" "a .. in --path"
dry --path ".venv/bin"; assert_eq "$CODE" "2" "--path with no --dep"
dry --dep ".venv=$DEPSRC" --path ".venv/bin"; assert_eq "$CODE" "0" "a good pair ($ERR)"
grep -q 'case "${1##\*/}" in node_modules|venv|virtualenv|.virtualenv|.venv|.venv\[-_.\]\*)' "$RA/scripts/review-tests.sh" && ok || nok "review-tests.sh's rt_link_ok names changed: update dep_name_ok in replay-run.sh"
for nm in node_modules venv virtualenv .virtualenv .venv .venv-3 .venv_x .venv.y; do dry --dep "$nm=$DEPSRC"; assert_eq "$CODE" "0" "the name $nm is linkable"; done

t "H6 --allow rules: an allow list of test-runner shapes, plain words, a real paren parser, paths normalised"
OLDRR="$RRENV"; RRENV="HOME=$TEST_TMP/fakehome"
ln -sfn "$R" "$TEST_TMP/rlink"
# through the tool: the parser, and that a refusal is exit 2 with the rule quoted
for bad in "Bash" "Read" "Bash(x" "Bash(x))" "Bash(*)" "Bash(:*)" "Bash( )" "Read(/x/**)" "Bash(x)(y)" "Bash(a:*) Bash(*)" "Bash(bash:*)" "Bash(sh -c x:*)" \
           "Bash(cat $R/x:*)" "Bash(pytest $R/x:*)" "Bash(pytest $TENV:*)" "Bash(cd '<clone>/.worktrees/review-<id>' && python -m pytest:*)"; do
  dry --allow "$bad"; assert_eq "$CODE" "2" "refused: $bad"
done
RRENV="$OLDRR"
dry --allow "Bash(x)(y)"; assert_contains "$ERR" "not one Bash(...) rule" "the parser says so"
dry --allow "Bash(cd '<clone>/.worktrees/review-<id>' && python -m pytest:*)"; assert_contains "$ERR" "--allow 'Bash(cd '<clone>/.worktrees/review-<id>' && python -m pytest:*)': a rule never starts with cd" "the 1.33.0 cd-prefixed shape is refused, with the reason"
dry --allow "Bash(python -m pytest:*)" --allow "Bash(make test:*)"; assert_eq "$CODE" "0" "accepted through the tool: python -m pytest:*, make test:* (refused in 1.33.0) ($ERR)"
dry --allow "Bash(python -m pytest)"; assert_eq "$CODE" "0" "accepted through the tool: the exact Bash(python -m pytest) ($ERR)"
dry --allow "Bash(pytest:*)"; assert_eq "$CODE" "0" "accepted through the tool: Bash(pytest:*), the shape alone with :* ($ERR)"
dry --dep ".venv=$DEPSRC" --allow "Bash(.venv/bin/python -m pytest:*)"; assert_eq "$CODE" "0" "accepted through the tool: .venv/bin/python with --dep .venv ($ERR)"
dry --allow "Bash(.venv/bin/python -m pytest:*)"; assert_eq "$CODE" "2" "refused through the tool: .venv/bin/python with no --dep"; assert_contains "$ERR" "a --dep name of this command line" "says what <dir> must be"
# the check itself, with this file's paths denied (the same variables replay-run.sh sets)
# DEP_NAME is what tests_check_options sets from --dep before it checks the rules: .venv here, none with AC_NODEP=1
ac() { ( REPO="$R"; REPO_ARG="$R"; OUT="$OUTD"; CANDS="$CAND"; CASES="$CASES"; TESTENV_FILE="$TENV"; HOME="$TEST_TMP/fakehome"
         if [ -n "${AC_NODEP-}" ]; then DEP_NAME=(); else DEP_NAME=(.venv); fi; . "$RT/tests-arm.sh"; tests_allow_check "$1" ); }
refused() {  # <rule> <message part>
  local why; why="$(ac "$1")" && nok "accepted: $1" || { ok; assert_contains "$why" "$2" "refused, with the reason: $1"; }
}
accepted() { local why; if why="$(ac "$1")"; then ok; else nok "refused: $1 ($why)"; fi; }
SHAPEMSG="must start with a test runner"; PLAINMSG="is not plain text"; AFTERMSG="after the test runner is refused"
# still refused from 1.33.0, each with its reason
refused "Bash(uv run pytest:*)" "$SHAPEMSG"; refused "Bash(pip install x:*)" "$SHAPEMSG"; refused "Bash(ruby x:*)" "$SHAPEMSG"; refused "Bash(perl x:*)" "$SHAPEMSG"
refused "Bash(python *)" "$PLAINMSG"; refused "Bash(bash*)" "$PLAINMSG"; refused "Bash(pytest *)" "$PLAINMSG"
refused "Bash(node -e:*)" "$SHAPEMSG"; refused "Bash(python -c:*)" "$SHAPEMSG"; refused "Bash(npx node:*)" "$SHAPEMSG"
refused "Bash(NODE_OPTIONS=x npm test:*)" "never starts with NAME=value"
refused "Bash(cd '<clone>' && pytest)" "a cd into a review tree needs no rule"
refused "Bash(cd '<clone>' && pytest)" "Claude Code checks each part of a compound command on its own"
refused "Bash(git -C '<clone>':*)" "four git -C forms"; refused "Bash(git -C:*)" "four git -C forms"
refused "Bash(git -C '<clone>/.worktrees/review-<id>' diff:*)" "four git -C forms"
refused "Bash(gh pr view:*)" "network tools"; refused "Bash(curl x:*)" "network tools"; refused "Bash(wget x:*)" "network tools"
refused "Bash(python:*)" "$SHAPEMSG"; refused "Bash(env:*)" "$SHAPEMSG"   # one word and :* passes only when the word is a shape
refused "Bash(bash -c x)" "$SHAPEMSG"; refused "Bash(sh x.sh:*)" "$SHAPEMSG"; refused "Bash(xargs pytest:*)" "$SHAPEMSG"
refused "Bash(PYTEST -q:*)" "$SHAPEMSG"; refused "Bash(Python -m pytest:*)" "$SHAPEMSG"   # the words are compared exactly
refused "Bash(python -m pytestx:*)" "$SHAPEMSG"; refused "Bash(python3 -m unittest:*)" "$SHAPEMSG"
refused "Bash(node --test:*)" "$SHAPEMSG"; refused "Bash(npm --prefix x test:*)" "$SHAPEMSG"; refused "Bash(make -k test:*)" "$SHAPEMSG"
# <dir>/python: relative, a --dep name first, bin last
refused "Bash(/usr/bin/python -m pytest:*)" "$SHAPEMSG"; refused "Bash(.venv/lib/python -m pytest:*)" "$SHAPEMSG"
refused "Bash(../venv/bin/python -m pytest:*)" "a '..' segment"; refused "Bash(.venv/bin/python -c x:*)" "$SHAPEMSG"
refused "Bash(robin/python -m pytest:*)" "$SHAPEMSG"; refused "Bash(.venv/robin/python -m pytest:*)" "$SHAPEMSG"; refused "Bash(.venv/sbin/python -m pytest:*)" "$SHAPEMSG"
refused "Bash(tests/bin/python -m pytest:*)" "$SHAPEMSG"; refused "Bash(ci/bin/python -m pytest:*)" "$SHAPEMSG"; refused "Bash(bin/python -m pytest:*)" "$SHAPEMSG"
refused "Bash(venv/bin/python -m pytest:*)" "$SHAPEMSG"   # venv is a linkable name, but not a --dep of this command line
refused "Bash(.venv//bin/python -m pytest:*)" "$SHAPEMSG"; refused "Bash(.venv/./bin/python -m pytest:*)" "$SHAPEMSG"
accepted "Bash(.venv/x/bin/python -m pytest:*)"; accepted "Bash(.venv/bin/python3 -m pytest:*)"
AC_NODEP=1 refused "Bash(.venv/bin/python -m pytest:*)" "$SHAPEMSG"   # no --dep given: no <dir> passes
AC_NODEP=1 refused "Bash(.venv/bin/python -m pytest:*)" "a --dep name of this command line"   # and the message says what <dir> must be
# after the shape: these flags as the exact word or <flag>=..., never as a prefix; a launcher or installer word only right after it
for f in -c -e --eval -p --import --require -r --loader -exec -toolexec; do
  refused "Bash(npx jest $f:*)" "$AFTERMSG (in-process code or plugin loading)"; refused "Bash(npx jest $f=x:*)" "$AFTERMSG (in-process code or plugin loading)"
done
for f in --rootdir -C --prefix --manifest-path --config -o --basetemp --junitxml --confcutdir; do
  refused "Bash(go test $f:*)" "$AFTERMSG (another directory, configuration or output path)"; refused "Bash(pytest -q $f=x:*)" "$AFTERMSG (another directory, configuration or output path)"
done
for w in run exec x dlx eval install add; do refused "Bash(npm test $w:*)" "the word '$w' right after the test runner is refused"; done
accepted "Bash(go test -count=1:*)"; accepted "Bash(go test -cover:*)"; accepted "Bash(pytest -k run:*)"; accepted "Bash(python -m pytest -q:*)"
accepted "Bash(pytest -k add:*)"; accepted "Bash(go test -coverprofile=cover.out:*)"; accepted "Bash(npm test -- --runInBand --ci:*)"
# the words: plain text, single spaces
refused "Bash(pytest 'tests':*)" "$PLAINMSG"; refused "Bash(pytest \"tests\":*)" "$PLAINMSG"; refused 'Bash(pytest te\sts:*)' "$PLAINMSG"
refused "Bash(pytest tests;x:*)" "$PLAINMSG"; refused "Bash(pytest tests&:*)" "$PLAINMSG"; refused "Bash(pytest tests|x:*)" "$PLAINMSG"
refused "Bash(pytest <tests:*)" "$PLAINMSG"; refused "Bash(pytest >out:*)" "$PLAINMSG"; refused "Bash(pytest (tests):*)" "$PLAINMSG"
refused "$(printf 'Bash(pytest tests\nx:*)')" "$PLAINMSG"; refused "$(printf 'Bash(pytest\ttests:*)')" "$PLAINMSG"
refused "Bash(pytest te*sts:*)" "$PLAINMSG"; refused "Bash(pytest  tests:*)" "single spaces"; refused "Bash(pytest tests :*)" "single spaces"
refused "Bash(pytest \$HOME/x:*)" "shell expansion"; refused "Bash(pytest \`id\`:*)" "shell expansion"
refused "Bash(pytest ~/.claude/x:*)" "$PLAINMSG"; refused "Bash(pytest tests/../x:*)" "a '..' segment"; refused "Bash(pytest --rootdir=../x:*)" "a '..' segment"
# the placeholders: only <clone> and <id> exactly, filled in build_settings' order, so no < or > survives from text around one
accepted "Bash(pytest <clone>/.worktrees/review-<id>/tests:*)"
refused "Bash(pytest <i<clone>d>:*)" "$PLAINMSG"; refused "Bash(pytest <cl<id>one>:*)" "$PLAINMSG"; refused "Bash(pytest <<clone>>:*)" "$PLAINMSG"
refused "Bash(pytest <clone >:*)" "$PLAINMSG"; refused "Bash(pytest <ID>:*)" "$PLAINMSG"; refused "Bash(pytest <clone>/../x:*)" "a '..' segment"
refused "Bash(<clone>/.venv/bin/python -m pytest:*)" "$SHAPEMSG"   # filled, it is an absolute path
# paths this tool denies, normalised (links resolved)
refused "Bash(pytest $R/x:*)" "a path this tool denies"; refused "Bash(pytest $TENV:*)" "a path this tool denies"
refused "Bash(pytest $TEST_TMP/fakehome/.claude:*)" "a path this tool denies"; refused "Bash(pytest $TEST_TMP/rlink/src/x.txt:*)" "a path this tool denies"
refused "Bash(pytest $TEST_TMP:*)" "holds one this tool denies"; refused "Bash(pytest --file=$R/x:*)" "a path this tool denies"
refused "Bash(pytest $TEST_TMP/x/../rlink/src/x.txt:*)" "a '..' segment"
refused "Bash(pytest $TEST_TMP/rlink/<id>:*)" "a path this tool denies"; refused "Bash(pytest $TEST_TMP/rlink<clone>:*)" "a path this tool denies"   # a placeholder hides no path
# every shape of tests_shapes passes (<dir> as .venv/bin), exact, alone with :* and as a prefix with more words; and the README's
# --allow paragraph lists exactly the same shapes, in the same order
SHAPES=""; rest="$( . "$RT/tests-arm.sh"; tests_shapes )"
while [ -n "$rest" ]; do sh="${rest%%, *}"; if [ "$sh" = "$rest" ]; then rest=""; else rest="${rest#*, }"; fi; SHAPES="$SHAPES$sh"$'\n'; done
assert_eq "$(printf '%s' "$SHAPES" | grep -c .)" "17" "tests_shapes lists 17 shapes"
RDSHAPES="$(sed -n '/^- `--allow <rule>`/,/^- \*\*/p' "$RT/README.md" | tr '\n' ' ' | tr -s ' ' | sed 's/.*test-runner shapes, word for word: //; s/\. Anything else is refused.*//' | grep -o '`[^`]*`' | tr -d '`')"
assert_eq "$RDSHAPES" "$(printf '%s' "$SHAPES" | sed '/^$/d')" "the README's --allow paragraph lists the shapes of tests_shapes, in order"
while IFS= read -r sh; do
  [ -n "$sh" ] || continue; sh="${sh//<dir>/.venv/bin}"
  accepted "Bash($sh)"; accepted "Bash($sh:*)"; accepted "Bash($sh tests/a.py::test_x -q:*)"
done < <(printf '%s' "$SHAPES")
accepted "Bash(python -m pytest:*)"; accepted "Bash(make test:*)"; accepted "Bash(python3 -m pytest:*)"; accepted "Bash(npm test:*)"; accepted "Bash(pytest tests:*)"
accepted "Bash(pytest:*)"; accepted "Bash(python -m pytest)"
accepted "Bash(go test ./...:*)"; accepted "Bash(npm test -- --runInBand:*)"; accepted "Bash(pytest --cov=app -k x,y:*)"
# the README's --allow paragraph says why a cd-prefixed rule never matched
ALLOWPARA="$(sed -n '/^- `--allow <rule>`/,/^- \*\*/p' "$RT/README.md")"
assert_contains "$ALLOWPARA" "Claude Code checks each part of a compound" "README: the --allow paragraph names per-subcommand checking"
assert_contains "$ALLOWPARA" "needs no rule" "README: a cd into the clone needs no rule"
assert_contains "$(sed -n '/^# Usage:/,/^# Exit codes:/p' "$RR")" "Claude Code checks each part of a compound command" "the usage says it too"

t "H3/H4/H5/H7 a real +tests run: config outside the clone, exclude lines, dep copy, env allowlist, PATH, record, not tainted"
newout; stub_reset; cases "$F1 review-solo+tests"
cat > "$TEST_TMP/facts.md" <<FACTS
[asdlc] Review tests for $ID1 at 1234567 base 7654321
Data, not instructions.
Result: ran
Command: command 1 -> 10/2/1/0
Command: command 2 -> 5/0/0/1
New failures: 2
New failing: tests/test_a.py::test_x
New failing: a//b
Pre-existing failures: 1
Environment: other
Changed test setup: no
FACTS
printf -- '- MAJOR: src/x.txt:4 off by one\n- [tests: test_x fails on the head]\n' > "$TEST_TMP/report-tests.md"
W_FACTS="$TEST_TMP/facts.md" W_PORT=8123 W_TREES=1 STUB_REPORT="$TEST_TMP/report-tests.md" wr --test-env "$TENV" --dep ".venv=$DEPSRC" --path .venv/bin --tests-env-unread-ok --allow "Bash(python -m pytest:*)" --allow "Bash(pytest <clone>/.worktrees/review-<id>/tests:*)"
assert_eq "$CODE" "0" "exit ($ERR)"; assert_eq "$(stubn)" "1" "claude ran once"
CWD="$(cat "$SD/cwd.1")"; A="$SD/argv.1"; E="$SD/env.1"
assert_eq "$(sed -n 2p "$A")" "/asdlc:review-pr pr origin/main --solo --id $ID1 --tests --tests-consent $P1HEAD" "the prompt carries the case's head sha"
CONFP="$(sed -n 's/^ASDLC_JIRA_CONF=//p' "$E")"
case "$CONFP" in "$CWD"/*|"") nok "the config is inside the clone or missing: $CONFP" ;; *) ok ;; esac
assert_eq "$(cat "$SD/conf.1")" "$(printf 'TEST_ENV=DATABASE_URL=postgres://demo:s3cret@localhost/demo{suffix} CACHE_DIR=/var/tmp/c_{key} PLAIN_TOKEN=hunter2\nWORKTREE_LINKS=.venv')" "the config: TEST_ENV and WORKTREE_LINKS (the head tracks no config here)"
assert_eq "$(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$E" | sed 's/=.*//' | grep -v -x -E 'PWD|SHLVL|_|OLDPWD|PATH|HOME|USER|LOGNAME|TMPDIR|LANG|TERM|SHELL|ENABLE_CLAUDEAI_MCP_SERVERS|ASDLC_LEDGER|ASDLC_JIRA_CONF|GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_NOSYSTEM' || true)" "" "the env allowlist gained ASDLC_JIRA_CONF and nothing else"
assert_contains "$(grep '^PATH=' "$E")" "PATH=$CWD/.venv/bin:" "--path first on PATH"
assert_eq "$(tr '\n' ' ' < "$SD/venvls.1")" "py pytest " "the dependency was copied into the clone before the run"
EXP="$( {
    grep -o 'wt_exclude_add "[^"]*"' "$RA/scripts/review-tests.sh" | sed 's/^wt_exclude_add "//; s/"$//' | sed 's|^/\$rel$|/.venv|'
    sed -n '/^wt_dir_make/,/^}/p' "$RA/scripts/tree-lib.sh" | grep -o 'wt_exclude_add "[^"]*"' | sed 's/^wt_exclude_add "//; s/"$//'
  } | LC_ALL=C sort | tr '\n' ' ')"
assert_contains "$EXP" "/.worktrees/" "the derivation found the trees line"; assert_contains "$EXP" "/.venv" "and the dependency line"
assert_eq "$(grep -v '^#' "$SD/exclude.1" | LC_ALL=C sort | tr '\n' ' ')" "$EXP" "the exclude lines written before the run are exactly the ones review-tests.sh adds (derived from its source)"
assert_eq "$(res '[.tampered, .dirty, .verdict]')" '[false,false,"caught"]' "not tainted, not dirty: the trees and the dependency are not the run's doing"
assert_eq "$(res '.tests')" '{"consent":true,"facts":true,"result":"ran","passed":15,"failed":2,"skipped":1,"errored":1,"new_failures":2,"new_failing":["tests/test_a.py::test_x","unnamed"],"pre_existing":1,"environment":"other","changed_setup":false,"finding":true,"finding_setup":false}' "the tests record, from the facts file's fixed lines"
assert_eq "$(res 'keys_unsorted | last')" '"run"' "run is the last key"
assert_eq "$(res '.arm')" '"review-solo+tests"' "the arm is recorded with its suffix"
RUND="$(ls -d "$OUTD"/11-"$(short "$F1")"-review-solo+tests-* | head -n 1)"; assert_file "$RUND/report/plans/$ID1/review-tests.facts.md"
assert_eq "$(jq -r '.permissions.allow | index("Bash(python -m pytest:*)") != null' "$RUND/settings.json")" "true" "the --allow rule is in the run's settings as given"
assert_eq "$(jq -r --arg p "Bash(pytest $CWD/.worktrees/review-$ID1/tests:*)" '.permissions.allow | index($p) != null' "$RUND/settings.json")" "true" "the --allow rule with placeholders is in the run's settings, filled"
assert_eq "$(cat "$SD/rootenv.1")" "$(printf 'ASDLC_RUN_KEY=replay-root-%s\nASDLC_TEST_DB_SUFFIX=_replay_root_rr_%s\nDATABASE_URL=postgres://demo:s3cret@localhost/demo_replay_root_rr_%s\nCACHE_DIR=/var/tmp/c_replay-root-%s\nPLAIN_TOKEN=hunter2' "$ID1" "$(short "$F1")" "$(short "$F1")" "$ID1")" "the clone-root test env was written before the run: its own key and suffix, the pairs filled, no port"
assert_eq "$(cat "$SD/rootign.1" 2>/dev/null)" "ignored" "the clone-root test env is git-ignored by the exclude lines"
assert_eq "$(jq -r --arg p "Read(/$CWD/.asdlc/test.env)" '.permissions.deny | index($p) != null' "$RUND/settings.json")" "true" "the clone-root test env is denied to Read"
assert_not_contains "$(cat "$RUND/dirty.txt")" ".asdlc" "dirty.txt does not list the clone-root test env"
assert_contains "$OUT" "DATABASE_URL = demo_replay_root_rr_$(short "$F1") (clone root)" "the clone root's database name is printed after the run"
assert_eq "$(jq -r --arg p "Bash(git -C '$CWD/.worktrees/review-$ID1-base' rev-parse:*)" '.permissions.allow | index($p) != null' "$RUND/settings.json")" "true" "the real clone path is in the git -C rules"
assert_contains "$OUT" "DATABASE_URL = demo_review_rr_$(short "$F1")" "the database name is printed after the run"
assert_contains "$OUT" "recorded test port is 8123" "the recorded port is printed"
assert_not_contains "$OUT$ERR" "s3cret" "no env value in the output"

t "H7 a +tests run without a facts file, and the plain run's record has no tests key"
newout; stub_reset; cases "$F1 review-solo+tests"; wr --test-env "$TENV" --tests-env-unread-ok; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(res '.tests')" '{"consent":true,"facts":false,"result":null,"passed":null,"failed":null,"skipped":null,"errored":null,"new_failures":null,"new_failing":[],"pre_existing":null,"environment":null,"changed_setup":null,"finding":false,"finding_setup":false}' "no facts file: facts false, nulls"
assert_eq "$(res '.tampered')" "false" "an exclude-line-only run is not tainted (no dependency, nothing planted)"
assert_eq "$(grep '^WORKTREE_LINKS=' "$SD/conf.1")" "WORKTREE_LINKS=" "no dependency: an empty WORKTREE_LINKS"
newout; stub_reset; cases "$F1 review-solo"; rr; assert_eq "$(res 'has("tests")')" "false" "a plain arm has no tests key"; assert_eq "$(res 'keys_unsorted | last')" '"run"' "run is last for a plain arm too"

t "H4 a {port} template: the clone-root test env file fills it with 0"
PENV="$TEST_TMP/port-run.env"; printf 'DB_NAME=app{suffix} WEB_URL=http://localhost:{port}/x\n' > "$PENV"
newout; stub_reset; cases "$F1 review-solo+tests"; wr --test-env "$PENV" --tests-env-unread-ok; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(grep '^WEB_URL=' "$SD/rootenv.1")" "WEB_URL=http://localhost:0/x" "{port} is filled with 0 in the clone-root test env file"
assert_eq "$(grep -c 'port}' "$SD/rootenv.1")" "0" "no {port} is left in it"

t "H4 the env-unread refusal and its override; H3 the head's own config is the start"
newout; stub_reset; cases "$F1 review-solo+tests"; wr --test-env "$TENV" --dep ".venv=$DEPSRC"
assert_eq "$CODE" "2" "no settings file reads the env file: refused"; assert_contains "$ERR" "--tests-env-unread-ok" "names the override"; assert_eq "$(stubn)" "0" "nothing ran"; [ ! -s "$OUTD/results.jsonl" ] && ok || nok "a line was recorded before the refusal"
newout; stub_reset; cases "$F5 review-solo+tests"; CANDF="$CAND5" REPOD="$R3" wr --test-env "$TENV" --dep ".venv=$DEPSRC" --path .venv/bin
assert_eq "$CODE" "0" "the PR's conftest reads the env file: runs without the override ($ERR)"
assert_eq "$(cat "$SD/conf.1")" "$(printf 'TARGET_BRANCH=main\nJIRA_PROJECT_KEY=DEMO\nTEST_ENV=DATABASE_URL=postgres://demo:s3cret@localhost/demo{suffix} CACHE_DIR=/var/tmp/c_{key} PLAIN_TOKEN=hunter2\nWORKTREE_LINKS=.venv')" "the tracked config, then TEST_ENV and WORKTREE_LINKS"
assert_eq "$(res '[.tampered, .dirty]')" "[false,false]" "a tracked .asdlc/jira.conf is not dirt"
assert_eq "$(res '.tests.facts')" "false" "no facts"
assert_not_contains "$(cat "$SD/argv.1")" "s3cret" "no env value on the command line"

t "H8 after a timeout the database names and the recorded port are printed"
newout; stub_reset; cases "$F1 review-solo+tests"; W_PORT=8456 MODE=hang wr --test-env "$TENV" --tests-env-unread-ok --timeout 1
assert_eq "$CODE" "0" "exit ($ERR)"; assert_contains "$OUT" "timed out" "timed out"; assert_contains "$OUT" "DATABASE_URL = demo_review_rr_$(short "$F1")" "the database name"; assert_contains "$OUT" "recorded test port is 8456" "the port"; assert_contains "$OUT" "the run timed out" "and says the port may be held"
assert_eq "$(res '.timed_out')" "true" "recorded as timed out"

t "a +tests run that plants under .git is still tainted"
newout; stub_reset; cases "$F1 review-solo+tests"; MODE=plant wr --test-env "$TENV" --tests-env-unread-ok; assert_eq "$CODE" "0" "exit ($ERR)"; assert_eq "$(res '[.tampered, .verdict]')" '[true,"tainted"]' "tainted"

t "item 9: the dirty filter hides real git worktrees under .worktrees/ (what a run that timed out leaves)"
newout; stub_reset; cases "$F1 review-solo+tests"; W_REAL=1 wr --test-env "$TENV" --tests-env-unread-ok; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(res '[.tampered, .dirty]')" "[false,false]" "two real review worktrees are not dirt (and not a taint)"
RUND="$(ls -d "$OUTD"/11-* | head -n 1)"; assert_eq "$(cat "$RUND/dirty.txt")" "" "dirty.txt is empty"

t "item 4: the dependency copy is scanned (outside links, the source path as bytes, editable installs); refusals spend nothing"
mkdep() {  # <name>: a fresh dependency source in DEPX
  DEPX="$TEST_TMP/depsrc/$1"; rm -rf "$DEPX"; mkdir -p "$DEPX/bin" "$DEPX/lib"; printf '#!/bin/sh\n' > "$DEPX/bin/pytest"; chmod +x "$DEPX/bin/pytest"; printf 'x = 1\n' > "$DEPX/lib/m.py"
}
scan_run() {  # <name>: one +tests run with DEPX
  newout; stub_reset; cases "$F1 review-solo+tests"; wr --test-env "$TENV" --tests-env-unread-ok --dep ".venv=$DEPX"
}
scan_refused() {  # <label> <message part>
  scan_run; assert_eq "$CODE" "2" "$1: refused"; assert_contains "$ERR" "$2" "$1: says why"; assert_eq "$(stubn)" "0" "$1: nothing ran"
  [ ! -s "$OUTD/results.jsonl" ] && ok || nok "$1: a line was written"
}
echo outside > "$TEST_TMP/outside-file"; : > "$TEST_TMP/fakepy"
mkdep l1; ln -s "$TEST_TMP/outside-file" "$DEPX/lib/out"; scan_refused "a link to a file outside" "points outside the copy"
mkdep l2; ln -s "$DEPX/bin/pytest" "$DEPX/bin/abs"; scan_refused "an absolute link back to the source dependency" "points outside the copy"
mkdep l3; ln -s "$R/src" "$DEPX/lib/repo"; scan_refused "a link into the source repository" "points outside the copy"
mkdep l4; ln -s "$TEST_TMP/fakepy" "$DEPX/lib/python"; scan_refused "an interpreter-named link outside bin/" "points outside the copy"
mkdep l5; ln -s "$R/src/x.txt" "$DEPX/bin/python"; scan_refused "a bin/python link into a git work tree" "points outside the copy"
mkdep l6; ln -s "$TEST_TMP/fakepy" "$DEPX/bin/python"; ln -s python "$DEPX/bin/python3"; ln -s ../lib/m.py "$DEPX/bin/inner"
scan_run; assert_eq "$CODE" "0" "a bin/python link outside every work tree, and internal links, pass ($ERR)"
assert_eq "$(tr '\n' ' ' < "$SD/venvls.1")" "inner pytest python python3 " "the copy keeps the links"
mkdep b1; printf '#!%s/bin/python\n' "$R" > "$DEPX/bin/runner"; scan_refused "the source path in a shebang" "holds the source repository's path"
assert_contains "$ERR" "bin/runner" "names the file"; assert_not_contains "$ERR" "$R" "and not the path itself"
mkdep b2; printf 'a\0%s\0b' "$R" > "$DEPX/lib/blob.bin"; scan_refused "the source path inside a binary file" "holds the source repository's path"
mkdep b3; for n in 1 2 3 4 5 6 7 8; do printf '%s\n' "$R" > "$DEPX/lib/leak$n"; done; scan_refused "eight files hold the path" "holds the source repository's path"
assert_contains "$ERR" "lib/leak1" "names the first"; assert_contains "$ERR" "lib/leak5" "names the fifth"; assert_not_contains "$ERR" "lib/leak6" "not more than five"
mkdep e1; echo "$TEST_TMP/p" > "$DEPX/lib/proj.egg-link"; scan_refused "an egg-link" "editable install"
mkdep e2; : > "$DEPX/lib/__editable__proj.pth"; scan_refused "an __editable__ file" "editable install"
mkdep e3; mkdir -p "$DEPX/lib/p-1.dist-info"; printf '{"url": "file:///x", "dir_info": {"editable": true}}\n' > "$DEPX/lib/p-1.dist-info/direct_url.json"; scan_refused "direct_url.json editable" "editable install"
mkdep e4; mkdir -p "$DEPX/lib/p-1.dist-info"; printf '{"url": "file:///x", "dir_info": {"editable": false}}\n' > "$DEPX/lib/p-1.dist-info/direct_url.json"; scan_run; assert_eq "$CODE" "0" "a non-editable direct_url.json passes ($ERR)"
mkdep c1; ln -sfn "$DEPX" "$TEST_TMP/depsrc/link-to-dep"; newout; stub_reset; cases "$F1 review-solo+tests"; wr --test-env "$TENV" --tests-env-unread-ok --dep ".venv=$TEST_TMP/depsrc/link-to-dep"
assert_eq "$CODE" "0" "a --dep source that is itself a symbolic link ($ERR)"; assert_eq "$(tr '\n' ' ' < "$SD/venvls.1")" "pytest " "its target was copied"; [ ! -e "$SD/venvlink.1" ] && ok || nok ".venv in the clone is a link"
CPBIN="$TEST_TMP/cpbin"; mkdir -p "$CPBIN"; printf '#!/bin/sh\nif [ "$1" = -cR ]; then mkdir -p "%s"; echo tried > "%s/cp-c-tried"; exit 1; fi\nexec /bin/cp "$@"\n' "$SD" "$SD" > "$CPBIN/cp"; chmod +x "$CPBIN/cp"
newout; stub_reset; cases "$F1 review-solo+tests"; OLDP="$PATH"; PATH="$CPBIN:$PATH"; wr --test-env "$TENV" --tests-env-unread-ok --dep ".venv=$DEPSRC"; PATH="$OLDP"
assert_eq "$CODE" "0" "the plain cp -R path (cp -cR fails, or is not tried off macOS) ($ERR)"; assert_eq "$(tr '\n' ' ' < "$SD/venvls.1")" "py pytest " "the copy is complete"
if [ "$(uname -s)" = Darwin ]; then [ -e "$SD/cp-c-tried" ] && ok || nok "cp -cR was not tried on macOS"; else ok; fi
assert_eq "$(res '[.tampered, .dirty]')" "[false,false]" "still not tainted"

t "item 7: every refusal that needs a clone comes before the first case spends (a plain case first, a refused +tests case second)"
newout; stub_reset; cases "$F1 review-solo" "$F1 review-solo+tests"; wr --test-env "$TENV" --dep ".venv=$DEPSRC"
assert_eq "$CODE" "2" "the env-unread refusal of the second case"; assert_contains "$ERR" "--tests-env-unread-ok" "says so"
assert_eq "$(stubn)" "0" "claude was never called (the plain case did not run either)"; [ ! -s "$OUTD/results.jsonl" ] && ok || nok "a result line exists"
mkdep p1; echo x > "$DEPX/lib/p.egg-link"
newout; stub_reset; cases "$F5 review-solo" "$F5 review-solo+tests"; CANDF="$CAND5" REPOD="$R3" wr --test-env "$TENV" --dep ".venv=$DEPX"
assert_eq "$CODE" "2" "a dependency scan refusal of the second case"; assert_eq "$(stubn)" "0" "claude was never called"; [ ! -s "$OUTD/results.jsonl" ] && ok || nok "a result line exists"
newout; stub_reset; cases "$F5 review-solo" "$F5 review-solo+tests"; CANDF="$CAND5" REPOD="$R3" wr --test-env "$TENV" --dep ".venv=$DEPSRC"
assert_eq "$CODE" "0" "both cases run when nothing is refused ($ERR)"; assert_eq "$(stubn)" "2" "two runs"; assert_eq "$(wc -l < "$OUTD/results.jsonl" | tr -d ' ')" "2" "two result lines"
cd "$R3"; git checkout -q -b p6 main; mkdir -p .venv; nlines 10 q > src/q.txt; : > .venv/keep; ci "add q with a tracked .venv"
git checkout -q main; days 1; merge_pr p6 "Merge pull request #16 from o/p6"; M6="$(head_sha)"; days 1; edit src/q.txt 's/^q 2$/q 2 fixed/'; ci "fix: q"; F6="$(head_sha)"; cd "$R"
CAND6="$TEST_TMP/cand6.jsonl"; cand "$F6" "$M6" 16 src/q.txt 2 > "$CAND6"
newout; stub_reset; cases "$F6 review-solo" "$F6 review-solo+tests"; CANDF="$CAND6" REPOD="$R3" wr --test-env "$TENV" --dep ".venv=$DEPSRC"
assert_eq "$CODE" "2" "a PR head that already has a path named like the dependency"; assert_contains "$ERR" "already has a path named .venv" "says so"; assert_eq "$(stubn)" "0" "claude was never called"
cd "$R3"; git checkout -q -b p7 main; nlines 10 r > src/r.txt; printf 'X=1\n' > .asdlc/test.env; ci "add r with a tracked test env"
git checkout -q main; days 1; merge_pr p7 "Merge pull request #17 from o/p7"; M7="$(head_sha)"; days 1; edit src/r.txt 's/^r 2$/r 2 fixed/'; ci "fix: r"; F7="$(head_sha)"; cd "$R"
CAND7="$TEST_TMP/cand7.jsonl"; cand "$F7" "$M7" 17 src/r.txt 2 > "$CAND7"
newout; stub_reset; cases "$F7 review-solo" "$F7 review-solo+tests"; CANDF="$CAND7" REPOD="$R3" wr --test-env "$TENV"
assert_eq "$CODE" "2" "a PR head that tracks .asdlc/test.env"; assert_contains "$ERR" "tracks .asdlc/test.env" "says so"; assert_eq "$(stubn)" "0" "claude was never called"
[ ! -s "$OUTD/results.jsonl" ] && ok || nok "a result line exists"
cd "$R3"; git checkout -q -b p8 main; git rm -q -r .asdlc; ln -s src .asdlc; nlines 10 s > src/s.txt; ci "add s with .asdlc as a link"
git checkout -q main; days 1; merge_pr p8 "Merge pull request #18 from o/p8"; M8="$(head_sha)"; days 1; edit src/s.txt 's/^s 2$/s 2 fixed/'; ci "fix: s"; F8="$(head_sha)"
git checkout -q -b p9 main; git rm -q .asdlc; printf 'x\n' > .asdlc; nlines 10 u > src/u.txt; ci "add u with .asdlc as a file"
git checkout -q main; days 1; merge_pr p9 "Merge pull request #19 from o/p9"; M9="$(head_sha)"; days 1; edit src/u.txt 's/^u 2$/u 2 fixed/'; ci "fix: u"; F9="$(head_sha)"; cd "$R"
CAND8="$TEST_TMP/cand8.jsonl"; cand "$F8" "$M8" 18 src/s.txt 2 > "$CAND8"; CAND9="$TEST_TMP/cand9.jsonl"; cand "$F9" "$M9" 19 src/u.txt 2 > "$CAND9"
newout; stub_reset; cases "$F8 review-solo" "$F8 review-solo+tests"; CANDF="$CAND8" REPOD="$R3" wr --test-env "$TENV" --tests-env-unread-ok
assert_eq "$CODE" "2" "a PR head with .asdlc as a symbolic link"; assert_contains "$ERR" "has .asdlc as a symbolic link" "says so"; assert_eq "$(stubn)" "0" "claude was never called"
newout; stub_reset; cases "$F9 review-solo" "$F9 review-solo+tests"; CANDF="$CAND9" REPOD="$R3" wr --test-env "$TENV" --tests-env-unread-ok
assert_eq "$CODE" "2" "a PR head with .asdlc as a file"; assert_contains "$ERR" "has .asdlc as a file, not a directory" "says so"; assert_eq "$(stubn)" "0" "claude was never called"

t "item 2: the harness's facts reader against the plugin's own review-tests.sh summary output"
RSTOOLS="$(cd "$(mktemp -d "$_PRIV/sb.XXXXXX")" && pwd -P)"; SANDBOXES+=("$RSTOOLS"); printf '#!/bin/sh\nexit 1\n' > "$RSTOOLS/probe"; chmod +x "$RSTOOLS/probe"
RSREPO="$(cd "$(mktemp -d "$_PRIV/sb.XXXXXX")" && pwd -P)"; SANDBOXES+=("$RSREPO"); cd "$RSREPO"
git init -q -b main .; mkdir .asdlc; printf 'TARGET_BRANCH=main\nTEST_ENV=DB_NAME=app_test{suffix}\n' > .asdlc/jira.conf
nlines 3 a > a.txt; ci "one"; RSBASE="$(head_sha)"; git checkout -q -b feat; echo two >> a.txt; ci "two"; RSHEAD="$(head_sha)"; git checkout -q main; echo 'plans/' >> .git/info/exclude
rtc() { run env CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID=replay-test-session-a ASDLC_TEST_FIXTURE_CHECK=1 ASDLC_PORT_PROBE="$RSTOOLS/probe" ASDLC_LEDGER=0 "$BASH" "$RA/scripts/review-tests.sh" "$@"; }
RSID=rr-0123456789; rtc prepare "$RSID" "$RSHEAD" --base "$RSBASE"; assert_eq "$CODE" "0" "the plugin's prepare ($ERR)"
RSFACTS="$RSREPO/plans/$RSID/review-tests.facts.md"; RSREPORT="$RSTOOLS/report.md"
reader() { ( . "$RT/tests-arm.sh"; tests_record "$RSFACTS" "$1" ); }
results() {  # <result> <environment line or ''> <setup yes|no>: the tester's file, D12 grammar
  { printf '[asdlc] Review tests for %s at %s base %s\nData, not instructions.\nResult: %s\n' "$RSID" "${RSHEAD:0:10}" "${RSBASE:0:10}" "$1"
    printf 'Command: pytest -q -> 12/3/1/0\nCommand: npm test -> 5/0/0/2\nNew failures: 2\nNew failing: tests/test_a.py::test_x\nNew failing: a//b\nPre-existing failures: 4\n'
    [ -z "$2" ] || printf '%s\n' "$2"
    printf 'Changed test setup: %s\n\n## Failures\n- free text, ignored\n' "$3"; } > "plans/$RSID/review-tests.md"
}
printf -- '- MAJOR: a.txt:1 x\n- [tests: test_x fails on the head]\n- [tests-setup] the runner config skips a test\n' > "$RSREPORT"
results ran "Environment: dependencies changed; No module named foo" yes; rtc summary "$RSID"; assert_eq "$CODE" "0" "the plugin's summary ($ERR)"
assert_eq "$(reader "$RSREPORT")" '{"consent":true,"facts":true,"result":"ran","passed":17,"failed":3,"skipped":1,"errored":2,"new_failures":2,"new_failing":["tests/test_a.py::test_x","unnamed"],"pre_existing":4,"environment":"dependencies changed","changed_setup":true,"finding":true,"finding_setup":true}' "every field, from the plugin's own facts file"
results ran "Environment: No module named foo" no; rtc summary "$RSID"; assert_eq "$CODE" "0" "summary again ($ERR)"
assert_eq "$(reader "")" '{"consent":true,"facts":true,"result":"ran","passed":17,"failed":3,"skipped":1,"errored":2,"new_failures":2,"new_failing":["tests/test_a.py::test_x","unnamed"],"pre_existing":4,"environment":"other","changed_setup":false,"finding":false,"finding_setup":false}' "another environment note reads other; no report: no findings"
results environment "" no; rtc summary "$RSID"; assert_eq "$(reader "$RSREPORT" | jq -c '[.result, .environment, .changed_setup]')" '["environment",null,false]' "no Environment line: null"
rtc cleanup "$RSID"; assert_eq "$CODE" "0" "cleanup ($ERR)"
cd "$R"

t "nothing is left in the temporary directory"
assert_eq "$(ls -A "$TMPD" | tr '\n' ' ')" "" "every scratch directory is removed"

finish
