#!/usr/bin/env bash
# scripts/test-env.sh (write, clear, show) and the TEST_ENV grammar (jira/scripts/lib.sh, reported by
# jira-setup.sh check). Synthetic sessions only, as in test-claims.sh: every call sets its own
# CLAUDE_PID and CLAUDE_CODE_SESSION_ID. Session A is this test shell ($$); session B is a "holder"
# process (a cat blocked on a FIFO, killed by the trap); a dead PID is a finished `true`. The port
# probe is a stub (ASDLC_PORT_PROBE) that reads the busy ports from a file: no listener, no network.
# Both seams need the test opt-in ASDLC_TEST_FIXTURE_CHECK=1 since 1.16.0 (the probe gate, and D6:
# CLAUDE_PID is trusted only as an ancestor or a claude process, and B's holder is neither), so it is
# exported for the whole file; the cases that test the gates unset it.
. "$(dirname "$0")/helpers.sh"
TE="$SHARED/test-env.sh"; PS="$SHARED/plan-state.sh"; SETUP="$S/jira-setup.sh"
# Run the scripts under the bash running this test, so a /bin/bash (3.2) run covers them too.
te_() { "$BASH" "$TE" "$@"; }
ps_() { "$BASH" "$PS" "$@"; }

HOLDERS=()
te_test_cleanup() {
  local p
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do wait "$p" 2>/dev/null; done
  cleanup
}
trap te_test_cleanup EXIT

SID_A="aaaa1111-test-session-a"; SID_B="bbbb2222-test-session-b"
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A"
unset ASDLC_SESSION_COMM ASDLC_PORT_PROBE

# Outside every sandbox repo: the probe stub, its busy list and its call log, FIFO, link targets.
TOOLS="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$TOOLS")
mkfifo "$TOOLS/hold"
new_holder() { cat "$TOOLS/hold" >/dev/null 2>&1 & HOLDERS+=($!); HOLDER=$!; }
new_holder; PID_B="$HOLDER"
DEAD="$(dead_pid)"   # helpers.sh: a PID the kernel never hands out
cat > "$TOOLS/probe" <<'EOF'
#!/bin/sh
# A port is in use when it is listed in busy. Every call is logged. The port race (1.15.0): when
# the file race holds "<owner file> <port>" and this call asks about <port>, the port is appended
# to that owner record (another build recording it at the same moment), once.
d="$(dirname "$0")"
echo "$1" >> "$d/probe.log"
if [ -f "$d/race" ]; then
  read -r f p < "$d/race"
  if [ "$p" = "$1" ]; then rm -f "$d/race"; printf 'port: %s\n' "$p" >> "$f"; fi
fi
grep -qx "$1" "$d/busy" 2>/dev/null
EOF
chmod +x "$TOOLS/probe"; : > "$TOOLS/busy"
export ASDLC_PORT_PROBE="$TOOLS/probe" ASDLC_TEST_FIXTURE_CHECK=1

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }

body() { printf '# %s: plan\n\n## Changes\n### Task 1\n1. do it\n' "$1"; }
mk() { body "$1" > "plans/$1.plan.md"; ps_ stamp "plans/$1.plan.md" >/dev/null; }
rec() { awk -v k="$2:" '$1 == k {sub(/^[^:]*: /, ""); print; exit}' "plans/$1/.run.lock/owner"; }
rec_set() {  # <ID> <key> <value>
  K="$2:" V="$3" awk '$1 == ENVIRON["K"] {print ENVIRON["K"] " " ENVIRON["V"]; next} {print}' \
    "plans/$1/.run.lock/owner" > "$TOOLS/rec.tmp" && mv "$TOOLS/rec.tmp" "plans/$1/.run.lock/owner"
}
rec_add() { printf '%s\n' "$2" >> "plans/$1/.run.lock/owner"; }   # <ID> <line>
rec_del() {  # <ID> <key>: drop a key, e.g. key and tree, to get a 1.14 record
  K="$2:" awk '$1 != ENVIRON["K"]' "plans/$1/.run.lock/owner" > "$TOOLS/rec.tmp" && mv "$TOOLS/rec.tmp" "plans/$1/.run.lock/owner"
}
rec_drop_ports() { grep -v 'port' "plans/$1/.run.lock/owner" > "$TOOLS/rec.tmp"; mv "$TOOLS/rec.tmp" "plans/$1/.run.lock/owner"; }
hport() { echo $((8100 + $(printf '%s' "$1" | cksum | awk '{print $1}') % 800)); }   # the start port
nextp() { echo $((8100 + ($1 - 8100 + 1) % 800)); }
rec_save() { cp "plans/$1/.run.lock/owner" "$TOOLS/$1.owner.saved"; }      # <ID>
rec_restore() { cp "$TOOLS/$1.owner.saved" "plans/$1/.run.lock/owner"; }  # <ID>
# Another machine: both the machine id and the host name differ (D5 judges by machine id when both
# sides have one of the same kind, else by host name), so the claim is other-host on any reader. A
# record with no machine_h line gains one (1.16.0: the hashed id; the raw machine is no longer written).
rec_other_host() {  # <ID>
  rec_set "$1" host other-host.example
  if grep -q '^machine_h: ' "plans/$1/.run.lock/owner"; then rec_set "$1" machine_h 0123456789abcdef0123456789abcdef
  else rec_add "$1" "machine_h: 0123456789abcdef0123456789abcdef"; fi
}
ENVF=".asdlc/test.env"
excl_count() { grep -cx '.asdlc/test.env' "$1" 2>/dev/null || true; }
excl_count_tmp() { grep -cxF '.asdlc/.test.env.tmp.*' "$1" 2>/dev/null || true; }
mode_of() { ls -l "$1" | cut -c1-10; }
chk() { ( . "$S/lib.sh"; asdlc_test_env_check "$1" ); }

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

t "port: another build claim's port is skipped, then a port in use"
mk E3; as_a ps_ claim E3 build >/dev/null
P3="$(hport E3)"
mk E9; as_b ps_ claim E9 build >/dev/null; rec_add E9 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$P3")" "a live claim's port is skipped"
echo "$(nextp "$P3")" > "$TOOLS/busy"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$(nextp "$P3")")" "then a busy port"
assert_contains "$(cat "$TOOLS/probe.log")" "$(nextp "$P3")" "the probe was asked"
: > "$TOOLS/busy"
rec_save E9; rec_other_host E9
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$P3")" "another host's claim's port is skipped"
rec_restore E9; rec_set E9 pid "$DEAD"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "a dead claim's port is free"
rec_set E9 pid "$PID_B"; rec_drop_ports E9
# A bad port line: a malformed port is ignored (1.15.0: the record still reads, as B's live build,
# with no port), a line without ": " makes the record unreadable (unknown); either way no port counts.
for l in "port: $P3 " "port:$P3" " port: $P3" "port: ${P3}x" "port: 0$P3" "port: 123456" "xport: $P3"; do
  rec_drop_ports E9; rec_add E9 "$l"
  run as_a te_ write E3; assert_eq "$CODE/$(sed -n 's/^port: //p' <<<"$OUT")" "0/$P3" "a malformed port line counts for nothing: [$l]"
done
rec_drop_ports E9; rec_add E9 "port: $P3"; rec_add E9 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "two port lines: the port is ignored (1.15.0), nothing counts"
assert_eq "$(as_b ps_ claimed E9)" "mine" "and the record still reads (1.15.0)"
rec_drop_ports E9; rec_add E9 "port: 80"; rec_add E9 "future_key: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "an unknown key is ignored; port 80 is outside the range"
assert_eq "$(as_b ps_ claimed E9)" "mine" "that record still parses"
rec_drop_ports E9
mk E4; as_a ps_ claim E4 build >/dev/null; rec_add E4 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$(nextp "$P3")" "this session's claim on another plan counts"
rec_drop_ports E4; rec_drop_ports E3; rec_add E3 "port: $P3"
run as_a te_ write E3; assert_eq "$(sed -n 's/^port: //p' <<<"$OUT")" "$P3" "the plan's own record does not block its port"
rec_drop_ports E3

t "port: all 800 ports taken by other claims or busy -> exit 2, nothing changed"
# Three ports recorded in live build claims (B's E9, A's own E4, and P1 in A's Ab-12.x since the
# first write) and the other 797 busy: the probe is asked about those 797 only.
cp "$ENVF" "$TOOLS/e3.before"
P4="$(nextp "$P3")"
assert_eq "$(rec Ab-12.x port)" "$P1" "Ab-12.x still records P1"
rec_add E9 "port: $P3"; rec_add E4 "port: $P4"
i=8100; while [ "$i" -le 8899 ]; do
  case " $P1 $P3 $P4 " in *" $i "*) ;; *) echo "$i" ;; esac; i=$((i + 1))
done > "$TOOLS/busy"
: > "$TOOLS/probe.log"
run as_a te_ write E3
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "no free port"
assert_eq "$(sort "$TOOLS/probe.log")" "$(sort "$TOOLS/busy")" "the probe is asked about every port no claim holds, once"
assert_eq "$(grep -cx -e "$P1" -e "$P3" -e "$P4" "$TOOLS/probe.log")" "0" "and never about a claimed one"
cmp -s "$ENVF" "$TOOLS/e3.before" && ok || nok "the file changed"
: > "$TOOLS/busy"; rec_drop_ports E9; rec_drop_ports E4
run as_a te_ write E3; assert_eq "$CODE/$(sed -n 's/^port: //p' <<<"$OUT")" "0/$P3" "free again"

t "a probe that is not an executable file is ignored"
chmod -x "$TOOLS/probe"; : > "$TOOLS/probe.log"
run as_a te_ write E3
assert_eq "$CODE" "0" "exit"; assert_contains "$ERR" "ASDLC_PORT_PROBE is not an executable file"
assert_eq "$(cat "$TOOLS/probe.log")" "" "the stub was not run"
chmod +x "$TOOLS/probe"

t "the probe seam is honoured only with ASDLC_TEST_FIXTURE_CHECK=1 (1.16.0)"
: > "$TOOLS/probe.log"
run as_a env -u ASDLC_TEST_FIXTURE_CHECK "$BASH" "$TE" write E3
assert_eq "$CODE" "0" "exit"
assert_contains "$ERR" "ASDLC_PORT_PROBE is a test seam, honoured only with ASDLC_TEST_FIXTURE_CHECK=1" "a warning says so"
assert_eq "$(cat "$TOOLS/probe.log")" "" "the stub was not run: the built-in probe was"
: > "$TOOLS/probe.log"
run as_a te_ write E3; assert_eq "$CODE" "0" "with the opt-in"
assert_not_contains "$ERR" "test seam" "no warning"
[ -s "$TOOLS/probe.log" ] && ok || nok "the stub was run with the opt-in"
run as_a env -u ASDLC_TEST_FIXTURE_CHECK "$BASH" "$TE" show
assert_eq "$CODE/$ERR" "0/" "show: no probe warning (run-state.sh reads clear's combined output)"
run as_a env -u ASDLC_TEST_FIXTURE_CHECK "$BASH" "$TE" clear
assert_eq "$CODE/$ERR" "0/" "clear: no probe warning either"
assert_contains "$OUT" "cleared " "clear's output starts with cleared"
run as_a te_ write E3; assert_eq "$CODE" "0" "written again"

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
