#!/usr/bin/env bash
# Run registration, crash recovery and branch setup for /asdlc:jira-run. Run from the repo root;
# plans, claims and registrations live in ./plans.
# Usage:
#   run-state.sh lock                          # register this session's run; prints its run id (a label)
#   run-state.sh unlock [<run-id>]             # release this session's plan claims and its registration
#   run-state.sh status                        # registered runs and plan claims (read-only)
#   run-state.sh force-unlock                  # HUMAN ONLY: clear a legacy lock and dead registrations
#   run-state.sh reset-executing               # every plan left executing -> approved, if unchanged and not claimed live
#   run-state.sh list                          # every plan: id, state, branch, pr
#   run-state.sh start-branch <plan> <summary> # create, or resume, the plan's feature branch
#   run-state.sh next-slice <plan>             # a WAITING plan whose slice PR is merged -> the next slice
#
# force-unlock is deliberately not a prefix of any other subcommand, so a permission rule
# like "run-state.sh unlock:*" can never pre-approve it.
#
# Runs and claims (parallel builds, D-P4). Several sessions may run /asdlc:jira-run in one checkout;
# what keeps them apart is the per-plan claim (plan-state.sh claim, plans/<ID>/.run.lock), not a
# repo-wide lock. A session is its long-lived claude process (session-lib.sh); identity is read from
# this script's own environment, never from arguments. Records are parsed by claim-lib.sh.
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
#   status    lists each registration (live, dead, other-host) and each plan claim with its holder.
#   force-unlock (human) removes a legacy lock and the registrations whose process is dead (same host),
#             and the sentinel only when no registration is left that may be live (then a later lock
#             makes it again); with a live run registered the sentinel stays.
#   reset-executing skips a plan another session claims live (reported "skipped", not a refusal); an
#             executing plan that is unclaimed or claimed dead is reset, and plan-state.sh
#             reset-executing releases the dead claim.
#   start-branch refuses (10) a plan another session claims live, and (18) while plan-state.sh
#             holds-build lists a build claim on a different plan by another session (live, or on another
#             host): until plan worktrees (1.15.0) one plan builds per checkout. The caller's own
#             claims never count.
#   next-slice refuses (10) a plan another session claims live, before Bitbucket is asked and again
#             just before the write.
#
# start-branch prints the branch name on stdout. A plan whose header has no branch gets a new
# feature/<KEY>-<slug> off an up-to-date TARGET_BRANCH. A plan that recorded a branch in an
# earlier, crashed run resumes on that branch. An existing branch the plan didn't record is
# never reused or reset. From slice 2 on the name ends -s<k>: feature/<KEY>-<slug>-s<k>.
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
# Exit codes: 0 ok; 2 bad input or refused (lock and start-branch also refuse in a git worktree; lock and unlock with no
# session); 10 lock: this session id's registration is held by another live process (the session was resumed twice);
# start-branch and next-slice: another session holds the plan's claim live (nothing written); 11 reset-executing refused
# some plan (its approved part changed); 12 the working tree has uncommitted changes;
# 13 the branch exists but this plan didn't record it; 14 the plan's recorded branch is gone;
# 15 the plan has logged progress but records no branch (the branch is gone or was cleared);
# 17 lock and status: an older asdlc run holds the repo lock (a legacy plans/.jira-run.lock without "version: 2");
# 18 start-branch: another session holds a build claim on a different plan in this checkout.
# next-slice: 0 moved to the next slice; 2 refused (not waiting, no later slice, bad config); 10 claimed live by
# another session; 11 the approved part changed (re-stamp, re-approve); 16 no header block; 19 the merge is not confirmed.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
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
# Call <fn> <ID> for every plan claim (plans/<ID>/.run.lock), with $plan, CL_* and R_* set by claim_state.
# Symbolic links and odd lock paths are skipped, never followed.
each_claim() {
  local d id
  CLAIM_KIND=plan
  for d in "$PLANS"/*/.run.lock; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    id="${d%/.run.lock}"; id="${id##*/}"
    [ ! -L "$PLANS/$id" ] || continue
    plan="$PLANS/$id.plan.md"; claim_paths || continue
    claim_state
    "$1" "$id"
  done
}
# For status: "claim <ID> <purpose> <state> <label> <host>".
print_claim() {
  case "$CL_STATE" in
    unknown) echo "claim $1 - being-written unknown unknown" ;;
    resumable) echo "claim $1 ${CL_PURPOSE:--} dead $CL_LABEL $CL_HOST" ;;
    *) echo "claim $1 ${CL_PURPOSE:--} $CL_STATE $CL_LABEL $CL_HOST" ;;
  esac
}
# For unlock: this session's own claims (and its own from before a resume) only; plan-state.sh
# release checks the caller's identity again.
release_mine() {
  case "$CL_STATE" in mine|resumable) ;; *) return 0 ;; esac
  if "$PS" release "$plan"; then UL_DONE=1; else echo "warn: could not release the claim on $1" >&2; fi
}

# A branch name from config or a plan header: no leading '-' (git would read an option),
# and valid branch syntax.
check_branch_name() {  # <what> <name>
  case "$2" in ''|-*) die 2 "$1 '$(printf '%s' "$2" | tr -cd '[:print:]')' is not a usable branch name" ;; esac
  git check-ref-format --branch "$2" >/dev/null 2>&1 \
    || die 2 "$1 '$(printf '%s' "$2" | tr -cd '[:print:]')' is not a valid branch name"
}

# The summary comes from the ticket: keep [a-z0-9-] only, so it can't add options or paths.
slugify() {
  local s
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-40)"
  s="${s%-}"
  printf '%s' "${s:-work}"
}

# An MCP capture request left by a crashed run is dead after its expires_epoch. Each request has a
# directory (slot) of its own: plans/<KEY>/.mcp/, plans/.mcp/search/<session>/, plans/.mcp/bb/pr-<id>/
# and plans/.mcp/bb/open-<branch slug>/. Each slot is swept by its own request, never by a
# neighbour's; a slot with no readable request goes after 10 minutes. Best effort, never fatal, and
# never through a symbolic link (plans, plans/<KEY>, .mcp, the kind's directory or a slot).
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
# Before 1.13.0 a search or bb request sat in the kind's directory itself (plans/.mcp/search/request.json,
# plans/.mcp/bb/request.json) with its captures. Those files are swept by the same rule, without
# touching the slots next to them: an expired request (or, with none readable, files untouched for 10
# minutes) takes its captures and temp files with it.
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
    if [ -L "${d%/.mcp}" ]; then continue; fi
    sweep_one "$d"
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

cmd="${1:?usage: run-state.sh <lock|unlock|status|force-unlock|reset-executing|list|start-branch|next-slice> ...}"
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
    lock_paths_ok
    reg_paths; claim_state; reg_state="$CL_STATE"
    case "$reg_state" in
      live|other-host|unknown) die 2 "refusing: this session's run registration belongs to $(claim_holder), not to this process" ;;
    esac
    # The label lock printed is accepted too: it carries the host name, which may have changed since.
    if [ -n "$want" ] && [ "$reg_state" != none ] && [ "$want" != "$ME_LABEL" ] && [ "$want" != "$CL_LABEL" ]; then
      die 2 "refusing: run $want is not this session's run ($ME_LABEL)"
    fi
    UL_DONE=0
    each_claim release_mine
    reg_paths; claim_state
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
        *) echo "run ${CL_ID} being registered" ;;
      esac
    done
    st_claims="$(each_claim print_claim)"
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
            [ -z "$rx" ] || echo "$id: $rx" ;;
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
    plan="${2:?usage: run-state.sh start-branch <plan> <summary>}"; summary="${3-}"
    case "$plan" in
      */*|*.md) ;;
      *) [[ $plan =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
         plan="./plans/$plan.plan.md" ;;
    esac
    [ "$("$PS" check "$plan" 2>/dev/null || true)" = "RUNNABLE" ] \
      || die 2 "refusing: $plan is not RUNNABLE ($("$PS" check "$plan" 2>/dev/null || true))"
    # Claims, before any git step: another session's live claim on this plan (10), or a build claim
    # another session holds on a different plan (18: one build per checkout until plan worktrees).
    claim_guard
    sb_id="$(basename "$plan" .plan.md)"
    sb_hb="$("$PS" holds-build)" || die 2 "could not list the build claims (plan-state.sh holds-build)"
    sb_other="$(printf '%s\n' "$sb_hb" | awk -v me="$sb_id" 'NF >= 4 && $1 != me && $2 != "mine" {printf "%s%s (%s on %s)", sep, $1, $3, $4; sep = ", "}')"
    [ -z "$sb_other" ] || die 18 "refusing: another session is building in this checkout: $sb_other. Until parallel builds (asdlc 1.15.0) one plan builds per checkout; wait for that build to finish"
    key="$("$PS" get "$plan" ticket)"
    recorded="$("$PS" get "$plan" branch)"
    slice="$("$PS" get "$plan" slice)"; slice="${slice:-1}"
    [[ $slice =~ ^[1-9][0-9]{0,2}$ ]] || die 2 "refusing: the plan's slice '$(printf '%s' "$slice" | tr -cd '[:print:]')' is not a whole number"
    sfx=""; if [ "$slice" -gt 1 ]; then sfx="-s$slice"; fi
    dirty="$(git status --porcelain --untracked-files=no)"
    current="$(git symbolic-ref --short -q HEAD || true)"

    if [ -n "$recorded" ]; then
      # Resume: an earlier run of this plan created the branch, then crashed.
      check_branch_name "recorded branch" "$recorded"
      # The plan file is editable, so a recorded branch is never trusted blindly: it must be
      # this ticket's own feature branch, and never the target branch.
      case "$recorded" in "feature/$key-"*) ;; *) die 2 "refusing: recorded branch '$recorded' is not a feature/$key-* branch" ;; esac
      [ "$recorded" != "$TARGET_BRANCH" ] || die 2 "refusing: recorded branch '$recorded' is the target branch"
      case "$recorded" in *"$sfx") ;; *) die 2 "refusing: recorded branch '$recorded' is not a slice $slice branch (it should end $sfx)" ;; esac
      git show-ref --verify --quiet "refs/heads/$recorded" \
        || die 14 "$plan recorded branch '$recorded', but it no longer exists — re-stamp and re-approve the plan to start fresh"
      if [ -n "$dirty" ] && [ "$current" != "$recorded" ]; then
        die 12 "uncommitted changes on '$current' — commit or stash them before resuming '$recorded'"
      fi
      [ "$current" = "$recorded" ] || git checkout --quiet "$recorded"
      echo "resuming $recorded (left by an earlier run of this plan)" >&2
      echo "$recorded"
      exit 0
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
    [ -z "$dirty" ] || die 12 "uncommitted changes on '${current:-detached HEAD}' — commit or stash them first"
    check_branch_name "TARGET_BRANCH" "$TARGET_BRANCH"
    branch="feature/$key-$(slugify "$summary")$sfx"
    check_branch_name "branch" "$branch"
    if git show-ref --verify --quiet "refs/heads/$branch"; then
      die 13 "branch '$branch' already exists but $plan didn't record it — delete or rename that branch, or set the plan's branch: field to it to resume there"
    fi
    if ! git checkout --quiet "$TARGET_BRANCH"; then
      # git refuses when another worktree has the branch: say which one. awk reads to the end (no
      # early exit): under pipefail a long list would otherwise fail git and drop the answer.
      other="$(git worktree list --porcelain 2>/dev/null | awk -v ref="refs/heads/$TARGET_BRANCH" '
        /^worktree / {n++; p=substr($0,10)} n>1 && !found && $1=="branch" && $2==ref {print p; found=1}')" || other=""
      if [ -n "$other" ]; then
        die 1 "could not check out $TARGET_BRANCH: it is checked out in the worktree $other; switch that worktree to another branch or remove it"
      fi
      die 1 "could not check out $TARGET_BRANCH"
    fi
    git pull --ff-only --quiet || die 1 "could not fast-forward $TARGET_BRANCH from its upstream"
    # Record first: a crash between the two steps leaves a recorded-but-missing branch (exit 14,
    # re-stamp), never an unrecorded one that blocks forever (exit 13).
    "$PS" set "$plan" branch "$branch" >/dev/null
    if ! git checkout --quiet -b "$branch"; then
      "$PS" set "$plan" branch "" >/dev/null || true
      die 1 "could not create branch '$branch'"
    fi
    echo "created $branch from $TARGET_BRANCH" >&2
    echo "$branch"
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
