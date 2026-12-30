#!/usr/bin/env bash
# Set up the Jira leg in a project repo. Used by /asdlc:jira-setup.
# Usage:
#   jira-setup.sh init [--force]   # write .asdlc/jira.conf from the template; values
#                                  # pre-filled from the env vars older setups used
#   jira-setup.sh check            # config complete, tokens set, one Jira + one
#                                  # Bitbucket call, workflow statuses exist (Jira calls are
#                                  # skipped under JIRA_TRANSPORT=mcp, or auto with no token);
#                                  # plan worktrees: the .worktrees/ exclude, WORKTREE_LINKS
#                                  # (a bad one fails) and what it could link, untracked CLAUDE.md
#                                  # or ACCESS_RULES_PATH (warnings); the two docs paths (a path refused by
#                                  # the path rule fails; entry counts and format warnings; each
#                                  # known trap's "Test: <path>::<name>" is looked up, warnings only)
#   jira-setup.sh docs             # create the access-rules and known-traps files if missing (a path
#                                  # the path rule refuses, learn-lib.sh, fails and nothing is written)
#   jira-setup.sh templates        # copy the shipped ticket templates to .asdlc/ticket-templates/ when
#                                  # absent (never overwrites); the team pastes its exact text over them.
#                                  # check validates any override there (a missing canonical heading or
#                                  # a symbolic link fails)
# Exit codes: 0 done (init leaves an existing config unless --force; check: every check passed,
# warnings alone exit 0); 1 no subcommand given, at least one check printed a FAIL line, or (check,
# docs) no config; (docs) a path refused by the path rule, or a path in the way that is not a plain file; 2 in a linked git worktree (every subcommand: setup belongs in the main
# checkout), or an unknown subcommand; templates also exits 1 on a symbolic link in the way.
set -euo pipefail
# Snapshot legacy env vars whose names are also config keys: loading the
# config's defaults below overwrites them.
LEGACY_BOARD_ID="${JIRA_BOARD_ID:-}"
LEGACY_COUNCIL_FILES="${REVIEW_COUNCIL_FILES:-}"
LEGACY_COUNCIL_LINES="${REVIEW_COUNCIL_LINES:-}"
LEGACY_COUNCIL_PATHS="${REVIEW_COUNCIL_PATHS:-}"
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/ticket-lib.sh"   # ticket_template_validate: the override ticket templates
. "$ASDLC_SHARED_SCRIPTS/learn-lib.sh"   # learn_paths_ok: the one path rule for the access-rules and known-traps files
. "$ASDLC_SHARED_SCRIPTS/msw-lib.sh"     # msw_defined: the one definition-line rule (sourcing only sets MSW_MAX_ITEMS)
ASDLC_CONF_OPTIONAL=1 asdlc_init "$@"; set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
asdlc_refuse_worktree "jira-setup.sh"
TEMPLATES="$ASDLC_JIRA_HOME/templates"
cmd="${1:?usage: jira-setup.sh <init|check|docs|templates>}"
TOP="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

fails=0
ok()   { echo "ok    $*"; }
warn() { echo "warn  $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }

# Jira project keys are upper-case letters, digits and underscores (PROJ, AB2).
is_project_key() { printf '%s' "$1" | grep -E '^[A-Z][A-Z0-9_]+$' >/dev/null; }

# Older in-repo setups kept project values in these env vars. JIRA_PROJECT
# held either the key or the display name (JQL accepts both, the REST
# endpoints don't), so it fills whichever one it looks like.
legacy_value() {  # <conf key> -> value from the matching legacy env var, if any
  case "$1" in
    JIRA_BASE_URL)        v="${JIRA_URL:-}"; printf '%s' "${v%/}" ;;
    JIRA_PROJECT_KEY)     is_project_key "${JIRA_PROJECT:-}" && printf '%s' "$JIRA_PROJECT" ;;
    JIRA_PROJECT_NAME)    [ -n "${JIRA_PROJECT:-}" ] && ! is_project_key "$JIRA_PROJECT" && printf '%s' "$JIRA_PROJECT" ;;
    JIRA_BOARD_ID)        printf '%s' "$LEGACY_BOARD_ID" ;;
    STATUS_DEFAULT)       printf '%s' "${JIRA_TODO_STATUS:-}" ;;
    STATUS_TODO)          [ -n "${JIRA_TODO_STATUS:-}" ] && { csv="$(asdlc_split_csv "$JIRA_TODO_STATUS")"; printf '%s' "${csv%%$'\n'*}"; } ;;
    STATUS_TESTING)       printf '%s' "${JIRA_TESTING_STATUS:-}" ;;
    NOTIFY_ACCOUNT_IDS)   printf '%s' "${JIRA_NOTIFY_ACCOUNTIDS:-}" ;;
    BB_WORKSPACE)         printf '%s' "${BITBUCKET_WORKSPACE:-}" ;;
    BB_REPO)              printf '%s' "${BITBUCKET_REPO:-}" ;;
    TARGET_BRANCH)        printf '%s' "${BITBUCKET_DEST_BRANCH:-}" ;;
    REVIEW_COUNCIL_FILES) printf '%s' "$LEGACY_COUNCIL_FILES" ;;
    REVIEW_COUNCIL_LINES) printf '%s' "$LEGACY_COUNCIL_LINES" ;;
    REVIEW_COUNCIL_PATHS) printf '%s' "$LEGACY_COUNCIL_PATHS" ;;
  esac
  return 0
}

do_init() {
  local force=0; [ "${1:-}" = "--force" ] && force=1
  if [ -f "$ASDLC_CONF_FILE" ] && [ "$force" -eq 0 ]; then
    echo "exists: $ASDLC_CONF_FILE (left unchanged; --force to rewrite from the template)"
    return 0
  fi
  mkdir -p "$(dirname "$ASDLC_CONF_FILE")"
  local out filled="" k v
  out="$(mktemp)"; cp "$TEMPLATES/jira.conf" "$out"
  for k in $ASDLC_CONF_KEYS; do
    v="$(legacy_value "$k")"
    [ -n "$v" ] || continue
    K="$k" V="$v" awk 'BEGIN{k=ENVIRON["K"]; v=ENVIRON["V"]}
      index($0, k "=") == 1 { print k "=" v; next } { print }' "$out" > "$out.n" && mv "$out.n" "$out"
    filled="$filled $k"
  done
  mv "$out" "$ASDLC_CONF_FILE"
  echo "wrote: $ASDLC_CONF_FILE"
  [ -n "$filled" ] && echo "pre-filled from env:$filled"
  asdlc_load_conf
  local missing=""
  for k in JIRA_BASE_URL JIRA_PROJECT_KEY BB_WORKSPACE BB_REPO TARGET_BRANCH; do
    [ -n "${!k}" ] || missing="$missing $k"
  done
  [ -n "$missing" ] && echo "still empty (fill these in):$missing"
  return 0
}

# The two docs paths against the one path rule: a FAIL line for each refused key (the value shown
# printable and cut), or for two keys naming one file. Returns 1 when any was refused.
docs_paths_check() {
  local rc=0 shown
  learn_paths_ok "$ACCESS_RULES_PATH" "$KNOWN_TRAPS_PATH" "$TOP" || rc=$?
  [ "$rc" -ne 0 ] || return 0
  if [ "$rc" -eq 3 ]; then fail "ACCESS_RULES_PATH and KNOWN_TRAPS_PATH name the same file"; return 1; fi
  # rc 1: the access path is refused, and the traps path may be too; rc 2: only the traps path
  if [ "$rc" -eq 1 ]; then
    shown="$(printf '%s' "$ACCESS_RULES_PATH" | LC_ALL=C tr -cd '[:print:]' | cut -c1-60)"
    fail "ACCESS_RULES_PATH '$shown' is refused: it must be a relative path of letters, digits, . _ - and /, ending in .md, not under .worktrees, plans, prds, .asdlc or .github, with no .git or .claude part and no CLAUDE.md or AGENTS.md name, and with no symbolic link in it"
    learn_path_ok "$KNOWN_TRAPS_PATH" "$TOP" || rc=2
  fi
  if [ "$rc" -eq 2 ]; then
    shown="$(printf '%s' "$KNOWN_TRAPS_PATH" | LC_ALL=C tr -cd '[:print:]' | cut -c1-60)"
    fail "KNOWN_TRAPS_PATH '$shown' is refused: it must be a relative path of letters, digits, . _ - and /, ending in .md, not under .worktrees, plans, prds, .asdlc or .github, with no .git or .claude part and no CLAUDE.md or AGENTS.md name, and with no symbolic link in it"
  fi
  return 1
}

do_docs() {
  local pair src dst tmp
  docs_paths_check || return 1
  for pair in "access-rules.md:$ACCESS_RULES_PATH" "known-traps.md:$KNOWN_TRAPS_PATH"; do
    src="$TEMPLATES/docs/${pair%%:*}"; dst="$TOP/${pair#*:}"
    if [ -f "$dst" ]; then echo "exists: ${pair#*:}"; continue; fi
    if [ -e "$dst" ]; then fail "${pair#*:} exists and is not a plain file"; return 1; fi
    mkdir -p "$(dirname "$dst")"
    tmp="$(mktemp "$dst.XXXXXX" 2>/dev/null)" || { fail "cannot create ${pair#*:}"; return 1; }
    cp "$src" "$tmp" && chmod 644 "$tmp" && mv "$tmp" "$dst" || { rm -f "$tmp"; fail "cannot create ${pair#*:}"; return 1; }
    echo "created: ${pair#*:}"
  done
}

# Known-trap tests: each "Test: <path>::<name>" (learn_trap_tests) must name a file of this repo that has a
# definition line for the name (msw_defined, the rule must-still-work uses). Warnings only, never a FAIL.
# The value is split at the first "::"; the name is what follows the last one (pytest Class::test_m gives
# test_m). A trailing " (lands with <KEY>'s fix)" marks a test that may not have landed yet, which the
# file and definition warnings say. Limits of the definition rule: a call name( with no keyword does not
# count, Ruby test "x" do does; a name built at run time, a parametrised id (test_x[a]) or a test made by
# a decorator from another name is reported as missing. At most 50 Test lines are checked.
trap_test_name_ok() { local LC_ALL=C re='^[^[:cntrl:]`]{3,200}$'; [[ ${1-} =~ $re ]]; }
check_trap_tests() {  # <traps path, relative to TOP>
  local f="$1" id val ref key pend p n cnt=0 more=0
  while IFS=$'\t' read -r id val; do
    [ -n "$id" ] || continue
    cnt=$((cnt + 1))
    if [ "$cnt" -gt 50 ]; then more=$((more + 1)); continue; fi
    ref="$val"; pend=""
    case "$ref" in
      *" (lands with "*"'s fix)")
        key="${ref##* (lands with }"; key="${key%"'s fix)"}"
        if asdlc_is_key64 "$key"; then   # ASDLC_KEY_RE under LC_ALL=C
          ref="${ref% (lands with *}"; pend=": it lands with $key's fix and may not have landed yet"
        fi ;;
    esac
    p="${ref%%::*}"; n="${ref##*::}"
    case "$ref" in *::*) ;; *) n="" ;; esac
    if [ -z "$p" ] || ! trap_test_name_ok "$n"; then
      warn "$f: $id Test is not \"<path>::<test name>\", so it cannot be checked"; continue
    fi
    # learn_trap_tests prints printable ASCII only, so a cut at 80 characters is a cut at 80 bytes
    if ! learn_guard_path_ok "$p" "$TOP"; then warn "$f: $id Test path ${p:0:80} is refused by the path rule"
    elif [ ! -f "$TOP/$p" ]; then warn "$f: $id Test file ${p:0:80} not found$pend"
    elif ! msw_defined "$TOP/$p" "$n" 2>/dev/null; then warn "$f: $id Test \"${n:0:80}\" has no definition line in ${p:0:80}$pend"; fi
  done < <(learn_trap_tests "$TOP/$f")
  [ "$more" -eq 0 ] || warn "$f: ($more more Test lines not checked)"
  return 0
}

# The shipped ticket templates, copied to .asdlc/ticket-templates/ so the team can paste its exact text over
# them (a file there replaces the shipped one whole; the required headings stay fixed in code). Never overwrites.
do_templates() {
  local t src dst dir="$TOP/.asdlc/ticket-templates"
  if [ -L "$TOP/.asdlc" ] || [ -L "$dir" ]; then echo "refusing: .asdlc or .asdlc/ticket-templates is a symbolic link" >&2; return 1; fi
  for t in bug feature; do
    src="$ASDLC_TICKET_TEMPLATES/$t.md"; dst="$dir/$t.md"
    if [ -e "$dst" ] || [ -L "$dst" ]; then echo "exists: .asdlc/ticket-templates/$t.md (left unchanged)"; continue; fi
    mkdir -p "$dir"; cp "$src" "$dst"; echo "created: .asdlc/ticket-templates/$t.md"
  done
  echo "Paste your team's exact template text over these files, keep the headings the check needs, and commit them."
}

# An override ticket template must be a regular file that keeps every canonical heading: the ticket check
# and jira-context.sh refuse to run on a bad one.
do_check_templates() {
  local t f err found=0 dir="$TOP/.asdlc/ticket-templates"
  if [ -L "$TOP/.asdlc" ] || [ -L "$dir" ]; then fail "ticket templates: .asdlc or .asdlc/ticket-templates is a symbolic link"; return 0; fi
  for t in bug feature; do
    f="$dir/$t.md"
    if [ -L "$f" ]; then fail "ticket template override $t.md is a symbolic link"; continue; fi
    [ -f "$f" ] || continue
    found=1
    if err="$(ticket_template_validate "$f" "$t")"; then ok "ticket template override: .asdlc/ticket-templates/$t.md keeps every required heading"
    else fail "ticket template override: $err"; fi
  done
  [ "$found" -eq 1 ] || ok "ticket templates: the shipped generic ones are used (jira-setup.sh templates copies them here for your team's text)"
  return 0
}

# Plan worktrees (parallel builds): each build works in .worktrees/<id> of this checkout, a fresh
# checkout of TARGET_BRANCH that has none of this checkout's untracked files unless WORKTREE_LINKS
# links them. Local checks only: the .worktrees/ exclude, WORKTREE_LINKS (run-state.sh start-branch
# refuses a bad one, so a bad one fails here), the usual candidates for it, and the context files
# (root CLAUDE.md, ACCESS_RULES_PATH) a worktree would not get because git does not track them.
do_check_worktrees() {
  local why links rc s sug="" f untracked=""
  rc=0; git -C "$TOP" check-ignore -q .worktrees/x 2>/dev/null || rc=$?
  if [ "$rc" -eq 0 ]; then ok "plan worktrees: each build works in .worktrees/<id>, which git ignores"
  elif [ "$rc" -eq 1 ]; then ok "plan worktrees: each build works in .worktrees/<id>; run-state.sh start-branch adds /.worktrees/ to .git/info/exclude on first use"; fi
  if ! why="$(asdlc_worktree_links_check "$TOP" 2>&1 >/dev/null)"; then fail "$why"; return 0; fi
  links="$(asdlc_worktree_links_check "$TOP" 2>/dev/null)"
  if [ -n "$links" ]; then
    ok "WORKTREE_LINKS: $(printf '%s\n' "$links" | tr '\n' ' ' | sed 's/ $//') linked into each plan worktree (links share them across branches: an install in one build is seen by every build)"
  fi
  for s in .venv .env node_modules; do
    { [ -e "$TOP/$s" ] || [ -L "$TOP/$s" ]; } || continue
    printf '%s\n' "$links" | grep -xF -- "$s" >/dev/null && continue
    [ -z "$(git -C "$TOP" ls-files -- ":(literal)$s" 2>/dev/null)" ] || continue
    sug="$sug${sug:+,}$s"
  done
  if [ -n "$sug" ]; then
    warn "plan worktrees get none of this checkout's untracked files: to give each build $(printf '%s' "$sug" | sed 's/,/, /g'), set WORKTREE_LINKS=$(
      if [ -n "$links" ]; then printf '%s,' "$(printf '%s\n' "$links" | paste -sd, -)"; fi)$sug (links share them across branches: an install in one build is seen by every build)"
  fi
  for f in CLAUDE.md "$ACCESS_RULES_PATH"; do
    [ "$f" = CLAUDE.md ] || learn_path_ok "$f" "$TOP" || continue
    [ -f "$TOP/$f" ] || continue
    printf '%s\n' "$links" | grep -xF -- "$f" >/dev/null && continue
    git -C "$TOP" ls-files --error-unmatch -- ":(literal)$f" >/dev/null 2>&1 || untracked="$untracked $f"
  done
  if [ -n "$untracked" ]; then
    warn "not tracked by git:$untracked — a plan worktree won't have it, so agents building there won't see it; commit it, or add it to WORKTREE_LINKS"
  fi
  return 0
}

do_check() {
  [ -f "$ASDLC_CONF_FILE" ] || { fail "no config at $ASDLC_CONF_FILE — run: jira-setup.sh init"; return; }
  ok "config: $ASDLC_CONF_FILE"
  local k
  for k in JIRA_BASE_URL JIRA_PROJECT_KEY BB_WORKSPACE BB_REPO TARGET_BRANCH; do
    [ -n "${!k}" ] || fail "$k is empty in the config"
  done
  case "$TICKET_CHECK_MODE" in strict|warn) ;; *) fail "TICKET_CHECK_MODE must be strict or warn (is '$TICKET_CHECK_MODE')" ;; esac
  [ "$TICKET_CHECK_MODE" != strict ] || ok "TICKET_CHECK_MODE=strict: an incomplete ticket gets questions and moves to STATUS_NEEDS_INFO (\"$STATUS_NEEDS_INFO\"); that status must exist in the workflow"
  case "$BB_AUTH" in bearer|basic) ;; *) fail "BB_AUTH must be bearer or basic (is '$BB_AUTH')" ;; esac
  # Ticket-context settings: jira-context.sh refuses to run on a bad value, so say so here.
  for k in MAX_IMAGES MAX_IMAGE_MB; do
    [[ "${!k}" =~ ^[0-9]+$ ]] || fail "$k must be a whole number (is '${!k}')"
  done
  if [[ "$REVIEW_QUEUE_MAX" =~ ^[0-9]{1,9}$ ]]; then
    if [ "$REVIEW_QUEUE_MAX" -eq 0 ]; then ok "REVIEW_QUEUE_MAX=0: no review-queue cap"
    else ok "REVIEW_QUEUE_MAX=$REVIEW_QUEUE_MAX: jira-run starts nothing while $REVIEW_QUEUE_MAX of its PRs wait for a human review"; fi
  else fail "REVIEW_QUEUE_MAX must be a whole number, 0 = no cap (is '$REVIEW_QUEUE_MAX')"; fi
  case "$JIRA_TRANSPORT" in auto) ;; mcp) ;; rest) ;; *) fail "JIRA_TRANSPORT must be auto, mcp or rest (is '$JIRA_TRANSPORT')" ;; esac
  case "$BB_TRANSPORT" in rest) ;; mcp) ;; *) fail "BB_TRANSPORT must be rest or mcp (is '$BB_TRANSPORT')" ;; esac
  [ -n "$(asdlc_trim "$PIPELINE_COMMENT_MARKER")" ] || fail "PIPELINE_COMMENT_MARKER must not be empty: the pipeline's Jira comments start with it"
  case "$PIPELINE_COMMENT_MARKER" in *$'\n'*) fail "PIPELINE_COMMENT_MARKER must be one line" ;; esac
  # Test settings for a build's .asdlc/test.env: scripts/test-env.sh write refuses a bad value.
  local why
  if ! why="$(asdlc_test_env_check "$TEST_ENV" 2>&1)"; then fail "$why"
  elif [ -n "$TEST_ENV" ]; then ok "TEST_ENV: $(asdlc_test_env_lines "$TEST_ENV" '{key}' '{suffix}' '{port}' | sed 's/=.*//' | tr '\n' ' ' | sed 's/ $//') are written to each build's .asdlc/test.env"; fi
  # Whether the project's test settings read that file (the same read-only grep as test-env.sh's warning).
  local refs
  if refs="$(asdlc_test_env_refs "$TOP")"; then
    ok "test settings read the build's test env: $(printf '%s\n' "$refs" | awk 'NR <= 3' | tr '\n' ' ' | sed 's/ $//')"
  else
    warn "no test settings read .asdlc/test.env, ASDLC_TEST_DB_SUFFIX or ASDLC_TEST_PORT: each build uses the project's usual test database and port (recipes: the Jira guide, Per-run test settings)"
  fi
  # Sensitive topics: the built-ins plus SENSITIVE_TOPICS (asdlc_topics is the only reader of both).
  local topics
  if why="$(asdlc_topics 2>&1 >/dev/null)"; then topics="$(asdlc_topics 2>/dev/null)"; ok "topics: $topics"
  else fail "$(printf '%s' "${why%%$'\n'*}" | tr -cd '[:print:]' | cut -c1-200): every review is council until it is fixed"; fi
  do_check_templates
  do_check_worktrees
  # Where the tokens would go: refuse before any call. The checks exit on a bad
  # value, so run them in a subshell and report the reason as a FAIL line.
  if [ -n "$JIRA_BASE_URL" ] && ! why="$(asdlc_jira_url_ok "$JIRA_BASE_URL" 2>&1)"; then fail "$why"; fi
  if [ -n "$BB_WORKSPACE" ] && [ -n "$BB_REPO" ] && ! why="$(asdlc_check_bb_target 2>&1)"; then fail "$why"; fi
  [ "$fails" -eq 0 ] || return 0

  # Which transports are in play. The Jira REST calls need a login; under mcp, or under auto with
  # no login, they are skipped and what is lost is listed (the user's MCP connector does the reads).
  local jira_rest=1 bb_rest=1 have_login=0
  if { [ -n "${JIRA_EMAIL:-}" ] && [ -n "${JIRA_TOKEN:-}" ]; } || [ -n "$ASDLC_FIXTURES" ]; then have_login=1; fi
  if [ "$JIRA_TRANSPORT" = mcp ] || { [ "$JIRA_TRANSPORT" = auto ] && [ "$have_login" -eq 0 ]; }; then jira_rest=0; fi
  [ "$BB_TRANSPORT" = rest ] || bb_rest=0

  # Token env vars: report presence only, never values.
  if [ "$jira_rest" -eq 1 ]; then
    for k in JIRA_EMAIL JIRA_TOKEN; do
      if [ -n "${!k:-}" ] || [ -n "$ASDLC_FIXTURES" ]; then ok "env $k is set"; else fail "env $k is not set"; fi
    done
  else
    if [ "$have_login" -eq 1 ]; then warn "JIRA_TRANSPORT=mcp: the Jira token checks and REST test calls are skipped; the Atlassian MCP connector does the Jira work"
    else warn "no Jira login (JIRA_EMAIL/JIRA_TOKEN) with JIRA_TRANSPORT=$JIRA_TRANSPORT: the Jira token checks and REST test calls are skipped"; fi
    warn "without a Jira token over MCP you lose: ticket images (the connector cannot download attachments), watchers, sprints and the board lookups, the status-name check (MCP does not report unknown statuses), and the REST fallback for truncated comment threads (such a ticket is refused)"
    # Strict moves tickets to STATUS_NEEDS_INFO, and over MCP alone the status list cannot be read: fail closed.
    if [ "$TICKET_CHECK_MODE" = strict ]; then
      if [ "$have_login" -eq 1 ]; then
        fail "TICKET_CHECK_MODE=strict: strict needs one REST read to confirm STATUS_NEEDS_INFO (\"$STATUS_NEEDS_INFO\") exists in the $JIRA_PROJECT_KEY workflow, and JIRA_TRANSPORT=mcp skips every REST call even with a login; set JIRA_TRANSPORT=auto (or rest) and run check again, or use TICKET_CHECK_MODE=warn"
      else
        fail "TICKET_CHECK_MODE=strict: strict needs a Jira login once, to confirm STATUS_NEEDS_INFO (\"$STATUS_NEEDS_INFO\") exists in the $JIRA_PROJECT_KEY workflow; set JIRA_EMAIL and JIRA_TOKEN (JIRA_TRANSPORT must not be mcp) and run check again, or use TICKET_CHECK_MODE=warn"
      fi
    fi
    warn "check the connector in /asdlc:jira-setup (MCP step): the tool is present, you are signed in, and project $JIRA_PROJECT_KEY has tickets"
  fi
  if [ "$bb_rest" -eq 1 ]; then
    if [ -n "${BITBUCKET_TOKEN:-}" ] || [ -n "$ASDLC_FIXTURES" ]; then ok "env BITBUCKET_TOKEN is set"; else fail "env BITBUCKET_TOKEN is not set"; fi
    if [ "$BB_AUTH" = "basic" ] && [ -z "${BITBUCKET_EMAIL:-}" ] && [ -z "$ASDLC_FIXTURES" ]; then
      fail "env BITBUCKET_EMAIL is not set (BB_AUTH=basic)"
    fi
  else
    local bbe; bbe="$(mktemp)"
    if asdlc_bb_mcp_check 2>"$bbe"; then
      ok "BB_TRANSPORT=mcp: server $BBM_SERVER, profile $BBM_PROFILE"
      warn "BB_TRANSPORT=mcp: the Bitbucket token checks and REST test calls are skipped"
    else fail "$(cat "$bbe")"; fi
    rm -f "$bbe"
  fi
  [ "$fails" -eq 0 ] || return 0

  local tmp code; tmp="$(mktemp)"
  if [ "$jira_rest" -eq 1 ]; then
  code=$(asdlc_http jira GET /rest/api/2/myself "$tmp")
  if asdlc_http_ok "$code"; then ok "Jira: signed in as $(jq -r '.displayName // .emailAddress // "?"' "$tmp") at ${JIRA_BASE_URL#https://}"
  else fail "Jira test call (HTTP $code)"; asdlc_http_fail jira "$code" "$tmp" 2>&1 | sed 's/^/      /'; fi

  code=$(asdlc_http jira GET "/rest/api/2/project/$JIRA_PROJECT_KEY" "$tmp")
  if asdlc_http_ok "$code"; then
    local name; name="$(jq -r '.name' "$tmp")"
    ok "Jira project $JIRA_PROJECT_KEY: $name"
    if [ -z "$JIRA_PROJECT_NAME" ]; then warn "JIRA_PROJECT_NAME is empty; the project is called \"$name\""
    elif [ "$JIRA_PROJECT_NAME" != "$name" ]; then warn "JIRA_PROJECT_NAME is \"$JIRA_PROJECT_NAME\"; Jira calls it \"$name\""; fi
  else
    fail "Jira project $JIRA_PROJECT_KEY (HTTP $code)"
    is_project_key "$JIRA_PROJECT_KEY" || \
      echo "      JIRA_PROJECT_KEY must be the project KEY (as in PROJ-123), not its display name"
  fi

  code=$(asdlc_http jira GET "/rest/api/2/project/$JIRA_PROJECT_KEY/statuses" "$tmp")
  if asdlc_http_ok "$code"; then
    local names s ni_level; names="$(jq -r '[.[].statuses[].name] | unique[]' "$tmp")"
    check_status() {  # <label> <status> <fail|warn>
      if printf '%s\n' "$names" | grep -xF "$2" >/dev/null; then ok "status $1: \"$2\""
      elif printf '%s\n' "$names" | grep -ixF "$2" >/dev/null; then "$3" "status $1: \"$2\" differs in case from Jira's \"$(m="$(printf '%s\n' "$names" | grep -ixF "$2")"; printf '%s' "${m%%$'\n'*}")\""
      else "$3" "status $1: \"$2\" is not in the $JIRA_PROJECT_KEY workflow"; fi
    }
    while IFS= read -r s; do check_status STATUS_DEFAULT "$s" fail; done < <(asdlc_split_csv "$STATUS_DEFAULT")
    check_status STATUS_TODO "$STATUS_TODO" fail
    check_status STATUS_IN_PROGRESS "$STATUS_IN_PROGRESS" fail
    check_status STATUS_TESTING "$STATUS_TESTING" fail
    ni_level=warn; [ "$TICKET_CHECK_MODE" != strict ] || ni_level=fail
    check_status STATUS_NEEDS_INFO "$STATUS_NEEDS_INFO" "$ni_level"
    printf '%s\n' "$names" | grep -xF "$STATUS_NEEDS_INFO" >/dev/null || \
      echo "      (a Jira admin must add it before TICKET_CHECK_MODE=strict can move tickets there)"
  else fail "Jira workflow statuses (HTTP $code)"; fi
  fi

  if [ "$bb_rest" -eq 1 ]; then
  code=$(asdlc_http bb GET "/repositories/$BB_WORKSPACE/$BB_REPO" "$tmp")
  if asdlc_http_ok "$code"; then ok "Bitbucket: $(jq -r '.full_name' "$tmp")"
  else fail "Bitbucket test call (HTTP $code)"; asdlc_http_fail bb "$code" "$tmp" 2>&1 | sed 's/^/      /'; fi

  code=$(asdlc_http bb GET "/repositories/$BB_WORKSPACE/$BB_REPO/refs/branches/$TARGET_BRANCH" "$tmp")
  if asdlc_http_ok "$code"; then ok "Bitbucket branch: $TARGET_BRANCH"
  else fail "Bitbucket branch $TARGET_BRANCH not found (HTTP $code)"; fi
  fi
  rm -f "$tmp"

  if docs_paths_check; then
    local n kind p
    for k in ACCESS_RULES_PATH KNOWN_TRAPS_PATH; do
      if [ -f "$TOP/${!k}" ]; then
        kind=access; [ "$k" != KNOWN_TRAPS_PATH ] || kind=traps
        n="$(learn_count "$TOP/${!k}" "$kind")"
        ok "${!k} exists ($n entries)"
        [ "$n" != 0 ] || warn "${!k} has no entries yet: filling it is a human task"
        while IFS= read -r p; do [ -z "$p" ] || warn "${!k}: $p"; done < <(
          if [ "$kind" = traps ]; then learn_traps_check "$TOP/${!k}"; else learn_access_check "$TOP/${!k}"; fi)
        [ "$kind" != traps ] || check_trap_tests "${!k}"
      else warn "${!k} missing — run: jira-setup.sh docs"; fi
    done
  fi

  # Plans and PRDs hold ticket text, impact.md can quote code, .prev holds an old
  # plan, and the run lock is transient: none should ever be committed. Exit 1 means "not ignored"; 128 (no repo) says nothing.
  local p rc unignored=""
  for p in plans/.jira-run.lock plans/x.plan.md plans/x/impact.md plans/x.plan.prev.md prds/x.md; do
    rc=0; git -C "$TOP" check-ignore -q "$p" 2>/dev/null || rc=$?
    [ "$rc" -eq 1 ] && unignored="$unignored $p"
  done
  if [ -n "$unignored" ]; then
    warn "not git-ignored:$unignored — add to .gitignore: plans/.jira-run.lock, plans/*.plan.md, plans/*/, plans/*.plan.prev.md, prds/"
  fi
}

case "$cmd" in
  init)  do_init "${2:-}" ;;
  docs)  asdlc_load_conf; do_docs ;;
  templates) do_templates ;;
  check) asdlc_load_conf; do_check
         if [ "$fails" -gt 0 ]; then echo "$fails check(s) failed."; exit 1; fi
         echo "All checks passed." ;;
  *)     echo "unknown command: $cmd" >&2; exit 2 ;;
esac
