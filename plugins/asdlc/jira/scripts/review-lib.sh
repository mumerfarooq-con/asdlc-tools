# shellcheck shell=bash
# Small helpers shared by the review scripts (review-brief.sh, review-record.sh, review-report.sh,
# review-queue.sh, run-state.sh, bb-pr-comment.sh). Sourced, never run. It needs nothing else: lib.sh
# sources it, and review-report.sh gets it through lib.sh. bash 3.2 safe.
# asdlc_need_key and asdlc_need_dir also use asdlc_is_key (lib.sh) and a die2 function the caller defines.
# A second sourcing returns at once (lib.sh and key-lib.sh both source it); the guard keys on asdlc_secret_count, the last
# function defined, so a half-loaded file is never skipped. Keep asdlc_secret_count last.
# Exit codes: it never exits on its own. asdlc_need_key and asdlc_need_dir refuse through the caller's
# die2 (exit 2 in every caller); asdlc_plain_walk and asdlc_read_plans_file through the die function
# passed in, with that function's code. asdlc_pr_id_from_url and asdlc_valid_hunk return 1 on bad input.

if declare -F asdlc_secret_count >/dev/null 2>&1; then return 0; fi

# <KEY> -> exit 2 through the caller's die2 unless it is a ticket key like PROJ-1.
asdlc_need_key() { asdlc_is_key "${1:-}" || die2 "'${1:-}' is not a ticket key like PROJ-1"; }

# asdlc_plain_walk <relative path> <die function>: every part is a real name (no '', '.', '..') and none
# is a symlink, so a path is never followed out of the tree. Parts are checked as written (no globbing).
asdlc_plain_walk() {
  local f="$1" die="$2" rest acc="" part
  rest="$f"
  while :; do
    part="${rest%%/*}"
    case "$part" in ''|.|..) "$die" "'$f' must be a plain path (no '..', '.' or '//')" ;; esac
    acc="${acc:+$acc/}$part"
    [ ! -L "$acc" ] || "$die" "$acc is a symlink"
    [ "$part" != "$rest" ] || break
    rest="${rest#*/}"
  done
  return 0
}

# <KEY> -> prints plans/<KEY>; refuses a symlinked plans or plans/<KEY> (through the caller's die2).
asdlc_need_dir() {
  asdlc_plain_walk "plans/$1" die2
  printf '%s' "plans/$1"
}

# asdlc_pr_id_ok <id>: the one rule for a Bitbucket PR id, wherever one is taken (bb-pr-comment.sh, the MCP
# slot pr-<id>, review-record.sh, a plan's pr URL): ASCII digits only, no leading zero, at most 18 (so it
# fits a 64-bit number). A non-canonical id (0, 007) is refused, never rewritten, so one PR never has two
# names in a URL path, a slot directory or a record. Checked under LC_ALL=C in a subshell, so [0-9] is
# ASCII only whatever the caller's locale; ^...$ never matches across a newline in [[ =~ ]].
asdlc_pr_id_ok() { ( LC_ALL=C; [[ ${1:-} =~ ^[1-9][0-9]{0,17}$ ]] ); }

# <pull-request URL> -> prints the PR id (asdlc_pr_id_ok; a trailing / allowed), or fails. The URL must be
# a pull request of BB_WORKSPACE/BB_REPO on bitbucket.org. A URL whose id is 0 or has a leading zero fails.
asdlc_pr_id_from_url() {
  local url="${1:-}" id
  id="${url#"https://bitbucket.org/${BB_WORKSPACE:-}/${BB_REPO:-}/pull-requests/"}"; id="${id%/}"
  [ "$id" != "$url" ] && asdlc_pr_id_ok "$id" || return 1
  printf '%s' "$id"
}

# asdlc_valid_hunk <path:start-end>: the grammar of a hunk in a review record. Sets HUNK_PATH, HUNK_START,
# HUNK_END, and on failure HUNK_ERR = form (not path:start-end, or a number over 9 digits), range, or path.
# The path stays free of whitespace, commas and control characters, so the record comment line
# "hunks <h1>, <h2> at <sha>" always parses back; no leading / or -, and no '', '.' or '..' part.
asdlc_valid_hunk() {
  local h="$1" rest comp
  HUNK_PATH=""; HUNK_START=""; HUNK_END=""; HUNK_ERR=form
  [[ $h =~ ^(.+):([0-9]+)-([0-9]+)$ ]] || return 1
  HUNK_PATH="${BASH_REMATCH[1]}"; HUNK_START="${BASH_REMATCH[2]}"; HUNK_END="${BASH_REMATCH[3]}"
  [ "${#HUNK_START}" -le 9 ] && [ "${#HUNK_END}" -le 9 ] || return 1
  HUNK_START=$((10#$HUNK_START)); HUNK_END=$((10#$HUNK_END))
  HUNK_ERR=range
  [ "$HUNK_START" -ge 1 ] && [ "$HUNK_START" -le "$HUNK_END" ] || return 1
  HUNK_ERR=path
  case "$HUNK_PATH" in /*|-*|*[[:space:],]*) return 1 ;; esac
  [ -z "$(printf '%s' "$HUNK_PATH" | tr -d '[:print:]')" ] || return 1
  rest="$HUNK_PATH"
  while :; do
    comp="${rest%%/*}"
    case "$comp" in ''|.|..) return 1 ;; esac
    [ "$comp" != "$rest" ] || break
    rest="${rest#*/}"
  done
  HUNK_ERR=""
  return 0
}

# asdlc_read_plans_file <path> <max-bytes> <die function>: reads a regular file under plans/ into TEXT. The
# path is reached without a symlink or a ../ step, is not empty and holds at most <max-bytes>. Every refusal
# goes through <die function> <message> (the caller's own prefix and exit). Read once, capped, so a swap
# after a separate size check can't get past the limit.
asdlc_read_plans_file() {
  local f="$1" max="$2" die="$3" top size
  top="$(pwd -P)"
  case "$f" in "$top"/*) f="${f#"$top"/}" ;; /*) "$die" "'$f' is outside plans/" ;; esac
  case "$f" in plans/*) ;; *) "$die" "'$f' is outside plans/" ;; esac
  asdlc_plain_walk "$f" "$die"   # no '..', '.', '//' or symlink part
  [ -f "$f" ] || "$die" "'$f' is not a regular file"
  TEXT="$(head -c "$((max + 1))" < "$f"; printf x)"; TEXT="${TEXT%x}"
  size="$(printf '%s' "$TEXT" | wc -c | tr -d ' ')"
  [ "$size" -gt 0 ] || "$die" "'$f' is empty"
  [ "$size" -le "$max" ] || "$die" "'$f' is over the limit of $max bytes"
}

# asdlc_secret_count <file>: prints how many lines of the file look like a secret token (PEM private key
# header, AWS key, GitHub token, Slack token, Atlassian token, Bitbucket token, JWT). Counts only, never the
# text. Best-effort: it catches these shapes, not every secret. No generic hex run: a brief cites commit shas.
asdlc_secret_count() {
  tr -d '\r' < "$1" | grep -Ec -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' \
    -e 'ghp_[A-Za-z0-9]{36}' -e 'github_pat_[A-Za-z0-9_]{22,}' -e 'xox[abprs]-[A-Za-z0-9-]{10,}' \
    -e 'ATATT[A-Za-z0-9_=-]{20,}' -e 'ATBB[A-Za-z0-9_=-]{20,}' \
    -e 'eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.' || true
}
