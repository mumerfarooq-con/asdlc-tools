#!/usr/bin/env bash
# The ledger events of the ticket and review commands: ticket_check (jira-context.sh check), review_mode, review_tier
# (review-report.sh must-read) and review_queue (review-queue.sh), with the NESTED rule. Offline, fixtures only. Each
# command's stdout, stderr and exit code are the same with ASDLC_LEDGER=0 and =1; no free text reaches the ledger.
# helpers.sh turns the ledger off; this file turns it on, and the golden runs set it per command.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/context-common.sh"
command -v jq >/dev/null 2>&1 || { echo "test-ledger-review.sh: jq is required"; exit 2; }
unset ASDLC_LEDGER_NESTED
export ASDLC_LEDGER=1
LR="$ASDLC_LEDGER_HOME"
RM="$S/review-mode.sh"; RP="$SHARED/review-report.sh"; Q="$S/review-queue.sh"; RRC="$S/review-record.sh"
RAW="https://bitbucket.org/acme/widgets/pull-requests"

# The current repo's ledger file; EV is its events without the time and the plugin version, one per line.
lfile() { ( . "$SHARED/ledger-lib.sh"; asdlc_ledger_path ); }
evs() { local f; f="$(lfile)"; if [ -f "$f" ]; then jq -c 'del(.at, .plugin)' "$f"; fi; }
ledger_text() { local f; f="$(lfile)"; if [ -f "$f" ]; then cat "$f"; fi; }
nlines() { local f; f="$(lfile)"; if [ -f "$f" ]; then wc -l < "$f" | tr -d ' '; else echo 0; fi; }

# both <setup function> <command...>: the setup runs twice (a fresh sandbox each time), the command once with the ledger
# off and once on; G0/G1 are "code|stdout|stderr". After it the sandbox is the one of the ledger-on run.
both() {
  local setup="$1"; shift
  "$setup"; rm -rf "$LR"; run env ASDLC_LEDGER=0 "$@"; G0="$CODE|$OUT|$ERR"; OFFN="$(nlines)"
  "$setup"; rm -rf "$LR"; run env ASDLC_LEDGER=1 "$@"; G1="$CODE|$OUT|$ERR"
  assert_eq "$G1" "$G0" "golden: the same stdout, stderr and exit code with the ledger on"
  assert_eq "$OFFN" "0" "off writes no line"
}

# ---- ticket_check ------------------------------------------------------------------------------
s_fresh() { ctx_sandbox; approved_plan; }
s_stale() { ctx_sandbox; approved_plan
  edit_fx issue/PROJ-1/comment.json '.total = 6'
  edit_fx issue/PROJ-1/comment.startAt-3.json '.total = 6 | .comments += [{"id":"106","author":{"displayName":"Pat Product"},"body":"CANARY-COMMENT-TEXT","created":"2026-02-03T00:00:00.000+0000"}]'; }
s_unchecked() { ctx_sandbox; approved_plan; sed 's/^JIRA_BASE_URL=.*/JIRA_BASE_URL=http:\/\/canary-host.example.com/' .asdlc/jira.conf > "$SB/c" && mv "$SB/c" .asdlc/jira.conf; }
s_http503() { ctx_sandbox; approved_plan; echo 503 > "fx/$API/issue/PROJ-1.code"; }
# A mktemp that hands the check a "temp dir" that is a file: the next line fails, so the EXIT trap gives the verdict.
FB="$TEST_TMP/fakebin"; mkdir -p "$FB"
printf '#!/bin/sh\nif [ "$*" = "-d" ] && [ -n "${FAKE_TMPD:-}" ]; then echo "$FAKE_TMPD"; exit 0; fi\nexec %s "$@"\n' "$(command -v mktemp)" > "$FB/mktemp"
chmod +x "$FB/mktemp"
s_trap() { ctx_sandbox; approved_plan; : > "$SB/notadir"; }

t "ticket_check: FRESH (0) writes one fresh event with the source"
both s_fresh "$JC" check plans/PROJ-1.plan.md
assert_contains "$G1" "0|FRESH|" "verdict"
assert_eq "$(evs)" '{"v":1,"ev":"ticket_check","id":"PROJ-1","result":"fresh","source":"rest"}' "event"

t "ticket_check: STALE (17) writes one stale event; the nested status write is B's (loose)"
both s_stale "$JC" check plans/PROJ-1.plan.md
assert_contains "$G1" "17|STALE 1 new comment" "verdict"
assert_eq "$(evs | jq -c 'select(.ev == "ticket_check")')" '{"v":1,"ev":"ticket_check","id":"PROJ-1","result":"stale","source":"rest"}' "the ticket_check event"
assert_eq "$(evs | jq -r 'select(.ev != "ticket_check") | .ev' | sort -u | tr '\n' ' ')" "$(evs | jq -r 'select(.ev == "plan_status") | .ev' | sort -u | tr '\n' ' ')" "any other event is a plan_status"
assert_eq "$(evs | jq -r 'select(.ev == "ticket_check")' | jq -sr 'length')" "1" "one ticket_check"
assert_not_contains "$(ledger_text)" "CANARY-COMMENT-TEXT" "no ticket text"

t "ticket_check: UNCHECKED through unchecked() (21) writes an unchecked event, no reason text"
both s_unchecked "$JC" check plans/PROJ-1.plan.md
assert_contains "$G1" "21|UNCHECKED" "verdict"
assert_eq "$(evs)" '{"v":1,"ev":"ticket_check","id":"PROJ-1","result":"unchecked","source":"rest"}' "event"
assert_not_contains "$(ledger_text)" "canary" "no reason text"
both s_http503 "$JC" check plans/PROJ-1.plan.md
assert_eq "$(evs)" '{"v":1,"ev":"ticket_check","id":"PROJ-1","result":"unchecked","source":"rest"}' "an HTTP failure"
s_odd() { s_unchecked; sed 's/^fingerprint_source: .*/fingerprint_source: x y/' plans/PROJ-1.plan.md > "$SB/t" && mv "$SB/t" plans/PROJ-1.plan.md; }
both s_odd "$JC" check plans/PROJ-1.plan.md
assert_contains "$G1" "21|UNCHECKED" "an odd source: exit 21 and the verdict (stdout and stderr equal with the ledger off)"
assert_not_contains "$G1" "unexpected failure" "an unset source word is read as empty, not by the EXIT trap's rescue"
assert_eq "$(evs)" '{"v":1,"ev":"ticket_check","id":"PROJ-1","result":"unchecked"}' "an unreadable source leaves the source out"

t "ticket_check: UNCHECKED through the EXIT trap (21, unexpected failure) writes one unchecked event"
s_trap; rm -rf "$LR"; run env ASDLC_LEDGER=0 PATH="$FB:$PATH" FAKE_TMPD="$SB/notadir" "$JC" check plans/PROJ-1.plan.md; G0="$CODE|$OUT|${ERR//$SB/SB}"
s_trap; rm -rf "$LR"; run env ASDLC_LEDGER=1 PATH="$FB:$PATH" FAKE_TMPD="$SB/notadir" "$JC" check plans/PROJ-1.plan.md; G1="$CODE|$OUT|${ERR//$SB/SB}"
assert_eq "$G1" "$G0" "golden"
assert_contains "$G1" "21|UNCHECKED unexpected failure" "the trap's verdict"
assert_eq "$(evs)" '{"v":1,"ev":"ticket_check","id":"PROJ-1","result":"unchecked","source":"rest"}' "event"

t "ticket_check: an MCP plan records source mcp"
mcp_approved_plan; sed 's/^fingerprint_source: .*/fingerprint_source: mcp/' plans/PROJ-1.plan.md > "$SB/t" && mv "$SB/t" plans/PROJ-1.plan.md
rm -rf "$LR"; run "$JC" check plans/PROJ-1.plan.md
assert_eq "$CODE" "21" "no open request"
assert_eq "$(evs)" '{"v":1,"ev":"ticket_check","id":"PROJ-1","result":"unchecked","source":"mcp"}' "event"

t "ticket_check: a refusal (2) writes nothing"
ctx_sandbox; approved_plan; rm -rf "$LR"
run "$JC" check plans/nothing.txt; assert_eq "$CODE" "2" "exit"
assert_eq "$(nlines)" "0" "no event"

# ---- review_mode -------------------------------------------------------------------------------
rm_repo() { sandbox "$@"; echo base > README; git add -A; git commit -qm base; git checkout -qb feature; }
cfile() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${2:-x}" > "$1"; git add -A; git commit -qm "$1"; }
r_solo() { rm_repo; cfile app/views.py; }
r_council() { rm_repo 'REVIEW_COUNCIL_FILES=2'; cfile a.py; cfile b.py; }
r_canary() { rm_repo; cfile app/migrations/CANARY_path.py; }
r_badthr() { rm_repo 'REVIEW_COUNCIL_FILES=abc'; cfile a.py; }
r_orphan() { rm_repo; cfile a.py; git checkout -q --orphan unrelated; cfile b.py; git checkout -q feature; }
r_plan() { rm_repo; cfile a.py; mkdir -p plans; printf '# P\n\n## Risk\nTopics: none\n\n<!-- asdlc:progress -->\n' > plans/PROJ-1.plan.md; }

t "review_mode: solo and council, with files and lines"
both r_solo "$RM"
assert_eq "$G1" "0|solo|review-mode: solo — 1 files / 1 lines — within thresholds" "answer"
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"solo","capped":0,"files":1,"lines":1}' "solo"
both r_council "$RM"
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"council","capped":0,"files":2,"lines":2}' "council"

t "review_mode: --cap security records mode security and capped 1"
both r_council "$RM" --cap security
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"security","capped":1,"files":2,"lines":2}' "capped"

t "review_mode: --plan adds the id"
both r_plan "$RM" --plan plans/PROJ-1.plan.md
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","id":"PROJ-1","mode":"solo","capped":0,"files":1,"lines":1}' "event"

t "review_mode: no path or reason text reaches the ledger"
both r_canary "$RM"
assert_contains "$G1" "CANARY_path.py" "the reason names the path on stderr"
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"council","capped":0,"files":1,"lines":1}' "event"
assert_not_contains "$(ledger_text)" "CANARY" "no path text"

t "review_mode: the early fail-closed paths are golden and record council without sizes"
both r_badthr "$RM"
assert_contains "$G1" "0|council|" "bad threshold"
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"council","capped":0}' "bad threshold event"
both r_solo "$RM" mian
assert_contains "$G1" "base 'mian' not found" "base not found"
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"council","capped":0}' "base event"
both r_solo "$RM" main no-such-head
assert_contains "$G1" "head 'no-such-head' not found" "head not found"
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"council","capped":0}' "head event"
both r_orphan "$RM" main unrelated
assert_contains "$G1" "no merge base" "no merge base"
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"council","capped":0}' "merge base event"
both r_badthr "$RM" --cap security
assert_eq "$(evs)" '{"v":1,"ev":"review_mode","mode":"security","capped":1}' "capped fail-closed"

t "review_mode: a refused call (exit 2) writes nothing"
r_solo; rm -rf "$LR"; run "$RM" --cap bogus; assert_eq "$CODE" "2" "exit"; assert_eq "$(nlines)" "0" "no event"

# ---- review_tier -------------------------------------------------------------------------------
FX="$FIXTURES/review-report"
t_box() { sandbox; mkdir -p plans; cp "$FX/high.md" plans/pr-review-PROJ-1.md; }
t_normal() { sandbox; mkdir -p plans; cp "$FX/normal.md" plans/pr-review-PROJ-1-s2.md; }
t_skim() { sandbox; mkdir -p plans; cp "$FX/skim-docs.md" plans/pr-review-PROJ-1.md; }
t_bad() { sandbox; mkdir -p plans; cp "$FX/bad-unknown-reason.md" plans/pr-review-PROJ-1.md; }
t_rows() { sandbox; mkdir -p plans; cp "$FX/bad-six-rows.md" plans/pr-review-PROJ-1.md; }
t_odd() { sandbox; mkdir -p plans; cp "$FX/high.md" plans/odd-name.md; }
t_none() { sandbox; mkdir -p plans; }

t "review_tier: high, with distinct reasons, row and warning counts; no why text"
both t_box "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "${G1%%|*}" "0" "exit"
assert_eq "$(evs)" '{"v":1,"ev":"review_tier","id":"PROJ-1","tier":"high","reasons":"migration,api-contract","rows":4,"warnings":0,"exit":0}' "event"
assert_not_contains "$(ledger_text)" "SECRET-WHY" "no why text"
t "review_tier: normal and a slice id; skim"
both t_normal "$RP" must-read plans/pr-review-PROJ-1-s2.md
assert_eq "$(evs | jq -c '{id, tier, rows, exit}')" '{"id":"PROJ-1-s2","tier":"normal","rows":1,"exit":0}' "slice id kept"
both t_skim "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "$(evs)" '{"v":1,"ev":"review_tier","id":"PROJ-1","tier":"skim","rows":0,"skim":"docs-only","warnings":0,"exit":0}' "skim"

t "review_tier: a report not named pr-review-<id>.md has no id, so no event"
both t_odd "$RP" must-read plans/odd-name.md
assert_eq "$(nlines)" "0" "no event"

t "review_tier: fail-closed exit 3 is golden and records the constants"
both t_bad "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "${G1%%|*}" "3" "exit"
assert_eq "$(evs)" '{"v":1,"ev":"review_tier","id":"PROJ-1","tier":"high","rows":0,"warnings":1,"exit":3}' "unknown reason"
both t_rows "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "$(evs)" '{"v":1,"ev":"review_tier","id":"PROJ-1","tier":"high","rows":0,"warnings":1,"exit":3}' "too many rows"
both t_none "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "${G1%%|*}" "3" "missing report"
assert_eq "$(evs)" '{"v":1,"ev":"review_tier","id":"PROJ-1","tier":"high","rows":0,"warnings":1,"exit":3}' "missing report event"
assert_not_contains "$(ledger_text)" "report not found" "no warning text"

t "review_tier: with the ledger off the pre-work does no work (no grep -c, no tr)"
PW="$TEST_TMP/prework"; mkdir -p "$PW"
for c in grep tr; do printf '#!/bin/sh\necho "$*" >> "%s/%s.log"\nexec %s "$@"\n' "$PW" "$c" "$(command -v $c)" > "$PW/$c"; chmod +x "$PW/$c"; done
t_box; rm -f "$PW"/*.log; run env ASDLC_LEDGER=0 PATH="$PW:$PATH" "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "${CODE}" "0" "exit (off)"
assert_eq "$(cat "$PW/tr.log" 2>/dev/null | grep -c '^ ,$' || true)" "0" "off: no tr of the reasons"
assert_eq "$(grep -c '^-c \.$' "$PW/grep.log" 2>/dev/null || true)" "0" "off: no grep -c ."
t_box; rm -f "$PW"/*.log; run env ASDLC_LEDGER=1 PATH="$PW:$PATH" "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "$(grep -c '^-c \.$' "$PW/grep.log" 2>/dev/null || true)" "2" "on: the two counts run (so the probe sees them)"
t_bad; rm -f "$PW"/*.log; run env ASDLC_LEDGER=0 PATH="$PW:$PATH" "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "$CODE" "3" "fail-closed exit (off)"
assert_eq "$(grep -c '^-c \.$' "$PW/grep.log" 2>/dev/null || true)" "0" "off: still no counts on the fail path"

t "review_tier: ASDLC_LEDGER_NESTED=1 writes nothing, on success and on failure; a usage error writes nothing"
t_box; rm -rf "$LR"; run env ASDLC_LEDGER_NESTED=1 "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "$CODE" "0" "success exit"; assert_eq "$(nlines)" "0" "nested success"
t_bad; rm -rf "$LR"; run env ASDLC_LEDGER_NESTED=1 "$RP" must-read plans/pr-review-PROJ-1.md
assert_eq "$CODE" "3" "failure exit"; assert_eq "$(nlines)" "0" "nested failure"
t_box; rm -rf "$LR"; run "$RP" must-read; assert_eq "$CODE" "2" "usage"; assert_eq "$(nlines)" "0" "no event on usage"

# ---- review_queue ------------------------------------------------------------------------------
qbox() {
  sandbox "$@"
  echo base > README; git add README; git commit -qm base
  git init -q --bare "$SB/origin.git"; git remote add origin "$SB/origin.git"; git push -q -u origin main
  mkdir -p plans; use_fixtures basic
  PRD="$SB/fx/bb/repositories/acme/widgets/pullrequests"; mkdir -p "$PRD"
}
q_plan() {  # <n> <branch>: an open PR n on a pushed branch, plan PROJ-n
  local n="$1" b="$2" h
  git checkout -q -b "$b" main; echo "$b" > "f-$n"; git add -- "f-$n"; git commit -qm "c $b"
  h="$(git rev-parse HEAD)"; git push -q origin "$b"; git checkout -q main
  printf '# PROJ-%s: plan\n\n## Changes\n### Task 1\nDo it.\n' "$n" > "plans/PROJ-$n.plan.md"
  "$SHARED/plan-state.sh" stamp "plans/PROJ-$n.plan.md" >/dev/null
  "$SHARED/plan-state.sh" set "plans/PROJ-$n.plan.md" pr "$RAW/$n" >/dev/null
  "$SHARED/plan-state.sh" set "plans/PROJ-$n.plan.md" branch "$b" >/dev/null
  jq -n --arg h "${h:0:12}" '{id:1, state:"OPEN", author:{account_id:"a"}, source:{commit:{hash:$h}}, participants:[{approved:false,user:{account_id:"a"}}]}' > "$PRD/$n.json"
  mkdir -p "$PRD/$n"; echo '{"values":[]}' > "$PRD/$n/comments.json"
}
q_under() { qbox; q_plan 1 feature/PROJ-1-x; q_plan 2 feature/PROJ-2-x; }
q_full() { qbox "REVIEW_QUEUE_MAX=1"; q_plan 1 feature/PROJ-1-x; }
q_empty() { qbox; }
q_report() { q_under; cp "$FX/high.md" plans/pr-review-PROJ-1.md; }
export ASDLC_TEST_FIXTURE_CHECK=1

t "review_queue: under the cap (0), at the cap (18) and an empty queue"
both q_under "$Q"
assert_eq "${G1%%|*}" "0" "exit"; assert_contains "$G1" "QUEUE 2/3" "line"
assert_eq "$(evs)" '{"v":1,"ev":"review_queue","waiting":2,"building":0,"max":3,"full":0}' "under"
both q_full "$Q"
assert_eq "${G1%%|*}" "18" "exit"
assert_eq "$(evs)" '{"v":1,"ev":"review_queue","waiting":1,"building":0,"max":1,"full":1}' "full"
both q_empty "$Q"
assert_eq "$(evs)" '{"v":1,"ev":"review_queue","waiting":0,"building":0,"max":3,"full":0}' "empty"

t "review_queue: its review-report calls are nested, so one review_queue line and no review_tier"
both q_report "$Q"
assert_contains "$G1" "tier=high reasons=migration,api-contract" "the tier is still read"
assert_eq "$(evs | jq -r .ev | tr '\n' ' ')" "review_queue " "only the queue event"

t "review_queue: a refusal (2) writes nothing"
q_under; rm -rf "$LR"; run "$Q" --bogus; assert_eq "$CODE" "2" "exit"; assert_eq "$(nlines)" "0" "no event"

# ---- review_tour -------------------------------------------------------------------------------
r_box() { qbox; }
t "review_tour: outcomes counted; golden with the ledger on and off"
both r_box "$RRC" add PROJ-1 7 0123456789abcdef0123456789abcdef01234567 a.py:1-2=match b.py:3-4=partly c.py:5-6=mismatch-code d.py:7-8=mismatch-code e.py:9-9=mismatch-reader f.py:1-1=mismatch
assert_eq "${G1%%|*}" "0" "exit"
assert_eq "$(evs)" '{"v":1,"ev":"review_tour","id":"PROJ-1","hunks":6,"match":1,"partly":1,"mismatch_code":2,"mismatch_reader":1,"mismatch":1,"has_outcomes":1}' "event"

t "review_tour: plain hunks write has_outcomes=0 and zero counts"
both r_box "$RRC" add PROJ-1 7 0123456789abcdef0123456789abcdef01234567 a.py:1-2 b.py:3-4
assert_eq "$(evs)" '{"v":1,"ev":"review_tour","id":"PROJ-1","hunks":2,"match":0,"partly":0,"mismatch_code":0,"mismatch_reader":0,"mismatch":0,"has_outcomes":0}' "event"

t "review_tour: no path reaches the ledger"
r_box; rm -rf "$LR"; run "$RRC" add PROJ-1 7 0123456789abcdef0123456789abcdef01234567 CANARY-dir/x.py:1-2=match
assert_eq "$CODE" "0" "exit"; assert_not_contains "$(ledger_text)" "CANARY" "no path"; assert_eq "$(nlines)" "1" "one event"

t "review_tour: refusals write nothing, same output on and off"
both r_box "$RRC" add PROJ-1 7 0123456789abcdef0123456789abcdef01234567 a.py:1-2=match b.py:3-4
assert_eq "${G1%%|*}" "2" "mixed refused"
both r_box "$RRC" add PROJ-1 7 0123456789abcdef0123456789abcdef01234567 x:1-2=bogus
assert_eq "${G1%%|*}" "2" "unknown outcome refused"
assert_eq "$(nlines)" "0" "no event"

finish
