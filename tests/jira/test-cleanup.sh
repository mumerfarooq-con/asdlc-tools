#!/usr/bin/env bash
# run-state.sh cleanup-plan <plan> (1.16.0, S4 Task 2, D-P10): what /asdlc:merged runs after a plan's PR merged.
# In order: test-env.sh clear; the plan's WORKTREE_LINKS links (only links to the main checkout, never a real
# file); the worktree, only when clean (git worktree remove, never --force; dirty: kept, exit 12); a dead
# claim reaped (another session's live claim: 10, nothing done); the derived test database names printed,
# never dropped. Legacy mode skips the worktree steps. The main checkout's HEAD and branch never change.
# Synthetic sessions only, as in test-gc.sh: every call sets its own CLAUDE_PID and CLAUDE_CODE_SESSION_ID.
# Session A is this test shell ($$); session B is a "holder" process (a cat blocked on a FIFO, killed by the
# trap); a dead PID is a finished `true`. No sleeps.
. "$(dirname "$0")/helpers.sh"
RS="$S/run-state.sh"; PS="$SHARED/plan-state.sh"; TE="$SHARED/test-env.sh"
rs_() { "$BASH" "$RS" "$@"; }
ps_() { "$BASH" "$PS" "$@"; }
te_() { "$BASH" "$TE" "$@"; }

HOLDERS=()
cu_cleanup() {
  local p
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do wait "$p" 2>/dev/null; done
  cleanup
}
trap cu_cleanup EXIT

SID_A="aaaa1111-test-session-a"; SID_B="bbbb2222-test-session-b"
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A"
unset ASDLC_SESSION_COMM
HOST="$(uname -n | LC_ALL=C tr -c 'A-Za-z0-9._\n-' '_')"
LABEL_B="bbbb2222@${HOST%%.*}"

FIFO_DIR="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$FIFO_DIR"); mkfifo "$FIFO_DIR/hold"
new_holder() { cat "$FIFO_DIR/hold" >/dev/null 2>&1 & HOLDERS+=($!); HOLDER=$!; }
new_holder; PID_B="$HOLDER"
DEAD="$(dead_pid)"   # helpers.sh: a PID the kernel never hands out

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }

# A sandbox repo with one commit on main, pushed to a local bare "origin", two untracked paths for
# WORKTREE_LINKS (a directory and a file) and a TEST_ENV with a database name and a port.
cu_sandbox() {
  sandbox "WORKTREE_LINKS=.venv,local.cfg" "TEST_ENV=DB_NAME=test_app{suffix} PORT={port}" "$@"
  echo base > README; git add README; git commit -qm base
  git init -q --bare "$SB/origin.git"; git -C "$SB/origin.git" symbolic-ref HEAD refs/heads/main
  git remote add origin "$SB/origin.git"; git push -q -u origin main
  mkdir -p plans .venv; echo keep > .venv/lib.txt; echo cfg > local.cfg
  W="$SB/.worktrees"
}
plan() {  # <ID> [status]: a stamped plan, approved (approve_plan, helpers.sh), then set to status (default approved)
  printf '# %s: plan\n\n## Changes\n### Task 1\nDo it.\n' "$1" > "plans/$1.plan.md"
  "$PS" stamp "plans/$1.plan.md" >/dev/null; approve_plan "plans/$1.plan.md" "${2:-approved}"
}
# built <who> <ID> [env]: <who> claims the plan for build, start-branch makes its worktree, (env) test-env.sh
# writes its env file there, one commit lands in the worktree, and the plan ends done. The claim stays held.
built() {
  local who="$1" id="$2"
  plan "$id"
  "$who" ps_ claim "$id" build >/dev/null || nok "claim $id failed"
  "$who" rs_ start-branch "plans/$id.plan.md" "work" >/dev/null 2>&1 || nok "start-branch $id failed"
  if [ -n "${3:-}" ]; then "$who" te_ write "$id" --tree "$W/$id" >/dev/null || nok "test-env write $id failed"; fi
  echo "$id" > "$W/$id/$id.txt"; git -C "$W/$id" add "$id.txt"; git -C "$W/$id" commit -qm "$id"
  "$who" ps_ set "plans/$id.plan.md" status executing >/dev/null; "$who" ps_ set "plans/$id.plan.md" status done >/dev/null
}
claim_dead() { awk -v d="$DEAD" '$1 == "pid:" {print "pid: " d; next} {print}' "plans/$1/.run.lock/owner" > "$SB/o.t" && mv "$SB/o.t" "plans/$1/.run.lock/owner"; }
has_line() {  # <output> <line> [what]
  if printf '%s\n' "$1" | grep -xF -- "$2" >/dev/null; then ok; else nok "${3:-output} lacks the line [$2]: $1"; fi
}
nlines() { if [ -z "$1" ]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }
main_at() { printf '%s %s' "$(git -C "$SB" symbolic-ref -q HEAD || echo detached)" "$(git -C "$SB" rev-parse HEAD)"; }
# Everything cleanup-plan could change: equal before and after means nothing was done.
snap() {
  ( cd "$SB" && { find plans .asdlc .worktrees -print 2>/dev/null | grep -v '/\.git/' ; find .worktrees -type l -exec ls -l {} \; 2>/dev/null | awk '{print $NF}'
    git worktree list --porcelain; git branch --list; git symbolic-ref -q HEAD; git rev-parse HEAD; } | LC_ALL=C sort | cksum )
}

t "a clean worktree: env file cleared, links removed (targets kept), worktree removed (branch kept), dead claim reaped, DB names"
cu_sandbox
built as_b C1 env
WT="$W/C1"; BR="$(ps_ get plans/C1.plan.md branch)"
SUF="$(sed -n 's/^ASDLC_TEST_DB_SUFFIX=//p' "$WT/.asdlc/test.env")"; PORT="$(sed -n 's/^ASDLC_TEST_PORT=//p' "$WT/.asdlc/test.env")"
assert_eq "$SUF" "_c1" "the suffix test-env.sh wrote"
[ -L "$WT/.venv" ] && [ -L "$WT/local.cfg" ] && ok || nok "start-branch did not link .venv and local.cfg"
claim_dead C1
before_main="$(main_at)"
run as_a rs_ cleanup-plan C1
assert_eq "$CODE" "0" "exit"
has_line "$OUT" "cleared $WT/.asdlc/test.env (C1)" "the env file"
has_line "$OUT" "removed link $WT/.venv" "the directory link"
has_line "$OUT" "removed link $WT/local.cfg" "the file link"
has_line "$OUT" "removed worktree $WT (branch $BR kept)" "the worktree"
has_line "$OUT" "reaped claim C1 ($LABEL_B)" "the dead claim"
has_line "$OUT" "test database to drop: test_app_c1" "the DB name"
has_line "$OUT" "test database suffix: _c1" "the suffix"
assert_eq "$(nlines "$OUT")" "7" "one line per action, nothing for PORT"
assert_not_contains "$OUT" "$PORT" "the port is no database"
assert_eq "$(printf '%s\n' "$OUT" | head -n1)" "cleared $WT/.asdlc/test.env (C1)" "step 1 first"
assert_eq "$(printf '%s\n' "$OUT" | grep -n '' | sed -n 's/^\([0-9]*\):removed worktree.*/\1/p')" "4" "the links go before the worktree"
[ ! -e "$WT" ] && ok || nok "the worktree is still there"
assert_not_contains "$(git worktree list --porcelain)" "$WT" "git forgot it"
assert_eq "$(git branch --list "$BR" | tr -d ' *')" "$BR" "the branch is kept"
assert_eq "$(cat "$SB/.venv/lib.txt")/$(cat "$SB/local.cfg")" "keep/cfg" "the main checkout's real targets are kept"
[ ! -e plans/C1/.run.lock ] && ok || nok "the dead claim is still there"
assert_eq "$(main_at)" "$before_main" "the main checkout's HEAD and branch are unchanged"
t "running it again is safe: nothing left to remove, the DB names again"
run as_a rs_ cleanup-plan plans/C1.plan.md
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "no worktree: " "says there is none"
has_line "$OUT" "test database to drop: test_app_c1"
assert_not_contains "$OUT" "removed" "nothing removed"; assert_not_contains "$OUT" "cleared" "nothing cleared"
assert_not_contains "$OUT" "start-branch" "no advice to re-add the worktree of a finished plan"

t "the suffix agrees with test-env.sh's when the env file is gone (a long key, hashed); a released claim"
cu_sandbox
LID="Long.Key-0123456789-0123456789-0123456789-abc"
built as_a "$LID" env
SUF="$(sed -n 's/^ASDLC_TEST_DB_SUFFIX=//p' "$W/$LID/.asdlc/test.env")"
case "$SUF" in _long_key_0123456789_0123456789_*) ok ;; *) nok "unexpected suffix $SUF" ;; esac
assert_eq "${#SUF}" "41" "the hashed suffix is 41 characters"
rm "$W/$LID/.asdlc/test.env"; as_a ps_ release "$LID" >/dev/null
run as_a rs_ cleanup-plan "$LID"
assert_eq "$CODE" "0" "exit"
has_line "$OUT" "test database to drop: test_app$SUF" "derived from the report id as test-env.sh derives it"
has_line "$OUT" "test database suffix: $SUF"
assert_not_contains "$OUT" "claim" "no claim to reap"
[ ! -e "$W/$LID" ] && ok || nok "the worktree is still there"

t "a dirty worktree is kept (12), links and all; the branch, the claim reap and the DB names still happen"
cu_sandbox
built as_b D1; WT="$W/D1"; claim_dead D1
echo wip >> "$WT/README"
before_main="$(main_at)"
run as_a rs_ cleanup-plan D1
assert_eq "$CODE" "12" "exit"
has_line "$OUT" "kept dirty worktree $WT: 1 changed path(s); see git -C $WT status" "the kept line"
assert_not_contains "$OUT" "removed" "nothing removed"
has_line "$OUT" "reaped claim D1 ($LABEL_B)" "the dead claim is still reaped"
has_line "$OUT" "test database to drop: test_app_d1" "the DB name (from the report id)"
[ -d "$WT" ] && assert_eq "$(git -C "$WT" diff --name-only)" "README" "the change is kept" || nok "the dirty worktree was removed"
[ -L "$WT/.venv" ] && [ -L "$WT/local.cfg" ] && ok || nok "a kept worktree keeps its links"
assert_eq "$(main_at)" "$before_main" "the main checkout's HEAD and branch are unchanged"
t "an untracked file alone keeps it too (12)"
git -C "$WT" checkout -q -- README; echo new > "$WT/untracked.txt"
run as_a rs_ cleanup-plan D1
assert_eq "$CODE" "12" "exit"; has_line "$OUT" "kept dirty worktree $WT: 1 changed path(s); see git -C $WT status"
[ -f "$WT/untracked.txt" ] && ok || nok "the untracked file went"
t "clean again, it goes"
rm "$WT/untracked.txt"
run as_a rs_ cleanup-plan D1; assert_eq "$CODE" "0" "exit"; has_line "$OUT" "removed worktree $WT (branch $(ps_ get plans/D1.plan.md branch) kept)"

t "a test env file test-env.sh will not clear (not written by it) keeps the worktree (12), and the file"
cu_sandbox
built as_a E2; as_a ps_ release E2 >/dev/null; WT="$W/E2"
mkdir -p "$WT/.asdlc"; printf 'HANDMADE=1\n' > "$WT/.asdlc/test.env"     # git-excluded, so git status is clean
run as_a rs_ cleanup-plan E2
assert_eq "$CODE" "12" "exit"
assert_contains "$OUT" "kept test env file $WT/.asdlc/test.env: refusing: " "says why"
has_line "$OUT" "kept dirty worktree $WT: its test env file was not cleared (above)"
assert_eq "$(cat "$WT/.asdlc/test.env" 2>/dev/null)" "HANDMADE=1" "the file is kept"

t "a real file at a WORKTREE_LINKS path keeps the worktree (12), and the file"
cu_sandbox
built as_a R1; as_a ps_ release R1 >/dev/null; WT="$W/R1"
rm "$WT/local.cfg"; echo precious > "$WT/local.cfg"           # git-excluded as /local.cfg, so git status is clean
run as_a rs_ cleanup-plan R1
assert_eq "$CODE" "12" "exit"
has_line "$OUT" "kept dirty worktree $WT: $WT/local.cfg is a real file or directory at a WORKTREE_LINKS path, not a link to the main checkout"
assert_eq "$(cat "$WT/local.cfg" 2>/dev/null)" "precious" "the real file is kept"
[ -L "$WT/.venv" ] && ok || nok "the other link went"
assert_eq "$(cat "$SB/local.cfg")" "cfg" "the main checkout's file is untouched"
t "a link to something else is left to git (never followed); a link whose exclude line went missing is still its own"
rm "$WT/local.cfg"; ln -s "$FIFO_DIR" "$WT/local.cfg"
grep -vxF '/.venv' .git/info/exclude > "$SB/ex.t"; cat "$SB/ex.t" > .git/info/exclude
run as_a rs_ cleanup-plan R1
assert_eq "$CODE" "0" "exit"; has_line "$OUT" "removed link $WT/.venv"
assert_not_contains "$OUT" "removed link $WT/local.cfg" "a link elsewhere is not one of its links"
[ ! -e "$WT" ] && [ -d "$FIFO_DIR" ] && [ -p "$FIFO_DIR/hold" ] && ok || nok "the worktree stayed, or what the odd link pointed at went"

t "another session's live claim: 10, nothing done (an other-host claim too)"
cu_sandbox
built as_b L1 env; WT="$W/L1"
before="$(snap)"
run as_a rs_ cleanup-plan L1
assert_eq "$CODE/$OUT" "10/" "exit, no output"
assert_contains "$ERR" "claimed by $LABEL_B" "names the holder"; assert_contains "$ERR" "nothing done"
assert_eq "$(snap)" "$before" "the worktree, its links, the env file and the claim are all still there"
[ -f "$WT/.asdlc/test.env" ] && [ -L "$WT/.venv" ] && [ -d plans/L1/.run.lock ] && ok || nok "something went"
awk '$1 == "host:" {print "host: elsewhere.example"; next} $1 == "machine:" {next} {print} END {print "machine: OTHER-MACHINE-0001"}' \
  plans/L1/.run.lock/owner > "$SB/o.t" && mv "$SB/o.t" plans/L1/.run.lock/owner
before="$(snap)"
run as_a rs_ cleanup-plan L1; assert_eq "$CODE" "10" "other-host"; assert_eq "$(snap)" "$before" "nothing done"

# racegit <ID> <git args>: a git that, the first time it is called with those arguments, lets session B take
# <ID>'s build claim, then does what was asked. The race lands between two of cleanup-plan's reads of the
# claim, the same way every run (as test-mcp-capture.sh's mkrace does it for mkdir).
REALGIT="$(command -v git)"
racegit() {
  rm -f "$SB/race.done"; mkdir -p "$SB/racebin"
  cat > "$SB/racebin/git" <<RACE
#!/bin/bash
case "\$*" in
  *"$2"*) if [ ! -e "$SB/race.done" ]; then
            : > "$SB/race.done"
            ( cd "$SB" && ASDLC_TEST_FIXTURE_CHECK=1 CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$BASH" "$PS" claim "$1" build ) >/dev/null 2>&1
          fi ;;
esac
exec "$REALGIT" "\$@"
RACE
  chmod +x "$SB/racebin/git"
}
raced() { as_a env PATH="$SB/racebin:$PATH" "$BASH" "$RS" "$@"; }
held_by_b() { grep -qx "session: $SID_B" "plans/$1/.run.lock/owner" 2>/dev/null && grep -qx "pid: $PID_B" "plans/$1/.run.lock/owner"; }
t "claimed by another session after the first check, before step 1: 10, nothing done, its env file kept (1.17.0)"
cu_sandbox
built as_b P1 env; WT="$W/P1"; claim_dead P1         # a dead claim is no refusal at the first check
racegit P1 "worktree list"                           # tree_of_plan's read, between the first check and step 1
run raced cleanup-plan P1
assert_file "$SB/race.done"; held_by_b P1 && ok || nok "setup: B did not take the claim"
assert_eq "$CODE/$OUT" "10/" "exit, no output"
assert_contains "$ERR" "P1 was claimed by $LABEL_B" "names the holder"; assert_contains "$ERR" "meanwhile"; assert_contains "$ERR" "nothing done"
[ -f "$WT/.asdlc/test.env" ] && ok || nok "B's test env file was cleared"
[ -d "$WT" ] && [ -L "$WT/.venv" ] && [ -L "$WT/local.cfg" ] && ok || nok "the worktree or its links went"
t "claimed by another session during step 1: the worktree is kept, links and all (10)"
cu_sandbox
built as_b P2 env; WT="$W/P2"; claim_dead P2
racegit P2 "ls-files --error-unmatch"                # test-env.sh clear's read, after the check before step 1
run raced cleanup-plan P2
assert_file "$SB/race.done"; held_by_b P2 && ok || nok "setup: B did not take the claim"
assert_eq "$CODE" "10" "exit"
assert_contains "$OUT" "kept worktree $WT: P2 was claimed by $LABEL_B" "the kept line"; assert_contains "$OUT" " meanwhile"
assert_contains "$OUT" "kept test env file $WT/.asdlc/test.env: " "test-env.sh clear judged the claim too"
[ -f "$WT/.asdlc/test.env" ] && ok || nok "B's test env file was cleared"
assert_not_contains "$OUT" "removed" "nothing removed"; assert_not_contains "$OUT" "reaped" "B's claim is not reaped"
[ -d "$WT" ] && [ -L "$WT/.venv" ] && [ -L "$WT/local.cfg" ] && ok || nok "the worktree or its links went"

t "git worktree remove fails (a locked worktree): exit 1, the worktree kept, the claim kept"
cu_sandbox
built as_a K1 env; WT="$W/K1"
git worktree lock --reason "test" "$WT"
run as_a rs_ cleanup-plan K1
assert_eq "$CODE" "1" "exit"
assert_contains "$ERR" "warn: git worktree remove failed for $WT (see above); it is kept" "says so"
assert_not_contains "$OUT" "removed worktree" "no removed line"
has_line "$OUT" "kept claim K1: this session holds it (plan-state.sh release K1 ends it)" "the claim stays with its tree"
[ -d "$WT" ] && [ -d plans/K1/.run.lock ] && ok || nok "the worktree or the claim went"
git worktree unlock "$WT"
run as_a rs_ cleanup-plan K1; assert_eq "$CODE" "0" "unlocked: exit"; [ ! -e "$WT" ] && ok || nok "still there once unlocked"
t "this session's own claim: kept while its worktree is, released once the worktree is gone; the edit guard then lets the main checkout be written"
# The guard as Claude Code runs it, with EDIT_GUARD=on: exit 2 refuses the write.
guard_() {  # <path>
  printf '{"session_id":"%s","cwd":"%s","tool_name":"Write","tool_input":{"file_path":"%s","content":"x"}}' "$SID_A" "$SB" "$1" \
    | CLAUDE_PROJECT_DIR="$SB" "$BASH" "$ROOT/plugins/asdlc/hooks/edit-guard.sh"
}
built as_a M1 env; WT="$W/M1"
echo "EDIT_GUARD=on" >> .asdlc/jira.conf
echo wip >> "$WT/README"
run as_a rs_ cleanup-plan M1
assert_eq "$CODE" "12" "dirty: exit"
has_line "$OUT" "kept claim M1: this session holds it (plan-state.sh release M1 ends it)" "a kept worktree keeps the claim"
has_line "$OUT" "cleared $WT/.asdlc/test.env (M1)"
[ -d plans/M1/.run.lock ] && ok || nok "the claim went while its worktree is kept"
run as_a guard_ "$SB/README"; assert_eq "$CODE" "2" "the guard still sends this build to its worktree"
git -C "$WT" checkout -q -- README
run as_a rs_ cleanup-plan M1
assert_eq "$CODE" "0" "clean: exit"
has_line "$OUT" "removed worktree $WT (branch $(ps_ get plans/M1.plan.md branch) kept)"
has_line "$OUT" "released claim M1: this session held it, and its worktree $WT is gone"
[ ! -e plans/M1/.run.lock ] && ok || nok "the claim is still there after its worktree went"
run as_a guard_ "$SB/README"; assert_eq "$CODE/$ERR" "0/" "the guard allows the main checkout again"

t "LEGACY(1.13/1.14): legacy mode skips the worktree steps; the env file is cleared; the main checkout stays on its branch"
cu_sandbox
plan LG; git checkout -q -b feature/LG-old; echo old > old.txt; git add old.txt; git commit -qm old
ps_ set plans/LG.plan.md branch feature/LG-old >/dev/null
ps_ set plans/LG.plan.md status executing >/dev/null; ps_ set plans/LG.plan.md status done >/dev/null
printf 'ASDLC_RUN_KEY=LG\nASDLC_TEST_DB_SUFFIX=_lg\nASDLC_TEST_PORT=8123\nDB_NAME=test_app_lg\nPORT=8123\n' > .asdlc/test.env
printf '.asdlc/test.env\n' >> .git/info/exclude
before_main="$(main_at)"
run as_a rs_ cleanup-plan LG
assert_eq "$CODE" "0" "exit"
has_line "$OUT" "cleared $SB/.asdlc/test.env (LG)"
has_line "$OUT" "legacy mode: LG's branch feature/LG-old is checked out in the main checkout; no worktree to remove (/asdlc:merged switches the main checkout)"
has_line "$OUT" "test database to drop: test_app_lg" "the DB name as the env file had it"
assert_eq "$(nlines "$OUT")" "4" "nothing else"
assert_eq "$(main_at)" "$before_main" "the main checkout's HEAD and branch are unchanged"

t "refusals (2), nothing done: usage, a plan not done or waiting, a bad id, from inside the plan's worktree"
cu_sandbox
run as_a rs_ cleanup-plan; assert_eq "$CODE" "2" "no plan"
run as_a rs_ cleanup-plan A1 extra; assert_eq "$CODE" "2" "too many"
run as_a rs_ cleanup-plan ../x; assert_eq "$CODE" "2" "a bad id"
run as_a rs_ cleanup-plan NOPE; assert_eq "$CODE" "2" "no such plan"
mkdir -p elsewhere; echo x > elsewhere/E1.plan.md
run as_a rs_ cleanup-plan elsewhere/E1.plan.md; assert_eq "$CODE" "2" "a plan outside plans/"
plan A1; as_a ps_ claim A1 build >/dev/null; as_a rs_ start-branch plans/A1.plan.md work >/dev/null 2>&1; as_a ps_ release A1 >/dev/null
before="$(snap)"
run as_a rs_ cleanup-plan A1; assert_eq "$CODE" "2" "an approved plan"; assert_contains "$ERR" "not done or waiting"
as_a ps_ claim A1 build >/dev/null; as_a ps_ set plans/A1.plan.md status executing >/dev/null
as_a ps_ set plans/A1.plan.md status failed >/dev/null; as_a ps_ release A1 >/dev/null
before="$(snap)"
run as_a rs_ cleanup-plan A1; assert_eq "$CODE" "2" "a failed plan keeps its worktree (D-P10)"; assert_contains "$ERR" "run-state.sh gc lists it"
assert_eq "$(snap)" "$before" "nothing done"
built as_a I1; as_a ps_ release I1 >/dev/null
before="$(snap)"
run sh -c 'cd "$1" && shift && exec "$@"' x "$W/I1" env CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$BASH" "$RS" cleanup-plan I1
assert_eq "$CODE" "2" "from inside its own worktree"; assert_contains "$ERR" "run it from the main checkout"
assert_eq "$(snap)" "$before" "nothing done"
git worktree add -q -b elsewhere-x "$SB/../cu-elsewhere-$$" 2>/dev/null; ELSE="$(cd "$SB/../cu-elsewhere-$$" && pwd -P)"; SANDBOXES+=("$ELSE")
run sh -c 'cd "$1" && shift && exec "$@"' x "$ELSE" env CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$BASH" "$RS" cleanup-plan I1
assert_eq "$CODE" "2" "a linked worktree that is not a plan worktree"; assert_contains "$ERR" "git worktree"
git worktree remove "$ELSE"
t "a plan that records no branch: no worktree, no DB names (no run key)"
plan N1; as_a ps_ claim N1 build >/dev/null; as_a ps_ set plans/N1.plan.md status executing >/dev/null
as_a ps_ set plans/N1.plan.md status done >/dev/null; as_a ps_ release N1 >/dev/null
run as_a rs_ cleanup-plan N1
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "no worktree: " "says so"; assert_contains "$OUT" "records no branch"
assert_not_contains "$OUT" "test database" "no key, no names"; assert_contains "$ERR" "no run key is known for N1"


t "no worktree, and a test env file test-env.sh will not clear: kept, and the exit is 12 (not 0)"
plan N2; as_a ps_ claim N2 build >/dev/null; as_a ps_ set plans/N2.plan.md status executing >/dev/null
as_a ps_ set plans/N2.plan.md status done >/dev/null; as_a ps_ release N2 >/dev/null
printf 'HANDMADE=1\n' > .asdlc/test.env
run as_a rs_ cleanup-plan N2
assert_eq "$CODE" "12" "exit"; assert_contains "$OUT" "kept test env file $SB/.asdlc/test.env: refusing: " "says why"
assert_contains "$OUT" "no worktree: " "no worktree"; assert_eq "$(cat .asdlc/test.env)" "HANDMADE=1" "the file is kept"
rm -f .asdlc/test.env

# waiting_built <ID> [pr url]: a two-slice plan this session built on slice 1 in its worktree (with its test env
# file), now waiting (its slice PR opened, later slices left), the pr recorded when given; the claim released.
waiting_built() {
  local id="$1"
  printf '# %s: plan\n\n## Changes\n### Task 1\nDo it.\n\n### Task 2\nThen this.\n\n## PR slices\n| Slice | Tasks | Why separate |\n|---|---|---|\n| 1 | 1 | first |\n| 2 | 2 | second |\n' "$id" > "plans/$id.plan.md"
  "$PS" stamp "plans/$id.plan.md" >/dev/null; approve_plan "plans/$id.plan.md"   # an approval hash (helpers.sh): a stamp hash is never RUNNABLE
  as_a ps_ claim "$id" build >/dev/null || nok "claim $id failed"
  as_a rs_ start-branch "plans/$id.plan.md" "work" >/dev/null 2>&1 || nok "start-branch $id failed"
  as_a te_ write "$id" --tree "$W/$id" >/dev/null || nok "test-env write $id failed"
  echo "$id" > "$W/$id/$id.txt"; git -C "$W/$id" add "$id.txt"; git -C "$W/$id" commit -qm "$id"
  if [ -n "${2:-}" ]; then as_a ps_ set "plans/$id.plan.md" pr "$2" >/dev/null || nok "set pr $id failed"; fi
  as_a ps_ set "plans/$id.plan.md" status executing >/dev/null
  as_a ps_ set "plans/$id.plan.md" status waiting >/dev/null || nok "set waiting $id failed"
  as_a ps_ release "$id" >/dev/null
}

t "1.17.0 (council Nit 4): a waiting plan with no pr recorded is refused (2), nothing done"
cu_sandbox
waiting_built WN
assert_eq "$(ps_ get plans/WN.plan.md status)/$(ps_ get plans/WN.plan.md pr)" "waiting/" "waiting, no pr"
before="$(snap)"
run as_a rs_ cleanup-plan WN
assert_eq "$CODE" "2" "exit"; assert_eq "$OUT" "" "no action line"
assert_contains "$ERR" "refusing: WN is waiting but records no pr, so no PR of it can have merged" "says why"
assert_contains "$ERR" "nothing done" "says nothing was done"
assert_eq "$(snap)" "$before" "nothing done"
assert_eq "$(sed -n 's/^ASDLC_RUN_KEY=//p' "$W/WN/.asdlc/test.env")" "WN" "its test env file is kept"
[ -d "$W/WN" ] && ok || nok "the worktree is kept"

t "1.17.0: a waiting plan with its pr recorded is cleaned up as before; a done plan still needs no pr"
waiting_built WP "https://bitbucket.org/acme/widgets/pull-requests/9"
run as_a rs_ cleanup-plan WP
assert_eq "$CODE" "0" "exit"
has_line "$OUT" "cleared $W/WP/.asdlc/test.env (WP)"
has_line "$OUT" "removed worktree $W/WP (branch $(ps_ get plans/WP.plan.md branch) kept)"
[ ! -e "$W/WP" ] && ok || nok "the worktree is gone"
built as_a DN; as_a ps_ release DN >/dev/null
assert_eq "$(ps_ get plans/DN.plan.md status)/$(ps_ get plans/DN.plan.md pr)" "done/" "done, no pr"
run as_a rs_ cleanup-plan DN
assert_eq "$CODE" "0" "a done plan with no pr: exit"
has_line "$OUT" "removed worktree $W/DN (branch $(ps_ get plans/DN.plan.md branch) kept)"

finish
