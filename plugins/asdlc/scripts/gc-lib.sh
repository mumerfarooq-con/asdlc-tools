# shellcheck shell=bash
# gc and cleanup-plan: what crashed or finished builds left behind (run-state.sh gc, gc --remove), and
# the cleanup after a plan's PR merged (run-state.sh cleanup-plan). Sourced by
# jira/scripts/run-state.sh, never run. It moved out of run-state.sh in 1.17.0 (with gc's worktree half
# and cleanup-plan's links, which were in tree-lib.sh), to keep that script readable: the verbs, their
# output and their exit codes are unchanged, and run-state.sh's header stays their specification ("gc",
# "gc --remove", "cleanup-plan").
# The sourcing script owns the shell options and has already sourced jira/scripts/lib.sh (the config:
# TARGET_BRANCH, TEST_ENV, WORKTREE_LINKS; worktree-lib.sh's asdlc_worktree_list; test-env-lib.sh's
# asdlc_test_env_check and asdlc_test_env_lines), plan-lib.sh (die, re_ok, has_eol), claim-lib.sh (the
# claim records: claim_paths, claim_state, claim_each, claim_reap, claim_remove, claim_holder; test-env-lib.sh's
# asdlc_rts_each, the review states) and
# tree-lib.sh (wt_main, wt_paths, tree_of_plan), and set PS to plan-state.sh, PLANS to the plans
# directory and RUNS to its run registrations. This file refuses to load without them. Written for
# bash 3.2. The verbs also read the caller's HAVE_ME and ME_* (claim_me), ASDLC_CALLER_PWD and
# ASDLC_SHARED_SCRIPTS.
#
# Functions (each documented where it is defined):
#   gc: the plan worktrees  tree_wt_each, tree_branch_map, tree_merged, tree_wt_judge
#   gc                      gc_line, gc_trees, gc_is_tree, gc_plans_abs, gc_wt_one, gc_plan_held,
#                           gc_claim_one, gc_runs, gc_tmp, gc_key_named, gc_names_one, gc_run_of,
#                           gc_env_orphan, gc_envs, gc_setup, gc_list
#   gc: the review trees    gc_review_tree, gc_rts_match, gc_review_one, gc_rts_names (1.31.0)
#   gc --remove             gc_rm_worktree, gc_wt_find, gc_rm_claim, gc_rm_run, gc_rm_tmp, gc_rm_env,
#                           gc_rm_review, gc_remove
#   cleanup-plan's links    tree_links_judge, tree_links_remove
#   cleanup-plan            cp_suffix_of, cp_key_of_plan, cp_read_env, cp_claim, cp_db_names, cp_tree,
#                           cp_worktree, cleanup_plan
# The tree_* functions kept the names they had in tree-lib.sh.
#
# Exit codes: a sourced library, so its codes are run-state.sh's, and run-state.sh's header is the
# specification of what each means for gc, gc --remove and cleanup-plan. The literal codes here: 1 git
# could not list the worktrees, or git worktree remove failed; 2 refused or bad input, nothing removed or
# done, and loading this file without what it needs; 10 another session holds the plan's claim (or owns the review state that records a review tree); 12
# (gc --remove) the worktree has changes (a review tree: a tracked file has changes, or, with no state naming it, any untracked file). cleanup_plan exits with CP_FINAL: 0 done, or 12 when something
# was kept (the worktree, or a test env file not cleared).
if ! declare -F die >/dev/null 2>&1 || ! declare -F re_ok >/dev/null 2>&1 || ! declare -F has_eol >/dev/null 2>&1 \
   || ! declare -F claim_state >/dev/null 2>&1 || ! declare -F claim_each >/dev/null 2>&1 \
   || ! declare -F claim_reap >/dev/null 2>&1 || ! declare -F tree_of_plan >/dev/null 2>&1 \
   || ! declare -F wt_main >/dev/null 2>&1 || ! declare -F asdlc_worktree_list >/dev/null 2>&1 \
   || ! declare -F asdlc_test_env_lines >/dev/null 2>&1 || ! declare -F asdlc_rts_each >/dev/null 2>&1 || [ -z "${PS:-}" ] || [ -z "${PLANS:-}" ] || [ -z "${RUNS:-}" ]; then
  echo "gc-lib.sh: source jira/scripts/lib.sh, plan-lib.sh, claim-lib.sh and tree-lib.sh first, and set PS, PLANS and RUNS" >&2
  return 2 2>/dev/null || exit 2
fi

# ---- gc: the plan worktrees (run-state.sh gc) --------------------------------------------------------
# tree_wt_each <fn>: calls "<fn> <path> <ref>" (stdin from /dev/null) for every plan worktree: a worktree
# git lists for this repository whose directory exists and whose path, symlinks resolved, is
# <MAIN>/.worktrees/<one segment>. <ref> is its branch ref (refs/heads/<name>) or - (detached). wt_main
# first. A worktree anywhere else (the main checkout, a worktree a human made elsewhere) is never
# passed, and a symbolic link at <MAIN>/.worktrees passes none. A non-zero status from <fn> stops the
# walk and is returned. Dies 1 when git cannot list the worktrees.
tree_wt_each() {
  local fn="$1" list p r q id rc
  [ ! -L "$MAIN/.worktrees" ] && [ -d "$MAIN/.worktrees" ] || return 0
  list="$(asdlc_worktree_list "$MAIN")" || die 1 "could not list the worktrees of $MAIN (git worktree list)"
  while IFS=$'\t' read -r p r; do
    [ -n "$p" ] && [ -d "$p" ] || continue
    q="$(cd "$p" 2>/dev/null && pwd -P)" || continue
    case "$q" in "$MAIN/.worktrees/"?*) ;; *) continue ;; esac
    id="${q#"$MAIN/.worktrees/"}"
    case "$id" in */*) continue ;; esac
    if has_eol "$q" || ! re_ok "$q" '^[^[:cntrl:]]+$'; then continue; fi
    rc=0; "$fn" "$q" "$r" </dev/null || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done <<EOF
$list
EOF
  return 0
}
# Every plan's recorded branch, once per process: TREE_BMAP, one "<branch><TAB><plan path>" line each.
tree_branch_map() {
  local f b
  [ "${TREE_BMAP_SET:-0}" = 1 ] && return 0
  TREE_BMAP=""
  for f in "${PLANS:-./plans}"/*.plan.md; do
    [ -f "$f" ] || continue
    b="$("$PS" get "$f" branch 2>/dev/null </dev/null || true)"
    [ -n "$b" ] || continue
    TREE_BMAP="$TREE_BMAP$b"$'\t'"$f"$'\n'
  done
  TREE_BMAP_SET=1
}
# Whether refs/heads/<branch> is contained in origin/<TARGET_BRANCH> as this checkout last fetched it (no
# fetch: gc is read-only). A squash merge is not seen as merged; /asdlc:merged cleans those plans up.
tree_merged() {  # <branch>
  case "${TARGET_BRANCH:-}" in ''|-*) return 1 ;; esac
  git check-ref-format --branch "$TARGET_BRANCH" >/dev/null 2>&1 || return 1
  git -C "$MAIN" rev-parse --verify --quiet "refs/remotes/origin/$TARGET_BRANCH^{commit}" >/dev/null 2>&1 || return 1
  git -C "$MAIN" merge-base --is-ancestor "refs/heads/$1" "refs/remotes/origin/$TARGET_BRANCH" 2>/dev/null
}
# One plan worktree, judged for gc. Sets TJ_BRANCH (empty when detached), TJ_PLAN (the plan that records
# that branch, or empty), TJ_ORPHAN=1 when no plan records its branch, or its plan is done and the
# branch is merged into origin/<TARGET_BRANCH> (TJ_WHY says which), and TJ_DIRTY=1 when git status in
# it lists anything (modified, staged or untracked files; ignored ones do not count), or fails.
# Read-only: git status runs with --no-optional-locks.
tree_wt_judge() {  # <path> <ref>
  local p="$1" r="$2" st
  TJ_BRANCH=""; TJ_PLAN=""; TJ_ORPHAN=0; TJ_DIRTY=0; TJ_WHY=""
  case "$r" in refs/heads/?*) TJ_BRANCH="${r#refs/heads/}" ;; esac
  if [ -n "$TJ_BRANCH" ]; then
    tree_branch_map
    TJ_PLAN="$(printf '%s' "$TREE_BMAP" | awk -F '\t' -v b="$TJ_BRANCH" '!found && $1 == b {print $2; found=1}')"
  fi
  if [ -z "$TJ_PLAN" ]; then
    TJ_ORPHAN=1; TJ_WHY="no plan records its branch"
  elif [ "$("$PS" get "$TJ_PLAN" status 2>/dev/null </dev/null || true)" = done ] && tree_merged "$TJ_BRANCH"; then
    TJ_ORPHAN=1; TJ_WHY="its plan is done and its branch is merged into origin/$TARGET_BRANCH"
  fi
  if ! st="$(git --no-optional-locks -C "$p" status --porcelain --untracked-files=normal 2>/dev/null)" || [ -n "$st" ]; then
    TJ_DIRTY=1
  fi
  return 0
}

# ---- gc (1.16.0; see "gc" in run-state.sh) --------------------------------------------------------
GC_N=0
GC_TMP_MIN=10      # a temp file younger than this many minutes may still be in use by a write
gc_line() { printf '%s\n' "$1"; GC_N=$((GC_N + 1)); }
# The work trees of this repository (the main checkout first), symlinks resolved, one per line in
# GC_TREES: where test env files and their temp files can be. A worktree whose directory is gone, or
# whose path holds a control character, is left out.
gc_trees() {
  local list p r q
  GC_TREES=""
  list="$(asdlc_worktree_list "$MAIN")" || die 1 "could not list the worktrees of $MAIN (git worktree list)"
  while IFS=$'\t' read -r p r; do
    [ -n "$p" ] && [ -d "$p" ] || continue
    q="$(cd "$p" 2>/dev/null && pwd -P)" || continue
    if has_eol "$q" || ! re_ok "$q" '^[^[:cntrl:]]+$'; then continue; fi
    GC_TREES="$GC_TREES$q"$'\n'
  done <<EOF
$list
EOF
}
gc_is_tree() { grep -xF -- "$1" <<<"$GC_TREES" >/dev/null; }   # <physical path>
# The plans directory, absolute and physical (gc prints absolute paths).
gc_plans_abs() {
  if [ -d "$PLANS" ]; then GC_PLANS="$(cd "$PLANS" && pwd -P)"; else GC_PLANS="$(pwd -P)/plans"; fi
}

# A review tree (scripts/review-tests.sh, 1.31.0): <MAIN>/.worktrees/review-<id> or review-<id>-base, detached
# (a plan worktree is on its branch, so a plan whose report id starts review- is not mistaken for one).
gc_review_tree() {  # <path> <ref>
  [ "$2" = - ] || return 1
  case "${1##*/}" in review-?*) return 0 ;; esac
  return 1
}
# Whether a review state that records GC_RV_PATH (its head or base tree) has an owner that is not dead
# (asdlc_rts_each: a state that does not parse records nothing here). Sets GC_RV_HELD=1.
gc_rts_match() {
  [ "$RTS_OK" = 1 ] || return 0
  [ "$RTS_HEAD_PATH" = "$GC_RV_PATH" ] || [ "$RTS_BASE_PATH" = "$GC_RV_PATH" ] || return 0
  asdlc_rts_owner
  GC_RV_NAMED=1
  [ "$RTS_OWNER" = dead ] || GC_RV_HELD=1
  return 0
}
# A review tree: skipped when a live state records it, else review-worktree (its own kind: removed only by
# gc --remove review-worktree, never pre-approved, and whatever it holds).
gc_review_one() {  # <path>
  GC_RV_PATH="$1"; GC_RV_HELD=0
  asdlc_rts_each gc_rts_match "$PLANS"
  [ "$GC_RV_HELD" = 1 ] || gc_line "review-worktree $1"
  return 0
}
# A plan worktree (tree_wt_each): orphan-worktree when clean, dirty-worktree when it has changes and is
# an orphan or no session may be building its plan (gc_plan_held). A review tree is judged apart.
gc_wt_one() {  # <path> <ref>
  if gc_review_tree "$1" "$2"; then gc_review_one "$1"; return 0; fi
  tree_wt_judge "$1" "$2"
  if [ "$TJ_DIRTY" = 1 ]; then
    if [ "$TJ_ORPHAN" = 1 ] || ! gc_plan_held "$TJ_PLAN"; then gc_line "dirty-worktree $1"; fi
  elif [ "$TJ_ORPHAN" = 1 ]; then
    gc_line "orphan-worktree $1"
  fi
  return 0
}
# Whether a session may be using the plan's worktree: its claim (any purpose) is mine, live, on another
# host, or unknown (being written, or unreadable).
gc_plan_held() {  # <plan path>
  local plan="$1" CLAIM_KIND=plan
  claim_paths || return 1
  claim_state
  case "$CL_STATE" in mine|live|other-host|unknown) return 0 ;; esac
  return 1
}
# A plan claim (claim_each): dead-claim (dead, or this session's own from before a resume, whose
# process is gone too), other-host-claim.
gc_claim_one() {
  case "$CL_STATE" in
    dead|resumable) gc_line "dead-claim $1 ${CL_LABEL:-unknown}" ;;
    other-host) gc_line "other-host-claim $1 $CL_LABEL $CL_HOST" ;;
  esac
  return 0
}
# The run registrations: stale-run (dead), other-host-claim run:<session>.
gc_runs() {
  local d CLAIM_KIND=run
  [ -d "$RUNS" ] || return 0
  for d in "$RUNS"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    CL_PARENT="$RUNS"; CL_DIR="$d"; CL_ID="${d##*/}"
    claim_state
    case "$CL_STATE" in
      dead|resumable) gc_line "stale-run $CL_ID" ;;
      other-host) gc_line "other-host-claim run:$CL_ID $CL_LABEL $CL_HOST" ;;
    esac
  done
}
# Old temp files (D7): plans/.*.tmp.* (plan writes, plan-lib.sh) and <tree>/.asdlc/.test.env.tmp.*
# (test-env.sh write) in every tree, left only by a hard kill between the temp file and the mv.
gc_tmp() {
  local t f
  if [ -d "$PLANS" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] && gc_line "tmp-file $GC_PLANS/${f##*/}"
    done < <(find "$PLANS/" -maxdepth 1 -type f -name '.*.tmp.*' -mmin +"$GC_TMP_MIN" 2>/dev/null | LC_ALL=C sort)
  fi
  while IFS= read -r t; do
    [ -n "$t" ] && [ -d "$t/.asdlc" ] && [ ! -L "$t/.asdlc" ] || continue
    while IFS= read -r f; do
      [ -n "$f" ] && gc_line "tmp-file $t/.asdlc/${f##*/}"
    done < <(find "$t/.asdlc/" -maxdepth 1 -type f -name '.test.env.tmp.*' -mmin +"$GC_TMP_MIN" 2>/dev/null | LC_ALL=C sort)
  done <<EOF
$GC_TREES
EOF
}
# Whether run key GC_KEY is named by some plan claim, in any state (claim_each): a record's key (1.15.0
# on); for a record without one (1.14, or none readable), the claim's <ID>, or the plan's ticket, alone
# or followed by -s<k>.
gc_key_named() {  # <key>
  GC_KEY="$1"; GC_NAMED=0
  claim_each gc_names_one "$PLANS"
  [ "$GC_NAMED" = 1 ] || asdlc_rts_each gc_rts_names "$PLANS"   # a review's key, while its state exists (1.31.0)
  [ "$GC_NAMED" = 1 ]
}
gc_rts_names() { if [ "$RTS_OK" = 1 ] && [ "$RTS_KEY" = "$GC_KEY" ]; then GC_NAMED=1; fi; return 0; }
gc_names_one() {
  local t
  if [ -n "$CL_KEY" ]; then
    [ "$CL_KEY" != "$GC_KEY" ] || GC_NAMED=1
    return 0
  fi
  if gc_run_of "$1"; then GC_NAMED=1; return 0; fi
  if [ -f "$plan" ]; then
    t="$("$PS" get "$plan" ticket 2>/dev/null </dev/null || true)"
    if [ -n "$t" ] && gc_run_of "$t"; then GC_NAMED=1; fi
  fi
  return 0
}
gc_run_of() {  # <base>: GC_KEY is <base>, or <base>-s<k>
  [ "$GC_KEY" != "$1" ] || return 0
  case "$GC_KEY" in "$1"-s*) re_ok "${GC_KEY#"$1"-s}" '^[0-9]+$' && return 0 ;; esac
  return 1
}
# The test env file of tree <t> is an orphan: a plain file (no symbolic link at it or at .asdlc), not
# tracked, with exactly one well-formed ASDLC_RUN_KEY line (so test-env.sh wrote it), whose run no claim
# names. Sets GC_ENV_KEY. A file this script cannot read as test-env.sh's is never an orphan.
gc_env_orphan() {  # <tree>
  local t="$1" f="$1/.asdlc/test.env" n
  GC_ENV_KEY=""
  [ ! -L "$t/.asdlc" ] && [ ! -L "$f" ] && [ -f "$f" ] || return 1
  if git -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$t" ls-files --error-unmatch -- .asdlc/test.env >/dev/null 2>&1; then return 1; fi
  n="$(grep -c '^ASDLC_RUN_KEY=' "$f" 2>/dev/null || true)"
  [ "$n" = 1 ] || return 1
  GC_ENV_KEY="$(sed -n 's/^ASDLC_RUN_KEY=//p' "$f")"
  re_ok "$GC_ENV_KEY" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 1
  ! gc_key_named "$GC_ENV_KEY"
}
gc_envs() {
  local t
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    if gc_env_orphan "$t"; then gc_line "env-file-orphan $t"; fi
  done <<EOF
$GC_TREES
EOF
}
# The checks gc and gc --remove both start with (after claim_me): plans and its registrations are no
# symbolic links; MAIN, GC_TREES and GC_PLANS are set.
gc_setup() {
  [ ! -L "$PLANS" ] || die 2 "refusing: $PLANS is a symbolic link"
  [ ! -L "$RUNS" ] || die 2 "refusing: $RUNS is a symbolic link"
  wt_main; gc_trees; gc_plans_abs
}
# gc: every finding, one line each (see "gc" in run-state.sh). Read-only.
gc_list() {
  gc_setup
  tree_wt_each gc_wt_one
  claim_each gc_claim_one "$PLANS"
  gc_runs
  gc_tmp
  gc_envs
  echo "gc: $GC_N finding(s); a human removes one with run-state.sh gc --remove <kind> <target>" >&2
}

# ---- gc --remove <kind> <target> (HUMAN ONLY; see "gc" in run-state.sh) ------------------------------
gc_rm_worktree() {  # <path>
  local q plan
  [ -d "$1" ] && [ ! -L "$1" ] || die 2 "refusing: $1 is not a directory; give the path gc printed"
  case "$1" in /*) ;; *) die 2 "refusing: give the absolute path gc printed, not $1" ;; esac
  q="$(cd "$1" && pwd -P)" || die 2 "refusing: cannot resolve $1"
  case "${ASDLC_CALLER_PWD:-}/" in
    "$q"/*) die 2 "refusing: called from inside $q, which this command removes; run it from the main checkout $MAIN — nothing was removed" ;;
  esac
  GC_WANT="$q"; GC_REF=""; GC_HIT=0
  tree_wt_each gc_wt_find || true      # gc_wt_find stops the walk (status 1) at the match
  [ "$GC_HIT" = 1 ] || die 2 "refusing: $q is not a plan worktree (a worktree of this repository at $MAIN/.worktrees/<id>); gc removes no other directory"
  ! gc_review_tree "$q" "$GC_REF" || die 2 "refusing: $q is a review tree (review-tests.sh), not a plan worktree; remove it with gc --remove review-worktree $q"
  tree_wt_judge "$q" "$GC_REF"
  [ "$TJ_DIRTY" = 0 ] \
    || die 12 "refusing: $q has uncommitted or untracked changes (git -C $q status); commit, stash or delete them first. Nothing was removed: gc never removes a dirty worktree and never uses --force"
  [ "$TJ_ORPHAN" = 1 ] \
    || die 2 "refusing: $q is not an orphan worktree: $TJ_PLAN records its branch $TJ_BRANCH (and is not done with that branch merged into origin/$TARGET_BRANCH); nothing was removed"
  if [ -n "$TJ_PLAN" ]; then     # as cleanup-plan: a session that holds the plan may still be in the worktree
    plan="$TJ_PLAN"; cp_claim
    [ "$CP_HELD" = 0 ] \
      || die 10 "refusing: $(basename "$TJ_PLAN" .plan.md) is claimed by $(claim_holder) ($CL_STATE); only that session cleans up its worktree — nothing was removed"
  fi
  git -C "$MAIN" worktree remove "$q" || die 1 "git worktree remove failed for $q (see above); nothing else was changed"
  echo "removed the worktree $q ($TJ_WHY); its branch ${TJ_BRANCH:-(none: detached)} is kept"
  if [ -n "$TJ_PLAN" ] && [ "$CL_STATE" = mine ]; then
    echo "this session still holds the claim on $(basename "$TJ_PLAN" .plan.md); plan-state.sh release $(basename "$TJ_PLAN" .plan.md) ends it"
  fi
}
gc_wt_find() { if [ "$1" = "$GC_WANT" ]; then GC_HIT=1; GC_REF="$2"; return 1; fi; return 0; }
gc_rm_claim() {  # <dead|other-host> <ID, or run:<session> for other-host>
  local want="$1" what CLAIM_KIND=plan
  case "$2" in
    run:*)
      [ "$want" = other-host ] || die 2 "refusing: a run registration is removed with stale-run <session> (dead) or other-host-claim run:<session>"
      re_ok "${2#run:}" '^[A-Za-z0-9_-]+$' || die 2 "refusing: '$(printf '%s' "${2#run:}" | tr -cd '[:print:]')' is not a session id"
      CLAIM_KIND=run; CL_PARENT="$RUNS"; CL_DIR="$RUNS/${2#run:}"; CL_ID="${2#run:}"; what="run registration $CL_ID" ;;
    *)
      re_ok "$2" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || die 2 "refusing: '$(printf '%s' "$2" | tr -cd '[:print:]')' is not a plan id"
      plan="$PLANS/$2.plan.md"; claim_paths; what="claim on $2" ;;
  esac
  [ -d "$CL_DIR" ] || [ -L "$CL_DIR" ] || die 2 "refusing: there is no $what; nothing was removed"
  claim_state
  case "$want:$CL_STATE" in
    dead:dead|dead:resumable|other-host:other-host) ;;
    *) die 2 "refusing: the $what is $CL_STATE (held by $(claim_holder)), not $want; nothing was removed" ;;
  esac
  claim_reap || die 2 "refusing: the $what changed while it was being removed; nothing was removed (run gc again)"
  [ "$CLAIM_KIND" != run ] || rmdir "$RUNS" 2>/dev/null || true
  echo "removed the $what ($want: ${CL_LABEL:-unknown} on ${CL_HOST:-unknown})"
}
gc_rm_run() {  # <session>
  local CLAIM_KIND=run
  re_ok "$1" '^[A-Za-z0-9_-]+$' || die 2 "refusing: '$(printf '%s' "$1" | tr -cd '[:print:]')' is not a session id"
  CL_PARENT="$RUNS"; CL_DIR="$RUNS/$1"; CL_ID="$1"
  [ -d "$CL_DIR" ] || [ -L "$CL_DIR" ] || die 2 "refusing: there is no run registration $1; nothing was removed"
  claim_state
  case "$CL_STATE" in dead|resumable) ;; *) die 2 "refusing: the run registration $1 is $CL_STATE (held by $(claim_holder)), not dead; nothing was removed" ;; esac
  claim_reap || die 2 "refusing: the run registration $1 changed while it was being removed; nothing was removed (run gc again)"
  rmdir "$RUNS" 2>/dev/null || true
  echo "removed the stale run registration $1 (${CL_LABEL:-unknown})"
}
gc_rm_tmp() {  # <path>
  local d b dp t ok=0
  case "$1" in /*) ;; *) die 2 "refusing: give the absolute path gc printed, not $1" ;; esac
  d="${1%/*}"; b="${1##*/}"; [ -n "$d" ] || d=/
  [ -d "$d" ] && [ ! -L "$d" ] || die 2 "refusing: $d is not a directory"
  dp="$(cd "$d" && pwd -P)" || die 2 "refusing: cannot resolve $d"
  if [ "$dp" = "$GC_PLANS" ]; then
    case "$b" in .*.tmp.*) ok=1 ;; esac
  else
    while IFS= read -r t; do
      [ -n "$t" ] && [ "$dp" = "$t/.asdlc" ] || continue
      case "$b" in .test.env.tmp.*) ok=1 ;; esac
    done <<EOF
$GC_TREES
EOF
  fi
  [ "$ok" = 1 ] || die 2 "refusing: $1 is not a temp file gc lists (plans/.*.tmp.*, or <tree>/.asdlc/.test.env.tmp.* in a work tree of this repository); nothing was removed"
  [ -f "$dp/$b" ] && [ ! -L "$dp/$b" ] || die 2 "refusing: $dp/$b is not a regular file; nothing was removed"
  [ -n "$(find "$dp/$b" -maxdepth 0 -mmin +"$GC_TMP_MIN" 2>/dev/null)" ] \
    || die 2 "refusing: $dp/$b is younger than $GC_TMP_MIN minutes, so a write may still be using it; nothing was removed"
  rm -f "$dp/$b"
  echo "removed the temp file $dp/$b"
}
gc_rm_env() {  # <tree>
  local q
  case "$1" in /*) ;; *) die 2 "refusing: give the absolute path gc printed, not $1" ;; esac
  [ -d "$1" ] && [ ! -L "$1" ] || die 2 "refusing: $1 is not a directory"
  q="$(cd "$1" && pwd -P)" || die 2 "refusing: cannot resolve $1"
  gc_is_tree "$q" || die 2 "refusing: $q is not a work tree of this repository; nothing was removed"
  gc_env_orphan "$q" \
    || die 2 "refusing: $q/.asdlc/test.env is not an orphan test env file (none there, not written by test-env.sh, or a claim names its run${GC_ENV_KEY:+ $GC_ENV_KEY}); nothing was removed"
  rm -f "$q/.asdlc/test.env"
  echo "removed the test env file $q/.asdlc/test.env (run $GC_ENV_KEY, which no claim names)"
}
# A review tree gc lists as review-worktree (no live state records it): its links go first, then the tree, with
# --force (untracked test artifacts are allowed) when a state names it, unless a tracked file has changes. Never the main checkout.
gc_rm_review() {  # <path>
  local q st
  case "$1" in /*) ;; *) die 2 "refusing: give the absolute path gc printed, not $1" ;; esac
  [ -d "$1" ] && [ ! -L "$1" ] || die 2 "refusing: $1 is not a directory; give the path gc printed"
  q="$(cd "$1" && pwd -P)" || die 2 "refusing: cannot resolve $1"
  case "${ASDLC_CALLER_PWD:-}/" in
    "$q"/*) die 2 "refusing: called from inside $q, which this command removes; run it from the main checkout $MAIN — nothing was removed" ;;
  esac
  GC_WANT="$q"; GC_REF=""; GC_HIT=0
  tree_wt_each gc_wt_find || true
  [ "$GC_HIT" = 1 ] && gc_review_tree "$q" "$GC_REF" \
    || die 2 "refusing: $q is not a review tree (a detached worktree of this repository at $MAIN/.worktrees/review-*); nothing was removed"
  GC_RV_PATH="$q"; GC_RV_HELD=0; GC_RV_NAMED=0
  asdlc_rts_each gc_rts_match "$PLANS"
  [ "$GC_RV_HELD" = 0 ] || die 10 "refusing: a review state records $q and its owner is not dead; only that session cleans it up (review-tests.sh cleanup) — nothing was removed"
  if ! st="$(git -c core.hooksPath=/dev/null -c core.fsmonitor=false --no-optional-locks -C "$q" status --porcelain --untracked-files=no 2>/dev/null)" || [ -n "$st" ]; then
    die 12 "refusing: $q has changes to tracked files (git -C $q status); nothing was removed"
  fi
  tree_links_judge "$q"; tree_links_remove "$q"
  if [ "$GC_RV_NAMED" = 1 ]; then   # a state names the tree (a dead owner's): its untracked test artifacts go with it
    git -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$MAIN" worktree remove --force "$q" || die 1 "git worktree remove failed for $q (see above); nothing else was changed"
  else   # no state names it: no --force, so untracked files keep it
    git -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$MAIN" worktree remove "$q" || die 12 "refusing: no review state names $q, so it is removed only when it holds no untracked or changed file (see above); remove it by hand after looking; nothing was removed"
  fi
  echo "removed the review tree $q"
}
gc_remove() {  # <kind> <target>
  local kind="$1" target="$2"
  if has_eol "$target" || ! re_ok "$target" '^[^[:cntrl:]]+$'; then die 2 "refusing: the target holds a control character"; fi
  gc_setup
  case "$kind" in
    orphan-worktree|dirty-worktree) gc_rm_worktree "$target" ;;
    dead-claim) gc_rm_claim dead "$target" ;;
    other-host-claim) gc_rm_claim other-host "$target" ;;
    stale-run) gc_rm_run "$target" ;;
    tmp-file) gc_rm_tmp "$target" ;;
    env-file-orphan) gc_rm_env "$target" ;;
    review-worktree) gc_rm_review "$target" ;;
    *) die 2 "refusing: unknown kind '$(printf '%s' "$kind" | tr -cd '[:print:]')' (orphan-worktree, dirty-worktree, dead-claim, other-host-claim, stale-run, tmp-file, env-file-orphan, review-worktree)" ;;
  esac
}

# ---- cleanup-plan: a plan worktree's links (run-state.sh cleanup-plan) -------------------------------
# tree_links_judge <wt>: what is at each WORKTREE_LINKS path in the plan worktree <wt>. wt_main first.
#   TREE_LINKS       the paths that are exactly the link start-branch made (wt_link_one): a symbolic link
#                    whose text is <MAIN>/<path>, not tracked by git in <wt>, with no symbolic link or file
#                    among its parents in <wt>. One repo-relative path per line. Only these are ever removed.
#   TREE_LINK_FILES  the paths where <wt> holds a real file or directory instead (not a symbolic link, not
#                    tracked): something a human put there, which may have no other copy. One per line.
# A symbolic link to anything else is in neither list (it is left alone; git worktree remove removes the
# link, never what it points at). The paths come from the config's text (WORKTREE_LINKS split at commas
# and spaces, one trailing / dropped), not from asdlc_worktree_links_check, so a path since removed from
# the main checkout is still found. A path outside [A-Za-z0-9._@+/-], absolute, starting with '-', or with
# an empty, '.' or '..' segment is skipped. Read-only.
tree_links_judge() {  # <wt>
  local wt="$1" rel cur rest seg bad
  TREE_LINKS=""; TREE_LINK_FILES=""
  while IFS= read -r rel; do
    rel="${rel%/}"
    [ -n "$rel" ] || continue
    re_ok "$rel" '^[A-Za-z0-9._@+/-]+$' || continue
    case "$rel" in -*) continue ;; esac
    case "/$rel/" in *//*|*/./*|*/../*) continue ;; esac
    case $'\n'"$TREE_LINKS$TREE_LINK_FILES" in *$'\n'"$rel"$'\n'*) continue ;; esac
    cur="$wt"; rest=""; bad=0
    case "$rel" in */*) rest="${rel%/*}" ;; esac
    while [ -n "$rest" ]; do
      seg="${rest%%/*}"
      if [ "$seg" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
      cur="$cur/$seg"
      if [ -L "$cur" ] || { [ -e "$cur" ] && [ ! -d "$cur" ]; }; then bad=1; break; fi
    done
    [ "$bad" = 0 ] || continue
    [ -e "$wt/$rel" ] || [ -L "$wt/$rel" ] || continue
    [ -z "$(git -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$wt" ls-files -- ":(literal)$rel" 2>/dev/null)" ] || continue
    if [ -L "$wt/$rel" ]; then
      if [ "$(readlink "$wt/$rel")" = "$MAIN/$rel" ]; then TREE_LINKS="$TREE_LINKS$rel"$'\n'; fi
    else
      TREE_LINK_FILES="$TREE_LINK_FILES$rel"$'\n'
    fi
  done < <(printf '%s\n' "${WORKTREE_LINKS:-}" | LC_ALL=C tr ', \t' '\n\n\n')
  return 0
}
# tree_links_remove <wt>: removes each path tree_links_judge put in TREE_LINKS, checked again first (still
# a symbolic link to <MAIN>/<path>): rm of the link itself, never of what it points at. Prints
# "removed link <wt>/<path>" for each.
tree_links_remove() {  # <wt>
  local wt="$1" rel
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    [ -L "$wt/$rel" ] && [ "$(readlink "$wt/$rel")" = "$MAIN/$rel" ] || continue
    rm -f -- "$wt/$rel"
    echo "removed link $wt/$rel"
  done <<EOT
$TREE_LINKS
EOT
  return 0
}

# ---- cleanup-plan <plan> (1.16.0; see "cleanup-plan" in run-state.sh) -----------------------
# The test database suffix of run key $1, exactly as test-env.sh derives it (te_suffix_of there): _ then the
# key lowercased, every character outside [a-z0-9_] made '_'; a key over 40 characters keeps its first 31,
# then '_' and the 8 hex digits of its cksum. tests/jira/test-cleanup.sh checks that the two agree.
cp_suffix_of() {
  local s h
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9_' '_')"
  if [ "${#1}" -gt 40 ]; then
    h="$(printf '%s' "$1" | cksum | awk '{print $1}')"
    s="${s:0:31}_$(printf '%08x' "$h")"
  fi
  printf '_%s\n' "$s"
}
# Whether run key $1 is a run of the plan (CP_ID, CP_TICKET): either one, alone or followed by -s<k>.
cp_key_of_plan() {
  GC_KEY="$1"
  gc_run_of "$CP_ID" && return 0
  [ -n "$CP_TICKET" ] && gc_run_of "$CP_TICKET"
}
# Step 1's read of <tree>/.asdlc/test.env, before it is cleared: when it is test-env.sh's file (a plain
# file, one well-formed ASDLC_RUN_KEY line) and its run is this plan's, CP_ENV=1 with CP_ENV_KEY,
# CP_ENV_SUFFIX and CP_ENV_PORT (empty when absent or odd) and CP_ENV_LINES (its other NAME=value lines:
# the TEST_ENV pairs as the build had them). Else CP_ENV=0.
cp_read_env() {  # <tree>
  local f="$1/.asdlc/test.env" n k
  CP_ENV=0; CP_ENV_KEY=""; CP_ENV_SUFFIX=""; CP_ENV_PORT=""; CP_ENV_LINES=""
  [ ! -L "$1/.asdlc" ] && [ ! -L "$f" ] && [ -f "$f" ] || return 0
  n="$(grep -c '^ASDLC_RUN_KEY=' "$f" 2>/dev/null || true)"
  [ "$n" = 1 ] || return 0
  k="$(sed -n 's/^ASDLC_RUN_KEY=//p' "$f")"
  re_ok "$k" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 0
  cp_key_of_plan "$k" || return 0
  CP_ENV=1; CP_ENV_KEY="$k"
  CP_ENV_SUFFIX="$(sed -n '/^ASDLC_TEST_DB_SUFFIX=/{s///p;q;}' "$f")"
  re_ok "$CP_ENV_SUFFIX" '^_[a-z0-9_]+$' || CP_ENV_SUFFIX=""
  CP_ENV_PORT="$(sed -n '/^ASDLC_TEST_PORT=/{s///p;q;}' "$f")"
  re_ok "$CP_ENV_PORT" '^[0-9]{1,5}$' || CP_ENV_PORT=""
  CP_ENV_LINES="$(grep -E '^[A-Z][A-Z0-9_]*=' "$f" | grep -v '^ASDLC_' || true)"
}
# The plan's claim, read afresh (claim_state; CL_* stay set for the caller): CP_HELD=1 when another session
# holds it (live, other-host, or unknown: being written or unreadable), as claim_guard judges it.
cp_claim() {
  local CLAIM_KIND=plan
  claim_paths
  claim_state
  case "$CL_STATE" in live|other-host|unknown) CP_HELD=1 ;; *) CP_HELD=0 ;; esac
}
# Step 5: "test database to drop: <name>" for each pair whose name looks like a database's, then the suffix.
cp_db_names() {  # <key> <suffix> <port, may be empty>
  local lines name val pp='{port}'
  if [ "$CP_ENV" = 1 ]; then
    lines="$CP_ENV_LINES"
  elif asdlc_test_env_check "$TEST_ENV" 2>/dev/null; then
    lines="$(asdlc_test_env_lines "$TEST_ENV" "$1" "$2" "${3:-$pp}")"
  else
    echo "warn: TEST_ENV in ${ASDLC_CONF_FILE:-.asdlc/jira.conf} is refused (jira-setup.sh check says why); no test database names from it" >&2
    lines=""
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    val="$(printf '%s' "${name#*=}" | LC_ALL=C tr -cd '[:print:]')"; name="${name%%=*}"
    case "$name" in
      *DB*|*DATABASE*|*SCHEMA*) if [ -n "$val" ]; then echo "test database to drop: $val"; fi ;;
    esac
  done <<EOT
$lines
EOT
  echo "test database suffix: $2"
}
# The plan's tree, as tree-path finds it (tree_of_plan), in a subshell, since its "no worktree" (exit 1) is
# no error here: CP_TREE, CP_LEGACY and CP_BRANCH, or CP_TREE empty with the reason in CP_WHY. Dies 2 (and
# nothing has changed yet) on tree_of_plan's 2: a bad recorded branch, or a plan it cannot read.
cp_tree() {
  local out rc=0
  CP_TREE=""; CP_LEGACY=""; CP_BRANCH=""; CP_WHY=""
  out="$( { tree_of_plan; printf 'T:%s\nL:%s\nB:%s\n' "$tp_tree" "${tp_legacy:-}" "$tp_branch"; } 2>&1 )" || rc=$?
  case "$rc" in
    0) CP_TREE="$(printf '%s\n' "$out" | sed -n 's/^T://p' | tail -n1)"
       CP_LEGACY="$(printf '%s\n' "$out" | sed -n 's/^L://p' | tail -n1)"
       CP_BRANCH="$(printf '%s\n' "$out" | sed -n 's/^B://p' | tail -n1)" ;;
    1) CP_WHY="${out%%$'\n'*}"     # without start-branch's advice: the plan is finished
       CP_WHY="${CP_WHY%%; run-state.sh start-branch*}"; CP_WHY="${CP_WHY%% (run-state.sh start-branch*}" ;;
    *) die 2 "${out%%$'\n'*}; nothing done" ;;
  esac
}
# Steps 2 and 3 for the plan worktree CP_TREE: CP_KEPT (a reason) keeps it, links included; else its links
# go, then the worktree (git worktree remove, never --force). Sets CP_FINAL to 1, 10 or 12 when it is kept.
cp_worktree() {
  local t="$CP_TREE" st n
  cp_claim
  if [ "$CP_HELD" = 1 ]; then
    echo "kept worktree $t: $CP_ID was claimed by $(claim_holder) meanwhile"
    CP_FINAL=10; return 0
  fi
  tree_links_judge "$t"
  if [ -z "$CP_KEPT" ] && [ -n "$TREE_LINK_FILES" ]; then
    CP_KEPT="$t/${TREE_LINK_FILES%%$'\n'*} is a real file or directory at a WORKTREE_LINKS path, not a link to the main checkout"
  fi
  if [ -z "$CP_KEPT" ]; then
    if st="$(git --no-optional-locks -C "$t" status --porcelain --untracked-files=normal 2>/dev/null)"; then
      # Its own links are no change (one whose exclude line went missing shows as untracked).
      st="$(printf '%s\n' "$st" | CP_LINKS="$TREE_LINKS" awk '
        BEGIN {n = split(ENVIRON["CP_LINKS"], a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") own["?? " a[i]] = 1}
        $0 != "" && !($0 in own)')"
      if [ -n "$st" ]; then
        n="$(printf '%s\n' "$st" | wc -l | tr -d ' ')"
        CP_KEPT="$n changed path(s); see git -C $t status"
      fi
    else
      CP_KEPT="git status failed in it"
    fi
  fi
  if [ -n "$CP_KEPT" ]; then
    echo "kept dirty worktree $t: $CP_KEPT"
    CP_FINAL=12; return 0
  fi
  tree_links_remove "$t"
  if git -C "$MAIN" worktree remove "$t"; then
    echo "removed worktree $t (branch $CP_BRANCH kept)"
  else
    echo "warn: git worktree remove failed for $t (see above); it is kept" >&2
    CP_FINAL=1
  fi
}
# cleanup-plan <plan> (the plan in $plan): the checks, then steps 1-5; exits as run-state.sh's header says.
cleanup_plan() {
  local pdir st te out rc key suffix port pr
  case "$plan" in *.plan.md) ;; *) die 2 "refusing: cleanup-plan takes plans/<ID>.plan.md or a bare <ID>, not $plan" ;; esac
  [ ! -L "$PLANS" ] || die 2 "refusing: $PLANS is a symbolic link"
  [ -f "$plan" ] && [ ! -L "$plan" ] || die 2 "refusing: no plan $plan"
  pdir="$(cd "$(dirname "$plan")" 2>/dev/null && pwd -P)" || pdir=""
  [ "$pdir" = "$(pwd -P)/plans" ] || die 2 "refusing: the plan must be in this checkout's plans/ (run from the main checkout)"
  CP_ID="$(basename "$plan" .plan.md)"
  re_ok "$CP_ID" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || die 2 "refusing: the plan id must match [A-Za-z0-9][A-Za-z0-9._-]*"
  CP_TICKET="$("$PS" get "$plan" ticket 2>/dev/null || true)"
  st="$("$PS" get "$plan" status 2>/dev/null)" || die 2 "refusing: cannot read the status of $plan (plan-state.sh get)"
  case "$st" in
    done|waiting) ;;
    *) die 2 "refusing: $CP_ID is ${st:-without a status}, not done or waiting; cleanup-plan cleans up after a merged PR. A failed, skipped or blocked plan keeps its worktree for a human (run-state.sh gc lists it); nothing done" ;;
  esac
  # A waiting plan has opened its slice PR (1.17.0): with no pr recorded, no PR of it can have merged.
  if [ "$st" = waiting ]; then
    pr="$("$PS" get "$plan" pr 2>/dev/null)" || pr=""
    [ -n "$pr" ] || die 2 "refusing: $CP_ID is waiting but records no pr, so no PR of it can have merged; cleanup-plan cleans up after a merged PR. Record its slice PR (plan-state.sh set $plan pr <url>) and run it again; nothing done"
  fi
  # Another session's claim: 10, before anything changes.
  HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
  cp_claim
  [ "$CP_HELD" = 0 ] || die 10 "refusing: $CP_ID is claimed by $(claim_holder) ($CL_STATE); only that session cleans it up — nothing done"
  CP_CL_KEY="$CL_KEY"; CP_CL_PORT="$CL_PORT"; CP_CL_TREE="$CL_TREE"
  wt_main; wt_paths
  cp_tree
  if [ -n "$CP_TREE" ] && [ -z "$CP_LEGACY" ]; then
    case "${ASDLC_CALLER_PWD:-}/" in
      "$CP_TREE"/*) die 2 "refusing: called from inside $CP_ID's worktree $CP_TREE, which this command removes; run it from the main checkout $MAIN — nothing done" ;;
    esac
  fi
  CP_KEPT=""; CP_FINAL=0
  # The claim again, just before the first change (1.17.0): a session that took it since the check above
  # keeps everything, its test env file included. From here on, test-env.sh clear judges the claim itself.
  cp_claim
  [ "$CP_HELD" = 0 ] || die 10 "refusing: $CP_ID was claimed by $(claim_holder) ($CL_STATE) meanwhile; only that session cleans it up — nothing done"

  # 1. The test env file: read for step 5, then cleared (test-env.sh clear, which says whose it is if not).
  te="$CP_TREE"
  if [ -z "$te" ] && [ -n "$CP_CL_TREE" ] && [ -d "$CP_CL_TREE" ]; then te="$CP_CL_TREE"; fi
  [ -n "$te" ] || te="$MAIN"
  cp_read_env "$te"
  rc=0; out="$("$ASDLC_SHARED_SCRIPTS/test-env.sh" clear "$plan" --tree "$te" 2>&1)" || rc=$?
  if [ "$rc" = 0 ]; then
    printf '%s\n' "$out" | grep '^cleared ' || true
  else
    echo "kept test env file $te/.asdlc/test.env: $(printf '%s' "${out%%$'\n'*}" | tr -cd '[:print:]')"
    CP_KEPT="its test env file was not cleared (above)"
    CP_FINAL=12       # with no worktree (or in legacy mode) too: the kept file is reported by the exit code
  fi

  # 2. and 3. The links, then the worktree: only the plan's own worktree, and only when it is clean.
  if [ -n "$CP_LEGACY" ]; then
    # LEGACY(1.13/1.14): a plan started under 1.13 or 1.14 builds in the main checkout: no worktree to remove.
    echo "legacy mode: $CP_ID's branch $CP_BRANCH is checked out in the main checkout; no worktree to remove (/asdlc:merged switches the main checkout)"
  elif [ -z "$CP_TREE" ]; then
    echo "no worktree: $CP_WHY"
  else
    cp_worktree
  fi

  # 4. A dead claim is reaped; a live one is never touched.
  cp_claim
  case "$CL_STATE" in
    dead|resumable)
      if claim_reap; then echo "reaped claim $CP_ID (${CL_LABEL:-unknown})"
      else echo "warn: the claim on $CP_ID changed while it was being reaped; it is kept" >&2; fi ;;
    mine)
      # This session's own build is over once its worktree is gone: a claim left naming a removed tree
      # would keep the edit guard refusing the main checkout (1.16.0). A legacy build (tree = the main
      # checkout) or a worktree that was kept keeps it.
      if [ -n "$CL_TREE" ] && [ "$CL_TREE" != "$MAIN" ] && [ ! -e "$CL_TREE" ]; then
        claim_remove; echo "released claim $CP_ID: this session held it, and its worktree $CL_TREE is gone"
      else
        echo "kept claim $CP_ID: this session holds it (plan-state.sh release $CP_ID ends it)"
      fi ;;
  esac

  # 5. The test database names, for the user to drop by hand.
  key="$CP_ENV_KEY"
  [ -n "$key" ] || key="$CP_CL_KEY"
  if [ -z "$key" ] && [ -n "$("$PS" get "$plan" branch 2>/dev/null || true)" ]; then key="$WT_ID"; fi
  if [ -n "$key" ]; then
    suffix="$CP_ENV_SUFFIX"; [ -n "$suffix" ] || suffix="$(cp_suffix_of "$key")"
    port="$CP_ENV_PORT"; [ -n "$port" ] || port="$CP_CL_PORT"
    cp_db_names "$key" "$suffix" "$port"
  else
    echo "warn: no run key is known for $CP_ID (no test env file, claim key or recorded branch); no test database names" >&2
  fi
  exit "$CP_FINAL"
}
