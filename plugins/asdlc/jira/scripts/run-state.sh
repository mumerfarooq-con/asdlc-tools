#!/usr/bin/env bash
# Run registration, crash recovery and branch setup for /asdlc:jira-run. Run from the repo root;
# plans, claims and registrations live in ./plans. Called from inside a plan worktree
# (<MAIN>/.worktrees/<id>), it first moves to the main checkout <MAIN> (asdlc_home_from_plan_tree,
# worktree-lib.sh; 1.15.0): Claude Code keeps a session's directory after `cd <WT> && <cmd>`, and every
# subcommand, start-branch for the next plan included, must still act on <MAIN>'s plans/.
# Usage:
#   run-state.sh lock                          # register this session's run; prints its run id (a label)
#   run-state.sh unlock [<run-id>]             # release this session's plan claims and its registration
#   run-state.sh status                        # registered runs and plan claims (read-only)
#   run-state.sh force-unlock                  # HUMAN ONLY: clear a legacy lock and dead registrations
#   run-state.sh reset-executing               # every plan left executing -> approved, if unchanged and not claimed live
#   run-state.sh list                          # every plan: id, state, branch, pr
#   run-state.sh start-branch <plan> <summary> # create, or resume, the plan's feature branch in its worktree
#   run-state.sh tree-path <plan>              # read-only: the plan's worktree (where its branch is checked out)
#   run-state.sh tree-status <plan>            # read-only: git status --porcelain of the plan's worktree
#   run-state.sh main-status                   # read-only: the drift check's fingerprint of the main checkout
#   run-state.sh stage <plan> -- <path>...     # git add those paths in the plan's worktree (only there)
#   run-state.sh next-slice <plan>             # a WAITING plan whose slice PR is merged -> the next slice
#
# force-unlock is deliberately not a prefix of any other subcommand, so a permission rule
# like "run-state.sh unlock:*" can never pre-approve it.
#
# Runs and claims (parallel builds, D-P4). Several sessions may run /asdlc:jira-run in one checkout;
# what keeps them apart is the per-plan claim (plan-state.sh claim, plans/<ID>/.run.lock), not a
# repo-wide lock. A session is its long-lived claude process (session-lib.sh); identity is read from
# this script's own environment, never from arguments. claim-lib.sh defines and parses the records.
#   lock      registers the session's run in plans/.runs/<session id>/owner (the claim record format,
#             purpose "run") and excludes no other run of this version. The same session again is a
#             no-op; a resumed session (same id, recorded PID dead) takes its registration back. No
#             session (no live CLAUDE_PID and no claude ancestor) -> refused (2). It prints the run id,
#             the session's label (8 characters of the session id @ the short host name).
#   The version-2 sentinel. lock also makes plans/.jira-run.lock/ (the 1.12.x lock directory) holding
#             a file "version" that reads "version: 2", if it is absent, and never removes it, so a
#             1.12.x session's `mkdir` lock always fails with its usual "locked" message, whose holder
#             line says to update asdlc. The sentinel is built in a temp directory and renamed into
#             place, so it never exists half written. A plans/.jira-run.lock/ without that version file
#             is a legacy lock, held by an older run: lock refuses (17) and status reports it.
#   unlock    releases the calling session's own plan claims (plan-state.sh release, claimed "mine", or
#             its own claims from before a resume) and its registration; it never touches another
#             session's claim or registration, nor the sentinel. The optional run id must be this
#             session's (its current label, or the one its registration records; else refused, 2),
#             as the run lock's was.
#             It keeps a claim whose plan's status is executing (D1), printing "kept the claim on
#             <ID>: still executing (finish or reset it)": that claim keeps reset-executing off work not
#             committed, pushed or reviewed yet; finishing the plan, or this session's run-state.sh
#             reset-executing, releases it.
#             Before it releases a build claim it clears the test env file (test-env.sh clear),
#             never one whose run is a plan still executing. Order (D2): the run id is checked
#             first (a wrong one changes nothing); then this session's claims are released; only then
#             is a registration that is not this process's, or cannot be read, refused (2), so a
#             refusal never leaves claims held.
#   status   lists each registration (live, dead, other-host) and each plan claim with its holder.
#   force-unlock (human) removes a legacy lock and the registrations whose process is dead (same host),
#             and the sentinel only when no registration is left that may be live (then a later lock
#             makes it again); with a live run registered the sentinel stays.
#   reset-executing skips a plan another session claims live (reported "skipped", not a refusal); an
#             executing plan that is unclaimed or claimed dead is reset, and plan-state.sh
#             reset-executing releases the dead claim. A plan this session itself claims (the claim
#             unlock kept, D1) is reset too, and then its test env file is cleared (test-env.sh clear)
#             and the claim released, so it no longer counts as a build toward the review cap.
#             (plan-state.sh reset-executing <plan>, which implement-prd runs mid-build, keeps it.)
#   start-branch refuses (10) a plan another session claims live, before any git step. Since 1.15.0
#             each plan builds in its own worktree, so another session's build claim on a different
#             plan no longer stops it (exit 18 is retired).
#   next-slice refuses (10) a plan another session claims live, before Bitbucket is asked and again
#             just before the write.
#
# Plan worktrees (parallel builds, D-P1, D-P2, D-P12). start-branch runs in the main checkout <MAIN>
# (it refuses in a linked worktree, D-P6) and never switches or dirties it, except for the migration
# below. Each plan builds in its own git worktree <WT> = <MAIN>/.worktrees/<id>, where <id> is the
# plan's report id (plan-state.sh report-id: <KEY>, or <KEY>-s<k> on slice k > 1). Its stdout is:
#   line 1: the branch name
#   line 2: WORKTREE <absolute path of the tree the build works in>
#   line 3: LEGACY, only in legacy mode (below), where that tree is <MAIN> itself
# Progress and warnings go to stderr; a warning line starts "warn: ".
# - A plan whose header has no branch gets a new feature/<KEY>-<slug> (from slice 2 on,
#   feature/<KEY>-<slug>-s<k>): git fetch origin <TARGET_BRANCH> (into origin/<TARGET_BRANCH>), then
#   git worktree add --no-track -b <branch> <WT> origin/<TARGET_BRANCH>. The branch is recorded in the
#   plan before it is created, and the record is cleared again if git fails. The main checkout's
#   uncommitted changes don't matter: nothing is checked out there.
# - A plan that recorded a branch in an earlier, crashed run resumes on that branch, with its work:
#   in <WT> when <WT> has it checked out; re-added at <WT> when nothing has it (a worktree removed by
#   hand is first forgotten with git worktree prune); checked out in <WT> when <WT> holds another
#   branch with no uncommitted changes (12 when it has some: the dirty check runs in <WT>).
# - Migration (a plan started under 1.13 or 1.14, its branch checked out in <MAIN>): with uncommitted
#   changes in <MAIN> (tracked files outside plans/, prds/ and .worktrees/) it resumes in place, in
#   legacy mode (line 3; one build per checkout until it is committed); with none, <MAIN> is switched
#   to TARGET_BRANCH and <WT> is added for the branch.
# - An existing branch the plan didn't record is never reused or reset (13). A worktree is never
#   removed or reset: a <WT> path that is in the way, or the branch checked out in another worktree, is 20.
# - Before any git step: WORKTREE_LINKS is checked (asdlc_worktree_links_check in lib.sh: repo-relative,
#   untracked paths that exist in <MAIN>; never plans, prds, .asdlc, .git, .worktrees, an absolute path
#   or '..'; a bad one is 2). Each path is git-excluded as /<path> and linked into <WT> as a symbolic
#   link to <MAIN>/<path>, when <WT> is made and on every resume (an existing link is kept; anything
#   else at the path is left alone, with a warning).
# - /.worktrees/ is added to <git-common-dir>/info/exclude on first use, before any worktree is added,
#   so the main checkout's git status never lists the plan worktrees. A symlinked or tracked
#   .worktrees, or a symlinked <WT>, is refused (2).
# - A warning when root CLAUDE.md or ACCESS_RULES_PATH is in <MAIN> but not in <WT> (untracked, or not
#   on the branch): agents working in <WT> would not see it.
# tree-path <plan> prints the tree the plan's recorded branch is checked out in: <WT>, or <MAIN> plus a
# second line LEGACY for a legacy-mode plan. tree-status <plan> prints, for that tree, exactly
# git status --porcelain --untracked-files=no -- . ':(exclude)plans' ':(exclude)prds' (nothing when it
# is clean): the command the test baseline's clean-tree check runs, here on the plan's tree. Both are
# read-only (no prune, no add) and exit 1, with the reason, when the plan records no branch or no
# worktree has it (start-branch re-adds one), or it is checked out somewhere other than <WT> or <MAIN>.
# The recorded branch is checked first, by start-branch's rules (the plan file is editable): valid
# branch syntax, this ticket's feature/<KEY>-* branch, not TARGET_BRANCH, the -s<k> suffix from slice
# 2 on; else exit 2. So tree-path, tree-status and stage never take a plan to a tree it does not own
# (a plan edited to record `branch: main` gets 2, not <MAIN>).
# main-status (the drift check, D-P11) prints one fingerprint of the main checkout, always computed
# in <MAIN>, whatever the current directory (from any linked worktree too):
#   git status --porcelain --untracked-files=all -- . ':(exclude)plans' ':(exclude)prds' ':(exclude).worktrees'
#   diff sha256:<hex>        the sha256 of git diff --no-ext-diff --no-textconv --binary HEAD over the same pathspec
#   untracked sha256:<hex>   the sha256 of the untracked files' paths and contents (not ignored, same pathspec)
# So a new file, and a second edit to a file that was already dirty, both change it; an edit in
# plans/, prds/ or .worktrees/ does not. Read-only (git status takes no optional locks). Exit 1 when
# git fails (not a git checkout, for example): the caller never treats that as unchanged.
# implement-prd and jira-run record it at build start and compare after every executor, reviewer and
# tester; a difference stops the build.
# stage <plan> -- <path>... runs GIT_LITERAL_PATHSPECS=1 git -C <tree> add -- <path>... in the tree
# tree-path names (legacy mode: <MAIN>), so jira-run stages a build's files without a git -C rule.
# Each path must be repo-relative and clean: not empty, not absolute, no leading '-', no control
# character, no empty, '.' or '..' segment (so no trailing '/'), not under plans/, prds/, .asdlc/,
# .git/ or .worktrees/ (compared case-insensitively: macOS file systems usually are), and no file
# whose name starts .env (any case, at any depth: it may hold credentials). Each must exist in the tree as a file or a symbolic link (not a
# directory), or be a tracked file deleted there. Every path is checked before anything is staged.
# It prints "staged <n> path(s) in <tree>". Exit 2: no path, no "--", or a bad path (nothing
# staged); 1: the plan has no worktree now (as tree-path), or git add failed.
#
# next-slice (item 7, D-H9: a plan can be split into up to 3 sequential PR slices) moves a plan that
# is `waiting` (a slice's PR is open and later slices remain) back to `approved` for the next slice. It
# is the second of the only two scripted paths back to approved, the other being plan-state.sh
# reset-executing; both go through restore_approved in plan-lib.sh, a compare-and-set on the hash the
# human approved, so no approval is created here. It acts only when ALL hold, else the plan is untouched:
#   - the status is `waiting` and the approved part still hashes to the stored plan_hash (else exit 11);
#   - a later slice exists (else exit 2);
#   - Bitbucket REST (GET .../pullrequests/<id>) says the recorded PR is MERGED. Nothing else counts:
#     no token, a failed call, OPEN, DECLINED, SUPERSEDED, or a PR that is not this repo's all exit 19.
#     A merge is never inferred from git.
#   - the PR's source branch (.source.branch.name, from the same GET) equals the plan's recorded `branch` (else exit 19).
# --fixtures and --conf are refused (exit 2) unless ASDLC_TEST_FIXTURE_CHECK=1; see asdlc_refuse_test_modes in lib.sh.
# Then, in one write: it appends `- slice <k>: <pr url> merged` under Progress, sets slice to k+1,
# clears branch and pr, and sets status approved. start-branch then cuts a new branch from the target.
#
# Exit codes: 0 ok; 1 a git step failed (fetch, worktree add, checkout; start-branch clears a branch it recorded
# but could not create); 2 bad input or refused (lock and start-branch also refuse in a git worktree; lock and unlock
# with no session; unlock with another session's run id, or, after its claims are released, a registration that is not
# this process's; a bad WORKTREE_LINKS; a symlinked or tracked .worktrees); 10 lock: this session id's registration
# is held by another live process (the session was resumed twice);
# start-branch and next-slice: another session holds the plan's claim live (nothing written); 11 reset-executing refused
# some plan (its approved part changed); 12 start-branch: the plan's worktree has uncommitted changes on another branch;
# 13 the branch exists but this plan didn't record it; 14 the plan's recorded branch is gone;
# 15 the plan has logged progress but records no branch (the branch is gone or was cleared);
# 17 lock and status: an older asdlc run holds the repo lock (a legacy plans/.jira-run.lock without "version: 2");
# 18 retired in 1.15.0, no longer emitted (start-branch's one-build-per-checkout guard of 1.13.0 and 1.14.x);
# 20 start-branch: a worktree is in the way: <WT> exists but is not this plan's (not a worktree of this repository, or
#    a worktree while the plan records no branch, or while its branch must move there from the main checkout), or the
#    recorded branch is checked out in another worktree; a human removes or switches it (nothing written).
# tree-path and tree-status: 0 printed; 1 the plan has no worktree now (see above); 2 bad input, or a recorded
# branch that fails start-branch's rules.
# stage: 0 staged; 1 the plan has no worktree now, or git add failed; 2 no path, a bad one, or a bad recorded
# branch (nothing staged).
# main-status: 0 printed; 1 git failed; 2 usage.
# next-slice: 0 moved to the next slice; 2 refused (not waiting, no later slice, bad config); 10 claimed live by
# another session; 11 the approved part changed (re-stamp, re-approve); 16 no header block; 19 the merge is not confirmed.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
ASDLC_CONF_OPTIONAL=1 asdlc_init "$@"; set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
PS="$ASDLC_SHARED_SCRIPTS/plan-state.sh"
PLANS="./plans"
LOCK="$PLANS/.jira-run.lock"
RUNS="$PLANS/.runs"
. "$ASDLC_SHARED_SCRIPTS/plan-lib.sh"      # die, re_ok, compute_state, slice_info, restore_approved, the temp-file trap
. "$ASDLC_SHARED_SCRIPTS/claim-lib.sh"     # claim records: identity, state, guard, removal

die() { echo "$2" >&2; exit "$1"; }
plan_id() { local i; i="$("$PS" get "$1" ticket 2>/dev/null || true)"; echo "${i:-$(basename "$1" .plan.md)}"; }
now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }
owner_field() { [ -f "$LOCK/owner" ] && awk -v k="$1:" '$1==k {sub(/^[^:]*:[ \t]*/,""); print; exit}' "$LOCK/owner"; return 0; }

lock_holder() {  # one line describing the current holder
  local id started host age=""
  id="$(owner_field run_id)"; started="$(owner_field started)"; host="$(owner_field host)"
  if [ -z "$id" ]; then echo "held, with no owner record (an older version, or a crash while locking)"; return; fi
  local s; s="$(owner_field started_epoch)"
  if [ -n "$s" ]; then age=" ($(( ($(date +%s) - s) / 60 )) min ago)"; fi
  echo "held by run $id since $started$age on $host"
}

# ---- the version-2 sentinel and run registrations (see "Runs and claims" above) ----
lock_paths_ok() {
  [ ! -L "$PLANS" ] || die 2 "refusing: $PLANS is a symbolic link"
  if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && [ ! -d "$LOCK" ]; }; then
    die 2 "refusing: $LOCK is not a plain directory; a human can remove it"
  fi
  [ ! -L "$RUNS" ] || die 2 "refusing: $RUNS is a symbolic link"
}
lock_version2() { [ -f "$LOCK/version" ] && [ ! -L "$LOCK/version" ] && [ "$(cat "$LOCK/version" 2>/dev/null)" = "version: 2" ]; }
# Make the sentinel when it is absent: built whole in a temp directory, then renamed into place. A
# rename onto a directory that appeared meanwhile (another session's sentinel, or a 1.12.x lock) moves
# the temp directory inside it instead; that copy is removed and the existing directory decides.
# The owner file is for 1.12.x only: its "locked" message prints the run_id line.
sentinel_ensure() {
  local tmp nested
  [ ! -d "$LOCK" ] || return 0
  tmp="$PLANS/.jira-run.lock.new.$$.$RANDOM"
  mkdir "$tmp" || die 2 "could not create $tmp"
  printf 'version: 2\n' > "$tmp/version"
  { echo "run_id: of asdlc 1.13.0 or later (update the asdlc plugin to run /asdlc:jira-run here)"
    echo "started: $(now_iso)"; echo "host: $(claim_host)"; } > "$tmp/owner"
  mv "$tmp" "$LOCK" 2>/dev/null || true
  nested="$LOCK/${tmp##*/}"
  if [ -d "$nested" ] && [ ! -L "$nested" ]; then rm -rf "$nested"; fi
  rm -rf "$tmp"
  [ -d "$LOCK" ] || die 2 "could not create $LOCK"
}
# The registration paths of this session (claim_me first).
reg_paths() { CLAIM_KIND=run; CL_PARENT="$RUNS"; CL_DIR="$RUNS/$ME_SID"; CL_ID="$ME_SID"; }
# Register this session's run: mkdir, or the same session's again, or a resumed session's takeover.
register_run() {
  local n=0
  [ -d "$RUNS" ] || mkdir "$RUNS" 2>/dev/null || [ -d "$RUNS" ] || die 2 "could not create $RUNS"
  reg_paths
  while [ "$n" -lt 5 ]; do
    n=$((n + 1))
    if mkdir "$CL_DIR" 2>/dev/null; then claim_write run; return 0; fi
    claim_state
    case "$CL_STATE" in
      none) continue ;;
      mine) echo "this session's run is already registered" >&2; return 0 ;;
      resumable) if claim_takeover run; then echo "resumed this session's run registration" >&2; return 0; fi ;;
      dead) if claim_takeover run; then echo "took over a dead run registration from $CL_LABEL" >&2; return 0; fi ;;
      *) die 10 "this session's run is registered to another live process: $(claim_holder); a session resumed twice runs once — finish the other one" ;;
    esac
  done
  die 10 "could not register this session's run: its registration kept changing; run run-state.sh status"
}
# For status, through claim_each: "claim <ID> <purpose> <state> <label> <host>".
print_claim() {
  case "$CL_STATE" in
    unknown) if [ "$CL_MALFORMED" = 1 ]; then echo "claim $1 - unreadable unknown unknown"; else echo "claim $1 - being-written unknown unknown"; fi ;;
    resumable) echo "claim $1 ${CL_PURPOSE:--} dead $CL_LABEL $CL_HOST" ;;
    *) echo "claim $1 ${CL_PURPOSE:--} $CL_STATE $CL_LABEL $CL_HOST" ;;
  esac
}
# For unlock, through claim_each: this session's own claims (and its own from before a resume)
# only; plan-state.sh release checks the caller's identity again. A claim whose plan is still
# executing is kept (D1): it is what keeps another session's reset-executing off a build whose
# work is not committed, pushed or reviewed yet. A build claim's test env file is cleared before
# the claim goes, as jira-run's "Release the plan" does.
release_mine() {
  case "$CL_STATE" in mine|resumable) ;; *) return 0 ;; esac
  if ul_executing "$plan"; then
    echo "kept the claim on $1: still executing (finish or reset it)"
    return 0
  fi
  [ "$CL_PURPOSE" != build ] || ul_env_clear "$1"
  if "$PS" release "$plan"; then UL_DONE=1; else echo "warn: could not release the claim on $1" >&2; fi
}
ul_executing() { [ "$("$PS" get "$1" status 2>/dev/null || true)" = executing ]; }   # <plan path>
# The test env file of a build claim unlock releases (<ID>, the plan in $plan): test-env.sh clear
# <plan>, the Release implement-prd defines. It works on the tree the claim records (the plan's
# worktree; the current checkout for a claim that records none), removes the file only when it is
# that plan's run, and only when its run is this session's build or no live build's (it says whose it
# is otherwise, exit 10). So a file in the main checkout whose run is another plan, such as one this
# session still holds executing in legacy mode, is left.
ul_env_clear() {
  local te="$ASDLC_SHARED_SCRIPTS/test-env.sh" out rc=0
  out="$("$te" clear "$plan" 2>&1)" || rc=$?
  case "$rc:$out" in
    0:cleared*) printf '%s\n' "$out" ;;
    0:*) ;;
    *) echo "warn: did not clear the test env file for $1: $out" >&2 ;;
  esac
  return 0
}

# A branch name from config or a plan header: no leading '-' (git would read an option),
# and valid branch syntax.
check_branch_name() {  # <what> <name>
  case "$2" in ''|-*) die 2 "$1 '$(printf '%s' "$2" | tr -cd '[:print:]')' is not a usable branch name" ;; esac
  git check-ref-format --branch "$2" >/dev/null 2>&1 \
    || die 2 "$1 '$(printf '%s' "$2" | tr -cd '[:print:]')' is not a valid branch name"
}

# The plan file is editable, so a recorded branch is never trusted blindly (start-branch's resume, and
# tree_of_plan for tree-path, tree-status and stage): valid branch syntax, this ticket's own
# feature/<KEY>-* branch, never the target branch, and the slice suffix -s<k> from slice 2 on. Dies 2.
recorded_branch_ok() {  # <branch> <key> <slice suffix, empty on slice 1> <slice>
  check_branch_name "recorded branch" "$1"
  case "$1" in "feature/$2-"*) ;; *) die 2 "refusing: recorded branch '$1' is not a feature/$2-* branch" ;; esac
  [ "$1" != "$TARGET_BRANCH" ] || die 2 "refusing: recorded branch '$1' is the target branch"
  case "$1" in *"$3") ;; *) die 2 "refusing: recorded branch '$1' is not a slice $4 branch (it should end $3)" ;; esac
}
# The plan's slice (default 1) into slice, and its branch suffix into sfx (-s<k> from slice 2 on). Dies 2.
plan_slice() {
  slice="$("$PS" get "$plan" slice 2>/dev/null)" || die 2 "refusing: cannot read the slice of $plan (plan-state.sh get)"
  slice="${slice:-1}"
  [[ $slice =~ ^[1-9][0-9]{0,2}$ ]] || die 2 "refusing: the plan's slice '$(printf '%s' "$slice" | tr -cd '[:print:]')' is not a whole number"
  sfx=""; if [ "$slice" -gt 1 ]; then sfx="-s$slice"; fi
}

# The summary comes from the ticket: keep [a-z0-9-] only, so it can't add options or paths.
slugify() {
  local s
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-40)"
  s="${s%-}"
  printf '%s' "${s:-work}"
}

# ---- plan worktrees (start-branch, tree-path, tree-status; see "Plan worktrees" above) ----
# The plan argument: a path, or a bare id meaning ./plans/<id>.plan.md. Sets plan.
plan_arg() {
  case "$1" in
    */*|*.md) plan="$1" ;;
    *) [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
       plan="./plans/$1.plan.md" ;;
  esac
}
# MAIN: the main checkout's top level, symlinks resolved. From a linked worktree (tree-path and
# tree-status only; start-branch refuses there) it is that worktree's main checkout.
wt_main() {
  local top
  if asdlc_linked_worktree; then MAIN="$ASDLC_MAIN_CHECKOUT"; return 0; fi
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "refusing: the current directory is not in a git checkout"
  MAIN="$(cd "$top" && pwd -P)" || die 2 "refusing: cannot resolve $top"
}
# WT_ID and WT: the plan's report id (<KEY>, or <KEY>-s<k> on slice k > 1) and its worktree path.
wt_paths() {
  WT_ID="$("$PS" report-id "$plan" 2>&1)" || die 2 "refusing: plan-state.sh report-id failed: $(printf '%s' "$WT_ID" | head -n1 | tr -cd '[:print:]')"
  [[ $WT_ID =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 2 "refusing: the plan's report id '$(printf '%s' "$WT_ID" | tr -cd '[:print:]')' is not usable as a directory name"
  WT="$MAIN/.worktrees/$WT_ID"
}
# Where git has refs/heads/<branch> checked out: WT_AT is that worktree's path (symlinks resolved when
# its directory exists), empty when no worktree has it; WT_AT_GONE=1 when its directory is gone.
wt_where() {  # <branch>
  local list p r
  WT_AT=""; WT_AT_GONE=0
  list="$(asdlc_worktree_list "$MAIN")" || die 1 "could not list the worktrees of $MAIN (git worktree list)"
  while IFS=$'\t' read -r p r; do
    [ "$r" = "refs/heads/$1" ] || continue
    if [ -d "$p" ]; then WT_AT="$(cd "$p" && pwd -P)"; else WT_AT="$p"; WT_AT_GONE=1; fi
    return 0
  done <<EOF
$list
EOF
  return 0
}
# Whether git lists $WT as a worktree: WT_REG=1, with WT_REG_REF (its branch ref, or -) and WT_REG_GONE=1
# when its directory is gone.
wt_registered() {
  local list p r q
  WT_REG=0; WT_REG_REF=""; WT_REG_GONE=0
  list="$(asdlc_worktree_list "$MAIN")" || die 1 "could not list the worktrees of $MAIN (git worktree list)"
  while IFS=$'\t' read -r p r; do
    [ -n "$p" ] || continue
    if [ -d "$p" ]; then q="$(cd "$p" && pwd -P)"; else q="$p"; fi
    [ "$q" = "$WT" ] || continue
    WT_REG=1; WT_REG_REF="$r"; [ -d "$p" ] || WT_REG_GONE=1
    return 0
  done <<EOF
$list
EOF
  return 0
}
# git worktree prune forgets only worktrees whose directory is gone (a human removed it by hand).
wt_prune() { git -C "$MAIN" worktree prune || die 1 "could not prune the removed worktrees (git worktree prune)"; }
# Read-only checks on <MAIN>/.worktrees and <WT>, before any write.
wt_dir_ok() {
  local d="$MAIN/.worktrees"
  [ ! -L "$d" ] || die 2 "refusing: $d is a symbolic link"
  [ ! -e "$d" ] || [ -d "$d" ] || die 2 "refusing: $d is not a directory"
  [ -z "$(git -C "$MAIN" ls-files -- ':(literal).worktrees' 2>/dev/null)" ] \
    || die 2 "refusing: .worktrees holds files tracked by git; plan worktrees need that directory for themselves"
  [ ! -L "$WT" ] || die 2 "refusing: $WT is a symbolic link"
}
# One line in <git-common-dir>/info/exclude, once (one exclude file serves every worktree).
wt_exclude_add() {  # <line>
  local c info ex
  c="$(git -C "$MAIN" rev-parse --git-common-dir 2>/dev/null)" || die 2 "refusing: cannot find the git directory of $MAIN"
  case "$c" in /*) ;; *) c="$MAIN/$c" ;; esac
  info="$c/info"; ex="$info/exclude"
  [ ! -L "$info" ] || die 2 "refusing: $info is a symbolic link"
  [ -d "$info" ] || mkdir "$info" || die 2 "could not create $info"
  [ ! -L "$ex" ] || die 2 "refusing: $ex is a symbolic link"
  [ ! -e "$ex" ] || [ -f "$ex" ] || die 2 "refusing: $ex is not a regular file"
  if [ -f "$ex" ] && grep -qxF -- "$1" "$ex"; then return 0; fi
  if [ -s "$ex" ] && [ -n "$(tail -c1 "$ex")" ]; then printf '\n' >> "$ex"; fi
  printf '%s\n' "$1" >> "$ex"
}
# <MAIN>/.worktrees exists and /.worktrees/ is git-excluded: written before any worktree is added.
wt_dir_make() {
  wt_exclude_add "/.worktrees/"
  [ -d "$MAIN/.worktrees" ] || mkdir "$MAIN/.worktrees" 2>/dev/null || [ -d "$MAIN/.worktrees" ] \
    || die 2 "could not create $MAIN/.worktrees"
}
# One WORKTREE_LINKS path into <WT>: an absolute symbolic link to <MAIN>/<path>. A link to that target
# already there is kept; anything else at the path, or a symbolic link or file among its parents in
# <WT> (a tracked link could lead outside the worktree), is left alone with a warning.
wt_link_one() {  # <path>
  local rel="$1" dst="$WT/$1" cur="$WT" rest seg
  rest=""; case "$rel" in */*) rest="${rel%/*}" ;; esac
  while [ -n "$rest" ]; do
    seg="${rest%%/*}"
    if [ "$seg" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
    cur="$cur/$seg"
    if [ -L "$cur" ] || { [ -e "$cur" ] && [ ! -d "$cur" ]; }; then
      echo "warn: WORKTREE_LINKS: $rel not linked into $WT: $cur is a symbolic link or a file" >&2; return 0
    fi
  done
  if [ -L "$dst" ]; then
    [ "$(readlink "$dst")" = "$MAIN/$rel" ] || echo "warn: WORKTREE_LINKS: $dst is a link to something else; left alone" >&2
    return 0
  fi
  if [ -e "$dst" ]; then echo "warn: WORKTREE_LINKS: $rel already exists in $WT; not linked" >&2; return 0; fi
  if mkdir -p "${dst%/*}" && ln -s "$MAIN/$rel" "$dst"; then return 0; fi
  echo "warn: WORKTREE_LINKS: could not link $rel into $WT" >&2
}
# Every WORKTREE_LINKS path (checked into WT_LINKS before any git step): git-excluded as /<path> (a
# symbolic link never matches a dir/ pattern of .gitignore, and git add must not commit it), then linked.
wt_links_make() {
  local rel
  [ -n "$WT_LINKS" ] || return 0
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    wt_exclude_add "/$rel"
    wt_link_one "$rel"
  done <<EOF
$WT_LINKS
EOF
}
# Root CLAUDE.md and ACCESS_RULES_PATH: in the main checkout but not in <WT> (untracked, or not on the
# branch) means agents working in <WT> don't see them. A warning only.
wt_context_warn() {
  local f
  for f in CLAUDE.md "$ACCESS_RULES_PATH"; do
    case "$f" in ''|/*|*..*) continue ;; esac
    if { [ -e "$MAIN/$f" ] || [ -L "$MAIN/$f" ]; } && [ ! -e "$WT/$f" ] && [ ! -L "$WT/$f" ]; then
      echo "warn: $f is in the main checkout but not in the plan worktree $WT (untracked, or not on its branch): agents working there will not see it. Commit and push it, or add it to WORKTREE_LINKS" >&2
    fi
  done
}
# The tree the plan in $plan builds in, for tree-path, tree-status and stage: tp_tree is <WT>, or
# <MAIN> with tp_legacy=1 for a legacy-mode plan. Read-only (no prune, no add). Dies 1 when the plan
# records no branch, no worktree has it, its worktree was removed, or it is checked out elsewhere;
# 2 when the plan is missing or unreadable, or its recorded branch fails start-branch's rules
# (recorded_branch_ok), checked before any worktree is looked up.
tree_of_plan() {
  local key
  [ -f "$plan" ] || die 2 "no such plan: $plan"
  wt_main; wt_paths
  tp_branch="$("$PS" get "$plan" branch 2>/dev/null)" || die 2 "refusing: cannot read the branch of $plan (plan-state.sh get)"
  [ -n "$tp_branch" ] || die 1 "$plan records no branch, so it has no worktree yet (run-state.sh start-branch makes one)"
  key="$("$PS" get "$plan" ticket 2>/dev/null)" || die 2 "refusing: cannot read the ticket of $plan (plan-state.sh get)"
  plan_slice
  recorded_branch_ok "$tp_branch" "$key" "$sfx" "$slice"
  wt_where "$tp_branch"
  tp_legacy=""
  if [ -z "$WT_AT" ]; then
    die 1 "'$tp_branch' is not checked out in any worktree; run-state.sh start-branch re-adds $WT"
  elif [ "$WT_AT_GONE" = 1 ]; then
    die 1 "the worktree of '$tp_branch' ($WT_AT) was removed; run-state.sh start-branch re-adds it"
  elif [ "$WT_AT" = "$WT" ]; then tp_tree="$WT"
  elif [ "$WT_AT" = "$MAIN" ]; then tp_tree="$MAIN"; tp_legacy=1
  else die 1 "'$tp_branch' is checked out in $WT_AT, not in the plan's worktree $WT"
  fi
}
# One path for stage, checked as text first (stage_path_ok), then against the tree (stage_path_in):
# repo-relative, clean (no empty, . or .. segment, so no trailing / either), no leading '-', no
# control character, not under plans, prds, .asdlc, .git or .worktrees, and no .env* file. Both deny
# rules ignore case (Plans/x or .ENV.local on a case-insensitive file system is the same file).
stage_path_ok() {  # <path>; prints why it is refused, returns 1
  local p="$1" rest seg first=1 base
  case "$p" in
    '') echo "an empty path"; return 1 ;;
    /*) echo "an absolute path"; return 1 ;;
    -*) echo "a path starting with '-'"; return 1 ;;
  esac
  if has_eol "$p" || ! re_ok "$p" '^[^[:cntrl:]]+$'; then echo "a control character"; return 1; fi
  rest="$p/"
  while [ -n "$rest" ]; do
    seg="${rest%%/*}"; rest="${rest#*/}"
    case "$seg" in
      ''|.|..) echo "an empty, '.' or '..' segment"; return 1 ;;
    esac
    if [ "$first" = 1 ]; then
      case "$(printf '%s' "$seg" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in
        plans|prds|.asdlc|.git|.worktrees) echo "a path under $seg/ (never staged)"; return 1 ;;
      esac
      first=0
    fi
  done
  base="$(printf '%s' "${p##*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  case "$base" in .env*) echo "a .env file (never staged: it may hold credentials)"; return 1 ;; esac
  return 0
}
stage_path_in() {  # <tree> <path>: it exists there (a file or a symbolic link, not a directory) or is a tracked deletion
  local t="$1" p="$2"
  if [ -L "$t/$p" ]; then return 0; fi
  if [ -d "$t/$p" ]; then echo "a directory (name its files)"; return 1; fi
  if [ -e "$t/$p" ]; then return 0; fi
  if GIT_LITERAL_PATHSPECS=1 git -C "$t" ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then return 0; fi
  echo "not in $t, and not a tracked file deleted there"; return 1
}

# The output of start-branch (see "Plan worktrees" above).
wt_print() {  # <branch> <tree> [legacy]
  printf '%s\nWORKTREE %s\n' "$1" "$2"
  if [ -n "${3:-}" ]; then echo "LEGACY"; fi
}
# After the worktree exists: links, the context warning, then the output.
wt_done() {  # <branch> <message>
  wt_links_make; wt_context_warn
  echo "$2" >&2
  wt_print "$1" "$WT"
  exit 0
}

# An MCP capture request left by a crashed run is dead after its expires_epoch. Each request has a
# directory (slot) of its own, named by the session that opened it: plans/<KEY>/.mcp/<session>/,
# plans/.mcp/search/<session>/, plans/.mcp/bb/pr-<id>@<session>/ and
# plans/.mcp/bb/open-<branch slug>@<session>/. Each slot is swept by its own request, never by a
# neighbour's; a slot with no readable request goes after 10 minutes. Best effort, never fatal, and
# never through a symbolic link (plans, plans/<KEY>, .mcp, the kind's directory or a slot). The empty
# directories above the slots are removed with rmdir, which only ever removes an empty one; another
# session's mkdir -p that races it is retried by mcp_request_open, so no request is lost.
sweep_one() {  # <dir>: remove it if its request.json expired (or it has none and is 10 minutes old)
  local d="$1" f="$1/request.json" exp="" now; now="$(date +%s)"
  if [ -L "$d" ] || [ ! -d "$d" ]; then return 0; fi
  if [ -f "$f" ] && [ ! -L "$f" ]; then exp="$(jq -r '.expires_epoch // empty | tostring' "$f" 2>/dev/null || true)"; fi
  if [[ $exp =~ ^[0-9]+$ ]]; then
    if [ "$exp" -le "$now" ]; then rm -rf "$d" || true; fi
  elif [ -n "$(find "$d" -maxdepth 0 -mmin +10 2>/dev/null || true)" ]; then
    rm -rf "$d" || true
  fi
  return 0
}
# Older layouts: before 1.13.0 a search or bb request sat in the kind's directory itself
# (plans/.mcp/search/request.json, plans/.mcp/bb/request.json), and before 1.15.0 a ticket request sat
# in plans/<KEY>/.mcp/request.json and a bb slot had no @<session> suffix (plans/.mcp/bb/pr-<id>/, a
# slot like any other to the sweep). Those files are swept by the same rule, without touching the
# slots next to them: an expired request (or, with none readable, files untouched for 10 minutes)
# takes its captures and temp files with it. The capture hook and the scripts no longer read them.
sweep_legacy() {  # <kind dir>
  local d="$1" f="$1/request.json" exp="" now dead=0; now="$(date +%s)"
  if [ -L "$d" ] || [ ! -d "$d" ]; then return 0; fi
  if [ -f "$f" ] && [ ! -L "$f" ]; then exp="$(jq -r '.expires_epoch // empty | tostring' "$f" 2>/dev/null || true)"; fi
  if [[ $exp =~ ^[0-9]+$ ]]; then
    if [ "$exp" -le "$now" ]; then dead=1; fi
  elif [ -z "$(find "$d" -mindepth 1 -maxdepth 1 \( -name request.json -o -name 'cap-*.json' -o -name '.cap.*' -o -name '.request.*' \) -mmin -10 2>/dev/null || true)" ]; then
    dead=1
  fi
  if [ "$dead" = 1 ]; then rm -rf "$d"/request.json "$d"/cap-*.json "$d"/.cap.* "$d"/.request.* || true; fi
  return 0
}
sweep_mcp() {
  local d k s
  if [ -L "$PLANS" ]; then return 0; fi
  for d in "$PLANS"/*/.mcp; do
    if [ -L "${d%/.mcp}" ] || [ -L "$d" ] || [ ! -d "$d" ]; then continue; fi
    sweep_legacy "$d"                               # 1.13.0 and 1.14.x: plans/<KEY>/.mcp/request.json
    for s in "$d"/*; do sweep_one "$s"; done        # one slot per session
    rmdir "$d" 2>/dev/null || true                  # only when nothing live is left in it
  done
  d="$PLANS/.mcp"
  if [ ! -L "$d" ] && [ -d "$d" ]; then
    for k in search bb; do
      if [ -L "$d/$k" ] || [ ! -d "$d/$k" ]; then continue; fi
      sweep_legacy "$d/$k"
      for s in "$d/$k"/*; do sweep_one "$s"; done   # one slot per session (search), per PR or branch (bb)
      rmdir "$d/$k" 2>/dev/null || true             # only when nothing live is left in it
    done
    rmdir "$d" 2>/dev/null || true
  fi
  return 0
}

cmd="${1:?usage: run-state.sh <lock|unlock|status|force-unlock|reset-executing|list|start-branch|tree-path|tree-status|main-status|stage|next-slice> ...}"
case "$cmd" in
  lock)
    asdlc_refuse_worktree "run-state.sh lock"
    claim_me || die 2 "refusing: no Claude Code session found (no live CLAUDE_PID and no claude ancestor process); a run is registered to its session"
    HAVE_ME=1
    mkdir -p "$PLANS"
    lock_paths_ok
    sentinel_ensure
    lock_version2 || die 17 "an older asdlc run holds the repo lock ($LOCK: $(lock_holder)); finish it or have a human run run-state.sh force-unlock; then update asdlc in every session"
    register_run
    sweep_mcp
    echo "$ME_LABEL"
    ;;
  unlock)
    [ "$#" -le 2 ] || die 2 "usage: run-state.sh unlock [<run-id>]"
    want="${2-}"
    claim_me || die 2 "refusing: no Claude Code session found (no live CLAUDE_PID and no claude ancestor process); unlock releases only the calling session's run"
    HAVE_ME=1
    # The run id is checked first, against a registration that can be read (read only): a wrong
    # one changes nothing. A registration that cannot be read, or is not this process's, is
    # refused only after this session's own claims are released (D2), so a refused unlock never
    # leaves claims held.
    reg_paths
    if [ -L "$PLANS" ] || [ -L "$RUNS" ] || [ -L "$CL_DIR" ] || { [ -e "$CL_DIR" ] && [ ! -d "$CL_DIR" ]; }; then
      reg_state=odd
    else
      claim_state; reg_state="$CL_STATE"
    fi
    # The label lock printed is accepted too: it carries the host name, which may have changed since.
    case "$reg_state" in
      none|odd|live|other-host|unknown) ;;
      *) if [ -n "$want" ] && [ "$want" != "$ME_LABEL" ] && [ "$want" != "$CL_LABEL" ]; then
           die 2 "refusing: run $want is not this session's run ($ME_LABEL)"
         fi ;;
    esac
    UL_DONE=0
    claim_each release_mine "$PLANS"
    lock_paths_ok
    reg_paths; claim_state
    case "$CL_STATE" in
      live|other-host|unknown) die 2 "refusing: this session's run registration belongs to $(claim_holder), not to this process" ;;
    esac
    case "$CL_STATE" in
      mine) claim_remove; UL_DONE=1 ;;
      resumable|dead) if claim_reap; then UL_DONE=1; fi ;;
    esac
    rmdir "$RUNS" 2>/dev/null || true
    sweep_mcp
    if [ "$UL_DONE" = 1 ]; then echo "unlocked (run $ME_LABEL)"; else echo "not locked"; fi
    ;;
  status)
    HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
    lock_paths_ok
    st_rc=0; st_n=0
    if [ -d "$LOCK" ] && ! lock_version2; then
      echo "legacy lock: an older asdlc run holds $LOCK: $(lock_holder); finish it or have a human run run-state.sh force-unlock"
      st_rc=17
    fi
    CLAIM_KIND=run
    for d in "$RUNS"/*; do
      [ -d "$d" ] && [ ! -L "$d" ] || continue
      CL_PARENT="$RUNS"; CL_DIR="$d"; CL_ID="${d##*/}"
      claim_state; st_n=$((st_n + 1))
      case "$CL_STATE" in
        mine) echo "run $CL_LABEL live (this session) since $R_SINCE" ;;
        live) echo "run $CL_LABEL live since $R_SINCE" ;;
        dead|resumable) echo "run $CL_LABEL dead since ${R_SINCE:-unknown} (a human can clear it with run-state.sh force-unlock)" ;;
        other-host) echo "run $CL_LABEL on another host ($CL_HOST) since $R_SINCE" ;;
        *) if [ "$CL_MALFORMED" = 1 ]; then echo "run ${CL_ID} has an owner record this asdlc cannot read (a human can remove $CL_DIR)"; else echo "run ${CL_ID} being registered"; fi ;;
      esac
    done
    st_claims="$(claim_each print_claim "$PLANS")"
    [ -z "$st_claims" ] || { printf '%s\n' "$st_claims"; st_n=$((st_n + 1)); }
    if [ "$st_n" -eq 0 ] && [ "$st_rc" -eq 0 ]; then echo "no run registered, no plan claimed"; fi
    exit "$st_rc"
    ;;
  force-unlock)
    # Human only: never pre-approved by any command (tests/jira/test-hygiene.sh pins it).
    [ "$#" -eq 1 ] || die 2 "usage: run-state.sh force-unlock"
    HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
    lock_paths_ok
    fu_did=0
    if [ -d "$LOCK" ] && ! lock_version2; then
      echo "removing a legacy lock $(lock_holder)"
      rm -f "$LOCK/owner"; rmdir "$LOCK" 2>/dev/null || die 2 "could not remove $LOCK (unexpected files inside?)"
      fu_did=1
    fi
    fu_live=0
    CLAIM_KIND=run
    for d in "$RUNS"/*; do
      [ -d "$d" ] && [ ! -L "$d" ] || continue
      CL_PARENT="$RUNS"; CL_DIR="$d"; CL_ID="${d##*/}"
      claim_state
      case "$CL_STATE" in
        dead|resumable)
          if claim_reap; then echo "removed a dead run registration: $CL_LABEL"; fu_did=1; else fu_live=$((fu_live + 1)); fi ;;
        none) ;;
        *) fu_live=$((fu_live + 1)) ;;
      esac
    done
    rmdir "$RUNS" 2>/dev/null || true
    if [ -d "$LOCK" ]; then
      if [ "$fu_live" -gt 0 ]; then
        echo "kept the version-2 sentinel $LOCK: $fu_live run(s) still registered (live, on another host, or being registered)"
      else
        rm -f "$LOCK/version" "$LOCK/owner"; rmdir "$LOCK" 2>/dev/null || die 2 "could not remove $LOCK (unexpected files inside?)"
        # A run that registered meanwhile gets its sentinel back.
        for d in "$RUNS"/*; do [ -d "$d" ] && { sentinel_ensure; break; }; done
        if [ -d "$LOCK" ]; then echo "kept the version-2 sentinel $LOCK: a run registered meanwhile"; else echo "removed the version-2 sentinel $LOCK (no run is registered)"; fi
        fu_did=1
      fi
    fi
    [ "$fu_did" = 1 ] || echo "not locked"
    ;;
  reset-executing)
    refused=0; n=0
    for p in "$PLANS"/*.plan.md; do
      [ -e "$p" ] || continue
      st="$("$PS" check "$p" 2>/dev/null || true)"
      if [ "$st" = "EDITED" ] && [ "$("$PS" get "$p" status 2>/dev/null || true)" = "executing" ]; then
        n=$((n + 1)); refused=$((refused + 1))
        echo "$(plan_id "$p"): executing but EDITED — delete the extra progress line or fix the plan, then re-approve"
        continue
      fi
      [ "$st" = "EXECUTING" ] || continue
      n=$((n + 1)); id="$(plan_id "$p")"
      rc=0; rx="$("$PS" reset-executing "$p" 2>&1)" || rc=$?
      case "$rc" in
        0)  echo "reset $id: executing -> approved"
            # plan-state.sh released a crashed run's dead claim on it: say so.
            rx="$(printf '%s\n' "$rx" | grep '^released a dead claim' || true)"
            [ -z "$rx" ] || echo "$id: $rx"
            # This session's own claim (the one unlock kept while the plan was executing, D1): clear
            # its test env file, then release it, so the reset plan is no build of this session's any
            # more (the review cap counts build claims).
            if [ "$("$PS" claimed "$p" 2>/dev/null || true)" = mine ]; then
              plan="$p"; ul_env_clear "$id"
              if "$PS" release "$p" >/dev/null; then echo "$id: released this session's claim"
              else echo "warn: could not release this session's claim on $id" >&2; fi
            fi ;;
        10) echo "skipped $id: another session holds its claim live — $(printf '%s' "$rx" | head -n1 | tr -cd '[:print:]')" ;;
        11) echo "$id: its approved part changed during the crashed run — re-stamp and have a human re-approve"; refused=$((refused + 1)) ;;
        *)  echo "$id: reset-executing failed (exit $rc)"; refused=$((refused + 1)) ;;
      esac
    done
    [ "$n" -gt 0 ] || echo "no plan is executing"
    [ "$refused" -eq 0 ] || exit 11
    ;;
  list)
    dash() { if [ -n "$1" ]; then printf '%s' "$1"; else printf -- '-'; fi; }
    { printf 'PLAN\tSTATE\tBRANCH\tPR\n'
      for p in "$PLANS"/*.plan.md; do
        [ -e "$p" ] || continue
        st="$("$PS" check "$p" 2>/dev/null || true)"
        if [ "$st" = "EDITED" ] && [ "$("$PS" get "$p" status 2>/dev/null || true)" = "executing" ]; then st="EDITED (executing)"; fi
        printf '%s\t%s\t%s\t%s\n' "$(plan_id "$p")" "$st" \
          "$(dash "$("$PS" get "$p" branch 2>/dev/null || true)")" "$(dash "$("$PS" get "$p" pr 2>/dev/null || true)")"
      done; } | { command -v column >/dev/null && column -t -s "$(printf '\t')" || cat; }
    ;;
  start-branch)
    asdlc_refuse_worktree "run-state.sh start-branch"
    [ "$#" -ge 2 ] || die 2 "usage: run-state.sh start-branch <plan> <summary>"
    plan_arg "$2"; summary="${3-}"
    [ "$("$PS" check "$plan" 2>/dev/null || true)" = "RUNNABLE" ] \
      || die 2 "refusing: $plan is not RUNNABLE ($("$PS" check "$plan" 2>/dev/null || true))"
    # Another session's live claim on this plan: 10, before any git step. (Exit 18, the one-build-per-
    # checkout guard of 1.13.0 and 1.14.x, is retired: each plan builds in its own worktree.)
    claim_guard
    key="$("$PS" get "$plan" ticket)"
    recorded="$("$PS" get "$plan" branch)"
    plan_slice
    wt_main; wt_paths; wt_dir_ok
    WT_LINKS="$(asdlc_worktree_links_check "$MAIN")" \
      || die 2 "refusing: fix WORKTREE_LINKS in ${ASDLC_CONF_FILE:-.asdlc/jira.conf} (above); nothing was changed"

    if [ -n "$recorded" ]; then
      # Resume: an earlier run of this plan created the branch, then crashed.
      recorded_branch_ok "$recorded" "$key" "$sfx" "$slice"
      git show-ref --verify --quiet "refs/heads/$recorded" \
        || die 14 "$plan recorded branch '$recorded', but it no longer exists — re-stamp and re-approve the plan to start fresh"
      wt_where "$recorded"
      if [ "$WT_AT_GONE" = 1 ]; then wt_prune; wt_where "$recorded"; fi
      if [ -n "$WT_AT" ] && [ "$WT_AT" = "$WT" ]; then
        wt_dir_make
        wt_done "$recorded" "resuming $recorded in $WT (left by an earlier run of this plan)"
      fi
      if [ -n "$WT_AT" ] && [ "$WT_AT" = "$MAIN" ]; then
        # Started under 1.13 or 1.14, in the main checkout. With uncommitted work there it resumes in
        # place (legacy mode); clean, the branch moves into the plan's worktree.
        if [ -n "$(git -C "$MAIN" status --porcelain --untracked-files=no -- . ':(exclude)plans' ':(exclude)prds' ':(exclude).worktrees')" ]; then
          echo "legacy mode: resuming $recorded in the main checkout, where an earlier asdlc version started it and left uncommitted work; this build runs there, so let it finish before starting other builds in this checkout" >&2
          wt_print "$recorded" "$MAIN" legacy
          exit 0
        fi
        wt_registered
        [ "$WT_REG" = 0 ] && [ ! -e "$WT" ] \
          || die 20 "$WT already exists, so '$recorded' cannot move out of the main checkout into it; remove it (git worktree remove, after checking it holds nothing you need) and run again. start-branch never removes a worktree"
        check_branch_name "TARGET_BRANCH" "$TARGET_BRANCH"
        wt_dir_make
        if ! git -C "$MAIN" checkout --quiet "$TARGET_BRANCH"; then
          # git refuses when another worktree has the branch: say which one. awk reads to the end (no
          # early exit): under pipefail a long list would otherwise fail git and drop the answer.
          other="$(asdlc_worktree_list "$MAIN" | awk -F '\t' -v ref="refs/heads/$TARGET_BRANCH" 'NR>1 && !found && $2==ref {print $1; found=1}')" || other=""
          if [ -n "$other" ]; then
            die 1 "could not check out $TARGET_BRANCH in the main checkout to move '$recorded' into its worktree: $TARGET_BRANCH is checked out in the worktree $other; switch that worktree to another branch or remove it"
          fi
          die 1 "could not check out $TARGET_BRANCH in the main checkout to move '$recorded' into its worktree"
        fi
        if ! git -C "$MAIN" worktree add --quiet "$WT" "$recorded"; then
          git -C "$MAIN" checkout --quiet "$recorded" || true
          die 1 "could not add the worktree $WT for '$recorded'; the main checkout is back on '$recorded'"
        fi
        wt_done "$recorded" "resuming $recorded: moved it out of the main checkout into the plan worktree $WT; the main checkout is now on $TARGET_BRANCH"
      fi
      [ -z "$WT_AT" ] || die 20 "'$recorded' is checked out in another worktree, $WT_AT, not in the plan's worktree $WT; remove that worktree (or switch it to another branch) and run again. start-branch never removes a worktree"
      # Checked out nowhere: the plan's worktree holds another branch, or was removed.
      wt_registered
      if [ "$WT_REG_GONE" = 1 ]; then wt_prune; wt_registered; fi
      if [ "$WT_REG" = 1 ]; then
        current="${WT_REG_REF#refs/heads/}"; [ "$current" != "-" ] || current="detached HEAD"
        [ -z "$(git -C "$WT" status --porcelain --untracked-files=no)" ] \
          || die 12 "uncommitted changes on '$current' in $WT — commit or stash them before resuming '$recorded'"
        git -C "$WT" checkout --quiet "$recorded" || die 1 "could not check out '$recorded' in $WT"
        wt_dir_make
        wt_done "$recorded" "resuming $recorded in $WT (left by an earlier run of this plan)"
      fi
      [ ! -e "$WT" ] || die 20 "$WT exists but is not a git worktree of this repository; move it away and run again"
      wt_dir_make
      git -C "$MAIN" worktree add --quiet "$WT" "$recorded" || die 1 "could not add the worktree $WT for '$recorded'"
      wt_done "$recorded" "resuming $recorded: re-added its worktree $WT (it had been removed)"
    fi

    # A plan with no branch but a non-empty log ran on a branch that is gone or was cleared.
    # Starting a fresh branch would let the old log claim work that isn't on it.
    # An earlier slice's log, up to its "- slice <k>: <pr> merged" line, belongs to a merged branch.
    logged="$(awk '
      f==0 && /^[ \t]*<!--[ \t]*asdlc:progress[ \t]*-->[ \t\r]*$/ {f=1; next}
      f==1 && /^- slice [0-9]+: .* merged[ \t\r]*$/ {n=0; next}
      f==1 && $0 !~ /^[ \t\r]*$/ && $0 !~ /^## Progress[ \t\r]*$/ {n++}
      END {print n+0}' "$plan")"
    [ "$logged" -eq 0 ] || die 15 "$plan logged progress on a branch that is gone or was cleared — re-stamp and re-approve it"
    check_branch_name "TARGET_BRANCH" "$TARGET_BRANCH"
    branch="feature/$key-$(slugify "$summary")$sfx"
    check_branch_name "branch" "$branch"
    if git show-ref --verify --quiet "refs/heads/$branch"; then
      die 13 "branch '$branch' already exists but $plan didn't record it — delete or rename that branch, or set the plan's branch: field to it to resume there"
    fi
    wt_registered
    if [ "$WT_REG_GONE" = 1 ]; then wt_prune; wt_registered; fi
    [ "$WT_REG" = 0 ] && [ ! -e "$WT" ] \
      || die 20 "$WT already exists but $plan records no branch (left by an earlier run?); remove it (git worktree remove, after checking it holds nothing you need) and run again. start-branch never removes a worktree"
    # The new branch starts from the target branch as origin has it now (D-P12); the main checkout's
    # own branches and working tree are never touched. Another session fetching at the same moment
    # holds the ref lock briefly, so up to three attempts (no wait between them).
    sb_try=0
    until git -C "$MAIN" fetch --quiet origin "+refs/heads/$TARGET_BRANCH:refs/remotes/origin/$TARGET_BRANCH"; do
      sb_try=$((sb_try + 1))
      [ "$sb_try" -lt 3 ] || die 1 "could not fetch $TARGET_BRANCH from origin"
    done
    git -C "$MAIN" rev-parse --verify --quiet "refs/remotes/origin/$TARGET_BRANCH^{commit}" >/dev/null \
      || die 1 "origin/$TARGET_BRANCH is not a commit after the fetch"
    wt_dir_make
    # Record first: a crash between the two steps leaves a recorded-but-missing branch (exit 14,
    # re-stamp), never an unrecorded one that blocks forever (exit 13).
    "$PS" set "$plan" branch "$branch" >/dev/null
    if ! git -C "$MAIN" worktree add --quiet --no-track -b "$branch" "$WT" "refs/remotes/origin/$TARGET_BRANCH"; then
      "$PS" set "$plan" branch "" >/dev/null || true
      die 1 "could not create branch '$branch' in the worktree $WT"
    fi
    wt_done "$branch" "created $branch from origin/$TARGET_BRANCH in $WT"
    ;;
  tree-path|tree-status)
    # Read-only: never prunes, adds or switches anything.
    [ "$#" -eq 2 ] || die 2 "usage: run-state.sh $cmd <plan>"
    plan_arg "$2"
    tree_of_plan
    if [ "$cmd" = tree-path ]; then
      echo "$tp_tree"
      if [ -n "$tp_legacy" ]; then echo "LEGACY"; fi
    else
      git -C "$tp_tree" status --porcelain --untracked-files=no -- . ':(exclude)plans' ':(exclude)prds' \
        || die 1 "git status failed in $tp_tree"
    fi
    ;;
  main-status)
    # Read-only: the drift check's fingerprint of the main checkout (see "main-status" above).
    [ "$#" -eq 1 ] || die 2 "usage: run-state.sh main-status"
    wt_main
    ms_spec=(. ':(exclude)plans' ':(exclude)prds' ':(exclude).worktrees')
    git --no-optional-locks -C "$MAIN" status --porcelain --untracked-files=all -- "${ms_spec[@]}" \
      || die 1 "git status failed in $MAIN"
    ms_base=HEAD
    git -C "$MAIN" rev-parse --verify --quiet HEAD >/dev/null || ms_base="$(git -C "$MAIN" hash-object -t tree /dev/null)"
    ms_d="$(git --no-optional-locks -C "$MAIN" diff --no-ext-diff --no-textconv --binary "$ms_base" -- "${ms_spec[@]}" | sha)" \
      || die 1 "git diff failed in $MAIN"
    ms_u="$(git -C "$MAIN" ls-files -z --others --exclude-standard -- "${ms_spec[@]}" | while IFS= read -r -d '' f; do
        printf '%s\0' "$f"
        if [ -L "$MAIN/$f" ]; then printf 'L%s' "$(readlink "$MAIN/$f")"
        elif [ -f "$MAIN/$f" ]; then printf 'F%s\0' "$(wc -c < "$MAIN/$f" | tr -d ' ')"; cat "$MAIN/$f"
        else printf 'O'; fi
        printf '\0'
      done | sha)" || die 1 "git ls-files failed in $MAIN"
    printf 'diff sha256:%s\nuntracked sha256:%s\n' "$ms_d" "$ms_u"
    ;;
  stage)
    # git add of the named paths in the plan's tree (its worktree; the main checkout in legacy mode),
    # so a build never stages in the wrong tree and needs no git -C rule. Every path is checked before
    # anything is staged; the pathspecs are literal (no glob or :(magic)).
    [ "$#" -ge 2 ] || die 2 "usage: run-state.sh stage <plan> -- <path>..."
    plan_arg "$2"; shift 2
    [ "$#" -ge 1 ] && [ "$1" = "--" ] || die 2 "usage: run-state.sh stage <plan> -- <path>..."
    shift
    [ "$#" -ge 1 ] || die 2 "refusing: no path to stage (usage: run-state.sh stage <plan> -- <path>...)"
    for sp in "$@"; do
      why="$(stage_path_ok "$sp")" || die 2 "refusing: '$(printf '%s' "$sp" | tr -cd '[:print:]')' is $why; nothing staged"
    done
    tree_of_plan
    for sp in "$@"; do
      why="$(stage_path_in "$tp_tree" "$sp")" || die 2 "refusing: '$sp' is $why; nothing staged"
    done
    GIT_LITERAL_PATHSPECS=1 git -C "$tp_tree" add -- "$@" || die 1 "git add failed in $tp_tree; see above"
    echo "staged $# path(s) in $tp_tree${tp_legacy:+ (legacy: the main checkout)}"
    ;;
  next-slice)
    asdlc_refuse_test_modes "run-state.sh next-slice"
    plan="${2:?usage: run-state.sh next-slice <plan>}"
    case "$plan" in
      */*|*.md) ;;
      *) [[ $plan =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
         plan="./plans/$plan.plan.md" ;;
    esac
    # plan-lib.sh (compute_state, slice_info, restore_approved) is sourced at the top.
    claim_guard      # another session's live claim: 10, before Bitbucket is asked
    compute_state
    case "$STATE" in
      WAITING) ;;
      MISSING) die 16 "no header block in $plan — nothing to advance" ;;
      *) die 2 "refusing: $plan is $STATE, not WAITING — next-slice only follows a slice whose PR is open" ;;
    esac
    if [ "$CUR_HASH" != "$STORED_HASH" ]; then
      die 11 "the approved part of the plan changed since it was approved — re-stamp and have a human re-approve"
    fi
    slice_info || die 2 "refusing: cannot tell which slice this is (see above)"
    [ "$SL_CUR" -lt "$SL_N" ] || die 2 "refusing: slice $SL_CUR is the last slice of $plan (of $SL_N); there is no next slice"
    url="$("$PS" get "$plan" pr)"
    [ -n "$url" ] || die 19 "slice $SL_CUR has no PR recorded in the plan, so its merge cannot be confirmed"
    [ -n "$BB_WORKSPACE" ] && [ -n "$BB_REPO" ] || die 2 "BB_WORKSPACE and BB_REPO must be set in ${ASDLC_CONF_FILE:-.asdlc/jira.conf}"
    bb_err="$(asdlc_check_bb_target 2>&1)" || die 2 "$bb_err"
    pid="$(asdlc_pr_id_from_url "$url")" ||
      die 19 "slice $SL_CUR's PR is not a pull request of $BB_WORKSPACE/$BB_REPO on bitbucket.org, so its merge cannot be confirmed"
    if [ -z "$ASDLC_FIXTURES" ]; then
      { [ -n "${BITBUCKET_TOKEN:-}" ] && { [ "$BB_AUTH" != basic ] || [ -n "${BITBUCKET_EMAIL:-}" ]; }; } \
        || die 19 "no Bitbucket token (BITBUCKET_TOKEN), so the merge of PR $pid cannot be confirmed; the plan is untouched"
    fi
    errf="$(mktemp)"
    if ! prj="$(asdlc_get_json bb "/repositories/$BB_WORKSPACE/$BB_REPO/pullrequests/$pid" 2>"$errf")"; then
      why="$(tr -cd '[:print:]' <<<"$(head -n1 "$errf")")"; rm -f "$errf"
      die 19 "Bitbucket REST failed for PR $pid ($why), so its merge cannot be confirmed; the plan is untouched"
    fi
    rm -f "$errf"
    pst="$(jq -r '.state // ""' <<<"$prj" 2>/dev/null)" || pst=""
    psrc="$(jq -r '.source.branch.name // ""' <<<"$prj" 2>/dev/null)" || psrc=""
    case "$pst" in
      MERGED) ;;
      OPEN|DECLINED|SUPERSEDED) die 19 "slice $SL_CUR's PR $pid is $pst, not MERGED; the plan is untouched" ;;
      *) die 19 "Bitbucket gave no usable state for PR $pid, so its merge cannot be confirmed; the plan is untouched" ;;
    esac
    # The PR must come from this plan's own branch: a stale pr URL of another merged PR must not pass.
    pbr="$("$PS" get "$plan" branch)"
    if [ -z "$psrc" ] || [ -z "$pbr" ] || [ "$psrc" != "$pbr" ]; then
      die 19 "PR $pid's source branch is not this plan's recorded branch, so its merge cannot be confirmed for this slice; the plan is untouched"
    fi
    claim_guard      # and again just before the write
    rc=0
    restore_approved WAITING "- slice $SL_CUR: $url merged" "slice=$((SL_CUR + 1))" "branch=" "pr=" || rc=$?
    case "$rc" in
      0) ;;
      11) die 11 "the approved part of the plan changed since it was approved — re-stamp and have a human re-approve" ;;
      *) die 2 "refusing: $plan is no longer WAITING" ;;
    esac
    echo "$(plan_id "$plan"): slice $SL_CUR merged; now on slice $((SL_CUR + 1)) of $SL_N (approved)"
    ;;
  *) echo "unknown command: $cmd" >&2; exit 2 ;;
esac
