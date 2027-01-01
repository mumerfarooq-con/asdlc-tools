# shellcheck shell=bash
# The run ledger writer, sourced (never run) by the instrumented scripts and ledger.sh only: impact-scan.sh,
# plan-state.sh, run-state.sh, jira-context.sh, review-mode.sh, review-report.sh, review-queue.sh, review-record.sh, review-tests.sh, ledger.sh,
# and the maintainer tool tools/replay/escape-mine.sh (for the repository slug only).
# lib.sh and plan-lib.sh never source it (so trap-write.sh, edit-guard.sh and plan-approve.sh never load it);
# tests/jira/test-hygiene.sh pins the list. It sets no shell option and no trap outside its own subshells, prints
# nothing when sourced, and sources scripts/key-lib.sh (ASDLC_KEY_RE) once. A second sourcing does nothing (the guard
# keys on asdlc_ledger, the last function). bash 3.2 and 5, mawk-safe; no jq.
#
#   asdlc_ledger <ev> [key=value]...   append one event line to the ledger; ALWAYS status 0, never prints, never reads stdin
#   asdlc_ledger_path                  prints the ledger file path; status 1 when off or unresolvable (nothing is created)
#   asdlc_ledger_root                  sets ASDLC_LEDGER__R to the ledger root (the override, else $HOME/.asdlc); status 1 if unusable
#   asdlc_ledger_slug                  prints the 16-hex repository slug; status 1 outside a git work tree
#   asdlc_ledger_on                    status 0 when ASDLC_LEDGER is unset, empty or exactly 1; any other value is off
#   asdlc_ledger_id <id>               prints the id as the writer stores it (a ticket key as is, else p-<12 hex>); status 1 if refused
#   asdlc_ledger_rotated <dir>         prints the rotated file NAMES (ledger.<epoch>.<pid>.jsonl, nothing else) in <dir>, oldest
#                                      first (epoch, then pid, numerically), one per line; regular non-symlink files only; status 0
#                                      (prints nothing for an empty or missing dir). The one place the rotated-name rule lives.
#   asdlc_ledger_state                 prints one word and returns 0 only for "ok": off, no-home, no-repo, symlink, not-dir,
#                                      not-owned, not-writable, not-file (the live file is not a regular file), else ok. Creates
#                                      nothing: a root or <slug> directory that does not exist yet is "ok". For ledger.sh check.
#
# Inert by construction: asdlc_ledger runs its whole body in a subshell with all three streams closed. The subshell drops
# the caller's EXIT trap, so a caller's cleanup never runs from here. Do not rely on `set -e` in there: the call is
# followed by `|| true`, so bash ignores errexit inside it; every step guards itself with `|| return 0` or a test. Arguments are
# expanded in the CALLER, so a call must pass `${var-}` for anything not certainly set (an empty value is left out).
# Never put a call between a command and the line that reads its $?. Values are enumerated words, integers, ticket keys
# and hashes only: a value that fails its key's rule drops the whole event (no partial line).
#
# Where: ${ASDLC_LEDGER_HOME:-${HOME:-}/.asdlc}/<slug>/ledger.jsonl (an override must be an absolute path). Slug: 16 hex
# of sha256("asdlc-ledger-repo-v1\n" + source), source = the origin URL with scheme and userinfo dropped, host
# lower-cased and a trailing "/" and ".git" dropped (scp form host:path becomes host/path; a local path or file:// URL
# as is), else the first root commit, else the absolute git common dir. The slug moves when a remote is added later or
# an unborn repo gets its first commit. The root, <slug> and the file must not be symlinks, the root and <slug> must be
# directories owned by the user (an existing one owned by someone else is refused), and the file must be a regular file or absent. Over 5 MiB the file is renamed to ledger.<epoch>.<pid>.jsonl and the newest 2 of those are kept.
#
# Exit codes: it never exits on its own; every function returns a status (asdlc_ledger always 0).
if declare -F asdlc_ledger >/dev/null 2>&1; then return 0; fi
if [ -z "${ASDLC_KEY_RE-}" ] || ! declare -F asdlc_is_key64 >/dev/null 2>&1; then
  _ll="${BASH_SOURCE[0]%/*}"; [ "$_ll" != "${BASH_SOURCE[0]}" ] || _ll=.
  . "$_ll/key-lib.sh"
  unset _ll
fi
# Absolute, so a caller that changes directory later still finds it.
_ll="${BASH_SOURCE[0]%/*}"; [ "$_ll" != "${BASH_SOURCE[0]}" ] || _ll=.
ASDLC_LEDGER__PLUGIN_JSON="$(CDPATH= cd "$_ll/.." 2>/dev/null && pwd)/.claude-plugin/plugin.json" || ASDLC_LEDGER__PLUGIN_JSON=/nonexistent
unset _ll

# THE EVENT TABLE (data). Per event, the keys in line order; each key is name:rule, a trailing ! marks a key an event
# cannot do without (an empty value is otherwise left out). Rules: id, enum, int, reasons, sha. Sets ASDLC_LEDGER__T
# (space-separated, no fork); status 1 for an unknown event.
asdlc_ledger__table() {
  case "${1-}" in
    impact_scan)  printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'pass:int' 'terms:int' ;;
    plan_stamp)   printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'sha:sha' 'tasks:int' 'open_questions:int' 'critic_blocker:int' \
                    'critic_should_fix:int' 'critic_note:int' 'critic_other:int' 'slices:int' ;;
    plan_status)  printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'from:enum' 'to:enum!' 'sha:sha' ;;
    approval_edit) printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'sha:sha' 'stamp:sha' 'sections:int' 'lines:int' 'l_what_else:int' \
                    'l_must_still_work:int' 'l_changes:int' 'l_tests:int' 'l_risk:int' 'l_other:int' 'answered:int' 'accepted:int' ;;
    plan_log)     printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'task:int!' 'role:enum!' 'verdict:enum!' ;;
    ticket_check) printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'result:enum!' 'source:enum' ;;
    review_mode)  printf -v ASDLC_LEDGER__T '%s ' 'id:id' 'mode:enum!' 'capped:int' 'files:int' 'lines:int' ;;
    review_tier)  printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'tier:enum!' 'reasons:reasons' 'rows:int' 'skim:enum' 'warnings:int' 'exit:int' ;;
    review_queue) printf -v ASDLC_LEDGER__T '%s ' 'waiting:int' 'building:int' 'max:int' 'full:int' ;;
    review_tour)  printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'hunks:int' 'match:int' 'partly:int' 'mismatch_code:int' 'mismatch_reader:int' 'mismatch:int' 'has_outcomes:int' ;;
    review_tests) printf -v ASDLC_LEDGER__T '%s ' 'id:id!' 'result:enum!' 'passed:int' 'failed:int' 'skipped:int' 'errored:int' 'new_failures:int' 'pre_existing:int' ;;
    *) ASDLC_LEDGER__T=""; return 1 ;;
  esac
}

# Lower-case ASCII, no fork (bash 3.2 has no ${v,,}): the result is in ASDLC_LEDGER__L.
asdlc_ledger__lc() {
  local v="${1-}" U=ABCDEFGHIJKLMNOPQRSTUVWXYZ L=abcdefghijklmnopqrstuvwxyz i=0 u l
  while [ "$i" -lt 26 ]; do
    u="${U:i:1}"; l="${L:i:1}"
    case "$v" in *"$u"*) v="${v//"$u"/$l}" ;; esac
    i=$((i + 1))
  done
  ASDLC_LEDGER__L="$v"
}

asdlc_ledger_on() { case "${ASDLC_LEDGER-}" in ""|1) return 0 ;; *) return 1 ;; esac; }

# sha256 of the argument (as is, no newline added), 64 lower-case hex; the tool chain of asdlc_machine_hash.
asdlc_ledger__sha() {
  local tool h
  for tool in sha256sum shasum openssl; do
    command -v "$tool" >/dev/null 2>&1 || continue
    case "$tool" in
      sha256sum) h="$(printf '%s' "${1-}" | sha256sum 2>/dev/null)" || h="" ;;
      shasum) h="$(printf '%s' "${1-}" | shasum -a 256 2>/dev/null)" || h="" ;;
      openssl) h="$(printf '%s' "${1-}" | openssl dgst -sha256 -r 2>/dev/null)" || h="" ;;
    esac
    h="${h%% *}"; asdlc_ledger__lc "$h"; h="$ASDLC_LEDGER__L"
    if [[ $h =~ ^[0-9a-f]{64}$ ]]; then printf '%s\n' "$h"; return 0; fi
  done
  return 1
}

# The repository identity text, before hashing (see the header). $1: the git common dir as git printed it.
asdlc_ledger__source() {
  local url="" rest auth path host p m
  url="$(git config --get remote.origin.url 2>/dev/null)" || url=""
  url="${url%%$'\n'*}"
  if [ -n "$url" ]; then
    case "$url" in
      file://*|/*|.*) printf '%s\n' "$url"; return 0 ;;
      *://*)
        rest="${url#*://}"; auth="${rest%%/*}"; path="${rest#"$auth"}"
        auth="${auth##*@}"
        asdlc_ledger__lc "$auth"; auth="$ASDLC_LEDGER__L"
        p="$auth$path" ;;
      *)
        if [[ $url =~ ^([^/:]+):(.*)$ ]]; then
          host="${BASH_REMATCH[1]##*@}"; path="${BASH_REMATCH[2]}"
          asdlc_ledger__lc "$host"; host="$ASDLC_LEDGER__L"
          p="$host/${path#/}"
        else
          printf '%s\n' "$url"; return 0   # a relative local path: opaque
        fi ;;
    esac
    p="${p%/}"; p="${p%.git}"
    printf '%s\n' "$p"; return 0
  fi
  m="$(git rev-list --max-parents=0 HEAD 2>/dev/null | sed -n 1p)" || m=""
  if [ -n "$m" ]; then printf 'root:%s\n' "$m"; return 0; fi
  m="${1-}"
  [ -n "$m" ] || return 1
  m="$(CDPATH= cd "$m" 2>/dev/null && pwd -P)" || return 1
  printf 'common:%s\n' "$m"
}

asdlc_ledger_slug() {
  local LC_ALL=C src h g
  g="$(git rev-parse --is-inside-work-tree --git-common-dir 2>/dev/null)" || return 1   # one git call: "true", then the dir
  [ "${g%%$'\n'*}" = true ] || return 1
  src="$(asdlc_ledger__source "${g#*$'\n'}")" || return 1
  [ -n "$src" ] || return 1
  h="$(asdlc_ledger__sha "asdlc-ledger-repo-v1"$'\n'"$src")" || return 1
  printf '%s\n' "${h:0:16}"
}

# The ledger root: the override, else $HOME/.asdlc, in ASDLC_LEDGER__R. Status 1 when neither is usable.
asdlc_ledger_root() {
  local r="${ASDLC_LEDGER_HOME-}"
  ASDLC_LEDGER__R=""
  if [ -z "$r" ]; then
    [ -n "${HOME-}" ] || return 1
    r="${HOME%/}/.asdlc"
  fi
  case "$r" in /*) ;; *) return 1 ;; esac
  while [ "${#r}" -gt 1 ] && [ "${r%/}" != "$r" ]; do r="${r%/}"; done
  ASDLC_LEDGER__R="$r"
}

asdlc_ledger_path() {
  local root slug
  asdlc_ledger_on || return 1
  asdlc_ledger_root || return 1; root="$ASDLC_LEDGER__R"
  slug="$(asdlc_ledger_slug)" || return 1
  printf '%s/%s/ledger.jsonl\n' "$root" "$slug"
}

# <rule> <value>: sets ASDLC_LEDGER__V to the value to store (status 0), or status 1 to drop the event. No fork unless an id
# is hashed. LC_ALL=C is set by the caller.
asdlc_ledger__value() {
  local rule="$1" v="$2" re h
  ASDLC_LEDGER__V=""
  case "$v" in *$'\n'*) return 1 ;; esac
  case "$rule" in
    id)
      re="^${ASDLC_KEY_RE}(-s[0-9]+)?\$"
      if [[ $v =~ $re ]] && [ "${#v}" -le 64 ]; then ASDLC_LEDGER__V="$v"; return 0; fi
      # Any other id (a PRD basename, a review id) is stored as a hash. Only plain name characters are accepted at all.
      [[ $v =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && [ "${#v}" -le 128 ] || return 1
      h="$(asdlc_ledger__sha "asdlc-ledger-id-v1"$'\n'"$v")" || return 1
      ASDLC_LEDGER__V="p-${h:0:12}" ;;
    enum)
      asdlc_ledger__lc "$v"; v="$ASDLC_LEDGER__L"
      [[ $v =~ ^[a-z][a-z0-9_-]{0,31}$ ]] || return 1
      ASDLC_LEDGER__V="$v" ;;
    int)
      [[ $v =~ ^[0-9]{1,9}$ ]] || return 1
      ASDLC_LEDGER__V="$((10#$v))" ;;
    reasons) [[ $v =~ ^[a-z-]+(,[a-z-]+){0,8}$ ]] || return 1; ASDLC_LEDGER__V="$v" ;;
    sha) [[ $v =~ ^[0-9a-f]{16}$ ]] || return 1; ASDLC_LEDGER__V="$v" ;;
    *) return 1 ;;
  esac
}

# The plugin version from .claude-plugin/plugin.json ("unknown" when unreadable), in ASDLC_LEDGER__P.
asdlc_ledger__plugin() {
  local l v="" re='"version"[[:space:]]*:[[:space:]]*"([^"]*)"'
  if [ -r "$ASDLC_LEDGER__PLUGIN_JSON" ]; then
    while IFS= read -r l || [ -n "$l" ]; do
      if [[ $l =~ $re ]]; then v="${BASH_REMATCH[1]}"; break; fi
    done < "$ASDLC_LEDGER__PLUGIN_JSON"
  fi
  [[ $v =~ ^[0-9A-Za-z][0-9A-Za-z.+-]{0,31}$ ]] || v=unknown
  ASDLC_LEDGER__P="$v"
}

# Is <path> owned by the user? A function so a test can override it (a file made by another user cannot be built in a test).
asdlc_ledger__owned() { [ -O "${1-}" ]; }

# <root> <slug>: sets ASDLC_LEDGER__S to ok or why the location is unusable (see asdlc_ledger_state); status 0 only for ok.
# Looks only; a root or <slug> directory that is absent is fine (the writer creates it).
asdlc_ledger__loc() {
  local root="${1-}" dir="${1-}/${2-}" file="${1-}/${2-}/ledger.jsonl"
  ASDLC_LEDGER__S=symlink
  [ ! -L "$root" ] || return 1
  if [ -e "$root" ]; then
    ASDLC_LEDGER__S=not-dir; [ -d "$root" ] || return 1
    ASDLC_LEDGER__S=not-owned; asdlc_ledger__owned "$root" || return 1
  fi
  ASDLC_LEDGER__S=symlink
  [ ! -L "$dir" ] || return 1
  if [ -e "$dir" ]; then
    ASDLC_LEDGER__S=not-dir; [ -d "$dir" ] || return 1
    ASDLC_LEDGER__S=not-owned; asdlc_ledger__owned "$dir" || return 1
    ASDLC_LEDGER__S=not-writable; [ -w "$dir" ] || return 1
  fi
  ASDLC_LEDGER__S=symlink
  [ ! -L "$file" ] || return 1
  ASDLC_LEDGER__S=not-file
  [ ! -e "$file" ] || [ -f "$file" ] || return 1
  ASDLC_LEDGER__S=ok
}

asdlc_ledger_state() {
  local LC_ALL=C slug
  if ! asdlc_ledger_on; then echo off; return 1; fi
  if ! asdlc_ledger_root; then echo no-home; return 1; fi
  slug="$(asdlc_ledger_slug)" || { echo no-repo; return 1; }
  asdlc_ledger__loc "$ASDLC_LEDGER__R" "$slug" || { printf '%s\n' "$ASDLC_LEDGER__S"; return 1; }
  echo ok
}

# <dir>: the rotated ledger file names in it, oldest first (see the header).
asdlc_ledger_rotated() {
  local LC_ALL=C d="${1-}" f n i j t k=() e1 p1 e2 p2 re='^ledger\.([0-9]+)\.([0-9]+)\.jsonl$'
  [ -n "$d" ] && [ -d "$d" ] || return 0
  for f in "$d"/ledger.[0-9]*.jsonl; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    n="${f##*/}"
    [[ $n =~ $re ]] || continue
    k+=("$n")
  done
  # Insertion sort by (epoch, pid) as numbers: the list is at most a few names, and a glob sorts as text.
  i=1
  while [ "$i" -lt "${#k[@]}" ]; do
    t="${k[i]}"; j=$((i - 1))
    [[ $t =~ $re ]]; e1=$((10#${BASH_REMATCH[1]})); p1=$((10#${BASH_REMATCH[2]}))
    while [ "$j" -ge 0 ]; do
      [[ ${k[j]} =~ $re ]]; e2=$((10#${BASH_REMATCH[1]})); p2=$((10#${BASH_REMATCH[2]}))
      if [ "$e2" -gt "$e1" ] || { [ "$e2" -eq "$e1" ] && [ "$p2" -gt "$p1" ]; }; then
        k[j+1]="${k[j]}"; j=$((j - 1))
      else break; fi
    done
    k[j+1]="$t"; i=$((i + 1))
  done
  for n in ${k[@]+"${k[@]}"}; do printf '%s\n' "$n"; done
  return 0
}

# The body of asdlc_ledger; runs only inside its subshell (LC_ALL=C and umask 077 are set there). It does not depend on
# errexit: every step that can fail guards itself.
asdlc_ledger__emit() {
  local ev="${1-}" spec k rule req a val key found n line="" root slug dir file size gen keep f
  local keys=() arg
  asdlc_ledger_on || return 0
  shift
  asdlc_ledger__table "$ev" || return 0
  keys=($ASDLC_LEDGER__T)
  [ "${#keys[@]}" -gt 0 ] || return 0
  # Every argument is key=value with a key of this event, once.
  for arg in "$@"; do
    case "$arg" in *=*) ;; *) return 0 ;; esac
    key="${arg%%=*}"; found=0
    for spec in "${keys[@]}"; do [ "${spec%%:*}" = "$key" ] && found=$((found + 1)); done
    [ "$found" -eq 1 ] || return 0
  done
  for spec in "${keys[@]}"; do
    k="${spec%%:*}"; rule="${spec#*:}"; req=0
    case "$rule" in *'!') req=1; rule="${rule%!}" ;; esac
    n=0; val=""
    for arg in "$@"; do
      if [ "${arg%%=*}" = "$k" ]; then n=$((n + 1)); val="${arg#*=}"; fi
    done
    [ "$n" -le 1 ] || return 0
    if [ -z "$val" ]; then [ "$req" -eq 0 ] || return 0; continue; fi
    asdlc_ledger__value "$rule" "$val" || return 0
    val="$ASDLC_LEDGER__V"
    case "$rule" in
      id|enum|sha|reasons) line="$line,\"$k\":\"$val\"" ;;
      *) line="$line,\"$k\":$val" ;;
    esac
  done
  asdlc_ledger_root || return 0; root="$ASDLC_LEDGER__R"
  slug="$(asdlc_ledger_slug)" || return 0
  dir="$root/$slug"; file="$dir/ledger.jsonl"
  asdlc_ledger__loc "$root" "$slug" || return 0
  mkdir -p "$dir" || return 0
  asdlc_ledger__loc "$root" "$slug" || return 0
  [ -d "$dir" ] && [ -w "$dir" ] || return 0
  asdlc_ledger__plugin
  line="{\"v\":1,\"at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"ev\":\"$ev\",\"plugin\":\"$ASDLC_LEDGER__P\"$line}"
  if [ -f "$file" ]; then
    size="$(wc -c < "$file")" || size=0
    size="${size//[[:space:]]/}"
    if [ "${size:-0}" -gt 5242880 ]; then
      # $$ is the caller's pid in a subshell, so the name takes the pid of a fresh process: two writers never share it.
      gen="$(sh -c 'echo $PPID')" || gen=$RANDOM
      mv "$file" "$dir/ledger.$(date +%s).$gen.jsonl" 2>/dev/null || true
      keep=()
      while IFS= read -r f; do
        [ -n "$f" ] && keep+=("$dir/$f")
      done < <(asdlc_ledger_rotated "$dir")
      if [ "${#keep[@]}" -gt 2 ]; then
        n=$(( ${#keep[@]} - 2 ))
        for f in "${keep[@]}"; do
          [ "$n" -gt 0 ] || break
          rm -f "$f" 2>/dev/null || true; n=$((n - 1))
        done
      fi
    fi
  fi
  printf '%s\n' "$line" >> "$file"
}

# The id as the writer stores it (ledger.sh uses it for --id): a ticket key (with an optional -s<k>) as is, any other plain
# name as p-<12 hex of sha256("asdlc-ledger-id-v1\n" + id)>. Status 1 when the writer would drop it.
asdlc_ledger_id() {
  local LC_ALL=C
  asdlc_ledger__value id "${1-}" || return 1
  printf '%s\n' "$ASDLC_LEDGER__V"
}

asdlc_ledger() {
  ( set -euo pipefail; trap - EXIT; export LC_ALL=C; umask 077; asdlc_ledger__emit "$@" ) </dev/null >/dev/null 2>&1 || true   # || true: the caller's set -e must not end the caller here
  return 0
}
