# shellcheck shell=bash
# Shared helpers for the Jira leg: project config, fixture mode, HTTP calls.
# Sourced by the scripts in this directory; not meant to be run on its own.
# Written for bash 3.2 (macOS): no associative arrays, and never expand a
# possibly-empty array under `set -u` without the ${a[@]+"${a[@]}"} guard.
# Exit codes: a sourced library, so what it exits with is the calling script's exit code, and each
# script's header and the README's exit-code tables say what it means there. The literal codes here:
# 1 (asdlc_die, asdlc_check_jira_url, asdlc_get_json, asdlc_send_json) no config where one is required,
# a --fixtures directory that does not exist, a setting unset or refused (JIRA_BASE_URL, BB_WORKSPACE,
# BB_REPO, PIPELINE_COMMENT_MARKER), a Jira or Bitbucket call refused, or an MCP request that could not
# be written; 2 a refusal before anything is read or written (asdlc_refuse_test_modes,
# asdlc_refuse_worktree, a PR id or source branch that gives no slot name, no Claude Code session, or a
# Bitbucket MCP setup that is not usable). A token unset (asdlc_need_jira, asdlc_need_bb) is 1 too,
# from bash's ${VAR:?}. Every other function returns a status, described where it is defined.

_ld="${BASH_SOURCE[0]%/*}"; [ "$_ld" != "${BASH_SOURCE[0]}" ] || _ld=.   # dirname without a process
ASDLC_JIRA_SCRIPTS="$(cd "$_ld" && pwd)"
ASDLC_JIRA_HOME="${ASDLC_JIRA_SCRIPTS%/*}"; [ -n "$ASDLC_JIRA_HOME" ] || ASDLC_JIRA_HOME=/
# The plugin's shared scripts (plan-state.sh): absolute, so no caller keeps a ../ path in use.
ASDLC_SHARED_SCRIPTS="$(cd "$ASDLC_JIRA_HOME/../scripts" && pwd)"
. "$ASDLC_SHARED_SCRIPTS/worktree-lib.sh"   # asdlc_linked_worktree
. "$ASDLC_SHARED_SCRIPTS/session-lib.sh"    # asdlc_session_id (the search request slot)
. "$ASDLC_SHARED_SCRIPTS/test-env-lib.sh"   # the TEST_ENV grammar (asdlc_test_env_check, _lines, _refs)
. "$ASDLC_SHARED_SCRIPTS/key-lib.sh"        # asdlc_is_key64, asdlc_plain_file, asdlc_hex_of (the trap scripts use them)

# Keys a project's .asdlc/jira.conf may set. The file is parsed, never sourced,
# and anything outside this list is ignored with a warning, so a committed
# config can't run code or override PATH and friends.
ASDLC_CONF_KEYS="JIRA_BASE_URL JIRA_PROJECT_KEY JIRA_PROJECT_NAME JIRA_BOARD_ID
BB_WORKSPACE BB_REPO BB_AUTH TARGET_BRANCH
STATUS_DEFAULT STATUS_TODO STATUS_IN_PROGRESS STATUS_NEEDS_INFO STATUS_TESTING
NOTIFY_ACCOUNT_IDS TEMPLATE_BUG_TYPES TICKET_CHECK_MODE PIPELINE_COMMENT_MARKER
LINK_BLOCKER_TYPES LINK_DUPLICATE_TYPES SENSITIVE_TOPICS
ACCESS_RULES_PATH KNOWN_TRAPS_PATH IMPACT_EXTRA_PATHS IMPACT_EXCLUDE
MAX_IMAGES MAX_IMAGE_MB REVIEW_COUNCIL_FILES REVIEW_COUNCIL_LINES REVIEW_COUNCIL_PATHS
REVIEW_SECURITY_CONTENT REVIEW_QUEUE_MAX JIRA_TRANSPORT BB_TRANSPORT TEST_ENV WORKTREE_LINKS
EDIT_GUARD"

# The built-in sensitive topics: generic words, always on. A project adds its own in SENSITIVE_TOPICS;
# asdlc_topics merges the two and is the only reader of either.
ASDLC_TOPICS_BUILTIN="access,permission,payment,billing,pii,secret,migration"

# Defaults: generic values only. Project values (site, keys, branch) have none.
asdlc_conf_defaults() {
  JIRA_BASE_URL=""; JIRA_PROJECT_KEY=""; JIRA_PROJECT_NAME=""; JIRA_BOARD_ID=""
  BB_WORKSPACE=""; BB_REPO=""; BB_AUTH="bearer"; TARGET_BRANCH=""
  STATUS_DEFAULT="To Do"; STATUS_TODO="To Do"; STATUS_IN_PROGRESS="In Progress"
  STATUS_NEEDS_INFO="Needs info"; STATUS_TESTING="Testing"
  NOTIFY_ACCOUNT_IDS=""; TEMPLATE_BUG_TYPES="Bug"; TICKET_CHECK_MODE="warn"
  PIPELINE_COMMENT_MARKER="[asdlc]"
  LINK_BLOCKER_TYPES="Blocks"; LINK_DUPLICATE_TYPES="Duplicate,Cloners"
  SENSITIVE_TOPICS=""
  ACCESS_RULES_PATH="docs/access-rules.md"; KNOWN_TRAPS_PATH="docs/known-traps.md"
  IMPACT_EXTRA_PATHS=""; IMPACT_EXCLUDE=".git,node_modules,.venv"
  MAX_IMAGES="10"; MAX_IMAGE_MB="5"
  JIRA_TRANSPORT="auto"; BB_TRANSPORT="rest"
  REVIEW_COUNCIL_FILES="10"; REVIEW_COUNCIL_LINES="400"; REVIEW_QUEUE_MAX="3"
  TEST_ENV=""; WORKTREE_LINKS=""
  EDIT_GUARD="off"   # hooks/edit-guard.sh: on, or anything else for off
  REVIEW_COUNCIL_PATHS='(migration|migrations|auth|security|secret|credential|password|payment|billing|Dockerfile|\.github/|\.asdlc/|terraform|helm|k8s|deploy|infra)'
  # Added lines that put a PR in the security depth (review-mode.sh): a case-insensitive POSIX ERE,
  # word-bounded with bracket classes, never \b, \< or \| (BSD and GNU grep differ on those).
  REVIEW_SECURITY_CONTENT='(^|[^[:alnum:]_])(set_cookie|set-cookie|samesite|httponly|csrf[[:alnum:]_]*|allowed_hosts|check_host|trustedhost[[:alnum:]_]*|tmux|websocket|popen|subprocess|child_process|execsync|spawnsync|os\.system|authenticat[[:alnum:]_]*|authoriz[[:alnum:]_]*|permission_classes|login_required|jwt|apirouter|urlpatterns|pickle\.loads?|yaml\.load|openpty|forkpty|pty\.fork|send_file|fileresponse|send_from_directory)([^[:alnum:]_]|$)|@(app|router|bp|blueprint)\.(get|post|put|patch|delete|websocket|route)[[:space:]]*\(|shell[[:space:]]*=[[:space:]]*true|headers(\.get\(|\[|\.)[[:space:]]*["'\'']?(origin|host)([^[:alnum:]_]|$)|(^|[^[:alnum:]_.])(eval|exec)[[:space:]]*\('
}

asdlc_die()  { echo "$*" >&2; exit 1; }
asdlc_warn() { echo "warn: $*" >&2; }

asdlc_trim() {  # <string> -> string without leading/trailing whitespace
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

asdlc_is_conf_key() {
  case " ${ASDLC_CONF_KEYS//$'\n'/ } " in *" $1 "*) return 0 ;; esac
  return 1
}

# Path of the project's config: --conf / ASDLC_JIRA_CONF, else .asdlc/jira.conf
# at the git root, else in the current directory.
asdlc_conf_path() {
  if [ -n "${ASDLC_JIRA_CONF:-}" ]; then printf '%s' "$ASDLC_JIRA_CONF"; return; fi
  local top; top="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  printf '%s' "$top/.asdlc/jira.conf"
}

# Read KEY=value lines into shell variables. Blank lines and lines starting
# with # are skipped; one pair of surrounding quotes is stripped from values.
asdlc_conf_parse() {  # <file>
  local line key val n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="$(asdlc_trim "${line%$'\r'}")"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *=*) ;; *) asdlc_warn "$1:$n: no '=', line ignored"; continue ;; esac
    key="$(asdlc_trim "${line%%=*}")"; val="$(asdlc_trim "${line#*=}")"
    case "$val" in
      \"*\") val="${val#\"}"; val="${val%\"}" ;;
      \'*\') val="${val#\'}"; val="${val%\'}" ;;
    esac
    if ! asdlc_is_conf_key "$key"; then asdlc_warn "$1:$n: unknown key '$key' ignored"; continue; fi
    printf -v "$key" '%s' "$val"
  done < "$1"
}

# asdlc_conf_values_at <commit> <KEY>...: the one place that reads .asdlc/jira.conf at a commit of the
# current repository (review-traps.sh and review-report.sh both use it; do not copy this rule).
# It reads the file only when the tree entry at exactly that path (git ls-tree --full-tree) is a regular
# file (mode 100644 or 100755), at most its first 65536 bytes up to the last whole line (a line whose
# newline is past byte 65536 is dropped: it cannot be told from a cut one), and parses it with
# asdlc_conf_defaults and asdlc_conf_parse in a subshell, its warnings dropped: parsed, never sourced. It prints one line per
# <KEY>, in order: the value from the file, else the default. A <KEY> must be a config key and match
# ^[A-Z][A-Z0-9_]*$, and a <commit> must not start with '-': otherwise it is a usage error.
# Status: 0 the config was read; 1 there is no regular file at that path (the defaults are printed);
# 2 a usage error or a git read failed (nothing is printed). Call it as
#   v="$(asdlc_conf_values_at "$c" KEY)" || st=$?   (with st=0 first), never as a bare assignment under set -e.
# A caller's $(...) strips the trailing newline, so read several values with read, one per line (an empty
# last value then reads as empty), never by cutting at the last newline.
asdlc_conf_values_at() {
  local commit="${1-}" e meta mode sha size dir="" got=0 k out rc n
  local -a keys=()
  [ $# -ge 2 ] || return 2
  case "$commit" in ''|-*) return 2 ;; esac
  shift
  for k in "$@"; do
    asdlc_is_conf_key "$k" || return 2
    case "$k" in [A-Z]*) ;; *) return 2 ;; esac
    case "$k" in *[!A-Z0-9_]*) return 2 ;; esac   # these two repeat asdlc_is_conf_key on purpose: a second line of defence
    keys+=("$k")
  done
  e="$(git ls-tree --full-tree "$commit" -- .asdlc/jira.conf 2>/dev/null)" || return 2
  [ "${e#*$'\t'}" = .asdlc/jira.conf ] || got=1
  if [ "$got" -eq 0 ]; then
    meta="${e%%$'\t'*}"; mode="${meta%% *}"; sha="${meta##* }"
    case "$mode" in 100644|100755) ;; *) got=1 ;; esac
  fi
  rc="$got"
  if [ "$got" -eq 0 ]; then
    dir="$(mktemp -d 2>/dev/null)" || return 2
    size="$(git cat-file -s "$sha" 2>/dev/null)" || rc=2
    case "$size" in ''|*[!0-9]*) rc=2 ;; esac
    if [ "$rc" -eq 2 ]; then
      :
    elif [ "$size" -le 65536 ]; then
      git cat-file blob "$sha" > "$dir/conf" 2>/dev/null || rc=2
    else
      { git cat-file blob "$sha" 2>/dev/null || :; } | head -c 65536 > "$dir/raw"   # the cut ends the reader early
      if [ "$(wc -c < "$dir/raw" | tr -d '[:space:]')" != 65536 ]; then
        rc=2
      else
        n="$(LC_ALL=C tr -cd '\n' < "$dir/raw" | wc -c | tr -d '[:space:]')"
        case "$n" in ''|*[!0-9]*) rc=2 ;; 0) : > "$dir/conf" ;; *) LC_ALL=C head -n "$n" "$dir/raw" > "$dir/conf" || rc=2 ;; esac
      fi
    fi
  fi
  if [ "$rc" -ne 2 ]; then
    out="$(
      asdlc_conf_defaults
      if [ "$got" -eq 0 ]; then asdlc_conf_parse "$dir/conf" 2>/dev/null || :; fi
      for k in "${keys[@]}"; do printf '%s\n' "${!k-}"; done
      printf .   # keeps a last empty value: $(...) would strip its newline
    )" || rc=2
  fi
  [ -z "$dir" ] || rm -rf "$dir"   # the one cleanup path
  [ "$rc" -ge 2 ] || printf '%s' "${out%.}"
  return "$rc"
}

# Extra sentence for the missing-config error when this is a linked worktree and the main checkout
# has a config the worktree can't see. Empty otherwise, and when --conf / ASDLC_JIRA_CONF was given.
# Only called on the missing-config path; it never refuses.
asdlc_worktree_conf_hint() {
  [ -z "${ASDLC_JIRA_CONF:-}" ] || return 0
  asdlc_linked_worktree || return 0
  [ -f "$ASDLC_MAIN_CHECKOUT/.asdlc/jira.conf" ] || return 0
  if git -C "$ASDLC_MAIN_CHECKOUT" ls-files --error-unmatch .asdlc/jira.conf >/dev/null 2>&1; then
    printf ' This is a git worktree: the config is committed in the main checkout (%s) but not on this worktree'"'"'s branch. Run from the main checkout, or bring that commit into this branch.' "$ASDLC_MAIN_CHECKOUT"
  else
    printf ' This is a git worktree: the config is in the main checkout (%s) but not committed, so worktrees don'"'"'t get it. Run from the main checkout, or commit .asdlc/jira.conf.' "$ASDLC_MAIN_CHECKOUT"
  fi
}

# Load defaults + the project config. A missing config is fatal unless
# ASDLC_CONF_OPTIONAL=1 (for scripts that can run on defaults and arguments).
asdlc_load_conf() {
  asdlc_conf_defaults
  ASDLC_CONF_FILE="$(asdlc_conf_path)"
  if [ -f "$ASDLC_CONF_FILE" ]; then
    asdlc_conf_parse "$ASDLC_CONF_FILE"
  elif [ "${ASDLC_CONF_OPTIONAL:-0}" != "1" ]; then
    asdlc_die "No Jira config at $ASDLC_CONF_FILE — run /asdlc:jira-setup in the project repo first.$(asdlc_worktree_conf_hint)"
  fi
  while [ "${JIRA_BASE_URL%/}" != "$JIRA_BASE_URL" ]; do JIRA_BASE_URL="${JIRA_BASE_URL%/}"; done
}

# Strip the shared flags (--fixtures DIR, --conf FILE) from a script's
# arguments and load the config. Remaining arguments land in ASDLC_ARGS;
# restore them with: set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
asdlc_init() {
  ASDLC_ARGS=(); ASDLC_CONF_GIVEN=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --fixtures) ASDLC_FIXTURES="${2:?--fixtures needs a directory}"; shift 2 ;;
      --conf)     ASDLC_JIRA_CONF="${2:?--conf needs a file}"; ASDLC_CONF_GIVEN=1; shift 2 ;;
      *)          ASDLC_ARGS+=("$1"); shift ;;
    esac
  done
  ASDLC_FIXTURES="${ASDLC_FIXTURES:-}"
  if [ -n "$ASDLC_FIXTURES" ] && [ ! -d "$ASDLC_FIXTURES" ]; then
    asdlc_die "fixtures directory not found: $ASDLC_FIXTURES"
  fi
  asdlc_load_conf
}

# Fixture mode (ASDLC_FIXTURES / --fixtures) and --conf are test transports. The gate scripts
# (run-state.sh next-slice, review-queue.sh, bb-pr-comment.sh) refuse them unless the test
# opt-in ASDLC_TEST_FIXTURE_CHECK=1 is set: next-slice and review-queue.sh are pre-approved
# commands, and an inline env prefix does not match a pre-approved command prefix, so using
# the opt-in prompts the user. Call after asdlc_init. Exits 2 with one line on stderr.
asdlc_refuse_test_modes() {  # <what>
  [ "${ASDLC_TEST_FIXTURE_CHECK:-}" = 1 ] && return 0
  if [ -n "${ASDLC_FIXTURES:-}" ] || [ "${ASDLC_CONF_GIVEN:-0}" = 1 ]; then
    echo "$1: refused: --fixtures and --conf are test modes, not for this gate (nothing was read or written)" >&2
    exit 2
  fi
}

# /asdlc:jira-run keeps its plans, claims and run registrations in the main checkout (plan
# worktrees are only driven from there), so run-state.sh lock and
# start-branch and every jira-setup.sh subcommand stop in a linked worktree. Never call this from
# asdlc_init or asdlc_load_conf: /asdlc:ship and /asdlc:merged read the config from a worktree.
# Call after asdlc_init. Exits 2 with one line on stderr.
asdlc_refuse_worktree() {  # <what>
  if asdlc_linked_worktree; then
    echo "$1: refused: this is a git worktree ($ASDLC_WT_TOP); /asdlc:jira-run keeps its plans, plan claims and run registrations in the main checkout. Run it from $ASDLC_MAIN_CHECKOUT, with worktree isolation off. To work on several plans at once (the parallel flow), start more Claude Code sessions in the main checkout: each run claims its own plan, and plan worktrees are driven from there." >&2
    exit 2
  fi
}

# The Jira token is sent to JIRA_BASE_URL, and a committed config sets that, so
# the config alone must never decide where credentials go. The URL must be a
# bare https://host[:port], and the host must be *.atlassian.net or be listed
# in ASDLC_JIRA_ALLOWED_HOSTS (comma-separated). That variable is read from the
# user's environment only and is deliberately not a config key, so a repo can't
# grant itself a host. The same rule holds over MCP (no token, but the host becomes
# the cloudId the model is told to call), so every Jira script checks the URL the
# same way: asdlc_need_jira_base (set, then this check) before it uses the site.
# asdlc_jira_url_ok returns 1 with the reason on stderr; asdlc_check_jira_url
# exits 1 with it. Matching uses [[ =~ ]] rather than grep, which works per line
# and would pass a multi-line value if one of its lines looked fine.
asdlc_jira_url_ok() {  # <url>
  local url="$1" host h shape cloud
  while [ "${url%/}" != "$url" ]; do url="${url%/}"; done
  shape='^https://[A-Za-z0-9.-]+(:[0-9]+)?$'
  cloud='^[A-Za-z0-9-]+\.atlassian\.net$'
  if ! [[ $url =~ $shape ]]; then
    echo "JIRA_BASE_URL '$(printf '%s' "$url" | tr -cd '[:print:]')' is refused: it must be just https://<host> (https only; no user@, path, query or fragment). Nothing was sent." >&2
    return 1
  fi
  host="${url#https://}"; host="$(printf '%s' "${host%%:*}" | tr '[:upper:]' '[:lower:]')"
  if [[ $host =~ $cloud ]]; then return 0; fi
  while IFS= read -r h; do
    if [ "$(printf '%s' "$h" | tr '[:upper:]' '[:lower:]')" = "$host" ]; then return 0; fi
  done < <(asdlc_split_csv "${ASDLC_JIRA_ALLOWED_HOSTS:-}")
  echo "JIRA_BASE_URL host '$host' is not an *.atlassian.net site, so your Jira token is not sent there. If it is your own Jira Data Center, run: export ASDLC_JIRA_ALLOWED_HOSTS=$host in your shell profile (never in the repo's config)." >&2
  return 1
}
asdlc_check_jira_url() { asdlc_jira_url_ok "$1" || exit 1; }  # <url>
# JIRA_BASE_URL is set and allowed, or exit 1 with the reason. REST, fixtures and MCP alike.
asdlc_need_jira_base() {
  [ -n "$JIRA_BASE_URL" ] || asdlc_die "JIRA_BASE_URL is not set in $ASDLC_CONF_FILE"
  asdlc_check_jira_url "$JIRA_BASE_URL"
}

# Workspace and repo slugs go straight into API paths: allow only what
# Bitbucket uses, and refuse a leading '-' or a '.'/'..' path segment.
asdlc_check_bb_target() {
  local k v slug='^[A-Za-z0-9._-]+$'
  for k in BB_WORKSPACE BB_REPO; do
    v="${!k}"
    if ! [[ $v =~ $slug ]] || [ "$v" = "." ] || [ "$v" = ".." ] || [ "${v#-}" != "$v" ]; then
      asdlc_die "$k '$(printf '%s' "$v" | tr -cd '[:print:]')' is refused: use only letters, digits, '.', '_' and '-', not starting with '-', and not '.' or '..'."
    fi
  done
}

# TEST_ENV (parallel builds): its grammar and the helpers asdlc_test_env_check, _lines and
# _refs live in scripts/test-env-lib.sh (1.16.0), sourced at the top of this file.

# WORKTREE_LINKS (parallel builds): untracked paths of the main checkout that each plan worktree
# (.worktrees/<id>, made by run-state.sh start-branch) gets as a symbolic link to <main>/<path>, for
# example WORKTREE_LINKS=.venv,.env,node_modules. A plan worktree is a fresh checkout of the target
# branch, so without a link it has no untracked file of the main checkout (virtualenv, .env, installed
# packages). Links share those files across branches: an install made in one build is seen by every
# build. Repo-relative paths, separated by commas or spaces; empty (the default) links nothing.
# Each path: only [A-Za-z0-9._@+/-]; not absolute, not starting with '-'; no empty, '.', '..' or '.git'
# segment; its first segment is none of plans, prds, .asdlc, .worktrees (the main checkout's own state,
# never shared into a worktree); it exists in <main> and is not tracked by git (a tracked path is in
# every worktree already). One trailing '/' is dropped. Since 1.16.0 it must also resolve, every
# symbolic link followed (asdlc_physical_path in worktree-lib.sh: the path itself and its parents in
# <main>), to a path inside <main> whose first segment is none of plans, prds, .asdlc, .git, .worktrees
# (any case), so a link in a worktree never leads out of the repository, nor into its own state, even
# when <main>/<path> is itself a symbolic link (security MINOR of the 1.15.0 review).
# asdlc_worktree_links_check <main>: prints each path once, in order; returns 0 when every path is
# good, else 1 with one line on stderr naming WORKTREE_LINKS and the first bad path. It never exits.
asdlc_worktree_links_check() {
  local main="$1" v p seen=" " shown rest seg first mainp real rfirst
  mainp="$(CDPATH='' cd -P -- "$main" 2>/dev/null && pwd -P)" || mainp="$main"
  v="${WORKTREE_LINKS//$'\t'/ }"
  if ( LC_ALL=C; [[ $v == *[[:cntrl:]]* ]] ); then
    echo "WORKTREE_LINKS is refused: it holds a newline or other control character" >&2
    return 1
  fi
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    shown="$(printf '%s' "$p" | LC_ALL=C tr -c '[:print:]' '?')"
    case "$p" in
      /*) echo "WORKTREE_LINKS path '$shown' is refused: it is absolute (paths are relative to the repository root)" >&2; return 1 ;;
      -*) echo "WORKTREE_LINKS path '$shown' is refused: it starts with '-'" >&2; return 1 ;;
    esac
    if ! ( LC_ALL=C; [[ $p =~ ^[A-Za-z0-9._@+/-]+$ ]] ); then
      echo "WORKTREE_LINKS path '$shown' is refused: use only letters, digits and . _ @ + / -" >&2; return 1
    fi
    p="${p%/}"; rest="$p/"; first=""
    while [ -n "$rest" ]; do
      seg="${rest%%/*}"; rest="${rest#*/}"
      case "$seg" in
        ''|.) echo "WORKTREE_LINKS path '$shown' is refused: it has an empty or '.' segment" >&2; return 1 ;;
        ..) echo "WORKTREE_LINKS path '$shown' is refused: it has a '..' segment" >&2; return 1 ;;
        .git) echo "WORKTREE_LINKS path '$shown' is refused: it names .git" >&2; return 1 ;;
      esac
      [ -n "$first" ] || first="$seg"
    done
    case "$first" in
      plans|prds|.asdlc|.worktrees)
        echo "WORKTREE_LINKS path '$shown' is refused: $first belongs to the main checkout (plans, prds, .asdlc and .worktrees are never linked)" >&2
        return 1 ;;
    esac
    case "$seen" in *" $p "*) continue ;; esac
    seen="$seen$p "
    if [ ! -e "$main/$p" ] && [ ! -L "$main/$p" ]; then
      echo "WORKTREE_LINKS path '$p' is refused: it does not exist in the main checkout ($main)" >&2; return 1
    fi
    if [ -n "$(git -C "$main" ls-files -- ":(literal)$p" 2>/dev/null)" ]; then
      echo "WORKTREE_LINKS path '$p' is refused: it is tracked by git, so every worktree has it already" >&2; return 1
    fi
    if ! real="$(asdlc_physical_path "$mainp/$p")"; then
      echo "WORKTREE_LINKS path '$p' is refused: it cannot be resolved (a loop of symbolic links, or a parent that cannot be entered)" >&2; return 1
    fi
    case "$real" in
      "$mainp"/?*) ;;
      *) echo "WORKTREE_LINKS path '$p' is refused: it resolves to $real, outside the repository ($mainp); a link must never lead out of it" >&2; return 1 ;;
    esac
    rfirst="${real#"$mainp"/}"; rfirst="${rfirst%%/*}"
    case "$(printf '%s' "$rfirst" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in
      plans|prds|.asdlc|.git|.worktrees)
        echo "WORKTREE_LINKS path '$p' is refused: it resolves to $real, inside $rfirst (the main checkout's own state, never linked)" >&2; return 1 ;;
    esac
    printf '%s\n' "$p"
  done < <(printf '%s\n' "$v" | LC_ALL=C tr ', ' '\n\n')
  return 0
}

asdlc_need_jira() {
  asdlc_need_jira_base
  [ -n "$ASDLC_FIXTURES" ] && return 0
  : "${JIRA_EMAIL:?set JIRA_EMAIL (your Atlassian login email)}"
  : "${JIRA_TOKEN:?set JIRA_TOKEN (a Jira API token)}"
}

asdlc_need_bb() {
  [ -n "$BB_WORKSPACE" ] || asdlc_die "BB_WORKSPACE is not set in $ASDLC_CONF_FILE"
  [ -n "$BB_REPO" ]      || asdlc_die "BB_REPO is not set in $ASDLC_CONF_FILE"
  asdlc_check_bb_target
  [ -n "$ASDLC_FIXTURES" ] && return 0
  : "${BITBUCKET_TOKEN:?set BITBUCKET_TOKEN}"
  if [ "$BB_AUTH" = "basic" ]; then : "${BITBUCKET_EMAIL:?set BITBUCKET_EMAIL (BB_AUTH=basic)}"; fi
}

# asdlc_curl_args <jira|bb> <METHOD> <path> <outfile> [curl args...]
# Builds curl's whole argument list into the global array ASDLC_CURL_ARGV
# (bash 3.2 can't return an array). Tests look the arguments up by name.
# ASDLC_CURL_ACCEPT overrides the Accept header (downloads send */*).
asdlc_curl_args() {
  local svc="$1" method="$2" path="$3" out="$4"; shift 4
  ASDLC_CURL_ARGV=(-sS -o "$out" -w '%{http_code}' -H "Accept: ${ASDLC_CURL_ACCEPT:-application/json}")
  case "$svc" in
    jira) asdlc_check_jira_url "$JIRA_BASE_URL"   # the last stop before the token is sent (exit 1)
          ASDLC_CURL_ARGV+=(--user "$JIRA_EMAIL:$JIRA_TOKEN"); path="$JIRA_BASE_URL$path" ;;
    bb)   if [ "$BB_AUTH" = "basic" ]; then ASDLC_CURL_ARGV+=(--user "$BITBUCKET_EMAIL:$BITBUCKET_TOKEN")
          else ASDLC_CURL_ARGV+=(-H "Authorization: Bearer $BITBUCKET_TOKEN"); fi
          path="https://api.bitbucket.org/2.0$path" ;;
    *)    asdlc_die "asdlc_http: unknown service $svc" ;;
  esac
  if [ "$method" = "GET" ]; then ASDLC_CURL_ARGV+=(-G); else ASDLC_CURL_ARGV+=(-X "$method"); fi
  # "--" ends option parsing, so the URL can never be read as a curl option.
  ASDLC_CURL_ARGV+=(${@+"$@"} -- "$path")
}

# asdlc_http <jira|bb> <METHOD> <path> <outfile> [curl args...]
# Writes the response body to <outfile> and prints the HTTP status code
# (000 when the host can't be reached). Paths are relative to the service's
# API root: "/rest/api/2/..." for Jira, "/repositories/..." for Bitbucket.
# curl's exit status is left in ASDLC_CURL_RC for callers that don't run this
# in a $(...) subshell.
asdlc_http() {
  local svc="$1" method="$2" path="$3" out="$4"; shift 4
  ASDLC_CURL_RC=0
  if [ -n "$ASDLC_FIXTURES" ]; then asdlc_fixture_http "$svc" "$method" "$path" "$out" "$@"; return; fi
  asdlc_curl_args "$svc" "$method" "$path" "$out" "$@"
  local code
  code="$(curl "${ASDLC_CURL_ARGV[@]}")" || { ASDLC_CURL_RC=$?; code="000"; }
  printf '%s' "${code:-000}"
}

# Every PR comment the plugin posts starts with this marker; a human-review record has its own
# prefix, which only /asdlc:review-tour may post (bb-pr-comment.sh --record). Fixed, not config:
# the review queue finds records by it.
ASDLC_PR_MARKER='[asdlc] '
ASDLC_HR_PREFIX='[asdlc] Human review:'

# Jira issue keys, and the marker that tags the pipeline's own comments.
# asdlc_is_key has no length cap; asdlc_is_key64 (scripts/key-lib.sh) caps a key at 64 bytes. The two contracts differ.
asdlc_is_key() { local LC_ALL=C re="^${ASDLC_KEY_RE}\$"; [[ ${1:-} =~ $re ]]; }   # pattern: ASDLC_KEY_RE in key-lib.sh
asdlc_need_marker() {
  case "${PIPELINE_COMMENT_MARKER:-}" in
    '') asdlc_die "PIPELINE_COMMENT_MARKER is empty in $ASDLC_CONF_FILE; the pipeline's comments must start with a marker." ;;
    *$'\n'*) asdlc_die "PIPELINE_COMMENT_MARKER in $ASDLC_CONF_FILE must be one line." ;;
  esac
  # Whitespace only would match every comment's leading text, so it is as bad as empty.
  [ -n "$(asdlc_trim "$PIPELINE_COMMENT_MARKER")" ] ||
    asdlc_die "PIPELINE_COMMENT_MARKER is only whitespace in $ASDLC_CONF_FILE; the pipeline's comments must start with a marker."
}

# asdlc_download <path> <dest> <max_bytes>
# Fetch a Jira attachment (only /rest/api/2/attachment/content/<numeric id>, so
# the token goes only to JIRA_BASE_URL) and keep it as <dest> if it is a png,
# jpeg, gif or webp within <max_bytes>. Prints one word: the HTTP status when
# stored or when the call failed, "size" or "type" when the bytes were
# rejected. Returns 0 only when <dest> was written. Redirects are followed
# (attachments live on a media host) but never with --location-trusted, so
# credentials stay with JIRA_BASE_URL.
asdlc_download() {
  local path="$1" dest="$2" max="$3" tmp codef code size hex
  if ! [[ $path =~ ^/rest/api/2/attachment/content/[0-9]+$ ]] || ! [[ $max =~ ^[0-9]+$ ]]; then
    echo "asdlc_download: refused path or limit" >&2; printf 'path'; return 1
  fi
  mkdir -p "$(dirname "$dest")"
  tmp="$(mktemp "$dest.XXXXXX")"; codef="$(mktemp)"
  ASDLC_CURL_ACCEPT='*/*' asdlc_http jira GET "$path" "$tmp" \
    -L --max-redirs 3 --proto =https --proto-redir =https \
    --max-filesize "$max" --max-time 60 >"$codef"
  code="$(<"$codef")"; rm -f "$codef"
  if [ "$ASDLC_CURL_RC" = "63" ]; then rm -f "$tmp"; printf 'size'; return 1; fi  # curl: file too large
  if ! asdlc_http_ok "$code"; then rm -f "$tmp"; printf '%s' "$code"; return 1; fi
  size="$(wc -c < "$tmp" | tr -d ' ')"
  if [ "$size" -gt "$max" ]; then rm -f "$tmp"; printf 'size'; return 1; fi
  hex="$(head -c 12 "$tmp" | od -An -tx1 | tr -d ' \n')"
  case "$hex" in
    89504e470d0a1a0a*|ffd8ff*|474946383761*|474946383961*) ;;
    52494646????????57454250*) ;;
    *) rm -f "$tmp"; printf 'type'; return 1 ;;
  esac
  mv "$tmp" "$dest"
  printf '%s' "$code"
}

# Fixture mode: GET <path> reads $ASDLC_FIXTURES/<svc><path>.json (a nonzero
# startAt query value reads <path>.startAt-<n>.json instead); an optional
# sibling .code file holds a non-200 status. Writes read <path>.<METHOD>.json
# if present, else answer {} with 200. Every request is appended as one JSON
# line to $ASDLC_FIXTURE_LOG when that is set, so tests can assert on calls. Once a write has
# been answered, a GET reads <path>.after.json when that exists (a ticket that changed).
asdlc_fixture_http() {
  local svc="$1" method="$2" path="$3" out="$4"; shift 4
  local start="" data="" a prev="" pg=0
  for a in "$@"; do
    case "$a" in startAt=*) start="${a#startAt=}" ;; esac
    case "$prev" in -d|--data|--data-raw|--data-binary) data="$a" ;; esac
    prev="$a"
  done
  case "$path" in *\?*startAt=*) start="${path##*startAt=}"; start="${start%%&*}" ;; esac
  # Bitbucket pages with ?page=N (the "next" link): <path>.page-<n>.json, same idea as startAt.
  case "$path" in *\?page=*|*\&page=*) start="${path##*page=}"; start="${start%%&*}"; pg=1 ;; esac
  local base="$ASDLC_FIXTURES/$svc${path%%\?*}" file code
  if [ "$method" = "GET" ]; then
    file="$base.json"
    if [ -n "$start" ] && [ "$start" != "0" ] && [ "$pg" = 0 ]; then file="$base.startAt-$start.json"; fi
    if [ "$pg" = 1 ] && [ "$start" != "1" ]; then file="$base.page-$start.json"; fi
    if [ -f "$ASDLC_FIXTURES/.wrote" ] && [ -f "$base.after.json" ]; then file="$base.after.json"; fi
  else
    : > "$ASDLC_FIXTURES/.wrote"
    file="$base.$method.json"
  fi
  if [ -n "${ASDLC_FIXTURE_LOG:-}" ]; then
    local argv="[]"
    [ $# -gt 0 ] && argv="$(printf '%s\n' "$@" | jq -R . | jq -sc .)"
    jq -nc --arg s "$svc" --arg m "$method" --arg p "$path" --arg d "$data" --argjson a "$argv" \
       '{svc:$s, method:$m, path:$p, args:$a,
         body:(if $d == "" then null else ($d | fromjson? // $d) end)}' \
       >> "$ASDLC_FIXTURE_LOG"
  fi
  if [ -f "$file" ]; then
    cp "$file" "$out"
    code="200"; [ -f "${file%.json}.code" ] && code="$(tr -d '[:space:]' < "${file%.json}.code")"
  elif [ "$method" = "GET" ]; then
    jq -n --arg f "$file" '{errorMessages:["no fixture: " + $f]}' > "$out"; code="404"
  else
    printf '{}' > "$out"; code="200"
  fi
  printf '%s' "$code"
}

asdlc_http_ok() { case "$1" in 2??) return 0 ;; esac; return 1; }

# Explain a failed call on stderr: status, the service's own error text, and
# a hint for the common auth/config mistakes.
asdlc_http_fail() {  # <jira|bb> <code> <bodyfile> [context]
  local svc="$1" code="$2" body="$3" ctx="${4:-}" name="Jira"
  [ "$svc" = "bb" ] && name="Bitbucket"
  if [ "$code" = "000" ]; then
    echo "Could not reach $name${ctx:+ ($ctx)} — check the URL in $ASDLC_CONF_FILE and your connection." >&2
    return 0
  fi
  echo "$name returned HTTP $code${ctx:+ for $ctx}." >&2
  jq -r '(.errorMessages[]?), (.errors? // {} | if type=="object" then to_entries[] | "\(.key): \(.value)" else . end),
         (.error?.message? // empty)' "$body" 2>/dev/null | sed 's/^/  /' >&2 || true
  case "$svc:$code" in
    jira:401) echo "  -> Auth failed. Check JIRA_EMAIL, and that JIRA_TOKEN is a Jira API token (not the Bitbucket one)." >&2 ;;
    jira:403) echo "  -> No permission for this call on the project." >&2 ;;
    jira:429) echo "  -> Jira is rate limiting this account. Wait a minute and run it again." >&2 ;;
    jira:404) echo "  -> Not found. Check JIRA_BASE_URL and JIRA_PROJECT_KEY in $ASDLC_CONF_FILE, and the issue key." >&2 ;;
    bb:401)   echo "  -> Auth failed. Check BITBUCKET_TOKEN; for a personal API token set BB_AUTH=basic and BITBUCKET_EMAIL." >&2 ;;
    bb:404)   echo "  -> Not found. Check BB_WORKSPACE and BB_REPO in $ASDLC_CONF_FILE." >&2 ;;
  esac
}

# GET a Jira/Bitbucket resource and print the body; exit with an explanation
# on any non-2xx status.
asdlc_get_json() {  # <jira|bb> <path> [curl args...]
  local svc="$1" path="$2"; shift 2
  local tmp code; tmp="$(mktemp)"
  code="$(asdlc_http "$svc" GET "$path" "$tmp" "$@")"
  if ! asdlc_http_ok "$code"; then asdlc_http_fail "$svc" "$code" "$tmp" "GET $path"; rm -f "$tmp"; exit 1; fi
  cat "$tmp"; rm -f "$tmp"
}

# POST/PUT a JSON body and print the response; exit on non-2xx.
asdlc_send_json() {  # <jira|bb> <METHOD> <path> <json>
  local svc="$1" method="$2" path="$3" json="$4"
  local tmp code; tmp="$(mktemp)"
  code="$(asdlc_http "$svc" "$method" "$path" "$tmp" -H "Content-Type: application/json" -d "$json")"
  if ! asdlc_http_ok "$code"; then asdlc_http_fail "$svc" "$code" "$tmp" "$method $path"; rm -f "$tmp"; exit 1; fi
  cat "$tmp"; rm -f "$tmp"
}

# "A, B ,C" -> one trimmed, non-empty item per line.
asdlc_split_csv() { printf '%s' "$1" | tr ',' '\n' | while IFS= read -r i || [ -n "$i" ]; do i="$(asdlc_trim "$i")"; [ -n "$i" ] && printf '%s\n' "$i"; done; return 0; }

# The merged topic list on one line: the built-in words, then SENSITIVE_TOPICS in config order, lower-cased,
# de-duplicated. A word must be 2 to 40 letters; each bad project word gets one stderr line and is left out
# (status 2, the good words still printed). More than 100 words: the first 100 printed, status 2.
# "asdlc_topics project" prints only the project's words (the list without the built-in ones); the
# warnings and the status are the same.
asdlc_topics() {
  local LC_ALL=C out="" seen="," w lw rc=0 n=0 shown raw lowered nl=$'\n' only=""
  [ "${1:-}" != "project" ] || only=1
  # One list for the built-in words and the project's, split on commas; one tr lowers all of it
  # (it keeps the line structure, so the words and their lower-case forms pair up line by line).
  raw="${ASDLC_TOPICS_BUILTIN}${nl}${SENSITIVE_TOPICS:-}"; raw="${raw//,/$nl}"
  lowered="$(printf '%s' "$raw" | tr 'A-Z' 'a-z')"
  while IFS= read -r w <&3 && IFS= read -r lw <&4; do
    w="${w#"${w%%[![:space:]]*}"}"; w="${w%"${w##*[![:space:]]}"}"
    lw="${lw#"${lw%%[![:space:]]*}"}"; lw="${lw%"${lw##*[![:space:]]}"}"
    [ -n "$w" ] || continue
    if ! [[ $lw =~ ^[a-z]{2,40}$ ]]; then
      shown="$(printf '%s' "$w" | LC_ALL=C tr -cd '[:print:]' | cut -c1-40)"
      echo "SENSITIVE_TOPICS: '$shown' is not a single word of letters" >&2; rc=2; continue
    fi
    case "$seen" in *",$lw,"*) continue ;; esac
    if [ "$n" -ge 100 ]; then echo "SENSITIVE_TOPICS: more than 100 words, the rest are ignored" >&2; rc=2; break; fi
    seen="$seen$lw,"; n=$((n + 1))
    if [ -n "$only" ]; then case ",$ASDLC_TOPICS_BUILTIN," in *",$lw,"*) continue ;; esac; fi
    out="$out${out:+,}$lw"
  done 3<<<"$raw" 4<<<"$lowered"
  printf '%s\n' "$out"
  return "$rc"
}

# --- MCP requests: the library (open a request, read it, pick the capture) ----------------------
# Can the REST API be used? A Jira login is set (fixture mode counts, for the tests).
asdlc_rest_ready() { [ -n "${ASDLC_FIXTURES:-}" ] || { [ -n "${JIRA_EMAIL:-}" ] && [ -n "${JIRA_TOKEN:-}" ]; }; }
. "$ASDLC_JIRA_SCRIPTS/mcp-lib.sh"
. "$ASDLC_JIRA_SCRIPTS/review-lib.sh"   # need_key/need_dir, pr id, hunk grammar (shared by the review scripts)

# ---- Bitbucket over MCP (the seam) -------------------------------------------------------
# BB_TRANSPORT=rest (default) is the token path. BB_TRANSPORT=mcp needs a profile for the team's
# Bitbucket MCP server: jira/mcp/bitbucket-<profile>.json maps open_pr and pr_comment to a tool
# name, an argument template ("{title}"-style placeholders) and the response paths of the id and
# URL. The server name (ASDLC_BB_MCP_SERVER) and the profile name (ASDLC_BB_MCP_PROFILE, default:
# the server name) are per install, so they come from the user's environment, never from the
# repo's config. The only profile shipped is "test" (synthetic tool names); it is refused unless
# ASDLC_ALLOW_TEST_BB_PROFILE=1, because it names no real server.
# The call is opened with a request in a slot of its own, plans/.mcp/bb/<slot>@<session>/request.json:
# <slot> is pr-<id> for a comment on PR <id>, open-<branch slug> for opening a PR from that branch (it
# has no id yet), and <session> is the Claude Code session that opened it. So calls for different PRs
# never share a request, and neither do two sessions commenting on one PR (a jira-run review and a
# human's review tour): each one's --from-mcp reads its own. The capture hook stores only the PR id
# and URL of the answer, and the --from-mcp scripts print them: "<id> <url>".

# Check BB_TRANSPORT and, for mcp, the server and profile. Sets BBM_SERVER and BBM_PROFILE_FILE.
# Prints the reason and returns 1 when mcp cannot be used.
asdlc_bb_mcp_check() {
  local pf
  case "${BB_TRANSPORT:-rest}" in rest) ;; mcp) ;; *) echo "BB_TRANSPORT must be rest or mcp (is '${BB_TRANSPORT:-}')" >&2; return 1 ;; esac
  [ "${BB_TRANSPORT:-rest}" = mcp ] || return 0
  BBM_SERVER="${ASDLC_BB_MCP_SERVER:-}"
  if [ -z "$BBM_SERVER" ]; then
    echo "BB_TRANSPORT=mcp needs ASDLC_BB_MCP_SERVER (the name of your Bitbucket MCP server) in your shell environment; it is never a config key" >&2; return 1
  fi
  [[ $BBM_SERVER =~ ^[A-Za-z0-9_-]+$ ]] || { echo "ASDLC_BB_MCP_SERVER must be letters, digits, _ and - only" >&2; return 1; }
  BBM_PROFILE="${ASDLC_BB_MCP_PROFILE:-$BBM_SERVER}"
  [[ $BBM_PROFILE =~ ^[A-Za-z0-9_-]+$ ]] || { echo "ASDLC_BB_MCP_PROFILE must be letters, digits, _ and - only" >&2; return 1; }
  pf="$ASDLC_JIRA_HOME/mcp/bitbucket-$BBM_PROFILE.json"
  if [ ! -f "$pf" ]; then
    echo "BB_TRANSPORT=mcp: no Bitbucket MCP profile '$BBM_PROFILE' (expected jira/mcp/bitbucket-$BBM_PROFILE.json in the plugin). No profile for a real Bitbucket MCP server ships yet; use BB_TRANSPORT=rest (the token path)." >&2; return 1
  fi
  if [ "$(jq -r '.test // false' "$pf" 2>/dev/null)" = true ] && [ "${ASDLC_ALLOW_TEST_BB_PROFILE:-0}" != 1 ]; then
    echo "BB_TRANSPORT=mcp: the '$BBM_PROFILE' profile is for tests only (synthetic tool names), not a real Bitbucket MCP server; use BB_TRANSPORT=rest (the token path)." >&2; return 1
  fi
  jq -e '(.profile | type) == "string" and ([.open_pr, .pr_comment] | all(
          type == "object" and (.tool | type == "string" and test("^[A-Za-z][A-Za-z0-9_-]*$"))
          and (.args | type) == "object"
          and (.response.id | type == "string" and test("^[A-Za-z0-9_.]+$"))
          and (.response.url | type == "string" and test("^[A-Za-z0-9_.]+$"))))' "$pf" >/dev/null 2>&1 ||
    { echo "BB_TRANSPORT=mcp: the profile jira/mcp/bitbucket-$BBM_PROFILE.json is not valid (each of open_pr and pr_comment needs tool, args, response.id and response.url)" >&2; return 1; }
  BBM_PROFILE_FILE="$pf"
}

# The slot names. pr-<id> takes a PR id (asdlc_pr_id_ok, review-lib.sh: no leading zero, at most 18
# digits; anything else exits 2). open-<slug> takes the source branch: its
# [A-Za-z0-9._-] form, with leading and trailing - and . dropped and a checksum of the branch added
# when anything was changed, so two branches never share a slot. An empty slug is refused (exit 2).
asdlc_bb_slot_pr() {  # <pr-id>
  asdlc_pr_id_ok "$1" || { echo "pr-id must be a number (digits, no leading zero, at most 18)" >&2; exit 2; }
  printf 'pr-%s' "$1"
}
asdlc_bb_slot_open() {  # <source-branch>
  local b="$1" s
  s="$(printf '%s' "$b" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-' | LC_ALL=C sed -E 's/^[-.]+//; s/[-.]+$//' | cut -c1-64)"
  [ -n "$s" ] || { echo "the source branch gives an empty slot name; name a branch with letters or digits" >&2; exit 2; }
  [ "$s" = "$b" ] || s="$s-$(printf '%s' "$b" | cksum | cut -d' ' -f1)"
  printf 'open-%s' "$s"
}
# A slot name as the two functions above print it; anything else is refused (a pr-0 or pr-007 slot too).
asdlc_bb_slot_ok() {  # <slot>
  case "$1" in
    pr-*) asdlc_pr_id_ok "${1#pr-}" && return 0 ;;
    *) [[ $1 =~ ^open-[A-Za-z0-9._-]{1,80}$ ]] && return 0 ;;
  esac
  echo "not a Bitbucket request slot: $1" >&2; return 1
}
# The directory of <slot> for this session: BB_SLOT_DIR=plans/.mcp/bb/<slot>@<session>. No session,
# no slot (exit 2): a slot shared by two sessions would let one replace the other's request. A slot
# without the @<session> suffix (1.13.0, 1.14.x) is no longer read; run-state.sh lock sweeps it.
asdlc_bb_slot_dir() {  # <slot>
  mcp_session || { echo "$MCP_WHY" >&2; exit 2; }
  BB_SLOT_DIR="plans/.mcp/bb/$1@$MCP_SID"
}

# Open a request for <op> (open_pr|pr_comment) in plans/.mcp/bb/<slot>@<session> with the placeholder
# values in <vars-json>, and print the one call to make: {"tool":"mcp__<server>__<tool>","args":{...}}.
# Only that slot's earlier request and captures are dropped. Dies on a bad setup.
asdlc_bb_mcp_open() {  # <slot> <op> <vars-json>
  local slot="$1" op="$2" vars="$3" dir args extra
  asdlc_bb_slot_ok "$slot" || exit 2
  asdlc_bb_mcp_check || exit 2
  [ "$BB_TRANSPORT" = mcp ] || { echo "BB_TRANSPORT is rest: the --mcp-args and --from-mcp options need BB_TRANSPORT=mcp" >&2; exit 2; }
  asdlc_bb_slot_dir "$slot"; dir="$BB_SLOT_DIR"
  [ -n "$BB_WORKSPACE" ] || asdlc_die "BB_WORKSPACE is not set in $ASDLC_CONF_FILE"
  [ -n "$BB_REPO" ]      || asdlc_die "BB_REPO is not set in $ASDLC_CONF_FILE"
  asdlc_check_bb_target
  args="$(jq -c --argjson v "$vars" --arg op "$op" '
      def fill: if type == "string" and test("^\\{[a-z_]+\\}$") then ($v[.[1:-1]] // error("unknown placeholder " + .)) else . end;
      .[$op].args | walk(fill)' "$BBM_PROFILE_FILE")" || asdlc_die "the profile's $op arguments could not be filled in"
  extra="$(jq -nc --arg op "$op" --argjson args "$args" --slurpfile p "$BBM_PROFILE_FILE" \
        '{op: $op, tool: $p[0][$op].tool, args: $args, id_path: $p[0][$op].response.id, url_path: $p[0][$op].response.url}')" ||
    asdlc_die "could not write the Bitbucket request"
  mcp_request_open "$dir" bb "$BBM_SERVER" "$extra" || asdlc_die "$MCP_WHY"
  jq -c '{tool: ("mcp__" + .server + "__" + .tool), args: .args}' "$dir/request.json"
}

# Read the capture of this session's open <op> request in plans/.mcp/bb/<slot>@<session> and print
# "<id> <url>" (the REST contract); that slot's request and captures are used up. Returns 1 with the
# reason on stderr when there is nothing valid; exits 2 with no session.
asdlc_bb_mcp_take() {  # <slot> <op>
  local slot="$1" op="$2" dir best out
  asdlc_bb_slot_ok "$slot" || return 1
  asdlc_bb_mcp_check || return 1
  [ "$BB_TRANSPORT" = mcp ] || { echo "BB_TRANSPORT is rest: the --mcp-args and --from-mcp options need BB_TRANSPORT=mcp" >&2; return 1; }
  asdlc_bb_slot_dir "$slot"; dir="$BB_SLOT_DIR"
  mcp_request_load "$dir/request.json" "Bitbucket MCP request" bb "with --mcp-args" || { echo "$MCP_WHY" >&2; return 1; }
  [ "$MCP_SERVER" = "$BBM_SERVER" ] || { echo "the Bitbucket MCP request is for another server; open a new one with --mcp-args" >&2; return 1; }
  [ "$MCP_OP" = "$op" ] || { echo "the open Bitbucket MCP request is for $MCP_OP, not $op; open a new one" >&2; return 1; }
  best="$(mcp_pick_capture "$dir" "$MCP_NONCE" "$MCP_CREATED" "mcp__${MCP_SERVER}__${MCP_TOOL}" bb "" "$MCP_FILTER_BB")"
  [ -n "$best" ] || { echo "no valid capture under the open Bitbucket MCP request (make the call --mcp-args printed, with exactly those args)" >&2; return 1; }
  out="$(jq -r '"\(.response.id) \(.response.url // "")"' "$best" 2>/dev/null)" || { echo "could not read the capture" >&2; return 1; }
  if [ "$op" = open_pr ] && [ "${out#* }" = "" ]; then echo "the capture holds no PR URL (check response.url in the profile)" >&2; return 1; fi
  # The empty kind directories go too; another session's mkdir -p racing this rmdir is retried by
  # mcp_request_open, so its request is never lost.
  rm -f "$dir"/request.json "$dir"/cap-*.json; rmdir "$dir" plans/.mcp/bb plans/.mcp 2>/dev/null || true
  printf '%s\n' "$out"
}

# The one gate for test-only values (a "seam"): asdlc_test_seam <NAME> [int|date|flag] prints the
# value of the environment variable NAME only when ASDLC_TEST_FIXTURE_CHECK=1 and the value passes
# the type check; otherwise it prints nothing. The status is 0 either way, so
# x="$(asdlc_test_seam NAME int)" is safe under set -e. int: 1-6 digits, no leading zero, above 0;
# date: YYYY-MM-DD (shape only); flag: exactly 1 (the default type). NAME must look like an
# environment variable name (^[A-Z_][A-Z0-9_]*$), checked before the indirect read.
# Seams that use it: ASDLC_TEST_MERGE_WINDOW (int) and ASDLC_TRAP_TODAY (date) in known-traps.sh;
# ASDLC_TRAP_WRITE_TEST_SWAP and ASDLC_TRAP_WRITE_TEST_RACE (flag) in trap-write.sh.
# Not seams, left as they are: asdlc_refuse_test_modes (it refuses), the gates that switch a mode
# (jira-context.sh's stale check on fixtures, session-lib.sh's asdlc_pid_trusted), and test-env.sh's
# ASDLC_PORT_PROBE (a path that warns), and known-traps.sh's today(), which also reads the raw value,
# only to refuse a malformed one.
asdlc_test_seam() {  # <NAME> [int|date|flag]
  local v
  [ "${ASDLC_TEST_FIXTURE_CHECK:-}" = 1 ] || return 0
  ( LC_ALL=C; [[ ${1:-} =~ ^[A-Z_][A-Z0-9_]*$ ]] ) || return 0
  v="${!1:-}"
  case "${2:-flag}" in
    int)  ( LC_ALL=C; [[ $v =~ ^[1-9][0-9]{0,5}$ ]] ) || return 0 ;;
    date) ( LC_ALL=C; [[ $v =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] ) || return 0 ;;
    flag) [ "$v" = 1 ] || return 0 ;;
    *)    return 0 ;;
  esac
  printf '%s\n' "$v"
}
