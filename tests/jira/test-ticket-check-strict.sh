#!/usr/bin/env bash
# M4b S3-2 (1.20.0): ticket-check.sh in strict mode, offline, part 2 of 3 (the parts share ticket-check-common.sh):
# the needs-info stub, the questions comment and the moves (NEXT lines), the tag scan, answers, clears, and a pending
# :todo after unblocked or resumed. Tickets come from fixtures/tickets/; stubs are plan-state.sh's.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/ticket-check-common.sh"
# The rows of the README's re-run table this file produces (tc_rows_check, the last test, checks them).
TC_ROWS="new same changed answered cleared resumed"

t "strict: a new incomplete ticket gets a needs-info stub, a pending move and NEXT lines, over REST and MCP"
for v in rest mcp; do
  strictbare $v; comments PROJ-1 '[{"id":"101","body":"a human note"},{"id":"102","body":"[asdlc] pipeline words"}]'
  run "$TC" run PROJ-1
  assert_eq "$CODE" "0" "$v: exit"
  assert_eq "$OUT" "NEEDS_INFO new $NAMES3
NEXT comment" "$v: verdict and NEXT comment only, no transition line before the comment is posted"
  assert_eq "$ERR" "" "$v: stderr"
  assert_eq "$(st PROJ-1)" "NEEDS_INFO" "$v: the plan is a needs-info stub"
  assert_eq "$("$PSH" get "$(planf PROJ-1)" stub)" "needs-info" "$v: stub header"
  assert_contains "$(cat "$(planf PROJ-1)")" "Missing: $NAMES3" "$v: the stub reason is canonical names"
  assert_eq "$(jq -c '[.mode, .template, .verdict, .missing, .seen_comment_ids, .move, .comment]' "$SB/plans/PROJ-1/ticket-check.json")" \
    '["strict","feature","needs-info",["Goal","What changes, per user type / Examples","Must still work"],["101"],{"want":"needs-info","done":false},null]' "$v: state"
  run "$TC" pending; assert_eq "$OUT" "" "$v: a stub is never pending"
done

t "strict: the same list again prints the pending NEXT lines again; recorded comment and move silence them"
strictbare rest; run "$TC" run PROJ-1; i1="$(inode "$(planf PROJ-1)")"
run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO same
NEXT comment" "same list, nothing posted: the comment again, still no transition line"; assert_eq "$(inode "$(planf PROJ-1)")" "$i1" "the stub is not rewritten"
ql tc_record_comment PROJ-1 "$TAG3" 4242
run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO same
NEXT transition :needs-info" "comment posted, move not done: only the transition"
run "$TC" moved PROJ-1 :needs-info; assert_eq "$CODE" "0" "moved: exit"
run "$TC" run PROJ-1; assert_eq "$OUT" "NEEDS_INFO same" "comment posted and move done: no NEXT line"
assert_eq "$(jq -c '[.comment.id, .move.done]' "$SB/plans/PROJ-1/ticket-check.json")" '["4242",true]' "state keeps both"
run "$TC" run PROJ-1; assert_eq "$OUT" "NEEDS_INFO same" "and stays quiet"
run "$TC" pending; assert_eq "$OUT" "" "a stub with a done move is not pending"

t "strict: the fetched status closes a pending move (no NEXT transition), without any report from the orchestrator"
strictbare rest; run "$TC" run PROJ-1
jset PROJ-1 '.fields.status = {name: "needs INFO"}'
run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO same
NEXT comment" "Jira shows the target (case-insensitive): the move is done, the comment is still asked for"
assert_eq "$(jq -c .move "$SB/plans/PROJ-1/ticket-check.json")" '{"want":"needs-info","done":true}' "recorded"
strictbare rest; jset PROJ-1 '.fields.status = {name: "Needs info"}'; run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO new $NAMES3
NEXT comment" "a new stub for a ticket already in Needs info: no move to ask for"
assert_eq "$(jq -c .move "$SB/plans/PROJ-1/ticket-check.json")" '{"want":"needs-info","done":true}' "done from the start"

t "strict: the tag scan finds an already posted comment (a crash between post and record), records it, and asks for no comment"
strictbare rest; run "$TC" run PROJ-1
comments PROJ-1 "$(jq -nc --arg t "$TAG3" '[{id:"555", body:("[asdlc] This ticket is missing parts of the team'"'"'s feature template.\nasdlc-check: " + $t)}]')"
run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO same
NEXT transition :needs-info" "the scan suppresses NEXT comment"
assert_eq "$(jq -r '.comment | "\(.tag) \(.id)"' "$SB/plans/PROJ-1/ticket-check.json")" "$TAG3 555" "and records it as posted"
strictbare mcp; comments PROJ-1 "$(jq -nc --arg t "$TAG3" '[{id:"556", body:{type:"doc",version:1,content:[{type:"paragraph",content:[{type:"text",text:"[asdlc] questions"}]},{type:"paragraph",content:[{type:"text",text:("asdlc-check: " + $t)}]}]}}]')"
run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO new $NAMES3
NEXT transition :needs-info" "MCP: an ADF comment holding the tag is found too (a lost state file: new ticket row, no second comment)"

t "strict: a forged tag line (a comment without the marker) does not stand in for the questions comment; a recorded id does"
strictbare rest; run "$TC" run PROJ-1
comments PROJ-1 "$(jq -nc --arg t "$TAG3" '[{id:"600", body:("please look\nasdlc-check: " + $t)}]')"
run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO same
NEXT comment" "a human's tag line is neither an answer nor the questions: the comment is still asked for"
assert_eq "$(jq -c .comment "$SB/plans/PROJ-1/ticket-check.json")" "null" "nothing recorded as posted"
strictbare rest; run "$TC" run PROJ-1
comments PROJ-1 "$(jq -nc --arg t "$TAG3" '[{id:"601", body:("[asdlc] the questions\nasdlc-check: " + $t)}]')"
run "$TC" run PROJ-1; assert_eq "$OUT" "NEEDS_INFO same
NEXT transition :needs-info" "the marker on the first line: found and recorded"

t "strict: a changed list rewrites the stub with a new tag; the old comment does not count for it"
strictbare rest; run "$TC" run PROJ-1; ql tc_record_comment PROJ-1 "$TAG3" 7; run "$TC" moved PROJ-1 :needs-info
mkraw PROJ-1 rest "$F/bug-complete.rest.txt" Bug; jset PROJ-1 '.fields.description = "h2. Goal\nx"'
run "$TC" run PROJ-1
assert_eq "$OUT" "NEEDS_INFO changed What's wrong; What should happen; How to reproduce; Must still work
NEXT comment" "changed list: a new comment is asked for, the done move is not"
assert_contains "$(cat "$(planf PROJ-1)")" "Missing: What's wrong" "the stub is rewritten"
assert_eq "$(jq -c '[.missing[0], .comment.id, .move.done]' "$SB/plans/PROJ-1/ticket-check.json")" '["What'"'"'s wrong","7",true]' "state: new list, old comment record kept until the new post, move still done"
run "$TC" run PROJ-1; assert_contains "$OUT" "NEEDS_INFO same" "then same"

t "strict: a new human comment answers; the stub goes, the ticket is planned and goes back to To Do"
for v in rest mcp; do
  strictbare $v; comments PROJ-1 '[{"id":"101","body":"first"}]'; run "$TC" run PROJ-1
  comments PROJ-1 '[{"id":"101","body":"first"},{"id":"102","body":"the answer"}]'
  jset PROJ-1 '.fields.status = {name: "Needs info"}'
  run "$TC" run PROJ-1
  assert_eq "$OUT" "PLAN answered 3 missing, 1 new comments
NEXT transition :todo" "$v: verdict"
  assert_eq "$(st PROJ-1)" "MISSING" "$v: the stub is gone"; assert_file "$SB/plans/PROJ-1/last-stub.md"
  assert_eq "$(jq -c '[.verdict, .move]' "$SB/plans/PROJ-1/ticket-check.json")" '["answered",{"want":"todo","done":false}]' "$v: state"
  run "$TC" pending; assert_eq "$OUT" "PROJ-1 :todo" "$v: a failed move is retried through pending"
  run "$TC" moved PROJ-1 :todo; run "$TC" pending; assert_eq "$OUT" "" "$v: and dropped after moved"
done
strictbare rest; run "$TC" run PROJ-1; comments PROJ-1 '[{"id":"9","body":"answer"}]'; jset PROJ-1 '.fields.status = {name: "To Do"}'
run "$TC" run PROJ-1; assert_eq "$OUT" "PLAN answered 3 missing, 1 new comments" "already in To Do: no transition line"
assert_eq "$(jq -c .move "$SB/plans/PROJ-1/ticket-check.json")" "null" "and no move recorded"

t "strict: the pipeline's own comments are never answers (marker, tag line, even when the marker changed)"
strictbare rest; run "$TC" run PROJ-1
comments PROJ-1 '[{"id":"201","body":"[asdlc] This ticket is missing parts"},{"id":"202","body":"[old-marker] questions\nasdlc-check: deadbeef"},{"id":"203","body":"  asdlc-check: 12345678  "}]'
run "$TC" run PROJ-1
assert_contains "$OUT" "NEEDS_INFO same" "no answer from automation comments"
assert_eq "$(st PROJ-1)" "NEEDS_INFO" "the stub stays"
strictbare mcp; run "$TC" run PROJ-1
comments PROJ-1 '[{"id":"204","body":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"old"}]},{"type":"paragraph","content":[{"type":"text","text":"asdlc-check: cafebabe"}]}]}}]'
run "$TC" run PROJ-1; assert_contains "$OUT" "NEEDS_INFO same" "an ADF comment holding a tag line is not an answer"

t "strict: a stub whose ticket now passes is cleared and moved back; warn mode only clears (no Jira write, no move)"
strictbare rest; run "$TC" run PROJ-1; run "$TC" moved PROJ-1 :needs-info
mkraw PROJ-1 rest "$F/bug-complete.rest.txt" Bug; jset PROJ-1 '.fields.status = {name: "Needs info"}'
run "$TC" run PROJ-1
assert_eq "$OUT" "PLAN cleared
NEXT transition :todo" "strict: cleared"; assert_eq "$ERR" "" "strict: no note"
assert_eq "$(jq -c .move "$SB/plans/PROJ-1/ticket-check.json")" '{"want":"todo","done":false}' "strict: a pending :todo move"
run "$TC" pending; assert_eq "$OUT" "PROJ-1 :todo" "strict: a cleared ticket whose move failed is pending"
jset PROJ-1 '.fields.status = {name: "To Do"}'; run "$TC" run PROJ-1
assert_eq "$OUT" "PLAN pass" "the next run reads To Do: a pass"; run "$TC" pending; assert_eq "$OUT" "" "and the move is closed by the real status"
sandbox TICKET_CHECK_MODE=strict; mkraw PROJ-1 rest "$F/feature-bare.rest.txt" Story; run "$TC" run PROJ-1
conf_set TICKET_CHECK_MODE warn; run "$TC" run PROJ-1
assert_eq "$OUT" "PLAN cleared" "warn with a needs-info stub: cleared, no NEXT line"; assert_contains "$ERR" "still in Needs info in Jira" "and says so"
assert_eq "$(jq -c .move "$SB/plans/PROJ-1/ticket-check.json")" "null" "no move to retry"; run "$TC" pending; assert_eq "$OUT" "" "nothing pending in warn"

t "strict: the blocker check runs on every PLAN row; the :todo move is still printed for a cleared needs-info stub"
strictbare rest; run "$TC" run PROJ-1; run "$TC" moved PROJ-1 :needs-info
mkraw PROJ-1 rest "$F/bug-complete.rest.txt" Bug; addlink PROJ-1 Blocks in PROJ-9 new
run "$TC" run PROJ-1
assert_eq "$OUT" "BLOCKED PROJ-9
NEXT transition :todo" "cleared but blocked"; assert_eq "$("$PSH" get "$(planf PROJ-1)" stub)" "blocked" "a blocked stub"
run "$TC" pending; assert_eq "$OUT" "" "still a stub: not pending yet"
mkraw PROJ-1 rest "$F/bug-complete.rest.txt" Bug; run "$TC" run PROJ-1
assert_eq "$OUT" "PLAN unblocked
NEXT transition :todo" "the blocker is gone: the still-pending :todo move is printed"; run "$TC" pending; assert_eq "$OUT" "PROJ-1 :todo" "the unfinished :todo move is retried"
jset PROJ-1 '.fields.status = {name: "To Do"}'; run "$TC" run PROJ-1; assert_eq "$OUT" "PLAN pass" "Jira shows To Do: the move is closed, no line"

t "strict: unblocked and resumed print a pending :todo only while the fetched status is Needs info (or unknown); another status drops the stale move"
for fs in "In Progress" "Needs info" "needs INFO" none; do
  strictbare rest; run "$TC" run PROJ-1; run "$TC" moved PROJ-1 :needs-info
  mkraw PROJ-1 rest "$F/bug-complete.rest.txt" Bug; addlink PROJ-1 Blocks in PROJ-9 new
  run "$TC" run PROJ-1; assert_contains "$OUT" "NEXT transition :todo" "[$fs] cleared but blocked: set up, the :todo move is pending"
  mkraw PROJ-1 rest "$F/bug-complete.rest.txt" Bug; [ "$fs" = none ] || jset PROJ-1 ".fields.status = {name: \"$fs\"}"
  run "$TC" run PROJ-1
  if [ "$fs" = "In Progress" ]; then
    assert_eq "$OUT" "PLAN unblocked" "[$fs] unblocked: a ticket a human moved on is not dragged back (no :todo line)"
    assert_eq "$(jq -c .move "$SB/plans/PROJ-1/ticket-check.json")" "null" "[$fs] unblocked: the stale move is dropped"
    run "$TC" pending; assert_eq "$OUT" "" "[$fs] unblocked: and nothing is pending"
  else
    assert_eq "$OUT" "PLAN unblocked
NEXT transition :todo" "[$fs] unblocked: the pending :todo is printed"
    assert_eq "$(jq -c .move "$SB/plans/PROJ-1/ticket-check.json")" '{"want":"todo","done":false}' "[$fs] unblocked: the move is kept"
  fi
done
for fs in "In Progress" "Needs info" none; do
  strictbare rest; run "$TC" run PROJ-1; run "$TC" moved PROJ-1 :needs-info
  comments PROJ-1 '[{"id":"9","body":"answer"}]'; jset PROJ-1 '.fields.status = {name: "Needs info"}'; run "$TC" run PROJ-1
  assert_eq "$OUT" "PLAN answered 3 missing, 1 new comments
NEXT transition :todo" "[$fs] resumed: set up, answered with the :todo move pending"
  if [ "$fs" = none ]; then jset PROJ-1 'del(.fields.status)'; else jset PROJ-1 ".fields.status = {name: \"$fs\"}"; fi
  run "$TC" run PROJ-1
  if [ "$fs" = "In Progress" ]; then
    assert_eq "$OUT" "PLAN answered 3 missing, 0 new comments" "[$fs] resumed: no :todo line for a ticket a human moved on"
    assert_eq "$(jq -c '[.move, .verdict]' "$SB/plans/PROJ-1/ticket-check.json")" '[null,"answered"]' "[$fs] resumed: the stale move is dropped, the answer is kept"
  else
    assert_eq "$OUT" "PLAN answered 3 missing, 0 new comments
NEXT transition :todo" "[$fs] resumed: the pending :todo is printed again"
  fi
done

t "the README's strict re-run table: the rows in TC_ROWS are produced above and are rows of the table; the files' TC_ROWS cover it"
tc_rows_check

finish
