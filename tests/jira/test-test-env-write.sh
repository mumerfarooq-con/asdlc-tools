#!/usr/bin/env bash
# scripts/test-env.sh (write, clear, show) and the TEST_ENV grammar (jira/scripts/lib.sh, reported by
# jira-setup.sh check): who may write and clear a build's file, the file itself and its exclude
# entry, and the refusals (links, a bad config, a tracked file, a tree outside the repository). The
# claims come from plan-state.sh. The sessions, the probe stub and the cleanup are in
# test-env-common.sh; the port cases are in test-test-env-port.sh, the recorded tree and the
# warning in test-test-env-tree.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/test-env-common.sh"

# ---- the grammar ---------------------------------------------------------------------------------
t "TEST_ENV: allowed names, placeholders and literal text"
for v in "" "DB_NAME=app_test{suffix}" "A=x B=y" "X1_=lit{key}-{port}{suffix}" "A=x   B=y" \
         "URL=http://localhost:{port}/api" "E=" "LIT=a;b|c&d>e<f(g)~h*i#j!k%s%%=,@+"; do
  run chk "$v"; assert_eq "$CODE/$ERR" "0/" "accepted: [$v]"
done

t "TEST_ENV: denied and malformed names are refused, naming the key and the pair"
for n in PATH LD_PRELOAD LD_LIBRARY_PATH DYLD_INSERT_LIBRARIES BASH_ENV ENV NODE_OPTIONS PYTHONPATH \
         PYTHONSTARTUP GIT_DIR GIT_SSH_COMMAND HOME SHELL IFS ASDLC_RUN_KEY ASDLC_TEST_PORT ASDLC_X \
         path 1A A-B _A ""; do
  run chk "OK=1 $n=x"
  assert_eq "$CODE" "1" "refused: $n"
  assert_contains "$ERR" "TEST_ENV pair '$n=x' is refused" "names the key and the pair ($n)"
done
for n in PATHS ENVIRONMENT GITX HOMEDIR SHELLS LD DYLD PYTHO NODE_OPTIONS2 ASDLC; do
  run chk "$n=x"; assert_eq "$CODE" "0" "a name that only looks like a denied one is allowed: $n"
done

t "TEST_ENV: templates refuse \$, backticks, quotes, a backslash, control characters, other braces"
for v in 'A=$HOME' 'A=x$' 'A=`id`' 'A=$(id)' "A='x'" 'A="x"' 'A=x\y' 'A={nope}' 'A={key' 'A=key}' \
         'A={KEY}' 'A=x A=y' 'A' 'A=ok B'; do
  run chk "$v"; assert_eq "$CODE" "1" "refused: [$v]"
  assert_contains "$ERR" "TEST_ENV" "the error names TEST_ENV ($v)"
done
run chk 'A=$HOME'; assert_contains "$ERR" "TEST_ENV pair 'A=\$HOME' is refused" "names the pair"
for c in $'\t' $'\n' $'\r' $'\001'; do
  run chk "A=x${c}B=y"; assert_eq "$CODE" "1" "a control character is refused"
  assert_contains "$ERR" "control character"
done

t "jira-setup.sh check reports a bad TEST_ENV and lists a good one"
sandbox 'TEST_ENV=DB=ok PATH=/tmp/evil'; use_fixtures basic
run "$SETUP" check
assert_eq "$CODE" "1" "exit"
assert_contains "$OUT" "FAIL  TEST_ENV pair 'PATH=/tmp/evil' is refused" "the FAIL line"
sandbox 'JIRA_PROJECT_NAME=Widgets' 'STATUS_DEFAULT=To Do,Idea' 'TEST_ENV=DB_NAME=t{suffix} DEV_PORT={port}'
use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=s3cr3t-value run "$SETUP" check
assert_eq "$CODE" "0" "a good value passes"; assert_contains "$OUT" "All checks passed."
assert_contains "$OUT" "ok    TEST_ENV: DB_NAME DEV_PORT are written to each build's .asdlc/test.env"
sandbox; use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=s3cr3t-value run "$SETUP" check
assert_not_contains "$OUT" "TEST_ENV" "no line when unset"
unset ASDLC_FIXTURES ASDLC_FIXTURE_LOG

# ---- write / show / clear ------------------------------------------------------------------------
sandbox 'TEST_ENV=DB_NAME=app_test{suffix} URL=http://localhost:{port}/x RUN={key} LIT=a;b|c&d>e<f(g)~h*i#j!k%s%% OUT=a>pwned'
mkdir plans

t "write without the build claim: exit 10, nothing written"
mk Ab-12.x
run as_a te_ write Ab-12.x
assert_eq "$CODE" "10" "not claimed"; assert_contains "$ERR" "not claimed" "says why"
[ ! -e "$ENVF" ] && ok || nok "a file was written without a claim"
[ ! -e .git/info/exclude ] || assert_eq "$(excl_count .git/info/exclude)" "0" "exclude untouched"
as_b ps_ claim Ab-12.x build >/dev/null
run as_a te_ write Ab-12.x
assert_eq "$CODE" "10" "claimed by another session"; assert_contains "$ERR" "bbbb2222@" "names the holder"
[ ! -e "$ENVF" ] && ok || nok "a file was written under another session's claim"
as_b ps_ release Ab-12.x >/dev/null
as_a ps_ claim Ab-12.x plan >/dev/null
run as_a te_ write Ab-12.x
assert_eq "$CODE" "10" "a planning claim is not a build claim"; assert_contains "$ERR" "for planning, not building"
[ ! -e "$ENVF" ] && ok || nok "a file was written under a planning claim"

t "write: the file, its output, the exclude entry; values are data"
as_a ps_ claim Ab-12.x build >/dev/null
P1="$(hport Ab-12.x)"
run as_a te_ write Ab-12.x
assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "path: $SB/.asdlc/test.env
key: Ab-12.x
port: $P1" "output: path, key, port"
assert_eq "$(cat "$ENVF")" "ASDLC_RUN_KEY=Ab-12.x
ASDLC_TEST_DB_SUFFIX=_ab_12_x
ASDLC_TEST_PORT=$P1
DB_NAME=app_test_ab_12_x
URL=http://localhost:$P1/x
RUN=Ab-12.x
LIT=a;b|c&d>e<f(g)~h*i#j!k%s%%
OUT=a>pwned" "the file, values byte for byte"
[ ! -e pwned ] && [ ! -e "$TOOLS/pwned" ] && ok || nok "a template was evaluated"
assert_eq "$(ls -A .asdlc | tr '\n' ' ')" "jira.conf test.env " "no temp file left"
assert_eq "$(excl_count .git/info/exclude)" "1" "exclude entry added"
assert_eq "$(excl_count_tmp .git/info/exclude)" "1" "the temp file's exclude entry added (1.14.1)"
assert_eq "$(git status --porcelain --untracked-files=all -- .asdlc/test.env)" "" "git does not see the file"
assert_eq "$(mode_of "$ENVF")" "-rw-r--r--" "the file is readable by other users, 0644 (1.14.1)"
: > .asdlc/.test.env.tmp.abc
assert_eq "$(git status --porcelain --untracked-files=all -- .asdlc)" "?? .asdlc/jira.conf" "a temp file left by a hard kill is not seen by git either (1.14.1)"
rm -f .asdlc/.test.env.tmp.abc
assert_eq "$(git check-ignore .asdlc/jira.conf || true)" "" "jira.conf is not ignored"

t "the port is stable and the exclude entry is added once"
run as_a te_ write Ab-12.x
assert_eq "$CODE/$(sed -n 's/^port: //p' <<<"$OUT")" "0/$P1" "same port on a rewrite"
assert_eq "$(excl_count .git/info/exclude)/$(excl_count_tmp .git/info/exclude)" "1/1" "still one of each exclude entry after two writes"
printf '# own lines\nfoo' > .git/info/exclude
run as_a te_ write Ab-12.x
assert_eq "$(cat .git/info/exclude)" "# own lines
foo
.asdlc/test.env
.asdlc/.test.env.tmp.*" "appended on their own lines after a file with no final newline"
run as_a te_ write Ab-12.x; assert_eq "$(excl_count .git/info/exclude)/$(excl_count_tmp .git/info/exclude)" "1/1" "once each"
printf '# own lines\n.asdlc/test.env\n' > .git/info/exclude
run as_a te_ write Ab-12.x
assert_eq "$(cat .git/info/exclude)" "# own lines
.asdlc/test.env
.asdlc/.test.env.tmp.*" "a 1.14.0 exclude file (the first line only) gains the second line, once"
run as_a te_ write Ab-12.x; assert_eq "$(excl_count .git/info/exclude)/$(excl_count_tmp .git/info/exclude)" "1/1" "still once each"
assert_eq "$(mode_of "$ENVF")" "-rw-r--r--" "a rewrite keeps the file 0644"

t "port: in this session's claim record"
assert_eq "$(rec Ab-12.x port)" "$P1" "the record carries the port"
assert_eq "$(grep -c '^port: ' plans/Ab-12.x/.run.lock/owner)" "1" "one port line, after three writes"
assert_eq "$(rec Ab-12.x purpose)/$(rec Ab-12.x session)" "build/$SID_A" "the rest of the record stays"
assert_eq "$(as_a ps_ claimed Ab-12.x)" "mine" "the claim is still mine"

t "show prints the file; clear removes this session's file; both report a missing file"
run te_ show; assert_eq "$CODE" "0" "show exit"; assert_eq "$OUT" "$(cat "$ENVF")" "show prints the file"
run as_a te_ clear; assert_eq "$CODE" "0" "clear exit"; assert_eq "$OUT" "cleared $SB/.asdlc/test.env (Ab-12.x)"
[ ! -e "$ENVF" ] && ok || nok "clear left the file"
run te_ show; assert_eq "$CODE" "1" "show with no file"; assert_contains "$OUT" "no test env file at $SB/.asdlc/test.env"
run as_a te_ clear; assert_eq "$CODE/$OUT" "0/nothing to clear: no $SB/.asdlc/test.env" "clear with no file"

t "clear refuses another session's file; write will not replace it"
mk E2; as_b ps_ claim E2 build >/dev/null
run as_b te_ write E2; assert_eq "$CODE" "0" "B writes its own"
cp "$ENVF" "$TOOLS/e2.before"
run as_a te_ clear
assert_eq "$CODE" "10" "A may not clear B's file"; assert_contains "$ERR" "bbbb2222@" "names the holder"
cmp -s "$ENVF" "$TOOLS/e2.before" && ok || nok "A's clear changed B's file"
run as_a te_ write Ab-12.x
assert_eq "$CODE" "10" "A's write may not replace B's file"; assert_contains "$ERR" "belongs to the build of bbbb2222@"
cmp -s "$ENVF" "$TOOLS/e2.before" && ok || nok "A's write changed B's file"
assert_eq "$(rec E2 key)" "E2" "B's claim records its key (1.15.0)"
printf 'ASDLC_RUN_KEY=E2-s2\n' > "$ENVF"
run as_a te_ clear; assert_eq "$CODE" "0" "B's claim records key E2, so a file of run E2-s2 is not B's (1.15.0: the recorded key decides)"
printf 'ASDLC_RUN_KEY=E2-s2\n' > "$ENVF"
rec_save E2; rec_del E2 key; rec_del E2 tree
run as_a te_ clear; assert_eq "$CODE" "10" "a 1.14 record (no key): a later slice of B's plan is B's too"
printf 'ASDLC_RUN_KEY=E2\n' > "$ENVF"
run as_a te_ clear; assert_eq "$CODE" "10" "a 1.14 record (no key): the plan's own id is B's"
rec_restore E2
cp "$TOOLS/e2.before" "$ENVF"
rec_save E2; rec_other_host E2
run as_a te_ clear; assert_eq "$CODE" "10" "a claim on another host still owns its file"
rec_restore E2
run as_b te_ clear; assert_eq "$CODE" "0" "B clears its own"
[ ! -e "$ENVF" ] && ok || nok "B's clear left its file"

t "clear removes a file no live claim names: a dead build, an unclaimed key"
run as_b te_ write E2; assert_eq "$CODE" "0"
rec_set E2 pid "$DEAD"
run as_a te_ clear; assert_eq "$CODE" "0" "a dead claim's file is cleared"; assert_contains "$OUT" "cleared"
printf 'ASDLC_RUN_KEY=NOPE-1\nASDLC_TEST_PORT=8100\n' > "$ENVF"
run as_a te_ clear; assert_eq "$CODE" "0" "an unclaimed key is cleared"
printf 'DB=x\n' > "$ENVF"
run as_a te_ clear; assert_eq "$CODE" "2" "a file with no run key is left"; assert_contains "$ERR" "did not write it"
[ -f "$ENVF" ] && ok || nok "a file test-env.sh did not write was removed"
printf 'ASDLC_RUN_KEY=A\nASDLC_RUN_KEY=B\n' > "$ENVF"
run as_a te_ clear; assert_eq "$CODE" "2" "two run keys: left"
rm -f "$ENVF"

t "write refuses a file it did not write: exit 2, the file byte-identical, nothing recorded (1.14.1)"
mk F1; as_a ps_ claim F1 build >/dev/null
cp .git/info/exclude "$TOOLS/excl.f1"
for content in 'MY_OWN=1' $'ASDLC_RUN_KEY=F1\nASDLC_RUN_KEY=F1' $'ASDLC_RUN_KEY=NOPE-1\nASDLC_RUN_KEY=NOPE-2' \
               'ASDLC_RUN_KEY=bad key' $'# no key\nASDLC_TEST_PORT=8100'; do
  printf '%s\n' "$content" > "$ENVF"; cp "$ENVF" "$TOOLS/f1.before"
  run as_a te_ write F1
  assert_eq "$CODE" "2" "exit 2 [$content]"
  assert_contains "$ERR" "so test-env.sh did not write it" "says why [$content]"
  cmp -s "$ENVF" "$TOOLS/f1.before" && ok || nok "the file changed [$content]"
  assert_eq "$(grep -c '^port: ' plans/F1/.run.lock/owner)" "0" "no port recorded in the claim [$content]"
  assert_eq "$(ls -A .asdlc | tr '\n' ' ')" "jira.conf test.env " "no temp file left [$content]"
  cmp -s .git/info/exclude "$TOOLS/excl.f1" && ok || nok "the exclude file changed [$content]"
done
printf 'ASDLC_RUN_KEY=NOPE-9\nASDLC_TEST_PORT=8100\n' > "$ENVF"
run as_a te_ write F1; assert_eq "$CODE/$(sed -n 1p "$ENVF")" "0/ASDLC_RUN_KEY=F1" "a crashed build's file (a well-formed key no live claim names) is still replaced"
run as_a te_ clear; assert_eq "$CODE" "0"
as_a ps_ release F1 >/dev/null

t "a build claim on another machine owns its file and its port (1.14.1: this leg was untested)"
# Another machine id and host name, and a PID that is dead here: never judged dead (D5).
mk O1; mk O2; as_b ps_ claim O1 build >/dev/null; as_a ps_ claim O2 build >/dev/null
run as_b te_ write O1; assert_eq "$CODE" "0" "B writes its file"
PO2="$(hport O2)"
rec_other_host O1; rec_set O1 pid "$DEAD"; rec_drop_ports O1; rec_add O1 "port: $PO2"
assert_eq "$(as_a ps_ claimed O1 | cut -d' ' -f1)" "other-host" "the claim is other-host"
cp "$ENVF" "$TOOLS/o1.before"
run as_a te_ write O2
assert_eq "$CODE" "10" "write will not replace its file"
assert_contains "$ERR" "belongs to the build of bbbb2222@" "names the holder"; assert_contains "$ERR" "(other-host, plan O1)" "as other-host"
cmp -s "$ENVF" "$TOOLS/o1.before" && ok || nok "write changed the other machine's file"
assert_eq "$(grep -c '^port: ' plans/O2/.run.lock/owner)" "0" "nothing recorded in A's claim"
run as_a te_ clear
assert_eq "$CODE" "10" "clear leaves it"; assert_contains "$ERR" "(other-host, plan O1)" "and says whose it is"
cmp -s "$ENVF" "$TOOLS/o1.before" && ok || nok "clear changed the other machine's file"
rm -f "$ENVF"   # with its file gone, its recorded port is still held
run as_a te_ write O2
assert_eq "$CODE/$(sed -n 's/^port: //p' <<<"$OUT")" "0/$(nextp "$PO2")" "its port is skipped"
run as_a te_ clear; assert_eq "$CODE" "0" "A clears its own"
as_a ps_ force-release O1 >/dev/null

t "a build claim whose record cannot be read owns its file (1.14.1: unknown counts as held)"
mk M2; as_b ps_ claim M2 build >/dev/null
run as_b te_ write M2; assert_eq "$CODE" "0" "B writes its file"
printf 'garbage' > plans/M2/.run.lock/owner; touch -t 202001010000 plans/M2/.run.lock
assert_eq "$(as_a ps_ claimed M2)" "live unknown unknown" "the claim is unknown (unreadable), however old"
cp "$ENVF" "$TOOLS/m2.before"
run as_a te_ write O2
assert_eq "$CODE" "10" "write will not replace its file"; assert_contains "$ERR" "(unknown, plan M2)" "says whose it is"
cmp -s "$ENVF" "$TOOLS/m2.before" && ok || nok "write changed the file of an unreadable claim"
run as_a te_ clear
assert_eq "$CODE" "10" "clear leaves it"; assert_contains "$ERR" "(unknown, plan M2)" "says whose it is"
cmp -s "$ENVF" "$TOOLS/m2.before" && ok || nok "clear changed the file of an unreadable claim"
rm -f "$ENVF"   # its port cannot be read, so it blocks none
run as_a te_ write O2; assert_eq "$CODE/$(sed -n 's/^port: //p' <<<"$OUT")" "0/$PO2" "no port is skipped for it"
run as_a te_ clear; assert_eq "$CODE" "0"
as_a ps_ force-release M2 >/dev/null; as_a ps_ release O2 >/dev/null

# ---- refusals: links, config, a tracked file, --tree ---------------------------------------------
# The port cases (test-test-env-port.sh) leave A's build claim on E3 with its file written, and B's
# E9 and A's E4 held with no port; the same commands build that here.
mk E3; as_a ps_ claim E3 build >/dev/null
P3="$(hport E3)"
mk E9; as_b ps_ claim E9 build >/dev/null
mk E4; as_a ps_ claim E4 build >/dev/null
as_a te_ write E3 >/dev/null

t "symbolic links are refused: the file, .asdlc, the exclude file"
rm -f "$ENVF"; echo keep > "$TOOLS/target"; ln -s "$TOOLS/target" "$ENVF"
for c in "write E3" "clear" "show"; do
  run as_a te_ $c; assert_eq "$CODE" "2" "$c"; assert_contains "$ERR" "symbolic link" "$c says why"
done
assert_eq "$(cat "$TOOLS/target")" "keep" "the link target is untouched"
[ -L "$ENVF" ] && ok || nok "the link was removed"
rm -f "$ENVF"
mv .git/info/exclude "$TOOLS/exclude.real"; ln -s "$TOOLS/exclude.real" .git/info/exclude
run as_a te_ write E3; assert_eq "$CODE" "2" "a linked exclude file"
[ ! -e "$ENVF" ] && ok || nok "written despite a linked exclude file"
rm .git/info/exclude; mv "$TOOLS/exclude.real" .git/info/exclude
mv .asdlc "$TOOLS/asdlc.real"; ln -s "$TOOLS/asdlc.real" .asdlc
run as_a te_ write E3; assert_eq "$CODE" "2" "a linked .asdlc"; assert_contains "$ERR" "symbolic link"
[ ! -e "$TOOLS/asdlc.real/test.env" ] && ok || nok "written through a linked .asdlc"
rm .asdlc; mv "$TOOLS/asdlc.real" .asdlc

t "a bad TEST_ENV is a config error: exit 2, nothing written"
cp .asdlc/jira.conf "$TOOLS/conf.before"; echo 'TEST_ENV=OK=1 PATH=/tmp/x' >> .asdlc/jira.conf
cp .git/info/exclude "$TOOLS/excl.before"
run as_a te_ write E3
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "config error in $SB/.asdlc/jira.conf"
assert_contains "$ERR" "TEST_ENV pair 'PATH=/tmp/x' is refused" "names the key and the pair"
[ ! -e "$ENVF" ] && ok || nok "written with a bad TEST_ENV"
cmp -s .git/info/exclude "$TOOLS/excl.before" && ok || nok "the exclude file changed"
cp "$TOOLS/conf.before" .asdlc/jira.conf

t "no jira.conf (a standalone implement-prd): the defaults only"
mv .asdlc/jira.conf "$TOOLS/conf.away"
run as_a te_ write E3; assert_eq "$CODE" "0" "exit"
assert_eq "$(cat "$ENVF")" "ASDLC_RUN_KEY=E3
ASDLC_TEST_DB_SUFFIX=_e3
ASDLC_TEST_PORT=$P3" "three lines"
mv "$TOOLS/conf.away" .asdlc/jira.conf

t "a tracked .asdlc/test.env is refused: write never replaces it, clear never removes it (1.16.0)"
git add -f .asdlc/test.env
cp "$ENVF" "$TOOLS/tracked.before"
run as_a te_ write E3; assert_eq "$CODE" "2" "write: exit"; assert_contains "$ERR" "tracked"
run as_a te_ clear; assert_eq "$CODE" "2" "clear: exit"; assert_contains "$ERR" "is tracked in git"
cmp -s "$ENVF" "$TOOLS/tracked.before" && ok || nok "clear changed or removed the tracked file"
run as_a te_ clear E3; assert_eq "$CODE" "2" "clear <plan>: exit"
[ -f "$ENVF" ] && ok || nok "clear <plan> removed the tracked file"
git rm -q --cached .asdlc/test.env
run as_a te_ clear; assert_eq "$CODE" "0" "untracked again: clear removes it"
run as_a te_ write E3; assert_eq "$CODE" "0" "and write writes it again"

t "--tree: a linked worktree of this repository; any other tree is refused"
git commit -q --allow-empty -m init
git worktree add -q -b wt1 "$SB/.worktrees/wt1" 2>/dev/null
WT="$SB/.worktrees/wt1"
run as_a te_ write E3 --tree "$WT"
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "path: $WT/.asdlc/test.env"
assert_eq "$(sed -n 1p "$WT/.asdlc/test.env")" "ASDLC_RUN_KEY=E3" "the file is in the worktree"
assert_eq "$(excl_count .git/info/exclude)" "1" "one entry, in the common exclude file"
[ ! -e "$(git -C "$WT" rev-parse --absolute-git-dir)/info/exclude" ] && ok || nok "an exclude file in the worktree's own git dir"
assert_eq "$(git -C "$WT" status --porcelain --untracked-files=all -- .asdlc)" "" "the worktree's git does not see it"
run te_ show --tree "$WT"; assert_eq "$OUT" "$(cat "$WT/.asdlc/test.env")" "show --tree"
run as_a te_ clear --tree "$WT"; assert_eq "$CODE" "0" "clear --tree"
[ ! -e "$WT/.asdlc/test.env" ] && ok || nok "clear --tree left the file"
mkdir -p "$WT/sub"
run as_a te_ write E3 --tree "$WT/sub"; assert_eq "$CODE" "2" "a subdirectory"; assert_contains "$ERR" "not the top level"
mkdir "$TOOLS/other"; git -C "$TOOLS/other" init -q
run as_a te_ write E3 --tree "$TOOLS/other"; assert_eq "$CODE" "2" "another repository"
assert_contains "$ERR" "not a work tree of this repository"
[ ! -e "$TOOLS/other/.asdlc" ] && ok || nok "wrote into another repository"
run as_a te_ clear --tree "$TOOLS/other"; assert_eq "$CODE" "2" "clear in another repository"
run as_a te_ write E3 --tree "$TOOLS/nope"; assert_eq "$CODE" "2" "a missing directory"

finish
