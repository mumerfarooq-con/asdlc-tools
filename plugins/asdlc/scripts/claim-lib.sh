# shellcheck shell=bash
# Claims (parallel builds, D-P4): the owner-record helpers shared by scripts/plan-state.sh (per-plan
# claims, plans/<ID>/.run.lock) and jira/scripts/run-state.sh (run registrations,
# plans/.runs/<session>, and the claim checks of reset-executing, start-branch, next-slice, unlock
# and status). Sourced, never run. The sourcing script sources plan-lib.sh first (die, re_ok, and the
# EXIT trap that removes $otmp) and owns the shell options. The record format, the states and the
# takeover rules are documented in plan-state.sh's header ("Claims").
#
# The caller sets CL_PARENT and CL_DIR (claim_paths does it for the plan in $plan) and CLAIM_KIND:
# "plan" (the default) reads records whose purpose is build or plan; "run" reads run registrations,
# whose purpose is run. A record of the other kind is malformed for the reader.
. "$(dirname "${BASH_SOURCE[0]}")/session-lib.sh"

CLAIM_GRACE=60   # seconds a lock directory without a readable owner record counts as being written

# This session: ME_PID, ME_LSTART, ME_SID, ME_HOST, ME_LABEL. Returns 1 when there is no session.
claim_me() {
  ME_PID="$(asdlc_session_pid)" || return 1
  ME_LSTART="$(asdlc_pid_lstart "$ME_PID")" || return 1
  ME_SID="$(asdlc_session_id)" || return 1
  ME_HOST="$(claim_host)"
  ME_LABEL="${ME_SID:0:8}@${ME_HOST%%.*}"
}
# The host name as it is recorded: [A-Za-z0-9._-] only, so it never breaks a record line.
claim_host() {
  local h; h="$(asdlc_host)"
  h="$(printf '%s' "$h" | LC_ALL=C tr -c 'A-Za-z0-9._-' '_')"
  [ -n "$h" ] || h=unknown
  printf '%s\n' "$h"
}

# The claim paths of the plan in $plan: CL_ID, CL_PARENT (plans/<ID>), CL_DIR (plans/<ID>/.run.lock).
# Returns 1 for a plan path that does not end .plan.md (such a plan has no claim).
claim_paths() {
  case "$plan" in *.plan.md) ;; *) return 1 ;; esac
  CL_ID="$(basename "$plan" .plan.md)"
  CL_PARENT="${plan%.plan.md}"
  CL_DIR="$CL_PARENT/.run.lock"
}

# Parse an owner record held in $1 (the file's text). Sets R_SESSION R_PID R_LSTART R_HOST
# R_PURPOSE R_RUN R_SINCE. Returns 1 unless all seven fields are present once and well formed.
# Unknown keys are ignored (a later version may add fields).
claim_parse() {
  local line k v rest seen=" "
  R_SESSION=""; R_PID=""; R_LSTART=""; R_HOST=""; R_PURPOSE=""; R_RUN=""; R_SINCE=""
  # Split with parameter expansion: a here-document would need a writable TMPDIR.
  rest="$1"$'\n'
  while [ -n "$rest" ]; do
    line="${rest%%$'\n'*}"; rest="${rest#*$'\n'}"
    k="${line%%: *}"; v="${line#*: }"
    [ "$k" != "$line" ] || return 1
    case "$k" in
      session|pid|lstart|host|purpose|run|since)
        case "$seen" in *" $k "*) return 1 ;; esac
        seen="$seen$k " ;;
      *) continue ;;
    esac
    case "$k" in
      session) re_ok "$v" '^[A-Za-z0-9_-]+$' || return 1; R_SESSION="$v" ;;
      pid) re_ok "$v" '^[0-9]{1,10}$' || return 1; R_PID="$v" ;;
      lstart) re_ok "$v" '^[^[:cntrl:]]+$' || return 1; R_LSTART="$v" ;;
      host) re_ok "$v" '^[A-Za-z0-9._-]+$' || return 1; R_HOST="$v" ;;
      purpose) case "${CLAIM_KIND:-plan}:$v" in plan:build|plan:plan|run:run) R_PURPOSE="$v" ;; *) return 1 ;; esac ;;
      run) re_ok "$v" '^[A-Za-z0-9@._-]+$' || return 1; R_RUN="$v" ;;
      since) re_ok "$v" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1; R_SINCE="$v" ;;
    esac
  done
  # any order, as long as all seven are there
  for k in session pid lstart host purpose run since; do
    case "$seen" in *" $k "*) ;; *) return 1 ;; esac
  done
}

claim_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

# The state of the claim on $plan as seen by this session. Sets CL_STATE to none, mine, resumable
# (dead, and recorded under this session's id), live, dead, other-host or unknown (no or a malformed
# record, younger than CLAIM_GRACE; mine also covers this session's own live record written under
# an earlier host name), plus CL_LABEL, CL_HOST, CL_PURPOSE, CL_RAW (the record's text,
# empty when there is none) and CL_HASREC (1 when an owner file exists). Uses ME_* when HAVE_ME=1.
# Dies 2 on a lock path that is a symbolic link or not a directory.
claim_state() {
  local m now
  CL_STATE=none; CL_LABEL=""; CL_HOST=""; CL_PURPOSE=""; CL_RAW=""; CL_HASREC=0
  [ ! -L "$CL_PARENT" ] || die 2 "refusing: $CL_PARENT is a symbolic link"
  if [ -L "$CL_DIR" ] || { [ -e "$CL_DIR" ] && [ ! -d "$CL_DIR" ]; }; then
    die 2 "refusing: $CL_DIR is not a plain directory (a claim is a directory); a human can remove it"
  fi
  [ -d "$CL_DIR" ] || return 0
  if [ -f "$CL_DIR/owner" ] && [ ! -L "$CL_DIR/owner" ]; then
    CL_HASREC=1
    CL_RAW="$(cat "$CL_DIR/owner" 2>/dev/null)" || CL_RAW=""
  fi
  if [ -z "$CL_RAW" ] || ! claim_parse "$CL_RAW"; then
    # No record, or a malformed one: a claim being written, or one whose writer crashed.
    CL_LABEL=unknown; CL_HOST=unknown
    m="$(claim_mtime "$CL_DIR")" || m=""; now="$(date +%s)"
    if re_ok "$m" '^[0-9]+$' && [ $((now - m)) -ge "$CLAIM_GRACE" ]; then CL_STATE=dead; else CL_STATE=unknown; fi
    [ -d "$CL_DIR" ] || CL_STATE=none
    return 0
  fi
  CL_LABEL="$R_RUN"; CL_HOST="$R_HOST"; CL_PURPOSE="$R_PURPOSE"
  if [ "$R_HOST" != "$(claim_host)" ]; then
    # This session's own live process, recorded before the host name changed (a VPN or network
    # switch on macOS changes uname -n): the same session id, PID and start time, live in this
    # process table, can only be this process. Any other record from another host stays other-host.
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

# An owner record for this session, for purpose $1 into the file $2.
claim_record() {
  printf 'session: %s\npid: %s\nlstart: %s\nhost: %s\npurpose: %s\nrun: %s\nsince: %s\n' \
    "$ME_SID" "$ME_PID" "$ME_LSTART" "$ME_HOST" "$1" "$ME_LABEL" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$2"
}

# Write this session's record (purpose $1) over the lock's owner file: temp file in the lock
# directory, then mv. Only for a claim this session holds (a fresh mkdir, or mine).
claim_write() {
  otmp="$CL_DIR/owner.tmp.$$"
  claim_record "$1" "$otmp"
  mv -f "$otmp" "$CL_DIR/owner"; otmp=""
}

# Take over the claim judged dead or resumable (CL_RAW, CL_HASREC from claim_state) for purpose $1.
# Returns 1 when another process changed the claim first (the caller looks again).
claim_takeover() {
  local reap
  if [ "$CL_HASREC" = 1 ]; then
    reap="$CL_DIR/owner.reap.$$.$RANDOM"
    mv "$CL_DIR/owner" "$reap" 2>/dev/null || return 1
    if [ "$(cat "$reap" 2>/dev/null)" != "$CL_RAW" ]; then
      # Not the record judged dead: someone else took it over in between. Put it back.
      ln "$reap" "$CL_DIR/owner" 2>/dev/null || true
      rm -f "$reap"
      return 1
    fi
    rm -f "$reap"
  fi
  otmp="$CL_DIR/owner.tmp.$$"
  claim_record "$1" "$otmp"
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
    unknown) echo "a claim still being written (no owner record yet)" ;;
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
# Needs no session. The record is moved aside and compared with the one judged dead (a lock with no
# record gets a placeholder through ln), so the lock never looks free or dead while it goes, and a
# claim taken over in between is put back and kept. Returns 1 when the claim changed first.
claim_reap() {
  local reap
  if [ "$CL_HASREC" = 1 ]; then
    reap="$CL_DIR/owner.reap.$$.$RANDOM"
    mv "$CL_DIR/owner" "$reap" 2>/dev/null || return 1
    if [ "$(cat "$reap" 2>/dev/null)" != "$CL_RAW" ]; then
      ln "$reap" "$CL_DIR/owner" 2>/dev/null || true
      rm -f "$reap"
      return 1
    fi
  else
    otmp="$CL_DIR/owner.tmp.$$"
    printf 'reaping: %s\n' "$$" > "$otmp"
    if ! ln "$otmp" "$CL_DIR/owner" 2>/dev/null; then rm -f "$otmp"; otmp=""; return 1; fi
    rm -f "$otmp"; otmp=""
  fi
  claim_remove
}
