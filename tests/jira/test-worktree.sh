#!/usr/bin/env bash
# W-1: asdlc_linked_worktree, the refusal in run-state.sh lock/start-branch and jira-setup.sh,
# the missing-config hint, and find-branch/find-pr from a worktree.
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
  printf '# %s: plan\n\n## Changes\n### Task 1\nDo it.\n' "$2" > "$1/plans/$2.plan.md"
  "$PS" stamp "$1/plans/$2.plan.md" >/dev/null
  sed "1,/^-->/s/^status: .*/status: approved/" "$1/plans/$2.plan.md" > "$1/t" && mv "$1/t" "$1/plans/$2.plan.md"
  if [ -n "${3:-}" ]; then "$PS" set "$1/plans/$2.plan.md" branch "$3" >/dev/null; fi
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

# ---- the reverse case -------------------------------------------------------------------------------

t "case 9: start-branch from the main checkout names the worktree that holds the target branch"
wt_sandbox tracked; git checkout -q -b other; git worktree add -q "$P/wt2" main 2>/dev/null
plan_in "$M" PROJ-9
run "$RS" start-branch plans/PROJ-9.plan.md "do it"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "$P/wt2" "names the worktree"
assert_contains "$ERR" "could not check out main"
assert_eq "$("$PS" get plans/PROJ-9.plan.md branch)" "" "branch stays empty"

finish
