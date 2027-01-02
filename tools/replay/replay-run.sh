#!/usr/bin/env bash
# replay-run.sh: replay escaped bugs through one review arm, blind, headless, with a cost cap (a maintainer tool, not part of either plugin).
#
# For each case the owner listed (--cases), it builds a BLIND CLONE of the PR (the PR head with its ancestry, the diff base as
# origin/HEAD, nothing later, no remote, no path back to the source), runs one arm with `claude -p` isolated from the user's
# settings, saves the report, scores it with replay-score.sh against every escape of that PR, and appends a line to results.jsonl.
# A paid run needs the owner's cases file: the script runs only the cases listed in it and records its sha256 in every result.
#
# Usage: replay-run.sh --repo <path> --candidates <file> --cases <file> --plugin-dir <dir> --model <m> [options]
#   --repo <path>         the repository the candidates were mined from (read only; never touched, never a remote of the clone)
#   --candidates <file>   escape-mine.sh output (schema.md)
#   --cases <file>        the owner's list: one case per line, "<fix-sha>[ <pr_merge-sha>] <arm>" (7 to 40 hex; # comments and blank
#                         lines ignored). The pr_merge is needed only when the fix is in two PRs. Required unless --dry-run.
#   --plugin-dir <dir>    the plugin under test: its .claude-plugin/plugin.json name must be asdlc for review-* arms, ovo for impact
#   --model <m>           the model to pin (required for a paid run: nothing is guessed)
#   --base-name <name>    the name given to the diff base in the clone, as origin/<name> (default main)
#   --cap <usd>           claude's --max-budget-usd for one run (default 5)
#   --total-cap <usd>     the most that results.jsonl may hold for one plugin_ref, pending lines included (default 50)
#   --timeout <s>         kill the run after this many seconds (default 900)
#   --also <dir>          impact arm only: an absolute directory passed through as --also (the owner keeps it blind)
#   --out <dir>           where runs go (default: <directory of --candidates>/runs); never inside a git work tree
#   --dry-run             resolve every case, print what would run (command line, settings, budget); spend and create nothing
#   --rerun               run a case again that results.jsonl already holds for this plugin version (refused without it)
#   --keep-clone          keep the blind clone (its path is printed) instead of removing it
#   Only for the +tests arms (README, "Tests arms"; the cases file is the owner's confirmation that the tests may run):
#   --test-env <file>     the owner's test settings: one line of NAME=template pairs (the plugin's TEST_ENV grammar; {suffix} recommended),
#                         outside any git work tree. Required for a +tests case. Its values are never printed.
#   --tests-env-unread-ok run a +tests case although no settings file of the PR reads the test env file (the tests would fall back
#                         to the project's own defaults, possibly a real database)
#   --dep <name>=<dir>    (repeatable) a dependency directory (node_modules, venv, .venv, ...) copied into the clone before the run:
#                         <dir> is absolute, exists, is outside every git work tree and outside the source, out and data directories;
#                         the copy is refused when it links or points back to the source (build it fresh from the lockfile)
#   --path <dir>          (repeatable) a clone-relative directory under a --dep name (for example .venv/bin) put first on the run's PATH
#   --allow <rule>        (repeatable) one more allow rule for the run: the test command alone, Bash(<command>) or Bash(<command>:*), for
#                         example "Bash(python -m pytest:*)" or "Bash(npm test:*)". The command starts with a test-runner shape (pytest,
#                         python -m pytest, .venv/bin/python -m pytest, npm test, go test, make test, ...); plain words only, no cd, no &&
#                         (Claude Code checks each part of a compound command on its own, and a cd into the clone needs no rule), no git,
#                         no path this tool denies; <clone> and <id> are filled in (README, "Tests arms")
# Arms: review-solo, review-council, review-auto (asdlc /asdlc:review-pr), impact (ovo /ovo:impact). review-solo+tests,
# review-council+tests and review-auto+tests add "--tests --tests-consent <the case's head sha>" to the command.
# Prints one line per case; results.jsonl in the out dir has the record (schema.md). --max-budget-usd can overshoot a little: the
# recorded cost is claude's total_cost_usd, or the cap when claude reports none.
#
# Exit codes: 0 every case ran (a run with no report counts), 1 a git, jq or run step failed (a failed blind-clone check stops with nothing spent) or a run failed systematically (no JSON, or an error before any turn: the rest is not run), 2 usage error or a refusal, 3 the budget refused a run, 130 interrupted (INT), 143 terminated (TERM).
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "$0")" && pwd -P)" || exit 1

usage() { sed -n '2,/^# Exit codes:/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
die() { echo "replay-run: $*" >&2; exit 2; }
fail() { echo "replay-run: $*" >&2; exit 1; }
need() { [ "$2" -ge 2 ] || die "$1 needs a value"; }
num() { case "$2" in ''|*[!0-9]*) die "$1 takes a whole number, not '$2'" ;; esac; }
usd() { [[ $2 =~ ^[0-9]+(\.[0-9]+)?$ ]] && [ "$(jq -n --argjson v "$2" '$v > 0')" = true ] || die "$1 takes a positive amount in USD, not '$2'"; }

REPO=""; CANDS=""; CASES=""; PLUGDIR=""; MODEL=""; BASENAME=main; CAP=5; TOTAL=50; TIMEOUT=900; ALSO=""; OUTARG=""; DRY=0; KEEP=0; RERUN=0
DEPS=(); PATHS=(); ALLOWS=(); TESTENV_FILE=""; UNREAD_OK=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --repo) need "$1" $#; REPO="$2"; shift 2 ;;
    --candidates) need "$1" $#; CANDS="$2"; shift 2 ;;
    --cases) need "$1" $#; CASES="$2"; shift 2 ;;
    --plugin-dir) need "$1" $#; PLUGDIR="$2"; shift 2 ;;
    --model) need "$1" $#; MODEL="$2"; shift 2 ;;
    --base-name) need "$1" $#; BASENAME="$2"; shift 2 ;;
    --cap) need "$1" $#; usd "$1" "$2"; CAP="$2"; shift 2 ;;
    --total-cap) need "$1" $#; usd "$1" "$2"; TOTAL="$2"; shift 2 ;;
    --timeout) need "$1" $#; num "$1" "$2"; [ "$2" -ge 1 ] || die "--timeout must be at least 1"; TIMEOUT="$2"; shift 2 ;;
    --also) need "$1" $#; ALSO="$2"; shift 2 ;;
    --out) need "$1" $#; OUTARG="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --keep-clone) KEEP=1; shift ;;
    --rerun) RERUN=1; shift ;;
    --dep) need "$1" $#; DEPS+=("$2"); shift 2 ;;
    --path) need "$1" $#; PATHS+=("$2"); shift 2 ;;
    --allow) need "$1" $#; ALLOWS+=("$2"); shift 2 ;;
    --test-env) need "$1" $#; TESTENV_FILE="$2"; shift 2 ;;
    --tests-env-unread-ok) UNREAD_OK=1; shift ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done
[ -n "$REPO" ] || { usage >&2; die "--repo is required"; }
[ -n "$CANDS" ] || die "--candidates is required"
[ -n "$PLUGDIR" ] || die "--plugin-dir is required"
[ -n "$CASES" ] || [ "$DRY" = 1 ] || die "--cases is required for a paid run: the owner lists what may run"
[ -n "$MODEL" ] || [ "$DRY" = 1 ] || die "--model is required for a paid run (pin the model; nothing is guessed)"
[[ $BASENAME =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || die "--base-name must be a plain branch name, not '$BASENAME'"
command -v jq >/dev/null || die "jq is required"
[ -d "$REPO" ] || die "--repo is not a directory: $REPO"
REPO_ARG="$REPO"; REPO="$(cd "$REPO" && pwd -P)"
[ -f "$CANDS" ] && [ -r "$CANDS" ] || die "cannot read the candidate file: $CANDS"
CANDS="$(cd "$(dirname "$CANDS")" && pwd -P)/$(basename "$CANDS")"
jq -e -s 'all(.[]; type == "object" and (.fix | type) == "string" and (.pr_merge | type) == "string")' "$CANDS" >/dev/null 2>&1 || die "the candidate file is not candidate JSON Lines: $CANDS"
if [ -n "$CASES" ]; then
  [ -f "$CASES" ] && [ -r "$CASES" ] || die "cannot read the cases file: $CASES"
  CASES="$(cd "$(dirname "$CASES")" && pwd -P)/$(basename "$CASES")"
fi
[ -d "$PLUGDIR" ] || die "--plugin-dir is not a directory: $PLUGDIR"
PLUGDIR="$(cd "$PLUGDIR" && pwd -P)"
PLUGNAME="$(jq -r '.name // empty' "$PLUGDIR/.claude-plugin/plugin.json" 2>/dev/null)" || PLUGNAME=""
[ -n "$PLUGNAME" ] || die "no .claude-plugin/plugin.json with a name under $PLUGDIR"
if [ -n "$ALSO" ]; then
  case "$ALSO" in /*) ;; *) die "--also must be an absolute directory" ;; esac
  [ -d "$ALSO" ] || die "--also is not a directory: $ALSO"
  ALSO="$(cd "$ALSO" && pwd -P)"
  case "$ALSO/" in "$REPO"/*|"$REPO/") die "--also must not be the source repository" ;; esac
  case "$REPO/" in "$ALSO"/*) die "--also must not contain the source repository" ;; esac
fi

# The harness's own git calls: the one hardening in git-harden.sh (no user or system config, no program the repository names, no
# locks, no prompts). It is applied per command and never exported, so the claude child does not inherit any of it.
# shellcheck source=git-harden.sh
. "$HERE/git-harden.sh"
g() { gh_git "$@"; }  # g <dir> <git args>
# The +tests arms' own functions (options, --allow rules, dependency copy and scans, clone preparation, names, record): tests-arm.sh.
# shellcheck source=tests-arm.sh
. "$HERE/tests-arm.sh"
g "$REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not a git work tree: $REPO"

sha256f() {  # <file>
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi
}
in_work_tree() {  # <path>: 0 when the path (or its nearest existing parent) is inside a git work tree
  local p="$1"
  while [ ! -d "$p" ]; do p="$(dirname "$p")"; done
  [ "$(g "$p" rev-parse --is-inside-work-tree 2>/dev/null || true)" = true ]
}
ensure_dir() {  # <dir>: a directory of ours, never a link; created 0700
  if [ -L "$1" ]; then die "refusing a symlink: $1"; fi
  if [ -e "$1" ]; then
    [ -d "$1" ] || die "not a directory: $1"
    [ -O "$1" ] || die "not owned by you: $1"
    chmod 700 "$1" || die "cannot set 0700 on $1"
  else
    mkdir "$1" || die "cannot create $1"
  fi
}

# ---- the out directory (named now; created only for a real run) ------------------------------
if [ -n "$OUTARG" ]; then OUT="$OUTARG"; else OUT="$(dirname "$CANDS")/runs"; fi
case "$OUT" in /*) ;; *) OUT="$(pwd -P)/$OUT" ;; esac
in_work_tree "$OUT" && die "the out directory must not be inside a git work tree: $OUT (use --out)"
[ -d "$(dirname "$OUT")" ] || die "no such directory: $(dirname "$OUT")"
RES="$OUT/results.jsonl"
if [ "$DRY" = 1 ] && [ -d "$OUT" ] && [ ! -L "$OUT" ]; then OUT="$(cd "$OUT" && pwd -P)"; RES="$OUT/results.jsonl"; fi
if [ -L "$OUT" ]; then die "refusing a symlink: $OUT"; fi
case "$PLUGDIR/" in "$REPO"/*|"$OUT"/*) die "--plugin-dir must not be inside the source repository or the out directory (the run would be denied its own scripts): $PLUGDIR" ;; esac

# ---- the plugin and its ref ------------------------------------------------------------------
# The budget is per release: the plugin.json version, so editing the plugin directory does not open a new budget.
PREF="$(jq -r '.version // empty' "$PLUGDIR/.claude-plugin/plugin.json" 2>/dev/null)" || PREF=""
[ -n "$PREF" ] || PREF="unknown"

is_tests() { case "$1" in *+tests) return 0 ;; esac; return 1; }   # <arm>: a +tests arm
arm_ok() {  # <arm>: a known arm that matches the plugin; only a review arm may carry +tests
  case "${1%+tests}" in
    review-solo|review-council|review-auto) [ "$PLUGNAME" = asdlc ] ;;
    impact) [ "$PLUGNAME" = ovo ] && ! is_tests "$1" ;;
    *) return 1 ;;
  esac
}
arm_cmd() { case "$1" in impact) echo "$PLUGDIR/commands/impact.md" ;; *) echo "$PLUGDIR/commands/review-pr.md" ;; esac; }

# ---- cases: every line resolved before anything is spent ---------------------------------------
WORK="$(mktemp -d)" || fail "cannot make a temporary directory"
WORK="$(cd "$WORK" && pwd -P)"
CLONE=""; WDPID=""; CHPID=""; LOCKED=0; SYSFAIL=0; LOCK="$OUT/.budget.lock"
# Stop the claude run and everything it started: the whole process group (it leads its own), TERM, a short grace, then KILL.
stop_group() {  # <pgid>
  local n=0
  kill -TERM -- "-$1" 2>/dev/null || return 0
  while [ "$n" -lt 10 ] && kill -0 -- "-$1" 2>/dev/null; do sleep 0.2; n=$((n + 1)); done
  kill -KILL -- "-$1" 2>/dev/null || true
}
cleanup() {
  local rc=$?
  if [ -n "$CHPID" ]; then stop_group "$CHPID"; wait "$CHPID" 2>/dev/null || true; fi
  [ -z "$WDPID" ] || kill "$WDPID" 2>/dev/null || true
  if [ "$LOCKED" = 1 ]; then rm -rf "$LOCK"; fi
  if [ "$KEEP" = 1 ] && [ -n "$CLONE" ] && [ -d "$CLONE" ]; then
    echo "kept: $WORK/clone-* (the rest is removed)" >&2
    find "$WORK" -mindepth 1 -maxdepth 1 ! -name "clone-*" -exec rm -rf {} + 2>/dev/null || true
  else rm -rf "$WORK"; fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
in_work_tree "$WORK" && die "the temporary directory is inside a git work tree: $WORK (set TMPDIR elsewhere)"
case "$WORK/" in "$OUT"/*|"$REPO"/*|"${ASDLC_REPLAY_HOME:-/nonexistent}"/*|"${HOME:-/nonexistent}/.asdlc"/*) die "the temporary directory is inside the data or source directory: $WORK" ;; esac

N=0; C_FIX=(); C_PM=(); C_ARM=(); C_HEAD=(); C_BASE=(); C_NPAR=(); C_PR=(); C_ESC=()
resolve() {  # <fix> <pm or ""> <arm or "">: appends a case
  local fix="$1" pm="$2" arm="$3" lines pms fixes cf cpm par line
  lines="$(jq -c --arg f "$fix" --arg p "$pm" 'select((.fix | startswith($f)) and ($p == "" or (.pr_merge | startswith($p))))' "$CANDS")" || fail "jq failed on $CANDS"
  [ -n "$lines" ] || die "case $fix${pm:+ $pm}: no such escape in the candidate file"
  pms="$(printf '%s\n' "$lines" | jq -r '.pr_merge' | sort -u)"
  [ "$(printf '%s\n' "$pms" | wc -l | tr -d ' ')" = 1 ] || die "case $fix: the fix is in more than one PR; add the pr_merge sha to the line"
  fixes="$(printf '%s\n' "$lines" | jq -r '.fix' | sort -u)"
  [ "$(printf '%s\n' "$fixes" | wc -l | tr -d ' ')" = 1 ] || die "case $fix: the sha is the start of more than one fix; give more of it"
  cf="$fixes"; cpm="$pms"
  par="$(g "$REPO" rev-list --parents -n 1 "$cpm" 2>/dev/null)" || die "case $fix: the PR commit $cpm is not in $REPO"
  set -- $par
  shift
  case $# in
    1) C_HEAD[$N]="$cpm"; C_BASE[$N]="$1" ;;
    2) C_HEAD[$N]="$2"; C_BASE[$N]="$(g "$REPO" merge-base "$1" "$2" 2>/dev/null)" || die "case $fix: no merge base for $cpm" ;;
    *) die "case $fix: $cpm has $# parents (an octopus merge); not a PR shape this tool reads" ;;
  esac
  C_NPAR[$N]=$#
  C_FIX[$N]="$cf"; C_PM[$N]="$cpm"; C_ARM[$N]="$arm"
  C_PR[$N]="$(printf '%s\n' "$lines" | jq -r -s '.[0].pr // empty')"
  C_ESC[$N]="$WORK/escapes-$N.jsonl"
  jq -c --arg p "$cpm" 'select(.pr_merge == $p)' "$CANDS" > "${C_ESC[$N]}" || fail "jq failed on $CANDS"
  N=$((N + 1))
}
if [ -n "$CASES" ]; then
  ln=0
  while IFS= read -r line || [ -n "$line" ]; do
    ln=$((ln + 1))
    line="${line%%#*}"
    set -- $line
    [ $# -gt 0 ] || continue
    if [ $# = 2 ]; then cfix="$1"; cpm=""; carm="$2"; elif [ $# = 3 ]; then cfix="$1"; cpm="$2"; carm="$3"; else die "$CASES line $ln: want '<fix-sha>[ <pr_merge-sha>] <arm>'"; fi
    [[ $cfix =~ ^[0-9a-f]{7,40}$ ]] || die "$CASES line $ln: '$cfix' is not a sha (7 to 40 lowercase hex)"
    [ -z "$cpm" ] || [[ $cpm =~ ^[0-9a-f]{7,40}$ ]] || die "$CASES line $ln: '$cpm' is not a sha"
    arm_ok "$carm" || die "$CASES line $ln: arm '$carm' is unknown, or does not match the plugin under --plugin-dir ($PLUGNAME)"
    [ -f "$(arm_cmd "$carm")" ] || die "no command file for the arm: $(arm_cmd "$carm")"
    resolve "$cfix" "$cpm" "$carm"
  done < "$CASES"
  [ "$N" -gt 0 ] || die "the cases file lists no case: $CASES"
else
  # dry run without a cases file: show how every candidate resolves, no arm
  while IFS="$(printf '\t')" read -r cfix cpm; do resolve "$cfix" "$cpm" ""; done < <(jq -r '[.fix, .pr_merge] | @tsv' "$CANDS" | sort -u)
  [ "$N" -gt 0 ] || die "no candidate in $CANDS"
fi
CASES_SHA=""; [ -z "$CASES" ] || CASES_SHA="$(sha256f "$CASES")"
if [ "$DRY" = 0 ]; then
  ensure_dir "$OUT"; OUT="$(cd "$OUT" && pwd -P)"; RES="$OUT/results.jsonl"; LOCK="$OUT/.budget.lock"
  [ ! -L "$RES" ] || die "refusing a symlink: $RES"
  { [ ! -e "$RES" ] || [ -f "$RES" ]; } || die "results.jsonl is not a regular file: $RES"
  case "$PLUGDIR/" in "$OUT"/*) die "--plugin-dir must not be inside the out directory: $PLUGDIR" ;; esac
  # a case already recorded for this plugin version is not paid for twice by accident
  if [ "$RERUN" = 0 ] && [ -f "$RES" ]; then
    i=0
    while [ "$i" -lt "$N" ]; do
      [ "$(jq -s -r --arg r "$PREF" --arg f "${C_FIX[$i]}" --arg a "${C_ARM[$i]}" '[.[] | select(.plugin_ref == $r and .fix == $f and .arm == $a)] | length' "$RES")" = 0 ] ||
        die "case ${C_FIX[$i]:0:10} ${C_ARM[$i]} is already in $RES for plugin version $PREF (--rerun runs it again)"
      i=$((i + 1))
    done
  fi
fi

# ---- the tests arms: options checked now, before anything is spent ---------------------------------
# A +tests case runs the review's own tests (review-tests.sh) in trees inside the clone (tests-arm.sh). The plugin's own functions are
# sourced from --plugin-dir in a subshell, never copied. Only the owner's cases file says which cases get `--tests --tests-consent`.
tests_check_options

# ---- isolation: the settings file, the environment, the command line --------------------------
# --setting-sources takes a comma-separated list of user, project and local; the empty value names none of them, so no
# user, project or local settings file is read and only --settings (below) applies.
# Permissions are allow-only: in headless -p mode a tool use that no allow rule matches is denied, so nothing is granted that is not
# listed. Reads are limited to the clone and the plugin directory (and --also for the impact arm). Grep and Glob are not granted: that
# Claude Code scopes them by Read path rules is not confirmed here, so a reviewer uses Read and git (git ls-files, git grep is not allowed).
case_id() { printf 'rr-%s' "${1:0:10}"; }  # the review id a case runs under: review-pr.md's plans/pr-review-<id>.md is the contract
sub_root() {  # <entry>: ${CLAUDE_PLUGIN_ROOT} replaced by the plugin directory (no awk or sed: a path may hold & or \)
  local s="$1" out="" key='${CLAUDE_PLUGIN_ROOT}'
  while [[ $s == *"$key"* ]]; do out="$out${s%%"$key"*}$PLUGDIR"; s="${s#*"$key"}"; done
  printf '%s' "$out$s"
}
parse_allow() {  # <arm>: the arm command's allowed-tools entries, one per line; a message and status 1 when they cannot be trusted
  local cmdf e n=0 o c
  cmdf="$(arm_cmd "$1")"
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    n=$((n + 1))
    o="$(printf '%s' "$e" | tr -cd '(' | wc -c | tr -d ' ')"; c="$(printf '%s' "$e" | tr -cd ')' | wc -c | tr -d ' ')"
    if [ "$o" != "$c" ] || { [ "$o" -gt 0 ] && [ "${e%)}" = "$e" ]; }; then
      echo "replay-run: $cmdf: an allowed-tools entry has unbalanced parentheses (a comma inside a rule, or a wrapped line?): $e" >&2; return 1
    fi
    # a bare tool name grants it everywhere; the reads and writes are scoped below, so these are not passed on
    case "$e" in Read|Grep|Glob|Edit|Write|NotebookEdit|Bash|WebFetch|WebSearch) continue ;; esac
    sub_root "$e"; printf '\n'
  done < <(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit }
    /^allowed-tools:/ { sub(/^allowed-tools: */, ""); n = split($0, a, /, */); for (i = 1; i <= n; i++) print a[i] }' "$cmdf")
  [ "$n" -gt 0 ] || { echo "replay-run: $cmdf: no allowed-tools entry could be read from its front matter; the run would have no tools" >&2; return 1; }
}
build_settings() {  # <clone path> <arm> <fix>: the settings JSON on stdout
  local clone="$1" arm="$2" fix="$3" allow also="" tests=false gitc='[]' more='[]' tid="" trd r sub t
  [ "$arm" != impact ] || also="$ALSO"
  allow="$(parse_allow "$arm")" || exit 2
  allow="$(printf '%s\n' "$allow" | jq -R 'select(length > 0)' | jq -s -c .)"
  local denyp=("$REPO" "$OUT" "$CANDS")
  [ -z "$CASES" ] || denyp+=("$CASES")
  [ -z "${ASDLC_REPLAY_HOME-}" ] || denyp+=("$ASDLC_REPLAY_HOME")
  [ -z "${HOME-}" ] || denyp+=("${HOME%/}/.asdlc" "${HOME%/}/.claude")
  if is_tests "$arm"; then
    # a +tests run reads the two review trees with git -C: exactly those two paths, diff and rev-parse only (the denies stay for every other -C)
    tests=true; tid="$(case_id "$fix")"; trd="$clone/.worktrees/review-$tid"
    gitc="$(for t in "$trd" "$trd-base"; do for sub in diff rev-parse; do printf "Bash(git -C '%s' %s:*)\n" "$t" "$sub"; done; done | jq -R . | jq -s -c .)"
    more="$(for r in ${ALLOWS[@]+"${ALLOWS[@]}"}; do r="${r//<clone>/$clone}"; printf '%s\n' "${r//<id>/$tid}"; done | jq -R 'select(length > 0)' | jq -s -c .)"
    [ -z "$TESTENV_FILE" ] || denyp+=("$TESTENV_FILE")
  fi
  printf '%s\n' "${denyp[@]}" | jq -R . | jq -s -c --arg clone "$clone" --arg plug "$PLUGDIR" --arg also "$also" --arg tid "$tid" --argjson cmd "$allow" --argjson tests "$tests" --argjson gitc "$gitc" --argjson more "$more" '
    . as $deny
    | ["diff", "log", "show", "rev-parse", "merge-base", "ls-files", "blame", "status"] as $gitsub
    | { permissions: {
          allow: (["Read(/\($clone)/**)", "Read(/\($plug)/**)"] + (if $also == "" then [] else ["Read(/\($also)/**)"] end)
                  + (if $tests then ["Edit(/\($clone)/plans/**)", "Write(/\($clone)/plans/**)"] else ["Edit(/\($clone)/**)", "Write(/\($clone)/**)"] end) + [$gitsub[] | "Bash(git \(.):*)"] + $cmd + $gitc + $more),
          deny: ((["Bash(git fetch:*)", "Bash(git remote:*)", "Bash(git clone:*)", "Bash(git push:*)", "Bash(git pull:*)", "Bash(git config:*)", "Bash(gh:*)",
                  "Bash(curl:*)", "Bash(wget:*)", "WebFetch", "WebSearch",
                  "Edit(/\($clone)/.git)", "Edit(/\($clone)/.git/**)", "Write(/\($clone)/.git)", "Write(/\($clone)/.git/**)",
                  "Bash(git -C:*)", "Bash(git -c:*)", "Bash(git --git-dir*)", "Bash(git --work-tree*)", "Bash(git --exec-path*)", "Bash(git --no-index*)"]
                  | if $tests then map(select(. != "Bash(git -C:*)")) else . end)
                 + [$gitsub[] as $s | ("--no-index", "--output", "--ext-diff", "--contents", "--git-dir", "--work-tree", "--exec-path", "--ignore-revs-file", "-O", "--orderfile") as $fl | "Bash(git \($s) *\($fl)*)"]
                 + [$deny[] | ("Read(/\(.))", "Read(/\(.)/**)", "Edit(/\(.))", "Edit(/\(.)/**)", "Write(/\(.)/**)", "Bash(*\(.)*)")]
                 + (if $tests then [("diff", "rev-parse") as $s | ("--no-index", "--output", "--ext-diff", "--contents", "--git-dir", "--work-tree", "--exec-path", "--ignore-revs-file", "-O", "--orderfile") as $fl | "Bash(git -C *\($s) *\($fl)*)"]
                     + ["AskUserQuestion", "Read(/\($clone)/.asdlc/test.env)", "Read(/\($clone)/.worktrees/*/.asdlc/test.env)", "Read(/\($clone)/.worktrees/*/.asdlc/.test.env.tmp.*)",
                        "Read(/\($clone)/.worktrees/review-\($tid)/.asdlc/test.env)", "Read(/\($clone)/.worktrees/review-\($tid)-base/.asdlc/test.env)"] else [] end)) } }'
}
# Nothing is inherited: claude runs in a clean environment of exactly these variables (env -i), so GIT_DIR, GIT_OBJECT_DIRECTORY, cloud
# keys and tokens never reach it. Authentication therefore has to come from the CLI's own login (the files under HOME); an API key
# or CLAUDE_CODE_OAUTH_TOKEN in the caller's environment is not passed on.
CHILD_ENV_NAMES="PATH HOME USER LOGNAME TMPDIR LANG TERM SHELL"
# env -i drops PATH before it looks the program up (BSD env), so the program is named by its full path.
CLAUDE_BIN="$(command -v claude 2>/dev/null || true)"; [ -n "$CLAUDE_BIN" ] || CLAUDE_BIN=claude
build_argv() {  # <arm> <fix> <settings file> <case index>: ARGV is the whole command
  local arm="$1" fix="$2" sf="$3" ci="$4" prompt v ev=() val pp="" d conf="" confv=() base="${1%+tests}"
  local id; id="$(case_id "$fix")"
  case "$base" in
    review-solo) prompt="/asdlc:review-pr pr origin/$BASENAME --solo --id $id" ;;
    review-council) prompt="/asdlc:review-pr pr origin/$BASENAME --council --id $id" ;;
    review-auto) prompt="/asdlc:review-pr pr origin/$BASENAME --id $id" ;;
    impact) prompt="/ovo:impact --base origin/$BASENAME"; [ -z "$ALSO" ] || prompt="$prompt --also $ALSO" ;;
  esac
  if is_tests "$arm"; then
    # the consent is the case's own head sha (the owner's cases file is the confirmation); the config lives outside the clone
    prompt="$prompt --tests --tests-consent ${C_HEAD[$ci]}"
    conf="$(tests_conf_path "$ci")"
    confv=("ASDLC_JIRA_CONF=$conf")
    for d in ${PATHS[@]+"${PATHS[@]}"}; do pp="$pp${pp:+:}${CLONE:-<clone>}/$d"; done
  fi
  for v in $CHILD_ENV_NAMES; do
    [ -z "${!v+x}" ] || { val="${!v}"; if [ "$v" = PATH ] && [ -n "$pp" ]; then val="$pp:$val"; fi; ev+=("$v=$val"); }
  done
  ARGV=(env -i "${ev[@]}" ENABLE_CLAUDEAI_MCP_SERVERS=false ASDLC_LEDGER=0 ${confv[@]+"${confv[@]}"} GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
    "$CLAUDE_BIN" -p "$prompt" --plugin-dir "$PLUGDIR" --setting-sources "" --settings "$sf" --strict-mcp-config --mcp-config '{"mcpServers":{}}'
    --model "${MODEL:-<model>}" --output-format json --max-budget-usd "$CAP" --no-session-persistence)
}

i=0
while [ "$i" -lt "$N" ]; do
  [ -z "${C_ARM[$i]}" ] || parse_allow "${C_ARM[$i]}" >/dev/null || exit 2
  i=$((i + 1))
done

# ---- the budget -------------------------------------------------------------------------------
jq_sum() {  # prints "<spent> <pending>" for this plugin_ref
  if [ -f "$RES" ]; then
    jq -s -r --arg r "$PREF" '[.[] | select(.plugin_ref == $r)] | "\(map(select(.status != "pending") | .cost_usd // 0) | add // 0) \(map(select(.status == "pending") | .cost_usd // 0) | add // 0)"' "$RES" || fail "cannot read $RES"
  else echo "0 0"; fi
}
budget_line() {  # <spent> <pending>: the state in words
  jq -n -r --argjson s "$1" --argjson p "$2" --argjson c "$CAP" --argjson t "$TOTAL" --arg r "$PREF" \
    '"budget \($r): spent \($s) + pending \($p) of \($t) USD; this run needs \($c); left \(($t - $s - $p) * 100 | round / 100)"'
}
over_budget() { [ "$(jq -n --argjson s "$1" --argjson p "$2" --argjson c "$CAP" --argjson t "$TOTAL" '($s + $p + $c) > $t')" = true ]; }
lock() {
  local n=0 p tries="${ASDLC_REPLAY_LOCK_TRIES:-50}"
  while ! mkdir "$LOCK" 2>/dev/null; do
    p="$(cat "$LOCK/pid" 2>/dev/null || true)"
    if [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; then rm -rf "$LOCK"; continue; fi
    n=$((n + 1)); [ "$n" -le "$tries" ] || die "the budget lock is held ($LOCK); remove it if no replay-run is running"
    sleep 0.2
  done
  LOCKED=1; echo $$ > "$LOCK/pid"
}
unlock() { rm -rf "$LOCK"; LOCKED=0; }

# ---- dry run ------------------------------------------------------------------------------------
if [ "$DRY" = 1 ]; then
  echo "dry run: nothing is spent or created"
  echo "plugin: $PLUGNAME ($PREF) at $PLUGDIR"
  [ -z "$CASES" ] || echo "cases: $CASES sha256 $CASES_SHA"
  sums="$(jq_sum)"; read -r sp pe <<<"$sums"
  budget_line "$sp" "$pe"
  i=0
  while [ "$i" -lt "$N" ]; do
    echo "case: fix ${C_FIX[$i]} pr_merge ${C_PM[$i]} pr ${C_PR[$i]:--} arm ${C_ARM[$i]:--} head ${C_HEAD[$i]} base ${C_BASE[$i]} parents ${C_NPAR[$i]} escapes $(wc -l < "${C_ESC[$i]}" | tr -d ' ')"
    if [ -n "${C_ARM[$i]}" ]; then
      build_argv "${C_ARM[$i]}" "${C_FIX[$i]}" "<run dir>/settings.json" "$i"
      printf 'command: (cd <clone> &&'; printf ' %q' "${ARGV[@]}"; printf ' < /dev/null)\n'
      echo "settings: $(build_settings "<clone>" "${C_ARM[$i]}" "${C_FIX[$i]}")"
      if is_tests "${C_ARM[$i]}"; then
        echo "tests: consent for the head ${C_HEAD[$i]} (the cases file is the owner's confirmation)"
        echo "tests: test env $TESTENV_FILE: names ${TEST_NAMES:-none} (values are not shown)"
        echo "tests: dependencies copied into the clone: ${DEP_NAME[*]-none}; PATH first: ${PATHS[*]-none}"
        echo "tests: config <work>/jira-$i.conf outside the clone (the head's .asdlc/jira.conf if it tracks one, then TEST_ENV and WORKTREE_LINKS)"
        echo "tests: the check that a settings file of the PR reads the test env runs in the real run$([ "$UNREAD_OK" = 0 ] || echo ' (--tests-env-unread-ok: a refusal is overridden)')"
        tests_print "$(case_id "${C_FIX[$i]}")"
      fi
    fi
    i=$((i + 1))
  done
  exit 0
fi
command -v claude >/dev/null 2>&1 || die "claude is not on the PATH"

# ---- one case -----------------------------------------------------------------------------------
# Test seam: ASDLC_REPLAY_TEST_TAMPER=<name> spoils the freshly built clone so a test can see each check fire. Unset in real use.
tamper_clone() {  # <index>
  local i="$1" fx tree c
  case "${ASDLC_REPLAY_TEST_TAMPER-}" in
    '') return 0 ;;
    alternates) mkdir -p "$CLONE/.git/objects/info"; echo "$REPO/.git/objects" > "$CLONE/.git/objects/info/alternates" ;;
    fix) fx="$(jq -r '.fix' "${C_ESC[$i]}" | sed -n 1p)"; g "$CLONE" fetch -q --no-tags --no-write-fetch-head "$REPO" "$fx" ;;
    merge) g "$CLONE" fetch -q --no-tags --no-write-fetch-head "$REPO" "${C_PM[$i]}" ;;
    unrelated-base)
      tree="$(g "$CLONE" mktree)"
      c="$(g "$CLONE" -c user.name=t -c user.email=t@t commit-tree "$tree" -m x)"; g "$CLONE" update-ref "refs/remotes/origin/$BASENAME" "$c" ;;
    extra-commit)
      tree="$(g "$CLONE" mktree)"
      c="$(g "$CLONE" -c user.name=t -c user.email=t@t commit-tree "$tree" -m x)"; g "$CLONE" update-ref refs/heads/extra "$c" ;;
    extra-ref) g "$CLONE" update-ref refs/heads/extra refs/heads/pr ;;
    remote) g "$CLONE" config remote.x.url /nowhere ;;
    source-path) printf '%s\n' "$REPO" > "$CLONE/.git/note" ;;
    *) fail "unknown ASDLC_REPLAY_TEST_TAMPER: ${ASDLC_REPLAY_TEST_TAMPER}" ;;
  esac
}
verify_clone() {  # <index>: the blind-clone checks; a message and status 1 when one fails (used before the run and again after it)
  local i="$1" f p
  [ ! -e "$CLONE/.git/objects/info/alternates" ] || fail "blind clone check: the clone has an alternates file (a path back to other objects)"
  while IFS= read -r f; do
    if g "$CLONE" cat-file -e "$f^{commit}" 2>/dev/null; then fail "blind clone check: the fix $f is in the clone"; fi
  done < <(jq -r '.fix' "${C_ESC[$i]}")
  if [ "${C_NPAR[$i]}" = 2 ] && g "$CLONE" cat-file -e "${C_PM[$i]}^{commit}" 2>/dev/null; then fail "blind clone check: the merge commit is in the clone"; fi
  [ -n "$(g "$CLONE" merge-base refs/heads/pr "refs/remotes/origin/$BASENAME" 2>/dev/null || true)" ] || fail "blind clone check: no merge base with the diff base"
  [ -z "$(g "$CLONE" rev-list --all --not refs/heads/pr)" ] || fail "blind clone check: a commit outside the PR head is reachable"
  [ "$(g "$CLONE" for-each-ref --format='%(refname)' | sort | tr '\n' ' ')" = "refs/heads/pr refs/remotes/origin/HEAD refs/remotes/origin/$BASENAME " ] || fail "blind clone check: unexpected refs"
  [ -z "$(g "$CLONE" config --get-regexp '^remote\.' 2>/dev/null || true)" ] || fail "blind clone check: the clone has a remote"
  for p in "$REPO" "$REPO_ARG"; do
    if grep -rlF -e "$p" "$CLONE/.git" >/dev/null 2>&1; then fail "blind clone check: the source path is written under .git"; fi
  done
  return 0
}
git_state() {  # what the run could plant under .git that git reads or runs: one text, compared before and after the run
  local f n
  ( cd "$CLONE/.git" || exit 0
    find info hooks ! -type d 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      if [ -L "$f" ]; then echo "link $f"; else echo "file $f $(cksum < "$f")"; fi
    done
    for n in commondir config.worktree objects/info/alternates objects/info/http-alternates; do
      if [ -e "$n" ] || [ -L "$n" ]; then echo "present $n"; fi
    done
    echo "config:"; cat config 2>/dev/null )
}
sanitize_clone() {  # the run could write under .git: whatever git would read or run from there is reset before the harness touches the clone
  printf '[core]\n\trepositoryformatversion = 0\n\tfilemode = true\n\tbare = false\n' > "$CLONE/.git/config"
  rm -rf "$CLONE/.git/hooks" "$CLONE/.git/info" "$CLONE/.git/config.worktree" "$CLONE/.git/objects/info/alternates" "$CLONE/.git/objects/info/http-alternates" \
    "$CLONE/.git/commondir" "$CLONE/.git/FETCH_HEAD"
}
make_clone() {  # <index>: the blind clone in $CLONE, verified; status 1 and a message when any check fails
  local i="$1" head="${C_HEAD[$1]}" base="${C_BASE[$1]}"
  CLONE="$WORK/clone-$i"; mkdir "$CLONE"
  g "$CLONE" -c init.defaultBranch=unborn init -q . 2>/dev/null || fail "git init failed"
  rm -rf "$CLONE/.git/hooks"
  g "$CLONE" config core.logAllRefUpdates false
  g "$CLONE" -c protocol.version=2 -c core.logAllRefUpdates=false fetch -q --no-tags --no-write-fetch-head "$REPO" "$head:refs/heads/pr" || fail "cannot fetch the PR head $head from the source"
  g "$CLONE" update-ref "refs/remotes/origin/$BASENAME" "$base" || fail "cannot set the base ref"
  g "$CLONE" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$BASENAME" || fail "cannot set origin/HEAD"
  g "$CLONE" symbolic-ref HEAD refs/heads/pr
  g "$CLONE" reset -q --hard refs/heads/pr || fail "cannot check out the PR head"
  rm -rf "$CLONE/.git/FETCH_HEAD" "$CLONE/.git/logs"
  tamper_clone "$i"
  verify_clone "$i"   # before spending a cent
}

record_result() {  # <run name> <result json>: replaces the pending line of the run
  lock
  jq -c --arg r "$1" 'select(.run != $r or .status != "pending")' "$RES" > "$RES.tmp.$$" 2>/dev/null || { rm -f "$RES.tmp.$$"; unlock; fail "cannot rewrite $RES"; }
  printf '%s\n' "$2" >> "$RES.tmp.$$"
  mv "$RES.tmp.$$" "$RES"
  unlock
}

run_case() {  # <index>
  local i="$1" arm="${C_ARM[$1]}" fix="${C_FIX[$1]}" short pr utc run rundir cnt=0 sp pe sf start rc=0 tmo wall tampered GIT_STATE_BEFORE
  short="${fix:0:10}"; pr="${C_PR[$i]}"
  make_clone "$i"
  if is_tests "$arm"; then tests_prepare "$i"; fi
  # the budget: check, then record a pending line costed at the cap
  utc="$(date -u +%Y%m%dT%H%M%SZ)"; run="${pr:-nopr}-$short-$arm-$utc"
  while ! mkdir "$OUT/$run" 2>/dev/null; do cnt=$((cnt + 1)); run="${pr:-nopr}-$short-$arm-$utc-$cnt"; [ "$cnt" -lt 100 ] || fail "cannot make a run directory under $OUT"; done
  rundir="$OUT/$run"
  lock
  sums="$(jq_sum)"; read -r sp pe <<<"$sums"
  if over_budget "$sp" "$pe"; then
    unlock; rmdir "$rundir" 2>/dev/null || true
    echo "replay-run: the budget refuses this run: $(budget_line "$sp" "$pe")" >&2
    exit 3
  fi
  jq -n -c --arg r "$run" --arg pref "$PREF" --arg arm "$arm" --arg fix "$fix" --argjson c "$CAP" \
    '{v: 1, status: "pending", run: $r, plugin_ref: $pref, arm: $arm, fix: $fix, cost_usd: $c}' >> "$RES"
  unlock
  # run
  sf="$rundir/settings.json"
  build_settings "$CLONE" "$arm" "$fix" > "$sf"
  build_argv "$arm" "$fix" "$sf" "$i"
  GIT_STATE_BEFORE="$(git_state)"
  start=$SECONDS
  # job control for this one launch: claude leads its own process group, so the timeout and the cleanup can stop everything it started
  set -m
  (trap - EXIT; cd "$CLONE" && exec "${ARGV[@]}" < /dev/null > "$rundir/claude.json" 2> "$rundir/claude.err") &
  CHPID=$!
  set +m
  (
    trap - EXIT
    sleep "$TIMEOUT" & sp2=$!
    trap 'kill "$sp2" 2>/dev/null; exit 0' TERM
    wait "$sp2" || true
    : > "$rundir/.timed-out"
    kill -TERM -- "-$CHPID" 2>/dev/null || true
    sleep 2
    kill -KILL -- "-$CHPID" 2>/dev/null || true
  ) &
  WDPID=$!
  wait "$CHPID" || rc=$?
  kill "$WDPID" 2>/dev/null || true; wait "$WDPID" 2>/dev/null || true
  kill -KILL -- "-$CHPID" 2>/dev/null || true   # whatever the run left behind in its group
  CHPID=""; WDPID=""
  wall=$((SECONDS - start)); tmo=false; [ ! -e "$rundir/.timed-out" ] || tmo=true; rm -f "$rundir/.timed-out"
  # the run could write under .git: reset what git reads or runs from there, and re-verify, before the harness runs git on the clone
  # a run that changed any of it is tainted: it is still reset, but not scored
  tampered=false; [ "$(git_state)" = "$GIT_STATE_BEFORE" ] || tampered=true
  sanitize_clone
  verify_clone "$i"
  collect "$i" "$run" "$rundir" "$rc" "$tmo" "$wall" "$short" "$tampered"
}

collect() {  # <i> <run> <rundir> <exit> <timed_out> <wall> <short> <tampered>
  local i="$1" run="$2" rundir="$3" rc="$4" tmo="$5" wall="$6" short="$7" tampered="$8" arm="${C_ARM[$1]}" id report="" dirty=false jstat
  local cost subtype iserr turns models sc verdict best tj=null n
  id="$(case_id "${C_FIX[$i]}")"
  mkdir "$rundir/report"
  if [ "$arm" = impact ]; then
    local n=0 f
    if [ -d "$CLONE/.ovo" ] && [ ! -L "$CLONE/.ovo" ]; then
      while IFS= read -r f; do n=$((n + 1)); report="$f"; done < <(find "$CLONE/.ovo/impact" -mindepth 2 -maxdepth 2 -name impact.md -type f 2>/dev/null)
      [ "$n" = 1 ] || report=""
      copy_tree "$CLONE" ".ovo" "$rundir/report"
    fi
  else
    if [ -d "$CLONE/plans" ] && [ ! -L "$CLONE/plans" ]; then
      # a link at plans or at the report would make the scorer read outside the clone
      { [ ! -f "$CLONE/plans/pr-review-$id.md" ] || [ -L "$CLONE/plans/pr-review-$id.md" ]; } || report="$CLONE/plans/pr-review-$id.md"
      copy_glob "$CLONE" "plans" "pr-review-$id*.md" "$rundir/report"
      [ ! -d "$CLONE/plans/$id" ] || copy_tree "$CLONE" "plans/$id" "$rundir/report"
    fi
  fi
  # dirty: anything the run left that the arm does not write by design
  local skip=()
  if is_tests "$arm"; then skip=(-- . ':(exclude,literal).worktrees'); for n in ${DEP_NAME[@]+"${DEP_NAME[@]}"}; do skip+=(":(exclude,literal)$n"); done; fi
  g "$CLONE" status --porcelain -uall --ignored ${skip[@]+"${skip[@]}"} 2>/dev/null | awk -v id="$id" -v tests="$(is_tests "$arm" && echo 1 || echo 0)" '
    { p = substr($0, 4); n = split(p, parts, " -> "); p = parts[n]; gsub(/^"|"$/, "", p) }
    p ~ ("^plans/pr-review-" id "[^/]*\\.md$") { next }
    index(p, "plans/" id "/") == 1 { next }
    index(p, ".ovo/") == 1 { next }
    tests == 1 && index(p, ".worktrees/") == 1 { next }   # the review trees (real git worktrees show up whatever the pathspec says)
    tests == 1 && p == ".asdlc/test.env" { next }          # the clone-root test env file the harness wrote (tests_root_env)
    { print }' > "$rundir/dirty.txt" || true
  [ ! -s "$rundir/dirty.txt" ] || dirty=true
  # the claude JSON
  if jq -e 'type == "object"' "$rundir/claude.json" >/dev/null 2>&1; then
    cost="$(jq -r --argjson cap "$CAP" 'if (.total_cost_usd | type) == "number" then .total_cost_usd else $cap end' "$rundir/claude.json")"
    subtype="$(jq -c '.subtype // null' "$rundir/claude.json")"; iserr="$(jq -c 'if (.is_error | type) == "boolean" then .is_error else null end' "$rundir/claude.json")"
    turns="$(jq -c 'if (.num_turns | type) == "number" then .num_turns else null end' "$rundir/claude.json")"
    models="$(jq -c '(.modelUsage // {}) | keys' "$rundir/claude.json")"
  else cost="$CAP"; subtype=null; iserr=null; turns=null; models='[]'; fi
  # a run that fails the same way for every case (no JSON, or an error before any turn, with a non-zero exit) is a setup problem:
  # it is costed at the cap once, and the cases after it are not run
  if [ "$rc" != 0 ] && [ "$tmo" = false ] && { [ "$iserr" = null ] && [ "$subtype" = null ] && [ "$turns" = null ] || { [ "$iserr" = true ] && { [ "$turns" = null ] || [ "$turns" = 0 ]; }; }; }; then SYSFAIL=1; fi
  verdict="no-report"; best=null
  if [ "$tampered" = true ]; then verdict="tainted"
  elif [ -n "$report" ]; then
    if "$HERE/replay-score.sh" --candidate "${C_ESC[$i]}" --report "$report" > "$rundir/score.jsonl" 2> "$rundir/score.err"; then
      # the order caught, weak, file-only, missed repeats the verdict ranks in replay-score.sh (2000, 1000, 500, 0): change both together
      sc="$(jq -s -c '(map(.verdict) | if index("caught") then "caught" elif index("weak") then "weak" elif index("file-only") then "file-only" else "missed" end) as $v
        | (map(select(.verdict == $v)) | .[0]) as $m | {verdict: $v, best: (if $m.best == null then null else $m.best + {fix: $m.fix} end)}' "$rundir/score.jsonl")" || sc='{"verdict":"score-error","best":null}'
      verdict="$(jq -r '.verdict' <<<"$sc")"; best="$(jq -c '.best' <<<"$sc")"
    else verdict="score-error"; fi
  fi
  if is_tests "$arm"; then tj="$(tests_record "$rundir/report/plans/$id/review-tests.facts.md" "$report")" || fail "cannot build the tests record"; fi
  local pj; pj="$(jq -c -n --arg fix "${C_FIX[$i]}" --arg pm "${C_PM[$i]}" --arg pr "${C_PR[$i]}" --arg arm "$arm" --arg cs "$CASES_SHA" --arg pref "$PREF" \
    --arg model "$MODEL" --argjson models "$models" --argjson cost "$cost" --argjson subtype "$subtype" --argjson iserr "$iserr" --argjson turns "$turns" \
    --argjson wall "$wall" --argjson rc "$rc" --argjson tmo "$tmo" --argjson dirty "$dirty" --argjson tampered "$tampered" --arg verdict "$verdict" --argjson best "$best" --arg run "$run" --argjson tests "$tj" \
    '{v: 1, fix: $fix, pr_merge: $pm, pr: (if $pr == "" then null else ($pr | tonumber) end), arm: $arm, cases_sha256: $cs, plugin_ref: $pref, model: $model,
      models: $models, cost_usd: $cost, subtype: $subtype, is_error: $iserr, num_turns: $turns, wall_s: $wall, exit: $rc, timed_out: $tmo,
      dirty: $dirty, tampered: $tampered, verdict: $verdict, best: $best, score_v: 2}
      + (if $tests == null then {} else {tests: $tests} end) + {run: $run}')" || fail "cannot build the result line"
  record_result "$run" "$pj"
  echo "case: $arm fix $short pr ${C_PR[$i]}: $verdict, cost $cost USD, exit $rc$([ "$tmo" = true ] && echo ', timed out'), dirty $dirty ($rundir)"
  if is_tests "$arm"; then
    echo "tests: $(jq -r '"facts \(.facts), result \(.result // "-"), passed \(.passed // "-"), failed \(.failed // "-"), new failures \(.new_failures // "-"), finding \(.finding)"' <<<"$tj")"
    tests_print "$id"
    n="$(sed -n 's/^port: \([0-9]\{1,5\}\)$/\1/p' "$CLONE/plans/$id/review-tests.state" 2>/dev/null | sed -n 1p || true)"
    if [ -n "$n" ]; then echo "tests: the run's recorded test port is $n$([ "$tmo" = true ] && echo ' (the run timed out: a test server or database may still be using it)')"; fi
  fi
}
copy_tree() {  # <clone> <relative dir> <dest>: regular, non-link files only
  local f
  while IFS= read -r f; do mkdir -p "$3/$(dirname "$f")"; cp "$1/$f" "$3/$f"; done < <(cd "$1" && find "$2" -type f 2>/dev/null)
}
copy_glob() {  # <clone> <relative dir> <name glob> <dest>: files directly in the directory
  local f
  while IFS= read -r f; do mkdir -p "$4/$2"; cp "$1/$2/$f" "$4/$2/$f"; done < <(cd "$1/$2" && find . -maxdepth 1 -type f -name "$3" 2>/dev/null | sed 's|^\./||')
}

tests_prepass   # every +tests case is made and checked before the first case spends
i=0
while [ "$i" -lt "$N" ]; do
  run_case "$i"
  if [ "$KEEP" = 1 ]; then echo "clone: $CLONE"; else rm -rf "$CLONE"; CLONE=""; fi
  if [ "$SYSFAIL" = 1 ]; then
    echo "results: $RES"
    fail "case ${C_FIX[$i]:0:10} ${C_ARM[$i]} failed before doing any work (no JSON, or an error with no turn; see $OUT/*/claude.err): the remaining cases are not run"
  fi
  i=$((i + 1))
done
echo "results: $RES"
