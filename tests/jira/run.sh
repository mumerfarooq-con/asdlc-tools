#!/usr/bin/env bash
# Run the Jira-leg script tests (tests/ovo/run.sh runs Ovo's with this same runner). Offline: needs
# bash, git and jq only. bash 3.2 compatible.
#
# Usage: tests/jira/run.sh [-j N] [--changed] [name-substring]
#   -j N        run N test files at once (default: the number of CPUs). -j 1 runs them one after
#               another in name order with live output, the old way.
#   --changed   only the test files that cover what changed since `git merge-base HEAD origin/main`
#               (commits, staged, unstaged and untracked files), plus test-hygiene.sh. A test file
#               covers a file when it names it, or names a script that sources it (followed through).
#               A change to the suite's helpers.sh selects every file; to another script next to the
#               tests (a shared x-common.sh), the test files that name it.
#   name-substring  only the test files whose name contains it.
#
# With -j above 1 the slowest files start first (this machine's last times, kept in the git dir, else
# timings.txt next to this script), each file's output goes to its own log, and the logs print whole,
# in name order, as soon as a file and every file before it have finished.
#
# A full run (no --changed, no substring) takes a lock shared by every worktree of the repo,
# <git common dir>/asdlc-test.lock, so two full suites queue instead of competing for the CPU. A run
# that finds it held prints who holds it and waits. Progress of every run (files done/total, each
# with ok or FAIL) is in <git dir>/asdlc-test-status-<suite>.
set -u

usage() { sed -n '5,14p' "$0" | sed 's/^# \{0,1\}//'; }

SUITE_DIR="$(cd "$(dirname "$0")" && pwd -P)" || exit 1
JOBS=""; CHANGED=0; FILTER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --suite)   [ $# -ge 2 ] || { echo "run.sh: --suite needs a directory" >&2; exit 2; }
               SUITE_DIR="$(cd "$2" && pwd -P)" || exit 2; shift 2 ;;   # tests/ovo/run.sh
    -j)        [ $# -ge 2 ] || { echo "run.sh: -j needs a number" >&2; exit 2; }
               JOBS="$2"; shift 2 ;;
    -j*)       JOBS="${1#-j}"; shift ;;
    --changed) CHANGED=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*)        echo "run.sh: unknown option $1" >&2; usage >&2; exit 2 ;;
    *)         FILTER="$1"; shift ;;
  esac
done
if [ -z "$JOBS" ]; then
  JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null)" || JOBS=2
fi
case "$JOBS" in ''|*[!0-9]*|0) echo "run.sh: -j takes a number of 1 or more, not '$JOBS'" >&2; exit 2 ;; esac

cd "$SUITE_DIR" || exit 1
SUITE="${SUITE_DIR##*/}"
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

# Where the lock, the status file and this machine's times live: the git dirs, else TMPDIR.
TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || TOP=""
GDIR="$(git rev-parse --absolute-git-dir 2>/dev/null)" || GDIR=""
COMMON=""; [ -n "$GDIR" ] && COMMON="$(cd "$(git rev-parse --git-common-dir)" 2>/dev/null && pwd -P)"
# Outside a checkout: a private per-user dir, so another user on a shared host cannot hold the lock.
[ -n "$GDIR" ] || { GDIR="${TMPDIR:-/tmp}/asdlc-test-$(id -u)"; (umask 077; mkdir -p "$GDIR") || exit 1
  [ -O "$GDIR" ] && [ -w "$GDIR" ] || { echo "run.sh: $GDIR is not yours; remove it or run from a git checkout" >&2; exit 1; }; }
[ -n "$COMMON" ] || COMMON="$GDIR"
LOCK="$COMMON/asdlc-test.lock"
STATUS="$GDIR/asdlc-test-status-$SUITE"
TIMES="$COMMON/asdlc-test-times-$SUITE"

# ---- which files ------------------------------------------------------------------------------
ALL=(); for f in test-*.sh; do [ -f "$f" ] && ALL+=("$f"); done

# --changed: print the names of the test files that cover the changes, one per line.
changed_tests() {
  local base p names=" " new all_tests=0
  [ -n "$TOP" ] || { echo "run.sh: --changed needs a git checkout" >&2; return 1; }
  base="$(git merge-base HEAD origin/main 2>/dev/null)" || base="$(git merge-base HEAD main 2>/dev/null)" ||
    { echo "run.sh: --changed needs origin/main (or main) to compare with" >&2; return 1; }
  echo "--changed: since $(git rev-parse --short "$base")" >&2
  add() { case "$names" in *" $1 "*) return 1 ;; esac; names="$names$1 "; new="$new$1 "; }
  new=""
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in
      "tests/$SUITE/helpers.sh"|tests/jira/helpers.sh) all_tests=1 ;;
      "tests/$SUITE"/test-*.sh) [ -f "${p##*/}" ] && echo "${p##*/}" ;;
      "tests/$SUITE"/fixtures/*) p="${p#tests/"$SUITE"/fixtures/}"; add "${p%%/*}" ;;
      "tests/$SUITE"/*/*) ;;
      "tests/$SUITE"/*.sh) add "${p##*/}" ;;  # a shared part (x-common.sh): the test files that source it
      tests/*) ;;
      *) add "${p##*/}" ;;
    esac
  done < <( { git -C "$TOP" diff --no-relative --name-only "$base" --; git -C "$TOP" ls-files --others --exclude-standard; } 2>/dev/null | sort -u)
  [ "$all_tests" = 1 ] && { printf '%s\n' ${ALL[@]+"${ALL[@]}"}; return 0; }
  # Follow sourcing: a script that names a changed script is changed too, until nothing new turns up.
  pat() { local a="" w; for w in "$@"; do w="$(printf '%s' "$w" | sed 's/[][\.*^$+?(){}|]/\\&/g')"; a="$a${a:+|}$w"; done
          printf '(^|[^[:alnum:]_.-])(%s)($|[^[:alnum:]_-])' "$a"; }
  while [ -n "$new" ]; do
    set -- $new; new=""
    # The suite's shared parts count too: a script named only in context-common.sh reaches every part.
    for p in $(grep -rlE --include='*.sh' "$(pat "$@")" "$TOP/plugins" "$TOP/shared" "$TOP/tools" 2>/dev/null
               grep -lE "$(pat "$@")" ./*-common.sh 2>/dev/null); do add "${p##*/}"; done
  done
  set -- $names
  [ $# -gt 0 ] && [ ${#ALL[@]} -gt 0 ] && grep -lE "$(pat "$@")" "${ALL[@]}" 2>/dev/null
  [ -f test-hygiene.sh ] && echo test-hygiene.sh
  return 0
}

SEL=()
if [ "$CHANGED" = 1 ]; then
  picked="$(changed_tests)" || exit 2
  for f in ${ALL[@]+"${ALL[@]}"}; do
    case "$f" in *"$FILTER"*) ;; *) continue ;; esac
    case "
$picked
" in *"
$f
"*) SEL+=("$f") ;; esac
  done
  echo "--changed: ${#SEL[@]} of ${#ALL[@]} test file(s)" >&2
else
  for f in ${ALL[@]+"${ALL[@]}"}; do case "$f" in *"$FILTER"*) SEL+=("$f") ;; esac; done
fi
TOTAL=${#SEL[@]}
[ "$JOBS" -le "$TOTAL" ] || JOBS="$TOTAL"
[ "$TOTAL" -gt 1 ] || JOBS=1

# ---- the lock (full runs only) ----------------------------------------------------------------
HAVE_LOCK=0; RUNDIR=""
on_exit() {
  [ -n "$RUNDIR" ] && rm -rf "$RUNDIR"
  if [ "$HAVE_LOCK" = 1 ] && [ "$(sed -n 's/^pid: //p' "$LOCK/owner" 2>/dev/null)" = "$$" ]; then rm -rf "$LOCK"; fi
}
trap on_exit EXIT
trap 'exit 130' INT TERM

lstart() { LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null; }
take_lock() {
  local said=0 miss=0 pid st
  while :; do
    if mkdir "$LOCK" 2>/dev/null; then
      HAVE_LOCK=1
      printf 'pid: %s\nlstart: %s\nsuite: %s\ntree: %s\nstatus: %s\n' "$$" "$(lstart $$)" "$SUITE" "${TOP:-$SUITE_DIR}" "$STATUS" \
        > "$LOCK/owner.tmp" && mv "$LOCK/owner.tmp" "$LOCK/owner"
      return 0
    fi
    pid="$(sed -n 's/^pid: //p' "$LOCK/owner" 2>/dev/null)"
    if [ -z "$pid" ]; then          # just taken (owner not written yet), or its taker died at once
      miss=$((miss + 1)); [ "$miss" -lt 10 ] || { rm -rf "$LOCK"; miss=0; }; sleep 1; continue
    fi
    miss=0
    st="$(sed -n 's/^lstart: //p' "$LOCK/owner" 2>/dev/null)"
    if ! kill -0 "$pid" 2>/dev/null || [ "$(lstart "$pid")" != "$st" ]; then
      # Stale: its runner is gone (or the PID now belongs to another process). Re-read before removing,
      # so a lock someone took in between survives.
      [ "$(sed -n 's/^pid: //p' "$LOCK/owner" 2>/dev/null)" = "$pid" ] && rm -rf "$LOCK" &&
        echo "run.sh: removed a stale suite lock (PID $pid is gone)" >&2
      continue
    fi
    if [ "$said" = 0 ]; then
      said=1
      echo "waiting for the suite lock held by PID $pid ($(sed -n 's/^suite: //p' "$LOCK/owner") suite in $(sed -n 's/^tree: //p' "$LOCK/owner"); progress: $(sed -n 's/^status: //p' "$LOCK/owner"))" >&2
    fi
    sleep 2
  done
}
[ "$CHANGED" = 0 ] && [ -z "$FILTER" ] && [ "$TOTAL" -gt 1 ] && take_lock

# ---- status and times -------------------------------------------------------------------------
RUNDIR="$(mktemp -d)" || exit 1
printf 'suite: %s\ntree: %s\npid: %s\njobs: %s\nstarted: %s\ntotal: %s\n' "$SUITE" "${TOP:-$SUITE_DIR}" "$$" "$JOBS" \
  "$(date '+%Y-%m-%d %H:%M:%S')" "$TOTAL" > "$RUNDIR/status" && mv "$RUNDIR/status" "$STATUS" 2>/dev/null || STATUS=/dev/null

# One finished file: "<rc> <seconds>" in $RUNDIR/<file>.rc, a progress line in the status file.
DONE=0
record() {  # <file> <rc> <seconds>
  DONE=$((DONE + 1))
  printf '%s %s\n' "$2" "$3" > "$RUNDIR/$1.rc"
  printf 'done %s/%s %s %s %ss\n' "$DONE" "$TOTAL" "$1" "$([ "$2" = 0 ] && echo ok || echo FAIL)" "$3" >> "$STATUS"
}

# The selected files, slowest first: this machine's last time for each, else timings.txt's, and a
# file with neither (a new one) first of all.
slowest_first() {
  printf '%s\n' "${SEL[@]}" | awk -v seed=timings.txt -v mine="$TIMES" '
    BEGIN { while ((getline l < seed) > 0) if (split(l, a, " ") == 2 && a[1] ~ /^[0-9]+$/) t[a[2]] = a[1]
            while ((getline l < mine) > 0) if (split(l, a, " ") == 2 && a[1] ~ /^[0-9]+$/) t[a[2]] = a[1] }
    { print ($0 in t ? t[$0] : 999999), $0 }' | sort -k1,1nr -k2,2 | cut -d' ' -f2
}

# ---- run --------------------------------------------------------------------------------------
if [ "$JOBS" = 1 ]; then
  for f in ${SEL[@]+"${SEL[@]}"}; do
    s=$SECONDS; bash "$f"; record "$f" "$?" "$((SECONDS - s))"
  done
else
  echo "running $TOTAL test files, $JOBS at a time (progress: $STATUS)"
  order="$(slowest_first)"
  export ASDLC_RUN_DIR="$RUNDIR"
  # Each worker runs one file into its own log, notes "<rc> <seconds>" and prints the file's name; the
  # loop below is the only reader, so the status lines and the printed logs come from one process.
  printf '%s\n' "$order" | xargs -n 1 -P "$JOBS" bash -c \
    'd="$ASDLC_RUN_DIR"; s=$SECONDS; bash "$1" >"$d/$1.log" 2>&1 </dev/null; printf "%s %s\n" "$?" "$((SECONDS - s))" >"$d/$1.res"; printf "%s\n" "$1"' worker |
  {
    next=0
    while IFS= read -r f; do
      read -r rc secs < "$RUNDIR/$f.res"; record "$f" "$rc" "$secs"
      while [ "$next" -lt "$TOTAL" ] && [ -f "$RUNDIR/${SEL[$next]}.rc" ]; do
        cat "$RUNDIR/${SEL[$next]}.log"; next=$((next + 1))
      done
    done
    while [ "$next" -lt "$TOTAL" ]; do     # a worker that never reported (xargs died): show what there is
      [ -f "$RUNDIR/${SEL[$next]}.log" ] && cat "$RUNDIR/${SEL[$next]}.log"
      echo "${SEL[$next]}: no result"; next=$((next + 1))
    done
  }
fi

# ---- summary ----------------------------------------------------------------------------------
failed=0; ran=0; : > "$RUNDIR/times"
for f in ${SEL[@]+"${SEL[@]}"}; do
  ran=$((ran + 1)); rc=1; secs=""
  [ -f "$RUNDIR/$f.rc" ] && read -r rc secs < "$RUNDIR/$f.rc"
  if [ "$rc" != 0 ]; then failed=$((failed + 1)); [ "$JOBS" = 1 ] || echo "FAILED: $f"; fi
  [ -n "$secs" ] && echo "$secs $f" >> "$RUNDIR/times"
done
# This machine's times, for the next run's order (files not run this time keep theirs; a file that no
# longer exists drops out).
if [ -s "$RUNDIR/times" ]; then
  { awk -v mine="$TIMES" -v all=" ${ALL[*]} " '{ n[$2] = 1; print }
      END { while ((getline l < mine) > 0)
              if (split(l, a, " ") == 2 && !(a[2] in n) && index(all, " " a[2] " ")) print l }' "$RUNDIR/times" \
      > "$RUNDIR/times.new" && mv "$RUNDIR/times.new" "$TIMES"; } 2>/dev/null
fi
echo "finished: $ran test file(s), $failed failed" >> "$STATUS"
echo "---"
echo "$ran test file(s), $failed failed"
[ "$failed" -eq 0 ]
