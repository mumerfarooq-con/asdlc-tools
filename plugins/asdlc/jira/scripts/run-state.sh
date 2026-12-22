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
#   run-state.sh force-unlock [--other-host]   # HUMAN ONLY: clear a legacy lock and dead registrations
#                                              #   (--other-host: other machines' registrations too, D5)
#   run-state.sh reset-executing               # every plan left executing -> approved, if unchanged and not claimed live
#   run-state.sh list                          # every plan: id, state, branch, pr
#   run-state.sh start-branch <plan> <summary> # create, or resume, the plan's feature branch in its worktree
#   run-state.sh tree-path <plan>              # read-only: the plan's worktree (where its branch is checked out)
#   run-state.sh tree-status <plan>            # read-only: git status --porcelain of the plan's worktree
#   run-state.sh main-status                   # read-only: the drift check's fingerprint of the main checkout
#   run-state.sh stage <plan> -- <path>...     # git add those paths in the plan's worktree (only there)
#   run-state.sh next-slice <plan>             # a WAITING plan whose slice PR is merged -> the next slice
#   run-state.sh gc                            # read-only: what crashed or finished builds left behind
#   run-state.sh gc --remove <kind> <target>   # HUMAN ONLY, never pre-approved: remove exactly one finding
#   run-state.sh cleanup-plan <plan>           # after its PR merged: env file, links, clean worktree, dead claim
#
# The plan worktree code (start-branch, tree-path, tree-status, main-status, stage, gc's worktree half and
# cleanup-plan's links) lives in scripts/tree-lib.sh since 1.16.0; this header stays the specification of
# these verbs.
#
# force-unlock is deliberately not a prefix of any other subcommand, so a permission rule
# like "run-state.sh unlock:*" can never pre-approve it. gc --remove is pre-approved by no rule either:
# plain gc only ever as the exact rule `run-state.sh gc`, never gc:* (test-hygiene.sh pins both).
#
# Runs and claims (parallel builds, D-P4). Several sessions may run /asdlc:jira-run in one checkout;
# what keeps them apart is the per-plan claim (plan-state.sh claim, plans/<ID>/.run.lock), not a
# repo-wide lock. A session is its long-lived claude process (session-lib.sh); identity is read from
# this script's own environment, never from arguments. claim-lib.sh defines and parses the records.
#   lock      registers the session's run in plans/.runs/<session id>/owner (the claim record format,
#             purpose "run") and excludes no other run of this version. The same session again is a
#             no-op; a resumed session (same id, recorded PID dead) takes its registration back. No
#             session (no live CLAUDE_PID and no claude ancestor) -> refused (2). It prints the run id,
#             the session's label (8 characters of the session id @ the short host name). A new
#             registration prints "warn: plans/.runs/ is not git-ignored; …" on stderr (1.16.1) when git
#             check-ignore says so, and still exits 0.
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
#             makes it again); with a live run registered the sentinel stays. Another machine's
#             registration is never judged dead, so it stays too, unless the human adds --other-host (D5,
#             1.16.0): then every other-host registration is removed as well ("removed a run registration
#             from another host: <label> (<host>)"). Only when that machine's session is finished for
#             certain: asdlc cannot see a process on another machine. Another machine's plan claim is
#             removed with plan-state.sh force-release <plan> or gc --remove other-host-claim <ID>.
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
#   line 3: LEGACY, only in legacy mode (below), where that tree is <MAIN> itself   # LEGACY(1.13/1.14)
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
# - LEGACY(1.13/1.14): migration (a plan started under 1.13 or 1.14, its branch checked out in <MAIN>):
#   with uncommitted changes in <MAIN> (tracked files outside plans/, prds/ and .worktrees/) it resumes
#   in place, in legacy mode (line 3; one build per checkout until it is committed); with none, <MAIN> is
#   switched to TARGET_BRANCH and <WT> is added for the branch. Before that checkout (1.16.0), every
#   path TARGET_BRANCH tracks that the recorded branch does not must be absent from <MAIN>: an ignored
#   file there (git would overwrite it without a word) or a file where it needs a directory refuses (2,
#   nothing changed). Remove the migration in 2.0, or once no 1.13 or 1.14 plan can be in flight.
# - An existing branch the plan didn't record is never reused or reset (13). A worktree is never
#   removed or reset: a <WT> path that is in the way, or the branch checked out in another worktree, is 20.
# - Before any git step: WORKTREE_LINKS is checked (asdlc_worktree_links_check in lib.sh: repo-relative,
#   untracked paths that exist in <MAIN>; never plans, prds, .asdlc, .git, .worktrees, an absolute path
#   or '..'; since 1.16.0 each must also resolve, every symbolic link followed, inside the repository and
#   outside those five; a bad one is 2). Each path is git-excluded as /<path> and linked into <WT> as a symbolic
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
# git fails, and 2 outside a git checkout (no main checkout found): the caller never treats either as unchanged.
# implement-prd and jira-run record it at build start and compare after every executor, reviewer and
# tester; a difference stops the build.
# stage <plan> -- <path>... runs GIT_LITERAL_PATHSPECS=1 git -C <tree> add -- <path>... in the tree
# tree-path names (legacy mode: <MAIN>), so jira-run stages a build's files without a git -C rule.
# Since 1.16.0 this session must hold the plan's build claim (plan-state.sh claimed: mine, purpose
# build), else exit 10 and nothing is staged, so a mistyped plan id never stages into another
# session's worktree. Checked after the paths' text and the plan file, before the tree.
# Each path must be repo-relative and clean: not empty, not absolute, no leading '-', no control
# character, no empty, '.' or '..' segment (so no trailing '/'), not under plans/, prds/, .asdlc/,
# .git/ or .worktrees/ (compared case-insensitively: macOS file systems usually are), and no file
# whose name starts .env (any case, at any depth: it may hold credentials). Each must exist in the tree as a file or a symbolic link (not a
# directory), or be a tracked file deleted there. Every path is checked before anything is staged.
# It prints "staged <n> path(s) in <tree>". Exit 2: no path, no "--", or a bad path (nothing
# staged); 1: the plan has no worktree now (as tree-path), or git add failed; 10: no build claim of this
# session's on the plan.
#
# gc (1.16.0) lists what crashed or finished builds left behind, one finding per line on stdout, a kind
# tag first, and removes nothing (read-only: git status runs with --no-optional-locks, nothing is
# fetched). It may be pre-approved, as the exact rule `run-state.sh gc`. Paths are absolute.
#   orphan-worktree <path>             a plan worktree (<MAIN>/.worktrees/<id>) with no changes whose branch
#                                      no plan records (or that is detached), or whose plan is done and whose
#                                      branch is merged into origin/<TARGET_BRANCH> as last fetched (a squash
#                                      merge is not seen: /asdlc:merged cleans those up)
#   dirty-worktree <path>              a plan worktree with changes (modified, staged or untracked files) that
#                                      is an orphan, or whose plan no session holds a claim on (mine, live,
#                                      other-host or unknown): a crashed or failed build's work, for a human
#   dead-claim <ID> <label>            a plan claim whose process is gone (claim-lib.sh: dead, or resumable)
#   other-host-claim <ID> <label> <host>   a plan claim from another machine; for a run registration the ID
#                                      is run:<session>
#   stale-run <session>                a run registration whose process is gone
#   tmp-file <path>                    plans/.*.tmp.* (plan writes) or <tree>/.asdlc/.test.env.tmp.* (test-env.sh
#                                      write) in any work tree of this repository, older than 10 minutes
#   env-file-orphan <tree>             <tree>/.asdlc/test.env written by test-env.sh (one ASDLC_RUN_KEY line,
#                                      untracked) whose run no plan claim names, in any state: a record's key,
#                                      or for a record without one the claim's <ID> or its plan's ticket, alone
#                                      or followed by -s<k>
# A summary goes to stderr ("gc: <n> finding(s); ..."). An unreadable claim or registration is no finding
# (status reports it; a human runs force-release or removes it). Exit 0 (with or without findings); 1 git
# could not list the worktrees; 2 usage, a symlinked plans or plans/.runs, or a linked worktree that is
# not a plan worktree (refused as lock is).
# gc --remove <kind> <target> (HUMAN ONLY: never pre-approved; tests/jira/test-hygiene.sh pins that no
# allowed-tools rule covers it) removes exactly one finding, the target as gc printed it, after judging
# it again; anything else is refused and nothing is removed:
#   orphan-worktree|dirty-worktree <path>  git worktree remove <path>, never --force, only when the worktree
#                                      is clean and an orphan; its branch is kept. Dirty: 12. Clean but not an
#                                      orphan, or not a plan worktree: 2. Called from inside it: 2. Its plan
#                                      claimed by another session (live, other host, unknown): 10 (1.16.0,
#                                      as cleanup-plan). Held by this session: removed, and a line says
#                                      plan-state.sh release <ID> ends the claim.
#   dead-claim <ID>                    the dead claim, through claim_reap (a claim taken meanwhile is kept)
#   other-host-claim <ID>|run:<session>    another machine's plan claim or run registration (D5), through
#                                      claim_reap: only when that machine's session is finished for certain
#   stale-run <session>                a dead run registration, through claim_reap
#   tmp-file <path>                    one temp file of the two forms above, older than 10 minutes
#   env-file-orphan <tree>             that tree's test env file, still named by no claim
# Exit 0 removed; 1 git worktree remove failed; 2 usage, an unknown kind, a bad target, the target is not
# (or no longer) that finding, or the worktree holds the caller's directory; 10 another session holds the
# worktree's plan; 12 the worktree has changes.
#
# cleanup-plan <plan> (1.16.0, D-P10) cleans up after a plan's PR merged: /asdlc:merged runs it from the
# main checkout, after the ticket transition and before it deletes the branch. It may be pre-approved
# (`run-state.sh cleanup-plan:*`). <plan> is plans/<ID>.plan.md in this checkout, or a bare <ID>; its
# status must be done or waiting (a failed, skipped or blocked plan keeps its worktree for a human: gc lists
# it). First, before anything changes: another session's claim on the plan (live, other-host, or unknown:
# being written or unreadable) is exit 10 and nothing is done; so is a call made from inside the plan's
# worktree (2: the session would lose its directory) and a recorded branch that fails start-branch's
# rules (2). The plan's tree is tree_of_plan's (tree-path). The claim is read once more just before
# step 1 (1.16.1): taken by another session since the first check, it is exit 10 and nothing is done,
# so that session keeps its test env file. Then, in order, one stdout line per action:
#   1. test-env.sh clear <plan> --tree <tree>, where <tree> is the plan's tree, else the tree its claim
#      records, else the main checkout: "cleared <path> (<key>)". The file is read first, when it is this
#      plan's run, for step 5. A file test-env.sh will not clear (another live build's, exit 10; not
#      written by test-env.sh, exit 2) is left, with "kept test env file <path>: <why>", keeps the
#      worktree (step 3), and makes the exit 12.
#   2. and 3. Only when the tree is the plan's worktree <WT>: when it is clean (git status --porcelain
#      --untracked-files=normal in <WT> lists nothing but its own links; ignored files do not count) and no
#      WORKTREE_LINKS path holds a real file or directory there, its WORKTREE_LINKS links are removed (only
#      a symbolic link whose text is <MAIN>/<path>, as start-branch made it; never a real file, never what
#      it points at; tree_links_judge in tree-lib.sh): "removed link <WT>/<path>"; then git worktree remove
#      <WT>, never --force: "removed worktree <WT> (branch <branch> kept)". The branch is kept:
#      /asdlc:merged deletes it. Otherwise the worktree is kept as it is, links included, so a human can
#      finish the work there: "kept dirty worktree <WT>: <why>", exit 12. The plan's claim is looked at
#      again just before: taken by another session meanwhile, the worktree is kept ("kept worktree <WT>:
#      <ID> was claimed by ... meanwhile"), exit 10.
#      No worktree (the plan records no branch, or no worktree has it): "no worktree: <why>", nothing to remove.
#      LEGACY(1.13/1.14): a legacy-mode plan (its branch checked out in the main checkout) skips 2 and 3:
#      "legacy mode: ..."; /asdlc:merged switches the main checkout itself.
#   4. A dead claim on the plan (dead, or this session's own from before a resume) is removed through
#      claim_reap: "reaped claim <ID> (<label>)". This session's own live claim is released when the tree
#      it records is a removed worktree ("released claim <ID>: this session held it, and its worktree <WT>
#      is gone"; 1.16.0, so the edit guard stops naming it), else kept ("kept claim <ID>: this session
#      holds it (plan-state.sh release <ID> ends it)"); another session's live claim stopped the command
#      before step 1.
#   5. The derived test database names, for the user to drop (asdlc never drops a database, and no config
#      key names a command, D-P9): "test database to drop: <name>", one line per TEST_ENV pair whose name
#      matches *DB*, *DATABASE* or *SCHEMA*, as the env file read in step 1 has it, else the config's
#      TEST_ENV expanded with the run's key, suffix and port; then "test database suffix: <suffix>". The run
#      key is the env file's, else the claim record's, else the plan's report id (when it records a branch);
#      the suffix is the env file's, else derived from the key as test-env.sh derives it. No key known: no
#      line (a warning on stderr).
# Running it again is safe: what is gone is not reported again (step 5 is printed every time).
# Exit 0 done; 1 git worktree remove failed; 2 bad input or refused (usage, no such plan, not done or
# waiting, a bad recorded branch, called from inside the plan's worktree; nothing done); 10 another session
# holds the plan's claim (nothing done), or took it during step 1 (the worktree kept); 12 something was
# kept: the worktree has changes or a real file at a WORKTREE_LINKS path, or the test env file was not
# cleared (12 also with no worktree, or in legacy mode).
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
# some plan (its approved part changed); 12 start-branch: the plan's worktree has uncommitted changes on another branch
# (gc --remove: the worktree to remove has changes);
# 13 the branch exists but this plan didn't record it; 14 the plan's recorded branch is gone;
# 15 the plan has logged progress but records no branch (the branch is gone or was cleared);
# 17 lock and status: an older asdlc run holds the repo lock (a legacy plans/.jira-run.lock without "version: 2");
# 18 retired in 1.15.0, no longer emitted (start-branch's one-build-per-checkout guard of 1.13.0 and 1.14.x);
# 20 start-branch: a worktree is in the way: <WT> exists but is not this plan's (not a worktree of this repository, or
#    a worktree while the plan records no branch, or while its branch must move there from the main checkout), or the
#    recorded branch is checked out in another worktree; a human removes or switches it (nothing written).
# tree-path and tree-status: 0 printed; 1 the plan has no worktree now (see above); 2 bad input, or a recorded
# branch that fails start-branch's rules.
# stage: 0 staged; 1 the plan has no worktree now, or git add failed; 2 no path, a bad one, no such plan, or a bad
# recorded branch (nothing staged); 10 this session does not hold the plan's build claim (nothing staged).
# gc: 0 listed; 1 git failed; 2 usage or refused. gc --remove: 0 removed; 1 git worktree remove failed; 2 refused
# (nothing removed); 10 another session holds the worktree's plan (nothing removed); 12 the worktree has changes
# (nothing removed). force-unlock: 0; 2 usage or refused.
# cleanup-plan: 0 done; 1 git worktree remove failed; 2 bad input or refused (nothing done); 10 another session
# holds the plan's claim (nothing done, or the worktree kept when it was taken meanwhile); 12 the worktree or the
# test env file was kept.
# main-status: 0 printed; 1 git failed; 2 usage, or not in a git checkout.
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
. "$ASDLC_SHARED_SCRIPTS/tree-lib.sh"      # plan worktrees: tree_of_plan, start-branch, stage, main-status (needs PS)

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
# A new registration warns once when plans/.runs/ is not git-ignored (1.16.1; check-ignore exit 1; 128,
# no repository, says nothing), as plan-state.sh claim does for plans/<ID>/: the record names the session.
reg_ignore_warn() {
  local rc=0
  git -C "$RUNS" check-ignore -q "$ME_SID" 2>/dev/null || rc=$?
  [ "$rc" != 1 ] || echo "warn: plans/.runs/ is not git-ignored; it holds this session's run registration (session id, host name): add plans/*/ to .gitignore" >&2
}
# Register this session's run: mkdir, or the same session's again, or a resumed session's takeover.
register_run() {
  local n=0
  [ -d "$RUNS" ] || mkdir "$RUNS" 2>/dev/null || [ -d "$RUNS" ] || die 2 "could not create $RUNS"
  reg_paths
  while [ "$n" -lt 5 ]; do
    n=$((n + 1))
    if mkdir "$CL_DIR" 2>/dev/null; then claim_write run; reg_ignore_warn; return 0; fi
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
# session still holds executing in legacy mode, is left. (LEGACY(1.13/1.14): the legacy-mode case.)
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
# LEGACY(1.13/1.14): older MCP layouts. Before 1.13.0 a search or bb request sat in the kind's directory itself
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

# ---- stage's claim check (1.16.0, security MINOR) ----------------------------------------------------
# stage adds files only to a build this session holds: the plan's claim must be this session's (mine)
# and held for building, else 10 and nothing is staged. A mistyped plan id can then never stage files
# into another session's live worktree.
stage_claim_ok() {
  local CLAIM_KIND=plan
  [ -f "$plan" ] || die 2 "no such plan: $plan"
  claim_paths || die 10 "refusing: $plan is not a plans/<ID>.plan.md path, so it has no build claim; nothing staged"
  HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
  claim_state
  if [ "$CL_STATE" = mine ] && [ "$CL_PURPOSE" = build ]; then return 0; fi
  case "$CL_STATE" in
    none) die 10 "refusing: this session does not hold the build claim on $CL_ID (it is not claimed; plan-state.sh claim $CL_ID build first); nothing staged" ;;
    mine) die 10 "refusing: this session holds $CL_ID's claim for $CL_PURPOSE, not for build; nothing staged" ;;
    *) die 10 "refusing: this session does not hold the build claim on $CL_ID (claimed by $(claim_holder), $CL_STATE); nothing staged" ;;
  esac
}

# ---- gc (1.16.0; see "gc" above) -------------------------------------------------------------------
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

# A plan worktree (tree_wt_each): orphan-worktree when clean, dirty-worktree when it has changes and is
# an orphan or no session may be building its plan (gc_plan_held).
gc_wt_one() {  # <path> <ref>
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
  [ "$GC_NAMED" = 1 ]
}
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
  if git -C "$t" ls-files --error-unmatch -- .asdlc/test.env >/dev/null 2>&1; then return 1; fi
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
# gc: every finding, one line each (see "gc" above). Read-only.
gc_list() {
  gc_setup
  tree_wt_each gc_wt_one
  claim_each gc_claim_one "$PLANS"
  gc_runs
  gc_tmp
  gc_envs
  echo "gc: $GC_N finding(s); a human removes one with run-state.sh gc --remove <kind> <target>" >&2
}

# ---- gc --remove <kind> <target> (HUMAN ONLY; see "gc" above) -----------------------------------------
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
    *) die 2 "refusing: unknown kind '$(printf '%s' "$kind" | tr -cd '[:print:]')' (orphan-worktree, dirty-worktree, dead-claim, other-host-claim, stale-run, tmp-file, env-file-orphan)" ;;
  esac
}

# ---- cleanup-plan <plan> (1.16.0, D-P10; see "cleanup-plan" above) ----------------------------------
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
  CP_ENV_SUFFIX="$(sed -n 's/^ASDLC_TEST_DB_SUFFIX=//p' "$f" | head -n1)"
  re_ok "$CP_ENV_SUFFIX" '^_[a-z0-9_]+$' || CP_ENV_SUFFIX=""
  CP_ENV_PORT="$(sed -n 's/^ASDLC_TEST_PORT=//p' "$f" | head -n1)"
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
    1) CP_WHY="$(printf '%s\n' "$out" | head -n1)"     # without start-branch's advice: the plan is finished
       CP_WHY="${CP_WHY%%; run-state.sh start-branch*}"; CP_WHY="${CP_WHY%% (run-state.sh start-branch*}" ;;
    *) die 2 "$(printf '%s\n' "$out" | head -n1); nothing done" ;;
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
    CP_KEPT="$t/$(printf '%s' "$TREE_LINK_FILES" | head -n1) is a real file or directory at a WORKTREE_LINKS path, not a link to the main checkout"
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
# cleanup-plan <plan> (the plan in $plan): the checks, then steps 1-5; exits with the code the header gives.
cleanup_plan() {
  local pdir st te out rc key suffix port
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
  # The claim again, just before the first change (1.16.1): a session that took it since the check above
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
    echo "kept test env file $te/.asdlc/test.env: $(printf '%s\n' "$out" | head -n1 | tr -cd '[:print:]')"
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

# Explicit, not ${1:?}: under bash 3.2 the EXIT trap in plan-lib.sh turns that failure into exit 0.
[ "$#" -ge 1 ] && [ -n "$1" ] || die 2 "usage: run-state.sh <lock|unlock|status|force-unlock|reset-executing|list|start-branch|tree-path|tree-status|main-status|stage|next-slice|gc|cleanup-plan> ..."
cmd="$1"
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
    fu_other=0
    case "$#:${2-}" in
      1:) ;;
      2:--other-host) fu_other=1 ;;   # D5: another machine's registrations too (the human is sure they are finished)
      *) die 2 "usage: run-state.sh force-unlock [--other-host]" ;;
    esac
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
        other-host)
          if [ "$fu_other" = 1 ] && claim_reap; then
            echo "removed a run registration from another host: $CL_LABEL ($CL_HOST)"; fu_did=1
          else fu_live=$((fu_live + 1)); fi ;;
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
    tree_start_branch "$summary"      # tree-lib.sh: exits 0 with the output, or dies
    ;;
  tree-path|tree-status)
    # Read-only: never prunes, adds or switches anything.
    [ "$#" -eq 2 ] || die 2 "usage: run-state.sh $cmd <plan>"
    plan_arg "$2"
    if [ "$cmd" = tree-path ]; then tree_path_print; else tree_status_print; fi
    ;;
  main-status)
    # Read-only: the drift check's fingerprint of the main checkout (see "main-status" above).
    [ "$#" -eq 1 ] || die 2 "usage: run-state.sh main-status"
    tree_main_status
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
    stage_paths_ok "$@"
    stage_claim_ok         # 10 unless this session holds the plan's build claim (1.16.0)
    tree_stage "$@"
    ;;
  gc)
    # Read-only, or (--remove) HUMAN ONLY: see "gc" above. Refused in a linked worktree that is not a plan
    # worktree, as lock is (from a plan worktree it already works in the main checkout).
    asdlc_refuse_worktree "run-state.sh gc"
    HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
    if [ "${2-}" = "--remove" ]; then
      [ "$#" -eq 4 ] || die 2 "usage: run-state.sh gc --remove <kind> <target>"
      gc_remove "$3" "$4"
    else
      [ "$#" -eq 1 ] || die 2 "usage: run-state.sh gc | run-state.sh gc --remove <kind> <target>"
      gc_list
    fi
    ;;
  cleanup-plan)
    # After the plan's PR merged (see "cleanup-plan" above). Refused in a linked worktree that is not a plan
    # worktree, as gc is; from a plan worktree it works in the main checkout, and refuses its own worktree.
    asdlc_refuse_worktree "run-state.sh cleanup-plan"
    [ "$#" -eq 2 ] || die 2 "usage: run-state.sh cleanup-plan <plan>"
    plan_arg "$2"
    cleanup_plan      # exits with its code (see "cleanup-plan" above)
    ;;
  next-slice)
    asdlc_refuse_test_modes "run-state.sh next-slice"
    [ "$#" -ge 2 ] && [ -n "$2" ] || die 2 "usage: run-state.sh next-slice <plan>"
    plan="$2"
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
