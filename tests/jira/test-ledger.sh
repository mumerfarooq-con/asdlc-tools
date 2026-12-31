#!/usr/bin/env bash
# scripts/ledger-lib.sh: the run ledger writer. Offline; every repo is a scratch repo of this file; the ledger root is
# helpers.sh's ASDLC_LEDGER_HOME (the default $HOME/.asdlc root is checked once, with HOME set inside a subshell).
# Remote URLs are invented (example.test). No sleeps: the concurrent writers are waited for by `wait`.
. "$(dirname "$0")/helpers.sh"
LIB="$SHARED/ledger-lib.sh"
. "$LIB"
command -v jq >/dev/null 2>&1 || { echo "test-ledger.sh: jq is required"; exit 2; }
unset ASDLC_LEDGER ASDLC_LEDGER_NESTED
LR="$ASDLC_LEDGER_HOME"

# mkrepo <name> [remote-url]: a repo with one commit
mkrepo() {
  local d="$TEST_TMP/$1"; mkdir -p "$d"; git -C "$d" init -q . || return 1
  [ -z "${2:-}" ] || git -C "$d" remote add origin "$2"
  git -C "$d" commit -q --allow-empty -m "first $1"
  printf '%s\n' "$d"
}
slug_in() { ( cd "$1" && asdlc_ledger_slug ); }
# ev <dir> <args...>: the event call, from inside <dir>; OUT/ERR/CODE capture it
ev() { local d="$1"; shift; run bash -c 'cd "$1"; shift; . "$1"; shift; asdlc_ledger "$@"; echo "rc=$?"' _ "$d" "$LIB" "$@"; }
lines_of() { [ -f "$1" ] && wc -l < "$1" | tr -d ' ' || echo 0; }
reset_root() { chmod -R u+rwx "$LR" 2>/dev/null; rm -rf "$LR"; }
ledger_file() { ( cd "$1" && asdlc_ledger_path ); }

t "the slug: one URL in four spellings is one slug; another URL, another slug"
A="$(mkrepo a https://example.test/Org/Repo.git)"
B="$(mkrepo b git@EXAMPLE.test:Org/Repo.git)"
C="$(mkrepo c ssh://git@example.test/Org/Repo)"
D="$(mkrepo d https://user:s3cr3t@Example.Test/Org/Repo/)"
E="$(mkrepo e https://example.test/Org/Other.git)"
sa="$(slug_in "$A")"
[[ $sa =~ ^[0-9a-f]{16}$ ]] && ok || nok "slug is 16 hex: $sa"
assert_eq "$(slug_in "$B")" "$sa" "scp form"
assert_eq "$(slug_in "$C")" "$sa" "ssh form"
assert_eq "$(slug_in "$D")" "$sa" "user:token@ and a trailing slash"
[ "$(slug_in "$E")" != "$sa" ] && ok || nok "another URL gives another slug"
git -C "$A" worktree add -q "$TEST_TMP/a-wt" -b wt >/dev/null 2>&1
assert_eq "$(slug_in "$TEST_TMP/a-wt")" "$sa" "a linked worktree"
assert_eq "$(git -C "$A" config --get remote.origin.url)" "https://example.test/Org/Repo.git" "the stored URL is untouched"

t "the slug: a file:// URL or a path is opaque (used as is); no remote falls back to the root commit, then the common dir"
F1="$(mkrepo f1 file:///srv/example/repo.git)"; F2="$(mkrepo f2 file:///srv/example/REPO.git)"
G1="$(mkrepo g1 /srv/example/repo.git)"
[ "$(slug_in "$F1")" != "$(slug_in "$F2")" ] && ok || nok "file:// is not case-folded or trimmed"
[ "$(slug_in "$F1")" != "$(slug_in "$G1")" ] && ok || nok "file:// and a path differ"
N1="$(mkrepo n1)"
sn="$(slug_in "$N1")"; [[ $sn =~ ^[0-9a-f]{16}$ ]] && ok || nok "no-remote slug: $sn"
git -C "$N1" worktree add -q "$TEST_TMP/n1-wt" -b wt >/dev/null 2>&1
assert_eq "$(slug_in "$TEST_TMP/n1-wt")" "$sn" "no remote: a linked worktree has the repo's slug"
U="$TEST_TMP/unborn"; mkdir -p "$U"; git -C "$U" init -q .
su="$(slug_in "$U")"; [[ $su =~ ^[0-9a-f]{16}$ ]] && ok || nok "unborn repo slug: $su"
[ "$su" != "$sn" ] && ok || nok "unborn and committed repos differ"
NG="$TEST_TMP/notgit"; mkdir -p "$NG"
( cd "$NG" && asdlc_ledger_slug >/dev/null 2>&1 ); assert_eq "$?" "1" "not a git work tree: status 1"

t "the on/off rule"
for v in "__unset__" "" 1; do
  reset_root
  if [ "$v" = "__unset__" ]; then unset ASDLC_LEDGER; else export ASDLC_LEDGER="$v"; fi
  asdlc_ledger_on && ok || nok "[$v] is on"
  ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
  assert_eq "$(lines_of "$(ledger_file "$A")")" "1" "[$v] writes"
done
for v in 0 off false no 2 " 1"; do
  reset_root; export ASDLC_LEDGER="$v"
  asdlc_ledger_on && nok "[$v] is off" || ok
  ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
  assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "0" "[$v] writes nothing"
  ( cd "$A" && asdlc_ledger_path >/dev/null ); assert_eq "$?" "1" "[$v] path: status 1"
done
unset ASDLC_LEDGER

t "one line per event, with exactly the allowed keys in table order"
reset_root
ev "$A" plan_stamp id=PROJ-7 sha=0123456789abcdef tasks=3 open_questions=0 critic_blocker=0 critic_should_fix=2 critic_note=1 critic_other=0 slices=0
assert_eq "$OUT" "rc=0" "stdout is only the test's own echo"; assert_eq "$ERR" "" "stderr"
LF="$(ledger_file "$A")"
assert_eq "$(jq -rc 'keys_unsorted|join(",")' "$LF")" "v,at,ev,plugin,id,sha,tasks,open_questions,critic_blocker,critic_should_fix,critic_note,critic_other,slices" "plan_stamp keys in order"
PV="$(awk -F'"' '$2 == "version" && v == "" { v = $4 } END { print v }' "$ROOT/plugins/asdlc/.claude-plugin/plugin.json")"
assert_eq "$(jq -rc '[.v,.ev,.plugin,.id,.sha,.tasks,.critic_should_fix,.slices]|@json' "$LF")" "[1,\"plan_stamp\",\"$PV\",\"PROJ-7\",\"0123456789abcdef\",3,2,0]" "plan_stamp values (plugin = plugin.json's version)"
[[ $(jq -r .at "$LF") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && ok || nok "at format"
assert_eq "$(jq -r .plugin "$LF")" "$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$ROOT/plugins/asdlc/.claude-plugin/plugin.json" | head -n1)" "plugin is the plugin.json version"
# the keys come out in table order whatever the order of the call; a key left out when empty
reset_root
ev "$A" plan_status to=done from=executing id=PROJ-7 sha=
assert_eq "$(jq -rc 'keys_unsorted|join(",")' "$LF")" "v,at,ev,plugin,id,from,to" "plan_status keys, empty sha left out"
ev "$A" impact_scan id=PROJ-7 pass=1 terms=12
ev "$A" plan_log id=PROJ-7-s2 task=3 role=REVIEWER verdict=CHANGES_REQUESTED
ev "$A" ticket_check id=PROJ-7 result=fresh source=rest
ev "$A" review_mode id=PROJ-7 mode=council capped=0 files=4 lines=120
ev "$A" review_mode mode=single capped=1
ev "$A" review_tier id=pr-1 tier=HIGH reasons=security,size rows=3 skim=no warnings=0 exit=0
ev "$A" review_queue waiting=0 building=1 max=3 full=0
assert_eq "$(jq -rc '.ev+":"+(keys_unsorted|join(","))' "$LF" | tail -n +2 | tr '\n' ' ')" \
  "impact_scan:v,at,ev,plugin,id,pass,terms plan_log:v,at,ev,plugin,id,task,role,verdict ticket_check:v,at,ev,plugin,id,result,source review_mode:v,at,ev,plugin,id,mode,capped,files,lines review_mode:v,at,ev,plugin,mode,capped review_tier:v,at,ev,plugin,id,tier,reasons,rows,skim,warnings,exit review_queue:v,at,ev,plugin,waiting,building,max,full " "every event's keys, in order"
assert_eq "$(jq -rc 'select(.ev=="plan_log")|[.id,.task,.role,.verdict]|@json' "$LF")" '["PROJ-7-s2",3,"reviewer","changes_requested"]' "role and verdict lower-cased, slice suffix kept"
assert_eq "$(jq -rc 'select(.ev=="review_tier")|[.id,.tier,.reasons]|@json' "$LF")" '["p-'"$(printf 'asdlc-ledger-id-v1\npr-1' | shasum -a 256 | cut -c1-12)"'","high","security,size"]' "a review id is hashed with the documented prefix"
assert_eq "$(jq -s 'all(.[]; .v==1)' "$LF")" "true" "every line is a whole JSON object"
assert_eq "$(wc -l < "$LF" | tr -d ' ')" "8" "one line per call"
n0="$(lines_of "$LF")"
ev "$A" no_such_event id=PROJ-1;                                            assert_eq "$(lines_of "$LF")" "$n0" "an unknown event is dropped"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass note=hello;     assert_eq "$(lines_of "$LF")" "$n0" "a key outside the event drops it"
ev "$A" plan_log id=PROJ-1 id=PROJ-2 task=1 role=tester verdict=pass;      assert_eq "$(lines_of "$LF")" "$n0" "a repeated key drops it"
ev "$A" plan_log task=1 role=tester verdict=pass;                          assert_eq "$(lines_of "$LF")" "$n0" "a missing required key drops it"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict;                     assert_eq "$(lines_of "$LF")" "$n0" "an argument without = drops it"
ev "$A" review_tier id=pr-1 tier=high reasons=Bad_Reason;                  assert_eq "$(lines_of "$LF")" "$n0" "a bad reasons value drops it"
ev "$A" plan_stamp id=PROJ-7 sha=XYZ;                                      assert_eq "$(lines_of "$LF")" "$n0" "a bad sha drops it"
ev "$A" impact_scan id=PROJ-7 pass=007 terms=1x;                           assert_eq "$(lines_of "$LF")" "$n0" "a non-integer drops it"
ev "$A" impact_scan id=PROJ-7 pass=0000000001 terms=1;                     assert_eq "$(lines_of "$LF")" "$n0" "ten digits is over the integer rule"
ev "$A" impact_scan id=PROJ-7 pass=007 terms=12
assert_eq "$(tail -n 1 "$LF" | jq -c '[.pass,.terms]')" "[7,12]" "an integer is written without leading zeros"

t "a value with a space, quote, newline, path or non-ASCII drops the whole event"
n0="$(lines_of "$LF")"
for bad in 'two words' 'a"b' $'a\nb' $'tail\n' 'a/b' '../x' $'caf\xc3\xa9' 'a\b' "it's" '9lives' 'x;y' "$(printf 'a%.0s' $(seq 1 40))"; do
  ev "$A" plan_log id=PROJ-1 task=1 role="$bad" verdict=pass
  ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict="$bad"
done
assert_eq "$(lines_of "$LF")" "$n0" "no bad enum is stored"
for bad in 'two words' 'a"b' $'a\nb' 'a/b' $'caf\xc3\xa9' '..' '.hidden' "$(printf 'a%.0s' $(seq 1 130))"; do
  ev "$A" impact_scan id="$bad" pass=1 terms=1
done
assert_eq "$(lines_of "$LF")" "$n0" "no unsafe id is stored"
ev "$A" plan_log id=PROJ-1 task=1 role=Tester-2 verdict=pass_x; assert_eq "$(tail -n 1 "$LF" | jq -c '[.role,.verdict]')" '["tester-2","pass_x"]' "enum chars - and _ are fine"

t "ids: a ticket key is stored as is, any other id as p-<12 hex of sha256 over the tagged text>"
reset_root
ev "$A" impact_scan id=PROJ-123 pass=1 terms=1
ev "$A" impact_scan id=PROJ-123-s4 pass=1 terms=1
ev "$A" impact_scan id=my-prd.v2 pass=1 terms=1
ev "$A" impact_scan id=PROJ-123-sx pass=1 terms=1
ev "$A" impact_scan id=proj-123 pass=1 terms=1
ev "$A" impact_scan id=PROJ-$(printf '1%.0s' $(seq 1 60)) pass=1 terms=1
want="p-$(printf 'asdlc-ledger-id-v1\nmy-prd.v2' | shasum -a 256 | cut -c1-12)"
assert_eq "$(jq -r .id "$LF" | head -n 2 | tr '\n' ' ')" "PROJ-123 PROJ-123-s4 " "keys as is"
assert_eq "$(jq -r .id "$LF" | sed -n 3p)" "$want" "PRD basename hashed"
assert_eq "$(jq -r .id "$LF" | sed -n '4,5p' | tr '\n' ' ')" "p-$(printf 'asdlc-ledger-id-v1\nPROJ-123-sx' | shasum -a 256 | cut -c1-12) p-$(printf 'asdlc-ledger-id-v1\nproj-123' | shasum -a 256 | cut -c1-12) " "not a key: hashed"
[[ $(jq -r .id "$LF" | sed -n 6p) =~ ^p-[0-9a-f]{12}$ ]] && ok || nok "a key over 64 bytes is hashed"
assert_eq "$(grep -c 'my-prd' "$LF")" "0" "the PRD name is nowhere in the file"

t "no URL, host or repo name anywhere under the ledger root"
reset_root
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
ev "$D" plan_log id=PROJ-1 task=1 role=tester verdict=pass
hits="$( cd "$LR" && { find . | cat; grep -r "" .; } | grep -iE 'example|org|repo|s3cr3t|user|https|git@|/a$|tmp' || true)"
assert_eq "$hits" "" "names under the root: hex slug directories and event lines only"
assert_eq "$(find "$LR" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" "1" "both spellings share one slug directory"
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "2" "both wrote the same file"
perm="$(ls -ld "$LR/$sa" | cut -c1-10)"; assert_eq "$perm" "drwx------" "the slug directory is private"   # ls, not stat: BSD and GNU stat differ
perm="$(ls -l "$LR/$sa/ledger.jsonl" | cut -c1-10)"; assert_eq "$perm" "-rw-------" "the file is private"

t "unsafe places give no event, no output and status 0: a symlinked root, <slug> or file; a read-only directory; a directory for the file; no HOME"
check_none() {  # <what>: after an ev call, nothing on the streams, rc 0, and no line in $LF
  assert_eq "$OUT" "rc=0" "$1: only the echo on stdout"; assert_eq "$ERR" "" "$1: stderr"; assert_eq "$CODE" "0" "$1: exit status"
}
OUTSIDE="$TEST_TMP/outside"; mkdir -p "$OUTSIDE"
# a symlinked root (here the override itself)
reset_root; ln -s "$OUTSIDE" "$LR"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass; check_none "symlinked root"
assert_eq "$(find "$OUTSIDE" -mindepth 1 | wc -l | tr -d ' ')" "0" "the link target is untouched"
rm -f "$LR"
# the default root: HOME/.asdlc as a symlink
H="$TEST_TMP/home"; rm -rf "$H"; mkdir -p "$H"; ln -s "$OUTSIDE" "$H/.asdlc"
run bash -c 'unset ASDLC_LEDGER_HOME; HOME="$1"; cd "$2"; . "$3"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; echo "rc=$?"' _ "$H" "$A" "$LIB"
check_none "symlinked .asdlc"; assert_eq "$(find "$OUTSIDE" -mindepth 1 | wc -l | tr -d ' ')" "0" ".asdlc link target untouched"
# a symlinked <slug>
reset_root; mkdir -p "$LR"; ln -s "$OUTSIDE" "$LR/$sa"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass; check_none "symlinked slug"
assert_eq "$(find "$OUTSIDE" -mindepth 1 | wc -l | tr -d ' ')" "0" "slug link target untouched"
# a symlinked file
reset_root; mkdir -p "$LR/$sa"; : > "$OUTSIDE/target"; ln -s "$OUTSIDE/target" "$LR/$sa/ledger.jsonl"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass; check_none "symlinked file"
assert_eq "$(lines_of "$OUTSIDE/target")" "0" "file link target untouched"
# a directory in place of the file
reset_root; mkdir -p "$LR/$sa/ledger.jsonl"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass; check_none "directory for the file"
assert_eq "$(find "$LR/$sa/ledger.jsonl" -mindepth 1 | wc -l | tr -d ' ')" "0" "nothing written into it"
# a read-only directory
reset_root; ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
chmod 500 "$LR/$sa"; n0="$(lines_of "$LR/$sa/ledger.jsonl")"
if [ -w "$LR/$sa" ]; then ok; else
  ev "$A" plan_log id=PROJ-1 task=2 role=tester verdict=pass; check_none "read-only directory"
  assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "$n0" "read-only: no line"
fi
chmod 700 "$LR/$sa"
# a read-only file
chmod 400 "$LR/$sa/ledger.jsonl"
if [ ! -w "$LR/$sa/ledger.jsonl" ]; then
  ev "$A" plan_log id=PROJ-1 task=2 role=tester verdict=pass; check_none "read-only file"
fi
chmod 600 "$LR/$sa/ledger.jsonl"
# no HOME and no override; a relative override
run bash -c 'unset HOME ASDLC_LEDGER_HOME; cd "$1"; . "$2"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; echo "rc=$?"; asdlc_ledger_path; echo "path=$?"' _ "$A" "$LIB"
assert_eq "$OUT" $'rc=0\npath=1' "no HOME and no override: no event, path status 1, nothing else"; assert_eq "$ERR" "" "no HOME: stderr"
run bash -c 'unset ASDLC_LEDGER_HOME; HOME=; export HOME; cd "$1"; . "$2"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; echo "rc=$?"; asdlc_ledger_path; echo "path=$?"' _ "$A" "$LIB"
assert_eq "$OUT" $'rc=0\npath=1' "empty HOME: no event"
run bash -c 'ASDLC_LEDGER_HOME=rel/dir; cd "$1"; . "$2"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; echo "rc=$?"; ls -A' _ "$A" "$LIB"
assert_eq "$OUT" $'rc=0\n.git' "a relative override is not used (nothing created in the repo)"
run bash -c 'cd "$1"; . "$2"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; echo "rc=$?"' _ "$NG" "$LIB"
assert_eq "$OUT" "rc=0" "outside a git work tree: no event, no output"
assert_eq "$(find "$LR" -name ledger.jsonl -newer "$NG" 2>/dev/null | wc -l | tr -d ' ')" "1" "(only the earlier read-only test's file exists)"

t "inert under set -euo pipefail with an EXIT trap in the caller: the trap is not run by the ledger, the caller continues, stdin is not read"
reset_root
cat > "$TEST_TMP/inert.sh" <<'EOS'
set -euo pipefail
. "$1"
mark="$2"
trap 'echo trap >> "$mark"' EXIT
cd "$3"
echo before
asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass
asdlc_ledger plan_log id=PROJ-1 task=1 role=tester
unset HOME ASDLC_LEDGER_HOME
asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass
asdlc_ledger
asdlc_ledger bogus a=b
cat - | wc -l | tr -d " "
[ ! -e "$mark" ] || { echo "trap ran early"; exit 9; }
echo continued
trap - EXIT
EOS
printf 'one\ntwo\n' | "$BASH" "$TEST_TMP/inert.sh" "$LIB" "$TEST_TMP/mark" "$A" > "$TEST_TMP/inert.out" 2>&1; rc=$?
assert_eq "$rc" "0" "exit status"; assert_eq "$(cat "$TEST_TMP/inert.out")" $'before\n2\ncontinued' "the ledger printed nothing and left stdin to the caller"
assert_eq "$([ -e "$TEST_TMP/mark" ] && echo yes || echo no)" "no" "the caller's EXIT trap was not run"
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "1" "the one good call wrote"
if [ -x /bin/bash ] && [ "$BASH" != /bin/bash ]; then
  printf 'one\ntwo\n' | /bin/bash "$TEST_TMP/inert.sh" "$LIB" "$TEST_TMP/mark" "$A" > "$TEST_TMP/inert.out" 2>&1
  assert_eq "$(cat "$TEST_TMP/inert.out")" $'before\n2\ncontinued' "/bin/bash: the same"
fi
# unset HOME under set -u in the caller, and a call whose arguments are expanded under set -u
run bash -c 'set -u; . "$1"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict="${nosuchvar-}"; echo ok' _ "$LIB"
assert_eq "$OUT" "ok" "an unset \${var-} argument is an empty value"
# a second sourcing changes nothing and prints nothing
run bash -c '. "$1"; f="$(declare -f asdlc_ledger)"; . "$1"; [ "$f" = "$(declare -f asdlc_ledger)" ] && echo same; trap -p EXIT | wc -l; set +o | grep -c "errexit *$" >/dev/null; echo' _ "$LIB"
assert_contains "$OUT" "same" "a second sourcing"; assert_eq "$ERR" "" "sourcing prints nothing"
run bash -c 'set +e; set +u; . "$1"; case $- in *e*|*u*) echo options-set ;; esac; [ -z "$(trap -p EXIT)" ] && echo no-trap' _ "$LIB"
assert_eq "$OUT" "no-trap" "sourcing sets no option and no trap"

t "rotation: over 5 MiB the file moves to a unique ledger.<epoch>.<pid>.jsonl; the newest 2 rotated files are kept"
fill() { head -c 5300000 /dev/zero | tr '\0' 'x'; echo; }
reset_root; mkdir -p "$LR/$sa"; fill > "$LR/$sa/ledger.jsonl"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
rot=("$LR/$sa"/ledger.[0-9]*.jsonl)
assert_eq "${#rot[@]}" "1" "one rotated file"; [[ ${rot[0]##*/} =~ ^ledger\.[0-9]+\.[0-9]+\.jsonl$ ]] && ok || nok "rotated name: ${rot[0]##*/}"
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "1" "a fresh ledger.jsonl with the new line"
for i in 1 2 3 4; do fill > "$LR/$sa/ledger.jsonl.big"; cat "$LR/$sa/ledger.jsonl" >> "$LR/$sa/ledger.jsonl.big"; mv "$LR/$sa/ledger.jsonl.big" "$LR/$sa/ledger.jsonl"
  ev "$A" plan_log id=PROJ-1 task=$i role=tester verdict=pass; done
rot=("$LR/$sa"/ledger.[0-9]*.jsonl)
assert_eq "${#rot[@]}" "2" "only the newest 2 rotated files are kept"
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "1" "the live file holds only the line written after the last rotation"
# a file at the limit is not rotated
reset_root; mkdir -p "$LR/$sa"; head -c 5242880 /dev/zero | tr '\0' 'x' > "$LR/$sa/ledger.jsonl"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
assert_eq "$(ls "$LR/$sa" | tr '\n' ' ')" "ledger.jsonl " "exactly 5 MiB is not over the limit"
# two writers at the threshold lose no generation and no line
reset_root; mkdir -p "$LR/$sa"; fill > "$LR/$sa/ledger.jsonl"
( ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass ) & p1=$!
( ev "$A" plan_log id=PROJ-1 task=2 role=tester verdict=pass ) & p2=$!
wait "$p1" "$p2"
assert_eq "$(cat "$LR/$sa"/ledger*.jsonl | grep -c '"ev":"plan_log"' | tr -d ' ')" "2" "both lines are somewhere"
assert_eq "$(grep -c '^x' "$LR/$sa"/ledger*.jsonl | awk -F: '{s += $2} END {print s}')" "1" "the old generation exists once"

t "20 concurrent writers give 20 whole lines"
reset_root; pids=""
for i in $(seq 1 20); do ( ev "$A" plan_log id=PROJ-$i task=$i role=executor verdict=done ) & pids="$pids $!"; done
wait $pids
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "20" "20 lines"
assert_eq "$(jq -s 'map(select(.v==1 and .ev=="plan_log")) | length' "$LR/$sa/ledger.jsonl")" "20" "every line is a whole event"
assert_eq "$(jq -s 'map(.task) | sort | length' "$LR/$sa/ledger.jsonl")" "20" "20 events"

t "the default root is \$HOME/.asdlc"
H2="$TEST_TMP/home2"; mkdir -p "$H2"
( unset ASDLC_LEDGER_HOME; HOME="$H2"; cd "$A"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass
  [ "$(asdlc_ledger_path)" = "$H2/.asdlc/$sa/ledger.jsonl" ] && echo path-ok ) > "$TEST_TMP/dr.out"
assert_eq "$(cat "$TEST_TMP/dr.out")" "path-ok" "asdlc_ledger_path names it"
assert_eq "$(lines_of "$H2/.asdlc/$sa/ledger.jsonl")" "1" "the event is there"
assert_eq "$(ledger_file "$A")" "$LR/$sa/ledger.jsonl" "with the override set, the override wins"

t "asdlc_ledger_rotated: only the rotated names, oldest first by number, regular files only"
reset_root; mkdir -p "$LR/$sa"
for n in ledger.1000.5.jsonl ledger.200.5.jsonl ledger.200.40.jsonl ledger.200.7.jsonl ledger.9.1.jsonl; do : > "$LR/$sa/$n"; done
for n in ledger.jsonl ledger.1.2.jsonl.bak ledger.x.2.jsonl ledger.1.jsonl ledger.1.2.3.jsonl old.ledger.1.2.jsonl; do : > "$LR/$sa/$n"; done
mkdir "$LR/$sa/ledger.3.3.jsonl"; : > "$TEST_TMP/target"; ln -s "$TEST_TMP/target" "$LR/$sa/ledger.4.4.jsonl"
assert_eq "$(asdlc_ledger_rotated "$LR/$sa" | tr '\n' ' ')" "ledger.9.1.jsonl ledger.200.5.jsonl ledger.200.7.jsonl ledger.200.40.jsonl ledger.1000.5.jsonl " "names only, numeric order, no dir or symlink"
assert_eq "$(asdlc_ledger_rotated "$LR/nope" | wc -l | tr -d ' ')" "0" "a missing dir prints nothing"
asdlc_ledger_rotated "$LR/nope"; assert_eq "$?" "0" "and returns 0"
assert_eq "$(asdlc_ledger_rotated | wc -l | tr -d ' ')" "0" "no argument prints nothing (set -u safe)"

t "prune: keeps exactly the newest 2 rotated files by number; never ledger.jsonl or a name that does not match"
reset_root; mkdir -p "$LR/$sa"
for n in ledger.100.5.jsonl ledger.200.5.jsonl ledger.1000.5.jsonl; do echo "$n" > "$LR/$sa/$n"; done
for n in ledger.1.2.jsonl.bak ledger.x.2.jsonl notes.txt; do echo keep > "$LR/$sa/$n"; done
fill > "$LR/$sa/ledger.jsonl"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
assert_eq "$(asdlc_ledger_rotated "$LR/$sa" | grep -c .)" "2" "two rotated files remain"
[ ! -e "$LR/$sa/ledger.100.5.jsonl" ] && [ ! -e "$LR/$sa/ledger.200.5.jsonl" ] && ok || nok "the two oldest are deleted"
[ -f "$LR/$sa/ledger.1000.5.jsonl" ] && ok || nok "the 1000-epoch file is newer than 200 (numeric, not text, order) and stays"
for n in ledger.1.2.jsonl.bak ledger.x.2.jsonl notes.txt ledger.jsonl; do [ -f "$LR/$sa/$n" ] && ok || nok "$n is never deleted"; done
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "1" "the live file is the new one"
# a symlink named like a rotated file is neither counted nor followed
reset_root; mkdir -p "$LR/$sa"; echo precious > "$TEST_TMP/precious"
ln -s "$TEST_TMP/precious" "$LR/$sa/ledger.5.5.jsonl"
for n in ledger.100.5.jsonl ledger.200.5.jsonl; do echo "$n" > "$LR/$sa/$n"; done
fill > "$LR/$sa/ledger.jsonl"
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
assert_eq "$(cat "$TEST_TMP/precious")" "precious" "a symlink's target is untouched"
[ -L "$LR/$sa/ledger.5.5.jsonl" ] && ok || nok "the symlink itself is left alone"
[ ! -e "$LR/$sa/ledger.100.5.jsonl" ] && [ -f "$LR/$sa/ledger.200.5.jsonl" ] && ok || nok "only the oldest regular rotated file went"

t "asdlc_ledger_state: why the location is unusable"
st() { ( cd "$1"; shift; "$@"; echo "rc=$?" ) 2>&1; }
reset_root
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "ok rc=0 " "a missing root is ok (nothing is created)"
[ ! -e "$LR" ] && ok || nok "state creates nothing"
assert_eq "$(ASDLC_LEDGER=0 st "$A" asdlc_ledger_state | tr '\n' ' ')" "off rc=1 " "off"
assert_eq "$(ASDLC_LEDGER_HOME="" HOME="" st "$A" asdlc_ledger_state | tr '\n' ' ')" "no-home rc=1 " "no home"
assert_eq "$(ASDLC_LEDGER_HOME=relative/x st "$A" asdlc_ledger_state | tr '\n' ' ')" "no-home rc=1 " "a relative override"
assert_eq "$(st "$NG" asdlc_ledger_state | tr '\n' ' ')" "no-repo rc=1 " "not a repository"
mkdir -p "$LR/$sa"
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "ok rc=0 " "an existing slug directory"
rm -rf "$LR"; mkdir -p "$TEST_TMP/realroot"; ln -s "$TEST_TMP/realroot" "$LR"
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "symlink rc=1 " "root is a symlink"
rm -f "$LR"; mkdir -p "$LR"; ln -s "$TEST_TMP/realroot" "$LR/$sa"
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "symlink rc=1 " "slug is a symlink"
rm -rf "$LR"; mkdir -p "$LR"; : > "$LR/$sa"
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "not-dir rc=1 " "slug is a file"
rm -rf "$LR"; : > "$LR"
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "not-dir rc=1 " "root is a file"
rm -f "$LR"; mkdir -p "$LR/$sa/ledger.jsonl"
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "not-file rc=1 " "the live file is a directory"
rm -rf "$LR"; mkdir -p "$LR/$sa"; : > "$TEST_TMP/lt"; ln -s "$TEST_TMP/lt" "$LR/$sa/ledger.jsonl"
assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "symlink rc=1 " "the live file is a symlink"
rm -rf "$LR"; mkdir -p "$LR/$sa"; chmod 500 "$LR/$sa"
if [ -w "$LR/$sa" ]; then echo "  SKIP not-writable (running as a user the mode does not bind)"; else
  assert_eq "$(st "$A" asdlc_ledger_state | tr '\n' ' ')" "not-writable rc=1 " "slug directory is read-only"
fi
chmod 700 "$LR/$sa"

t "the owner check (through the overridable asdlc_ledger__owned seam: a directory owned by someone else cannot be built in a test)"
reset_root; mkdir -p "$LR/$sa"
run bash -c 'cd "$1"; . "$2"; asdlc_ledger__owned() { return 1; }; asdlc_ledger_state; echo "rc=$?"' _ "$A" "$LIB"
assert_eq "$OUT" "not-owned"$'\n'"rc=1" "state reports not-owned"
run bash -c 'cd "$1"; . "$2"; asdlc_ledger__owned() { return 1; }; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; echo "rc=$?"' _ "$A" "$LIB"
assert_eq "$OUT" "rc=0" "a refused write is silent and status 0"
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "0" "no event in a slug directory that is not ours"
reset_root; mkdir -p "$LR"
run bash -c 'cd "$1"; . "$2"; R="$3"; asdlc_ledger__owned() { [ "$1" != "$R" ]; }; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; asdlc_ledger_state' _ "$A" "$LIB" "$LR"
assert_eq "$OUT" "not-owned" "a root that is not ours is refused too"
[ ! -e "$LR/$sa" ] && ok || nok "and no slug directory is created under it"
reset_root
ev "$A" plan_log id=PROJ-1 task=1 role=tester verdict=pass
assert_eq "$(lines_of "$LR/$sa/ledger.jsonl")" "1" "the real test on our own directories passes"

t "stdin: a caller with data on stdin still reads all of it after a ledger call"
reset_root
run bash -c 'cd "$1"; . "$2"; asdlc_ledger plan_log id=PROJ-1 task=1 role=tester verdict=pass; asdlc_ledger bogus_event x=1; cat' _ "$A" "$LIB" <<'EOF2'
line one
line two
EOF2
assert_eq "$OUT" "line one"$'\n'"line two" "both lines are still there"
run bash -c 'cd "$1"; . "$2"; read -r a; asdlc_ledger plan_log id=PROJ-1 task=2 role=tester verdict=pass; read -r b; echo "$a|$b"' _ "$A" "$LIB" <<'EOF2'
first
second
EOF2
assert_eq "$OUT" "first|second" "a read before and after the call sees consecutive lines"

finish
