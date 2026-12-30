# shellcheck shell=bash
# Shared setup + assertions for the Jira-leg script tests. Sourced by test-*.sh.
# Tests run offline: every Jira/Bitbucket call is served from fixture JSON.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$ROOT/plugins/asdlc/jira/scripts"
SHARED="$ROOT/plugins/asdlc/scripts"
FIXTURES="$ROOT/tests/jira/fixtures"

# Tests must never depend on (or leak) a developer's real Jira setup.
unset JIRA_EMAIL JIRA_TOKEN BITBUCKET_TOKEN BITBUCKET_EMAIL JIRA_URL JIRA_PROJECT \
      JIRA_TODO_STATUS JIRA_TESTING_STATUS JIRA_NOTIFY_ACCOUNTIDS JIRA_BOARD_ID \
      BITBUCKET_WORKSPACE BITBUCKET_REPO BITBUCKET_DEST_BRANCH \
      REVIEW_COUNCIL_FILES REVIEW_COUNCIL_LINES REVIEW_COUNCIL_PATHS \
      ASDLC_JIRA_CONF ASDLC_FIXTURES ASDLC_FIXTURE_LOG ASDLC_JIRA_ALLOWED_HOSTS ASDLC_TEST_FIXTURE_CHECK \
      JIRA_TRANSPORT BB_TRANSPORT ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE \
      FAKECURL_LOG FAKECURL_BODY FAKECURL_CODE FAKECURL_EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com \
       GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
# Nor on the git state of whatever started them (a git hook running the suite exports GIT_DIR and
# GIT_INDEX_FILE, an alias exports GIT_CONFIG_PARAMETERS): every sandbox is a repo of its own.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
      GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES GIT_CONFIG GIT_CONFIG_PARAMETERS \
      GIT_CONFIG_COUNT GIT_TEMPLATE_DIR GIT_EXEC_PATH

PASS=0; FAIL=0; CURRENT=""
SANDBOXES=()
cleanup() { local d; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT

# This file's scratch dir (removed by cleanup): run()'s capture files and the test-only git setup.
TEST_TMP="$(mktemp -d)" || exit 1; SANDBOXES+=("$TEST_TMP")

# Test-only git config. Tests never read the developer's global or system config, so they never sign
# a commit with the developer's key (or need their ssh-agent), never run their hooks, and see the same
# defaults on every machine. A test's own `git config` (repo-local) still applies on top. The template
# dir holds only info/exclude (git's default text; tests and scripts append to it): no sample hooks.
mkdir -p "$TEST_TMP/git-template/info"
printf '%s\n' '# git ls-files --others --exclude-from=.git/info/exclude' "# Lines that start with '#' are comments." \
  '# For a project mostly in C, the following would be a good set of' \
  '# exclude patterns (uncomment them if you want to use them):' '# *.[oa]' '# *~' > "$TEST_TMP/git-template/info/exclude"
printf '[user]\n\tname = test\n\temail = test@example.com\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n[core]\n\tfsmonitor = false\n[init]\n\tdefaultBranch = main\n\ttemplateDir = %s\n' \
  "$TEST_TMP/git-template" > "$TEST_TMP/gitconfig"
export GIT_CONFIG_GLOBAL="$TEST_TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1

# The run ledger (scripts/ledger-lib.sh) writes under this file's scratch dir, never under the developer's home.
# HOME is not changed. The ledger is off in tests (each event costs a few forks, and some files make hundreds of
# calls); the ledger tests turn it on themselves. Its root is always inside TEST_TMP.
export ASDLC_LEDGER=0
export ASDLC_LEDGER_HOME="$TEST_TMP/ledger"

# macOS: /usr/bin/git is an xcrun shim that adds 15-25 ms to every git call. When it is the git on
# PATH, a link to the real binary goes first instead (one link, not the whole tools dir, so nothing
# else on PATH is shadowed), with git's real exec path, which it cannot find through a link.
if [ "$(command -v git)" = /usr/bin/git ] && [ -x /usr/bin/xcrun ]; then
  _g="$(/usr/bin/xcrun --find git 2>/dev/null)" || _g=""
  if [ -n "$_g" ] && [ "$_g" != /usr/bin/git ] && [ -x "$_g" ] && _x="$("$_g" --exec-path 2>/dev/null)"; then
    mkdir -p "$TEST_TMP/gitbin" && ln -s "$_g" "$TEST_TMP/gitbin/git" &&
      export PATH="$TEST_TMP/gitbin:$PATH" GIT_EXEC_PATH="$_x"
  fi
  unset _g _x
fi

# A PID that no process has, now or later in the run: the kernel never hands it out (macOS and the
# BSDs allocate PIDs below 99999, Linux below pid_max). The PID of an exited child, the old way, can be
# reused by another process while a long file, or many files in parallel, keep forking.
dead_pid() {
  local p=99999
  [ -r /proc/sys/kernel/pid_max ] && p="$(</proc/sys/kernel/pid_max)"
  if kill -0 "$p" 2>/dev/null || ps -p "$p" >/dev/null 2>&1; then
    true & p=$!; wait "$p"       # not expected: fall back to an exited child
  fi
  printf '%s\n' "$p"
}

t()   { CURRENT="$1"; }
ok()  { PASS=$((PASS + 1)); }
nok() { FAIL=$((FAIL + 1)); echo "  FAIL [$CURRENT] $*"; }

assert_eq() {        # <actual> <expected> [what]
  if [ "$1" = "$2" ]; then ok; else nok "${3:-value}: expected [$2], got [$1]"; fi
}
assert_contains() {  # <haystack> <needle> [what]
  case "$1" in *"$2"*) ok ;; *) nok "${3:-output} lacks [$2]: $1" ;; esac
}
assert_not_contains() {
  case "$1" in *"$2"*) nok "${3:-output} has unexpected [$2]: $1" ;; *) ok ;; esac
}
assert_file() { if [ -f "$1" ]; then ok; else nok "missing file $1"; fi; }

# A fresh git repo with a test config at .asdlc/jira.conf; cd's into it.
# Extra KEY=value lines in $@ are appended to the config.
sandbox() {
  unset ASDLC_FIXTURES ASDLC_FIXTURE_LOG
  SB="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$SB")
  cd "$SB" || exit 1
  git init -q -b main . 2>/dev/null || { git init -q .; git checkout -q -b main; }
  mkdir -p .asdlc
  {
    echo "JIRA_BASE_URL=https://example.atlassian.net"
    echo "JIRA_PROJECT_KEY=PROJ"
    echo "BB_WORKSPACE=acme"
    echo "BB_REPO=widgets"
    echo "TARGET_BRANCH=main"
    local line; for line in "$@"; do echo "$line"; done
  } > .asdlc/jira.conf
}

# Set a config key in the sandbox's config (the last line of a key wins). Config keys come from
# the file only: the environment never overrides them.
conf_set() { echo "$1=$2" >> "$SB/.asdlc/jira.conf"; }

# Copy a fixture set into the sandbox so a test can add or change responses,
# and point the scripts at it with a fresh request log.
use_fixtures() {  # <set name>
  rm -rf "$SB/fx"; cp -R "$FIXTURES/$1" "$SB/fx"
  export ASDLC_FIXTURES="$SB/fx" ASDLC_FIXTURE_LOG="$SB/requests.log"
  : > "$ASDLC_FIXTURE_LOG"
}

# The requests log as a JSON array.
requests() { jq -s '.' "$ASDLC_FIXTURE_LOG"; }

# What plan-approve.sh writes, without its checks (most test plans are not complete plans, so the
# script itself would refuse them): the approval hash of the approved part, computed here on its own
# (sha256 of "asdlc-plan-v2\n" + the part above the progress line; the whole body when there is no
# line), as approved-sha256:<hex>, then the status (default approved). Since 1.17.0 a hand edit of
# the status line no longer approves a stamped plan (stamp's hash is of another kind), so a test that
# needs an approved plan, or one that moved on from approved (executing, waiting...), uses this.
approve_plan() {  # <plan> [status]
  local f="$1" s="${2:-approved}" h
  h="$(awk 'NR == 1 && /^<!-- (asdlc|jira-run:approval)[ \t]*$/ {inb = 1; next} inb && /^-->[ \t]*$/ {inb = 0; next} !inb' "$f" |
       awk '/^[ \t]*<!--[ \t]*asdlc:progress[ \t]*-->[ \t\r]*$/ {n++} {L[NR] = $0} END {
              if (n) printf "asdlc-plan-v2\n"
              for (i = 1; i <= NR; i++) { if (L[i] ~ /^[ \t]*<!--[ \t]*asdlc:progress[ \t]*-->[ \t\r]*$/) break; print L[i] } }' |
       shasum -a 256 | awk '{print $1}')"
  H="approved-sha256:$h" ST="$s" awk 'NR == 1 {inb = 1} inb && /^-->[ \t]*$/ {inb = 0}
    inb && /^plan_hash:/ {print "plan_hash: " ENVIRON["H"]; next}
    inb && /^status:/ {print "status: " ENVIRON["ST"]; next} {print}' "$f" > "$f.approve-tmp" && mv "$f.approve-tmp" "$f"
}

# Run a command, capturing stdout, stderr and exit code into OUT, ERR, CODE.
# The capture files are fixed per file and per nesting depth (a command that is itself a function
# calling run gets its own pair), read back without a cat: no mktemp, cat or rm per call.
RUN_DEPTH=0
run() {
  local o="$TEST_TMP/run$RUN_DEPTH.out" e="$TEST_TMP/run$RUN_DEPTH.err"
  RUN_DEPTH=$((RUN_DEPTH + 1))
  "$@" >"$o" 2>"$e"; CODE=$?
  RUN_DEPTH=$((RUN_DEPTH - 1))
  OUT="$(<"$o")"; ERR="$(<"$e")"
}

finish() {
  echo "${0##*/}: $PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ]
}
