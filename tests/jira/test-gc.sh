#!/usr/bin/env bash
# run-state.sh gc (1.16.0, S4 Task 1): the read-only findings, one per line with a kind tag (orphan-worktree,
# dirty-worktree, dead-claim, other-host-claim, stale-run, tmp-file, env-file-orphan), and gc --remove
# <kind> <target> (human only), which removes exactly one finding: a worktree only when clean (never
# --force), a dead or other-host claim through claim_reap, a stale run registration, an old temp file,
# an orphan test env file. Synthetic sessions only, as in test-run-claims.sh: every call sets its own
# CLAUDE_PID and CLAUDE_CODE_SESSION_ID. Session A is this test shell ($$); session B is a "holder"
# process (a cat blocked on a FIFO, killed by the trap); a dead PID is a finished `true`. No sleeps:
# old files are dated with touch -t.
. "$(dirname "$0")/helpers.sh"
RS="$S/run-state.sh"; PS="$SHARED/plan-state.sh"
rs_() { "$BASH" "$RS" "$@"; }
ps_() { "$BASH" "$PS" "$@"; }

HOLDERS=()
gc_cleanup() {
  local p
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do wait "$p" 2>/dev/null; done
  cleanup
}
trap gc_cleanup EXIT

SID_A="aaaa1111-test-session-a"; SID_B="bbbb2222-test-session-b"; SID_D="dddd4444-test-session-d"
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A"
unset ASDLC_SESSION_COMM
HOST="$(uname -n | LC_ALL=C tr -c 'A-Za-z0-9._\n-' '_')"
LABEL_B="bbbb2222@${HOST%%.*}"

FIFO_DIR="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$FIFO_DIR"); mkfifo "$FIFO_DIR/hold"
new_holder() { cat "$FIFO_DIR/hold" >/dev/null 2>&1 & HOLDERS+=($!); HOLDER=$!; }
new_holder; PID_B="$HOLDER"
true & DEAD=$!; wait "$DEAD"

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }

# A sandbox repo with one commit on main, pushed to a local bare "origin" (its HEAD set to main, so a
# default branch of master in the git config changes nothing).
git_sandbox() {
  sandbox "$@"
  echo base > README; git add README; git commit -qm base
  git init -q --bare "$SB/origin.git"; git -C "$SB/origin.git" symbolic-ref HEAD refs/heads/main
  git remote add origin "$SB/origin.git"; git push -q -u origin main
  mkdir -p plans
  # what test-env.sh write adds (so a test env file and its temp files never make a worktree dirty)
  printf '.asdlc/test.env\n.asdlc/.test.env.tmp.*\n' >> .git/info/exclude
}
human_status() { sed "1,/^-->/s/^status: .*/status: $2/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
plan() {  # <ID> [status]: a stamped plan, human-set to status (default approved)
  printf '# %s: plan\n\n## Changes\n### Task 1\nDo it.\n' "$1" > "plans/$1.plan.md"
  "$PS" stamp "plans/$1.plan.md" >/dev/null; human_status "plans/$1.plan.md" "${2:-approved}"
}
built() {  # <ID>: an approved plan with its branch in .worktrees/<ID> (start-branch)
  plan "$1"; as_a rs_ start-branch "plans/$1.plan.md" "work" >/dev/null 2>&1 || nok "start-branch $1 failed"
}
finished() {  # <ID> <done|failed>: the status a build ends with
  as_a ps_ set "plans/$1.plan.md" status executing >/dev/null; as_a ps_ set "plans/$1.plan.md" status "$2" >/dev/null
}
reg() { printf 'plans/.runs/%s/owner' "$1"; }
rec_set() {  # <owner file> <key> <value>
  K="$2:" V="$3" awk '$1 == ENVIRON["K"] {print ENVIRON["K"] " " ENVIRON["V"]; next} {print}' "$1" > "$1.t" && mv "$1.t" "$1"
}
rec_del() { K="$2:" awk '$1 != ENVIRON["K"]' "$1" > "$1.t" && mv "$1.t" "$1"; }
other_host() {  # <owner file>: what a record from another machine looks like
  rec_set "$1" host elsewhere.example; rec_del "$1" machine; rec_del "$1" machine_h; printf 'machine: OTHER-MACHINE-0001\n' >> "$1"
}
has_line() {  # <output> <line> [what]
  if printf '%s\n' "$1" | grep -qxF -- "$2"; then ok; else nok "${3:-output} lacks the line [$2]: $1"; fi
}
lacks_line() {
  if printf '%s\n' "$1" | grep -qxF -- "$2"; then nok "${3:-output} has the line [$2]"; else ok; fi
}
nlines() { if [ -z "$1" ]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }
envfile() { mkdir -p "$1/.asdlc"; printf 'ASDLC_RUN_KEY=%s\nASDLC_TEST_DB_SUFFIX=_x\nASDLC_TEST_PORT=8100\n' "$2" > "$1/.asdlc/test.env"; }
# Everything gc could remove, and the worktrees git knows: equal before and after means nothing was removed.
snap() {
  ( cd "$SB" && { find plans .asdlc .worktrees -maxdepth 3 -print 2>/dev/null; find .worktrees -path '*/.asdlc/*' -print 2>/dev/null
    git worktree list --porcelain; git branch --list; } | LC_ALL=C sort | cksum )
}

t "a clean checkout: gc prints no finding and exits 0"
git_sandbox
run as_a rs_ gc; assert_eq "$CODE/$OUT" "0/" "no finding"; assert_contains "$ERR" "gc: 0 finding(s)" "the summary on stderr"
built C1
run as_a rs_ gc; assert_eq "$CODE/$OUT" "0/" "an approved plan's clean worktree is no finding"

t "every finding kind, one line each; worktrees, claims and runs in use are not findings"
git_sandbox
W="$SB/.worktrees"
built W1                                                  # approved, unclaimed, clean: kept
git worktree add -q -b orphan-x "$W/ORPH" 2>/dev/null     # no plan records its branch
git worktree add -q --detach "$W/DET" 2>/dev/null         # detached: no branch, no plan
built D1; echo d > "$W/D1/d.txt"; git -C "$W/D1" add d.txt; git -C "$W/D1" commit -qm d
git -C "$W/D1" push -q origin HEAD:main; git fetch -q origin; finished D1 done        # done, merged into origin/main
built D2; echo e > "$W/D2/e.txt"; git -C "$W/D2" add e.txt; git -C "$W/D2" commit -qm e; finished D2 done   # done, not merged
git worktree add -q -b orphan-y "$W/ORPH2" 2>/dev/null; echo u > "$W/ORPH2/untracked.txt"   # an orphan with an untracked file
built F1; finished F1 failed; echo x >> "$W/F1/README"   # a failed build left changes, nobody claims it
built L1; as_b ps_ claim L1 build >/dev/null; echo y >> "$W/L1/README"   # another session is building it
built M1; as_a ps_ claim M1 build >/dev/null; echo z >> "$W/M1/README"   # this session is building it
plan K1; as_b ps_ claim K1 build >/dev/null; rec_set plans/K1/.run.lock/owner pid "$DEAD"
plan O1; as_b ps_ claim O1 build >/dev/null; other_host plans/O1/.run.lock/owner; printf 'key: KEYED-1\n' >> plans/O1/.run.lock/owner
as_a rs_ lock >/dev/null; as_b rs_ lock >/dev/null; rec_set "$(reg "$SID_B")" pid "$DEAD"
mkdir "plans/.runs/$SID_D"; cp "$(reg "$SID_A")" "$(reg "$SID_D")"; rec_set "$(reg "$SID_D")" session "$SID_D"
rec_set "$(reg "$SID_D")" run dddd4444@elsewhere; other_host "$(reg "$SID_D")"
echo t > plans/.K1.plan.md.tmp.Ab12Cd; touch -t 202001010000 plans/.K1.plan.md.tmp.Ab12Cd
echo t > plans/.W1.plan.md.tmp.young1                     # a write may still be using it
mkdir -p "$W/W1/.asdlc"; echo t > "$W/W1/.asdlc/.test.env.tmp.Zz9"; touch -t 202001010000 "$W/W1/.asdlc/.test.env.tmp.Zz9"
echo t > .asdlc/.test.env.tmp.Yy8; touch -t 202001010000 .asdlc/.test.env.tmp.Yy8
envfile "$W/W1" GONE-1                                    # no claim names this run
envfile "$SB" L1                                          # L1's claim (a 1.14 record: no key) names it by its id
envfile "$W/D2" K1-s2                                     # K1's dead claim names its slice 2
envfile "$W/M1" KEYED-1                                   # O1's record names it by its key
before="$(snap)"
run as_a rs_ gc
assert_eq "$CODE" "0" "exit"
has_line "$OUT" "orphan-worktree $W/ORPH" "no plan records its branch"
has_line "$OUT" "orphan-worktree $W/DET" "a detached worktree"
has_line "$OUT" "orphan-worktree $W/D1" "done and merged"
has_line "$OUT" "dirty-worktree $W/ORPH2" "an orphan with an untracked file"
has_line "$OUT" "dirty-worktree $W/F1" "a failed build's changes"
has_line "$OUT" "dead-claim K1 $LABEL_B" "a dead claim"
has_line "$OUT" "other-host-claim O1 $LABEL_B elsewhere.example" "another host's plan claim"
has_line "$OUT" "other-host-claim run:$SID_D dddd4444@elsewhere elsewhere.example" "another host's run registration"
has_line "$OUT" "stale-run $SID_B" "a dead run registration"
has_line "$OUT" "tmp-file $SB/plans/.K1.plan.md.tmp.Ab12Cd" "an old plan temp file"
has_line "$OUT" "tmp-file $W/W1/.asdlc/.test.env.tmp.Zz9" "an old test env temp file in a worktree"
has_line "$OUT" "tmp-file $SB/.asdlc/.test.env.tmp.Yy8" "an old test env temp file in the main checkout"
has_line "$OUT" "env-file-orphan $W/W1" "a test env file no claim names"
assert_eq "$(nlines "$OUT")" "13" "nothing else"
assert_contains "$ERR" "gc: 13 finding(s)" "the summary"
for keep in W1 D2 L1 M1 C1; do assert_not_contains "$OUT" "worktree $W/$keep" "$keep's worktree is not a finding"; done
assert_not_contains "$OUT" "young1" "a young temp file is not a finding"
lacks_line "$OUT" "env-file-orphan $SB" "the main checkout's file (named by L1's claim)"
lacks_line "$OUT" "env-file-orphan $W/D2" "named by a dead claim's slice"
lacks_line "$OUT" "env-file-orphan $W/M1" "named by a record's key"
assert_not_contains "$OUT" "$SID_A" "this session's live registration is not a finding"
assert_not_contains "$OUT" " L1 " "a live claim is not a finding"
t "gc removes nothing"
assert_eq "$(snap)" "$before" "every worktree, claim, registration and file is still there"
[ -d plans/K1/.run.lock ] && [ -d "plans/.runs/$SID_B" ] && [ -f plans/.K1.plan.md.tmp.Ab12Cd ] && [ -f "$W/W1/.asdlc/test.env" ] && ok || nok "gc removed a finding"
t "gc from inside a plan worktree reports the same; a linked worktree that is not a plan worktree is refused (2)"
GC_ALL="$OUT"
run sh -c 'cd "$1" && shift && exec "$@"' x "$W/W1" "$BASH" "$RS" gc; assert_eq "$CODE/$OUT" "0/$GC_ALL" "from .worktrees/W1"
git worktree add -q -b elsewhere-x "$SB/../gc-elsewhere-$$" 2>/dev/null; ELSE="$(cd "$SB/../gc-elsewhere-$$" && pwd -P)"; SANDBOXES+=("$ELSE")
run sh -c 'cd "$1" && shift && exec "$@"' x "$ELSE" "$BASH" "$RS" gc; assert_eq "$CODE" "2" "refused"; assert_contains "$ERR" "git worktree"
git worktree remove "$ELSE"
run as_a rs_ gc extra; assert_eq "$CODE" "2" "usage"

# ---- gc --remove <kind> <target> (human only) ---------------------------------------------------------
t "--remove orphan-worktree refuses a clean orphan while another session holds its plan (10), and from inside it (2)"
as_b ps_ claim D1 build >/dev/null 2>&1 || nok "setup: B claims D1"
before="$(snap)"
run as_a rs_ gc --remove orphan-worktree "$W/D1"
assert_eq "$CODE" "10" "held by B: exit"; assert_contains "$ERR" "claimed by $LABEL_B" "names the holder"
assert_eq "$(snap)" "$before" "held by B: nothing was removed"
as_b ps_ release D1 >/dev/null
before="$(snap)"
run sh -c 'cd "$1" && shift && exec "$@"' x "$W/D1" "$BASH" "$RS" gc --remove orphan-worktree "$W/D1"
assert_eq "$CODE" "2" "from inside: exit"; assert_contains "$ERR" "called from inside $W/D1" "says why"
assert_eq "$(snap)" "$before" "from inside: nothing was removed"
t "--remove orphan-worktree: a clean orphan goes (git worktree remove); its branch and a linked directory stay"
mkdir -p "$SB/.venv"; echo keep > "$SB/.venv/lib.txt"; echo '/.venv' >> .git/info/exclude
ln -s "$SB/.venv" "$W/ORPH/.venv"                          # a WORKTREE_LINKS link into the main checkout
run as_a rs_ gc --remove orphan-worktree "$W/ORPH"
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "removed the worktree $W/ORPH"
[ ! -e "$W/ORPH" ] && ok || nok "the worktree is still there"
assert_not_contains "$(git worktree list --porcelain)" "$W/ORPH"$'\n' "git forgot it"
assert_eq "$(git branch --list orphan-x | tr -d ' *')" "orphan-x" "its branch is kept"
assert_eq "$(cat "$SB/.venv/lib.txt")" "keep" "the linked directory in the main checkout is untouched"
as_a ps_ claim D1 build >/dev/null 2>&1 || nok "setup: A claims D1"
run as_a rs_ gc --remove orphan-worktree "$W/D1"; assert_eq "$CODE" "0" "done and merged, this session's own claim: removed"
has_line "$OUT" "this session still holds the claim on D1; plan-state.sh release D1 ends it" "says how to end the claim"
as_a ps_ release D1 >/dev/null
run as_a rs_ gc --remove orphan-worktree "$W/DET"; assert_eq "$CODE" "0" "detached: removed"
t "--remove orphan-worktree: git worktree remove fails (a locked worktree): exit 1, the worktree kept"
git worktree add -q -b orphan-l "$W/LOCKED" 2>/dev/null; git worktree lock --reason test "$W/LOCKED"
run as_a rs_ gc; has_line "$OUT" "orphan-worktree $W/LOCKED" "setup: a locked clean orphan is listed"
run as_a rs_ gc --remove orphan-worktree "$W/LOCKED"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "git worktree remove failed for $W/LOCKED" "says so"
assert_eq "$OUT" "" "no removed line"
[ -d "$W/LOCKED" ] && ok || nok "the locked worktree went"
git worktree unlock "$W/LOCKED"
run as_a rs_ gc --remove orphan-worktree "$W/LOCKED"; assert_eq "$CODE" "0" "unlocked: removed"
t "--remove of a dirty worktree is refused (12) under either kind, and nothing changes"
for k in dirty-worktree orphan-worktree; do
  run as_a rs_ gc --remove "$k" "$W/ORPH2"
  assert_eq "$CODE" "12" "$k: exit"; assert_contains "$ERR" "uncommitted or untracked changes" "$k: says why"
  assert_contains "$ERR" "never uses --force" "$k: never forced"
  assert_eq "$(cat "$W/ORPH2/untracked.txt" 2>/dev/null)" "u" "$k: the untracked file is kept"
done
run as_a rs_ gc --remove dirty-worktree "$W/F1"; assert_eq "$CODE" "12" "the failed build's worktree"
assert_eq "$(git -C "$W/F1" diff --name-only)" "README" "its changes are kept"
run as_a rs_ gc --remove dirty-worktree "$W/L1"; assert_eq "$CODE" "12" "a build in progress"
t "--remove refuses (2) a worktree that is not an orphan, and anything that is not a plan worktree"
run as_a rs_ gc --remove orphan-worktree "$W/W1"; assert_eq "$CODE" "2" "an approved plan's worktree"
assert_contains "$ERR" "not an orphan" "says why"; [ -d "$W/W1" ] && ok || nok "W1 was removed"
run as_a rs_ gc --remove orphan-worktree "$W/D2"; assert_eq "$CODE" "2" "done but not merged"
for bad in "$SB" "$FIFO_DIR" "$W" "$W/nope" "W1" ".worktrees/W1"; do
  run as_a rs_ gc --remove orphan-worktree "$bad"; assert_eq "$CODE" "2" "refused [$bad]"
done
ln -s "$W/ORPH2" "$SB/via-link"
run as_a rs_ gc --remove orphan-worktree "$SB/via-link"; assert_eq "$CODE" "2" "a symbolic link to a worktree"; rm "$SB/via-link"
t "--remove env-file-orphan refuses (2) a file a claim names by its key"
run as_a rs_ gc --remove env-file-orphan "$W/M1"; assert_eq "$CODE" "2" "named by O1's key"; [ -f "$W/M1/.asdlc/test.env" ] && ok || nok "removed"
t "--remove dead-claim, other-host-claim (a plan claim and a run registration) and stale-run"
run as_a rs_ gc --remove dead-claim L1; assert_eq "$CODE" "2" "a live claim is not dead"; [ -d plans/L1/.run.lock ] && ok || nok "L1's claim went"
run as_a rs_ gc --remove dead-claim O1; assert_eq "$CODE" "2" "an other-host claim is not dead"
run as_a rs_ gc --remove other-host-claim K1; assert_eq "$CODE" "2" "a dead claim is not other-host"
run as_a rs_ gc --remove dead-claim K1; assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "removed the claim on K1"
[ ! -e plans/K1/.run.lock ] && ok || nok "K1's dead claim is still there"
run as_a rs_ gc --remove dead-claim K1; assert_eq "$CODE" "2" "no claim left"
run as_a rs_ gc --remove other-host-claim O1; assert_eq "$CODE" "0" "exit"; [ ! -e plans/O1/.run.lock ] && ok || nok "O1's claim is still there"
run as_a rs_ gc --remove stale-run "$SID_D"; assert_eq "$CODE" "2" "an other-host registration is not stale"
run as_a rs_ gc --remove other-host-claim "run:$SID_D"; assert_eq "$CODE" "0" "exit"
[ ! -e "plans/.runs/$SID_D" ] && ok || nok "D's registration is still there"
run as_a rs_ gc --remove stale-run "$SID_A"; assert_eq "$CODE" "2" "this session's live run"; [ -f "$(reg "$SID_A")" ] && ok || nok "A's registration went"
run as_a rs_ gc --remove stale-run "$SID_B"; assert_eq "$CODE" "0" "exit"; [ ! -e "plans/.runs/$SID_B" ] && ok || nok "B's dead registration is still there"
for bad in "../x" "run:../x" "a b" "-x"; do
  run as_a rs_ gc --remove dead-claim "$bad"; assert_eq "$CODE" "2" "a bad id [$bad]"
done
t "--remove tmp-file: an old temp file goes; a young one, or any other file, is refused (2)"
run as_a rs_ gc --remove tmp-file "$SB/plans/.W1.plan.md.tmp.young1"; assert_eq "$CODE" "2" "young"
[ -f plans/.W1.plan.md.tmp.young1 ] && ok || nok "the young temp file went"
for bad in "$SB/README" "$SB/plans/W1.plan.md" "plans/.K1.plan.md.tmp.Ab12Cd" "$SB/plans/../plans/.K1.plan.md.tmp.Ab12Cd/" \
           "$SB/.asdlc/jira.conf" "$W/W1/README"; do
  run as_a rs_ gc --remove tmp-file "$bad"; assert_eq "$CODE" "2" "refused [$bad]"
done
[ -f README ] && [ -f plans/W1.plan.md ] && [ -f .asdlc/jira.conf ] && ok || nok "a refused path was removed"
run as_a rs_ gc --remove tmp-file "$SB/plans/.K1.plan.md.tmp.Ab12Cd"; assert_eq "$CODE" "0" "a plan temp file"
[ ! -e plans/.K1.plan.md.tmp.Ab12Cd ] && ok || nok "still there"
run as_a rs_ gc --remove tmp-file "$W/W1/.asdlc/.test.env.tmp.Zz9"; assert_eq "$CODE" "0" "a test env temp file in a worktree"
run as_a rs_ gc --remove tmp-file "$SB/.asdlc/.test.env.tmp.Yy8"; assert_eq "$CODE" "0" "in the main checkout"
[ ! -e "$W/W1/.asdlc/.test.env.tmp.Zz9" ] && [ ! -e .asdlc/.test.env.tmp.Yy8 ] && ok || nok "still there"
t "--remove env-file-orphan: a file no claim names goes; one a claim names is refused (2)"
run as_a rs_ gc --remove env-file-orphan "$SB"; assert_eq "$CODE" "2" "named by L1's claim"; [ -f .asdlc/test.env ] && ok || nok "removed"
run as_a rs_ gc --remove env-file-orphan "$W/W1"; assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "GONE-1"
[ ! -e "$W/W1/.asdlc/test.env" ] && ok || nok "still there"
run as_a rs_ gc --remove env-file-orphan "$W/W1"; assert_eq "$CODE" "2" "nothing left to remove"
run as_a rs_ gc --remove env-file-orphan "$FIFO_DIR"; assert_eq "$CODE" "2" "not a worktree of this repository"
t "--remove: usage and an unknown kind (2)"
run as_a rs_ gc --remove; assert_eq "$CODE" "2" "no kind"
run as_a rs_ gc --remove tmp-file; assert_eq "$CODE" "2" "no target"
run as_a rs_ gc --remove everything "$SB"; assert_eq "$CODE" "2" "an unknown kind"
run as_a rs_ gc --remove tmp-file "$SB/plans/.x.tmp.1" extra; assert_eq "$CODE" "2" "too many"
t "after the removals, gc lists only what is left (the files O1's and K1's claims named are orphans now)"
run as_a rs_ gc
has_line "$OUT" "dirty-worktree $W/ORPH2"; has_line "$OUT" "dirty-worktree $W/F1"
has_line "$OUT" "env-file-orphan $W/M1" "O1's key named it"; has_line "$OUT" "env-file-orphan $W/D2" "K1's slice named it"
assert_eq "$(nlines "$OUT")" "4" "nothing else"
as_a rs_ unlock >/dev/null 2>&1; as_a ps_ release M1 >/dev/null 2>&1

finish
