# shellcheck shell=bash
# Shared setup for the replay-tool tests. Sourced by tests/replay/test-*.sh.
# The assertions, run() and the cleanup trap come from the Jira suite's helpers (sourced, not copied).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../jira" && pwd)/helpers.sh"

RT="$ROOT/tools/replay"
RFIX="$ROOT/tests/replay/fixtures"

# The tools never depend on a developer's replay data or a login.
unset ASDLC_REPLAY_HOME GH_TOKEN GITHUB_TOKEN GH_HOST
export GIT_TERMINAL_PROMPT=0

# A synthetic repo clock: each commit is one minute after the last; `days N` jumps N days ahead.
CLOCK=1700000000
stamp() { CLOCK=$((CLOCK + 60)); export GIT_AUTHOR_DATE="$CLOCK +0000" GIT_COMMITTER_DATE="$CLOCK +0000"; }
days() { CLOCK=$((CLOCK + $1 * 86400)); }
ci() { stamp; git add -A; git commit -q -m "$@"; }                       # ci <subject> [-m <body>]
merge_pr() { stamp; git merge -q --no-ff -m "$2" "$1"; }                 # merge_pr <branch> <subject>
squash_pr() { stamp; git merge -q --squash "$1" >/dev/null; git commit -q -m "$2"; }  # squash_pr <branch> <subject>
nlines() { awk -v n="$1" -v p="$2" 'BEGIN { for (i = 1; i <= n; i++) print p " " i }'; }   # nlines <n> <prefix>
edit() { sed "$2" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }                  # edit <file> <sed script>
head_sha() { git rev-parse HEAD; }
