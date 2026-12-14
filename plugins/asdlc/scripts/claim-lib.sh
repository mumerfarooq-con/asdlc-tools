# shellcheck shell=bash
# Claims (parallel builds, D-P4): the owner-record helpers shared by scripts/plan-state.sh (per-plan
# claims, plans/<ID>/.run.lock) and jira/scripts/run-state.sh (run registrations,
# plans/.runs/<session>, and the claim checks of reset-executing, start-branch, next-slice, unlock
# and status). Sourced, never run. The sourcing script owns the shell options and sources plan-lib.sh
# first: die, re_ok, and the EXIT trap that removes $otmp (the temp record a writer below may leave
# when it dies half way; each writer keeps its otmp local, and the trap sees it, so every
# `local otmp` is given a value, "" at the least: under set -u an unset one aborts the trap and turns
# a die's exit code into 1). This file refuses
# to load without them. It sources session-lib.sh itself. This header owns the record format and the
# states; plan-state.sh's header describes what its claim subcommands do with them.
#
# The owner record. A claim is a directory made with one plain mkdir, so exactly one racer wins:
# plans/<ID>/.run.lock for a plan, plans/.runs/<session id> for a run registration. It holds the
# file "owner": "key: value" lines (one space after the colon), one per key, in any order, read as
# data and never sourced. A key given twice, a line without ": ", or a bad value fails the parse.
#   Required:
#     session  CLAUDE_CODE_SESSION_ID, [A-Za-z0-9_-]
#     pid      CLAUDE_PID: the long-lived claude process, never $$; 1-10 digits
#     lstart   that process's start time: ps -o lstart= in UTC and the C locale, spaces squeezed
#     host     uname -n, [A-Za-z0-9._-]: shown to people, and decides "this machine" when either side
#              has no machine id (every 1.13.0 record)
#     purpose  build or plan for a plan claim (CLAIM_KIND=plan, the default); run for a run
#              registration (CLAIM_KIND=run). A record of the other kind does not parse.
#     run      a display label: 8 characters of the session id @ the short host name
#     since    when the claim was taken, UTC, YYYY-MM-DDTHH:MM:SSZ
#   Optional (from 1.14.0; a 1.13.0 record has neither, and a present one must be well formed):
#     machine  a stable machine id, [A-Za-z0-9._:-]{1,128}: the IOPlatformUUID on macOS, else
#              /etc/machine-id; omitted when neither is there. When the record and the reader both
#              have one, it decides "this machine" in place of host, so a host-name change (a VPN or
#              network switch on macOS) no longer turns a claim into other-host.
#     port     the build's test port, 1-65535 (claim_set_port writes it; test-env.sh reads it).
#   Any other key is ignored, so a later version can add one.
# Every write is whole: a temp file in the lock directory, then mv over owner (claim_write,
# claim_set_port), or ln (claim_takeover, claim_reap: ln fails when owner exists, so of two takers
# only one creates it). A reader therefore never sees half a record.
#
# The states (claim_state, as seen by the calling session):
#   none        no lock directory
#   mine        this machine, and its pid + lstart are this session's live process (subagents share
#               it); also this session's own live record written under an earlier host name or
#               machine id (same session id, pid and lstart, live in this process table)
#   live        this machine, its process runs with the recorded lstart, and it is not this session
#   resumable   this machine, its process is gone, and it carries this session's id (a resumed session)
#   dead        this machine, its process is gone (or its PID was reused: the lstart differs)
#   other-host  another machine: never judged dead automatically (a human runs force-release)
#   unknown     a lock directory whose owner is missing or empty (a claim being written, or a crash
#               between the mkdir and the write) while the directory is younger than CLAIM_GRACE; dead
#               after that, with the label "unknown". Also, at any age, an owner that has bytes in it
#               but does not parse, or is not a plain file (written by a newer asdlc, or damaged):
#               CL_MALFORMED=1, and only a human clears it (force-release, or rm for a registration).
#
# The API. Callers set CL_PARENT and CL_DIR (claim_paths does it for the plan in $plan) and
# CLAIM_KIND, call claim_me (HAVE_ME=1 when it succeeds, else 0) and then claim_state, then act.
# claim_guard and claim_set_port do all of that themselves; claim_each walks every plan claim.
if ! declare -F die >/dev/null 2>&1 || ! declare -F re_ok >/dev/null 2>&1 || [ -z "${otmp+set}" ]; then
  echo "claim-lib.sh: source plan-lib.sh first (die, re_ok and the EXIT trap that removes \$otmp)" >&2
  return 2 2>/dev/null || exit 2
fi
. "$(dirname "${BASH_SOURCE[0]}")/session-lib.sh"

CLAIM_GRACE=60   # seconds a lock directory with a missing or empty owner counts as being written
CLAIM_FIELDS="session pid lstart host purpose run since"   # required keys
CLAIM_OPTIONAL="machine port"                              # optional keys

# This session: ME_PID, ME_LSTART, ME_SID, ME_HOST, ME_MACHINE (may be empty), ME_LABEL.
# Returns 1 when there is no session.
claim_me() {
  ME_PID="$(asdlc_session_pid)" || return 1
  ME_LSTART="$(asdlc_pid_lstart "$ME_PID")" || return 1
  ME_SID="$(asdlc_session_id)" || return 1
  claim_here
  ME_HOST="$HERE_HOST"; ME_MACHINE="$HERE_MACHINE"
  ME_LABEL="${ME_SID:0:8}@${ME_HOST%%.*}"
}
# The host name as it is recorded: [A-Za-z0-9._-] only, so it never breaks a record line.
claim_host() {
  local h; h="$(asdlc_host)"
  h="$(printf '%s' "$h" | LC_ALL=C tr -c 'A-Za-z0-9._-' '_')"
  [ -n "$h" ] || h=unknown
  printf '%s\n' "$h"
}
# The machine id as it is recorded, or an empty line when there is none or it has an odd form.
claim_machine() {
  local m; m="$(asdlc_machine_id)" || m=""
  re_ok "$m" '^[A-Za-z0-9._:-]{1,128}$' || m=""
  printf '%s\n' "$m"
}
# This machine, looked up once per process: HERE_HOST, HERE_MACHINE (may be empty).
claim_here() {
  [ "${CLAIM_HERE_SET:-0}" = 1 ] && return 0
  HERE_HOST="$(claim_host)"; HERE_MACHINE="$(claim_machine)"; CLAIM_HERE_SET=1
}

# The claim paths of the plan in $plan: CL_ID, CL_PARENT (plans/<ID>), CL_DIR (plans/<ID>/.run.lock).
# Returns 1 for a plan path that does not end .plan.md (such a plan has no claim).
claim_paths() {
  case "$plan" in *.plan.md) ;; *) return 1 ;; esac
  CL_ID="$(basename "$plan" .plan.md)"
  CL_PARENT="${plan%.plan.md}"
  CL_DIR="$CL_PARENT/.run.lock"
}

# Parse an owner record held in $1 (the file's text), as the header above defines it. Sets R_SESSION
# R_PID R_LSTART R_HOST R_PURPOSE R_RUN R_SINCE, and R_MACHINE and R_PORT (empty when absent).
# Returns 1 unless every required key is there once and every known key is well formed.
claim_parse() {
  local line k v rest seen=" "
  claim_clear_r
  # Split with parameter expansion: a here-document would need a writable TMPDIR.
  rest="$1"$'\n'
  while [ -n "$rest" ]; do
    line="${rest%%$'\n'*}"; rest="${rest#*$'\n'}"
    k="${line%%: *}"; v="${line#*: }"
    [ "$k" != "$line" ] || return 1
    case " $CLAIM_FIELDS $CLAIM_OPTIONAL " in
      *" $k "*)
        case "$seen" in *" $k "*) return 1 ;; esac
        seen="$seen$k " ;;
      *) continue ;;   # an unknown key (or an empty one): ignored
    esac
    case "$k" in
      session) re_ok "$v" '^[A-Za-z0-9_-]+$' || return 1; R_SESSION="$v" ;;
      pid) re_ok "$v" '^[0-9]{1,10}$' || return 1; R_PID="$v" ;;
      lstart) re_ok "$v" '^[^[:cntrl:]]+$' || return 1; R_LSTART="$v" ;;
      host) re_ok "$v" '^[A-Za-z0-9._-]+$' || return 1; R_HOST="$v" ;;
      purpose) case "${CLAIM_KIND:-plan}:$v" in plan:build|plan:plan|run:run) R_PURPOSE="$v" ;; *) return 1 ;; esac ;;
      run) re_ok "$v" '^[A-Za-z0-9@._-]+$' || return 1; R_RUN="$v" ;;
      since) re_ok "$v" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1; R_SINCE="$v" ;;
      machine) re_ok "$v" '^[A-Za-z0-9._:-]{1,128}$' || return 1; R_MACHINE="$v" ;;
      port) claim_port_ok "$v" || return 1; R_PORT="$v" ;;
    esac
  done
  # any order, as long as every required key is there
  for k in $CLAIM_FIELDS; do
    case "$seen" in *" $k "*) ;; *) return 1 ;; esac
  done
}
claim_clear_r() {
  R_SESSION=""; R_PID=""; R_LSTART=""; R_HOST=""; R_PURPOSE=""; R_RUN=""; R_SINCE=""
  R_MACHINE=""; R_PORT=""
}
claim_port_ok() { re_ok "$1" '^[1-9][0-9]{0,4}$' && [ "$1" -le 65535 ]; }

claim_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

# The state of the claim in CL_DIR as seen by this session (the states are in the header). Sets
# CL_STATE, plus CL_LABEL, CL_HOST, CL_PURPOSE, CL_MACHINE and CL_PORT (from the record; empty when
# absent), CL_RAW (the record's text, empty when there is none), CL_HASREC (1 when owner is a plain
# file), CL_MALFORMED (1 for an owner that has bytes in it but does not parse, or is not a plain
# file) and R_* (claim_parse; all empty unless the record parsed). Uses ME_* when HAVE_ME=1.
# Dies 2 on a lock path that is a symbolic link or not a directory.
claim_state() {
  local m now own="$CL_DIR/owner" same parsed=0
  CL_STATE=none; CL_LABEL=""; CL_HOST=""; CL_PURPOSE=""; CL_MACHINE=""; CL_PORT=""
  CL_RAW=""; CL_HASREC=0; CL_MALFORMED=0
  claim_clear_r     # R_* describe this claim's record only (empty when it has none)
  [ ! -L "$CL_PARENT" ] || die 2 "refusing: $CL_PARENT is a symbolic link"
  if [ -L "$CL_DIR" ] || { [ -e "$CL_DIR" ] && [ ! -d "$CL_DIR" ]; }; then
    die 2 "refusing: $CL_DIR is not a plain directory (a claim is a directory); a human can remove it"
  fi
  [ -d "$CL_DIR" ] || return 0
  if [ -L "$own" ] || { [ -e "$own" ] && [ ! -f "$own" ]; }; then
    CL_MALFORMED=1
  elif [ -f "$own" ]; then
    CL_HASREC=1
    CL_RAW="$(cat "$own" 2>/dev/null)" || CL_RAW=""
    # Bytes this reader cannot use (whitespace only, or unreadable) are not an empty record.
    if [ -z "$CL_RAW" ] && [ -s "$own" ]; then CL_MALFORMED=1; fi
  fi
  if [ "$CL_MALFORMED" = 0 ] && [ -n "$CL_RAW" ]; then
    if claim_parse "$CL_RAW"; then
      parsed=1
    elif ! re_ok "$CL_RAW" '^reaping: [0-9]+$'; then
      # (1.13.0's reap placeholder counts as no record: its reaper was removing a dead claim.)
      CL_MALFORMED=1
    fi
  fi
  if [ "$CL_MALFORMED" = 1 ]; then
    # Never judged dead (D4): every legitimate write is whole, so these bytes come from a newer
    # asdlc or from damage, not from a crash.
    CL_LABEL=unknown; CL_HOST=unknown; CL_STATE=unknown
    [ -d "$CL_DIR" ] || CL_STATE=none
    return 0
  fi
  if [ "$parsed" = 0 ]; then
    # No record, or an empty one: a claim being written, or one whose writer crashed.
    CL_LABEL=unknown; CL_HOST=unknown
    m="$(claim_mtime "$CL_DIR")" || m=""; now="$(date +%s)"
    if re_ok "$m" '^[0-9]+$' && [ $((now - m)) -ge "$CLAIM_GRACE" ]; then CL_STATE=dead; else CL_STATE=unknown; fi
    [ -d "$CL_DIR" ] || CL_STATE=none
    return 0
  fi
  CL_LABEL="$R_RUN"; CL_HOST="$R_HOST"; CL_PURPOSE="$R_PURPOSE"; CL_MACHINE="$R_MACHINE"; CL_PORT="$R_PORT"
  claim_here
  # This machine: the machine ids when both sides have one, else the host names (a 1.13.0 record).
  if [ -n "$R_MACHINE" ] && [ -n "$HERE_MACHINE" ]; then
    if [ "$R_MACHINE" = "$HERE_MACHINE" ]; then same=1; else same=0; fi
  else
    if [ "$R_HOST" = "$HERE_HOST" ]; then same=1; else same=0; fi
  fi
  if [ "$same" = 0 ]; then
    # This session's own live process, recorded before the host name (or machine id) changed: the
    # same session id, PID and start time, live in this process table, can only be this process.
    # Any other record from another machine stays other-host.
    if [ "${HAVE_ME:-0}" = 1 ] && [ "$R_SESSION" = "$ME_SID" ] && [ "$R_PID" = "$ME_PID" ] \
       && [ "$R_LSTART" = "$ME_LSTART" ] && asdlc_pid_live "$R_PID" "$R_LSTART"; then
      CL_STATE=mine; return 0
    fi
    CL_STATE=other-host; return 0
  fi
  if asdlc_pid_live "$R_PID" "$R_LSTART"; then
    if [ "${HAVE_ME:-0}" = 1 ] && [ "$R_PID" = "$ME_PID" ] && [ "$R_LSTART" = "$ME_LSTART" ]; then
      CL_STATE=mine
    else
      CL_STATE=live
    fi
  elif [ "${HAVE_ME:-0}" = 1 ] && [ "$R_SESSION" = "$ME_SID" ]; then
    CL_STATE=resumable
  else
    CL_STATE=dead
  fi
}

# An owner record for this session (claim_me first) into the file $2: purpose $1, since $3 (default
# now), port $4 (default none). machine is written when this machine has an id.
claim_record() {
  {
    printf 'session: %s\npid: %s\nlstart: %s\nhost: %s\n' "$ME_SID" "$ME_PID" "$ME_LSTART" "$ME_HOST"
    [ -z "${ME_MACHINE:-}" ] || printf 'machine: %s\n' "$ME_MACHINE"
    printf 'purpose: %s\nrun: %s\nsince: %s\n' "$1" "$ME_LABEL" "${3:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
    [ -z "${4:-}" ] || printf 'port: %s\n' "$4"
  } > "$2"
}

# Write this session's record (purpose $1, port $2 if given) over the lock's owner file: temp file in
# the lock directory, then mv. Only for a claim this session holds (a fresh mkdir, or mine).
claim_write() {
  local otmp="$CL_DIR/owner.tmp.$$"
  claim_record "$1" "$otmp" "" "${2:-}"
  mv -f "$otmp" "$CL_DIR/owner"; otmp=""
}

# Seize the record judged dead or resumable (CL_RAW, CL_HASREC from claim_state), shared by
# claim_takeover and claim_reap. The record is moved aside (a rename, so of two seizers only one gets
# it) and compared with the record that was judged. A record that changed meanwhile (someone else
# took the claim over) is put back, and this returns 1. Otherwise it is deleted and this returns 0;
# the lock then has no owner file until the caller links one in (the D10 window: readers see
# "unknown" for that moment). With no record (CL_HASREC=0) there is nothing to seize: it returns 0,
# and the caller's ln is the compare-and-set.
claim_seize_owner() {
  local reap
  [ "$CL_HASREC" = 1 ] || return 0
  reap="$CL_DIR/owner.reap.$$.$RANDOM"
  mv "$CL_DIR/owner" "$reap" 2>/dev/null || return 1
  if [ "$(cat "$reap" 2>/dev/null)" != "$CL_RAW" ]; then
    ln "$reap" "$CL_DIR/owner" 2>/dev/null || true
    rm -f "$reap"
    return 1
  fi
  rm -f "$reap"
}

# Take over the claim judged dead or resumable for purpose $1 (port $2 if given: a resumed session
# keeps its port). Returns 1 when another process changed the claim first (the caller looks again).
claim_takeover() {
  local otmp=""
  claim_seize_owner || return 1
  otmp="$CL_DIR/owner.tmp.$$"
  claim_record "$1" "$otmp" "" "${2:-}"
  # ln fails when the owner file exists, so of two takers only one creates it.
  if ! ln "$otmp" "$CL_DIR/owner" 2>/dev/null; then rm -f "$otmp"; otmp=""; return 1; fi
  rm -f "$otmp"; otmp=""
  [ -d "$CL_DIR" ]
}

# Remove the lock directory: renamed aside first (one atomic step), then deleted.
claim_remove() {
  local gone="$CL_PARENT/.run.lock.gone.$$.$RANDOM"
  mv "$CL_DIR" "$gone" 2>/dev/null || die 2 "could not remove $CL_DIR"
  rm -rf "$gone"
}

# The holder, for refusals.
claim_holder() {
  case "$CL_STATE" in
    other-host) echo "$CL_LABEL on another host ($CL_HOST, $CL_PURPOSE)" ;;
    unknown)
      if [ "${CL_MALFORMED:-0}" = 1 ]; then
        echo "an owner record this asdlc cannot read (a newer version's, or damaged)"
      else
        echo "a claim still being written (no owner record yet)"
      fi ;;
    *) echo "$CL_LABEL on $CL_HOST ($CL_PURPOSE)" ;;
  esac
}

# Writers call this first: exit 10 when another session holds the plan's claim live.
claim_guard() {
  claim_paths || return 0
  [ -e "$CL_DIR" ] || [ -L "$CL_DIR" ] || return 0
  HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
  claim_state
  case "$CL_STATE" in
    live|other-host|unknown)
      die 10 "refusing: $CL_ID is claimed by $(claim_holder); only that session may write it — nothing written" ;;
  esac
  return 0
}

# Remove a claim judged dead or resumable (CL_RAW, CL_HASREC from claim_state) without taking it:
# reset-executing releases a crashed run's claim this way, and force-unlock a dead run registration.
# Needs no session. After the seize an empty placeholder is linked in as owner, so the lock never
# looks free while it goes and no taker can write a record into it; a claim taken over in between is
# put back and kept. Returns 1 when the claim changed first.
claim_reap() {
  local otmp=""
  claim_seize_owner || return 1
  otmp="$CL_DIR/owner.tmp.$$"
  : > "$otmp"
  if ! ln "$otmp" "$CL_DIR/owner" 2>/dev/null; then rm -f "$otmp"; otmp=""; return 1; fi
  rm -f "$otmp"; otmp=""
  claim_remove
}

# claim_each <fn> [dir]: call "<fn> <ID>" for every plan claim <dir>/<ID>/.run.lock (dir defaults
# to plans), in glob order, after claim_state has set CL_* and R_* for it (CLAIM_KIND=plan). The
# walk's plan variable is local, so <fn> sees the claim's plan path in $plan and the caller's own
# $plan is untouched. A lock path that is a symbolic link or not a directory, and a symlinked
# <dir>/<ID>, are skipped, never followed. Sets HAVE_ME through claim_me when the caller has not.
# Returns 0; dies 2 when <dir> is a symbolic link; a non-zero status from <fn> stops the walk and
# is returned.
claim_each() {
  local fn="$1" dir="${2:-plans}" d id plan rc CLAIM_KIND=plan
  [ ! -L "$dir" ] || die 2 "refusing: $dir is a symbolic link"
  if [ -z "${HAVE_ME+set}" ]; then HAVE_ME=0; if claim_me; then HAVE_ME=1; fi; fi
  for d in "$dir"/*/.run.lock; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    id="${d%/.run.lock}"; id="${id##*/}"
    [ ! -L "$dir/$id" ] || continue
    plan="$dir/$id.plan.md"; claim_paths || continue
    claim_state
    rc=0; "$fn" "$id" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done
  return 0
}

# claim_set_port <plan> <port>: record the build's test port in this session's own claim on <plan>
# (a path ending .plan.md). Only the record changes: same session, purpose and since, this process's
# pid, lstart, host and machine, and port <port> (replacing any earlier one). Written whole through a
# temp file in the lock directory and mv. Sets ME_*, HAVE_ME and CL_* as claim_me and claim_state do;
# the caller's $plan is untouched. Returns 0 written; 10 the claim is not this session's (not
# claimed, another session's, dead, resumable, other-host or unknown: nothing written); 2 bad input
# (a port outside 1-65535, a path not ending .plan.md, no session) or the write failed (the claim
# went meanwhile). Dies 2 on a symlinked or non-directory lock path (claim_state). Two writers in
# this same session can still lose an update (D8, S2).
claim_set_port() {
  local plan="${1-}" port="${2-}" otmp="" CLAIM_KIND=plan
  [ "$#" -eq 2 ] || return 2
  claim_port_ok "$port" || return 2
  claim_paths || return 2
  HAVE_ME=0; if claim_me; then HAVE_ME=1; else return 2; fi
  claim_state
  [ "$CL_STATE" = mine ] || return 10
  otmp="$CL_DIR/owner.tmp.$$"
  if ! claim_record "$R_PURPOSE" "$otmp" "$R_SINCE" "$port" 2>/dev/null; then rm -f "$otmp"; otmp=""; return 2; fi
  if ! mv -f "$otmp" "$CL_DIR/owner" 2>/dev/null; then rm -f "$otmp"; otmp=""; return 2; fi
  otmp=""
}
