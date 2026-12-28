#!/usr/bin/env bash
# scripts/test-env.sh (1.15.0): the claim records key and tree, and clear and show follow the
# recorded tree; the test database suffix; the port race; the warning when another plan-state.sh
# build claim is held and nothing keeps the tests apart (asdlc_test_env_refs in jira/scripts/lib.sh,
# and jira-setup.sh check); usage. The sessions, the probe stub and the cleanup are in
# test-env-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/test-env-common.sh"

# ---- 1.15.0: the claim records key and tree; clear and show follow the recorded tree -----------
sandbox; mkdir plans; git commit -q --allow-empty -m init
git worktree add -q -b wt-k1 "$SB/.worktrees/K1" 2>/dev/null; WK="$SB/.worktrees/K1"
mk K1; mk K2; as_a ps_ claim K1 build >/dev/null; as_a ps_ claim K2 build >/dev/null
: > "$TOOLS/busy"

t "write records key and tree: the main checkout without --tree, the worktree with it"
run as_a te_ write K2
assert_eq "$CODE" "0" "exit"; assert_eq "$(rec K2 key)|$(rec K2 tree)" "K2|$SB" "key, and the main checkout as the tree"
run as_a te_ write K1 --tree "$WK"
assert_eq "$CODE" "0" "exit"; assert_eq "$(rec K1 key)|$(rec K1 tree)" "K1|$WK" "key, and the worktree"
PK1="$(rec K1 port)"
run as_a te_ write K1 --tree .worktrees/K1
assert_eq "$CODE|$(rec K1 tree)" "0|$WK" "a relative --tree is recorded absolute"
for k in port key tree; do assert_eq "$(grep -c "^$k: " plans/K1/.run.lock/owner)" "1" "one $k line after two writes"; done
assert_eq "$(rec K1 purpose)|$(rec K1 session)|$(rec K1 port)" "build|$SID_A|$PK1" "the rest of the record stays"
assert_eq "$(sed -n 's/^ASDLC_TEST_PORT=//p' "$WK/$ENVF")" "$PK1" "the file has the recorded port"

t "clear and show default to the recorded tree; <plan> picks the claim"
cp "$ENVF" "$TOOLS/k2.before"
run as_a te_ show K1; assert_eq "$CODE|$OUT" "0|$(cat "$WK/$ENVF")" "show K1: the worktree's file"
run as_a te_ show K2; assert_eq "$CODE|$OUT" "0|$(cat "$ENVF")" "show K2: the main checkout's file"
run as_a te_ show
assert_eq "$CODE" "2" "two claims, two trees, both files theirs: name the plan"
assert_contains "$ERR" "record different trees; name the plan (test-env.sh show <plan>)" "says so"
run as_a te_ clear K1
assert_eq "$CODE|$OUT" "0|cleared $WK/.asdlc/test.env (K1)" "clear K1 clears the worktree's file"
[ ! -e "$WK/$ENVF" ] && ok || nok "clear K1 left the worktree's file"
cmp -s "$ENVF" "$TOOLS/k2.before" && ok || nok "clear K1 touched the main checkout's file"
run as_a te_ show; assert_eq "$CODE|$OUT" "0|$(cat "$ENVF")" "now only K2's tree has its file: show picks it"
run as_a te_ write K1 --tree "$WK"; assert_eq "$CODE" "0"
as_a ps_ release K2 >/dev/null; rm -f "$ENVF"
run as_a te_ show; assert_eq "$CODE|$OUT" "0|$(cat "$WK/$ENVF")" "one claim records a tree: bare show reads it, run from the main checkout"
printf 'ASDLC_RUN_KEY=K9\n' > "$ENVF"
run as_a te_ clear
assert_eq "$CODE|$OUT" "0|cleared $WK/.asdlc/test.env (K1)" "bare clear clears the recorded tree's file"
assert_eq "$(cat "$ENVF")" "ASDLC_RUN_KEY=K9" "and leaves the main checkout's"
run as_a te_ clear --tree "$SB"; assert_eq "$CODE|$OUT" "0|cleared $SB/.asdlc/test.env (K9)" "--tree still wins"
run as_a te_ clear; assert_eq "$CODE|$OUT" "0|nothing to clear: no $WK/.asdlc/test.env" "nothing left in the recorded tree"
run as_a te_ show nope; assert_eq "$CODE" "2" "a plan that does not exist"; assert_contains "$ERR" "no plan ./plans/nope.plan.md"
run as_a te_ show K1 K2; assert_eq "$CODE" "2" "two plans: usage"

t "another session's recorded tree is not followed; with no recorded tree, the current checkout"
as_a ps_ release K1 >/dev/null
as_b ps_ claim K2 build >/dev/null
run as_b te_ write K2 --tree "$WK"; assert_eq "$CODE|$(rec K2 tree)" "0|$WK" "B writes in the worktree"
run as_a te_ show; assert_eq "$CODE|$OUT" "1|no test env file at $SB/.asdlc/test.env" "A has no recorded tree: the current checkout"
run as_a te_ show K2; assert_eq "$CODE|$OUT" "1|no test env file at $SB/.asdlc/test.env" "B's claim on K2 is not A's: not followed"
run as_a te_ clear; assert_eq "$CODE|$OUT" "0|nothing to clear: no $SB/.asdlc/test.env" "A's bare clear looks at the current checkout"
[ -f "$WK/$ENVF" ] && ok || nok "A's clear removed B's file"
run as_b te_ clear; assert_eq "$CODE|$OUT" "0|cleared $WK/.asdlc/test.env (K2)" "B's bare clear follows B's tree"
as_b ps_ release K2 >/dev/null

t "a recorded tree that is gone: clear exits 0 and says so; show exits 1; write still refuses"
as_a ps_ claim K1 build >/dev/null
run as_a te_ write K1 --tree "$WK"; assert_eq "$CODE" "0"
git worktree remove --force "$WK"; [ ! -e "$WK" ] && ok || nok "the worktree is still there"
run as_a te_ clear K1; assert_eq "$CODE|$OUT" "0|nothing to clear: $WK is gone" "clear <plan>"
run as_a te_ clear; assert_eq "$CODE|$OUT" "0|nothing to clear: $WK is gone" "bare clear"
run as_a te_ clear --tree "$WK"; assert_eq "$CODE|$OUT" "0|nothing to clear: $WK is gone" "clear --tree on a removed worktree"
run as_a te_ show K1; assert_eq "$CODE|$OUT" "1|no test env file: $WK is gone" "show exits 1"
run as_a te_ write K1 --tree "$WK"; assert_eq "$CODE" "2" "write --tree on a missing directory is still refused"
assert_eq "$(rec K1 tree)" "$WK" "and the claim keeps the tree it recorded"

t "this session's resumable claim (its own, from before a resume) is followed too"
git worktree add -q -b wt-k1b "$SB/.worktrees/K1b" 2>/dev/null; WK2="$SB/.worktrees/K1b"
run as_a te_ write K1 --tree "$WK2"; assert_eq "$CODE|$(rec K1 tree)" "0|$WK2" "recorded"
rec_save K1; rec_set K1 pid "$DEAD"
assert_eq "$(as_a ps_ claimed K1)" "dead $(rec K1 run)" "the claim is this session's from before a resume"
run as_a te_ show; assert_eq "$CODE|$(sed -n 1p <<<"$OUT")" "0|ASDLC_RUN_KEY=K1" "show follows it"
run as_b te_ show; assert_eq "$CODE" "1" "another session does not"
rec_restore K1

t "a 1.14 record (no key, no tree): the current checkout, and the 1.14 key rule"
run as_a te_ clear; assert_eq "$CODE" "0"
run as_a te_ write K1; assert_eq "$CODE" "0" "written in the main checkout"
rec_del K1 key; rec_del K1 tree
run as_a te_ show; assert_eq "$CODE|$(sed -n 1p <<<"$OUT")" "0|ASDLC_RUN_KEY=K1" "show: the current checkout"
run as_b te_ clear; assert_eq "$CODE" "10" "the plan's id names A's build: B may not clear it"
assert_contains "$ERR" "(live, plan K1)" "says whose"
run as_a te_ clear; assert_eq "$CODE|$OUT" "0|cleared $SB/.asdlc/test.env (K1)" "A clears it"
run as_a te_ write K1; assert_eq "$(rec K1 key)|$(rec K1 tree)" "K1|$SB" "the next write records both again"
run as_a te_ clear; as_a ps_ release K1 >/dev/null

t "a suffix another held build records is refused; a dead claim's, or a 1.14 record's, is not"
mk Sx-1; mk Sx.1; as_b ps_ claim Sx-1 build >/dev/null; as_a ps_ claim Sx.1 build >/dev/null
run as_b te_ write Sx-1 --tree "$WK2"; assert_eq "$CODE" "0" "B writes, suffix _sx_1"
cp .git/info/exclude "$TOOLS/excl.sx"
run as_a te_ write Sx.1
assert_eq "$CODE" "2" "A's run Sx.1 has the same suffix"
assert_contains "$ERR" "the test database suffix _sx_1 of run Sx.1 is also the suffix of the build on plan Sx-1" "says why"
[ ! -e "$ENVF" ] && ok || nok "a file was written"
assert_eq "$(grep -c -e '^port: ' -e '^key: ' -e '^tree: ' plans/Sx.1/.run.lock/owner)" "0" "nothing recorded in A's claim"
cmp -s .git/info/exclude "$TOOLS/excl.sx" && ok || nok "the exclude file changed"
rec_save Sx-1; rec_del Sx-1 key
run as_a te_ write Sx.1; assert_eq "$CODE" "0" "a 1.14 record has no key to compare"
rec_restore Sx-1; run as_a te_ clear Sx.1; assert_eq "$CODE" "0"
rec_set Sx-1 pid "$DEAD"
run as_a te_ write Sx.1; assert_eq "$CODE|$(sed -n 2p "$ENVF")" "0|ASDLC_TEST_DB_SUFFIX=_sx_1" "a dead claim's suffix is free"
run as_a te_ clear Sx.1; as_a ps_ release Sx.1 >/dev/null; as_a ps_ force-release Sx-1 >/dev/null
rm -f "$WK2/$ENVF"

t "an id over 40 characters: the suffix keeps 31 characters, then a hash of the whole id"
L1="Long-plan-id-0123456789-abcdefghij-klm-ONE"; L2="Long-plan-id-0123456789-abcdefghij-klm-TWO"
L40="Forty-char-id-0123456789-abcdefghijklmno"
assert_eq "${#L1}|${#L40}" "42|40" "the test ids"
hx() { printf '%08x' "$(printf '%s' "$1" | cksum | awk '{print $1}')"; }
: > "$TOOLS/sfx.list"
for id in "$L1" "$L2" "$L40"; do
  mk "$id"; as_a ps_ claim "$id" build >/dev/null
  run as_a te_ write "$id" --tree "$WK2"; assert_eq "$CODE" "0" "write $id"
  sfx="$(sed -n 's/^ASDLC_TEST_DB_SUFFIX=//p' "$WK2/$ENVF")"
  case "$id" in
    "$L40") assert_eq "$sfx" "_forty_char_id_0123456789_abcdefghijklmno" "40 characters: not truncated" ;;
    *) assert_eq "$sfx" "_long_plan_id_0123456789_abcdefg_$(hx "$id")" "over 40: 31 characters and the hash ($id)"
       assert_eq "${#sfx}" "41" "41 characters with the underscore ($id)" ;;
  esac
  printf '%s\n' "$sfx" >> "$TOOLS/sfx.list"
  run as_a te_ clear "$id"; as_a ps_ release "$id" >/dev/null
done
assert_eq "$(sort -u "$TOOLS/sfx.list" | wc -l | tr -d ' ')" "3" "two long ids that share 31 characters still differ"

t "the port race: a port another build records meanwhile is given up, and the next one recorded"
mk R1; mk R2; as_a ps_ claim R1 build >/dev/null; as_b ps_ claim R2 build >/dev/null
PR="$(hport R1)"; : > "$TOOLS/probe.log"
echo "$SB/plans/R2/.run.lock/owner $PR" > "$TOOLS/race"
run as_a te_ write R1
assert_eq "$CODE|$(sed -n 's/^port: //p' <<<"$OUT")" "0|$(nextp "$PR")" "write moves to the next port"
[ ! -e "$TOOLS/race" ] && ok || nok "the race was not run (the probe was not asked about $PR)"
assert_eq "$(rec R2 port)" "$PR" "B's claim recorded $PR meanwhile"
assert_eq "$(rec R1 port)" "$(nextp "$PR")" "A's claim records the new port"
assert_eq "$(sed -n 's/^ASDLC_TEST_PORT=//p' "$ENVF")" "$(nextp "$PR")" "and so does the file"
assert_eq "$(tr '\n' ' ' < "$TOOLS/probe.log")" "$PR $(nextp "$PR") " "the probe was asked about $PR, then the next port"
run as_a te_ clear; as_a ps_ release R1 >/dev/null; as_b ps_ release R2 >/dev/null

t "clear <plan> clears only a run of that plan: another run's file is left (exit 0)"
mk C1; as_a ps_ claim C1 build >/dev/null
printf 'ASDLC_RUN_KEY=C9\n' > "$ENVF"; cp "$ENVF" "$TOOLS/c9.before"
run as_a te_ clear C1
assert_eq "$CODE|$OUT" "0|nothing to clear: $SB/.asdlc/test.env is run C9's, not C1's" "C1's claim records no tree; the main checkout's file is C9's"
cmp -s "$ENVF" "$TOOLS/c9.before" && ok || nok "clear C1 removed another run's file"
printf 'ASDLC_RUN_KEY=C1-s2\n' > "$ENVF"
run as_a te_ clear C1; assert_eq "$CODE|$OUT" "0|cleared $SB/.asdlc/test.env (C1-s2)" "a later slice of C1 is C1's run"
printf 'ASDLC_RUN_KEY=C1-sx\n' > "$ENVF"
run as_a te_ clear C1; assert_contains "$OUT" "is run C1-sx's, not C1's" "C1-sx is not a slice"
run as_a te_ clear; assert_eq "$CODE|$OUT" "0|cleared $SB/.asdlc/test.env (C1-sx)" "a bare clear has no plan to match"
as_a ps_ release C1 >/dev/null

# ---- the warning (another build, nothing keeps the tests apart) and jira-setup.sh check ----------
sandbox; mkdir plans
mk W1; mk W2; as_a ps_ claim W1 build >/dev/null

t "write: no warning when no other build holds a claim"
run as_a te_ write W1; assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "3" "three lines"
assert_not_contains "$OUT$ERR" "warn:" "no warning"

t "write: one warning line when another build holds a claim and nothing reads the file"
as_b ps_ claim W2 build >/dev/null
run as_a te_ write W1; assert_eq "$CODE" "0" "a warning is not a refusal"
assert_eq "$(printf '%s\n' "$OUT" | grep -c '^warn: ' | tr -d ' ')" "1" "one warn line"
assert_contains "$(printf '%s\n' "$OUT" | sed -n 4p)" "warn: builds W2 also hold claims in this checkout" "the fourth line names the other build"
assert_contains "$OUT" "TEST_ENV is unset and no test settings read .asdlc/test.env, ASDLC_TEST_DB_SUFFIX or ASDLC_TEST_PORT" "and says why"
assert_eq "$(sed -n 1p "$ENVF")" "ASDLC_RUN_KEY=W1" "the file is written all the same"
as_b ps_ claim W2 plan >/dev/null
run as_a te_ write W1; assert_not_contains "$OUT" "warn:" "a planning claim is not a build"
as_b ps_ claim W2 build >/dev/null

t "write: no warning once the project reads the file, or its names, or TEST_ENV is set"
for f in conftest.py config/settings/test.py app/settings.py .env .env.test jest.setup.js package.json; do
  mkdir -p "$(dirname "$f")"; [ "$f" = .env ] && printf '.env\n' > .gitignore
  case "$f" in
    conftest.py) echo 'p = ".asdlc/test.env"' > "$f" ;;
    *.py) echo 'x = os.environ.get("ASDLC_TEST_DB_SUFFIX", "")' > "$f" ;;
    *) echo 'PORT=${ASDLC_TEST_PORT}' > "$f" ;;
  esac
  run as_a te_ write W1; assert_eq "$CODE" "0" "exit ($f)"
  assert_not_contains "$OUT" "warn:" "no warning: $f reads it"
  run bash -c ". '$S/lib.sh'; asdlc_test_env_refs '$SB'"
  assert_eq "$CODE/$OUT" "0/$f" "asdlc_test_env_refs names $f"
  rm -f "$f" .gitignore
done
echo 'p = ".asdlc/test.env"' > notes.py; echo 'ASDLC_TEST_PORT' > README.md
run as_a te_ write W1; assert_contains "$OUT" "warn:" "a file that is not test settings does not count"
rm -f notes.py README.md
mkdir -p node_modules/x; echo 'ASDLC_TEST_PORT' > node_modules/x/package.json; printf 'node_modules/\n' > .gitignore
run as_a te_ write W1; assert_contains "$OUT" "warn:" "an ignored directory is not read"
rm -rf node_modules .gitignore
# 1.16.0: a node_modules directory is never read, even when nothing ignores it, at any depth.
for f in node_modules/x/package.json web/node_modules/y/jest.setup.js node_modules/conftest.py; do
  mkdir -p "$(dirname "$f")"; echo 'ASDLC_TEST_PORT .asdlc/test.env' > "$f"
  run as_a te_ write W1; assert_contains "$OUT" "warn:" "an unignored node_modules is not read ($f)"
  run bash -c ". '$S/lib.sh'; asdlc_test_env_refs '$SB'"; assert_eq "$CODE/$OUT" "1/" "asdlc_test_env_refs skips $f"
  rm -rf node_modules web
done
# 1.16.0: a symbolic link is never followed, as a settings file or as a directory on the way to one.
echo 'p = ".asdlc/test.env"' > "$TOOLS/outside.py"
mkdir -p "$TOOLS/outside-tests"; echo 'p = ".asdlc/test.env"' > "$TOOLS/outside-tests/env.py"
ln -s "$TOOLS/outside.py" conftest.py
mkdir -p config/settings; ln -s "$TOOLS/outside.py" config/settings/test.py
ln -s "$TOOLS/outside.py" .env.test
ln -s "$TOOLS/outside-tests" tests
run as_a te_ write W1; assert_contains "$OUT" "warn:" "linked settings files are not read"
run bash -c ". '$S/lib.sh'; asdlc_test_env_refs '$SB'"; assert_eq "$CODE/$OUT" "1/" "asdlc_test_env_refs skips every link"
git add conftest.py config/settings/test.py tests
run bash -c ". '$S/lib.sh'; asdlc_test_env_refs '$SB'"; assert_eq "$CODE/$OUT" "1/" "tracked links too"
git rm -rq --cached conftest.py config/settings/test.py tests
rm -rf conftest.py config .env.test tests
mkdir -p tests/real; echo 'p = ".asdlc/test.env"' > tests/real/env.py; git add tests/real/env.py
run bash -c ". '$S/lib.sh'; asdlc_test_env_refs '$SB'"; assert_eq "$CODE/$OUT" "0/tests/real/env.py" "a tracked file, not linked: named"
mv tests/real "$TOOLS/real-moved"; ln -s "$TOOLS/real-moved" tests/real   # git still lists tests/real/env.py
run bash -c ". '$S/lib.sh'; asdlc_test_env_refs '$SB'"; assert_eq "$CODE/$OUT" "1/" "the tracked file under a directory swapped for a link: skipped"
git rm -rq --cached tests; rm -rf tests
echo 'TEST_ENV=DB=t{suffix}' >> .asdlc/jira.conf
run as_a te_ write W1; assert_not_contains "$OUT" "warn:" "no warning with TEST_ENV set"

t "write: a test helper under tests/, test/ or spec/ that loads .asdlc/test.env counts (1.15.0, F8)"
sed -i.bak '/^TEST_ENV=/d' .asdlc/jira.conf; rm -f .asdlc/jira.conf.bak
run as_a te_ write W1; assert_contains "$OUT" "warn:" "nothing reads the file yet"
for f in tests/asdlc_env.py test/support/env.js spec/support/asdlc.rb; do
  mkdir -p "$(dirname "$f")"; echo 'ENV_FILE = ".asdlc/test.env"' > "$f"
  run as_a te_ write W1; assert_eq "$CODE" "0" "exit ($f)"
  assert_not_contains "$OUT" "warn:" "no warning: $f loads the file"
  run bash -c ". '$S/lib.sh'; asdlc_test_env_refs '$SB'"
  assert_eq "$CODE/$OUT" "0/$f" "asdlc_test_env_refs names $f"
  rm -rf "${f%%/*}"
done
mkdir -p tests; echo 'port = os.environ["ASDLC_TEST_PORT"]' > tests/test_port.py
run as_a te_ write W1; assert_contains "$OUT" "warn:" "under tests/ only the file path counts, not the variable names"
echo 'p = ".asdlc/test.env"' > tests/fixture.bin; printf '\000' >> tests/fixture.bin
run as_a te_ write W1; assert_contains "$OUT" "warn:" "a binary file under tests/ is not read"
rm -rf tests; mkdir -p src/tests; echo 'p = ".asdlc/test.env"' > src/tests/env.py
run as_a te_ write W1; assert_contains "$OUT" "warn:" "only the top-level tests/, test/ and spec/"
rm -rf src
echo 'TEST_ENV=DB=t{suffix}' >> .asdlc/jira.conf

t "jira-setup.sh check says whether the test settings read the file"
use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=s3cr3t-value run "$SETUP" check
assert_eq "$CODE" "0" "a warning is not a failure"
assert_contains "$OUT" "warn  no test settings read .asdlc/test.env, ASDLC_TEST_DB_SUFFIX or ASDLC_TEST_PORT" "warn when none does"
echo 'import os  # reads .asdlc/test.env' > conftest.py
JIRA_TOKEN=s3cr3t-value run "$SETUP" check
assert_contains "$OUT" "ok    test settings read the build's test env: conftest.py" "ok, naming the file"
assert_not_contains "$OUT" "warn  no test settings read" "no warn then"
rm -f conftest.py; unset ASDLC_FIXTURES ASDLC_FIXTURE_LOG
as_b ps_ release W2 >/dev/null; as_a ps_ release W1 >/dev/null

t "usage and plan paths"
run te_; assert_eq "$CODE" "2" "no subcommand"
run te_ write; assert_eq "$CODE" "2" "write without a plan"
run te_ show --tree; assert_eq "$CODE" "2" "--tree without a value"
run te_ show extra; assert_eq "$CODE" "2" "an extra argument"
run as_a te_ write 'bad id'; assert_eq "$CODE" "2" "a bad bare id"
mkdir -p "$TOOLS/plans"; body X1 > "$TOOLS/plans/X1.plan.md"
run as_a te_ write "$TOOLS/plans/X1.plan.md"; assert_eq "$CODE" "2" "a plan outside this checkout's plans/"
run as_a te_ write plans/E3.md; assert_eq "$CODE" "2" "not a .plan.md path"

finish
