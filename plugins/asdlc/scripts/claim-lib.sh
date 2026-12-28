# shellcheck shell=bash
# Claims (parallel builds): the owner-record helpers shared by scripts/plan-state.sh (per-plan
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
# data and never sourced. A line without ": ", or a required key given twice or with a bad value,
# fails the parse (a malformed optional key does not: see below).
#   Required:
#     session  CLAUDE_CODE_SESSION_ID, [A-Za-z0-9_-]
#     pid      CLAUDE_PID: the long-lived claude process, never $$; 1-10 digits
#     lstart   that process's start time: ps -o lstart= in UTC and the C locale, spaces squeezed
#     host     uname -n, [A-Za-z0-9._-]: shown to people, and decides "this machine" when the record
#              and the reader have no machine id of the same kind (every 1.13.0 record)
#     purpose  build or plan for a plan claim (CLAIM_KIND=plan, the default); run for a run
#              registration (CLAIM_KIND=run). A record of the other kind does not parse.
#     run      a display label: 8 characters of the session id @ the short host name
#     since    when the claim was taken, UTC, YYYY-MM-DDTHH:MM:SSZ
#   Optional (machine and port from 1.14.0, key and tree from 1.15.0, machine_h from 1.16.0; an older
#   record lacks them):
#     machine_h  this machine's id, hashed: 32 lower-case hex digits, the start of the SHA-256 of
#              "asdlc-machine:" + the id (asdlc_machine_hash in session-lib.sh). The id is the
#              IOPlatformUUID on macOS, else /etc/machine-id; omitted when neither is there (or no
#              SHA-256 tool is). Written since 1.16.0 in place of machine, so a record never holds the
#              raw id.
#     machine  the raw machine id, [A-Za-z0-9._:-]{1,128}, as 1.14 and 1.15 wrote it. Read, never
#              written: a rewrite (claim_set_fields) or a takeover writes machine_h instead.
#   "This machine" compares like with like: machine_h with the reader's hashed id when both have
#   one, else machine with the reader's raw id when both have one, else host. So a host-name change
#   (a VPN or network switch on macOS) does not turn a claim into other-host, and a 1.14 or 1.15
#   record is still judged by its raw id. (A 1.15 reader sees no machine key in a 1.16 record and
#   judges it by host, as it judges a 1.13.0 record.)
#     port     the build's test port, 1-65535 (test-env.sh write records it; test-env.sh reads it).
#     key      the build's run key, the plan's report id: [A-Za-z0-9][A-Za-z0-9._-]{0,127}
#              (test-env.sh write records it; its clear and write compare it with a file's key).
#     tree     the absolute path of the work tree the build's test env file is in: "/" then no
#              control character, 4096 bytes at most (test-env.sh write records it, after checking it
#              is the top level of a work tree of this repository; clear and show default to it).
#   A malformed optional key (a bad value, or the key given twice) is ignored: the record reads as
#   if that key were absent, so it stays readable whenever the required keys parse (1.15.0; in
#   1.14 one bad optional key made the whole record unreadable). A rewrite (claim_set_fields)
#   leaves the ignored key out. Any other key is ignored too, so a later version can add one.
#   Adding a key touches: CLAIM_OPTIONAL, claim_parse (its check) and claim_clear_r, claim_state
#   (its CL_* copy), claim_record (the name and the line), and claim_set_fields (the keep list).
# Every write is whole: a temp file in the lock directory, then mv over owner (claim_write,
# claim_set_fields, and claim_put_owner for claim_takeover and claim_reap). A reader therefore
# never sees half a record, and, since a rename replaces owner in one step, never a lock without
# its owner while a claim is taken over or reaped (D10, closed in 1.16.0).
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
# claim_guard, claim_guard_final and claim_set_fields do all of that themselves; claim_each walks
# every plan claim.
#
# Exit codes, through the caller's die (plan-lib.sh): 2 refused (claim_state: a lock path, or its
# parent, that is a symbolic link or not a directory; claim_each: a symlinked plans directory;
# claim_remove: the lock directory could not be moved aside); 10 another session holds the claim
# (claim_guard, claim_guard_final: nothing written). Sourced without plan-lib.sh's die, re_ok and
# otmp it returns 2 (exit 2 if run). The other functions return a status: claim_set_fields 0, 10 or
# 2 as its comment says; claim_record 2 on bad input; the rest 0 or 1.
if ! declare -F die >/dev/null 2>&1 || ! declare -F re_ok >/dev/null 2>&1 || [ -z "${otmp+set}" ]; then
  echo "claim-lib.sh: source plan-lib.sh first (die, re_ok and the EXIT trap that removes \$otmp)" >&2
  return 2 2>/dev/null || exit 2
fi
_cld="${BASH_SOURCE[0]%/*}"; [ "$_cld" != "${BASH_SOURCE[0]}" ] || _cld=.   # dirname without a process
. "$_cld/session-lib.sh"

CLAIM_GRACE=60   # seconds a lock directory with a missing or empty owner counts as being written
CLAIM_FIELDS="session pid lstart host purpose run since"   # required keys
CLAIM_OPTIONAL="machine machine_h port key tree"           # optional keys

# This session: ME_PID, ME_LSTART, ME_SID, ME_HOST, ME_MACHINE and ME_MACHINE_H (may be empty),
# ME_LABEL. Returns 1 when there is no session.
claim_me() {
  ME_PID="$(asdlc_session_pid)" || return 1
  ME_LSTART="$(asdlc_pid_lstart "$ME_PID")" || return 1
  ME_SID="$(asdlc_session_id)" || return 1
  claim_here
  ME_HOST="$HERE_HOST"; ME_MACHINE="$HERE_MACHINE"; ME_MACHINE_H="$HERE_MACHINE_H"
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
  claim_machine_ok "$m" || m=""
  printf '%s\n' "$m"
}
# This machine, looked up once per process: HERE_HOST, HERE_MACHINE (the raw id, compared only
# with a 1.14 or 1.15 record's machine) and HERE_MACHINE_H (its hash, the form a record keeps); the
# two may be empty.
claim_here() {
  [ "${CLAIM_HERE_SET:-0}" = 1 ] && return 0
  HERE_HOST="$(claim_host)"; HERE_MACHINE="$(claim_machine)"; HERE_MACHINE_H=""
  if [ -n "$HERE_MACHINE" ]; then HERE_MACHINE_H="$(asdlc_machine_hash "$HERE_MACHINE")" || HERE_MACHINE_H=""; fi
  CLAIM_HERE_SET=1
}

# The claim paths of the plan in $plan: CL_ID, CL_PARENT (plans/<ID>), CL_DIR (plans/<ID>/.run.lock).
# Returns 1 for a plan path that does not end .plan.md (such a plan has no claim).
claim_paths() {
  case "$plan" in *.plan.md) ;; *) return 1 ;; esac
  CL_ID="${plan##*/}"; [ "$CL_ID" = .plan.md ] || CL_ID="${CL_ID%.plan.md}"   # basename "$plan" .plan.md
  CL_PARENT="${plan%.plan.md}"
  CL_DIR="$CL_PARENT/.run.lock"
}

# Parse an owner record held in $1 (the file's text), as the header above defines it. Sets R_SESSION
# R_PID R_LSTART R_HOST R_PURPOSE R_RUN R_SINCE, and R_MACHINE R_MACHINE_H R_PORT R_KEY R_TREE (empty when
# absent or malformed). Returns 1 unless every required key is there once and well formed, and
# every line has ": ". A malformed optional key is dropped, never a failure.
claim_parse() {
  local line k v rest seen=" " dup=" "
  claim_clear_r
  # Split with parameter expansion: a here-document would need a writable TMPDIR.
  rest="$1"$'\n'
  while [ -n "$rest" ]; do
    line="${rest%%$'\n'*}"; rest="${rest#*$'\n'}"
    k="${line%%: *}"; v="${line#*: }"
    [ "$k" != "$line" ] || return 1
    case " $CLAIM_FIELDS " in
      *" $k "*)
        case "$seen" in *" $k "*) return 1 ;; esac ;;
      *)
        case " $CLAIM_OPTIONAL " in
          *" $k "*)
            # An optional key given twice: both are dropped (below), the record still reads.
            case "$seen" in *" $k "*) dup="$dup$k "; continue ;; esac ;;
          *) continue ;;   # an unknown key (or an empty one): ignored
        esac ;;
    esac
    seen="$seen$k "
    case "$k" in
      session) re_ok "$v" '^[A-Za-z0-9_-]+$' || return 1; R_SESSION="$v" ;;
      pid) re_ok "$v" '^[0-9]{1,10}$' || return 1; R_PID="$v" ;;
      lstart) re_ok "$v" '^[^[:cntrl:]]+$' || return 1; R_LSTART="$v" ;;
      host) re_ok "$v" '^[A-Za-z0-9._-]+$' || return 1; R_HOST="$v" ;;
      purpose) case "${CLAIM_KIND:-plan}:$v" in plan:build|plan:plan|run:run) R_PURPOSE="$v" ;; *) return 1 ;; esac ;;
      run) re_ok "$v" '^[A-Za-z0-9@._-]+$' || return 1; R_RUN="$v" ;;
      since) re_ok "$v" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1; R_SINCE="$v" ;;
      # The optional keys: a malformed value leaves the key empty, as if it were absent.
      machine) if claim_machine_ok "$v"; then R_MACHINE="$v"; fi ;;
      machine_h) if claim_machine_h_ok "$v"; then R_MACHINE_H="$v"; fi ;;
      port) if claim_port_ok "$v"; then R_PORT="$v"; fi ;;
      key) if claim_key_ok "$v"; then R_KEY="$v"; fi ;;
      tree) if claim_tree_ok "$v"; then R_TREE="$v"; fi ;;
    esac
  done
  case "$dup" in *" machine "*) R_MACHINE="" ;; esac
  case "$dup" in *" machine_h "*) R_MACHINE_H="" ;; esac
  case "$dup" in *" port "*) R_PORT="" ;; esac
  case "$dup" in *" key "*) R_KEY="" ;; esac
  case "$dup" in *" tree "*) R_TREE="" ;; esac
  # any order, as long as every required key is there
  for k in $CLAIM_FIELDS; do
    case "$seen" in *" $k "*) ;; *) return 1 ;; esac
  done
}
claim_clear_r() {
  R_SESSION=""; R_PID=""; R_LSTART=""; R_HOST=""; R_PURPOSE=""; R_RUN=""; R_SINCE=""
  R_MACHINE=""; R_MACHINE_H=""; R_PORT=""; R_KEY=""; R_TREE=""
}
# The optional keys' forms (the header): 0 when well formed.
claim_machine_ok() { re_ok "$1" '^[A-Za-z0-9._:-]{1,128}$'; }
claim_machine_h_ok() { re_ok "$1" '^[0-9a-f]{32}$'; }
claim_port_ok() { re_ok "$1" '^[1-9][0-9]{0,4}$' && [ "$1" -le 65535 ]; }
claim_key_ok() { re_ok "$1" '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'; }
claim_tree_ok() { [ "${#1}" -le 4096 ] && re_ok "$1" '^/[^[:cntrl:]]*$'; }

claim_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

# The state of the claim in CL_DIR as seen by this session (the states are in the header). Sets
# CL_STATE, plus CL_LABEL, CL_HOST, CL_PURPOSE, CL_MACHINE, CL_MACHINE_H, CL_PORT, CL_KEY and CL_TREE (from the
# record; empty when absent), CL_RAW (the record's text, empty when there is none), CL_HASREC (1 when owner is a plain
# file), CL_MALFORMED (1 for an owner that has bytes in it but does not parse, or is not a plain
# file) and R_* (claim_parse; all empty unless the record parsed). Uses ME_* when HAVE_ME=1.
# Dies 2 on a lock path that is a symbolic link or not a directory.
claim_state() {
  local m now own="$CL_DIR/owner" same parsed=0
  CL_STATE=none; CL_LABEL=""; CL_HOST=""; CL_PURPOSE=""; CL_MACHINE=""; CL_MACHINE_H=""; CL_PORT=""; CL_KEY=""; CL_TREE=""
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
  CL_MACHINE_H="$R_MACHINE_H"; CL_KEY="$R_KEY"; CL_TREE="$R_TREE"
  claim_here
  # This machine, like with like: the hashed ids when both sides have one (1.16.0), else the raw ids
  # (a 1.14 or 1.15 record), else the host names (a 1.13.0 record).
  if [ -n "$R_MACHINE_H" ] && [ -n "$HERE_MACHINE_H" ]; then
    if [ "$R_MACHINE_H" = "$HERE_MACHINE_H" ]; then same=1; else same=0; fi
  elif [ -n "$R_MACHINE" ] && [ -n "$HERE_MACHINE" ]; then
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

# claim_record <file> purpose=<p> [since=<t>] [port=<n>] [key=<k>] [tree=<dir>]: an owner record for
# this session (claim_me first) into <file>. session, pid, lstart, host, run and machine_h (written
# when this machine has an id; never the raw machine) come from ME_*; since defaults to now. An
# empty value leaves its key out (since: now). The values are written as given (the callers check
# them). Returns 2 on an unknown name or no purpose, writing nothing.
claim_record() {
  local file="${1-}" a purpose="" since="" port="" key="" tree=""
  [ "$#" -ge 1 ] && shift || return 2
  for a in "$@"; do
    case "$a" in
      purpose=*) purpose="${a#purpose=}" ;;
      since=*) since="${a#since=}" ;;
      port=*) port="${a#port=}" ;;
      key=*) key="${a#key=}" ;;
      tree=*) tree="${a#tree=}" ;;
      *) return 2 ;;
    esac
  done
  [ -n "$purpose" ] || return 2
  [ -n "$since" ] || since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  {
    printf 'session: %s\npid: %s\nlstart: %s\nhost: %s\n' "$ME_SID" "$ME_PID" "$ME_LSTART" "$ME_HOST"
    [ -z "${ME_MACHINE_H:-}" ] || printf 'machine_h: %s\n' "$ME_MACHINE_H"
    printf 'purpose: %s\nrun: %s\nsince: %s\n' "$purpose" "$ME_LABEL" "$since"
    [ -z "$port" ] || printf 'port: %s\n' "$port"
    [ -z "$key" ] || printf 'key: %s\n' "$key"
    [ -z "$tree" ] || printf 'tree: %s\n' "$tree"
  } > "$file"
}

# claim_keep keep=0|1: the key and tree a rewrite of this session's own record keeps (R_KEY, R_TREE
# from claim_state), as claim_record arguments in CL_KEEP; keep=0 leaves CL_KEEP empty. Returns 2,
# CL_KEEP empty, on any other argument. claim_write and claim_takeover pass keep=1 when their caller
# passes the port argument (even empty), which callers do only for this session's own record, the
# one they keep the port of: mine (a purpose change; also after /clear, which changes the session
# id but not the process) or resumable (a resumed session). A claim taken over from another
# session (dead) or freshly made is written without the port argument and starts with neither.
claim_keep() {
  CL_KEEP=()
  case "$#:${1-}" in
    1:keep=0) return 0 ;;
    1:keep=1) ;;
    *) return 2 ;;
  esac
  [ -z "${R_KEY:-}" ] || CL_KEEP+=("key=$R_KEY")
  [ -z "${R_TREE:-}" ] || CL_KEEP+=("tree=$R_TREE")
}

# claim_write <purpose> [<port>]: write this session's record over the lock's owner file: temp file
# in the lock directory, then mv. With <port> (even empty), this session's own key and tree stay
# too (claim_keep keep=1). Only for a claim this session holds (a fresh mkdir, or mine).
claim_write() {
  local otmp="$CL_DIR/owner.tmp.$$" keep=0
  [ "$#" -lt 2 ] || keep=1
  claim_keep "keep=$keep"
  claim_record "$otmp" "purpose=$1" "port=${2:-}" ${CL_KEEP[@]+"${CL_KEEP[@]}"}
  mv -f "$otmp" "$CL_DIR/owner"; otmp=""
}

# claim_put_owner <file>: replace the record judged dead or resumable (CL_RAW, CL_HASREC from
# claim_state) with <file>, a complete record in the lock directory; shared by claim_takeover and
# claim_reap. owner is never absent on the way (D10): the replacement is a rename over it.
#   1. <file> is linked to $CL_DIR/owner.next. ln fails when that name exists, so of two takers (or
#      reapers) only one goes on; the other returns 1. A name left by a taker killed half way is
#      stale once it is CLAIM_GRACE seconds old: it is moved aside, checked still stale (a fresh one
#      is put back, return 1), deleted, and the ln is tried once more.
#   2. owner is compared with the record that was judged: still CL_RAW (CL_HASREC=1), or still
#      absent (CL_HASREC=0). A claim that changed meanwhile keeps its record; owner.next is removed
#      and this returns 1.
#   3. mv owner.next over owner: one rename, so a reader sees the old record or the new one, never
#      none, and owner.next is gone in the same step.
# Returns 0 replaced, 1 changed or contended (the caller looks again); <file> stays for the caller to
# remove. Not covered: a 1.15 or older session taking the same dead claim over at the same instant
# (it seizes by moving owner aside, then links its own; that one step can land between 2 and 3).
claim_put_owner() {
  local nxt="$CL_DIR/owner.next" aside m now
  if ! ln "$1" "$nxt" 2>/dev/null; then
    m="$(claim_mtime "$nxt")" || m=""; now="$(date +%s)"
    re_ok "$m" '^[0-9]+$' && [ $((now - m)) -ge "$CLAIM_GRACE" ] || return 1
    aside="$CL_DIR/owner.next.stale.$$.$RANDOM"
    mv "$nxt" "$aside" 2>/dev/null || return 1
    m="$(claim_mtime "$aside")" || m=""
    if ! re_ok "$m" '^[0-9]+$' || [ $((now - m)) -lt "$CLAIM_GRACE" ]; then
      ln "$aside" "$nxt" 2>/dev/null || true
      rm -f "$aside"
      return 1
    fi
    rm -f "$aside"
    ln "$1" "$nxt" 2>/dev/null || return 1
  fi
  if [ "$CL_HASREC" = 1 ]; then
    if [ ! -f "$CL_DIR/owner" ] || [ -L "$CL_DIR/owner" ] || [ "$(cat "$CL_DIR/owner" 2>/dev/null)" != "$CL_RAW" ]; then
      rm -f "$nxt"; return 1
    fi
  elif [ -e "$CL_DIR/owner" ] || [ -L "$CL_DIR/owner" ]; then
    rm -f "$nxt"; return 1
  fi
  mv -f "$nxt" "$CL_DIR/owner" 2>/dev/null || { rm -f "$nxt"; return 1; }
}

# claim_takeover <purpose> [<port>]: take over the claim judged dead or resumable. With <port> (a
# resumed session keeps its port), this session's own key and tree stay too (claim_keep keep=1).
# The new record is written first, then renamed over the judged one (claim_put_owner), so the lock
# always has an owner. Returns 1 when another process changed the claim first (the caller looks
# again).
claim_takeover() {
  local otmp="" keep=0
  [ "$#" -lt 2 ] || keep=1
  claim_keep "keep=$keep"
  otmp="$CL_DIR/owner.tmp.$$"
  claim_record "$otmp" "purpose=$1" "port=${2:-}" ${CL_KEEP[@]+"${CL_KEEP[@]}"}
  if ! claim_put_owner "$otmp"; then rm -f "$otmp"; otmp=""; return 1; fi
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

# claim_guard_final (D8): a writer of the plan in $plan calls this again right before the mv that
# replaces the plan, after its temp file is complete. It looks at the claim afresh: another session
# that took the plan's claim since claim_guard (live, other-host, or a record still being written:
# unknown) refuses the write with exit 10 and the message below, and the EXIT trap removes the
# writer's temp file ($otmp), so the plan is unchanged. This narrows the check-then-write window to
# the moment between this call and the mv; it does not close it, and two writers of one session
# (parallel subagents of one session, all mine) can still lose an update. Reuses ME_* when
# claim_guard found a session (HAVE_ME=1); else looks again. Returns 0 to go on (no claim, mine,
# dead or resumable, or a plan path with no claim). Dies 2 on a symlinked or non-directory lock path.
claim_guard_final() {
  local CLAIM_KIND=plan
  claim_paths || return 0
  [ -e "$CL_DIR" ] || [ -L "$CL_DIR" ] || return 0
  if [ "${HAVE_ME:-0}" != 1 ]; then HAVE_ME=0; if claim_me; then HAVE_ME=1; fi; fi
  claim_state
  case "$CL_STATE" in
    live|other-host|unknown)
      die 10 "refusing: $CL_ID was claimed by $(claim_holder) while this write was being made; only that session may write it — nothing written" ;;
  esac
  return 0
}

# Remove a claim judged dead or resumable (CL_RAW, CL_HASREC from claim_state) without taking it:
# reset-executing releases a crashed run's claim this way, and force-unlock a dead run registration.
# Needs no session. An empty placeholder is renamed over the judged record (claim_put_owner), so the
# lock never looks free while it goes and no taker can write a record into it, and then the lock
# directory is removed; a claim taken over first keeps its record. Returns 1 when the claim changed
# first.
claim_reap() {
  local otmp=""
  otmp="$CL_DIR/owner.tmp.$$"
  : > "$otmp"
  if ! claim_put_owner "$otmp"; then rm -f "$otmp"; otmp=""; return 1; fi
  rm -f "$otmp"; otmp=""
  claim_remove
}

# claim_each <fn> [dir]: call "<fn> <ID>" for every plan claim <dir>/<ID>/.run.lock (dir defaults
# to plans), in glob order, after claim_state has set CL_* and R_* for it (CLAIM_KIND=plan). The
# walk's plan variable is local, so <fn> sees the claim's plan path in $plan and the caller's own
# $plan is untouched. A lock path that is a symbolic link or not a directory, and a symlinked
# <dir>/<ID>, are skipped, never followed. Sets HAVE_ME through claim_me when the caller has not.
# Returns 0; dies 2 when <dir> is a symbolic link; a non-zero status from <fn> stops the walk and
# is returned. Plan claims only: run registrations (plans/.runs/<session>) are walked separately,
# by run-state.sh.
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

# claim_set_fields <plan> <name>=<value>...: set optional keys in this session's own claim on <plan>
# (a path ending .plan.md). The names are port, key and tree, each at most once and each checked
# against its form in the header (claim_port_ok, claim_key_ok, claim_tree_ok); an empty value is
# bad input. Only the record changes: same session, purpose and since, this process's pid, lstart,
# host and machine_h (a raw machine the record had is not kept), every optional key the record had
# (port, key, tree) unless named here, and the named ones replaced. A malformed optional key the
# record had was ignored when it was read, so it is left out. Written whole through a temp file in
# the lock directory and mv. Sets ME_*, HAVE_ME and CL_* as claim_me and claim_state do; the
# caller's $plan is untouched. Returns 0 written; 10 the claim is not this session's (not claimed,
# another session's, dead, resumable, other-host or unknown: nothing written); 2 bad input (no field, an unknown or repeated name, a bad value, a path
# not ending .plan.md, no session) or the write failed (the claim went meanwhile). Dies 2 on a
# symlinked or non-directory lock path (claim_state). Two writers in this same session can still
# lose an update (D8).
claim_set_fields() {
  local plan="${1-}" a n v port="" key="" tree="" named=" " otmp="" CLAIM_KIND=plan
  [ "$#" -ge 2 ] || return 2
  shift
  for a in "$@"; do
    n="${a%%=*}"; v="${a#*=}"
    [ "$n" != "$a" ] || return 2
    case "$named" in *" $n "*) return 2 ;; esac
    named="$named$n "
    case "$n" in
      port) claim_port_ok "$v" || return 2; port="$v" ;;
      key) claim_key_ok "$v" || return 2; key="$v" ;;
      tree) claim_tree_ok "$v" || return 2; tree="$v" ;;
      *) return 2 ;;
    esac
  done
  claim_paths || return 2
  HAVE_ME=0; if claim_me; then HAVE_ME=1; else return 2; fi
  claim_state
  [ "$CL_STATE" = mine ] || return 10
  # The keep list: every optional key the record had, unless named above.
  case "$named" in *" port "*) ;; *) port="$R_PORT" ;; esac
  case "$named" in *" key "*) ;; *) key="$R_KEY" ;; esac
  case "$named" in *" tree "*) ;; *) tree="$R_TREE" ;; esac
  otmp="$CL_DIR/owner.tmp.$$"
  if ! claim_record "$otmp" "purpose=$R_PURPOSE" "since=$R_SINCE" "port=$port" "key=$key" "tree=$tree" 2>/dev/null; then
    rm -f "$otmp"; otmp=""; return 2
  fi
  if ! mv -f "$otmp" "$CL_DIR/owner" 2>/dev/null; then rm -f "$otmp"; otmp=""; return 2; fi
  otmp=""
}
