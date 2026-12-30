#!/usr/bin/env bash
# scripts/ledger.sh: digest, check and path, on hand-written ledgers (the writer is not used; test-ledger.sh covers it).
# Offline; every repo is a scratch repo of this file; the ledger root is helpers.sh's ASDLC_LEDGER_HOME. No sleeps.
. "$(dirname "$0")/helpers.sh"
LG="$SHARED/ledger.sh"
. "$SHARED/ledger-lib.sh"
command -v jq >/dev/null 2>&1 || { echo "test-ledger-digest.sh: jq is required"; exit 2; }
unset ASDLC_LEDGER ASDLC_LEDGER_NESTED
LR="$ASDLC_LEDGER_HOME"

REPO="$TEST_TMP/repo"; mkdir -p "$REPO"
git -C "$REPO" init -q . && git -C "$REPO" remote add origin https://example.test/Org/Digest.git
git -C "$REPO" commit -q --allow-empty -m first
LD="$(cd "$REPO" && asdlc_ledger_path)"; LD="${LD%/ledger.jsonl}"
mkdir -p "$LD"
# lg <args...>: ledger.sh from inside the repo with the same bash as this test
lg() { run bash -c 'cd "$1"; shift; exec "$BASH" "$@"' _ "$REPO" "$LG" "$@"; }
# E <day> <time> <ev> [json fragments]: one valid line; a fragment is ,"key":value
E() { printf '{"v":1,"at":"%sT%sZ","ev":"%s","plugin":"1.28.0"%s}\n' "$1" "$2" "$3" "${4-}"; }
K="DEMO-1"; PID="$(asdlc_ledger_id my-prd)"   # a ticket key, and a hashed (non-key) id
case "$PID" in p-????????????) ok ;; *) nok "asdlc_ledger_id: $PID" ;; esac
assert_eq "$(asdlc_ledger_id "$K")" "$K" "a key is stored as is"
assert_eq "$(asdlc_ledger_id "$K-s2")" "$K-s2" "a slice key is stored as is"
assert_eq "$(asdlc_ledger_id "bad id" || echo refused)" "refused" "an id with a space is refused"

D1=2026-12-01; D2=2026-12-02
fixture() {
  E $D1 10:00:00 impact_scan ",\"id\":\"$K\",\"pass\":1,\"terms\":4"
  E $D1 10:05:00 impact_scan ",\"id\":\"$K\",\"pass\":2,\"terms\":4"
  E $D1 10:10:00 plan_stamp ",\"id\":\"$K\",\"sha\":\"0123456789abcdef\",\"tasks\":4,\"slices\":2"      # planning 10
  E $D1 11:10:00 plan_status ",\"id\":\"$K\",\"from\":\"approved\",\"to\":\"executing\""               # stamp to execute 60
  E $D1 11:20:00 plan_log ",\"id\":\"$K\",\"task\":1,\"role\":\"executor\",\"verdict\":\"done\""
  E $D1 11:25:00 plan_log ",\"id\":\"$K\",\"task\":1,\"role\":\"review\",\"verdict\":\"approved\""
  E $D1 11:40:00 plan_log ",\"id\":\"$K\",\"task\":1,\"role\":\"test\",\"verdict\":\"pass\""         # build 30 (from the executing at 11:10: the clock runs through the executor and review lines)
  E $D1 11:50:00 plan_log ",\"id\":\"$K\",\"task\":2,\"role\":\"executor\",\"verdict\":\"blocked\""
  E $D1 12:00:00 plan_log ",\"id\":\"$K\",\"task\":2,\"role\":\"review\",\"verdict\":\"changes_requested\""
  E $D1 12:10:00 plan_log ",\"id\":\"$K\",\"task\":2,\"role\":\"test\",\"verdict\":\"fail\""
  E $D1 12:20:00 plan_log ",\"id\":\"$K\",\"task\":2,\"role\":\"test\",\"verdict\":\"pass\""         # build 40 (from the previous test pass at 11:40, not from the review line)
  E $D1 12:30:00 plan_status ",\"id\":\"$K\",\"from\":\"executing\",\"to\":\"approved\""              # a crash reset
  E $D1 13:00:00 plan_status ",\"id\":\"$K\",\"from\":\"approved\",\"to\":\"executing\""
  E $D1 13:09:00 plan_log ",\"id\":\"$K\",\"task\":3,\"role\":\"test\",\"verdict\":\"pass\""         # build 9 (the clock reset at 13:00)
  E $D1 13:10:00 review_mode ",\"id\":\"$K\",\"mode\":\"council\",\"files\":12,\"lines\":300"
  E $D1 13:30:00 review_tier ",\"id\":\"$K\",\"tier\":\"high\",\"rows\":3,\"exit\":0"
  E $D1 13:40:00 plan_status ",\"id\":\"$K\",\"from\":\"executing\",\"to\":\"waiting\""              # AI review 30 (ends in waiting)
  E $D1 13:45:00 ticket_check ",\"id\":\"$K\",\"result\":\"fresh\",\"source\":\"rest\""
  E $D1 13:46:00 ticket_check ",\"id\":\"$K\",\"result\":\"stale\",\"source\":\"rest\""
  E $D1 13:50:00 review_queue ",\"waiting\":0,\"building\":1,\"max\":2,\"full\":0"
  E $D1 13:51:00 review_queue ",\"waiting\":1,\"building\":2,\"max\":2,\"full\":1"
  E $D1 14:00:00 impact_scan ",\"id\":\"$K\",\"pass\":1,\"terms\":5"                                  # a re-plan: pass resets
  E $D1 14:05:00 impact_scan ",\"id\":\"$K\",\"pass\":2,\"terms\":5"
  E $D1 14:12:00 plan_stamp ",\"id\":\"$K\",\"sha\":\"fedcba9876543210\",\"tasks\":2"                  # planning 12
  E $D1 14:40:00 plan_status ",\"id\":\"$K\",\"from\":\"approved\",\"to\":\"executing\""               # stamp to execute 28
  E $D1 14:46:00 plan_log ",\"id\":\"$K\",\"task\":4,\"role\":\"test\",\"verdict\":\"pass\""         # build 6
  E $D1 14:50:00 review_mode ",\"id\":\"$K-s1\",\"mode\":\"single\""
  E $D1 15:00:00 review_tier ",\"id\":\"$K\",\"tier\":\"normal\",\"rows\":1,\"exit\":0"
  E $D1 15:14:00 plan_status ",\"id\":\"$K\",\"from\":\"executing\",\"to\":\"done\""                  # AI review 24 (slice id joined)
  E $D2 09:00:00 impact_scan ",\"id\":\"$PID\",\"pass\":1"
  E $D2 09:30:00 plan_stamp ",\"id\":\"$PID\",\"tasks\":1"                                           # planning 30
  E $D2 09:40:00 plan_log ",\"id\":\"$PID\",\"task\":1,\"role\":\"executor\",\"verdict\":\"blocked\""
  E $D2 09:50:00 review_tier ",\"id\":\"$PID\",\"tier\":\"high\",\"rows\":0,\"warnings\":1,\"exit\":3"
  E $D2 09:55:00 ticket_check ",\"id\":\"$PID\",\"result\":\"unchecked\""
  E $D2 09:56:00 review_queue ",\"waiting\":0,\"building\":0,\"max\":2,\"full\":0"
}
bad_lines() {
  printf '%s\n' 'not json at all' '' '{"v":2,"at":"2026-12-01T10:00:00Z","ev":"impact_scan","plugin":"x","id":"DEMO-1"}' \
    '{"v":1,"at":"2026-12-01T10:00:00Z","ev":"mystery","plugin":"x"}' \
    '{"v":1,"at":"2026-12-01T10:00:00Z","ev":"plan_log","plugin":"x","id":"DEMO-1","task":1,"role":"test"}' \
    '{"v":1,"at":"yesterday","ev":"impact_scan","plugin":"x","id":"DEMO-1"}' \
    '{"v":1,"at":"2026-12-01T10:00:00Z","ev":"impact_scan","plugin":"x","id":"DEMO-1","pass":"1"}' \
    '{"v":1,"at":"2026-12-01T10:00:00Z","ev":"impact_scan","plugin":"x","id":"DEMO-1","pa'
}

t "digest: no ledger yet"
rm -rf "$LD"; mkdir -p "$LD"
lg digest; assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "no ledger found" "message"

t "digest: the phases and counts of a hand-written ledger (re-plan, a crash reset, a review ending in waiting, slice ids)"
fixture > "$LD/ledger.jsonl"
lg digest
assert_eq "$CODE" "0" "exit"; assert_eq "$ERR" "" "stderr"
assert_contains "$OUT" "ledger digest: 35 event(s)" "event count"
assert_not_contains "$OUT" "invalid" "no skipped lines"
OVER="${OUT#*overall}"; IDK="${OUT#*id $K}"; IDK="${IDK%%id $PID*}"
assert_contains "$IDK" "planning: n=2 median=11.0 min" "planning: pass reset, last pass=1 before each stamp"
assert_contains "$IDK" "stamp to execute: n=2 median=44.0 min" "stamp to execute"
assert_contains "$IDK" "task build: n=4 median=19.5 min" "task build (previous test pass or executing, whichever is later)"
assert_contains "$IDK" "AI review: n=2 median=27.0 min" "AI review (waiting and done; -s1 joined)"
assert_contains "$IDK" "executor blocked: 1" "executor blocked"
assert_contains "$IDK" "review changes_requested: 1" "review changes_requested"
assert_contains "$IDK" "test fail: 1" "test fail"
assert_contains "$IDK" "normal: 1" "the last review_tier of the id wins"
assert_not_contains "$IDK" "high: " "an earlier tier is replaced"
assert_contains "$IDK" "council: 1" "review mode council"
assert_contains "$IDK" "single: 1" "review mode single"
assert_contains "$IDK" "fresh: 1" "ticket check fresh"
assert_contains "$OVER" "(2 id(s))" "two ids overall"
assert_contains "$OVER" "planning: n=3 median=12.0 min" "overall planning (10, 12, 30)"
assert_contains "$OVER" "stamp to execute: n=2 median=44.0 min" "overall stamp to execute (the second id never executed)"
assert_contains "$OVER" "task build: n=4 median=19.5 min" "overall task build (6, 9, 30, 40)"
assert_contains "$OVER" "AI review: n=2 median=27.0 min" "overall AI review"
assert_contains "$OVER" "executor blocked: 2" "overall executor blocked"
assert_contains "$OVER" "high: 1" "overall tier mix: the other id's high"
assert_contains "$OVER" "3 invocation(s), 1 full" "queue invocations and full"
assert_contains "$OVER" "unchecked: 1" "ticket check unchecked"
assert_contains "$OUT" "id $PID" "the hashed id is listed by its hash"
assert_not_contains "$OUT" "my-prd" "the PRD name is not in the output"
assert_not_contains "$OUT" "example.test" "no repository name in the output"
FIRST="$OUT"

t "digest: a re-stamp without a new scan, and two stamps before one executing"
cat > "$LD/ledger.jsonl" <<LEDGER
$(E $D1 10:00:00 impact_scan ",\"id\":\"$K\",\"pass\":1")
$(E $D1 10:10:00 plan_stamp ",\"id\":\"$K\"")
$(E $D1 10:30:00 plan_stamp ",\"id\":\"$K\"")
$(E $D1 11:00:00 plan_status ",\"id\":\"$K\",\"to\":\"executing\"")
LEDGER
lg digest
assert_contains "$OUT" "planning: n=1 median=10.0 min" "the re-stamp has no scan after the first stamp: no sample"
assert_contains "$OUT" "stamp to execute: n=1 median=30.0 min" "only the latest stamp pairs with the executing"
assert_not_contains "$OUT" "median=60.0" "the superseded stamp gets no sample"

t "digest: task build spans the executor, review and test lines of a task (executing 10:30, test pass 10:50)"
cat > "$LD/ledger.jsonl" <<LEDGER
$(E $D1 10:30:00 plan_status ",\"id\":\"$K\",\"to\":\"executing\"")
$(E $D1 10:40:00 plan_log ",\"id\":\"$K\",\"task\":1,\"role\":\"executor\",\"verdict\":\"done\"")
$(E $D1 10:41:00 plan_log ",\"id\":\"$K\",\"task\":1,\"role\":\"review\",\"verdict\":\"approved\"")
$(E $D1 10:50:00 plan_log ",\"id\":\"$K\",\"task\":1,\"role\":\"test\",\"verdict\":\"pass\"")
LEDGER
lg digest
assert_contains "$OUT" "task build: n=1 median=20.0 min" "20 minutes, not the 9 of the tester step"

t "digest: a tampered word with control bytes is shown as ? and counted"
{ E $D1 10:00:00 impact_scan ",\"id\":\"$K\",\"pass\":1"
  printf '{"v":1,"at":"%sT10:05:00Z","ev":"plan_log","plugin":"x","id":"%s","task":1,"role":"\\u001b]0;pwn\\u0007x","verdict":"done"}\n' "$D1" "$K"
  printf '{"v":1,"at":"%sT10:06:00Z","ev":"review_mode","plugin":"x","id":"%s","mode":"a b"}\n' "$D1" "$K"
  printf '{"v":1,"at":"%sT10:07:00Z","ev":"plan_stamp","plugin":"x","id":"%s\\nESC"}\n' "$D1" "$K"; } > "$LD/ledger.jsonl"
lg digest
assert_eq "$CODE" "0" "exit"
case "$OUT" in *$'\033'*|*$'\007'*) nok "a control byte reached the output" ;; *) ok ;; esac
assert_contains "$OUT" "? done: 1" "the bad role is shown as ?"
assert_contains "$OUT" "?: 1" "the bad mode is shown as ?"
assert_contains "$OUT" "2 invalid value(s) shown as ?" "counted"
assert_contains "$OUT" "1 invalid line(s) skipped" "an id with a newline in it is a skipped line"

t "digest: a rotated file without a trailing newline does not merge with the next file"
fixture | sed -n 1,3p > "$LD/ledger.1700000000.111.jsonl"
printf '%s' "$(fixture | sed -n 4p)" >> "$LD/ledger.1700000000.111.jsonl"   # no final newline
fixture | sed -n '5,$p' > "$LD/ledger.jsonl"
lg digest; assert_eq "$OUT" "$FIRST" "all 35 events, none merged or lost"
rm -f "$LD/ledger.1700000000.111.jsonl"

t "digest: corrupt and invalid lines are skipped and counted"
{ bad_lines | sed -n 1,3p; fixture; bad_lines | sed -n 4,8p; } > "$LD/ledger.jsonl"
lg digest
assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "ledger digest: 35 event(s), 7 invalid line(s) skipped" "7 invalid non-blank lines"
assert_eq "${OUT#*$'\n'}" "${FIRST#*$'\n'}" "the rest of the digest is unchanged"

t "digest: rotated files are read (a symlinked or odd-named one is not)"
fixture | sed -n 1,20p > "$LD/ledger.1700000000.111.jsonl"
fixture | sed -n '21,$p' > "$LD/ledger.jsonl"
printf '%s\n' "$(E $D1 08:00:00 impact_scan ",\"id\":\"OTHER-9\",\"pass\":1")" > "$TEST_TMP/outside.jsonl"
ln -s "$TEST_TMP/outside.jsonl" "$LD/ledger.1700000001.222.jsonl"
cp "$TEST_TMP/outside.jsonl" "$LD/ledger.backup.jsonl"
lg digest; assert_eq "$OUT" "$FIRST" "same digest from a rotated file plus the live one"
rm -f "$LD/ledger.1700000000.111.jsonl" "$LD/ledger.1700000001.222.jsonl" "$LD/ledger.backup.jsonl"

t "digest: --id (a key, a slice key and a hashed id) and --since"
fixture > "$LD/ledger.jsonl"
lg digest --id "$K"; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "for id $K" "header"; assert_contains "$OUT" "AI review: n=2 median=27.0 min" "phases of the id"
assert_not_contains "$OUT" "overall" "no overall block for --id"; assert_not_contains "$OUT" "p-" "the other id is not listed"
KEYOUT="$OUT"
lg digest --id "$K-s1"; assert_eq "$OUT" "${KEYOUT/for id $K/for id $K}" "a slice key selects the same id"
lg digest --id my-prd; assert_eq "$CODE" "0" "exit (hashed)"
assert_contains "$OUT" "id $PID" "the non-key id is hashed like the writer"; assert_contains "$OUT" "planning: n=1 median=30.0 min" "its planning"
assert_not_contains "$OUT" "DEMO-1" "only that id"
lg digest --id NOPE-1; assert_eq "$CODE" "0" "exit (unknown id)"; assert_contains "$OUT" "0 event(s)" "nothing for an unknown id"
lg digest --since 2026-12-02; assert_eq "$CODE" "0" "exit (since)"
assert_contains "$OUT" "6 event(s) since 2026-12-02" "events on or after the day"; assert_not_contains "$OUT" "id $K" "the earlier id is out"
assert_contains "$OUT" "1 invocation(s), 0 full" "queue calls are filtered too"
lg digest --since 2026-12-01 --id "$K"; assert_eq "$CODE" "0" "both options, any order"
assert_contains "$OUT" "27 event(s) since 2026-12-01 for id $K" "both filters"
lg digest --since 2027-01-01; assert_contains "$OUT" "0 event(s)" "a later day: nothing"

t "digest and the CLI: usage errors exit 2"
lg; assert_eq "$CODE" "2" "no command"
lg frob; assert_eq "$CODE" "2" "unknown command"
lg digest --bogus; assert_eq "$CODE" "2" "unknown option"
lg digest --id; assert_eq "$CODE" "2" "--id without a value"
lg digest --id "a b"; assert_eq "$CODE" "2" "--id not usable"
lg digest --since 2026-13-01; assert_eq "$CODE" "2" "--since bad month"
lg digest --since tomorrow; assert_eq "$CODE" "2" "--since not a date"
lg digest --since 2026-12-01 --since 2026-12-02; assert_eq "$CODE" "2" "--since twice"
lg check x; assert_eq "$CODE" "2" "check takes nothing"
lg path x; assert_eq "$CODE" "2" "path takes nothing"
mkdir -p "$TEST_TMP/nojq"
run bash -c 'cd "$1"; PATH="$2" exec "$BASH" "$3" digest' _ "$REPO" "$TEST_TMP/nojq" "$LG"
assert_eq "$CODE" "2" "without jq"; assert_contains "$ERR" "jq" "says why"

t "path"
lg path; assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" "$LD/ledger.jsonl" "the file path"
ASDLC_LEDGER=0 lg path; assert_eq "$CODE" "1" "off: exit 1"; assert_eq "$OUT" "" "off: no path on stdout"
NOGIT="$TEST_TMP/nogit"; mkdir -p "$NOGIT"
run bash -c 'cd "$1"; exec "$BASH" "$2" path' _ "$NOGIT" "$LG"; assert_eq "$CODE" "1" "outside a repo: exit 1"
run bash -c 'cd "$1"; exec "$BASH" "$2" digest' _ "$NOGIT" "$LG"; assert_eq "$CODE" "1" "digest outside a repo: exit 1"

t "check: off, ok and each way to be broken"
ASDLC_LEDGER=0 lg check; assert_eq "$CODE" "0" "off: exit 0"; assert_contains "$OUT" "off" "off"
lg check; assert_eq "$CODE" "0" "ok: exit 0"; assert_eq "$OUT" "ledger: ok - 35 line(s) in 1 file(s)" "line and file count"
cp "$LD/ledger.jsonl" "$LD/ledger.1700000000.111.jsonl"
lg check; assert_eq "$OUT" "ledger: ok - 70 line(s) in 2 file(s)" "a rotated file counts"
rm -f "$LD/ledger.1700000000.111.jsonl"
mv "$LD/ledger.jsonl" "$TEST_TMP/real.jsonl"; ln -s "$TEST_TMP/real.jsonl" "$LD/ledger.jsonl"
lg check; assert_eq "$CODE" "1" "symlinked file: exit 1"; assert_contains "$OUT" "symlink" "says symlink"
lg digest; assert_contains "$OUT" "no ledger found" "digest does not follow a symlinked file"
rm -f "$LD/ledger.jsonl"; mkdir "$LD/ledger.jsonl"
lg check; assert_eq "$CODE" "1" "directory in place of the file: exit 1"; assert_contains "$OUT" "not a regular file" "says so"
rmdir "$LD/ledger.jsonl"; mv "$TEST_TMP/real.jsonl" "$LD/ledger.jsonl"
if [ "$(id -u)" != 0 ]; then
  chmod 500 "$LD"; lg check; chmod 700 "$LD"
  assert_eq "$CODE" "1" "read-only directory: exit 1"; assert_contains "$OUT" "not writable" "says so"
  chmod 400 "$LD/ledger.jsonl"; lg check; chmod 600 "$LD/ledger.jsonl"
  assert_eq "$CODE" "1" "read-only file: exit 1"
fi
SL="${LD##*/}"; mv "$LD" "$TEST_TMP/moved"; ln -s "$TEST_TMP/moved" "$LD"
lg check; assert_eq "$CODE" "1" "symlinked repository directory: exit 1"; assert_contains "$OUT" "symlink" "says symlink"
lg digest; assert_eq "$CODE" "1" "digest refuses it too"
rm -f "$LD"; mv "$TEST_TMP/moved" "$LD"
rm -rf "$LD"
lg check; assert_eq "$CODE" "0" "no ledger yet: ok"; assert_eq "$OUT" "ledger: ok - 0 line(s) in 0 file(s)" "empty counts"
run bash -c 'cd "$1"; exec "$BASH" "$2" check' _ "$NOGIT" "$LG"; assert_eq "$CODE" "1" "outside a repo: exit 1"
mkdir -p "$TEST_TMP/rootfile"; : > "$TEST_TMP/rootfile/x"
ASDLC_LEDGER_HOME="$TEST_TMP/rootfile/x" lg check; assert_eq "$CODE" "1" "a root that is a file: exit 1"
ASDLC_LEDGER_HOME="relative" lg check; assert_eq "$CODE" "1" "a relative root: exit 1"
[ -z "$(ls -A "$LR" 2>/dev/null)" ] && ok || nok "check and digest created something under the ledger root"

finish
