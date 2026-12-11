# shellcheck shell=bash
# Session identity, sourced (never run) by scripts/claim-lib.sh (for plan-state.sh and run-state.sh)
# and jira/scripts/lib.sh. No hook sources it: the capture hook takes the session id from its payload.
# No dependencies and no shell options set; written for bash 3.2.
#
# A Claude Code session is its long-lived `claude` process. Claude Code exports CLAUDE_PID and
# CLAUDE_CODE_SESSION_ID to every Bash call and hook, and a subagent sees its parent's values,
# so a claim taken by a command belongs to the agents it starts too. A resumed session keeps
# its id and gets a new PID; /clear keeps the PID. So ownership is the PID plus its start time,
# and the id only lets a resumed session take its own claim back.
# Scripts read these from their own environment, never from arguments: a command that expands
# $CLAUDE_PID needs approval, and an argument could name another session.
#
# asdlc_session_pid    prints the session PID: CLAUDE_PID when it names a running process, else
#                      the nearest ancestor of $$ whose command is ${ASDLC_SESSION_COMM:-claude}.
#                      Returns 1 and prints nothing when there is neither.
# asdlc_session_id     prints CLAUDE_CODE_SESSION_ID ([A-Za-z0-9_-] only), or "pid-<pid>" when it
#                      is unset and a session PID exists. Returns 1 when there is no session.
# asdlc_pid_lstart P   prints the start time of process P (empty, return 1, when it is gone), in UTC
#                      and the C locale, so every session prints the same text whatever its TZ.
# asdlc_pid_live P S   returns 0 when process P is running and its start time is still S, so a
#                      reused PID never counts as the old session.
# asdlc_host           prints this machine's name (uname -n).
# asdlc_machine_id     prints a stable id of this machine: the IOPlatformUUID from ioreg (macOS),
#                      else the first line of /etc/machine-id (Linux). Returns 1 and prints nothing
#                      when there is neither. A host name can change with the network; this does not.

asdlc_pid_lstart() {
  local s
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  # ps prints lstart in local time: TZ=UTC keeps a record written under one TZ live under another.
  s="$(TZ=UTC LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null)" || return 1
  # ps pads the field; squeeze spaces so a stored value compares equal later.
  s="$(printf '%s' "$s" | tr -s ' ' | sed 's/^ //; s/ $//')"
  [ -n "$s" ] || return 1
  printf '%s\n' "$s"
}

asdlc_pid_live() {
  local now
  now="$(asdlc_pid_lstart "$1")" || return 1
  [ -n "$2" ] && [ "$now" = "$2" ]
}

asdlc_session_pid() {
  local p c n=0 comm="${ASDLC_SESSION_COMM:-claude}"
  case "${CLAUDE_PID:-}" in
    ''|*[!0-9]*) ;;
    *) if asdlc_pid_lstart "$CLAUDE_PID" >/dev/null; then printf '%s\n' "$CLAUDE_PID"; return 0; fi ;;
  esac
  p="$$"
  while [ -n "$p" ] && [ "$p" -gt 1 ] && [ "$n" -lt 64 ]; do
    c="$(ps -o comm= -p "$p" 2>/dev/null)"
    c="${c##*/}"; c="${c%% *}"
    if [ "$c" = "$comm" ]; then printf '%s\n' "$p"; return 0; fi
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
    n=$((n + 1))
  done
  return 1
}

asdlc_session_id() {
  local p
  case "${CLAUDE_CODE_SESSION_ID:-}" in
    '') ;;
    *[!A-Za-z0-9_-]*) return 1 ;;
    *) printf '%s\n' "$CLAUDE_CODE_SESSION_ID"; return 0 ;;
  esac
  p="$(asdlc_session_pid)" || return 1
  printf 'pid-%s\n' "$p"
}

asdlc_host() { uname -n 2>/dev/null || echo unknown; }

asdlc_machine_id() {
  local m=""
  if command -v ioreg >/dev/null 2>&1; then
    # No early exit in awk, so ioreg never gets SIGPIPE; a non-zero status keeps what was printed.
    m="$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null \
         | awk -F'"' '$2 == "IOPlatformUUID" && !done {print $4; done = 1}')" || true
  fi
  if [ -z "$m" ] && [ -f /etc/machine-id ] && [ -r /etc/machine-id ]; then
    m="$(head -n 1 /etc/machine-id 2>/dev/null)" || true
  fi
  [ -n "$m" ] || return 1
  printf '%s\n' "$m"
}
