#!/usr/bin/env bash
# Per-run test settings (parallel builds, S3): the data file <tree>/.asdlc/test.env that a build's
# test settings read, so two builds never share a test database or a port. Used by
# /asdlc:implement-prd and /asdlc:jira-run; in scripts/ because implement-prd uses it without Jira.
# Run from the main checkout, like plan-state.sh: plans/ is read from the current directory.
#
# Usage:
#   test-env.sh write <plan> [--tree <dir>]  # this session must hold the plan's build claim
#   test-env.sh clear [--tree <dir>]         # remove the file, unless another live build owns it
#   test-env.sh show  [--tree <dir>]         # read-only: print the file
# <plan> is a path to plans/<ID>.plan.md in this checkout, or a bare ID meaning ./plans/<ID>.plan.md.
# <tree> is the top level of a work tree of this repository (the main checkout, or a linked
# worktree of it); it defaults to the top level of the current checkout. A tree of any other
# repository is refused, so write never writes outside this repository.
#
# The file is KEY=value lines, data only, never sourced by any asdlc script:
#   ASDLC_RUN_KEY=<id>               the plan's report id (plan-state.sh report-id: <KEY> or <KEY>-s<k>)
#   ASDLC_TEST_DB_SUFFIX=_<id>       the id lowercased, every character outside [a-z0-9_] made '_'
#   ASDLC_TEST_PORT=<port>
#   then one NAME=value line per TEST_ENV pair of .asdlc/jira.conf, with {key}, {suffix} and {port}
#   replaced by the three values above. The grammar and the deny list are in jira/scripts/lib.sh
#   (asdlc_test_env_check). No jira.conf (a standalone implement-prd) means the three lines only.
#
# write: `plan-state.sh claimed <plan>` must print mine and the claim's purpose must be build, else
#   exit 10. Refuses (exit 2) when the tree already has a file without one well-formed
#   ASDLC_RUN_KEY line (this script did not write it), and (exit 10) when the file names a different
#   run whose build claim another session holds (as clear below counts it); the file is left as it
#   is. Picks the port, adds .asdlc/test.env and .asdlc/.test.env.tmp.* to
#   <git-common-dir>/info/exclude, each once (.asdlc/jira.conf is committed, so .asdlc/ itself is
#   not ignored), records the port in this session's claim record (claim_set_port in claim-lib.sh),
#   then writes the file atomically (a temp file in <tree>/.asdlc, made mode 0644, then mv). Prints
#   three lines:
#     path: <tree>/.asdlc/test.env
#     key: <id>
#     port: <port>
#   and a fourth, "warn: ...", when another build claim is held in this checkout (one the port skip
#   below counts), TEST_ENV is empty, and no test settings of the tree read the file or its names
#   (asdlc_test_env_refs in jira/scripts/lib.sh: a read-only grep of the settings, conftest, .env*
#   and test-config files for .asdlc/test.env, ASDLC_TEST_DB_SUFFIX or ASDLC_TEST_PORT). Both builds
#   would then share one test database and port. The warning changes nothing.
# clear: removes the file when its ASDLC_RUN_KEY names a plan whose build claim this session holds,
#   or when no build claim held by a live session (or one on another host) names it. A claim whose
#   record cannot be read (unknown, CL_MALFORMED=1) counts as another session's build. Otherwise it
#   leaves the file and says whose it is (exit 10). A build claim on plan <ID> names a key equal to
#   <ID>, to that plan's report id, or of the form <ID>-s<k>. Prints "cleared <path> (<key>)", or
#   "nothing to clear: no <path>".
# show: prints the file; exit 1 and one line when there is none.
# A symbolic link at <tree>/.asdlc, at the file, at <git-common-dir>/info or at its exclude file is
# refused, as is a tracked .asdlc/test.env.
#
# Port: a stable hash of the id (POSIX cksum) picks the start in 8100-8899. From there, stepping by
# one and wrapping inside the range, it skips every port recorded ("port: <n>") in another build
# claim in this checkout (this session's on another plan, another live session's, or one on
# another host; dead claims do not count, and an unreadable record has no port to read) and every
# port something listens on: lsof -nP -iTCP:<port> -sTCP:LISTEN when lsof exists, else a bash
# /dev/tcp connect to 127.0.0.1 (no network, no nc). After 800 ports it gives up (exit 2). A test seam: ASDLC_PORT_PROBE, when it names an
# executable file, replaces the probe (called with the port; exit 0 = in use).
#
# Exit codes: 0 done; 1 show found no file; 10 write without this session's build claim, or a file
# owned by another session's live build (write and clear; nothing changed); 2 refused or bad input
# (usage, a bad TEST_ENV, a tree outside this repository, a symbolic link, a tracked file, a file
# not written by this script, no free port, plan-state.sh failing).
set -euo pipefail
TE_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$TE_HERE/plan-lib.sh"             # die, re_ok, has_eol, and the EXIT trap (cleanup)
. "$TE_HERE/claim-lib.sh"            # sources session-lib.sh; claim_each, claim_set_port
. "$TE_HERE/../jira/scripts/lib.sh"  # the config allowlist and parser, and the TEST_ENV grammar
TE_PS="$TE_HERE/plan-state.sh"
ps_() { "$BASH" "$TE_PS" "$@"; }     # the same bash as this script (a /bin/bash run covers both)

TE_PORT_LO=8100; TE_PORT_N=800
te_tmp=""
te_cleanup() { cleanup; if [ -n "$te_tmp" ]; then rm -f "$te_tmp"; fi; }
trap te_cleanup EXIT

usage() { die 2 "usage: test-env.sh write <plan> [--tree <dir>] | clear [--tree <dir>] | show [--tree <dir>]"; }
te_id_ok() { ! has_eol "$1" && re_ok "$1" '^[A-Za-z0-9][A-Za-z0-9._-]*$'; }

# --- the tree -------------------------------------------------------------------------------------
# The physical path of the git common dir of the repository at <dir>.
te_common() {
  local c
  c="$(git -C "$1" rev-parse --git-common-dir 2>/dev/null)" || return 1
  case "$c" in /*) ;; *) c="$1/$c" ;; esac
  (cd "$c" 2>/dev/null && pwd -P)
}
# Sets TREE, TE_COMMON, TE_DIR, TE_FILE from --tree (or the current checkout), and refuses a tree
# that is not the top level of a work tree of the repository the current directory is in.
te_tree() {
  local t top here_top here_c
  here_top="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "refusing: the current directory is not in a git checkout"
  here_c="$(te_common .)" || die 2 "refusing: cannot find this checkout's git directory"
  t="${TE_TREE_ARG:-$here_top}"
  if has_eol "$t" || ! re_ok "$t" '^[^[:cntrl:]]+$'; then die 2 "refusing: the tree path holds a control character"; fi
  [ -d "$t" ] || die 2 "refusing: no directory $t"
  t="$(cd -- "$t" && pwd -P)"
  top="$(git -C "$t" rev-parse --show-toplevel 2>/dev/null)" || die 2 "refusing: $t is not in a git work tree"
  top="$(cd -- "$top" && pwd -P)"
  [ "$top" = "$t" ] || die 2 "refusing: $t is not the top level of its work tree ($top is)"
  TE_COMMON="$(te_common "$t")" || die 2 "refusing: cannot find the git directory of $t"
  [ "$TE_COMMON" = "$here_c" ] || die 2 "refusing: $t is not a work tree of this repository"
  TREE="$t"; TE_DIR="$t/.asdlc"; TE_FILE="$t/.asdlc/test.env"
  [ ! -L "$TE_DIR" ] || die 2 "refusing: $TE_DIR is a symbolic link"
  [ ! -e "$TE_DIR" ] || [ -d "$TE_DIR" ] || die 2 "refusing: $TE_DIR is not a directory"
  [ ! -L "$TE_FILE" ] || die 2 "refusing: $TE_FILE is a symbolic link"
  [ ! -e "$TE_FILE" ] || [ -f "$TE_FILE" ] || die 2 "refusing: $TE_FILE is not a regular file"
}

# The ASDLC_RUN_KEY of the existing file: exactly one well-formed line, else return 1.
te_file_key() {
  local n k
  n="$(grep -c '^ASDLC_RUN_KEY=' "$TE_FILE" || true)"
  [ "$n" = 1 ] || return 1
  k="$(sed -n 's/^ASDLC_RUN_KEY=//p' "$TE_FILE")"
  te_id_ok "$k" || return 1
  printf '%s\n' "$k"
}

# --- claims (claim_each in claim-lib.sh, the one walk over plans/<ID>/.run.lock) ---------------
# A claim counts when it is held for building and is not known dead: mine, live or other-host (the
# claims plan-state.sh holds-build lists). A record that cannot be read (unknown, CL_MALFORMED=1: a
# newer asdlc's or a damaged one, D4) counts too, whatever its purpose, since it may be a live build:
# its file is not cleared or replaced. A planning claim, a dead one and a claim still being written
# (unknown with no record yet) do not count.
te_build_held() {
  if [ "$CL_STATE" = unknown ] && [ "${CL_MALFORMED:-0}" = 1 ]; then return 0; fi
  [ "$CL_PURPOSE" = build ] || return 1
  case "$CL_STATE" in mine|live|other-host) return 0 ;; esac
  return 1
}

# Who holds a build claim naming run key $1: sets TE_KH to mine (this session holds one), other
# (only other sessions do; TE_KH_WHO says who) or none.
te_kh_one() {  # called by claim_each with the plan ID; $plan is that claim's plan path
  local id="$1" rid suf
  te_build_held || return 0
  rid="$(ps_ report-id "$plan" 2>/dev/null)" || rid=""
  suf="x"; case "$TE_KH_KEY" in "$id"-s*) suf="${TE_KH_KEY#"$id"-s}" ;; esac
  if [ "$TE_KH_KEY" = "$id" ] || [ "$TE_KH_KEY" = "$rid" ] || re_ok "$suf" '^[0-9]+$'; then
    if [ "$CL_STATE" = mine ]; then TE_KH=mine
    elif [ "$TE_KH" != mine ]; then TE_KH=other; TE_KH_WHO="$CL_LABEL on $CL_HOST ($CL_STATE, plan $id)"; fi
  fi
  return 0
}
te_key_holder() {
  TE_KH=none; TE_KH_WHO=""; TE_KH_KEY="$1"
  claim_each te_kh_one plans    # refuses (2) a symlinked plans
}

# The ports recorded in every other build claim held in this checkout (this session's on another
# plan, live, or on another host; dead claims do not count): TE_TAKEN, " <p> <p> ... ", and the IDs
# of those claims, whether or not they record a port: TE_OTHERS (for the warning). The port is
# the record's port key, which claim_state reads (CL_PORT, empty when absent). A record that does
# not parse is unknown: it counts as held (te_build_held), but its port cannot be read, so it
# blocks none.
te_ports_one() {
  [ "$1" != "$TE_OWN" ] || return 0
  te_build_held || return 0
  TE_OTHERS="$TE_OTHERS $1"
  [ -z "$CL_PORT" ] || TE_TAKEN="$TE_TAKEN$CL_PORT "
  return 0
}
test_env_ports_in_use() {  # <own plan ID>
  TE_OWN="$1"; TE_TAKEN=" "; TE_OTHERS=""
  claim_each te_ports_one plans
}

# --- the port -------------------------------------------------------------------------------------
TE_PROBE=""
if [ -n "${ASDLC_PORT_PROBE:-}" ]; then
  if [ -f "$ASDLC_PORT_PROBE" ] && [ -x "$ASDLC_PORT_PROBE" ]; then TE_PROBE="$ASDLC_PORT_PROBE"
  else echo "warn: ASDLC_PORT_PROBE is not an executable file; using the built-in probe" >&2; fi
fi
te_port_busy() {  # <port>: 0 when something listens on it
  if [ -n "$TE_PROBE" ]; then "$TE_PROBE" "$1" >/dev/null 2>&1; return; fi
  if command -v lsof >/dev/null 2>&1; then lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; return; fi
  ( exec 3<>"/dev/tcp/127.0.0.1/$1" ) 2>/dev/null
}
te_pick_port() {  # <id> <own plan ID> -> TE_PORT
  local h start i p
  test_env_ports_in_use "$2"
  h="$(printf '%s' "$1" | cksum | awk '{print $1}')"
  start=$((h % TE_PORT_N)); i=0
  while [ "$i" -lt "$TE_PORT_N" ]; do
    p=$((TE_PORT_LO + (start + i) % TE_PORT_N)); i=$((i + 1))
    case "$TE_TAKEN" in *" $p "*) continue ;; esac
    if te_port_busy "$p"; then continue; fi
    TE_PORT="$p"; return 0
  done
  die 2 "refusing: no free port in $TE_PORT_LO-$((TE_PORT_LO + TE_PORT_N - 1)) after $TE_PORT_N tries (claimed by other builds or in use); nothing written"
}

# .asdlc/test.env and its temp files (.asdlc/.test.env.tmp.*, left only by a hard kill between
# mktemp and mv) in <git-common-dir>/info/exclude, each line once and checked on its own, so a
# 1.14.0 exclude file gains the second line: one exclude file serves every work tree.
te_exclude() {
  local info="$TE_COMMON/info" ex="$TE_COMMON/info/exclude" line
  [ ! -L "$info" ] || die 2 "refusing: $info is a symbolic link"
  [ -d "$info" ] || mkdir "$info" || die 2 "could not create $info"
  [ ! -L "$ex" ] || die 2 "refusing: $ex is a symbolic link"
  [ ! -e "$ex" ] || [ -f "$ex" ] || die 2 "refusing: $ex is not a regular file"
  for line in '.asdlc/test.env' '.asdlc/.test.env.tmp.*'; do
    if [ -f "$ex" ] && grep -qxF "$line" "$ex"; then continue; fi
    if [ -s "$ex" ] && [ -n "$(tail -c1 "$ex")" ]; then printf '\n' >> "$ex"; fi
    printf '%s\n' "$line" >> "$ex"
  done
}

# --- arguments ------------------------------------------------------------------------------------
cmd="${1:-}"; [ "$#" -gt 0 ] && shift
case "$cmd" in write|clear|show) ;; *) usage ;; esac
te_plan_arg=""
if [ "$cmd" = write ]; then
  [ "$#" -gt 0 ] || usage
  te_plan_arg="$1"; shift
fi
TE_TREE_ARG=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --tree) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; TE_TREE_ARG="$2"; shift 2 ;;
    *) usage ;;
  esac
done

case "$cmd" in
  show)
    te_tree
    if [ ! -f "$TE_FILE" ]; then echo "no test env file at $TE_FILE"; exit 1; fi
    cat "$TE_FILE"
    ;;
  clear)
    te_tree
    if [ ! -e "$TE_FILE" ]; then echo "nothing to clear: no $TE_FILE"; exit 0; fi
    key="$(te_file_key)" || die 2 "refusing: $TE_FILE has no single well-formed ASDLC_RUN_KEY line, so test-env.sh did not write it; left as it is (remove it by hand if it is stale)"
    te_key_holder "$key"
    if [ "$TE_KH" = other ]; then
      die 10 "left $TE_FILE: its run $key is the build of $TE_KH_WHO; only that session clears it"
    fi
    rm -f "$TE_FILE"
    echo "cleared $TE_FILE ($key)"
    ;;
  write)
    plan="$te_plan_arg"
    case "$plan" in
      */*|*.md) ;;
      *) te_id_ok "$plan" || die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
         plan="./plans/$plan.plan.md" ;;
    esac
    case "$plan" in *.plan.md) ;; *) die 2 "refusing: a plan path ends .plan.md" ;; esac
    ! has_eol "$plan" || die 2 "refusing: the plan path holds a newline"
    te_pid="$(basename "$plan" .plan.md)"
    te_id_ok "$te_pid" || die 2 "refusing: the plan id $te_pid must match [A-Za-z0-9][A-Za-z0-9._-]*"
    te_pdir="$(cd "$(dirname "$plan")" 2>/dev/null && pwd -P)" || die 2 "refusing: no directory $(dirname "$plan")"
    [ "$te_pdir" = "$(pwd -P)/plans" ] || die 2 "refusing: the plan must be in this checkout's plans/ (run from the main checkout)"

    # The build claim: this session's, for building.
    te_cl="$(ps_ claimed "$plan" 2>&1)" || die 2 "refusing: plan-state.sh claimed failed: $te_cl"
    [ "$te_cl" = mine ] || die 10 "refusing: this session does not hold the claim on $te_pid ($te_cl); claim it for build first — nothing written"
    te_holds="$(ps_ holds-build)" || die 2 "refusing: plan-state.sh holds-build failed"
    case $'\n'"$te_holds"$'\n' in
      *$'\n'"$te_pid mine "*) ;;
      *) die 10 "refusing: this session holds $te_pid for planning, not building; nothing written" ;;
    esac
    te_key="$(ps_ report-id "$plan" 2>&1)" || die 2 "refusing: plan-state.sh report-id failed: $te_key"
    te_id_ok "$te_key" || die 2 "refusing: the report id '$te_key' must match [A-Za-z0-9][A-Za-z0-9._-]*"
    te_suffix="_$(printf '%s' "$te_key" | tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9_' '_')"

    # The config: TEST_ENV, checked before anything is written. No config = the defaults.
    ASDLC_CONF_OPTIONAL=1 asdlc_load_conf
    te_why="$(asdlc_test_env_check "$TEST_ENV" 2>&1)" || die 2 "refusing: config error in $ASDLC_CONF_FILE: $te_why; nothing written"

    te_tree
    if git -C "$TREE" ls-files --error-unmatch -- .asdlc/test.env >/dev/null 2>&1; then
      die 2 "refusing: .asdlc/test.env is tracked in git in $TREE; it must stay a local file (git rm --cached it)"
    fi
    if [ -f "$TE_FILE" ]; then
      # A file without one well-formed run key was not written by this script: never replace it.
      te_old="$(te_file_key)" || die 2 "refusing: $TE_FILE has no single well-formed ASDLC_RUN_KEY line, so test-env.sh did not write it; left as it is (remove it by hand if it is stale); nothing written"
      if [ "$te_old" != "$te_key" ]; then
        te_key_holder "$te_old"
        [ "$TE_KH" != other ] || die 10 "refusing: $TE_FILE belongs to the build of $TE_KH_WHO (run $te_old); nothing written"
      fi
    fi
    te_pick_port "$te_key" "$te_pid"

    te_exclude
    [ -d "$TE_DIR" ] || mkdir "$TE_DIR" || die 2 "could not create $TE_DIR"
    te_rc=0; claim_set_port "$plan" "$TE_PORT" || te_rc=$?
    [ "$te_rc" = 0 ] || die 2 "refusing: could not record port $TE_PORT in the claim on $te_pid (claim_set_port exit $te_rc: the claim changed meanwhile); test env file not written"
    te_tmp="$(mktemp "$TE_DIR/.test.env.tmp.XXXXXX")"
    chmod 0644 "$te_tmp"   # mktemp makes it 0600; a test container running as another uid reads it
    {
      printf 'ASDLC_RUN_KEY=%s\n' "$te_key"
      printf 'ASDLC_TEST_DB_SUFFIX=%s\n' "$te_suffix"
      printf 'ASDLC_TEST_PORT=%s\n' "$TE_PORT"
      asdlc_test_env_lines "$TEST_ENV" "$te_key" "$te_suffix" "$TE_PORT"
    } > "$te_tmp"
    mv -f "$te_tmp" "$TE_FILE"; te_tmp=""
    printf 'path: %s\nkey: %s\nport: %s\n' "$TE_FILE" "$te_key" "$TE_PORT"
    # Another build in this checkout, and nothing would keep the two apart: one line, nothing changed.
    if [ -n "$TE_OTHERS" ] && [ -z "$TEST_ENV" ] && ! asdlc_test_env_refs "$TREE" >/dev/null; then
      echo "warn: builds ${TE_OTHERS# } also hold claims in this checkout, and nothing keeps their tests apart: TEST_ENV is unset and no test settings read .asdlc/test.env, ASDLC_TEST_DB_SUFFIX or ASDLC_TEST_PORT (recipes: the Jira guide, Per-run test settings)"
    fi
    ;;
esac
