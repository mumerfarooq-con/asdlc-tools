#!/usr/bin/env bash
# pr-description.sh: the PR description jira-run opens a PR with (W-2). Offline: plan + Progress log +
# a git diff summary. Synthetic fixtures only.
. "$(dirname "$0")/helpers.sh"
PS="$SHARED/plan-state.sh"; PD="$S/pr-description.sh"; BR="$S/bb-open-pr.sh"
HEADS="$(printf '## Why\n## What changed\n## How it was tested\n## Review')"

# A complete plan that validates (the shape test-slices.sh builds). TPAD is added to every task title,
# GOAL is the Goal text, EXTRA is one extra line placed in the approved part (under Tests).
mkplan() {  # <KEY> <ntasks> <slices block or "">
  local k="$1" n="$2" blk="$3" i
  {
    printf '# %s: plan\n\n## Goal\n%s\n\n## Context used\n- Ticket sections: all\n\n' "$k" "${GOAL:-Do the thing.}"
    printf '## What else uses this\n| Usage | What it does | Verdict | Why |\n|---|---|---|---|\n| a.py:1 | reads it | fine | read only |\n\n'
    printf '## Must still work\n- As a user, when I log in, I still can.\n\n## Changes\n'
    for i in $(seq 1 "$n"); do printf '### Task %s: step %s%s\n- Goal: do step %s\n\n' "$i" "$i" "${TPAD:-}" "$i"; done
    if [ -n "$blk" ]; then printf '## PR slices\n| Slice | Tasks | Why separate |\n|---|---|---|\n%s\n\n' "$blk"; fi
    printf '## Tests\n- a test\n%s\n\n## Risk\nLow.\n\n## Open questions\nNone\n\n## Critic notes\n| # | Severity | Finding | Evidence | Planner response |\n|---|---|---|---|---|\n| 1 | note | none | n/a | n/a |\n' "${EXTRA:-}"
  } > "plans/$k.plan.md"
}
stamped() { mkplan "$@"; "$PS" stamp "plans/$1.plan.md" >/dev/null; }
lg() { "$PS" log "$@" >/dev/null; }   # <plan> <task> <ROLE> <VERDICT> <note>
ROWS3='| 1 | 1 | migration |
| 2 | 2 | behaviour |
| 3 | 3 | follow-up |'

# A sandbox with one commit on main and a feature branch with a change; plans/ exists.
gsandbox() {
  sandbox; mkdir plans
  printf 'a\n' > a.txt; git add a.txt; git commit -qm init
  git checkout -qb feature/PROJ-1-x
  printf 'b\n' >> a.txt; printf 'c\n' > b.txt; git add a.txt b.txt; git commit -qm change
}
F=plans/PROJ-1/pr-description.md
SHAPE='^pr-description: plans/PROJ-1/pr-description.md bytes=[0-9]+ tasks=[0-9]+ tests=[0-9]+$'

t "one slice: headings in order, ticket link, shortstat, one stdout line"
gsandbox; stamped PROJ-1 2 ""
lg plans/PROJ-1.plan.md 1 TEST PASS "unit tests green"
lg plans/PROJ-1.plan.md 2 TEST PASS "e2e green"
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; [[ $OUT =~ $SHAPE ]] && ok || nok "stdout shape: $OUT"
assert_eq "$ERR" "" "stderr"
assert_contains "$OUT" "tasks=2 tests=2" "counts"
assert_eq "$(grep -c '' <<<"$OUT")" "1" "one line"
assert_file "$F"
assert_eq "$(head -n1 "$F")" "PROJ-1: https://example.atlassian.net/browse/PROJ-1" "ticket link"
assert_eq "$(grep '^## ' "$F")" "$HEADS" "headings, once each, in order"
assert_contains "$(cat "$F")" "Do the thing." "Goal under Why"
assert_contains "$(cat "$F")" "- Task 1: step 1" "task title"
assert_contains "$(cat "$F")" "- Task 2: step 2" "task title 2"
assert_contains "$(cat "$F")" "2 files changed, 2 insertions(+)" "shortstat"
assert_contains "$(cat "$F")" "- Task 1: unit tests green" "tested note 1"
assert_contains "$(cat "$F")" "- Task 2: e2e green" "tested note 2"
assert_contains "$(cat "$F")" "A human review is still required." "review paragraph"
assert_eq "$(tail -n1 "$F")" "Opened by /asdlc:jira-run." "footer"
assert_not_contains "$(cat "$F")" "Slice " "no slice line for one slice"
assert_eq "$(wc -c < "$F" | tr -d ' ')" "$(printf '%s' "$OUT" | sed 's/.*bytes=\([0-9]*\).*/\1/')" "bytes= is the file size"

t "a sliced plan lists only this slice's tasks"
gsandbox; stamped PROJ-3 3 "$ROWS3"
sed '1,/^-->/s/^slice: .*/slice: 2/' plans/PROJ-3.plan.md > plans/t && mv plans/t plans/PROJ-3.plan.md
lg plans/PROJ-3.plan.md 1 TEST PASS "note-one"; lg plans/PROJ-3.plan.md 2 TEST PASS "note-two"; lg plans/PROJ-3.plan.md 3 TEST PASS "note-three"
run "$PD" plans/PROJ-3.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "tasks=1 tests=1" "one task"
c="$(cat plans/PROJ-3/pr-description.md)"
assert_contains "$c" "Slice 2 of 3." "slice line"
assert_contains "$c" "- Task 2: step 2" "task 2"; assert_not_contains "$c" "step 1" "no task 1"; assert_not_contains "$c" "step 3" "no task 3"
assert_contains "$c" "note-two" "note 2"; assert_not_contains "$c" "note-one" "no note 1"; assert_not_contains "$c" "note-three" "no note 3"

t "last verdict per task: PASS FAIL PASS, only FAIL, none, PASS then FAIL"
gsandbox; stamped PROJ-1 4 ""
lg plans/PROJ-1.plan.md 1 TEST PASS "first-pass"; lg plans/PROJ-1.plan.md 1 TEST FAIL "broke"; lg plans/PROJ-1.plan.md 1 TEST PASS "second-pass"
lg plans/PROJ-1.plan.md 2 TEST FAIL "only-fail-note"
lg plans/PROJ-1.plan.md 4 TEST PASS "was-good"; lg plans/PROJ-1.plan.md 4 TEST FAIL "now-bad"
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "tasks=4 tests=1" "one task passing"
c="$(cat $F)"
assert_contains "$c" "- Task 1: second-pass" "last PASS note"; assert_not_contains "$c" "first-pass" "not the first"
assert_contains "$c" "- Task 2: last verdict TEST FAIL" "only FAIL"
assert_contains "$c" "- Task 3: no tester verdict logged" "no line"
assert_contains "$c" "- Task 4: last verdict TEST FAIL" "FAIL after PASS is not hidden"; assert_not_contains "$c" "was-good" "the older PASS is not shown"

t "approved-part text that looks like a verdict is not read (Progress part only)"
gsandbox; EXTRA='- Task 1: TEST PASS — fake-approved-note' stamped PROJ-1 1 ""
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; assert_not_contains "$(cat $F)" "fake-approved-note" "not read"
assert_contains "$(cat $F)" "- Task 1: no tester verdict logged" "no verdict"; assert_contains "$OUT" "tests=0" "tests=0"

t "a 5 KB Goal is cut under 1500 bytes and ends with the marker"
gsandbox
GOAL="$(for i in $(seq 1 100); do printf 'Line %03d of the goal, long enough to fill the space up nicely here.\n' "$i"; done)" stamped PROJ-1 1 ""
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"
g="$(awk '/^## Why/ {g=1; next} /^## / {g=0} g' $F | sed '/^$/d')"
[ "$(printf '%s' "$g" | wc -c | tr -d ' ')" -le 1500 ] && ok || nok "goal over 1500 bytes"
assert_eq "$(printf '%s' "$g" | tail -n1)" "…" "ends with the marker"
assert_contains "$g" "Line 001 of the goal" "kept the start"; assert_not_contains "$g" "Line 100" "dropped the end"
t "a multibyte Goal is never cut inside a character"
gsandbox
GOAL="$(for i in $(seq 1 3); do printf '%0.sé' $(seq 1 1000); done)" stamped PROJ-1 1 ""
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"
iconv -f UTF-8 -t UTF-8 "$F" >/dev/null 2>&1 && ok || nok "invalid UTF-8 in the description"
assert_contains "$(cat $F)" "…" "cut with a marker"

t "a secret-shaped Progress note: exit 2, no file, no temp file, nothing of the token printed"
gsandbox; stamped PROJ-1 1 ""
TOK="ghp_$(printf 'a%.0s' $(seq 1 36))"
lg plans/PROJ-1.plan.md 1 TEST PASS "token $TOK here"
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "refused: 1 secret-like string(s)" "message"
assert_not_contains "$OUT$ERR" "ghp_" "no token text"; assert_not_contains "$OUT$ERR" "aaaa" "no token text (body)"
assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "no file and no temp file left"
t "a secret-shaped Goal is refused too"
gsandbox; GOAL="deploy with $TOK please" stamped PROJ-1 1 ""
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "2" "exit"; assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "nothing written"

t "no link: an empty or refused JIRA_BASE_URL, or no config, gives the key alone"
gsandbox; conf_set JIRA_BASE_URL ""; stamped PROJ-1 1 ""
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "empty url: exit"; assert_eq "$(head -n1 $F)" "PROJ-1" "key alone"
conf_set JIRA_BASE_URL "https://jira.example.com"
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "refused host: exit"; assert_eq "$(head -n1 $F)" "PROJ-1" "key alone for a refused host"
rm -f .asdlc/jira.conf
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "no config: exit"; assert_eq "$(head -n1 $F)" "PROJ-1" "key alone without a config"

t "refusals: a symlinked plans/<KEY>, a symlinked target, a bad ref, an unstamped plan, a bad key"
gsandbox; stamped PROJ-1 1 ""; mkdir real; ln -s ../real plans/PROJ-1
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x; assert_eq "$CODE" "2" "symlinked dir"; assert_contains "$ERR" "symlink" "says why"
assert_eq "$(ls -A real)" "" "nothing written through the symlink"
rm plans/PROJ-1; mkdir plans/PROJ-1; : > real/x; ln -s ../../real/x plans/PROJ-1/pr-description.md
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x; assert_eq "$CODE" "2" "symlinked target"
rm plans/PROJ-1/pr-description.md
run "$PD" plans/PROJ-1.plan.md main -x; assert_eq "$CODE" "2" "ref -x"; assert_contains "$ERR" "must not start with '-'" "ref message"
run "$PD" plans/PROJ-1.plan.md -x feature/PROJ-1-x; assert_eq "$CODE" "2" "base -x"
run "$PD" plans/PROJ-1.plan.md main nosuchref; assert_eq "$CODE" "2" "unknown ref"
mkplan PROJ-5 1 ""; run "$PD" plans/PROJ-5.plan.md main feature/PROJ-1-x; assert_eq "$CODE" "2" "no header block"; assert_contains "$ERR" "stamp it first" "says why"
run "$PD" plans/missing.plan.md main feature/PROJ-1-x; assert_eq "$CODE" "2" "no such plan"
stamped PROJ-6 1 ""; sed '1,/^-->/s/^ticket: .*/ticket: not-a-key/' plans/PROJ-6.plan.md > plans/t && mv plans/t plans/PROJ-6.plan.md
run "$PD" plans/PROJ-6.plan.md main feature/PROJ-1-x; assert_eq "$CODE" "2" "bad ticket key"
GOAL="x" stamped PROJ-7 1 ""; sed '/^## Goal/,/^## Context used/{/^## Context used/!d;}' plans/PROJ-7.plan.md > plans/t && mv plans/t plans/PROJ-7.plan.md
run "$PD" plans/PROJ-7.plan.md main feature/PROJ-1-x; assert_eq "$CODE" "2" "no Goal"

t "plan-lib side effects: the argument count exits 2, never 0; no temp file after a refusal"
gsandbox; stamped PROJ-1 1 ""
run "$PD"; assert_eq "$CODE" "2" "0 arguments"; assert_contains "$ERR" "usage:" "usage"
run "$PD" plans/PROJ-1.plan.md main; assert_eq "$CODE" "2" "2 arguments"
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x extra; assert_eq "$CODE" "2" "4 arguments"
assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "no temp file"
assert_eq "$(grep -cE '^[[:space:]]*trap ' "$PD")" "1" "exactly one trap line"

t "a diff.external and a textconv driver are never run"
gsandbox
printf '*.txt diff=tc\n' > .gitattributes
printf '#!/bin/sh\ntouch "%s/ext.marker"\n' "$SB" > ext.sh; printf '#!/bin/sh\ntouch "%s/tc.marker"\ncat "$1"\n' "$SB" > tc.sh; chmod +x ext.sh tc.sh
git config diff.external "$SB/ext.sh"; git config diff.tc.textconv "$SB/tc.sh"
printf 'd\n' >> a.txt; git add a.txt; git commit -qm more
stamped PROJ-1 1 ""
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"
[ ! -e ext.marker ] && ok || nok "diff.external ran"
[ ! -e tc.marker ] && ok || nok "textconv ran"
assert_contains "$(cat $F)" "files changed" "shortstat still there"

t "the 8 KB cap: 30 tasks with 300-byte notes"
gsandbox; stamped PROJ-1 30 ""
NOTE="$(printf 'n%.0s' $(seq 1 300))"
for i in $(seq 1 30); do lg plans/PROJ-1.plan.md "$i" TEST PASS "$NOTE"; done
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "tasks=30 tests=30" "counts"
sz="$(wc -c < $F | tr -d ' ')"; [ "$sz" -le 8192 ] && ok || nok "over the cap: $sz"
assert_eq "$(grep -c '^- Task ' $F)" "60" "30 task lines and 30 tested lines"
assert_contains "$(grep '^- Task 7: n' $F)" "…" "the notes were cut"
assert_contains "$(cat $F)" "Do the thing." "the Goal is kept whole when only the notes had to go"
assert_eq "$(grep '^## ' $F)" "$HEADS" "headings kept"
assert_eq "$(tail -n1 $F)" "Opened by /asdlc:jira-run." "footer kept"
t "the 8 KB cap with long titles and a long Goal: the Goal is cut after the notes"
gsandbox
TPAD="$(printf ' title%.0s' $(seq 1 20))" GOAL="$(for i in $(seq 1 30); do printf 'Goal line %02d is here and it is quite a bit longer than usual okay.\n' "$i"; done)" stamped PROJ-1 30 ""
for i in $(seq 1 30); do lg plans/PROJ-1.plan.md "$i" TEST PASS "$NOTE"; done
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; sz="$(wc -c < $F | tr -d ' ')"; [ "$sz" -le 8192 ] && ok || nok "over the cap: $sz"
assert_contains "$(cat $F)" "Goal line 01" "the Goal start survives"; assert_eq "$(grep '^## ' $F)" "$HEADS" "headings kept"
t "more than 30 tasks: the list stops with a count"
gsandbox; stamped PROJ-1 33 ""
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "tasks=33" "all counted"
assert_eq "$(grep -c '…and 3 more' $F)" "2" "both lists say so"

t "a TEST PASS with an empty note says so"
gsandbox; stamped PROJ-1 1 ""; printf -- '- Task 1: TEST PASS\n' >> plans/PROJ-1.plan.md   # plan-state.sh never writes an empty note; a hand edit can
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x
assert_eq "$CODE" "0" "exit"
assert_contains "$(cat "$F")" "- Task 1: TEST PASS (no note)" "empty note"

t "round trip: bb-open-pr.sh --description-file posts the file text"
gsandbox; stamped PROJ-1 2 ""; lg plans/PROJ-1.plan.md 1 TEST PASS 'quotes "q" and back\slash'
run "$PD" plans/PROJ-1.plan.md main feature/PROJ-1-x; assert_eq "$CODE" "0" "write"
use_fixtures basic
run "$BR" --description-file $F feature/PROJ-1-x "PROJ-1 Fix"
assert_eq "$CODE" "0" "open"
assert_eq "$(requests | jq -r '[.[] | select(.method == "POST")][0].body.description')" "$(cat $F)" "description is the file"

finish
