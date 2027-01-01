# shellcheck shell=bash
# The TEST_ENV grammar and the test-settings scan (parallel builds), sourced (never run) by
# jira/scripts/lib.sh, so by every script that sources it: scripts/test-env.sh (write) and
# jira/scripts/jira-setup.sh (check). Moved here from lib.sh in 1.16.0. The TEST_ENV key itself (the
# allowlist and its empty default) stays in lib.sh with the other config keys. No shell options set;
# written for bash 3.2. The grammar functions have no dependencies. Since 1.31.0 the suffix and port
# helpers (te_suffix_of, te_pick_port and the port probe seam, te_build_held, te_collect_claim_ports;
# moved here from test-env.sh) and the review state helpers (asdlc_rts_*) also live here, for
# scripts/test-env.sh, scripts/review-tests.sh and gc-lib.sh; they call plan-lib.sh's re_ok and
# claim-lib.sh's claim_each, claim_here, HAVE_ME and ME_* at run time, so a caller that uses them has
# sourced those (the grammar functions still need nothing). Like the rest of this file they never
# exit: they return a status (te_pick_port sets TE_PICK_ERR and the caller dies with it).

# TEST_ENV (parallel builds): extra test settings that scripts/test-env.sh writes into a
# build's <tree>/.asdlc/test.env. One line of space-separated NAME=template pairs, for example
#   TEST_ENV=DB_TEST_NAME=app_test{suffix} DEV_PORT={port}
# A name matches ^[A-Z][A-Z0-9_]*$, appears once, and is none of PATH, LD_*, DYLD_*, BASH_ENV, ENV,
# NODE_OPTIONS, PYTHON*, GIT_*, HOME, SHELL, IFS, or ASDLC_* (reserved for the file's own lines).
# A template is literal text plus the placeholders {key} (the run id), {suffix} (the test DB suffix)
# and {port} (the run's port), nothing else in braces. It may not hold $, a backtick, a quote, a
# backslash, or a newline, tab or other control character. Values are data: they are never
# sourced, evaluated or expanded by a shell, only substituted by asdlc_test_env_lines.
# asdlc_test_env_check <value>: 0 when every pair is good (an empty value is good); else 1, with one
# line on stderr naming TEST_ENV and the bad pair. It never exits: jira-setup.sh check reports it.
asdlc_test_env_check() {
  local v="$1" rest pair name tpl seen=" " shown
  if ( LC_ALL=C; [[ $v == *[[:cntrl:]]* ]] ); then
    shown="$(printf '%s' "$v" | LC_ALL=C tr -c '[:print:]' '?')"
    echo "TEST_ENV '$shown' is refused: it holds a tab, newline or other control character (pairs are separated by single spaces)" >&2
    return 1
  fi
  rest="$v"
  while [ -n "$rest" ]; do
    pair="${rest%% *}"
    if [ "$pair" = "$rest" ]; then rest=""; else rest="${rest#* }"; fi
    [ -n "$pair" ] || continue
    case "$pair" in
      *=*) ;;
      *) echo "TEST_ENV pair '$pair' is refused: it is not NAME=template" >&2; return 1 ;;
    esac
    name="${pair%%=*}"; tpl="${pair#*=}"
    if ! ( LC_ALL=C; [[ $name =~ ^[A-Z][A-Z0-9_]*$ ]] ); then
      echo "TEST_ENV pair '$pair' is refused: the name must match ^[A-Z][A-Z0-9_]*\$" >&2; return 1
    fi
    case "$name" in
      PATH|BASH_ENV|ENV|NODE_OPTIONS|HOME|SHELL|IFS|LD_*|DYLD_*|PYTHON*|GIT_*|ASDLC_*)
        echo "TEST_ENV pair '$pair' is refused: $name is a denied name (PATH, LD_*, DYLD_*, BASH_ENV, ENV, NODE_OPTIONS, PYTHON*, GIT_*, HOME, SHELL, IFS and the reserved ASDLC_*)" >&2
        return 1 ;;
    esac
    case "$seen" in *" $name "*) echo "TEST_ENV pair '$pair' is refused: $name is set twice" >&2; return 1 ;; esac
    seen="$seen$name "
    case "$tpl" in
      *'$'*|*'`'*|*'"'*|*"'"*|*'\'*)
        echo "TEST_ENV pair '$pair' is refused: a template may not hold \$, a backtick, a quote or a backslash (values are data, never expanded)" >&2
        return 1 ;;
    esac
    tpl="${tpl//\{key\}/}"; tpl="${tpl//\{suffix\}/}"; tpl="${tpl//\{port\}/}"
    case "$tpl" in
      *'{'*|*'}'*) echo "TEST_ENV pair '$pair' is refused: the only placeholders are {key}, {suffix} and {port}" >&2; return 1 ;;
    esac
  done
  return 0
}

# asdlc_test_env_lines <value> <key> <suffix> <port>: one NAME=value line per pair of a value that
# asdlc_test_env_check accepted, with the placeholders replaced by plain string substitution.
asdlc_test_env_lines() {
  local rest="$1" key="$2" suffix="$3" port="$4" pair tpl
  while [ -n "$rest" ]; do
    pair="${rest%% *}"
    if [ "$pair" = "$rest" ]; then rest=""; else rest="${rest#* }"; fi
    [ -n "$pair" ] || continue
    tpl="${pair#*=}"
    tpl="${tpl//\{key\}/$key}"; tpl="${tpl//\{suffix\}/$suffix}"; tpl="${tpl//\{port\}/$port}"
    printf '%s=%s\n' "${pair%%=*}" "$tpl"
  done
}

# asdlc_test_env_refs <tree>: the project's test settings that read a build's test env file. It
# looks at the settings, conftest, .env* and test-config files of <tree> (git ls-files: tracked, or
# untracked and not ignored; plus the .env* files at the top, which are usually ignored) and prints,
# one per line relative to <tree>, each one that holds one of the literal strings .asdlc/test.env,
# ASDLC_TEST_DB_SUFFIX or ASDLC_TEST_PORT. It also looks at every other text file under the top-level
# tests/, test/ and spec/ directories (a test helper such as tests/asdlc_env.py that loads the file,
# 1.15.0), for the literal .asdlc/test.env only. Returns 1 when none does. Read-only: git ls-files and
# grep -F, nothing else. Used by scripts/test-env.sh write (its warning) and jira-setup.sh check.
# Since 1.16.0 it skips a symbolic link and a file under a linked directory (either may point
# outside <tree>; git lists a link as a file and grep would follow it), and every path with a
# node_modules segment (installed packages, not the project's settings).
asdlc_test_env_refs() {
  local tree="$1" f d seen=" " found=1 test_dir
  while IFS= read -r -d '' f; do
    case "/$f/" in */node_modules/*) continue ;; esac
    case "$seen" in *" $f "*) continue ;; esac
    seen="$seen$f "
    test_dir=0
    case "${f##*/}" in
      conftest.py|*settings*.py|.env|.env.*|pytest.ini|tox.ini|setup.cfg|pyproject.toml|package.json) ;;
      jest.config.*|jest.setup.*|vitest.config.*|vitest.setup.*|playwright.config.*|cypress.config.*) ;;
      .mocharc*|karma.conf.*|setupTests.*|setup-tests.*|test-setup.*|test_setup.*|phpunit.xml*) ;;
      spec_helper.rb|rails_helper.rb) ;;
      *) case "$f" in
           */settings/*.py) ;;
           tests/*|test/*|spec/*) test_dir=1 ;;
           *) continue ;;
         esac ;;
    esac
    [ -f "$tree/$f" ] && [ ! -L "$tree/$f" ] || continue
    d="$f"   # nor a file reached through a linked directory (one swapped in after git listed it)
    while [ "${d%/*}" != "$d" ]; do d="${d%/*}"; [ ! -L "$tree/$d" ] || continue 2; done
    if [ "$test_dir" = 1 ]; then
      grep -qIF -e '.asdlc/test.env' -- "$tree/$f" 2>/dev/null || continue
    elif ! grep -qF -e '.asdlc/test.env' -e 'ASDLC_TEST_DB_SUFFIX' -e 'ASDLC_TEST_PORT' -- "$tree/$f" 2>/dev/null; then
      continue
    fi
    printf '%s\n' "$f"; found=0
  done < <(git -C "$tree" ls-files -z -co --exclude-standard 2>/dev/null
           for f in "$tree"/.env "$tree"/.env.*; do if [ -f "$f" ]; then printf '%s\0' "${f##*/}"; fi; done)
  return "$found"
}

# ---- the port and the suffix (moved here from scripts/test-env.sh in 1.31.0) -------------------------
TE_PORT_LO=8100; TE_PORT_N=800

# A claim counts when it is held for building and is not known dead: mine, live or other-host (the
# claims plan-state.sh holds-build lists). A record that cannot be read (unknown, CL_MALFORMED=1: a
# newer asdlc's or a damaged one, D4) counts too, whatever its purpose, since it may be a live build:
# its file is not cleared or replaced. A planning claim, a dead one and a claim still being written
# (unknown with no record yet) do not count. Called by claim_each (the CL_* of the claim).
te_build_held() {
  if [ "$CL_STATE" = unknown ] && [ "${CL_MALFORMED:-0}" = 1 ]; then return 0; fi
  [ "$CL_PURPOSE" = build ] || return 1
  case "$CL_STATE" in mine|live|other-host) return 0 ;; esac
  return 1
}

# The ports recorded in every other build claim held in this checkout (this session's on another
# plan, live, or on another host; dead claims do not count): TE_TAKEN, " <p> <p> ... "; the IDs
# of those claims, whether or not they record a port: TE_OTHERS (for the warning); and the suffix
# of each key they record: TE_SUFFIXES, " <suffix>:<ID> ...". The port and the key are the record's
# port and key, which claim_state reads (CL_PORT, CL_KEY; empty when absent or malformed). A record
# that does not parse is unknown: it counts as held (te_build_held), but it has no port or key to
# read, so it blocks none.
# Since 1.31.0 the review trees count too: the port of every review state (plans/<id>/review-tests.state,
# scripts/review-tests.sh) whose owner is not dead is added to TE_TAKEN, and its suffix goes to
# TE_RSUFFIXES, " <suffix>:<review id> ...". A review's state is the only thing that holds its port and
# suffix, so a dead owner's frees them (gc lists the tree). TE_OTHERS and TE_SUFFIXES are builds only.
te_ports_one() {
  [ "$1" != "$TE_OWN" ] || return 0
  te_build_held || return 0
  TE_OTHERS="$TE_OTHERS $1"
  [ -z "$CL_PORT" ] || TE_TAKEN="$TE_TAKEN$CL_PORT "
  [ -z "$CL_KEY" ] || TE_SUFFIXES="$TE_SUFFIXES$(te_suffix_of "$CL_KEY"):$1 "
  return 0
}
te_rports_one() {  # <review id>, called by asdlc_rts_each
  [ "$1" != "${TE_OWN_REVIEW:-}" ] || return 0
  [ "$RTS_OK" = 1 ] || return 0
  asdlc_rts_owner
  [ "$RTS_OWNER" != dead ] || return 0
  TE_TAKEN="$TE_TAKEN$RTS_PORT "
  TE_RSUFFIXES="$TE_RSUFFIXES$RTS_SUFFIX:$1 "
  return 0
}
te_collect_claim_ports() {  # <own plan ID> [<own review id>]
  TE_OWN="$1"; TE_OWN_REVIEW="${2:-}"; TE_TAKEN=" "; TE_OTHERS=""; TE_SUFFIXES=" "; TE_RSUFFIXES=" "
  claim_each te_ports_one plans
  asdlc_rts_each te_rports_one plans
}

# The database suffix of run key $1: _ then the key lowercased, every character outside [a-z0-9_]
# made '_'. A key over 40 characters keeps its first 31, then '_' and the 8 hex digits of its cksum,
# so two long keys that share a prefix still differ.
te_suffix_of() {
  local s h
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9_' '_')"
  if [ "${#1}" -gt 40 ]; then
    h="$(printf '%s' "$1" | cksum | awk '{print $1}')"
    s="${s:0:31}_$(printf '%08x' "$h")"
  fi
  printf '_%s\n' "$s"
}

# The port probe seam, looked at once, when a port is first picked (clear and show never print about it:
# callers such as run-state.sh read their combined output).
TE_PROBE=""; TE_PROBE_SET=0
te_probe_init() {
  [ "$TE_PROBE_SET" = 0 ] || return 0
  TE_PROBE_SET=1
  [ -n "${ASDLC_PORT_PROBE:-}" ] || return 0
  if [ "${ASDLC_TEST_FIXTURE_CHECK:-}" != 1 ]; then
    echo "warn: ASDLC_PORT_PROBE is a test seam, honoured only with ASDLC_TEST_FIXTURE_CHECK=1; using the built-in probe" >&2
  elif [ -f "$ASDLC_PORT_PROBE" ] && [ -x "$ASDLC_PORT_PROBE" ]; then TE_PROBE="$ASDLC_PORT_PROBE"
  else echo "warn: ASDLC_PORT_PROBE is not an executable file; using the built-in probe" >&2; fi
}
te_port_busy() {  # <port>: 0 when something listens on it
  if [ -n "$TE_PROBE" ]; then "$TE_PROBE" "$1" >/dev/null 2>&1; return; fi
  if command -v lsof >/dev/null 2>&1; then lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; return; fi
  ( exec 3<>"/dev/tcp/127.0.0.1/$1" ) 2>/dev/null
}
# te_pick_port <id>: TE_PORT, skipping the ports in TE_TAKEN (te_collect_claim_ports first). Returns 1
# with the refusal text in TE_PICK_ERR when no port is free (the caller dies 2 with it).
te_pick_port() {
  local h start i p
  te_probe_init
  h="$(printf '%s' "$1" | cksum | awk '{print $1}')"
  start=$((h % TE_PORT_N)); i=0
  while [ "$i" -lt "$TE_PORT_N" ]; do
    p=$((TE_PORT_LO + (start + i) % TE_PORT_N)); i=$((i + 1))
    case "$TE_TAKEN" in *" $p "*) continue ;; esac
    if te_port_busy "$p"; then continue; fi
    TE_PORT="$p"; TE_PICK_ERR=""; return 0
  done
  TE_PICK_ERR="refusing: no free port in $TE_PORT_LO-$((TE_PORT_LO + TE_PORT_N - 1)) after $TE_PORT_N tries (claimed by other builds or in use); nothing written"
  return 1
}

# ---- the review state (scripts/review-tests.sh, 1.31.0) ---------------------------------------------
# plans/<id>/review-tests.state: "key: value" lines, data only, never sourced, one line per key:
#   version: 1   id   session   pid   lstart   host   [machine_h]   head   base   head_path   base_path
#   key   suffix   port   since
# The owner is the session that prepared the review trees (claim-lib.sh's session, pid, lstart, host and
# machine_h, judged by the claim rule: asdlc_rts_owner).
# asdlc_rts_read <file>: sets RTS_ID RTS_SESSION RTS_PID RTS_LSTART RTS_HOST RTS_MACHINE_H RTS_HEAD RTS_BASE
# RTS_HEAD_PATH RTS_BASE_PATH RTS_KEY RTS_SUFFIX RTS_PORT RTS_SINCE and returns 0 when the file is a plain file
# that holds every required key once with a well-formed value; returns 1 (the RTS_* empty) otherwise.
asdlc_rts_read() {
  local LC_ALL=C f="$1" line k v seen=" " n=0
  RTS_ID=""; RTS_SESSION=""; RTS_PID=""; RTS_LSTART=""; RTS_HOST=""; RTS_MACHINE_H=""; RTS_HEAD=""; RTS_BASE=""
  RTS_HEAD_PATH=""; RTS_BASE_PATH=""; RTS_KEY=""; RTS_SUFFIX=""; RTS_PORT=""; RTS_SINCE=""
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1)); [ "$n" -le 40 ] || { asdlc_rts__clear; return 1; }
    case "$line" in *": "*) ;; *) asdlc_rts__clear; return 1 ;; esac
    k="${line%%: *}"; v="${line#*: }"
    case "$seen" in *" $k "*) asdlc_rts__clear; return 1 ;; esac
    seen="$seen$k "
    case "$v" in *[[:cntrl:]]*) asdlc_rts__clear; return 1 ;; esac
    case "$k" in
      version) [ "$v" = 1 ] || { asdlc_rts__clear; return 1; } ;;
      id) [[ $v =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]] || { asdlc_rts__clear; return 1; }; RTS_ID="$v" ;;
      session) [[ $v =~ ^[A-Za-z0-9_-]+$ ]] || { asdlc_rts__clear; return 1; }; RTS_SESSION="$v" ;;
      pid) [[ $v =~ ^[0-9]{1,10}$ ]] || { asdlc_rts__clear; return 1; }; RTS_PID="$v" ;;
      lstart) [ -n "$v" ] || { asdlc_rts__clear; return 1; }; RTS_LSTART="$v" ;;
      host) [[ $v =~ ^[A-Za-z0-9._-]+$ ]] || { asdlc_rts__clear; return 1; }; RTS_HOST="$v" ;;
      machine_h) [[ $v =~ ^[0-9a-f]{32}$ ]] || { asdlc_rts__clear; return 1; }; RTS_MACHINE_H="$v" ;;
      head) [[ $v =~ ^[0-9a-f]{40}$ ]] || { asdlc_rts__clear; return 1; }; RTS_HEAD="$v" ;;
      base) [[ $v =~ ^[0-9a-f]{40}$ ]] || { asdlc_rts__clear; return 1; }; RTS_BASE="$v" ;;
      head_path) [[ $v =~ ^/.+$ ]] || { asdlc_rts__clear; return 1; }; RTS_HEAD_PATH="$v" ;;
      base_path) [[ $v =~ ^/.+$ ]] || { asdlc_rts__clear; return 1; }; RTS_BASE_PATH="$v" ;;
      key) [[ $v =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || { asdlc_rts__clear; return 1; }; RTS_KEY="$v" ;;
      suffix) [[ $v =~ ^_[a-z0-9_]{1,40}$ ]] || { asdlc_rts__clear; return 1; }; RTS_SUFFIX="$v" ;;
      port) [[ $v =~ ^[1-9][0-9]{0,4}$ ]] && [ "$v" -le 65535 ] || { asdlc_rts__clear; return 1; }; RTS_PORT="$v" ;;
      since) [[ $v =~ ^[0-9T:Z-]+$ ]] || { asdlc_rts__clear; return 1; }; RTS_SINCE="$v" ;;
      *) ;;   # an unknown key is ignored, so a later version can add one
    esac
  done < "$f"
  for k in version id session pid lstart host head base head_path base_path key suffix port since; do
    case "$seen" in *" $k "*) ;; *) asdlc_rts__clear; return 1 ;; esac
  done
  return 0
}
asdlc_rts__clear() {
  RTS_ID=""; RTS_SESSION=""; RTS_PID=""; RTS_LSTART=""; RTS_HOST=""; RTS_MACHINE_H=""; RTS_HEAD=""; RTS_BASE=""
  RTS_HEAD_PATH=""; RTS_BASE_PATH=""; RTS_KEY=""; RTS_SUFFIX=""; RTS_PORT=""; RTS_SINCE=""
}

# asdlc_rts_owner: who owns the state asdlc_rts_read just parsed, in RTS_OWNER, by the claim rule (claim-lib.sh,
# claim_state): other-host (another machine: the machine_h of both when both have one, else the host name;
# never judged dead), mine (this session's id, even when its process is gone: a resumed session), live (its
# process runs with the recorded start time, and it is not this session) or dead. Call claim_me first (HAVE_ME
# and ME_SID; claim_each sets them too).
asdlc_rts_owner() {
  local same=0
  claim_here
  if [ -n "$RTS_MACHINE_H" ] && [ -n "$HERE_MACHINE_H" ]; then
    if [ "$RTS_MACHINE_H" = "$HERE_MACHINE_H" ]; then same=1; fi
  elif [ "$RTS_HOST" = "$HERE_HOST" ]; then
    same=1
  fi
  if [ "$same" = 0 ]; then
    if [ "${HAVE_ME:-0}" = 1 ] && [ "$RTS_SESSION" = "${ME_SID:-}" ] && [ "$RTS_PID" = "${ME_PID:-}" ] \
       && [ "$RTS_LSTART" = "${ME_LSTART:-}" ] && asdlc_pid_live "$RTS_PID" "$RTS_LSTART"; then
      RTS_OWNER=mine; return 0
    fi
    RTS_OWNER=other-host; return 0
  fi
  if [ "${HAVE_ME:-0}" = 1 ] && [ "$RTS_SESSION" = "${ME_SID:-}" ]; then RTS_OWNER=mine
  elif asdlc_pid_live "$RTS_PID" "$RTS_LSTART"; then RTS_OWNER=live
  else RTS_OWNER=dead; fi
  return 0
}

# asdlc_rts_each <fn> [<plans dir>]: calls "<fn> <review id>" for every plans/<id>/review-tests.state (a symbolic link,
# or one under a symbolic link, is skipped), after asdlc_rts_read: RTS_OK is 1 when it parsed (the RTS_* are set),
# 0 when it is damaged (the RTS_* are empty: a caller treats it as held, with nothing to read). The id is the
# directory's name. A non-zero status from <fn> stops the walk and is returned. Returns 0 when there is nothing.
asdlc_rts_each() {
  local fn="$1" dir="${2:-plans}" f id rc
  if [ -z "${HAVE_ME+set}" ]; then HAVE_ME=0; if claim_me; then HAVE_ME=1; fi; fi
  [ ! -L "$dir" ] || return 0
  for f in "$dir"/*/review-tests.state; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    id="${f%/review-tests.state}"; id="${id##*/}"
    [ ! -L "$dir/$id" ] || continue
    if asdlc_rts_read "$f"; then RTS_OK=1; else RTS_OK=0; fi
    rc=0; "$fn" "$id" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done
  return 0
}
