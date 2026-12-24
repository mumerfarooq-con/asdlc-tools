#!/usr/bin/env bash
# The optional edit guard (parallel builds, the second of two drift guards): a PreToolUse hook on Edit, Write,
# MultiEdit and NotebookEdit.
#
# With EDIT_GUARD=on in the project's .asdlc/jira.conf, and while this session holds a live build
# claim (plans/<ID>/.run.lock, state "mine", purpose build) whose recorded tree is a plan worktree
# (under <MAIN>/.worktrees/), it refuses a write whose path resolves physically under the main
# checkout <MAIN> outside plans/, prds/ and that tree: exit 2 and one line on stderr, which Claude
# Code routes as a "deny" and shows to the model as the reason. It is a slip catcher for an agent
# that went back to the main checkout; the drift check after each agent (the first guard) stays the
# required check.
#
#   <MAIN>     CLAUDE_PROJECT_DIR (when it is unset, the directory the hook runs in: Claude Code
#              starts hooks in the session's directory), symlinks resolved, when it is the top level
#              of a git checkout. In Model A the session runs there.
#   The path   tool_input.file_path (notebook_path for NotebookEdit); a relative one is taken from
#              the input's cwd. Resolved physically, as the OS resolves it: walked one part at a time,
#              a symlinked part is replaced by its target before the parts after it are read (so a
#              ".." after a link climbs out of the link's target), and the deepest existing directory
#              is resolved with pwd -P; a symlink that points into <MAIN> is caught. When ".." and
#              "." folded first (lexically) give another physical path, as with <WT>/link/../f, that
#              path is judged too and both must be allowed (1.17.0): whichever of the two the write
#              lands on, it is not the main checkout.
#   Session    the input's session_id (it wins over CLAUDE_CODE_SESSION_ID) and CLAUDE_PID, through
#              session-lib.sh and claim-lib.sh as every claim script sees them. A subagent's call
#              carries its parent's session, so the guard covers the build's agents too.
#
# It allows everything when: the guard is off (no config, no EDIT_GUARD line, or a value other than
# on), this session holds no live build claim, none of its build claims is in a plan worktree, one
# of them is a legacy build in the main checkout (tree = <MAIN>), or the path is outside <MAIN>. A
# build claim with no tree recorded yet, or with a tree elsewhere, guards nothing by itself and does
# not lift the guard of another claim that is in a plan worktree (1.16.0). Several plan-worktree
# builds in one session: a write into any of their trees is allowed, and the message names the
# first. A claim whose worktree was removed (cleanup-plan) still guards with its recorded path, and
# the message then says to run plan-state.sh release <ID> if that build is over.
#
# Fast: no config, or no EDIT_GUARD=on, exits before jq, git or any claim is read; no claim
# directory exits before git. No network, no writes.
#
# Fail open: any error of its own (bad JSON, jq or git missing, a claim it cannot read, a failed
# command under set -e) allows the edit with one warning line on stderr. The EXIT trap is the only
# way out, and exit 2 happens only when DENY was set on purpose: a stray exit 2 from a sourced
# helper (die 2) is an error, so it allows too. Edits never break because of the guard.
#
# Exit codes: 0 the edit is allowed (the cases above, and every error of the guard itself, with one
# warning line); 2 refused, only when DENY was set (one line on stderr: the reason the model sees).
# The exit 3 below ends only the subshell that lists the claims (the project directory cannot be
# entered); the guard then allows with a warning.
set -euo pipefail

DENY=""; DONE=0
guard_exit() {
  local rc=$?
  trap - EXIT
  if [ -n "$DENY" ]; then printf '%s\n' "$DENY" >&2; exit 2; fi
  # Not through allow: an error. ($? alone is not enough: bash leaves it 0 after some fatal errors,
  # such as a sourced file that is missing.)
  [ "$DONE" = 1 ] || echo "asdlc edit guard: internal error (exit $rc); the edit is allowed" >&2
  exit 0   # fail open: anything but a deliberate DENY lets the edit through
}
trap guard_exit EXIT
allow() { DONE=1; exit 0; }                                                          # a decision: allowed
allow_warn() { echo "asdlc edit guard: $1; the edit is allowed" >&2; DONE=1; exit 0; }   # <why>: fail open

unset CDPATH
PD="${CLAUDE_PROJECT_DIR:-$PWD}"
CONF="$PD/.asdlc/jira.conf"
# The fast path: no config, or no line that could set EDIT_GUARD=on, is the default (off).
[ -f "$CONF" ] || allow
grep -qE '^[[:space:]]*EDIT_GUARD[[:space:]]*=[[:space:]]*["'\'']?on' "$CONF" 2>/dev/null || allow

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The config is parsed against the allowlist (lib.sh), never sourced. Its warnings (an unknown key)
# belong to the scripts that use it, not to every edit.
. "$HERE/../jira/scripts/lib.sh"
asdlc_conf_defaults
asdlc_conf_parse "$CONF" 2>/dev/null
[ "$EDIT_GUARD" = on ] || allow

command -v jq >/dev/null 2>&1 || allow_warn "jq is not installed"
IN="$(cat)"
printf '%s' "$IN" | jq -e 'type == "object"' >/dev/null 2>&1 || allow_warn "could not read the hook input (not a JSON object)"
SID="$(printf '%s' "$IN" | jq -r '.session_id // "" | tostring | gsub("[^A-Za-z0-9_-]"; "") | .[0:80]' 2>/dev/null)" \
  || allow_warn "could not read the hook input"
ICWD="$(printf '%s' "$IN" | jq -j '.cwd // "" | tostring' 2>/dev/null)" || allow_warn "could not read the hook input"
FP="$(printf '%s' "$IN" | jq -j '.tool_input.file_path // .tool_input.notebook_path // "" | tostring' 2>/dev/null)" \
  || allow_warn "could not read the hook input"
[ -n "$FP" ] || allow   # no path: nothing to guard (the tool itself refuses such a call)

MAIN="$(cd "$PD" 2>/dev/null && pwd -P)" || allow_warn "the project directory $PD is not readable"
# No claim directory at all: no build to guard (and no git call).
compgen -G "$MAIN/plans/*/.run.lock" >/dev/null || allow
command -v git >/dev/null 2>&1 || allow_warn "git is not installed"
TOP="$(git -C "$MAIN" rev-parse --show-toplevel 2>/dev/null)" || allow   # not a checkout: not this layout
TOP="$(cd "$TOP" 2>/dev/null && pwd -P)" || allow
[ "$TOP" = "$MAIN" ] || allow   # the session is not at a checkout's top level: not this layout

# norm_path <abs path>: "." , ".." and repeated slashes folded, lexically.
norm_path() {
  local rest="${1#/}" seg out="" last=0
  while [ "$last" = 0 ]; do
    case "$rest" in
      */*) seg="${rest%%/*}"; rest="${rest#*/}" ;;
      *) seg="$rest"; last=1 ;;
    esac
    case "$seg" in
      ''|.) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$seg" ;;
    esac
  done
  printf '%s\n' "${out:-/}"
}
# phys_path <abs path>: the path the OS would write to. Walked from / one part at a time, as the kernel
# walks it: a symlinked part is replaced by its target (relative to the directory it is in; 40 links at
# most) before any later part is read, so a ".." after a link leaves the link's target, not the link's
# own directory; any other ".." drops the last part of a walk that holds no symlink, which is the
# physical parent. Then the deepest existing directory is resolved with pwd -P and the parts that do not
# exist yet (a Write may create them) are put back. Returns 1 when it cannot.
phys_path() {
  local rest="${1#/}" seg cur="" t n=0 head tail=""
  while [ -n "$rest" ]; do
    case "$rest" in
      */*) seg="${rest%%/*}"; rest="${rest#*/}" ;;
      *) seg="$rest"; rest="" ;;
    esac
    case "$seg" in
      ''|.) continue ;;
      ..) cur="${cur%/*}"; continue ;;
    esac
    if [ -L "$cur/$seg" ]; then
      n=$((n + 1)); [ "$n" -le 40 ] || return 1
      t="$(readlink "$cur/$seg")" || return 1
      case "$t" in /*) cur="" ;; esac       # an absolute target starts again at /
      rest="$t${rest:+/$rest}"
      continue
    fi
    cur="$cur/$seg"
  done
  head="${cur:-/}"
  while [ "$head" != / ] && [ ! -d "$head" ]; do
    tail="/${head##*/}$tail"; head="${head%/*}"; [ -n "$head" ] || head=/
  done
  head="$(cd "$head" 2>/dev/null && pwd -P)" || return 1
  t="${head%/}$tail"
  printf '%s\n' "${t:-/}"
}
under() { [ "$1" = "$2" ] || case "$1" in "$2"/*) return 0 ;; *) return 1 ;; esac; }   # <path> <dir>

# This session's live build claims, one "<ID> <tree>" per line (tree "-" when none is recorded). A
# subshell: plan-lib's die and EXIT trap stay in it, and any failure there is a fail-open warning here.
if [ -n "$SID" ]; then export CLAUDE_CODE_SESSION_ID="$SID"; fi
TREES="$(
  cd "$MAIN" || exit 3
  . "$HERE/../scripts/plan-lib.sh"
  . "$HERE/../scripts/claim-lib.sh"
  guard_one() {
    [ "$CL_STATE" = mine ] && [ "$CL_PURPOSE" = build ] || return 0
    printf '%s %s\n' "$CL_ID" "${CL_TREE:--}"
  }
  claim_each guard_one plans
)" || allow_warn "could not read the build claims"
[ -n "$TREES" ] || allow

SHOWN=""; SHOWN_ID=""; ALLOWED=(); rest="$TREES"$'\n'
while [ -n "$rest" ]; do   # split with parameter expansion: a here-document needs a writable TMPDIR
  tr="${rest%%$'\n'*}"; rest="${rest#*$'\n'}"
  [ -n "$tr" ] || continue
  id="${tr%% *}"; tr="${tr#* }"
  [ "$tr" != - ] || continue                            # no tree recorded yet: guards nothing by itself
  tp="$(phys_path "$tr")" || tp="$(norm_path "$tr")"     # a removed worktree: its recorded path
  [ "$tp" != "$MAIN" ] || allow                         # a legacy build works in the main checkout
  case "$tp" in "$MAIN"/.worktrees/?*) ;; *) continue ;; esac   # not a plan worktree: guards nothing
  ALLOWED+=("$tp"); [ -n "$SHOWN" ] || { SHOWN="$tr"; SHOWN_ID="$id"; }
done
[ "${#ALLOWED[@]}" -gt 0 ] || allow                     # no build of this session is in a plan worktree

case "$FP" in
  /*) ;;
  *) case "$ICWD" in /*) FP="$ICWD/$FP" ;; *) FP="$PD/$FP" ;; esac ;;
esac
TARGET="$(phys_path "$FP")" || allow_warn "could not resolve $FP"
# The same path with "." and ".." folded first: another path only when a ".." follows a symlink.
LEXICAL="$(phys_path "$(norm_path "$FP")")" || allow_warn "could not resolve $FP"

# allowed <physical path>: 0 when a write there is allowed.
allowed() {
  local t
  under "$1" "$MAIN" || return 0                                     # outside the main checkout
  under "$1" "$MAIN/plans" && return 0                               # plan state lives here
  under "$1" "$MAIN/prds" && return 0
  for t in ${ALLOWED[@]+"${ALLOWED[@]}"}; do under "$1" "$t" && return 0; done      # this build's worktree
  return 1
}
if allowed "$TARGET" && { [ "$LEXICAL" = "$TARGET" ] || allowed "$LEXICAL"; }; then allow; fi
DENY="asdlc edit guard: this build works in $SHOWN; write there, not in the main checkout"
# The worktree is gone (cleaned up after its PR merged) but the claim still names it: say how to end it.
[ -d "$SHOWN" ] || DENY="asdlc edit guard: this session's build claim on $SHOWN_ID names the worktree $SHOWN, which no longer exists; if that build is over, run plan-state.sh release $SHOWN_ID, then write again"
exit 2
