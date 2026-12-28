#!/usr/bin/env bash
# W-1: asdlc_linked_worktree, the refusal in run-state.sh lock/start-branch and jira-setup.sh,
# the missing-config hint, and find-branch/find-pr from a worktree. Plan worktrees (1.15.0): start-branch,
# tree-path, tree-status, stage, WORKTREE_LINKS, and the S2 council fixes: every script called from inside
# a plan worktree acts on the main checkout (F1), run-state.sh main-status (F2), the recorded-branch check
# (F3), stage's .env* and case rules (F4) and the migration dirty check (F7). One synthetic session (this
# shell, its own CLAUDE_PID and CLAUDE_CODE_SESSION_ID below).
. "$(dirname "$0")/helpers.sh"
RS="$S/run-state.sh"; PS="$SHARED/plan-state.sh"; JC="$S/jira-conf.sh"; JS="$S/jira-setup.sh"
# lock registers the calling session: one synthetic session (this shell), never the real one's values.
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="wt000000-test-session"
unset ASDLC_SESSION_COMM

# A parent directory (mktemp -d, resolved, cleaned up) holding <parent>/main: a repo with one commit
# on main and the test config. $1 = tracked|untracked says whether the config is committed.
# Every worktree is created inside the same parent. Sets P and M, and cd's into main.
wt_sandbox() {
  unset ASDLC_FIXTURES ASDLC_FIXTURE_LOG
  P="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$P"); M="$P/main"
  mkdir "$M"; cd "$M" || exit 1
  git init -q -b main . 2>/dev/null || { git init -q .; git checkout -q -b main; }
  mkdir -p .asdlc
  { echo "JIRA_BASE_URL=https://example.atlassian.net"; echo "JIRA_PROJECT_KEY=PROJ"
    echo "BB_WORKSPACE=acme"; echo "BB_REPO=widgets"; echo "TARGET_BRANCH=main"; } > .asdlc/jira.conf
  echo base > README; git add README
  if [ "${1:-untracked}" = tracked ]; then git add .asdlc/jira.conf; fi
  git commit -qm base
}
plan_in() {  # <dir> <ID> [branch]: a stamped, approved plan in <dir>/plans
  mkdir -p "$1/plans"
  printf '# %s: plan\n\n## Must still work\n- keeps x working\n\n## Changes\n### Task 1\nDo it.\n' "$2" > "$1/plans/$2.plan.md"
  "$PS" stamp "$1/plans/$2.plan.md" >/dev/null
  approve_plan "$1/plans/$2.plan.md"
  if [ -n "${3:-}" ]; then "$PS" set "$1/plans/$2.plan.md" branch "$3" >/dev/null; fi
}
# msw_ok <plan>: the plan's must-still-work table, written by init and filled so that the check passes (every row a manual
# check), for the stage tests: stage refuses (23) without a passing check. Run it where plan is a valid path (the main checkout).
msw_ok() {
  local f="${1%.plan.md}/must-still-work.md"
  "$SHARED/must-still-work.sh" init "$1" >/dev/null || return 1
  sed -e 's/<test \(MSW-[0-9]*\)>/manual: open the page and look at it/' -e 's/<result \(MSW-[0-9]*\)>/manual/' "$f" > "$f.n" && mv "$f.n" "$f"
}
# <dir> -> "<rc>:<main>" for asdlc_linked_worktree, run in <dir>.
probe() { (cd "$1" && bash -c '. "$1/lib.sh"; if asdlc_linked_worktree; then echo "0:$ASDLC_MAIN_CHECKOUT"; else echo "1:$ASDLC_MAIN_CHECKOUT"; fi' x "$S" 2>&1); }

# ---- detection ---------------------------------------------------------------------------------

t "case 1: the main checkout root, a subdirectory of it, and a symlinked path are not linked"
wt_sandbox
assert_eq "$(probe "$M")" "1:" "main root"
mkdir -p "$M/sub/deep"; assert_eq "$(probe "$M/sub/deep")" "1:" "main subdirectory"
ln -s "$M" "$P/via-link"; assert_eq "$(probe "$P/via-link")" "1:" "through a symlink"
assert_eq "$(probe "$P/via-link/sub")" "1:" "subdirectory through a symlink"

t "case 2: a linked worktree and a subdirectory of it are linked; main is reported"
git worktree add -q "$P/wt" -b wt 2>/dev/null
assert_eq "$(probe "$P/wt")" "0:$M" "worktree root"
mkdir -p "$P/wt/sub"; assert_eq "$(probe "$P/wt/sub")" "0:$M" "worktree subdirectory"
ln -s "$P/wt" "$P/wt-link"; assert_eq "$(probe "$P/wt-link")" "0:$M" "worktree through a symlink"

t "case 3: a submodule is not linked"
SUBSRC="$P/subsrc"; mkdir "$SUBSRC"; (cd "$SUBSRC" && git init -q -b main . 2>/dev/null; echo s > s; git add s; git commit -qm s)
if (cd "$M" && git -c protocol.file.allow=always submodule add -q "$SUBSRC" vendor/sub >/dev/null 2>&1); then
  assert_eq "$(probe "$M/vendor/sub")" "1:" "submodule"
else
  echo "  note: this git refused 'submodule add' from a local path; the submodule case is skipped"
fi

t "case 4: a bare repo, the inside of .git, and a directory outside git are not linked"
git clone -q --bare "$M" "$P/b.git"
assert_eq "$(probe "$P/b.git")" "1:" "bare repo"
assert_eq "$(probe "$M/.git")" "1:" "inside .git"
OUTSIDE="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$OUTSIDE")
assert_eq "$(probe "$OUTSIDE")" "1:" "outside git"

t "case 4b: the bare layout is not refused, and find-branch exits 1"
git -C "$P/b.git" worktree add -q "$P/b-wt" -b bw 2>/dev/null
mkdir -p "$P/b-wt/.asdlc"; cp "$M/.asdlc/jira.conf" "$P/b-wt/.asdlc/jira.conf"
assert_eq "$(probe "$P/b-wt")" "1:" "bare layout worktree"
cd "$P/b-wt"
run "$RS" lock; assert_eq "$CODE" "0" "lock in the bare layout"; ID="$OUT"
assert_file "$P/b-wt/plans/.jira-run.lock/version"
assert_file "$P/b-wt/plans/.runs/wt000000-test-session/owner"
run "$RS" unlock "$ID"; assert_eq "$CODE" "0" "unlock in the bare layout"
run "$JS" check; case "$ERR" in *"git worktree"*) nok "jira-setup refused the bare layout: $ERR" ;; *) ok ;; esac
[ "$CODE" != 2 ] && ok || nok "jira-setup exit 2 in the bare layout"
run "$PS" find-branch feature/PROJ-9-none; assert_eq "$CODE" "1" "find-branch exit in the bare layout"

t "case 4c: the same commands in a non-bare worktree refuse (2) and find-branch exits 3"
cd "$P/wt"; mkdir -p .asdlc; cp "$M/.asdlc/jira.conf" .asdlc/jira.conf
run "$RS" lock; assert_eq "$CODE" "2" "lock"
run "$JS" check; assert_eq "$CODE" "2" "jira-setup check"
run "$PS" find-branch feature/PROJ-9-none; assert_eq "$CODE" "3" "find-branch"
rm -rf "$P/wt/.asdlc"

# ---- the refusal ----------------------------------------------------------------------------------

t "case 5: in a worktree, lock refuses and writes nothing in either checkout"
cd "$P/wt"
run "$RS" lock; assert_eq "$CODE" "2" "exit"
assert_contains "$ERR" "git worktree"; assert_contains "$ERR" "$M" "names the main checkout"
assert_contains "$ERR" "parallel flow" "names the parallel flow (D-P6)"
assert_contains "$ERR" "start more Claude Code sessions in the main checkout" "says how to run in parallel"
[ ! -e "$P/wt/plans/.jira-run.lock" ] && [ ! -e "$M/plans/.jira-run.lock" ] && ok || nok "a lock was written"
[ ! -e "$P/wt/plans/.runs" ] && [ ! -e "$M/plans/.runs" ] && ok || nok "a run was registered"

t "case 5: start-branch refuses and leaves the branch and the plan unchanged"
plan_in "$P/wt" PROJ-5
cp "$P/wt/plans/PROJ-5.plan.md" "$P/plan.before"; before="$(git symbolic-ref --short HEAD)"
mkdir -p .asdlc; cp "$M/.asdlc/jira.conf" .asdlc/jira.conf
run "$RS" start-branch plans/PROJ-5.plan.md "do it"; assert_eq "$CODE" "2" "exit"
assert_contains "$ERR" "git worktree"
assert_eq "$(git symbolic-ref --short HEAD)" "$before" "branch"
cmp -s "$P/wt/plans/PROJ-5.plan.md" "$P/plan.before" && ok || nok "plan changed"
rm -rf "$P/wt/.asdlc"

t "case 5: jira-setup init, docs and check each refuse and create nothing"
for sub in init docs check; do
  run "$JS" "$sub"; assert_eq "$CODE" "2" "$sub exit"; assert_contains "$ERR" "git worktree" "$sub"
done
[ ! -e "$P/wt/.asdlc" ] && [ ! -e "$P/wt/docs" ] && ok || nok "files were created in the worktree"

t "case 6: in the main checkout, lock and unlock work"
cd "$M"
run "$RS" lock; assert_eq "$CODE" "0" "lock"; ID="$OUT"
run "$RS" unlock "$ID"; assert_eq "$CODE" "0" "unlock"

# ---- the missing-config hint -------------------------------------------------------------------

t "case 7: untracked main config, none in the worktree: the hint says not committed"
wt_sandbox untracked; git worktree add -q "$P/wt" -b wt 2>/dev/null
cd "$P/wt"; run "$JC"; assert_eq "$CODE" "1" "exit"
case "$ERR" in "No Jira config at "*) ok ;; *) nok "does not start with the original sentence: $ERR" ;; esac
assert_contains "$ERR" "not committed"; assert_contains "$ERR" "$M" "names the main checkout"
assert_contains "$ERR" "run /asdlc:jira-setup in the project repo first." "first sentence kept"

t "case 7: committed on main after the worktree branched: not on this worktree's branch"
(cd "$M" && git add .asdlc/jira.conf && git commit -qm conf)
run "$JC"; assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "not on this worktree's branch"
assert_not_contains "$ERR" "not committed"

t "case 7: in the main checkout with no config the message is the 1.8.1 one, byte for byte"
wt_sandbox untracked; rm .asdlc/jira.conf; cd "$M"
run "$JC"; assert_eq "$ERR" "No Jira config at $M/.asdlc/jira.conf — run /asdlc:jira-setup in the project repo first."

t "case 7: --conf <missing file> in a worktree gives no hint"
wt_sandbox untracked; git worktree add -q "$P/wt" -b wt 2>/dev/null; cd "$P/wt"
run "$JC" --conf "$P/nope.conf"; assert_eq "$CODE" "1" "exit"
assert_eq "$ERR" "No Jira config at $P/nope.conf — run /asdlc:jira-setup in the project repo first." "no hint"

t "case 7b: with the config committed before the worktree, jira-conf.sh still works there"
wt_sandbox tracked; git worktree add -q "$P/wt" -b wt 2>/dev/null; cd "$P/wt"
run "$JC" STATUS_TESTING; assert_eq "$CODE/$OUT" "0/Testing" "STATUS_TESTING"
run "$JC" TARGET_BRANCH; assert_eq "$CODE/$OUT" "0/main" "TARGET_BRANCH"
run "$JC"; assert_eq "$CODE" "0" "all keys"; assert_contains "$OUT" "JIRA_PROJECT_KEY=PROJ"

# ---- find-branch / find-pr from a worktree ----------------------------------------------------

t "case 7c: a plan in the main checkout's plans/ is found from the worktree"
wt_sandbox tracked; git worktree add -q "$P/wt" -b wt 2>/dev/null
plan_in "$M" PROJ-7 feature/PROJ-7-x
"$PS" set "$M/plans/PROJ-7.plan.md" pr "https://bitbucket.org/acme/widgets/pull-requests/42" >/dev/null
cd "$P/wt"
run "$PS" find-branch feature/PROJ-7-x; assert_eq "$CODE/$OUT" "0/$M/plans/PROJ-7.plan.md" "find-branch"
run "$PS" find-pr 42; assert_eq "$CODE/$OUT" "0/$M/plans/PROJ-7.plan.md" "find-pr"
run "$PS" slice "$OUT"; assert_eq "$CODE" "0" "slice works on the printed path"
t "case 7c: the same plan also in the worktree (plans/ tracked): counted once, the main checkout's path"
mkdir -p "$P/wt/plans"; cp "$M/plans/PROJ-7.plan.md" "$P/wt/plans/PROJ-7.plan.md"
run "$PS" find-branch feature/PROJ-7-x; assert_eq "$CODE/$OUT" "0/$M/plans/PROJ-7.plan.md" "find-branch dedupes"
run "$PS" find-pr 42; assert_eq "$CODE/$OUT" "0/$M/plans/PROJ-7.plan.md" "find-pr dedupes"
t "case 7c: a different plan in the worktree claiming the same branch: exit 2, both named"
plan_in "$P/wt" PROJ-8 feature/PROJ-7-x
run "$PS" find-branch feature/PROJ-7-x; assert_eq "$CODE/$OUT" "2/" "two different plans"
assert_contains "$ERR" "PROJ-7.plan.md" "names the first"; assert_contains "$ERR" "PROJ-8.plan.md" "names the second"
rm -f "$P/wt/plans/PROJ-8.plan.md"
t "case 7c: a plan only in the worktree is found, with an absolute path"
rm -f "$M/plans/PROJ-7.plan.md"
run "$PS" find-branch feature/PROJ-7-x; assert_eq "$CODE/$OUT" "0/$P/wt/plans/PROJ-7.plan.md" "worktree plan"
t "case 7c: no plan anywhere: exit 3 in a worktree, exit 1 in the main checkout"
run "$PS" find-branch feature/PROJ-8-none; assert_eq "$CODE" "3" "worktree"
run "$PS" find-pr 99; assert_eq "$CODE" "3" "find-pr in a worktree"
cd "$M"; run "$PS" find-branch feature/PROJ-8-none; assert_eq "$CODE" "1" "main checkout"
t "case 7c: a symlinked plans/ in the main checkout is refused"
mv "$M/plans" "$M/plans.real"; ln -s "$M/plans.real" "$M/plans"
cd "$P/wt"; run "$PS" find-branch feature/PROJ-8-none; assert_eq "$CODE" "2" "symlinked main plans"
t "case 7c: plans/ really tracked in git: the worktree has its own checked-out copy"
wt_sandbox tracked; plan_in "$M" PROJ-7 feature/PROJ-7-x
git add plans/PROJ-7.plan.md; git commit -qm plan; git worktree add -q "$P/wt" -b wt 2>/dev/null
assert_eq "$(test -f "$P/wt/plans/PROJ-7.plan.md" && echo yes)" "yes" "the worktree holds its own copy"
cd "$P/wt"; run "$PS" find-branch feature/PROJ-7-x; assert_eq "$CODE/$OUT" "0/$M/plans/PROJ-7.plan.md" "tracked: exit 0, main path"
run "$PS" find-pr 5; assert_eq "$CODE" "3" "an unknown PR is still exit 3"

# ---- old git ----------------------------------------------------------------------------------------

t "case 8: an old git that echoes --git-common-dir means not linked"
wt_sandbox tracked; git worktree add -q "$P/wt" -b wt 2>/dev/null
FB="$P/fakebin"; mkdir "$FB"; REALGIT="$(command -v git)"
cat > "$FB/git" <<FAKE
#!/bin/bash
for a in "\$@"; do if [ "\$a" = "--git-common-dir" ]; then echo "--git-common-dir"; exit 0; fi; done
exec "$REALGIT" "\$@"
FAKE
chmod +x "$FB/git"
assert_eq "$(cd "$P/wt" && PATH="$FB:$PATH" bash -c '. "$1/lib.sh"; if asdlc_linked_worktree; then echo 0; else echo 1; fi' x "$S")" "1" "old git"

# ---- plan worktrees (parallel builds S2a): start-branch makes <MAIN>/.worktrees/<id> ------------------

# A bare "origin" in the sandbox's parent, with main pushed to it.
wt_origin() {
  git init -q --bare "$P/origin.git" && git -C "$P/origin.git" symbolic-ref HEAD refs/heads/main; git -C "$M" remote add origin "$P/origin.git"; git -C "$M" push -q -u origin main
}
# A commit on origin's main that the main checkout does not have.
upstream_commit() {
  git clone -q -b main "$P/origin.git" "$P/up" && (cd "$P/up" && echo up > upstream.txt && git add upstream.txt \
    && git commit -qm upstream && git push -q origin main); rm -rf "$P/up"
}
head_of() { git -C "$1" symbolic-ref --short -q HEAD; }
sha_of() { git -C "$1" rev-parse HEAD; }
line() { printf '%s\n' "$1" | sed -n "${2}p"; }
nlines() { printf '%s\n' "$1" | wc -l | tr -d ' '; }
excl_count() { grep -cxF -- "$1" "$M/.git/info/exclude" 2>/dev/null || true; }
wt_box() {  # a sandbox with the config tracked, an origin, and plan <ID> approved in the main checkout
  wt_sandbox tracked; wt_origin; plan_in "$M" "$1"
}

t "case 9: a new plan gets its branch in <MAIN>/.worktrees/<id>, from origin's target; the main checkout is untouched"
wt_box PROJ-10; upstream_commit
echo "local edit" >> README                      # uncommitted work in the main checkout does not matter
before_sha="$(sha_of "$M")"
WT="$M/.worktrees/PROJ-10"
run "$RS" start-branch plans/PROJ-10.plan.md "New thing!"
assert_eq "$CODE" "0" "exit"
assert_eq "$(line "$OUT" 1)" "feature/PROJ-10-new-thing" "line 1: the branch"
assert_eq "$(line "$OUT" 2)" "WORKTREE $WT" "line 2: the worktree"
assert_eq "$(nlines "$OUT")" "2" "two lines, no LEGACY"
assert_contains "$ERR" "created feature/PROJ-10-new-thing from origin/main in $WT"
assert_eq "$(head_of "$WT")" "feature/PROJ-10-new-thing" "the worktree has the branch"
[ -f "$WT/upstream.txt" ] && ok || nok "the worktree was not cut from origin's main after a fetch"
run git -C "$WT" rev-parse --abbrev-ref --symbolic-full-name '@{u}'; [ "$CODE" -ne 0 ] && ok || nok "the branch tracks $OUT (want --no-track)"
assert_eq "$("$PS" get plans/PROJ-10.plan.md branch)" "feature/PROJ-10-new-thing" "recorded in the plan"
assert_eq "$(head_of "$M")" "main" "main checkout branch unchanged"
assert_eq "$(sha_of "$M")" "$before_sha" "main checkout HEAD unchanged"
assert_eq "$(git -C "$M" diff --name-only)" "README" "main checkout's own edit kept"
[ ! -e "$M/upstream.txt" ] && ok || nok "the main checkout was fast-forwarded"
assert_eq "$(excl_count '/.worktrees/')" "1" "/.worktrees/ excluded"
assert_not_contains "$(git -C "$M" status --porcelain)" ".worktrees" "the main checkout's status does not list the worktrees"
assert_eq "$("$PS" check plans/PROJ-10.plan.md)" "RUNNABLE" "still runnable"

t "case 9: tree-path and tree-status read the plan's worktree"
run "$RS" tree-path plans/PROJ-10.plan.md; assert_eq "$CODE/$OUT" "0/$WT" "tree-path"
run "$RS" tree-path PROJ-10; assert_eq "$CODE/$OUT" "0/$WT" "tree-path, bare id"
run "$RS" tree-status PROJ-10; assert_eq "$CODE/$OUT" "0/" "tree-status: clean (the main checkout's edit is not the plan's)"
echo wip >> "$WT/README"; mkdir -p "$WT/plans"; echo x > "$WT/new.txt"
run "$RS" tree-status PROJ-10; assert_eq "$CODE/$OUT" "0/ M README" "tree-status: tracked changes only"
assert_eq "$(head_of "$M")/$(sha_of "$M")" "main/$before_sha" "read-only"

t "case 9: resume reuses the worktree with its uncommitted work; the exclude entry is added once"
run "$RS" start-branch plans/PROJ-10.plan.md "New thing!"
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" "feature/PROJ-10-new-thing
WORKTREE $WT" "same two lines"
assert_contains "$ERR" "resuming feature/PROJ-10-new-thing in $WT"
assert_eq "$(git -C "$WT" diff --name-only)" "README" "the crashed run's work is still there"
assert_eq "$(excl_count '/.worktrees/')" "1" "still one exclude line"
assert_eq "$(head_of "$M")/$(sha_of "$M")" "main/$before_sha" "main checkout unchanged"

t "case 10: a worktree removed by hand is re-added for the recorded branch, with its commits"
git -C "$WT" checkout -q -- README; rm -f "$WT/new.txt"; rm -rf "$WT/plans"
echo done > "$WT/work.txt"; git -C "$WT" add work.txt; git -C "$WT" commit -qm work; work_sha="$(sha_of "$WT")"
rm -rf "$WT"
run "$RS" tree-path PROJ-10; assert_eq "$CODE" "1" "tree-path: no worktree now"; assert_contains "$ERR" "was removed"
run "$RS" start-branch plans/PROJ-10.plan.md "New thing!"
assert_eq "$CODE" "0" "exit"; assert_eq "$(line "$OUT" 2)" "WORKTREE $WT" "line 2"
assert_contains "$ERR" "re-added its worktree $WT"
assert_eq "$(head_of "$WT")/$(sha_of "$WT")" "feature/PROJ-10-new-thing/$work_sha" "the branch and its commit"
git -C "$M" worktree remove "$WT"                 # the clean way, by a human
run "$RS" start-branch plans/PROJ-10.plan.md "New thing!"; assert_eq "$CODE" "0" "re-added after git worktree remove"
assert_eq "$(head_of "$WT")" "feature/PROJ-10-new-thing" "branch"
assert_eq "$(head_of "$M")/$(sha_of "$M")" "main/$before_sha" "main checkout unchanged"

t "case 10: the plan's worktree on another branch: clean -> switched back; dirty -> 12 (the dirty check runs there)"
git -C "$WT" checkout -q -b side-x
run "$RS" start-branch plans/PROJ-10.plan.md "x"; assert_eq "$CODE" "0" "clean: exit"
assert_eq "$(head_of "$WT")" "feature/PROJ-10-new-thing" "switched back"
git -C "$WT" checkout -q side-x; echo dirty >> "$WT/README"
run "$RS" start-branch plans/PROJ-10.plan.md "x"; assert_eq "$CODE" "12" "dirty: exit"
assert_contains "$ERR" "uncommitted changes on 'side-x' in $WT"
assert_eq "$(head_of "$WT")" "side-x" "left alone"; assert_eq "$(git -C "$WT" diff --name-only)" "README" "its changes kept"
git -C "$WT" checkout -q -- README; git -C "$WT" checkout -q feature/PROJ-10-new-thing

t "case 11: a worktree in the way is exit 20, and nothing is written"
plan_in "$M" PROJ-11; mkdir -p "$M/.worktrees/PROJ-11"; echo keep > "$M/.worktrees/PROJ-11/mine.txt"
run "$RS" start-branch plans/PROJ-11.plan.md "x"; assert_eq "$CODE" "20" "a plain directory at <WT>"
assert_contains "$ERR" "$M/.worktrees/PROJ-11 already exists"; assert_contains "$ERR" "never removes a worktree"
assert_eq "$("$PS" get plans/PROJ-11.plan.md branch)" "" "nothing recorded"
assert_eq "$(git -C "$M" branch --list 'feature/PROJ-11-*')" "" "no branch created"
assert_eq "$(cat "$M/.worktrees/PROJ-11/mine.txt")" "keep" "the directory is untouched"
rm -rf "$M/.worktrees/PROJ-11"
git -C "$M" worktree add -q "$P/elsewhere" -b feature/PROJ-11-x 2>/dev/null
"$PS" set "$M/plans/PROJ-11.plan.md" branch feature/PROJ-11-x >/dev/null
run "$RS" start-branch plans/PROJ-11.plan.md "x"; assert_eq "$CODE" "20" "the branch is checked out in another worktree"
assert_contains "$ERR" "is checked out in another worktree, $P/elsewhere"
[ ! -e "$M/.worktrees/PROJ-11" ] && ok || nok "a worktree was added"
run "$RS" tree-path PROJ-11; assert_eq "$CODE" "1" "tree-path"; assert_contains "$ERR" "is checked out in $P/elsewhere"
git -C "$M" worktree remove "$P/elsewhere"; git -C "$M" worktree add -q --detach "$M/.worktrees/PROJ-11" 2>/dev/null
git -C "$M" branch feature/PROJ-11-y
"$PS" set "$M/plans/PROJ-11.plan.md" branch feature/PROJ-11-y >/dev/null
echo dirty >> "$M/.worktrees/PROJ-11/README"
run "$RS" start-branch plans/PROJ-11.plan.md "x"; assert_eq "$CODE" "12" "a detached, dirty plan worktree"
assert_contains "$ERR" "uncommitted changes on 'detached HEAD'"

t "case 11: symlinked or tracked .worktrees, a symlinked <WT>: refused (2)"
wt_box PROJ-12; mkdir "$P/real"; ln -s "$P/real" "$M/.worktrees"
run "$RS" start-branch plans/PROJ-12.plan.md "x"; assert_eq "$CODE" "2" "symlinked .worktrees"
assert_eq "$("$PS" get plans/PROJ-12.plan.md branch)" "" "nothing recorded"
rm "$M/.worktrees"; mkdir -p "$M/.worktrees"; ln -s "$P/real" "$M/.worktrees/PROJ-12"
run "$RS" start-branch plans/PROJ-12.plan.md "x"; assert_eq "$CODE" "2" "symlinked <WT>"
rm "$M/.worktrees/PROJ-12"; echo t > "$M/.worktrees/tracked"; git -C "$M" add -f .worktrees/tracked; git -C "$M" commit -qm t
run "$RS" start-branch plans/PROJ-12.plan.md "x"; assert_eq "$CODE" "2" "tracked .worktrees"
assert_eq "$(git -C "$M" branch --list 'feature/*')" "" "no branch created"

# LEGACY(1.13/1.14): case 12 and F7 test the migration of plans started under 1.13 or 1.14; remove them with it
# (in 2.0, or once no 1.13 or 1.14 plan can still be in flight).
t "case 12: migration: a 1.14 plan whose branch is checked out in a dirty main checkout resumes in place (legacy)"
wt_box PROJ-13
git checkout -q -b feature/PROJ-13-old; echo old > old.txt; git add old.txt; git commit -qm old; old_sha="$(sha_of "$M")"
"$PS" set plans/PROJ-13.plan.md branch feature/PROJ-13-old >/dev/null
echo wip >> README
run "$RS" start-branch plans/PROJ-13.plan.md "old"
assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "feature/PROJ-13-old
WORKTREE $M
LEGACY" "branch, the main checkout as the tree, LEGACY"
assert_contains "$ERR" "legacy mode"
assert_eq "$(head_of "$M")/$(sha_of "$M")" "feature/PROJ-13-old/$old_sha" "still on its branch"
assert_eq "$(git -C "$M" diff --name-only)" "README" "its work kept"
[ ! -e "$M/.worktrees/PROJ-13" ] && ok || nok "a worktree was added in legacy mode"
run "$RS" tree-path PROJ-13; assert_eq "$CODE/$OUT" "0/$M
LEGACY" "tree-path: the main checkout, LEGACY"
run "$RS" tree-status PROJ-13; assert_eq "$CODE/$OUT" "0/ M README" "tree-status of the main checkout"

t "case 12: migration: clean, the main checkout goes back to the target and the branch moves into its worktree"
git checkout -q -- README
run "$RS" start-branch plans/PROJ-13.plan.md "old"
assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "feature/PROJ-13-old
WORKTREE $M/.worktrees/PROJ-13" "the worktree, no LEGACY"
assert_contains "$ERR" "moved it out of the main checkout"
assert_eq "$(head_of "$M")" "main" "the main checkout is on the target branch"
assert_eq "$(head_of "$M/.worktrees/PROJ-13")/$(sha_of "$M/.worktrees/PROJ-13")" "feature/PROJ-13-old/$old_sha" "the worktree has the branch and its commit"
assert_eq "$(excl_count '/.worktrees/')" "1" "excluded"
run "$RS" tree-path PROJ-13; assert_eq "$CODE/$OUT" "0/$M/.worktrees/PROJ-13" "tree-path"

t "case 12: migration: the target branch held by another worktree -> exit 1 naming it; nothing changes"
wt_box PROJ-14
git worktree add -q "$P/held" -b held-x 2>/dev/null; git checkout -q -b feature/PROJ-14-old
git -C "$P/held" checkout -q main            # the target branch, free now, held by another worktree
"$PS" set plans/PROJ-14.plan.md branch feature/PROJ-14-old >/dev/null
run "$RS" start-branch plans/PROJ-14.plan.md "old"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "main is checked out in the worktree $P/held" "names the worktree"
assert_eq "$(head_of "$M")" "feature/PROJ-14-old" "the main checkout is still on its branch"
[ ! -e "$M/.worktrees/PROJ-14" ] && ok || nok "a worktree was added"

t "case 12: a new plan does not need the target branch: works while another worktree has it checked out"
plan_in "$M" PROJ-15
run "$RS" start-branch plans/PROJ-15.plan.md "free"
assert_eq "$CODE/$(line "$OUT" 2)" "0/WORKTREE $M/.worktrees/PROJ-15" "exit and worktree"
assert_eq "$(head_of "$M")" "feature/PROJ-14-old" "the main checkout's branch unchanged"

t "case 13: a new plan with no origin: exit 1, nothing recorded"
wt_sandbox tracked; plan_in "$M" PROJ-16
run "$RS" start-branch plans/PROJ-16.plan.md "x"; assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "could not fetch main from origin"
assert_eq "$("$PS" get plans/PROJ-16.plan.md branch)" "" "nothing recorded"
assert_eq "$(git -C "$M" branch --list 'feature/*')" "" "no branch"

t "case 13: worktree add fails -> the recorded branch is cleared again"
wt_box PROJ-17; git branch feature/PROJ-17-x/y          # a ref below the name makes 'worktree add -b' fail
run "$RS" start-branch plans/PROJ-17.plan.md "x"; assert_eq "$CODE" "1" "exit"
assert_eq "$("$PS" get plans/PROJ-17.plan.md branch)" "" "branch field cleared"
assert_eq "$(head_of "$M")" "main" "main checkout unchanged"

t "case 13: tree-path and tree-status: no branch recorded (1), bad input (2)"
run "$RS" tree-path PROJ-17; assert_eq "$CODE" "1" "no branch"; assert_contains "$ERR" "records no branch"
run "$RS" tree-status PROJ-17; assert_eq "$CODE" "1" "tree-status, no branch"
run "$RS" tree-path PROJ-99; assert_eq "$CODE" "2" "no such plan"
run "$RS" tree-path '../x'; assert_eq "$CODE" "2" "a bad id"
run "$RS" tree-path; assert_eq "$CODE" "2" "usage"

# ---- WORKTREE_LINKS ----------------------------------------------------------------------------------

t "case 14: WORKTREE_LINKS: bad paths are refused (2) before any git step"
wt_box PROJ-20; mkdir -p "$M/.venv" "$M/sub/deep"; echo e > "$M/.env"; echo t > "$M/sub/tracked.txt"
git -C "$M" add sub/tracked.txt; git -C "$M" commit -qm sub; git -C "$M" push -q origin main
mkdir -p "$P/up"                                  # so '../up' exists: refused for its '..', not as missing
for pair in "../up|'..' segment" "/abs/path|absolute" "plans|belongs to the main checkout" "prds/x|belongs to the main checkout" \
            ".asdlc|belongs to the main checkout" ".git|names .git" "a/.git/b|names .git" ".worktrees|belongs to the main checkout" \
            "sub/../plans|'..' segment" "./plans|'.' segment" "sub//deep|empty or '.' segment" "-rf|starts with '-'" \
            "a*b|use only letters" "missing|does not exist" "README|tracked by git" "sub/tracked.txt|tracked by git" "sub|tracked by git"; do
  bad="${pair%%|*}"; why="${pair#*|}"
  { grep -v '^WORKTREE_LINKS=' "$M/.asdlc/jira.conf"; printf 'WORKTREE_LINKS=%s\n' "$bad"; } > "$P/c" && cp "$P/c" "$M/.asdlc/jira.conf"
  run "$RS" start-branch plans/PROJ-20.plan.md "x"
  assert_eq "$CODE" "2" "'$bad' exit"; assert_contains "$ERR" "WORKTREE_LINKS path '$bad' is refused: " "'$bad' named"
  assert_contains "$ERR" "$why" "'$bad' reason"
done
assert_eq "$("$PS" get plans/PROJ-20.plan.md branch)" "" "nothing recorded"
[ ! -e "$M/.worktrees" ] && ok || nok ".worktrees was created"
assert_eq "$(git -C "$M" branch --list 'feature/*')" "" "no branch"
git -C "$M" checkout -q -- .asdlc/jira.conf

t "case 14: WORKTREE_LINKS: each path is linked into a new worktree and git-excluded"
printf 'WORKTREE_LINKS=.venv, .env sub/deep/,.venv\n' >> "$M/.asdlc/jira.conf"
echo m > "$M/CLAUDE.md"
run "$RS" start-branch plans/PROJ-20.plan.md "x"; assert_eq "$CODE" "0" "exit"
WT="$M/.worktrees/PROJ-20"
for l in .venv .env sub/deep; do
  [ -L "$WT/$l" ] && ok || nok "$l is not a link"
  assert_eq "$(readlink "$WT/$l")" "$M/$l" "$l target"
  assert_eq "$(excl_count "/$l")" "1" "$l excluded once"
done
assert_eq "$(git -C "$WT" status --porcelain)" "" "the links leave the worktree clean"
assert_contains "$ERR" "warn: CLAUDE.md is in the main checkout but not in the plan worktree" "untracked CLAUDE.md warned"
assert_not_contains "$ERR" "docs/access-rules.md" "no ACCESS_RULES_PATH in the main checkout: no warning"
t "case 14: on resume a missing link is re-made; something else at the path is left alone"
rm "$WT/.venv"; rm "$WT/.env"; echo own > "$WT/.env"
run "$RS" start-branch plans/PROJ-20.plan.md "x"; assert_eq "$CODE" "0" "exit"
[ -L "$WT/.venv" ] && ok || nok ".venv not re-linked"
assert_eq "$(cat "$WT/.env")" "own" "a file at a link path is kept"; assert_contains "$ERR" "warn: WORKTREE_LINKS: .env already exists"
t "case 14: a symbolic link among a link's parents in the worktree is never followed"
wt_box PROJ-21; mkdir -p "$M/deps/node_modules" "$P/outside"
printf 'WORKTREE_LINKS=deps/node_modules\n' >> "$M/.asdlc/jira.conf"
run "$RS" start-branch plans/PROJ-21.plan.md "x"; assert_eq "$CODE" "0" "exit"
WT="$M/.worktrees/PROJ-21"; [ -L "$WT/deps/node_modules" ] && ok || nok "deps/node_modules not linked (parent made)"
rm -rf "$WT/deps"; ln -s "$P/outside" "$WT/deps"    # a parent that leads outside the worktree
run "$RS" start-branch plans/PROJ-21.plan.md "x"
assert_eq "$CODE" "0" "exit"; assert_contains "$ERR" "is a symbolic link or a file" "warned"
[ ! -e "$P/outside/node_modules" ] && [ ! -L "$P/outside/node_modules" ] && ok || nok "a link was made outside the worktree"
t "case 14: context files: an untracked ACCESS_RULES_PATH warns; tracked ones do not"
wt_box PROJ-22; mkdir -p "$M/docs"; echo r > "$M/docs/access-rules.md"; echo c > "$M/CLAUDE.md"
git -C "$M" add CLAUDE.md; git -C "$M" commit -qm c; git -C "$M" push -q origin main
run "$RS" start-branch plans/PROJ-22.plan.md "x"; assert_eq "$CODE" "0" "exit"
assert_contains "$ERR" "warn: docs/access-rules.md is in the main checkout but not in the plan worktree"
assert_not_contains "$ERR" "CLAUDE.md" "tracked and pushed CLAUDE.md: no warning"

t "case 15: jira-setup check: the .worktrees exclude, a bad WORKTREE_LINKS fails, suggestions, untracked context"
wt_sandbox tracked; mkdir -p .venv node_modules; echo c > CLAUDE.md
run "$JS" check
assert_contains "$OUT" "ok    plan worktrees: each build works in .worktrees/<id>; run-state.sh start-branch adds /.worktrees/"
assert_contains "$OUT" "warn  plan worktrees get none of this checkout's untracked files: to give each build .venv, node_modules, set WORKTREE_LINKS=.venv,node_modules"
assert_contains "$OUT" "warn  not tracked by git: CLAUDE.md"
printf '/.worktrees/\n' >> .git/info/exclude; printf 'WORKTREE_LINKS=.venv\n' >> .asdlc/jira.conf
run "$JS" check
assert_contains "$OUT" "ok    plan worktrees: each build works in .worktrees/<id>, which git ignores"
assert_contains "$OUT" "ok    WORKTREE_LINKS: .venv linked into each plan worktree"
assert_contains "$OUT" "set WORKTREE_LINKS=.venv,node_modules" "the suggestion keeps the configured path"
printf 'WORKTREE_LINKS=../x\n' >> .asdlc/jira.conf
run "$JS" check
assert_contains "$OUT" "FAIL  WORKTREE_LINKS path '../x' is refused: it has a '..' segment"; assert_eq "$CODE" "1" "exit"

# ---- stage: git add in the plan's tree only (1.15.0) ---------------------------------------------------
staged_in() { git -C "$1" diff --cached --name-only; }

t "case 16: stage adds the named paths in the plan's worktree only; the main checkout's index is untouched"
wt_box PROJ-30; run "$RS" start-branch plans/PROJ-30.plan.md "stage"; WT="$M/.worktrees/PROJ-30"
mkdir -p "$WT/src"; echo a > "$WT/src/a.txt"
run "$RS" stage PROJ-30 -- src/a.txt; assert_eq "$CODE" "10" "no build claim: refused (1.16.0)"
assert_contains "$ERR" "does not hold the build claim on PROJ-30"; assert_contains "$ERR" "nothing staged"
assert_eq "$(staged_in "$WT")" "" "nothing staged without the claim"
"$PS" claim plans/PROJ-30.plan.md plan >/dev/null
run "$RS" stage PROJ-30 -- src/a.txt; assert_eq "$CODE" "10" "a planning claim is not a build claim"
"$PS" release plans/PROJ-30.plan.md >/dev/null; "$PS" claim plans/PROJ-30.plan.md build >/dev/null   # stage needs this session's build claim
msw_ok plans/PROJ-30.plan.md
mkdir -p "$WT/src"; echo a > "$WT/src/a.txt"; echo b > "$WT/b.txt"; echo wip >> "$WT/README"; echo other > "$WT/other.txt"
echo a > "$M/src-a-in-main.txt"; mkdir -p "$M/src"; echo a > "$M/src/a.txt"; echo main >> "$M/README"
run "$RS" stage PROJ-30 -- src/a.txt b.txt README
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" "staged 3 path(s) in $WT" "output"
assert_eq "$(staged_in "$WT" | tr '\n' ' ')" "README b.txt src/a.txt " "the three paths staged in the worktree"
assert_eq "$(staged_in "$M")" "" "nothing staged in the main checkout"
assert_contains "$(git -C "$WT" status --porcelain)" "?? other.txt" "an unnamed file is not staged"
git -C "$WT" commit -qm work; rm "$WT/b.txt"
run "$RS" stage plans/PROJ-30.plan.md -- b.txt; assert_eq "$CODE" "0" "a tracked file deleted in the worktree"
assert_eq "$(git -C "$WT" diff --cached --name-status)" "D	b.txt" "the deletion is staged"
echo '*' > "$WT/glob*"; echo g > "$WT/g1"
run "$RS" stage PROJ-30 -- 'glob*'; assert_eq "$CODE" "0" "a name with a glob character"
assert_not_contains "$(staged_in "$WT")" "g1" "the pathspec is literal: no glob"

t "case 16: stage refuses (2) a bad path, before anything is staged"
git -C "$WT" reset -q
for bad in "../x" "src/../b.txt" "-x" "--all" "plans/x" "prds/y.md" "plans" "$WT/src/a.txt" "/etc/passwd" "./src/a.txt" "src//a.txt" "src/" "." ".git/config" ".asdlc/test.env" ".worktrees/x" ""; do
  run "$RS" stage PROJ-30 -- src/a.txt "$bad"
  assert_eq "$CODE" "2" "refused [$bad]"; assert_contains "$ERR" "nothing staged" "says nothing was staged [$bad]"
  assert_eq "$(staged_in "$WT")" "" "nothing staged [$bad]"
done
run "$RS" stage PROJ-30 -- src; assert_eq "$CODE" "2" "a directory"; assert_contains "$ERR" "a directory"
run "$RS" stage PROJ-30 -- nope.txt; assert_eq "$CODE" "2" "a path that is not there"
run "$RS" stage PROJ-30 -- src-a-in-main.txt; assert_eq "$CODE" "2" "a file only in the main checkout"
assert_eq "$(staged_in "$M")" "" "the main checkout's index untouched"
run "$RS" stage PROJ-30 --; assert_eq "$CODE" "2" "no path"; assert_contains "$ERR" "no path to stage"
run "$RS" stage PROJ-30 src/a.txt; assert_eq "$CODE" "2" "no --"
run "$RS" stage PROJ-30; assert_eq "$CODE" "2" "usage"
run "$RS" stage '../x' -- src/a.txt; assert_eq "$CODE" "2" "a bad plan id"
assert_eq "$(staged_in "$WT")" "" "still nothing staged"

t "case 16: stage: a plan with no worktree is exit 1; legacy mode stages in the main checkout"
plan_in "$M" PROJ-31; "$PS" claim plans/PROJ-31.plan.md build >/dev/null
run "$RS" stage PROJ-31 -- README; assert_eq "$CODE" "1" "no branch, no worktree"; assert_contains "$ERR" "records no branch"
git -C "$M" checkout -q -- README; rm -rf "$M/src" "$M/src-a-in-main.txt"
# LEGACY(1.13/1.14): a plan started in the main checkout stages there; remove with the migration.
git -C "$M" checkout -q -b feature/PROJ-31-old; "$PS" set plans/PROJ-31.plan.md branch feature/PROJ-31-old >/dev/null
echo legacy >> "$M/README"
run "$RS" start-branch plans/PROJ-31.plan.md "old"; assert_eq "$(line "$OUT" 3)" "LEGACY" "legacy mode"
msw_ok plans/PROJ-31.plan.md
run "$RS" stage PROJ-31 -- README
assert_eq "$CODE|$OUT" "0|staged 1 path(s) in $M (legacy: the main checkout)" "staged in the main checkout"
assert_eq "$(staged_in "$M")" "README" "the main checkout's index"
assert_eq "$(staged_in "$WT")" "" "not in another plan's worktree"

# ---- 1.15.0 council F1: from inside a plan worktree, every script still acts on the main checkout --------------
# Claude Code keeps a session's directory after `cd <WT> && <cmd>` when <WT> is inside the project. So every
# call below runs from inside .worktrees/<id>, with the relative plan paths jira-run and implement-prd use.
RQ="$S/review-queue.sh"; TE="$SHARED/test-env.sh"
TOOLS="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$TOOLS")
printf '#!/bin/sh\nexit 1\n' > "$TOOLS/probe"; chmod +x "$TOOLS/probe"     # every port free: no lsof, no network
export ASDLC_PORT_PROBE="$TOOLS/probe"
export ASDLC_TEST_FIXTURE_CHECK=1   # 1.16.0: test-env.sh honours the probe seam only with the test opt-in

t "F1: from inside .worktrees/<id>, the whole build sequence acts on the main checkout's plans/"
wt_box PROJ-40; plan_in "$M" PROJ-41
run "$RS" lock; assert_eq "$CODE" "0" "lock (main checkout)"; RUN_ID="$OUT"
run "$PS" claim plans/PROJ-40.plan.md build; assert_eq "$CODE" "0" "claim (main checkout)"
run "$RS" start-branch plans/PROJ-40.plan.md "first"; WT40="$M/.worktrees/PROJ-40"
assert_eq "$CODE/$(line "$OUT" 2)" "0/WORKTREE $WT40" "start-branch (main checkout)"
run "$TE" write plans/PROJ-40.plan.md --tree "$WT40"; assert_eq "$CODE" "0" "test env written in the worktree"
msw_ok plans/PROJ-40.plan.md
ms_main="$("$RS" main-status)"
cd "$WT40"                                       # the session's directory is now the plan worktree
run "$PS" claimed plans/PROJ-40.plan.md; assert_eq "$CODE/$OUT" "0/mine" "claimed"
run "$PS" get plans/PROJ-40.plan.md branch; assert_eq "$CODE/$OUT" "0/feature/PROJ-40-first" "get"
run "$PS" set plans/PROJ-40.plan.md status executing; assert_eq "$CODE" "0" "set"
assert_eq "$("$PS" get "$M/plans/PROJ-40.plan.md" status)" "executing" "set wrote the main checkout's plan"
run "$PS" log plans/PROJ-40.plan.md 1 EXECUTOR DONE "from the worktree"; assert_eq "$CODE" "0" "log"
assert_contains "$(cat "$M/plans/PROJ-40.plan.md")" "- Task 1: EXECUTOR DONE — from the worktree" "log wrote the main checkout's plan"
run "$RS" tree-path plans/PROJ-40.plan.md; assert_eq "$CODE/$OUT" "0/$WT40" "tree-path"
mkdir -p "$WT40/src"; echo a > "$WT40/src/a.txt"; echo wip >> "$WT40/README"
run "$RS" tree-status plans/PROJ-40.plan.md; assert_eq "$CODE/$OUT" "0/ M README" "tree-status"
run "$RS" main-status; assert_eq "$CODE/$OUT" "0/$ms_main" "main-status: the main checkout's, unchanged by the worktree's edits"
run "$TE" show plans/PROJ-40.plan.md; assert_eq "$CODE" "0" "test-env.sh show"
assert_contains "$OUT" "ASDLC_RUN_KEY=PROJ-40" "show prints the worktree's file"
run "$RS" stage plans/PROJ-40.plan.md -- src/a.txt README
assert_eq "$CODE/$OUT" "0/staged 2 path(s) in $WT40" "stage"
run "$RQ"; assert_eq "$CODE" "0" "review-queue.sh"; assert_contains "$OUT" "BUILDING PROJ-40 mine" "the queue counts the build from the main checkout's claims"
run "$RS" next-slice plans/PROJ-40.plan.md; assert_eq "$CODE" "2" "next-slice reads the main checkout's plan"
assert_contains "$ERR" "not WAITING" "next-slice: refused as not WAITING (the plan was found)"
t "F1: from inside the worktree, the NEXT plan is claimed and gets its own worktree"
run "$PS" claim plans/PROJ-41.plan.md build; assert_eq "$CODE" "0" "claim the next plan"
[ -d "$M/plans/PROJ-41/.run.lock" ] && ok || nok "the claim is not in the main checkout's plans/"
run "$RS" start-branch plans/PROJ-41.plan.md "second"; WT41="$M/.worktrees/PROJ-41"
assert_eq "$CODE" "0" "start-branch for the next plan (not refused by W-1)"
assert_eq "$(line "$OUT" 1)/$(line "$OUT" 2)" "feature/PROJ-41-second/WORKTREE $WT41" "its own worktree, not nested in this one"
assert_eq "$("$PS" get "$M/plans/PROJ-41.plan.md" branch)" "feature/PROJ-41-second" "recorded in the main checkout's plan"
assert_eq "$(head_of "$WT41")" "feature/PROJ-41-second" "the next plan's worktree has its branch"
run "$TE" write plans/PROJ-41.plan.md --tree "$WT41"; assert_eq "$CODE" "0" "test-env.sh write for the next plan"
run "$TE" clear plans/PROJ-41.plan.md; assert_eq "$CODE/$OUT" "0/cleared $WT41/.asdlc/test.env (PROJ-41)" "test-env.sh clear"
run "$PS" release plans/PROJ-41.plan.md; assert_eq "$CODE" "0" "release"
assert_eq "$("$PS" claimed "$M/plans/PROJ-41.plan.md")" "not claimed" "released in the main checkout"
t "F1: from inside the worktree, unlock keeps the executing claim and reset-executing releases it"
run "$RS" unlock "$RUN_ID"; assert_eq "$CODE" "0" "unlock"
assert_contains "$OUT" "kept the claim on PROJ-40: still executing" "unlock read the main checkout's claims"
assert_contains "$OUT" "unlocked (run $RUN_ID)" "and removed the main checkout's registration"
run "$RS" reset-executing; assert_eq "$CODE" "0" "reset-executing"
assert_contains "$OUT" "reset PROJ-40: executing -> approved" "reset the main checkout's plan"
assert_contains "$OUT" "cleared $WT40/.asdlc/test.env (PROJ-40)" "cleared its test env file"
assert_contains "$OUT" "PROJ-40: released this session's claim" "released this session's own claim"
assert_eq "$("$PS" claimed "$M/plans/PROJ-40.plan.md")" "not claimed" "no claim left"
run "$RS" lock; assert_eq "$CODE" "0" "lock from the worktree"; [ -d "$M/plans/.runs" ] && ok || nok "lock registered outside the main checkout"
run "$RS" unlock; assert_eq "$CODE/$OUT" "0/unlocked (run $RUN_ID)" "unlock from the worktree"
t "F1: a relative --tree is the caller's; a subdirectory of the worktree works too; nothing is written in the worktree"
run "$PS" claim PROJ-40 build; assert_eq "$CODE" "0" "claim, bare id"
run "$TE" write PROJ-40 --tree .; assert_eq "$CODE/$(line "$OUT" 1)" "0/path: $WT40/.asdlc/test.env" "--tree . is the worktree the call came from"
run "$TE" clear PROJ-40; assert_contains "$OUT" "cleared $WT40/.asdlc/test.env" "cleared"
cd "$WT40/src"
run "$PS" get ./plans/PROJ-40.plan.md status; assert_eq "$CODE/$OUT" "0/approved" "from a subdirectory"
run "$PS" release plans/PROJ-40.plan.md; assert_eq "$CODE" "0" "release from a subdirectory"
echo 'REVIEW_QUEUE_MAX=7' >> "$M/.asdlc/jira.conf"      # the main checkout's config, not on the worktree's branch
run "$S/jira-conf.sh" REVIEW_QUEUE_MAX; assert_eq "$CODE/$OUT" "0/7" "jira-conf.sh reads the main checkout's config"
git -C "$M" checkout -q -- .asdlc/jira.conf
[ ! -e "$WT40/plans" ] && [ ! -e "$WT40/src/plans" ] && ok || nok "a plans/ was written inside the worktree"
assert_eq "$(head_of "$M")" "main" "the main checkout stays on main"
cd "$M"

t "F1: a linked worktree that is not a plan worktree is still refused (W-1), and is not moved to the main checkout"
git -C "$M" worktree add -q "$P/other" -b other-x 2>/dev/null
git -C "$M" worktree add -q "$P/.worktrees/PROJ-40" -b outside-x 2>/dev/null     # .worktrees/, but not the main checkout's
mkdir -p "$M/.worktrees/a"; git -C "$M" worktree add -q "$M/.worktrees/a/b" -b nested-x 2>/dev/null   # two levels deep
for d in "$P/other" "$P/.worktrees/PROJ-40" "$M/.worktrees/a/b"; do
  cd "$d"
  run "$RS" lock; assert_eq "$CODE" "2" "lock refused in $d"; assert_contains "$ERR" "git worktree" "W-1 message in $d"
  run "$RS" start-branch plans/PROJ-41.plan.md "x"; assert_eq "$CODE" "2" "start-branch refused in $d"
  run "$PS" get plans/PROJ-41.plan.md branch; assert_eq "$CODE" "2" "relative plan paths stay relative in $d (no such plan there)"
done
cd "$M"

# ---- 1.15.0 council F2: run-state.sh main-status, the drift check --------------------------------------------
porc() { printf '%s\n' "$1" | grep -vE '^(diff|untracked) sha256:'; }      # the git status lines of a main-status output

t "F2: main-status: the status, then a diff line and an untracked line, the same from the main checkout and a plan worktree"
wt_box PROJ-50; mkdir -p "$M/prds"; echo p > "$M/prds/PROJ-50.md"; git -C "$M" add prds/PROJ-50.md; git -C "$M" commit -qm prd
git -C "$M" push -q origin main
run "$RS" start-branch plans/PROJ-50.plan.md "drift"; WT50="$M/.worktrees/PROJ-50"; assert_eq "$CODE" "0" "start-branch"
cd "$WT50"
run "$RS" main-status; assert_eq "$CODE" "0" "exit"; B0="$OUT"
assert_eq "$(printf '%s\n' "$B0" | sed -n 1p | grep -cE '^diff sha256:[0-9a-f]{64}$')" "1" "a clean main checkout: line 1 is the diff hash"
assert_eq "$(printf '%s\n' "$B0" | sed -n 2p | grep -cE '^untracked sha256:[0-9a-f]{64}$')" "1" "line 2 is the untracked hash"
assert_eq "$(nlines "$B0")" "2" "and nothing else"
assert_eq "$(cd "$M" && "$RS" main-status)" "$B0" "the same from the main checkout"
t "F2: a new untracked file in the main checkout is caught, and named"
echo n > "$M/new_service.py"; mkdir -p "$M/tests"; echo t > "$M/tests/test_new.py"
run "$RS" main-status; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "?? new_service.py" "a new file is listed"
assert_contains "$OUT" "?? tests/test_new.py" "a new file in a new directory is listed by name (untracked files: all)"
[ "$OUT" != "$B0" ] && ok || nok "a new file did not change main-status"
rm -rf "$M/new_service.py" "$M/tests"
assert_eq "$("$RS" main-status)" "$B0" "back to the start once it is gone"
t "F2: a second edit to a file that was already dirty is caught (tracked and untracked)"
echo a >> "$M/README"; run "$RS" main-status; B1="$OUT"; assert_contains "$B1" " M README" "the first edit"
echo b >> "$M/README"; run "$RS" main-status; B2="$OUT"
assert_eq "$(porc "$B2")" "$(porc "$B1")" "git status alone looks the same"
[ "$B2" != "$B1" ] && ok || nok "a second edit to a dirty tracked file did not change main-status"
echo u > "$M/notes.txt"; run "$RS" main-status; B3="$OUT"
echo v >> "$M/notes.txt"; run "$RS" main-status; B4="$OUT"
assert_eq "$(porc "$B4")" "$(porc "$B3")" "the same ?? line"
[ "$B4" != "$B3" ] && ok || nok "a second edit to an untracked file did not change main-status"
git -C "$M" checkout -q -- README; rm -f "$M/notes.txt"
t "F2: edits in plans/, prds/ and .worktrees/ are ignored"
echo x > "$M/plans/extra.md"; echo y >> "$M/plans/PROJ-50.plan.md"; echo z >> "$M/prds/PROJ-50.md"
echo w > "$WT50/new.txt"; echo w >> "$WT50/README"; mkdir -p "$M/.worktrees/junk"; echo j > "$M/.worktrees/junk/f"
run "$RS" main-status; assert_eq "$CODE/$OUT" "0/$B0" "unchanged"
git -C "$M" checkout -q -- prds/PROJ-50.md; rm -rf "$M/plans/extra.md" "$M/.worktrees/junk" "$WT50/new.txt"; git -C "$WT50" checkout -q -- README
t "F2: main-status: usage (2), and outside git it fails, never prints a fingerprint"
run "$RS" main-status extra; assert_eq "$CODE" "2" "usage"
cd "$OUTSIDE"; run "$RS" main-status; [ "$CODE" -ne 0 ] && ok || nok "main-status outside git exited 0"
assert_not_contains "$OUT" "sha256:" "no fingerprint outside git"
cd "$M"

# ---- 1.15.0 council F3 and F4: tree_of_plan checks the recorded branch; stage refuses .env* and case variants -----
t "F3: tree-path, tree-status and stage refuse (2) a recorded branch that fails start-branch's rules; nothing staged"
plan_in "$M" PROJ-51; echo s > "$M/staged-in-main.txt"; "$PS" claim plans/PROJ-51.plan.md build >/dev/null
for b in main feature/PROJ-99-x other; do
  "$PS" set "$M/plans/PROJ-51.plan.md" branch "$b" >/dev/null
  run "$RS" stage PROJ-51 -- staged-in-main.txt; assert_eq "$CODE" "2" "stage, branch $b"
  assert_eq "$(staged_in "$M")" "" "nothing staged in the main checkout (branch $b)"
  run "$RS" tree-path PROJ-51; assert_eq "$CODE/$OUT" "2/" "tree-path, branch $b"
  run "$RS" tree-status PROJ-51; assert_eq "$CODE/$OUT" "2/" "tree-status, branch $b"
done
assert_contains "$ERR" "recorded branch 'other' is not a feature/PROJ-51-* branch" "says why"
"$PS" set "$M/plans/PROJ-51.plan.md" branch main >/dev/null
run "$RS" stage PROJ-51 -- staged-in-main.txt; assert_contains "$ERR" "recorded branch 'main' is not a feature/PROJ-51-* branch" "branch: main is refused by the rules, not taken as legacy"
rm -f "$M/staged-in-main.txt"
t "F4: stage refuses a .env* file at any depth and in any case, and PLANS/x; nothing is staged"
mkdir -p "$WT50/config" "$WT50/PLANS" "$WT50/sub"; echo ok > "$WT50/ok.txt"; "$PS" claim plans/PROJ-50.plan.md build >/dev/null
for f in .env .env.test config/.ENV.local sub/.Env PLANS/x; do echo secret > "$WT50/$f"; done
for bad in .env .env.test config/.ENV.local sub/.Env PLANS/x Prds/y .GIT/config .Worktrees/x; do
  run "$RS" stage PROJ-50 -- ok.txt "$bad"
  assert_eq "$CODE" "2" "refused [$bad]"; assert_contains "$ERR" "nothing staged" "says nothing was staged [$bad]"
  assert_eq "$(staged_in "$WT50")" "" "nothing staged [$bad]"
done
run "$RS" stage PROJ-50 -- config/.ENV.local; assert_contains "$ERR" "a .env file (never staged" "the .env reason"
run "$RS" stage PROJ-50 -- PLANS/x; assert_contains "$ERR" "a path under PLANS/ (never staged)" "the case-insensitive deny list"
run "$RS" stage PROJ-50 -- ok.txt config/envoy.txt 2>/dev/null; assert_eq "$CODE" "2" "(config/envoy.txt does not exist)"
echo e > "$WT50/config/envoy.txt"; echo e > "$WT50/my.env"; msw_ok plans/PROJ-50.plan.md
run "$RS" stage PROJ-50 -- ok.txt config/envoy.txt my.env; assert_eq "$CODE/$OUT" "0/staged 3 path(s) in $WT50" "names that only contain env are staged"
git -C "$WT50" reset -q

# ---- 1.15.0 council F7: the migration dirty check ignores plans/, prds/ and .worktrees/ -----------------------
# LEGACY(1.13/1.14): the migration; remove these tests with it.
t "F7: migration: a modified tracked prds/ file in the main checkout does not force legacy mode"
wt_box PROJ-60; mkdir -p "$M/prds"; echo p > "$M/prds/PROJ-60.md"; git add prds/PROJ-60.md; git commit -qm prd
git checkout -q -b feature/PROJ-60-old; echo old > old.txt; git add old.txt; git commit -qm old; old_sha="$(sha_of "$M")"
"$PS" set plans/PROJ-60.plan.md branch feature/PROJ-60-old >/dev/null
echo edit >> "$M/prds/PROJ-60.md"
run "$RS" start-branch plans/PROJ-60.plan.md "old"
assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "feature/PROJ-60-old
WORKTREE $M/.worktrees/PROJ-60" "moved into its worktree, no LEGACY"
assert_eq "$(head_of "$M")" "main" "the main checkout is on the target branch"
assert_eq "$(head_of "$M/.worktrees/PROJ-60")/$(sha_of "$M/.worktrees/PROJ-60")" "feature/PROJ-60-old/$old_sha" "the worktree has the branch"
assert_eq "$(git -C "$M" diff --name-only)" "prds/PROJ-60.md" "the prds/ edit is kept"
t "F7: a modified tracked file elsewhere still means legacy mode"
wt_box PROJ-61; git checkout -q -b feature/PROJ-61-old; echo old > old.txt; git add old.txt; git commit -qm old
"$PS" set plans/PROJ-61.plan.md branch feature/PROJ-61-old >/dev/null
echo wip >> "$M/README"
run "$RS" start-branch plans/PROJ-61.plan.md "old"; assert_eq "$CODE/$(line "$OUT" 3)" "0/LEGACY" "legacy"

# LEGACY(1.13/1.14): the move-out's checkout of the target branch in the main checkout.
t "1.16.0: the migration's move-out refuses (2) when the target branch would overwrite an ignored file; nothing changes"
wt_box PROJ-62
git checkout -q -b feature/PROJ-62-old; echo old > old.txt; git add old.txt; git commit -qm old; old_sha="$(sha_of "$M")"
git checkout -q main; mkdir -p gen; echo tracked > gen/out.txt; git add gen/out.txt; git commit -qm gen   # main gains gen/out.txt
git checkout -q feature/PROJ-62-old
"$PS" set plans/PROJ-62.plan.md branch feature/PROJ-62-old >/dev/null
echo 'gen/' >> .git/info/exclude; mkdir -p gen; echo precious > gen/out.txt   # ignored here: git would replace it silently
run "$RS" start-branch plans/PROJ-62.plan.md "old"
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "gen/out.txt" "names the file"; assert_contains "$ERR" "Nothing was changed"
assert_eq "$(head_of "$M")/$(sha_of "$M")" "feature/PROJ-62-old/$old_sha" "the main checkout is still on its branch"
assert_eq "$(cat "$M/gen/out.txt")" "precious" "the ignored file is untouched"
[ ! -e "$M/.worktrees/PROJ-62" ] && ok || nok "a worktree was added"
rm -rf "$M/gen"; echo gen > "$M/gen"                         # a file where the target branch needs a directory
run "$RS" start-branch plans/PROJ-62.plan.md "old"; assert_eq "$CODE" "2" "a file in the way of a parent directory"
assert_eq "$(cat "$M/gen")" "gen" "kept"
rm -f "$M/gen"
run "$RS" start-branch plans/PROJ-62.plan.md "old"; assert_eq "$CODE/$(line "$OUT" 2)" "0/WORKTREE $M/.worktrees/PROJ-62" "nothing in the way: moved out"
assert_eq "$(cat "$M/gen/out.txt")" "tracked" "the target branch's file"

t "1.16.0: WORKTREE_LINKS: a path that resolves outside the repository (or into its own state) is refused (2)"
wt_box PROJ-63; mkdir -p "$P/outside/node_modules" "$M/venvs/py3" "$M/real-deps"
ln -s "$P/outside" "$M/.venv"                              # a link out of the repository
ln -s "$P/outside" "$M/deps"                               # a parent that leads out of it
ln -s "$M/plans" "$M/plan-link"                            # a link into the main checkout's own plans/
ln -s venvs/py3 "$M/.venv-in"                              # a link that stays inside: allowed
ln -s "$P/nowhere" "$M/dangling"                           # a dangling link out of the repository
for pair in ".venv|outside the repository" "deps/node_modules|outside the repository" "plan-link|inside plans" "dangling|outside the repository"; do
  bad="${pair%%|*}"; why="${pair#*|}"
  { grep -v '^WORKTREE_LINKS=' "$M/.asdlc/jira.conf"; printf 'WORKTREE_LINKS=%s\n' "$bad"; } > "$P/c" && cp "$P/c" "$M/.asdlc/jira.conf"
  run "$RS" start-branch plans/PROJ-63.plan.md "x"
  assert_eq "$CODE" "2" "'$bad' exit"; assert_contains "$ERR" "WORKTREE_LINKS path '$bad' is refused: " "'$bad' named"
  assert_contains "$ERR" "$why" "'$bad' reason"
done
assert_eq "$("$PS" get plans/PROJ-63.plan.md branch)" "" "nothing recorded"
[ ! -e "$P/outside/node_modules/.x" ] && ok || nok "something was written outside"
run "$JS" check; assert_contains "$OUT" "FAIL  WORKTREE_LINKS path 'dangling' is refused:" "jira-setup check fails it too"
{ grep -v '^WORKTREE_LINKS=' "$M/.asdlc/jira.conf"; printf 'WORKTREE_LINKS=.venv-in\n'; } > "$P/c" && cp "$P/c" "$M/.asdlc/jira.conf"
run "$RS" start-branch plans/PROJ-63.plan.md "x"; assert_eq "$CODE" "0" "a link that stays inside the repository is allowed"
assert_eq "$(readlink "$M/.worktrees/PROJ-63/.venv-in")" "$M/.venv-in" "linked"

# ---- stage: the must-still-work gate (1.22.0) -----------------------------------------------------------------
t "gate: stage refuses (23) with no table, a table with hints left, a bad reference, a failing row or a bad row; nothing staged, the line on stderr"
wt_box PROJ-32; run "$RS" start-branch plans/PROJ-32.plan.md "gate"; WT32="$M/.worktrees/PROJ-32"
"$PS" claim plans/PROJ-32.plan.md build >/dev/null; "$TE" write plans/PROJ-32.plan.md --tree "$WT32" >/dev/null   # the claim records the tree
echo a > "$WT32/a.txt"; T32="$M/plans/PROJ-32/must-still-work.md"
run "$RS" stage PROJ-32 -- a.txt; assert_eq "$CODE" "23" "no table"; assert_eq "$OUT" "" "nothing on stdout"
assert_contains "$ERR" "MSW FAIL 1 of 1: no table" "says the check's line"; assert_contains "$ERR" "nothing staged"
assert_eq "$(staged_in "$WT32")" "" "nothing staged: no table"
"$SHARED/must-still-work.sh" init plans/PROJ-32.plan.md >/dev/null
run "$RS" stage PROJ-32 -- a.txt; assert_eq "$CODE" "23" "a table with its hints left in"; assert_contains "$ERR" "MSW FAIL 1 of 1: no test MSW-1"
assert_eq "$(staged_in "$WT32")" "" "nothing staged: hints left"
sed -e 's/<test MSW-1>/a.txt::keeps_x/' -e 's/<result MSW-1>/fail/' "$T32" > "$T32.n" && mv "$T32.n" "$T32"
run "$RS" stage PROJ-32 -- a.txt; assert_eq "$CODE" "23" "a reference that is no test"; assert_contains "$ERR" "MSW FAIL 1 of 1: no test MSW-1"
mkdir -p "$WT32/tests"; printf 'def test_keeps_x():\n    pass\n' > "$WT32/tests/t.py"
sed -e 's|a.txt::keeps_x|tests/t.py::test_keeps_x|' "$T32" > "$T32.n" && mv "$T32.n" "$T32"
run "$RS" stage PROJ-32 -- a.txt; assert_eq "$CODE" "23" "a failing row"; assert_contains "$ERR" "MSW FAIL 1 of 1: failing MSW-1"
assert_eq "$(staged_in "$WT32")" "" "nothing staged: failing"
sed -e 's/ | fail |$/ | passed |/' "$T32" > "$T32.n" && mv "$T32.n" "$T32"
run "$RS" stage PROJ-32 -- a.txt; assert_eq "$CODE" "23" "a bad row"; assert_contains "$ERR" "bad row MSW-1"
assert_eq "$(staged_in "$WT32")" "" "nothing staged: bad row"
sed -e 's/ | passed |$/ | pass |/' "$T32" > "$T32.n" && mv "$T32.n" "$T32"
run "$RS" stage PROJ-32 -- a.txt tests/t.py; assert_eq "$CODE/$OUT" "0/staged 2 path(s) in $WT32" "a passing table: staged, the tester's file included"
assert_eq "$(staged_in "$WT32" | tr '\n' ' ')" "a.txt tests/t.py " "both in the index"
git -C "$WT32" reset -q
t "gate: a plan with no Must still work items cannot be judged: refused (23); the claim (10) and the path rules (2) come first"
wt_box PROJ-33; printf '# PROJ-33: plan\n\n## Changes\n### Task 1\nDo it.\n' > "$M/plans/PROJ-33.plan.md"
"$PS" stamp plans/PROJ-33.plan.md >/dev/null; approve_plan plans/PROJ-33.plan.md
run "$RS" start-branch plans/PROJ-33.plan.md "gate"; WT33="$M/.worktrees/PROJ-33"; echo a > "$WT33/a.txt"
run "$RS" stage PROJ-33 -- a.txt; assert_eq "$CODE" "10" "no claim: 10, not 23"
"$PS" claim plans/PROJ-33.plan.md build >/dev/null
run "$RS" stage PROJ-33 -- ../x; assert_eq "$CODE" "2" "a bad path: 2, not 23"
run "$RS" stage PROJ-33 -- nope.txt; assert_eq "$CODE" "2" "a path that is not there: 2, not 23"
run "$RS" stage PROJ-33 -- a.txt; assert_eq "$CODE" "23" "refused"
assert_contains "$ERR" "could not run"; assert_eq "$(staged_in "$WT33")" "" "nothing staged: cannot judge"

finish
