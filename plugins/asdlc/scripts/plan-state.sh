#!/usr/bin/env bash
# Deterministic state + hashing for plan files (/asdlc:implement-prd plan-only, --pipeline and
# --execute, /asdlc:jira-run). Header block (HTML comment) at the TOP of ./plans/<ID>.plan.md:
#   <!-- asdlc
#   ticket: PROJ-142
#   status: pending          # /asdlc:plan approve (plan-approve.sh) changes it to approved; never by hand
#   plan_hash: stamped-sha256:<hex>   # stamp's hash; plan-approve.sh replaces it with approved-sha256:<hex>
#                            #   (kinds in plan-lib.sh, read_plan_hash) — do not edit
#   ticket_fingerprint: sha256:<hex>   # Jira plans only: copied by stamp from plans/<ID>/fingerprint
#   fingerprint_at: <iso8601>          #   (written by jira-context.sh build); outside plan_hash,
#   fingerprint_source: rest           #   like branch; set refuses all three
#   slice: 1                 # which "## PR slices" row runs next; stamp writes 1 for a plan that has that
#                            #   section (none for any other), outside plan_hash, set refuses it, only
#                            #   run-state.sh next-slice changes it. No line = slice 1.
#   branch:
#   pr:
#   updated: <iso8601>
#   -->
#   <plan body: the approved part>
#   <!-- asdlc:progress -->
#   ## Progress
#   <run log: agents append task status, notes and verdicts here>
# Plans written by the pre-plugin in-repo version open with "<!-- jira-run:approval";
# those are read the same way and get the current marker the next time they are stamped.
#
# Usage:
#   plan-state.sh stamp <plan> [ticket]      # (re)write block: status=pending, fresh hash, empty log
#   plan-state.sh check <plan>               # RUNNABLE|PENDING|EDITED|STALE|NEEDS_INFO|BLOCKED|EXECUTING|WAITING|DONE|FAILED|SKIP|MISSING
#   plan-state.sh set   <plan> <field> <val> # field: status|branch|pr
#   plan-state.sh reset-executing <plan>     # crashed run: executing -> approved, only if the body is unchanged
#   plan-state.sh get   <plan> <field>
#   plan-state.sh validate <plan>            # VALID|INVALID: is the approved part a complete plan?
#   plan-state.sh diff-approved <plan>       # read-only: unified diff of the approved part as last approved vs now
#   plan-state.sh replan   <plan>            # move the plan to <ID>.plan.prev.md (not while executing, never a stub)
#   plan-state.sh stub <plan> needs-info|blocked <reason>  # write a stub (see Stubs below): the only writer of those two states
#   plan-state.sh unstub <plan>              # move a stub to plans/<ID>/last-stub.md (no file: nothing to remove)
#   plan-state.sh stub-kind <plan>           # read-only: prints needs-info|blocked for a stub (is_stub), nothing for anything else
#   plan-state.sh progress <plan>            # latest Progress entry per task, ordered by task
#   plan-state.sh slice    <plan>            # SLICE <k>/<n> tasks <1,2|all>: the slice that runs next (read-only)
#   plan-state.sh log <plan> <task> <ROLE> <VERDICT> [note]  # append one Progress line (the only writer; below the progress line, hash unchanged)
#   plan-state.sh report-id <plan>           # <KEY>, or <KEY>-s<k> on slice k > 1: names plans/pr-review-<id>.md (read-only; 16 = no header)
#   plan-state.sh find-branch <branch>       # print the one ./plans/*.plan.md whose branch header equals <branch> (read-only; 1 = none, 2 = two plans claim it or a bad branch, 3 = none found and run from a linked worktree)
#   plan-state.sh find-pr <id>               # print the one ./plans/*.plan.md whose pr header ends in /pull-requests/<id> (read-only; same exits, 3 included)
#                                          # <id> follows the one PR id rule (asdlc_pr_id_ok, review-lib.sh): digits, no leading
#                                          # zero, at most 18, else exit 2; a pr URL whose id is not in that form (/007) never matches
#                                          # from a linked git worktree both also search the main checkout's plans/ and print an absolute path;
#                                          # a plan present in both (a tracked plans/) counts once, as the main checkout's copy
#   plan-state.sh claim <plan> build|plan    # take this session's claim on the plan (see Claims below)
#   plan-state.sh release <plan>             # drop this session's claim (only the session that holds it)
#   plan-state.sh force-release <plan>       # HUMAN ONLY, never pre-approved: drop any claim (dead, live, other host, legacy)
#   plan-state.sh claimed <plan>             # read-only: not claimed | mine | live <label> <host> | dead <label> | other-host <label> <host>
#   plan-state.sh holds-build                # read-only: one line "<ID> mine|live|other-host|unknown <label> <host>" per build claim held
# <plan> is a path, or a bare ticket id (no '/', not ending .md) meaning ./plans/<ID>.plan.md.
# Called from inside a plan worktree (<MAIN>/.worktrees/<id>, run-state.sh start-branch), every command
# first moves to the main checkout <MAIN> (asdlc_home_from_plan_tree, worktree-lib.sh; 1.15.0), so a
# relative plan path and ./plans are the main checkout's, wherever the session's directory was left.
#
# Claims (parallel builds). A claim says one Claude Code session is building (build) or
# planning (plan) a plan, so two sessions in one checkout never write the same plan. It is the
# directory plans/<ID>/.run.lock (next to plans/<ID>.plan.md; <ID> is the plan's basename without
# .plan.md), made with one plain mkdir so exactly one racer wins, holding an owner record
# plans/<ID>/.run.lock/owner. The record format (its required and optional keys) and the states
# (none, mine, live, resumable, dead, other-host, unknown) are defined once, in claim-lib.sh's header.
# Identity comes from session-lib.sh and only from this script's own environment, never from
# arguments. claimed prints unknown as "live unknown unknown", and resumable as "dead <label>".
# claim: a new build claim prints "warn: plans/<ID>/ is not git-ignored; …" on stderr (1.16.0) when
# git check-ignore says so, and still exits 0.
# claim: free -> take it; mine -> no-op (a different purpose is rewritten in place); live, other-host
# or unknown -> exit 10, naming the holder; dead -> take it over and print "took over a dead claim
# from <label>", except when the dead record carries this session's id (a resumed session: same
# id, new PID), which prints "resumed claim" and rewrites pid and lstart. A claim with a live PID
# under this session's id (the session was resumed twice) belongs to that live PID. A takeover
# moves the dead record aside, checks it is still the record it judged dead, and creates the new
# record with ln, so two sessions racing for one dead claim cannot both win. With no CLAUDE_PID
# and no claude ancestor process there is no session: claim refuses (exit 2).
# release: mine (or this session's dead, resumed claim) -> removed; not claimed -> exit 0; any
# other holder -> exit 10. Printing a label grants nothing: the check is the caller's own identity.
# Writes to a claimed plan: stamp, set, reset-executing, log and replan exit 10 naming the holder
# when another session holds the plan live (live, other-host or unknown). A plan that is not
# claimed, or claimed dead, or claimed by this session, is written exactly as before claims
# existed. plan-approve.sh (approve, human) does not look at claims. reset-executing also releases
# a dead claim (or this session's own from before a resume) once it has reset the plan: the record is
# moved aside and compared first, so a claim taken over meanwhile is kept (run-state.sh
# reset-executing does the same for every plan through it). A claim this session holds is kept.
# The claim helpers are in claim-lib.sh, shared with run-state.sh (run registrations).
# A lock whose owner record has bytes in it but does not parse (a newer asdlc's, or damaged) stays
# unknown at any age: claim, release and the writers refuse it (10) until a human force-releases it.
#
# The contract: above the progress line is everything a human signs off on (M2's Critic notes
# and Open-question answers included); below it is only the machine run log, never a source of
# work. stamp places the line (and refuses a plan that already has one, so plan templates must
# not contain it); approve recomputes the hash over the part above the line.
# plan_hash covers only the approved part, the body up to the progress line, taken as sha256 of
# "asdlc-plan-v2\n" + that part. Agents log a run's progress below the line, so ticking tasks
# never invalidates the approval and a crashed run can be resumed. A plan with no line (stamped
# before 1.2.0) keeps the plain whole-body hash and stays RUNNABLE; once such a plan gains a
# line it is EDITED, because the line is never hashed the legacy way again. A progress line is
# any line matching: optional blanks, <!--, asdlc:progress, -->, optional blanks or CR.
# Re-stamping is a new approval and a new run, so it empties the log.
# stamp's own hash is of another kind (stamped-sha256:, a different domain; plan-lib.sh read_plan_hash):
# it records what was stamped but is never an approval hash, so a plan becomes RUNNABLE only once
# plan-approve.sh has written the approval hash (approved-sha256:). A header that says approved over a
# stamp hash checks PENDING, with a message. Hashes written up to 1.16.0 (sha256:) are read as approval
# hashes; see plan-lib.sh for the one limitation that leaves.
#
# diff-approved (1.17.0, read-only) prints a unified diff of plans/<ID>/.approved.md, the copy of the
# approved part plan-approve.sh keeps at each approval, against the approved part now ("approved" and
# "current" labels). The copy is used only if it hashes to the plan's stored approval hash, so the diff
# is always against the text that approval covers. /asdlc:plan approve shows it before an EDITED plan is
# re-approved. Exit 0 no change (prints "no change since approval"), 1 changed (the diff), 2 refused:
# bad input, no approval hash (never approved), no copy (approved before 1.17.0, or not a *.plan.md
# path), a symlinked copy or directory, or a copy that is not what the stored hash covers; 16 no header.
#
# Stubs (1.19.0). A ticket that waits on the ticket itself (needs-info) or on another ticket
# (blocked) gets a stub instead of a plan: a header with `stub: needs-info|blocked`, no plan_hash and no
# progress line, and the body "# <ID>: stub (<kind>)", the reason (one printable line, at most 300 bytes) and
# a line saying it is a stub, not a plan. `stub` is the one atomic writer (temp file and mv in the plan's
# directory, a plan writer: claim_guard, claim_guard_final, exit 10 under another session's claim). It
# writes over a missing plan or a stub; any other file exits 2. The shape is is_stub in plan-lib.sh: a file
# with a stub: line that is not that shape is EDITED, never a stub, and unstub refuses it. compute_state
# reads the state from the stub: line whatever status: says. A stub is never approvable (plan-approve.sh
# refuses it first, exit 2), and stamp and replan refuse it (exit 2), so a stub never overwrites a .prev
# that holds a human's answers. unstub moves the stub to plans/<ID>/last-stub.md (replacing an older one)
# instead of deleting it. A human parks a stub with "set <plan> status skip|rejected": the file becomes an
# ordinary skipped header (no stub: line, the stub body kept). `set` refuses every other change to a stub.
#
# Approval is a human act: "set status approved" is refused, and approving lives in its own
# script, plan-approve.sh, which no command pre-approves (see there). This script has no approve.
# reset-executing restores approved for a plan whose header says executing and whose approved part
# is unchanged. A real guarantee still needs a run record. It and run-state.sh next-slice are the
# only two scripted paths back to approved, both through restore_approved in plan-lib.sh, which is a
# compare-and-set on the human-approved plan_hash (see there). Neither creates an approval.
# "set <plan> status <v>" refuses (exit 2) unless the move is allowed:
#   approved               never
#   executing              only while check says RUNNABLE (approved + hash matches)
#   done | failed          only from executing
#   waiting                only from executing, and only if a later slice exists (a "## PR slices" row
#                          after the current one); its only way out is run-state.sh next-slice
#   pending|skip|rejected|stale  always (they fail closed)
#   needs-info | blocked   never: only `stub` writes them (1.19.0)
#   on a stub              only skip|rejected (the human's way out, see Stubs)
# EDITED means the approved part no longer matches its hash (or a header field / progress line
# is duplicated; the three fingerprint fields count). STALE means the ticket changed after
# approval (status: stale, set by the ticket check; plan-approve.sh refuses a STALE plan, so it
# is re-planned); NEEDS_INFO and BLOCKED are a stub's states (a plan hand-set to either before 1.19.0
# still checks that way, and is neither approvable nor settable again).
# Exit codes: check = 0 RUNNABLE, 10 PENDING, 11 EDITED, 12 EXECUTING, 13 DONE, 14 FAILED,
# 15 SKIP, 16 MISSING, 17 STALE, 18 NEEDS_INFO, 19 BLOCKED, 21 WAITING. Elsewhere: 2 = refused or bad input
# (stub: the plan is not a stub or a missing plan, a bad kind or reason, a symlink; unstub: not a stub);
# stub-kind = 0 whatever the file is (it prints the kind for a real stub, nothing for a non-stub, a missing file or an
# edited one), 2 bad usage; it never writes and takes no claim.
# 3 = stamp wrote nothing (header not closed, empty body, more than one progress line, a progress line in a plan
# with no header block, or a progress line not followed by "## Progress"), or find-branch/find-pr found no plan and ran from a linked
# worktree (from the main checkout that is exit 1); 11 = reset-executing found the
# body changed, or the plan has no approval hash (stamped, never approved); 16 = no header block; 20 =
# validate found the plan INVALID (approve exits 20 too, and writes nothing). diff-approved = 0 no change,
# 1 changed, 2 refused, 16 no header block (see above).
# Claims: claim = 0 claimed (new, already mine, taken over, resumed), 10 held by another live
# session (or another host, or a record being written), 2 refused (bad purpose, a plan path not
# ending .plan.md, no session, a symlinked or non-directory lock path); release = 0 released or
# not claimed, 10 another session holds it, 2 refused; force-release = 0, 2 refused; claimed and
# holds-build = 0, 2 refused. stamp, set, reset-executing, log, replan, stub and unstub = 10 when
# another session holds the plan's claim live (nothing written).
set -euo pipefail
# plan-lib.sh holds the shared helpers (hash, state, validate); approve is in plan-approve.sh.
_psd="${BASH_SOURCE[0]%/*}"; [ "$_psd" != "${BASH_SOURCE[0]}" ] || _psd=.   # dirname without a process
. "$_psd/plan-lib.sh"
. "$_psd/worktree-lib.sh"
. "$_psd/claim-lib.sh"     # sources session-lib.sh
. "$_psd/ledger-lib.sh"    # the run ledger (1.28.0): asdlc_ledger never prints and always returns 0
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)

# Explicit, not ${1:?}: under bash 3.2 the EXIT trap in plan-lib.sh turns that failure into exit 0
# (1.16.0 fix: `check` with no plan exited 0, RUNNABLE). The same holds for every argument below.
[ "$#" -ge 1 ] && [ -n "$1" ] || die 2 "usage: plan-state.sh <stamp|check|set|reset-executing|get|validate|diff-approved|replan|progress|slice|report-id|log|stub|unstub|stub-kind|claim|release|force-release|claimed> <plan|ID>  (or: find-branch <branch> | find-pr <id> | holds-build) ..."
cmd="$1"

# holds-build takes no plan: every plans/<ID>/.run.lock held for building by a session that is
# not known dead (mine, live, or on another host). Read-only. Used by the review cap
# (review-queue.sh) and test-env.sh write; the one-build-per-checkout guard that also used it went in
# 1.15.0, and no command pre-approves it. A lock with no record yet (unknown while younger than the
# grace: a claim being written, or a crash between its mkdir and its record) may be a build, so it is
# listed too, as "<ID> unknown unknown unknown": the cap counts it as another session's build
# (fail closed) instead of missing it. A record that does not parse (CL_MALFORMED, unknown at any
# age until a human clears it) is not listed.
if [ "$cmd" = holds-build ]; then
  [ "$#" -eq 1 ] || die 2 "usage: plan-state.sh holds-build"
  HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
  hb_line() {
    case "$CL_STATE" in
      unknown) if [ "${CL_MALFORMED:-0}" = 0 ]; then echo "$1 unknown ${CL_LABEL:-unknown} ${CL_HOST:-unknown}"; fi ;;
      mine|live|other-host) if [ "$CL_PURPOSE" = build ]; then echo "$1 $CL_STATE $CL_LABEL $CL_HOST"; fi ;;
    esac
    return 0
  }
  claim_each hb_line plans    # refuses (2) a symlinked plans
  exit 0
fi
# find-branch and find-pr take a branch or a PR id, not a plan, so they run before the plan argument
# is read. They read only the header of each ./plans/*.plan.md (hdr_get), print nothing but the one
# matching path, and refuse a symlinked plans/ (and skip a symlinked plan file). They exist because
# commands have no file search on newer Claude Code builds. Exit 1 = no match; 2 = refused or ambiguous;
# 3 = no match, run from a linked worktree (the caller can't tell whether the plan lives elsewhere).
if [ "$cmd" = find-branch ] || [ "$cmd" = find-pr ]; then
  [ "$#" -eq 2 ] || die 2 "usage: plan-state.sh find-branch <branch> | find-pr <id>"
  fb="$2"
  if [ "$cmd" = find-branch ]; then
    [ -n "$fb" ] || die 2 "refusing: empty branch"
    case "$fb" in -*) die 2 "refusing: a branch cannot start with '-'" ;; esac
    re_ok "$fb" '^[^[:cntrl:]]*$' || die 2 "refusing: the branch contains a control character"
  else
    # The one PR id rule of 1.17.0, asdlc_pr_id_ok in jira/scripts/review-lib.sh (which this script does not
    # source): ASCII digits, no leading zero, at most 18; re_ok checks under LC_ALL=C. A non-canonical id
    # (0, 007) is refused, never rewritten, and ids are compared as strings, so one PR has one name.
    re_ok "$fb" '^[1-9][0-9]{0,17}$' || die 2 "refusing: a PR id is a number: digits, no leading zero, at most 18"
  fi
  [ ! -L plans ] || die 2 "refusing: plans is a symbolic link"
  # From a linked worktree the plans may be in the main checkout (plans/ is not in git): search both,
  # the main checkout first. A plan with the same name in both (plans/ tracked in git, so the worktree
  # holds its own copy) counts once, as the main checkout's copy; different names stay different plans.
  # Called from a plan worktree, the script already works in the main checkout (asdlc_home_from_plan_tree
  # above): both are still searched, as from any linked worktree, and the paths printed are absolute.
  fb_dirs=(plans); fb_linked=0
  if [ -n "$ASDLC_FROM_PLAN_TREE" ]; then
    fb_linked=1
    fb_dirs=("$(pwd -P)/plans" "$ASDLC_FROM_PLAN_TREE/plans")
  elif asdlc_linked_worktree; then
    fb_linked=1
    [ ! -L "$ASDLC_MAIN_CHECKOUT/plans" ] || die 2 "refusing: the main checkout's plans is a symbolic link"
    fb_dirs=("$ASDLC_MAIN_CHECKOUT/plans" "$(pwd -P)/plans")
  fi
  fb_hit=""; fb_n=0; fb_seen=$'\n'
  for fb_d in "${fb_dirs[@]}"; do
    for fb_f in "$fb_d"/*.plan.md; do
      [ -f "$fb_f" ] && [ ! -L "$fb_f" ] || continue
      has_block "$fb_f" || continue
      if [ "$cmd" = find-branch ]; then
        [ "$(hdr_get "$fb_f" branch)" = "$fb" ] || continue
      else
        fb_pr="$(hdr_get "$fb_f" pr)"; fb_pr="${fb_pr%/}"
        case "$fb_pr" in */pull-requests/*) ;; *) continue ;; esac
        fb_id="${fb_pr##*/pull-requests/}"
        # Canonical ids only (the rule above): a plan URL ending /007 never matches PR 7.
        re_ok "$fb_id" '^[1-9][0-9]{0,17}$' && [ "$fb_id" = "$fb" ] || continue
      fi
      fb_rel="${fb_f##*/}"
      case "$fb_seen" in *$'\n'"$fb_rel"$'\n'*) continue ;; esac
      fb_seen="$fb_seen$fb_rel"$'\n'
      fb_hit="$fb_f"; fb_n=$((fb_n + 1))
    done
  done
  [ "$fb_n" -le 1 ] || die 2 "refusing: more than one plan claims $( [ "$cmd" = find-pr ] && echo "PR $fb" || echo "branch $fb") ($(printf '%s' "$fb_seen" | tr '\n' ' ' | sed 's/^ *//; s/ *$//'))"
  if [ "$fb_n" -ne 1 ]; then
    [ "$fb_linked" -eq 0 ] || exit 3
    exit 1
  fi
  printf '%s\n' "$fb_hit"
  exit 0
fi
[ "$#" -ge 2 ] && [ -n "$2" ] || die 2 "plan file or ticket id required"
plan="$2"
# A bare ID (no '/', not ending .md) means ./plans/<ID>.plan.md; it must look like a ticket id.
case "$plan" in
  */*|*.md) ;;
  *) if has_eol "$plan" || ! re_ok "$plan" '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
       die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
     fi
     plan="./plans/$plan.plan.md" ;;
esac

# Ledger helpers (1.28.0). lg_id: the ticket header, else the plan's file name, in LG_ID. lg_counts: the stamped
# plan's counts for plan_stamp, in LG_COUNTS (tasks, open questions, critic blocker, should-fix, note, other,
# slices; the one section walk, WALK_AWK, and validate's severity rule). Both only run when the ledger is on.
lg_id() { LG_ID="$(hdr_get "$plan" ticket 2>/dev/null || true)"; if [ -z "$LG_ID" ]; then plan_base; LG_ID="$PLAN_BASE"; fi; }
lg_counts() {
  LG_COUNTS="$(body_of "$plan" | approved_part | awk "$ISHINT_AWK$WALK_AWK"'
    function norm(s) { gsub(/[*_`]/, "", s); return tolower(wtrim(s)) }
    {
      k = walk($0); line = W_LINE
      if (k == "comment" || k == "heading" || k == "blank") next
      sec = W_SEC
      if (k == "thead") {
        if (sec == "critic notes") { sevc = 0; hn = W_N; for (i = 2; i <= W_N; i++) if (index(tolower(wtrim(W_C[i])), "severity")) sevc = i }
        next
      }
      if (k == "tsep" || k == "thint") next
      if (k == "trow") {
        if (sec == "pr slices") sl++
        else if (sec == "critic notes") {
          s = (hn && W_N != hn) ? "" : norm(W_C[sevc ? sevc : 3])
          if (s ~ /^blocker([^a-z]|$)/) cb++
          else if (s ~ /^should-fix([^a-z]|$)/) cs++
          else if (s ~ /^note([^a-z]|$)/) cn++
          else co++
        }
        next
      }
      if (k == "hint") next
      if (sec == "changes" && tolower(line) ~ /^###[ \t]+task[ \t]+[0-9]+/) tk++
      if (sec == "open questions" && line ~ /^[ \t]*[-*][ \t]+\[[ xX]\]/) oq++
    }
    END { print tk + 0, oq + 0, cb + 0, cs + 0, cn + 0, co + 0, sl + 0 }' 2>/dev/null || true)"
  # shellcheck disable=SC2086
  set -- $LG_COUNTS; LG_COUNTS="tasks=${1-} open_questions=${2-} critic_blocker=${3-} critic_should_fix=${4-} critic_note=${5-} critic_other=${6-} slices=${7-}"
}

# approval_edit helpers (1.29.0). The stamped copy: plans/<ID>/.stamped.md, the approved part as stamp wrote it, kept only while
# the ledger is on. lg_stamped (after stamp's mv) writes it and never fails the stamp; lg_edit (after set status executing) compares
# it with the approved part now and sets LG_EDIT (key=value words) and LG_STAMP, or leaves LG_EDIT empty (no event). Both are
# called as `fn 2>/dev/null </dev/null || true`; every step guards itself.
lg_unstamp() {   # ledger off: a stale copy must not survive a re-stamp
  local d f
  case "$plan" in *.plan.md) ;; *) return 0 ;; esac
  d="${plan%.plan.md}"; f="$d/.stamped.md"
  { [ ! -L "$d" ] && [ -d "$d" ] && [ ! -L "$f" ] && [ -f "$f" ]; } || return 0
  rm -f "$f" || return 0
}
lg_stamped() {
  local d f
  case "$plan" in *.plan.md) ;; *) return 0 ;; esac
  d="${plan%.plan.md}"; f="$d/.stamped.md"
  [ ! -L "$d" ] || return 0
  if [ ! -e "$d" ]; then mkdir "$d" || return 0; fi
  { [ -d "$d" ] && [ ! -L "$d" ]; } || return 0
  [ ! -L "$f" ] || return 0
  [ ! -e "$f" ] || [ -f "$f" ] || return 0
  rm -f "$f" || return 0
  otmp=""; otmp="$(plan_tmp)" || { otmp=""; return 0; }
  approved_part < "$btmp" > "$otmp" || return 0
  mv -f "$otmp" "$f" || return 0
  otmp=""
}
# Mode t: the approved part as tagged, normalised lines "<category>\001<section>#<n>\001<line>" (comments dropped; trailing blanks
# stripped; per section leading and trailing blank lines dropped and inner runs collapsed;
# the heading line is part of the stream, so an added or removed section shows). A fence is not special: sections are walked as
# WALK_AWK walks them for validate and lg_counts. Mode f: one line per open-question bullet (Q0 open, Q1 checked) and per
# well-formed critic row (C0, C1 once its response cell holds "human accepted:"), then \001 and the item's identity: a bullet's
# text without the checkbox and without any "->" answer, a row's cells without the response column, whitespace normalised.
LG_EDIT_AWK='
function norm(s) { gsub(/[*_`]/, "", s); return tolower(wtrim(s)) }
function cat_of(n) {
  if (n == "open questions" || n == "critic notes") return "x"
  if (n == "what else uses this") return "what"
  if (n == "must still work") return "must"
  if (n == "changes") return "changes"
  if (n == "tests") return "tests"
  if (n == "risk") return "risk"
  return "other"
}
function emit(c, k, s) { print c "\001" k "\001" s }
function ident(s) { gsub(/[\001-\037]/, " ", s); gsub(/[ \t\r]+/, " ", s); return wtrim(s) }
BEGIN { cat = "other"; key = "preamble#1"; sec = "" }
{
  raw = $0
  k = walk($0)
  if (k == "comment") next
  if (mode == "t") {
    if (k == "heading") {
      name = W_SEC; gsub(/[\001-\037]/, " ", name)
      occ[name]++; key = name "#" occ[name]; cat = cat_of(name); c = 0; pend = 0
      s = raw; gsub(/[ \t\r]+$/, "", s); emit(cat, key, s); next
    }
    s = raw; gsub(/[ \t\r]+$/, "", s)
    if (s == "") { if (c > 0) pend = 1; next }
    if (pend) emit(cat, key, "")
    pend = 0; c++; emit(cat, key, s)
    next
  }
  if (k == "heading") { sec = W_SEC; next }
  if (k == "thead") {
    if (sec == "critic notes") { hn = W_N; respc = 0; for (i = 2; i <= W_N; i++) if (index(tolower(wtrim(W_C[i])), "response")) respc = i }
    next
  }
  if (k == "trow" && sec == "critic notes") {
    if (hn && W_N != hn) next
    rc = respc ? respc : 6; id = ""
    for (i = 1; i <= W_N; i++) if (i != rc) id = id "|" W_C[i]
    print ((index(norm(W_C[rc]), "human accepted:") > 0) ? "C1" : "C0") "\001" ident(id)
    next
  }
  if (k == "text" && sec == "open questions" && raw ~ /^[ \t]*[-*][ \t]+\[[ xX]\]/) {
    q = raw; sub(/^[ \t]*[-*][ \t]+\[[ xX]\]/, "", q); if (i = index(q, "->")) q = substr(q, 1, i - 1)
    print ((raw ~ /^[ \t]*[-*][ \t]+\[[xX]\]/) ? "Q1" : "Q0") "\001" ident(q)
  }
}'
lg_edit() {
  local d f ta tb fa fb dd lines
  LG_EDIT=""; LG_STAMP=""
  case "$plan" in *.plan.md) ;; *) return 0 ;; esac
  d="${plan%.plan.md}"; f="$d/.stamped.md"
  { [ ! -L "$d" ] && [ -d "$d" ] && [ ! -L "$f" ] && [ -f "$f" ] && [ -r "$f" ]; } || return 0
  LG_STAMP="$(stamp_hash_body < "$f")" || { LG_STAMP=""; return 0; }
  LG_STAMP="${LG_STAMP:0:16}"
  ta="$(LC_ALL=C awk -v mode=t "$ISHINT_AWK$WALK_AWK$LG_EDIT_AWK" "$f")" || return 0
  tb="$(body_of "$plan" | approved_part | LC_ALL=C awk -v mode=t "$ISHINT_AWK$WALK_AWK$LG_EDIT_AWK")" || return 0
  fa="$(LC_ALL=C awk -v mode=f "$ISHINT_AWK$WALK_AWK$LG_EDIT_AWK" "$f")" || return 0
  fb="$(body_of "$plan" | approved_part | LC_ALL=C awk -v mode=f "$ISHINT_AWK$WALK_AWK$LG_EDIT_AWK")" || return 0
  dd="$(LC_ALL=C diff <(printf '%s\n' "$ta") <(printf '%s\n' "$tb"); echo "rc:$?")" || return 0
  case "$dd" in *$'\n'rc:[01]|rc:[01]) ;; *) return 0 ;; esac
  lines="$(printf '%s\n' "$dd" | LC_ALL=C awk '
    /^[<>] / {
      r = substr($0, 3); i = index(r, "\001"); if (i == 0) next
      c = substr(r, 1, i - 1); r = substr(r, i + 1); j = index(r, "\001"); if (j == 0) next
      if (c == "x") next
      n++; lc[c]++
      if (!(substr(r, 1, j - 1) in seen)) { seen[substr(r, 1, j - 1)] = 1; ns++ }
    }
    END { print "sections=" ns + 0, "lines=" n + 0, "l_what_else=" lc["what"] + 0, "l_must_still_work=" lc["must"] + 0, "l_changes=" lc["changes"] + 0, "l_tests=" lc["tests"] + 0, "l_risk=" lc["risk"] + 0, "l_other=" lc["other"] + 0 }')" || return 0
  # Pair by identity (kind + text, then the occurrence number of equal text): an item counts when it is in both and gained its mark.
  fa="${fa//$'\n'/$'\002'}"; fb="${fb//$'\n'/$'\002'}"
  LG_EDIT="$lines $(LC_ALL=C awk -v a="$fa" -v b="$fb" 'BEGIN {
    na = split(a, A, "\002"); nb = split(b, B, "\002")
    for (i = 1; i <= na; i++) { if (A[i] == "") continue; t = substr(A[i], 1, 1); k = t substr(A[i], 3); sa[k, ++ca[k]] = substr(A[i], 2, 1) }
    for (i = 1; i <= nb; i++) { if (B[i] == "") continue; t = substr(B[i], 1, 1); k = t substr(B[i], 3); n = ++cb[k]
      if (n <= ca[k] && substr(B[i], 2, 1) == 1 && sa[k, n] == 0) got[t]++ }
    print "answered=" got["Q"] + 0, "accepted=" got["C"] + 0 }')" || { LG_EDIT=""; return 0; }
}

# Every writer of the plan: refused while another session holds its claim live. Each one also calls
# claim_guard_final (D8, claim-lib.sh) right before the mv that replaces the plan, with its temp file
# in the global otmp: stamp and log here, set and reset-executing in plan-lib.sh (write_field,
# restore_approved), replan before its mv -f. That narrows the window to the moment before the mv.
case "$cmd" in stamp|set|reset-executing|log|replan|stub|unstub) claim_guard ;; esac

case "$cmd" in
  claim|release|force-release|claimed)
    claim_paths || die 2 "refusing: a claim needs a plan path ending .plan.md (or a bare ID)"
    HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
    ;;
esac

case "$cmd" in
  claim)
    [ "$#" -eq 3 ] || die 2 "usage: plan-state.sh claim <plan> build|plan"
    cl_purpose="$3"
    case "$cl_purpose" in build|plan) ;; *) die 2 "refusing: the purpose is build or plan" ;; esac
    [ "$HAVE_ME" = 1 ] || die 2 "refusing: no Claude Code session found (no live CLAUDE_PID and no claude ancestor process); a claim belongs to a session"
    [ -d "$(dirname "$plan")" ] || die 2 "refusing: no plans directory at $(dirname "$plan")"
    [ ! -L "$CL_PARENT" ] || die 2 "refusing: $CL_PARENT is a symbolic link"
    [ -d "$CL_PARENT" ] || mkdir "$CL_PARENT" 2>/dev/null || [ -d "$CL_PARENT" ] || die 2 "could not create $CL_PARENT"
    cl_try=0
    # Not a wait: each pass acts on what it sees, and only a lost race (a claim changing under
    # us) leads to another pass.
    while [ "$cl_try" -lt 5 ]; do
      cl_try=$((cl_try + 1))
      # One plain mkdir: it fails when the directory exists, so exactly one racer wins.
      if mkdir "$CL_DIR" 2>/dev/null; then
        claim_write "$cl_purpose"
        echo "claimed $CL_ID for $cl_purpose as $ME_LABEL"
        # 1.16.0: a new build claim warns once when plans/<ID>/ is not git-ignored (check-ignore exit 1;
        # 128, no repo, says nothing): the claim record and the test env file's keys are kept there.
        cl_rc=0; [ "$cl_purpose" != build ] || git -C "$CL_PARENT" check-ignore -q .run.lock 2>/dev/null || cl_rc=$?
        [ "$cl_rc" != 1 ] || echo "warn: plans/$CL_ID/ is not git-ignored; it holds this session's claim record (session id, host name) and per-run keys: add plans/*/ to .gitignore" >&2
        exit 0
      fi
      claim_state
      case "$CL_STATE" in
        none) continue ;;
        mine)
          if [ "$CL_PURPOSE" != "$cl_purpose" ]; then
            claim_write "$cl_purpose" "$CL_PORT"   # a recorded port stays
            echo "already claimed by this session; purpose now $cl_purpose"
          else
            echo "already claimed by this session ($cl_purpose)"
          fi
          exit 0 ;;
        live|unknown) die 10 "claimed by $(claim_holder): another session holds $CL_ID" ;;
        other-host) die 10 "claimed by $(claim_holder); a claim from another host is never taken over — a human can run plan-state.sh force-release $CL_ID" ;;
        resumable)
          if claim_takeover "$cl_purpose" "$CL_PORT"; then echo "resumed claim on $CL_ID ($cl_purpose) as $ME_LABEL"; exit 0; fi ;;
        dead)
          cl_from="$CL_LABEL"
          if claim_takeover "$cl_purpose"; then echo "took over a dead claim from $cl_from on $CL_ID ($cl_purpose) as $ME_LABEL"; exit 0; fi ;;
      esac
    done
    die 10 "could not claim $CL_ID: the claim kept changing under this session; run claimed to see the holder"
    ;;
  release)
    [ "$#" -eq 2 ] || die 2 "usage: plan-state.sh release <plan>"
    claim_state
    case "$CL_STATE" in
      none) echo "not claimed: nothing to release"; exit 0 ;;
      mine) claim_remove ;;
      resumable)
        # This session's own claim from before a resume: take it back, then drop it.
        claim_takeover "${CL_PURPOSE:-build}" || die 10 "the claim on $CL_ID changed while releasing it; run claimed to see the holder"
        claim_remove ;;
      *) die 10 "refusing: $CL_ID is claimed by $(claim_holder) ($CL_STATE); only the session that holds a claim releases it (a human can run plan-state.sh force-release $CL_ID)" ;;
    esac
    echo "released $CL_ID"
    ;;
  force-release)
    # Human only: never pre-approved by any command (tests/jira/test-hygiene.sh pins it).
    [ "$#" -eq 2 ] || die 2 "usage: plan-state.sh force-release <plan>"
    claim_state
    if [ "$CL_STATE" = none ]; then echo "not claimed: nothing to release"; exit 0; fi
    claim_remove
    echo "force-released $CL_ID (was $CL_STATE ${CL_LABEL:-unknown} ${CL_HOST:-unknown})"
    ;;
  claimed)
    [ "$#" -eq 2 ] || die 2 "usage: plan-state.sh claimed <plan>"
    claim_state
    case "$CL_STATE" in
      none) echo "not claimed" ;;
      mine) echo "mine" ;;
      live) echo "live $CL_LABEL $CL_HOST" ;;
      unknown) echo "live unknown unknown" ;;
      dead|resumable) echo "dead $CL_LABEL" ;;
      other-host) echo "other-host $CL_LABEL $CL_HOST" ;;
    esac
    ;;
esac

case "$cmd" in
  claim|release|force-release|claimed) ;;
  stamp)
    if [ -n "${3:-}" ]; then ticket="$3"; else plan_base; ticket="$PLAN_BASE"; fi
    # The ticket lands in the header, so it must not carry a newline or anything odd.
    if has_eol "$ticket" || ! re_ok "$ticket" '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
      die 2 "refusing: ticket must match [A-Za-z0-9][A-Za-z0-9._-]* (a key like PROJ-142 or a PRD basename)"
    fi
    # A stub is not a plan: stamp would overwrite it with an approvable one (1.19.0).
    if is_stub "$plan"; then die 2 "refusing: $plan is a stub (stub: $STUB_KIND), not a plan; nothing written — the next planning run replaces it once the ticket is ready"; fi
    # Guards first; the plan is only replaced after every one passes.
    if has_block "$plan" && ! has_close "$plan"; then
      die 3 "header block not closed in $plan — no line is exactly '-->' at column 0; nothing written"
    fi
    btmp="$(plan_tmp)"; body_of "$plan" > "$btmp"
    pc="$(progress_count "$plan")"
    if [ "$pc" -gt 1 ]; then
      die 3 "more than one '$PROGRESS' line in $plan — keep exactly one, after the plan; nothing written"
    fi
    if [ "$pc" -eq 1 ] && ! has_block "$plan"; then
      die 3 "stamp adds the progress line itself; remove it from the plan; nothing written"
    fi
    if [ -z "$(approved_part < "$btmp" | LC_ALL=C tr -d ' \t\r\n\f\v')" ]; then
      die 3 "empty plan body in $plan — nothing to stamp; nothing written"
    fi
    if [ "$pc" -eq 0 ]; then
      # Give the run a fixed place to log progress, outside the approved part.
      { if [ -n "$(tail -n1 "$btmp")" ]; then echo; fi
        printf '%s\n' "$PROGRESS" '## Progress'; } >> "$btmp"
    else
      # Re-stamp: the line must be followed by "## Progress" and then the log. The log is dropped
      # because a re-stamp is a new approval and a new run.
      dropped="$(awk -v re="$PROGRESS_AWK" '
        f==0 && $0 ~ re {f=1; next}
        f==1 && $0 ~ /^[ \t\r]*$/ {next}
        f==1 {if ($0 ~ /^## Progress[ \t\r]*$/) {f=2; next} else {f=-1; exit}}
        f==2 && $0 !~ /^[ \t\r]*$/ {n++}
        END {if (f==-1 || f==1) print "bad"; else print n+0}' "$btmp")"
      if [ "$dropped" = bad ]; then
        die 3 "the '$PROGRESS' line in $plan must be followed by '## Progress' — fix or remove it; nothing written"
      fi
      { approved_part < "$btmp"; printf '%s\n' "$PROGRESS" '## Progress'; } > "$btmp.new"
      mv "$btmp.new" "$btmp"
      if [ "$dropped" -gt 0 ]; then echo "dropped $dropped progress log line(s)" >&2; fi
    fi
    # Jira plans: the fingerprint of the ticket text the plan was built from, written by
    # jira-context.sh build. All three lines are checked before anything is written.
    fp_lines=""
    case "$plan" in
      *.plan.md)
        fpf="${plan%.plan.md}/fingerprint"
        if [ -f "$fpf" ]; then
          fp_lines="$(read_fingerprint "$fpf")" || die 2 "refusing: $fpf is malformed (want ticket_fingerprint: sha256:<64 hex>, fingerprint_at: <ISO UTC>, fingerprint_source: ${FP_SOURCES// /|}); nothing written"
        fi ;;
    esac
    # The stamp's hash (stamped-sha256:): records the text, never approves it (plan-lib.sh read_plan_hash).
    h="$(stamp_hash_body < "$btmp")"
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    otmp="$(plan_tmp)"
    { printf '%s\n' "$MARKER"
      printf 'ticket: %s\n' "$ticket"
      printf 'status: pending\n'
      printf 'plan_hash: %s%s\n' "$STAMPED_PREFIX" "$h"
      if [ -n "$fp_lines" ]; then printf '%s\n' "$fp_lines"; fi
      # Only a plan whose "## PR slices" section holds at least one slice row (slices_part prints
      # one line per slice) gets the field. A plan with no section, or one that keeps only the
      # template's hint row, gets none: its header is byte-identical to a pre-1.6.0 one, and no
      # line reads as slice 1.
      sl_rows="$(approved_part < "$btmp" | slices_part 2>/dev/null || true)"
      if [ -n "$sl_rows" ]; then printf 'slice: 1\n'; fi
      printf 'branch:\n'; printf 'pr:\n'
      printf 'updated: %s\n' "$now"
      printf '%s\n' '-->'
      cat "$btmp"; } > "$otmp"
    claim_guard_final   # D8: the claim afresh, right before the mv (exit 10 leaves the plan as it was)
    mv "$otmp" "$plan"
    if asdlc_ledger_on; then
      lg_stamped 2>/dev/null </dev/null || true   # the stamped copy (1.29.0); never changes stamp's output or exit
      lg_id; lg_counts
      # shellcheck disable=SC2086
      asdlc_ledger plan_stamp "id=${LG_ID-}" "sha=${h:0:16}" $LG_COUNTS
    else
      lg_unstamp 2>/dev/null </dev/null || true   # ledger off: drop an older stamped copy (1.29.0)
    fi
    echo "stamped $plan (pending, $STAMPED_PREFIX${h:0:12}…)"
    ;;
  check)
    compute_state
    echo "$STATE"
    if [ -n "$STATE_MSG" ]; then echo "$STATE_MSG" >&2; fi
    exit "$STATE_CODE"
    ;;
  set)
    [ "$#" -ge 3 ] && [ -n "$3" ] || die 2 "field required (status|branch|pr)"
    field="$3"; val="${4-}"
    case "$field" in
      status|branch|pr) ;;
      slice) die 2 "refusing: slice is changed only by run-state.sh next-slice, once the slice's PR is merged" ;;
      ticket_fingerprint|fingerprint_at|fingerprint_source)
        die 2 "refusing: $field is copied by stamp from the fingerprint file; re-plan to change it" ;;
      *) echo "field must be status|branch|pr" >&2; exit 2 ;;
    esac
    # Validate the value before touching the file: it is written into the header.
    if has_eol "$val"; then die 2 "refusing: the $field value contains a newline or carriage return"; fi
    case "$field" in
      status)
        case "$val" in
          approved) die 2 "refusing: only a human approves, with /asdlc:plan approve (plan-approve.sh)" ;;
          needs-info|blocked) die 2 "refusing: only 'plan-state.sh stub' writes $val (a stub is not a plan)" ;;
          executing|waiting|done|failed|pending|skip|rejected|stale) ;;
          *) die 2 "refusing: unknown status '$val' (allowed: pending|executing|waiting|done|failed|skip|rejected|stale)" ;;
        esac ;;
      branch)
        re_ok "$val" '^[A-Za-z0-9._/-]*$' || die 2 "refusing: branch may only contain [A-Za-z0-9._/-]" ;;
      pr)
        [ -z "$val" ] || re_ok "$val" '^https://[^[:space:]]+$' || die 2 "refusing: pr must be empty or an https:// URL with no whitespace" ;;
    esac
    has_block "$plan" || die 16 "no header block in $plan — run 'plan-state.sh stamp' first"
    if [ "$(hdr_count "$plan" stub)" -gt 0 ]; then
      # A stub (or a file that claims to be one): only the human's way out is allowed (see Stubs).
      is_stub "$plan" && [ "$(hdr_count "$plan" stub)" -eq 1 ] || die 2 "refusing: $plan has a stub: line but is not the shape of a stub; nothing written — delete the file"
      { [ "$field" = status ] && { [ "$val" = skip ] || [ "$val" = rejected ]; }; } \
        || die 2 "refusing: $plan is a stub, not a plan; only 'set status skip|rejected' parks it"
      otmp="$(plan_tmp)"; now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      lg_from=""; if asdlc_ledger_on; then lg_from="$(hdr_get "$plan" status 2>/dev/null || true)"; fi
      V="$val" NOW="$now" awk '
        NR==1 {inb=1; print; next}
        inb && /^-->[ \t]*$/ {if (!s) print "status: " ENVIRON["V"]; inb=0; print; next}
        inb && $1=="stub:" {next}
        inb && $1=="status:" {print "status: " ENVIRON["V"]; s=1; next}
        inb && $1=="updated:" {print "updated: " ENVIRON["NOW"]; next}
        {print}' "$plan" > "$otmp"
      claim_guard_final
      mv "$otmp" "$plan"
      if asdlc_ledger_on; then lg_id; asdlc_ledger plan_status "id=${LG_ID-}" "from=${lg_from-}" "to=${val-}"; fi
      echo "set status=$val on $plan (a stub, parked: no stub line, the stub body kept)"
      exit 0
    fi
    if [ "$field" = status ]; then
      compute_state
      case "$val" in
        executing)
          [ "$STATE" = RUNNABLE ] || die 2 "refusing: executing needs a RUNNABLE plan (this one is $STATE)" ;;
        waiting)
          [ "$STATE" = EXECUTING ] || die 2 "refusing: waiting only follows executing (this plan is $STATE)"
          slice_info || die 2 "refusing: cannot tell which slice this is (see above)"
          [ "$SL_CUR" -lt "$SL_N" ] || die 2 "refusing: waiting needs a later slice (this plan is on slice $SL_CUR of $SL_N)" ;;
        done|failed)
          # failed never enables execution, so it is also allowed from executing + EDITED.
          [ "$STATE" = EXECUTING ] || { [ "$val" = failed ] && [ "$STATE" = EDITED ] && [ "$(hdr_get "$plan" status)" = executing ]; } || die 2 "refusing: '$val' only follows executing (this plan is $STATE)" ;;
      esac
    fi
    lg_from=""; if asdlc_ledger_on; then lg_from="$(hdr_get "$plan" status 2>/dev/null || true)"; fi
    write_field "$field" "$val"
    if [ "$field" = status ] && asdlc_ledger_on; then
      lg_id; lg_sha=""; [ -z "${STORED_HASH-}" ] || lg_sha="${STORED_HASH:0:16}"
      asdlc_ledger plan_status "id=${LG_ID-}" "from=${lg_from-}" "to=${val-}" "sha=${lg_sha-}"
      if [ "$val" = executing ]; then
        lg_edit 2>/dev/null </dev/null || LG_EDIT=""
        # shellcheck disable=SC2086
        [ -z "${LG_EDIT-}" ] || asdlc_ledger approval_edit "id=${LG_ID-}" "sha=${lg_sha-}" "stamp=${LG_STAMP-}" $LG_EDIT
      fi
    fi
    echo "set $field=$val on $plan"
    ;;
  reset-executing)
    compute_state
    case "$STATE" in
      EXECUTING) ;;
      MISSING) die 16 "no header block in $plan — nothing to reset" ;;
      *) die 2 "refusing: $plan is $STATE, not EXECUTING — reset-executing only recovers a crashed run" ;;
    esac
    # Compare-and-set: the approval only carries over if the approved body is untouched.
    [ -n "$STORED_HASH" ] || die 11 "$plan has no approval hash: it was never approved with /asdlc:plan approve — have a human approve it"
    if [ "$CUR_HASH" != "$STORED_HASH" ]; then
      die 11 "the approved part of the plan changed during the crashed run — re-stamp ('plan-state.sh stamp') and have a human re-approve"
    fi
    rc=0; restore_approved EXECUTING "" || rc=$?
    [ "$rc" -eq 0 ] || die 11 "the approved part of the plan changed during the crashed run — re-stamp ('plan-state.sh stamp') and have a human re-approve"
    if asdlc_ledger_on; then lg_id; asdlc_ledger plan_status "id=${LG_ID-}" "from=executing" "to=approved" "sha=${STORED_HASH:0:16}"; fi
    echo "reset $plan: executing -> approved"
    # A crashed run's dead claim goes with the reset (claim_guard set CL_STATE; a live one refused above).
    case "${CL_STATE:-none}" in
      dead|resumable)
        if claim_reap; then echo "released a dead claim from ${CL_LABEL:-unknown} on $CL_ID"
        else echo "warn: the claim on $CL_ID changed while releasing it; left in place" >&2; fi ;;
    esac
    ;;
  stub-kind)
    [ "$#" -eq 2 ] || die 2 "usage: plan-state.sh stub-kind <plan>"
    # The one reader of "is this a stub?": the shape check is_stub, never a raw stub: header line.
    if is_stub "$plan"; then printf '%s\n' "$STUB_KIND"; fi
    exit 0
    ;;
  get) [ "$#" -ge 3 ] && [ -n "$3" ] || die 2 "field required"; hdr_get "$plan" "$3" ;;
  slice)
    [ -f "$plan" ] || die 2 "no such plan: $plan"
    has_block "$plan" || die 16 "no header block in $plan — run 'plan-state.sh stamp' first"
    slice_info || exit 2
    echo "SLICE $SL_CUR/$SL_N tasks $SL_TASKS"
    ;;
  log)
    # The only writer of Progress lines. The orchestrator calls it with the verdict an agent returned;
    # agents never edit the plan. One line is appended at the very end of the file, which is always
    # below the progress line, so the approved part and its hash are untouched. Same temp-and-move
    # write as write_field. Usage: log <plan> <task> <ROLE> <VERDICT> [note]
    [ -f "$plan" ] || die 2 "no such plan: $plan"
    [ "$#" -ge 5 ] || die 2 "usage: plan-state.sh log <plan> <task> <ROLE> <VERDICT> [note]"
    lg_task="$3"; lg_role="$4"; lg_verd="$5"; lg_note="${6-}"
    case "$lg_role $lg_verd" in
      "EXECUTOR DONE"|"EXECUTOR BLOCKED"|"REVIEW APPROVED"|"REVIEW CHANGES_REQUESTED"|"TEST PASS"|"TEST FAIL") ;;
      *) die 2 "refusing: '$lg_role $lg_verd' is not one of: EXECUTOR DONE, EXECUTOR BLOCKED, REVIEW APPROVED, REVIEW CHANGES_REQUESTED, TEST PASS, TEST FAIL" ;;
    esac
    [ "$#" -le 6 ] || die 2 "refusing: one note argument only (quote it)"
    if has_eol "$lg_task" || ! re_ok "$lg_task" '^[1-9][0-9]{0,3}$'; then die 2 "refusing: the task must be a whole number like 3"; fi
    re_ok "$lg_note" '^[^[:cntrl:]]*$' || die 2 "refusing: the note contains a newline or a control character"
    has_block "$plan" || die 16 "no header block in $plan — run 'plan-state.sh stamp' first"
    [ "$(progress_count "$plan")" -eq 1 ] || die 2 "refusing: $plan has no single '$PROGRESS' line (stamp adds it)"
    lg_part="$(body_of "$plan" | approved_part)"
    printf '%s\n' "$lg_part" | LGN="$lg_task" awk '$0 ~ ("^### Task " ENVIRON["LGN"] "([^0-9]|$)") {f=1} END {exit !f}' \
      || die 2 "refusing: $plan has no '### Task $lg_task' above its progress line"
    # Cut at 300 bytes, then drop a multibyte character the cut split (agents write em dashes) and any
    # other invalid byte: a broken line makes awk fail in check. iconv -c exits 1 when it dropped bytes,
    # so keep its output anyway. With no iconv, keep printable ASCII only.
    lg_note="$(printf '%s' "$lg_note" | LC_ALL=C cut -b1-300)"
    if command -v iconv >/dev/null 2>&1; then
      lg_note="$(printf '%s' "$lg_note" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null || true)"
    else
      lg_note="$(printf '%s' "$lg_note" | LC_ALL=C tr -cd ' -~')"
    fi
    # Nothing valid left (an empty note, or invalid bytes only): log "no note", never the raw bytes.
    [ -n "$lg_note" ] || lg_note="no note"
    otmp="$(plan_tmp)"
    { cat "$plan"
      if [ -n "$(tail -c1 "$plan")" ]; then echo; fi
      printf -- '- Task %s: %s %s — %s\n' "$lg_task" "$lg_role" "$lg_verd" "$lg_note"; } > "$otmp"
    claim_guard_final   # D8
    mv "$otmp" "$plan"
    if asdlc_ledger_on; then lg_id; asdlc_ledger plan_log "id=${LG_ID-}" "task=${lg_task-}" "role=${lg_role-}" "verdict=${lg_verd-}"; fi
    echo "logged Task $lg_task: $lg_role $lg_verd"
    ;;
  report-id)
    # The id that names this plan's review report, plans/pr-review-<id>.md, and its review-pr --id:
    # <KEY>, or <KEY>-s<k> on slice k > 1. Read-only. The one place this rule is written down.
    [ -f "$plan" ] || die 2 "no such plan: $plan"
    has_block "$plan" || die 16 "no header block in $plan — run 'plan-state.sh stamp' first"
    slice_hdr_ok || die 2 "the slice header is not a whole number from 1 to 999"
    rid_key="$(hdr_get "$plan" ticket)"; if [ -z "$rid_key" ]; then plan_base; rid_key="$PLAN_BASE"; fi
    rid_k="$(hdr_get "$plan" slice)"; [ -n "$rid_k" ] || rid_k=1
    if [ "$((10#$rid_k))" -gt 1 ]; then echo "$rid_key-s$((10#$rid_k))"; else echo "$rid_key"; fi
    ;;
  validate)
    [ -f "$plan" ] || die 2 "no such plan: $plan"
    do_validate || exit $?
    ;;
  diff-approved)
    # Read-only (see the header). Writes nothing, not even a temp file.
    [ "$#" -eq 2 ] || die 2 "usage: plan-state.sh diff-approved <plan>"
    [ -f "$plan" ] || die 2 "no such plan: $plan"
    has_block "$plan" || die 16 "no header block in $plan — run 'plan-state.sh stamp' first"
    case "$plan" in *.plan.md) ;; *) die 2 "refusing: $plan is not a *.plan.md file, so no approved copy is kept for it" ;; esac
    [ "$(hdr_count "$plan" plan_hash)" -eq 1 ] || die 2 "refusing: $plan has no single plan_hash line — re-stamp and approve it"
    read_plan_hash
    [ -n "$STORED_HASH" ] || die 2 "$plan has no approval hash (never approved with /asdlc:plan approve): there is no approved text to compare with — read the whole plan"
    da_dir="${plan%.plan.md}"; da_copy="$da_dir/.approved.md"
    [ ! -L "$da_dir" ] && [ ! -L "$da_copy" ] || die 2 "refusing: $da_dir or $da_copy is a symbolic link"
    [ -f "$da_copy" ] || die 2 "no approved copy at $da_copy (plans approved before 1.17.0 have none): read the whole plan"
    # Either approval formula (v2 with a progress line, legacy without): the copy is the approved part.
    if [ "$(hash_body 1 < "$da_copy")" != "$STORED_HASH" ] && [ "$(hash_body 0 < "$da_copy")" != "$STORED_HASH" ]; then
      die 2 "$da_copy is not the text this plan's approval hash covers (an older approval, or edited): read the whole plan"
    fi
    da_rc=0
    LC_ALL=C diff -u -L "approved ($da_copy)" -L "current ($plan)" "$da_copy" <(body_of "$plan" | approved_part) || da_rc=$?
    case "$da_rc" in
      0) echo "no change since approval" ;;
      1) exit 1 ;;
      *) die 2 "diff failed (exit $da_rc)" ;;
    esac
    ;;
  replan)
    [ -f "$plan" ] || die 2 "no such plan: $plan"
    case "$plan" in *.plan.md) ;; *) die 2 "refusing: $plan is not a *.plan.md file" ;; esac
    if has_block "$plan" && [ "$(hdr_get "$plan" status)" = executing ]; then
      die 2 "refusing: $plan is executing — wait for the run, or 'run-state.sh reset-executing' after a crash"
    fi
    # A stub is not a plan: moving it would overwrite a .prev that holds a human's answers (1.19.0).
    if is_stub "$plan"; then die 2 "refusing: $plan is a stub (stub: $STUB_KIND), not a plan; there is nothing to re-plan — fix the ticket in Jira; the next /asdlc:jira-run re-checks it"; fi
    prev="${plan%.plan.md}.plan.prev.md"
    claim_guard_final   # D8
    mv -f "$plan" "$prev"
    echo "moved $plan to $prev; the next planning run will re-plan it, reusing the answers in $prev"
    ;;
  stub)
    [ "$#" -eq 4 ] || die 2 "usage: plan-state.sh stub <plan> needs-info|blocked <reason>  (quote the reason)"
    stub_kind="$3"; stub_reason="$4"
    case "$stub_kind" in needs-info|blocked) ;; *) die 2 "refusing: a stub is needs-info or blocked" ;; esac
    case "$plan" in *.plan.md) ;; *) die 2 "refusing: $plan is not a *.plan.md file" ;; esac
    plan_base; stub_ticket="$PLAN_BASE"
    if has_eol "$stub_ticket" || ! re_ok "$stub_ticket" '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
      die 2 "refusing: the ticket must match [A-Za-z0-9][A-Za-z0-9._-]*"
    fi
    [ -n "$stub_reason" ] || die 2 "refusing: the reason is empty"
    re_ok "$stub_reason" '^[^[:cntrl:]]*$' || die 2 "refusing: the reason must be one printable line (no newline or control character)"
    [ "$(printf '%s' "$stub_reason" | LC_ALL=C wc -c | tr -d ' ')" -le 300 ] || die 2 "refusing: the reason is longer than 300 bytes"
    printf '%s\n' "$stub_reason" | awk -v re="$PROGRESS_AWK" '$0 ~ re {bad=1} END {exit bad}' || die 2 "refusing: the reason may not be the progress line"
    [ -d "$(dirname "$plan")" ] && [ ! -L "$(dirname "$plan")" ] || die 2 "refusing: no plans directory at $(dirname "$plan"), or it is a symbolic link"
    if [ -e "$plan" ] || [ -L "$plan" ]; then
      [ ! -L "$plan" ] || die 2 "refusing: $plan is a symbolic link"
      if ! is_stub "$plan"; then
        compute_state
        if [ "$STATE" = MISSING ]; then die 2 "refusing: $plan is not an asdlc plan file, not a stub; nothing written"; fi
        die 2 "refusing: $plan is $STATE, not a stub; nothing written"
      fi
    fi
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    otmp="$(plan_tmp)"
    { printf '%s\n' "$MARKER"
      printf 'ticket: %s\n' "$stub_ticket"
      printf 'status: %s\n' "$stub_kind"
      printf 'stub: %s\n' "$stub_kind"
      printf 'updated: %s\n' "$now"
      printf '%s\n' '-->'
      printf '# %s: stub (%s)\n\n%s\n\n' "$stub_ticket" "$stub_kind" "$stub_reason"
      printf 'This is a stub, not a plan. asdlc re-checks the ticket on every planning run; it cannot be approved.\n'; } > "$otmp"
    claim_guard_final   # D8
    mv "$otmp" "$plan"
    echo "stubbed $plan ($stub_kind)"
    ;;
  unstub)
    [ "$#" -eq 2 ] || die 2 "usage: plan-state.sh unstub <plan>"
    case "$plan" in *.plan.md) ;; *) die 2 "refusing: $plan is not a *.plan.md file" ;; esac
    if [ ! -e "$plan" ] && [ ! -L "$plan" ]; then echo "nothing to remove: no $plan"; exit 0; fi
    [ ! -L "$plan" ] || die 2 "refusing: $plan is a symbolic link"
    is_stub "$plan" || die 2 "refusing: $plan is not a stub; nothing moved"
    us_dir="${plan%.plan.md}"
    [ ! -L "$us_dir" ] || die 2 "refusing: $us_dir is a symbolic link; nothing moved"
    [ -d "$us_dir" ] || mkdir "$us_dir" 2>/dev/null || [ -d "$us_dir" ] || die 2 "could not create $us_dir; nothing moved"
    { [ ! -L "$us_dir/last-stub.md" ] && [ ! -d "$us_dir/last-stub.md" ]; } \
      || die 2 "refusing: $us_dir/last-stub.md is a symbolic link or a directory; nothing moved"
    claim_guard_final   # D8
    mv -f "$plan" "$us_dir/last-stub.md"
    echo "unstubbed $plan: moved to $us_dir/last-stub.md"
    ;;
  progress)
    [ -f "$plan" ] || die 2 "no such plan: $plan"
    # Only the entry grammar counts; everything else below the line is ignored.
    body_of "$plan" | awk -v re="$PROGRESS_AWK" '
      f == 0 && $0 ~ re {f = 1; next}
      f == 1 && $0 ~ /^- Task [0-9]+: (EXECUTOR (DONE|BLOCKED)|REVIEW (APPROVED|CHANGES_REQUESTED)|TEST (PASS|FAIL)) — / {
        n = $3; sub(/:$/, "", n); n = n + 0
        v = $4 " " $5
        print n, v
      }' | awk '{ n = $1; sub(/^[0-9]+ /, ""); last[n] = $0; if (!(n in seen)) { seen[n] = 1; order[++c] = n } }
                END { for (i = 1; i <= c; i++) print order[i] "\t" last[order[i]] }' \
      | sort -n | awk -F'\t' '{ print "Task " $1 ": " $2 }'
    ;;
  *)   echo "unknown command: $cmd" >&2; exit 2 ;;
esac
