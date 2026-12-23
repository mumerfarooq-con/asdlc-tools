#!/usr/bin/env bash
# HUMAN ONLY. The one place a plan becomes approved: validate, keep a copy of the approved part,
# write the approval hash (approved-sha256:, plan-lib.sh read_plan_hash), status=approved. stamp's own
# hash is of another kind, so no plan is RUNNABLE until this script has run on it (1.17.0).
# It is in its own script so that "never pre-approved" is one plain rule: no command's
# allowed-tools may mention plan-approve.sh (tests/jira/test-hygiene.sh checks every command). /asdlc:plan approve is its only caller, so the harness asks the human to
# confirm each call. Nothing an agent runs may call it, and plan-state.sh has no approve.
# Usage: plan-approve.sh <plan>   (<plan> is a path, or a bare id meaning ./plans/<ID>.plan.md)
# The copy (1.17.0): plans/<ID>/.approved.md, next to plans/<ID>.plan.md (the per-plan directory, which
# should be git-ignored, as plans/*/), is replaced at each approval with the approved part just
# approved. 'plan-state.sh diff-approved' diffs it against the plan, and /asdlc:plan approve shows that
# diff before re-approving an EDITED plan. A plan path not ending .plan.md gets no copy (a warning).
# A symlinked plans/<ID>, or a copy that is a symbolic link or a directory, refuses the approval.
# A copy that is not git-ignored is kept with a warning on stderr (exit 0 all the same).
# A stub (plan-state.sh stub: needs-info or blocked) is refused first, with exit 2, before validation and
# before any copy is written, and so is any plan that checks NEEDS_INFO or BLOCKED (1.19.0).
# Exit codes: 0 approved; 2 refused or bad input (also: a stub, the copy could not be written, or the plan
# changed while it was being approved; the plan is not approved then); 16 no header block; 20 plan
# INVALID (nothing written).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/plan-lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/worktree-lib.sh"
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)

# Explicit, not ${1:?}: the EXIT trap in plan-lib.sh would turn that failure into exit 0.
[ $# -eq 1 ] || die 2 "usage: plan-approve.sh <plan file or ticket id>"
plan="$1"
# Same id rule as plan-state.sh: a bare ID (no '/', not ending .md) means ./plans/<ID>.plan.md.
case "$plan" in
  */*|*.md) ;;
  *) if has_eol "$plan" || ! re_ok "$plan" '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
       die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
     fi
     plan="./plans/$plan.plan.md" ;;
esac

[ -f "$plan" ] || die 2 "no such plan: $plan"
# A stub is never approvable (1.19.0): checked before the plan is validated and before any copy is written.
# NEEDS_INFO and BLOCKED are refused whatever the header says, a hand-set status included.
compute_state
case "$STATE" in
  NEEDS_INFO|BLOCKED) die 2 "refusing: a stub is not a plan: fix the ticket in Jira; the next /asdlc:jira-run re-checks it ($plan is $STATE; nothing approved)" ;;
esac
vrc=0; do_validate || vrc=$?
[ "$vrc" -eq 0 ] || exit 20
compute_state
can=0
case "$STATE" in
  PENDING) can=1 ;;
  # The ticket changed after approval: the plan was built from text that is gone, so it is
  # re-planned, not re-approved.
  STALE) die 2 "refusing: $plan is STALE (the ticket changed after approval) — re-plan it ('/asdlc:plan replan'), then approve the new plan" ;;
  # a human edit of an approved plan: re-approvable, but not a tampered header or progress line
  EDITED) if [ "$(hdr_get "$plan" status)" = approved ] && [ "$(hdr_count "$plan" status)" -eq 1 ] \
             && [ "$(hdr_count "$plan" plan_hash)" -eq 1 ] && [ "$(progress_count "$plan")" -le 1 ] \
             && [ "$(hdr_count "$plan" ticket_fingerprint)" -le 1 ] && [ "$(hdr_count "$plan" fingerprint_at)" -le 1 ] \
             && [ "$(hdr_count "$plan" fingerprint_source)" -le 1 ] && slice_hdr_ok; then can=1; fi ;;
  MISSING) die 16 "no header block in $plan — run 'plan-state.sh stamp' first" ;;
esac
[ "$can" -eq 1 ] || die 2 "refusing: $plan is $STATE; approve needs a pending plan, or an approved plan the human edited"
# The copy first, then the hash, then the status. A crash after the copy leaves a copy that does not
# match the stored hash (diff-approved refuses it); one between hash and status leaves the plan
# EDITED or PENDING, never RUNNABLE by accident.
case "$plan" in
  *.plan.md)
    ap_dir="${plan%.plan.md}"
    [ ! -L "$ap_dir" ] || die 2 "refusing: $ap_dir is a symbolic link; nothing approved"
    [ -d "$ap_dir" ] || mkdir "$ap_dir" 2>/dev/null || [ -d "$ap_dir" ] || die 2 "could not create $ap_dir; nothing approved"
    { [ ! -L "$ap_dir/.approved.md" ] && [ ! -d "$ap_dir/.approved.md" ]; } \
      || die 2 "refusing: $ap_dir/.approved.md is a symbolic link or a directory; nothing approved"
    btmp="$(mktemp "$ap_dir/.approved.md.tmp.XXXXXX")" || die 2 "could not write in $ap_dir; nothing approved"
    body_of "$plan" | approved_part > "$btmp"
    # The copy must be exactly the text this approval hashes: a plan changed since the check is refused.
    [ "$(hash_body "$(progress_count "$plan")" < "$btmp")" = "$CUR_HASH" ] \
      || die 2 "refusing: $plan changed while it was being approved; nothing approved — run approve again"
    mv -f "$btmp" "$ap_dir/.approved.md" || die 2 "could not write $ap_dir/.approved.md; nothing approved"
    btmp=""
    # Warn (and go on) when the copy is not git-ignored (check-ignore exit 1; 128, no repository, says nothing).
    ap_rc=0; git -C "$ap_dir" check-ignore -q .approved.md 2>/dev/null || ap_rc=$?
    [ "$ap_rc" != 1 ] || echo "warn: plans/$(basename "$ap_dir")/ is not git-ignored, so the approved copy could be committed: add plans/*/ to .gitignore" >&2 ;;
  *) echo "warn: $plan does not end .plan.md, so no approved copy is kept (diff-approved cannot show a later edit)" >&2 ;;
esac
write_field plan_hash "$APPROVED_PREFIX$CUR_HASH"
write_field status approved
echo "approved $(hdr_get "$plan" ticket) ($APPROVED_PREFIX${CUR_HASH:0:12}…)"
