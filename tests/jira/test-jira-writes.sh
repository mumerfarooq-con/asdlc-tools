#!/usr/bin/env bash
# Scripts that write to Jira/Bitbucket: transition, notify, open PR, PR comment.
# Writes are captured in the fixture request log, never sent.
. "$(dirname "$0")/helpers.sh"
# These gates refuse test modes unless this opt-in is set (SF-1); the refusal tests unset it with env -u.
export ASDLC_TEST_FIXTURE_CHECK=1
# The session the scripts see (never the developer's own; $$ stands in for the claude process): an MCP
# ticket request lives in its slot, plans/<KEY>/.mcp/<session>/.
SESS=writes-session; export CLAUDE_PID=$$ CLAUDE_CODE_SESSION_ID="$SESS"

# What a GET of the ticket answers once a write has gone through (the fixture server is static).
after_status() {  # <KEY> <status>
  rm -f fx/.wrote   # nothing written yet in this run
  jq --arg s "$2" '.fields.status.name = $s' "fx/jira/rest/api/3/issue/$1.json" > fx/t && mv fx/t "fx/jira/rest/api/3/issue/$1.after.json"
}
posts() { requests | jq -c '[.[] | select(.method == "POST")]'; }

t "transition by target status name"
sandbox; use_fixtures basic; after_status PROJ-1 "In Progress"
run "$S/jira-transition.sh" PROJ-1 "In Progress"
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" 'Moved PROJ-1 to "In Progress"'
assert_eq "$(posts | jq -c '.[0] | [.path, .body]')" '["/rest/api/3/issue/PROJ-1/transitions",{"transition":{"id":"21"}}]'

t "transition by name, and by :alias from the config"
sandbox 'STATUS_TESTING=QA'; use_fixtures basic
after_status PROJ-1 "Back to backlog"
run "$S/jira-transition.sh" PROJ-1 "Back to backlog"
assert_eq "$(posts | jq -r '.[0].body.transition.id')" "11" "by transition name"
: > "$ASDLC_FIXTURE_LOG"; after_status PROJ-1 QA
run "$S/jira-transition.sh" PROJ-1 :testing
assert_eq "$OUT" 'Moved PROJ-1 to "QA"'; assert_eq "$(posts | jq -r '.[0].body.transition.id')" "31"
: > "$ASDLC_FIXTURE_LOG"
after_status PROJ-1 "In Progress"
run "$S/jira-transition.sh" PROJ-1 :in-progress
assert_eq "$(posts | jq -r '.[0].body.transition.id')" "21" ":in-progress default"

t "unavailable transition lists the options and posts nothing"
: > "$ASDLC_FIXTURE_LOG"
run "$S/jira-transition.sh" PROJ-1 Done
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "Start work  ->  In Progress"
assert_eq "$(posts)" "[]" "no POST"
run "$S/jira-transition.sh" PROJ-1 :bogus
assert_eq "$CODE" "1" "alias exit"; assert_contains "$ERR" "unknown status alias"

t "transition is a no-op when the ticket is already in the target status"
sandbox; use_fixtures basic
jq '.fields.status.name = "In Progress"' fx/jira/rest/api/3/issue/PROJ-1.json > fx/t && mv fx/t fx/jira/rest/api/3/issue/PROJ-1.json
run "$S/jira-transition.sh" PROJ-1 :in-progress
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" 'PROJ-1 is already in "In Progress"'
assert_eq "$(posts)" "[]" "no POST"
assert_eq "$(requests | jq -r '[.[] | select(.path | endswith("/transitions"))] | length')" "0" "transitions not even listed"
run "$S/jira-transition.sh" PROJ-1 "in PROGRESS"
assert_eq "$CODE" "0" "case-insensitive exit"; assert_contains "$OUT" "already in"
assert_eq "$(posts)" "[]" "case-insensitive: no POST"
after_status PROJ-1 QA
run "$S/jira-transition.sh" PROJ-1 "QA"
assert_eq "$(posts | jq -r '.[0].body.transition.id')" "31" "a different target still transitions"

t "transition (REST): after the POST the status is read back; a ticket that did not move exits 3 with NOT MOVED"
sandbox; use_fixtures basic
run "$S/jira-transition.sh" PROJ-1 "In Progress"
assert_eq "$CODE" "3" "exit (the static fixture still says To Do)"; assert_eq "$OUT" "" "no Moved line"
assert_eq "$ERR" 'NOT MOVED: status is "To Do", expected "In Progress"' "message"
assert_eq "$(posts | jq 'length')" "1" "the POST was made"
assert_eq "$(requests | jq -r '[.[] | select(.method == "GET" and (.path == "/rest/api/3/issue/PROJ-1"))] | length')" "2" "status read before and after"
after_status PROJ-1 "in progress"
run "$S/jira-transition.sh" PROJ-1 "In Progress"
assert_eq "$CODE" "0" "case-insensitive: moved"; assert_eq "$OUT" 'Moved PROJ-1 to "In Progress"'

t "transition (REST): a failed or empty status read-back after the POST exits 3, never 1, and the POST is not repeated"
sandbox; use_fixtures basic; after_status PROJ-1 "In Progress"
printf '500' > fx/jira/rest/api/3/issue/PROJ-1.after.code
run "$S/jira-transition.sh" PROJ-1 "In Progress"
assert_eq "$CODE" "3" "500 read-back: exit"; assert_contains "$ERR" "NOT MOVED: status unreadable after the transition (the call was made; do not repeat it)" "500 read-back: line"
assert_eq "$(posts | jq 'length')" "1" "500 read-back: exactly one POST"
sandbox; use_fixtures basic; after_status PROJ-1 ""
run "$S/jira-transition.sh" PROJ-1 "In Progress"
assert_eq "$CODE" "3" "empty status: exit"; assert_contains "$ERR" "NOT MOVED: status unreadable after the transition" "empty status: line"
assert_eq "$(posts | jq 'length')" "1" "empty status: exactly one POST"

t "notify: watchers + one ADF mention comment"
sandbox 'NOTIFY_ACCOUNT_IDS= acc-1 , acc-2 ,'; use_fixtures basic
run "$S/jira-notify.sh" PROJ-1 "Ready."
assert_eq "$CODE" "0" "exit"
assert_eq "$(posts | jq -c '[.[] | select(.path | endswith("/watchers")) | .body]')" '["acc-1","acc-2"]'
comment="$(posts | jq -c '[.[] | select(.path == "/rest/api/3/issue/PROJ-1/comment")]')"
assert_eq "$(jq 'length' <<<"$comment")" "1" "one comment"
assert_eq "$(jq -c '.[0].body.body.content[0].content' <<<"$comment")" \
  '[{"type":"text","text":"[asdlc] Ready. "},{"type":"mention","attrs":{"id":"acc-1"}},{"type":"mention","attrs":{"id":"acc-2"}}]'

t "notify: the comment text starts with the marker, and an empty or multi-line marker is refused before any call"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1' 'PIPELINE_COMMENT_MARKER=[bot]'; use_fixtures basic
run "$S/jira-notify.sh" PROJ-1 "Ready."
assert_eq "$(posts | jq -r '[.[] | select(.path | endswith("/comment"))][0].body.body.content[0].content[0].text')" "[bot] Ready. " "custom marker"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1' 'PIPELINE_COMMENT_MARKER='; use_fixtures basic
run "$S/jira-notify.sh" PROJ-1 "Ready."
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "PIPELINE_COMMENT_MARKER" "reason"; assert_eq "$(requests)" "[]" "no request"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1'; use_fixtures basic
PIPELINE_COMMENT_MARKER=$'a\nb' run bash -c '. "$1/lib.sh"; ASDLC_CONF_FILE=x; asdlc_need_marker' _ "$S"
assert_eq "$CODE" "1" "multi-line marker refused"
PIPELINE_COMMENT_MARKER='  '$'\t' run bash -c '. "$1/lib.sh"; ASDLC_CONF_FILE=x; asdlc_need_marker' _ "$S"
assert_eq "$CODE" "1" "whitespace-only marker refused"; assert_contains "$ERR" "whitespace" "reason"
PIPELINE_COMMENT_MARKER='[a]' run bash -c '. "$1/lib.sh"; ASDLC_CONF_FILE=x; asdlc_need_marker' _ "$S"
assert_eq "$CODE" "0" "a normal marker passes"

t "notify without people configured fails before any call"
sandbox; use_fixtures basic
run "$S/jira-notify.sh" PROJ-1
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "NOTIFY_ACCOUNT_IDS"; assert_eq "$(posts)" "[]"

t "open PR into TARGET_BRANCH; prints id and url"
sandbox; use_fixtures basic
run "$S/bb-open-pr.sh" feature/PROJ-1-x "PROJ-1 Fix badge"
assert_eq "$OUT" "7 https://bitbucket.org/acme/widgets/pull-requests/7"
assert_eq "$(posts | jq -c '.[0] | [.svc, .path, .body.destination.branch.name, .body.source.branch.name, .body.close_source_branch]')" \
  '["bb","/repositories/acme/widgets/pullrequests","main","feature/PROJ-1-x",true]'
: > "$ASDLC_FIXTURE_LOG"
run "$S/bb-open-pr.sh" feature/PROJ-1-x "t" release
assert_eq "$(posts | jq -r '.[0].body.destination.branch.name')" "release" "explicit dest"

t "PR comment from an argument or stdin"
: > "$ASDLC_FIXTURE_LOG"
run "$S/bb-pr-comment.sh" 7 "[asdlc] LGTM"
assert_eq "$OUT" "Posted comment to PR 7"
assert_eq "$(posts | jq -c '.[0] | [.path, .body]')" '["/repositories/acme/widgets/pullrequests/7/comments",{"content":{"raw":"[asdlc] LGTM"}}]'
: > "$ASDLC_FIXTURE_LOG"
printf '[asdlc] multi\nline' | "$S/bb-pr-comment.sh" 7 >/dev/null
assert_eq "$(posts | jq -r '.[0].body.content.raw')" "$(printf '[asdlc] multi\nline')" "stdin"

t "PR comment: the PR id must be a plain number; anything else is refused before a file is read or a call is made"
sandbox; use_fixtures basic
mkdir -p plans/PROJ-1; printf '[asdlc] brief\n' > plans/PROJ-1/review-brief.md
: > "$ASDLC_FIXTURE_LOG"
for bad in '12/../x' '1;rm' '' '-1' 'abc' ' 1' '1 ' '7x' '0' '007' '+7' '1e3' '0x1' '../7' '7/comments' "$(printf '7\n8')" '1234567890123456789' '١'; do
  run "$S/bb-pr-comment.sh" "$bad" "[asdlc] hi"
  assert_eq "$CODE" "2" "refused: [$bad]"; assert_contains "$ERR" "pr-id must be a number" "reason: [$bad]"
  assert_eq "$OUT" "" "nothing on stdout: [$bad]"
  run "$S/bb-pr-comment.sh" "$bad" --file plans/PROJ-1/review-brief.md
  assert_eq "$CODE" "2" "refused with --file: [$bad]"
done
run "$S/bb-pr-comment.sh"; assert_eq "$CODE" "2" "no PR id at all"; assert_contains "$ERR" "usage"
assert_eq "$(requests | jq 'length')" "0" "no request of any kind for a bad id"
run "$S/bb-pr-comment.sh" 123456789012345678 "[asdlc] hi"; assert_eq "$CODE/$OUT" "0/Posted comment to PR 123456789012345678" "18 digits is fine"
run "$S/bb-pr-comment.sh" 10 "[asdlc] hi"; assert_eq "$CODE/$OUT" "0/Posted comment to PR 10" "an inner zero is fine"
assert_eq "$(posts | jq -c '[.[].path]')" '["/repositories/acme/widgets/pullrequests/123456789012345678/comments","/repositories/acme/widgets/pullrequests/10/comments"]' "only the valid ids were posted"

t "PR comment: the marker rule (D-H5), judged on the first line, text never echoed"
sandbox; use_fixtures basic
: > "$ASDLC_FIXTURE_LOG"
for bad in "LGTM" " [asdlc] leading space" "[asdlc]no space" "[ASDLC] shouty" "$(printf 'ok first\n[asdlc] second line')"; do
  run "$S/bb-pr-comment.sh" 7 "$bad"
  assert_eq "$CODE" "2" "unmarked: $(printf '%s' "$bad" | head -1)"; assert_contains "$ERR" 'must start with "[asdlc] "' "reason"
  assert_eq "$OUT" "" "nothing on stdout"; assert_not_contains "$ERR" "LGTM" "text not echoed"
done
run "$S/bb-pr-comment.sh" 7 < /dev/null; assert_eq "$CODE" "2" "empty stdin is unmarked"
assert_eq "$(posts)" "[]" "no POST for any refusal"
run "$S/bb-pr-comment.sh" 7 "[asdlc] AI review (not a human review): APPROVE"; assert_eq "$CODE" "0" "a marked summary"
run "$S/bb-pr-comment.sh" 7 "[asdlc] Reviewer brief — PROJ-1 at abc1234"; assert_eq "$CODE" "0" "a marked brief"

t "PR comment: a human-review record needs --record"
: > "$ASDLC_FIXTURE_LOG"
REC="[asdlc] Human review: hunks a.py:1-2 at 0123456789abcdef0123456789abcdef01234567"
run "$S/bb-pr-comment.sh" 7 "$REC"
assert_eq "$CODE" "2" "without --record"; assert_contains "$ERR" "--record"; assert_eq "$(posts)" "[]" "no POST"
run "$S/bb-pr-comment.sh" 7 "[asdlc] Human review:x"; assert_eq "$CODE" "2" "prefix alone"
run "$S/bb-pr-comment.sh" 7 --record "$REC"
assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "with --record"
assert_eq "$(posts | jq -r '.[0].body.content.raw')" "$REC" "posted as given"
run "$S/bb-pr-comment.sh" 7 --record "plain"; assert_eq "$CODE" "2" "--record does not waive the marker"
run "$S/bb-pr-comment.sh" 7 "[asdlc] mentions Human review: later"; assert_eq "$CODE" "0" "only the prefix is reserved"

t "PR comment --file: reads a regular file under plans/"
sandbox; use_fixtures basic
mkdir -p plans/PROJ-1; printf '[asdlc] Reviewer brief — PROJ-1 at abc1234\n\nbody line\n' > plans/PROJ-1/review-brief.md
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/review-brief.md
assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "relative"
assert_eq "$(posts | jq -r '.[0].body.content.raw')" "$(printf '[asdlc] Reviewer brief — PROJ-1 at abc1234\n\nbody line')" "file text posted"
assert_not_contains "$OUT$ERR" "body line" "text never printed"
run "$S/bb-pr-comment.sh" --file "$SB/plans/PROJ-1/review-brief.md" 7; assert_eq "$CODE" "0" "absolute path under plans/, flags first"
printf 'no marker\n' > plans/PROJ-1/bad.md
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/bad.md; assert_eq "$CODE" "2" "the marker rule applies to a file"
printf '%s\n' "$REC" > plans/PROJ-1/rec.md
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/rec.md; assert_eq "$CODE" "2" "record file without --record"
run "$S/bb-pr-comment.sh" 7 --record --file plans/PROJ-1/rec.md; assert_eq "$CODE" "0" "record file with --record"
run "$S/bb-pr-comment.sh" 7 --file; assert_eq "$CODE" "2" "--file needs a path"
run "$S/bb-pr-comment.sh" 7 "[asdlc] x" --file plans/PROJ-1/review-brief.md; assert_eq "$CODE" "2" "text and --file"

t "PR comment --file refusals: symlink, outside plans/, empty, too large (nothing posted)"
: > "$ASDLC_FIXTURE_LOG"
ln -s review-brief.md plans/PROJ-1/link.md
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/link.md; assert_eq "$CODE" "2" "symlinked file"; assert_contains "$ERR" "symlink"
mkdir -p real; printf '[asdlc] x\n' > real/f.md; ln -s ../real plans/PROJ-2
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-2/f.md; assert_eq "$CODE" "2" "symlinked directory"; assert_contains "$ERR" "symlink"
# A glob-like part is checked as written, not glob-expanded (expansion is relative to the cwd, so an
# x here would turn the symlinked plans/[x] into plans/x and skip its check).
mkdir -p x; ln -s ../real "plans/[x]"
run "$S/bb-pr-comment.sh" 7 --file 'plans/[x]/f.md'; assert_eq "$CODE" "2" "glob-named symlinked directory"; assert_contains "$ERR" "symlink"
printf '[asdlc] x\n' > outside.md
run "$S/bb-pr-comment.sh" 7 --file outside.md; assert_eq "$CODE" "2" "outside plans/"; assert_contains "$ERR" "outside plans/"
run "$S/bb-pr-comment.sh" 7 --file "$SB/outside.md"; assert_eq "$CODE" "2" "absolute outside plans/"
run "$S/bb-pr-comment.sh" 7 --file /etc/hostname; assert_eq "$CODE" "2" "absolute elsewhere"
run "$S/bb-pr-comment.sh" 7 --file plans/../outside.md; assert_eq "$CODE" "2" "dot-dot"; assert_contains "$ERR" "plain path"
run "$S/bb-pr-comment.sh" 7 --file plans//PROJ-1/review-brief.md; assert_eq "$CODE" "2" "double slash"
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1; assert_eq "$CODE" "2" "a directory"
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/missing.md; assert_eq "$CODE" "2" "missing"
: > plans/PROJ-1/empty.md
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/empty.md; assert_eq "$CODE" "2" "empty"; assert_contains "$ERR" "empty"
{ printf '[asdlc] big\n'; head -c 32768 /dev/zero | tr '\0' 'a'; } > plans/PROJ-1/big.md
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/big.md; assert_eq "$CODE" "2" "over 32 KB"; assert_contains "$ERR" "limit"
{ printf '[asdlc] '; head -c 32760 /dev/zero | tr '\0' 'a'; } > plans/PROJ-1/edge.md
run "$S/bb-pr-comment.sh" 7 --file plans/PROJ-1/edge.md; assert_eq "$CODE" "0" "exactly 32768 bytes"
assert_eq "$(posts | jq 'length')" "1" "only the edge file was posted"

t "failed write exits non-zero with the service's message"
mkdir -p fx/bb/repositories/acme/widgets/pullrequests/7
echo 401 > fx/bb/repositories/acme/widgets/pullrequests/7/comments.POST.code
echo '{"error":{"message":"Token is invalid"}}' > fx/bb/repositories/acme/widgets/pullrequests/7/comments.POST.json
run "$S/bb-pr-comment.sh" 7 "[asdlc] x"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "Bitbucket returned HTTP 401"
assert_contains "$ERR" "Token is invalid"; assert_contains "$ERR" "BB_AUTH=basic"

t "Bitbucket scripts need the workspace and repo"
sandbox 'BB_REPO='; use_fixtures basic
run "$S/bb-open-pr.sh" a b
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "BB_REPO is not set"

# ---- the same writes over the Atlassian MCP: no token, no REST call ----------------------------
# The captures are synthetic: what the hook would have stored for the calls the scripts printed.
export ASDLC_JIRA_MCP_SERVER=fixture_atlassian
unset JIRA_EMAIL JIRA_TOKEN
mkcap() {  # <KEY> <tool> <role> <response json> [nonce override]: a capture under the open request
  jq -n --slurpfile r "plans/$1/.mcp/$SESS/request.json" --arg tn "mcp__fixture_atlassian__$2" --arg role "$3" --argjson resp "$4" --arg n "${5:-}" '
    {nonce: (if $n == "" then $r[0].nonce else $n end), tool_name: $tn, session_id: "s", captured_epoch: ($r[0].created_epoch + 1),
     role: $role, response: $resp}' > "plans/$1/.mcp/$SESS/cap-$RANDOM$RANDOM.json"
}
status_resp() { jq -nc --arg k "$1" --arg s "$2" '{issues: {nodes: [{key: $k, fields: {status: {name: $s}}}]}}'; }
TRANSITIONS='{"transitions":[{"id":"11","name":"Back to backlog","to":{"name":"To Do"}},{"id":"21","name":"Start work","to":{"name":"In Progress"}},{"id":"31","name":"Ready for QA","to":{"name":"QA"}}]}'
no_rest() { assert_file "${ASDLC_FIXTURE_LOG:-/nonexistent}"; assert_eq "$(requests)" "[]" "no REST request"; }

t "transition --mcp-args opens a request and prints the two read calls; no network"
sandbox; use_fixtures basic
run "$S/jira-transition.sh" --mcp-args PROJ-1
assert_eq "$CODE" "0" "exit"; assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "2" "two lines"
assert_eq "$(printf '%s\n' "$OUT" | sed -n 1p | jq -c '[.tool, .args.cloudId, .args.issueIdOrKey, .args.fields, .args.responseContentFormat]')" \
  '["mcp__fixture_atlassian__getJiraIssue","example.atlassian.net","PROJ-1",["status"],"markdown"]' "first call"
assert_eq "$(printf '%s\n' "$OUT" | sed -n 2p | jq -c '[.tool, .args]')" \
  '["mcp__fixture_atlassian__getTransitionsForJiraIssue",{"cloudId":"example.atlassian.net","issueIdOrKey":"PROJ-1"}]' "second call"
assert_eq "$(jq -r '.kind' plans/PROJ-1/.mcp/$SESS/request.json)" "transition" "request purpose"
no_rest

t "transition --from-mcp: ALREADY when the ticket is in the target status (case-insensitive), request closed"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'In Progress')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 "in PROGRESS"
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" 'ALREADY "In Progress"'
assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "request and captures gone"
no_rest

t "transition --from-mcp: TRANSITION <id> and the transitionJiraIssue args, by name and by :alias"
sandbox 'STATUS_TESTING=QA'; use_fixtures basic
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 :testing
assert_eq "$CODE" "0" "exit"; assert_eq "$(printf '%s\n' "$OUT" | sed -n 1p)" "TRANSITION 31" "line 1"
assert_eq "$(printf '%s\n' "$OUT" | sed -n 2p)" \
  '{"tool":"mcp__fixture_atlassian__transitionJiraIssue","args":{"cloudId":"example.atlassian.net","issueIdOrKey":"PROJ-1","transition":{"id":"31"}}}' "line 2"
assert_eq "$(ls "plans/PROJ-1/.mcp/$SESS" | tr '\n' ' ')" "request.json " "captures used up, request kept for the write"
run "$S/jira-transition.sh" --from-mcp PROJ-1 :testing
assert_eq "$CODE" "1" "a second read without new captures fails"; assert_contains "$ERR" "no valid issue capture" "reason"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 "Back to backlog"
assert_eq "$(printf '%s\n' "$OUT" | sed -n 1p)" "TRANSITION 11" "by transition name"
no_rest

t "transition --from-mcp: an unknown target lists the transitions on stderr and exits 1"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 Done
assert_eq "$CODE" "1" "exit"; assert_eq "$OUT" "" "nothing on stdout"
assert_contains "$ERR" "No transition to \"Done\"" "message"; assert_contains "$ERR" "Start work  ->  In Progress" "listing"
run "$S/jira-transition.sh" --from-mcp PROJ-1 :bogus
assert_eq "$CODE" "1" "alias exit"; assert_contains "$ERR" "unknown status alias"

t "transition --from-mcp refuses a capture for another ticket, another nonce, a wrong purpose, an expiry, a missing read"
sandbox; use_fixtures basic
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
run "$S/jira-transition.sh" --mcp-args PROJ-2 >/dev/null
# PROJ-2's request and captures dropped into PROJ-1's directory
mkcap PROJ-2 getJiraIssue issue "$(status_resp PROJ-2 'To Do')"
mkcap PROJ-2 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
rm -rf plans/PROJ-1/.mcp; cp -R plans/PROJ-2/.mcp plans/PROJ-1/.mcp
run "$S/jira-transition.sh" --from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "a request and captures made for another key"; assert_contains "$ERR" "unreadable" "reason"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-9 'To Do')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "an issue capture for another key under the right request"; assert_contains "$ERR" "no valid issue capture"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')" aaaaaaaaaaaaaaaa
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "another nonce"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
run "$S/jira-transition.sh" --from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "the transitions read is missing"; assert_contains "$ERR" "no valid getTransitionsForJiraIssue capture"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
jq '.expires_epoch = (now | floor) - 1' plans/PROJ-1/.mcp/$SESS/request.json > r.tmp && mv r.tmp plans/PROJ-1/.mcp/$SESS/request.json
run "$S/jira-transition.sh" --from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "expired"; assert_contains "$ERR" "expired"
run "$S/jira-context.sh" mcp-request PROJ-1 --for comment >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "a comment request"; assert_contains "$ERR" "is for comment, not transition"
run "$S/jira-transition.sh" --from-mcp PROJ-1; assert_eq "$CODE" "1" "no target"
run "$S/jira-transition.sh" --mcp-args '../x'; assert_eq "$CODE" "1" "bad key"; assert_contains "$ERR" "not a Jira key"
no_rest

t "transition --verify-args prints the one status read of the open request; no network"
sandbox; use_fixtures basic
run "$S/jira-transition.sh" --verify-args PROJ-1
assert_eq "$CODE" "1" "no request open"; assert_contains "$ERR" "no open MCP request for PROJ-1"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 "In Progress"; assert_eq "$(printf '%s\n' "$OUT" | sed -n 1p)" "TRANSITION 21" "write step"
run "$S/jira-transition.sh" --verify-args PROJ-1
assert_eq "$CODE" "0" "exit"; assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "1" "one line"
assert_eq "$OUT" '{"tool":"mcp__fixture_atlassian__getJiraIssue","args":{"cloudId":"example.atlassian.net","issueIdOrKey":"PROJ-1","fields":["status"],"responseContentFormat":"markdown","updateHistory":false}}' "the call"
assert_file plans/PROJ-1/.mcp/$SESS/request.json
run "$S/jira-transition.sh" --verify-args '../x'; assert_eq "$CODE" "1" "bad key"; assert_contains "$ERR" "not a Jira key"
no_rest

t "transition --verify-from-mcp: MOVED when the read-back status is the target (case-insensitive); request closed"
run "$S/jira-transition.sh" --verify-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'in PROGRESS')"
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" 'MOVED "in PROGRESS"'
assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "request and captures gone"
no_rest

t "transition --verify-from-mcp: NOT MOVED (exit 3) when the status is still the old one; an alias target resolves"
sandbox 'STATUS_TESTING=QA'; use_fixtures basic
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
mkcap PROJ-1 getTransitionsForJiraIssue getTransitionsForJiraIssue "$TRANSITIONS"
run "$S/jira-transition.sh" --from-mcp PROJ-1 :testing >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'To Do')"
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 :testing
assert_eq "$CODE" "3" "exit"; assert_eq "$OUT" "" "nothing on stdout"
assert_eq "$ERR" 'NOT MOVED: status is "To Do", expected "QA"' "message"
assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "request closed"
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'QA')"
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 :testing; assert_eq "$CODE/$OUT" '0/MOVED "QA"' "alias resolved"
no_rest

t "transition --verify-from-mcp refuses a missing capture, a capture for another ticket, an old nonce, a wrong purpose, no target"
sandbox; use_fixtures basic
run "$S/jira-transition.sh" --mcp-args PROJ-1 >/dev/null
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "no capture"; assert_contains "$ERR" "no valid issue capture"; assert_file plans/PROJ-1/.mcp/$SESS/request.json
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-2 'In Progress')"
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 "In Progress"; assert_eq "$CODE" "1" "another ticket's capture"
rm -f plans/PROJ-1/.mcp/$SESS/cap-*.json
mkcap PROJ-1 getJiraIssue issue "$(status_resp PROJ-1 'In Progress')" 0123456789abcdef
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 "In Progress"; assert_eq "$CODE" "1" "another nonce"
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1; assert_eq "$CODE" "1" "no target"
run "$S/jira-context.sh" mcp-request PROJ-1 --for comment >/dev/null
run "$S/jira-transition.sh" --verify-from-mcp PROJ-1 "In Progress"
assert_eq "$CODE" "1" "a comment request"; assert_contains "$ERR" "is for comment, not transition"
no_rest

t "transition: the REST form still works with no MCP at all (the fallback)"
sandbox; use_fixtures basic; after_status PROJ-1 "In Progress"
run "$S/jira-transition.sh" PROJ-1 "In Progress"
assert_eq "$OUT" 'Moved PROJ-1 to "In Progress"'

t "notify --adf: the ADF body starts with the marker, then the mentions; no network, a comment request is opened"
sandbox 'NOTIFY_ACCOUNT_IDS= acc-1 , acc-2 ,'; use_fixtures basic
run "$S/jira-notify.sh" --adf PROJ-1 "Ready."
assert_eq "$CODE" "0" "exit"
assert_eq "$(jq -c '.content[0].content' <<<"$OUT")" \
  '[{"type":"text","text":"[asdlc] Ready. "},{"type":"mention","attrs":{"id":"acc-1"}},{"type":"mention","attrs":{"id":"acc-2"}}]' "content"
assert_eq "$(jq -r '[.type, .version] | join(" ")' <<<"$OUT")" "doc 1" "a doc"
assert_eq "$(jq -r '.content[0].content[0].text | startswith("[asdlc] ")' <<<"$OUT")" "true" "starts with the marker and a space"
assert_contains "$ERR" "mcp__fixture_atlassian__addCommentToJiraIssue" "stderr names the tool"
assert_contains "$ERR" '"cloudId":"example.atlassian.net"' "stderr names the cloudId"
assert_eq "$(jq -r '.kind' plans/PROJ-1/.mcp/$SESS/request.json)" "comment" "request"
no_rest
run "$S/jira-notify.sh" --adf PROJ-1
assert_contains "$(jq -r '.content[0].content[0].text' <<<"$OUT")" "Moved to Testing" "default note"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1' 'PIPELINE_COMMENT_MARKER=[bot]'; use_fixtures basic
run "$S/jira-notify.sh" --adf PROJ-1 "Hi"
assert_eq "$(jq -r '.content[0].content[0].text' <<<"$OUT")" "[bot] Hi " "custom marker"

t "notify --adf: an empty or blank marker is refused before any output or request"
for m in '' '  '; do
  sandbox 'NOTIFY_ACCOUNT_IDS=acc-1' "PIPELINE_COMMENT_MARKER=$m"; use_fixtures basic
  run "$S/jira-notify.sh" --adf PROJ-1 "x"
  assert_eq "$CODE" "1" "exit [$m]"; assert_contains "$ERR" "PIPELINE_COMMENT_MARKER" "reason [$m]"; assert_eq "$OUT" "" "no output [$m]"
  assert_eq "$(ls plans 2>/dev/null)" "" "no request [$m]"
done
sandbox; use_fixtures basic
run "$S/jira-notify.sh" --adf PROJ-1
assert_eq "$CODE" "1" "no people"; assert_contains "$ERR" "NOTIFY_ACCOUNT_IDS"; assert_eq "$OUT" "" "no output"; assert_eq "$(ls plans 2>/dev/null)" "" "no request"

t "notify --from-mcp prints the recorded comment id; --watchers is REST when a login is ready, else skipped"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1'; use_fixtures basic
run "$S/jira-notify.sh" --from-mcp PROJ-1
assert_eq "$CODE" "1" "no request"; assert_contains "$ERR" "check the ticket before posting again"
run "$S/jira-notify.sh" --adf PROJ-1 "x" >/dev/null 2>&1
mkcap PROJ-1 addCommentToJiraIssue addCommentToJiraIssue '{"id":"10042"}'
run "$S/jira-notify.sh" --from-mcp PROJ-1
assert_eq "$CODE/$OUT" "0/COMMENT 10042" "id"
assert_eq "$(ls -A plans/PROJ-1 2>/dev/null)" "" "closed"
run env -u ASDLC_FIXTURES "$S/jira-notify.sh" --watchers PROJ-1
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "watchers skipped" "no login: skipped"
assert_eq "$(posts)" "[]" "no POST"
run env ASDLC_FIXTURES="$SB/fx" "$S/jira-notify.sh" --watchers PROJ-1
assert_contains "$OUT" "Watchers added" "login ready"
assert_eq "$(posts | jq -c '[.[] | select(.path | endswith("/watchers")) | .body]')" '["acc-1"]' "watchers over REST"
assert_eq "$(posts | jq -c '[.[] | select(.path | endswith("/comment"))]')" "[]" "no comment over REST"


t "PR comment: --fixtures and --conf are refused without the opt-in, nothing posted (SF-1)"
sandbox; use_fixtures basic; : > "$ASDLC_FIXTURE_LOG"
run env -u ASDLC_TEST_FIXTURE_CHECK "$S/bb-pr-comment.sh" --fixtures "$SB/fx" 7 "[asdlc] hi"
assert_eq "$CODE" "2" "--fixtures exit"; assert_contains "$ERR" "test modes"; assert_eq "$(posts)" "[]" "no POST"
run env -u ASDLC_TEST_FIXTURE_CHECK "$S/bb-pr-comment.sh" 7 "[asdlc] hi"
assert_eq "$CODE" "2" "ASDLC_FIXTURES exit"; assert_eq "$(posts)" "[]" "no POST (env)"
run env -u ASDLC_TEST_FIXTURE_CHECK -u ASDLC_FIXTURES "$S/bb-pr-comment.sh" --conf "$SB/.asdlc/jira.conf" 7 "[asdlc] hi"
assert_eq "$CODE" "2" "--conf exit"; assert_contains "$ERR" "test modes"

t "PR comment --file: a file over 32768 bytes is refused (read once, capped)"
sandbox; use_fixtures basic; mkdir -p plans
{ printf '[asdlc] big\n'; head -c 32800 /dev/zero | tr '\0' 'a'; } > plans/big.md
run "$S/bb-pr-comment.sh" 7 --file plans/big.md; assert_eq "$CODE" "2" "over the limit"; assert_contains "$ERR" "32768"
{ printf '[asdlc] ok\n'; head -c 32700 /dev/zero | tr '\0' 'a'; } > plans/ok.md
run "$S/bb-pr-comment.sh" 7 --file plans/ok.md; assert_eq "$CODE" "0" "under the limit"
: > plans/empty.md; run "$S/bb-pr-comment.sh" 7 --file plans/empty.md; assert_eq "$CODE" "2" "empty"

t "PR open --description-file: REST body carries the file text; no flag, no description key"
sandbox; use_fixtures basic
mkdir -p plans/PROJ-1; printf 'Why: "quoted" \\ back\n\nline three\n' > plans/PROJ-1/pr-description.md
want="$(printf 'Why: "quoted" \\ back\n\nline three\n')"
D=plans/PROJ-1/pr-description.md
run "$S/bb-open-pr.sh" --description-file $D feature/PROJ-1-x "T"
assert_eq "$CODE" "0" "flag first"; assert_eq "$(posts | jq -r '.[0].body.description')" "$want" "description is the file bytes"
assert_not_contains "$OUT$ERR" "line three" "text never printed"
: > "$ASDLC_FIXTURE_LOG"; run "$S/bb-open-pr.sh" feature/PROJ-1-x "T" release --description-file $D
assert_eq "$CODE" "0" "flag last"; assert_eq "$(posts | jq -r '.[0].body.description')" "$want" "flag after the positionals: text"; assert_eq "$(posts | jq -r '.[0].body.destination.branch.name')" "release" "flag after the positionals: dest"
: > "$ASDLC_FIXTURE_LOG"; run "$S/bb-open-pr.sh" feature/PROJ-1-x "T" --description-file $D release
assert_eq "$(posts | jq -r '.[0].body.description')" "$want" "flag in the middle: text"; assert_eq "$(posts | jq -r '.[0].body.destination.branch.name')" "release" "flag in the middle: dest"
: > "$ASDLC_FIXTURE_LOG"; run "$S/bb-open-pr.sh" feature/PROJ-1-x "T"
assert_eq "$(posts | jq -c '.[0].body | keys')" '["close_source_branch","destination","source","title"]' "no flag: no description key"

t "PR open --description-file refusals: nothing is requested"
sandbox; use_fixtures basic; : > "$ASDLC_FIXTURE_LOG"
mkdir -p plans/PROJ-1 real; printf 'body\n' > plans/PROJ-1/d.md; : > plans/PROJ-1/empty.md
ln -s d.md plans/PROJ-1/link.md; ln -s ../real plans/PROJ-2; printf 'x\n' > real/f.md; printf 'x\n' > outside.md
head -c 32769 /dev/zero | tr '\0' 'a' > plans/PROJ-1/big.md; head -c 32768 /dev/zero | tr '\0' 'a' > plans/PROJ-1/edge.md
for bad in plans/PROJ-1/missing.md plans/PROJ-1/empty.md plans/PROJ-1/big.md plans/PROJ-1/link.md plans/../outside.md \
           "$SB/outside.md" outside.md /etc/hostname plans/PROJ-2/f.md plans/PROJ-1; do
  run "$S/bb-open-pr.sh" --description-file "$bad" feature/x "T"
  assert_eq "$CODE" "2" "refused: $bad"; assert_contains "$ERR" "--description-file:" "prefix: $bad"
done
run "$S/bb-open-pr.sh" feature/x "T" --description-file; assert_eq "$CODE" "2" "flag without a path"
printf 'key AKIA%s here\n' ABCDEFGHIJKLMNOP > plans/PROJ-1/secret.md
run "$S/bb-open-pr.sh" --description-file plans/PROJ-1/secret.md feature/x "T"
assert_eq "$CODE" "2" "secret in the description: refused"; assert_contains "$ERR" "--description-file:" "secret: prefix"
assert_not_contains "$OUT$ERR" "AKIA" "secret never printed"
assert_eq "$(requests)" "[]" "no request was made"
run "$S/bb-open-pr.sh" --description-file plans/PROJ-1/edge.md feature/x "T"; assert_eq "$CODE" "0" "exactly 32768 bytes"

# ---- the questions comment (M4b S3 Task 1): jira-notify.sh --questions / --questions-adf / --from-mcp ----
QSTATE='{"mode":"strict","template":"bug","verdict":"needs-info","missing":["What should happen","How to reproduce"]}'
qstate() {  # [json]: write plans/PROJ-1/ticket-check.json the way the check does
  run bash -c '. "$1/ticket-state-lib.sh"; tc_state_write PROJ-1 "$2"' _ "$S" "${1:-$QSTATE}"; assert_eq "$CODE" "0" "state written"
}
qtag() { bash -c '. "$1/ticket-state-lib.sh"; tc_questions_tag "What should happen" "How to reproduce"' _ "$S"; }
qcomments() { posts | jq -c '[.[] | select(.path == "/rest/api/3/issue/PROJ-1/comment")]'; }

t "notify --questions (REST): one POST, marker first, tag last, no mention, no watcher, no NOTIFY_ACCOUNT_IDS; the id is recorded"
sandbox; use_fixtures basic; qstate
printf '{"id":"10099"}' > fx/jira/rest/api/3/issue/PROJ-1/comment.POST.json
run "$S/jira-notify.sh" --questions PROJ-1
assert_eq "$CODE/$OUT" "0/COMMENT 10099" "exit and output (NOTIFY_ACCOUNT_IDS is not set)"
assert_eq "$(posts | jq 'length')" "1" "exactly one POST"
assert_eq "$(qcomments | jq 'length')" "1" "to the comment path"
assert_eq "$(qcomments | jq -r '.[0].body.body.content[0].content[0].text | startswith("[asdlc] This ticket is missing parts of the team")')" "true" "marker first"
assert_eq "$(qcomments | jq -r '.[0].body.body.content[-1].content[0].text')" "asdlc-check: $(qtag)" "tag last"
assert_not_contains "$(qcomments)" "mention" "no mention"
assert_eq "$(posts | jq '[.[] | select(.path | endswith("/watchers"))] | length')" "0" "no watcher POST"
assert_eq "$(jq -c '.comment | [.tag, .id]' plans/PROJ-1/ticket-check.json)" "[\"$(qtag)\",\"10099\"]" "id recorded by jira-notify itself"
: > "$ASDLC_FIXTURE_LOG"
run "$S/jira-notify.sh" --questions PROJ-1
assert_eq "$CODE/$OUT" "0/ALREADY_POSTED 10099" "second call: its own word, exit 0"
assert_eq "$(posts)" "[]" "no second POST"
qstate '{"missing":["Goal","How to reproduce"]}'
run "$S/jira-notify.sh" --questions PROJ-1
assert_eq "$CODE/$OUT" "0/COMMENT 10099" "a changed list has another tag, so it posts again"
assert_eq "$(posts | jq 'length')" "1" "one POST for the new list"

t "notify --questions (REST): a response without an id records unknown; HTTP 500 records nothing; HTTP 000 says never post by hand"
sandbox; use_fixtures basic; qstate
run "$S/jira-notify.sh" --questions PROJ-1
assert_eq "$CODE/$OUT" "0/COMMENT unknown" "no id in the answer"
assert_eq "$(jq -r '.comment.id' plans/PROJ-1/ticket-check.json)" "unknown" "recorded as unknown"
run "$S/jira-notify.sh" --questions PROJ-1; assert_eq "$OUT" "ALREADY_POSTED unknown" "and the tag still de-dups"
sandbox; use_fixtures basic; qstate
printf '500' > fx/jira/rest/api/3/issue/PROJ-1/comment.POST.code; printf '{}' > fx/jira/rest/api/3/issue/PROJ-1/comment.POST.json
run "$S/jira-notify.sh" --questions PROJ-1
assert_eq "$CODE" "1" "HTTP 500: exit 1"; assert_not_contains "$OUT" "COMMENT" "nothing posted on stdout"; assert_not_contains "$OUT" "ALREADY_POSTED" "never the already-posted word"
assert_eq "$(jq -r '.comment' plans/PROJ-1/ticket-check.json)" "null" "nothing recorded"
printf '000' > fx/jira/rest/api/3/issue/PROJ-1/comment.POST.code
run "$S/jira-notify.sh" --questions PROJ-1
assert_eq "$CODE" "1" "HTTP 000: exit 1"; assert_contains "$ERR" "may have been posted" "says so"
assert_contains "$ERR" "by its tag" "the next run finds it by its tag"; assert_contains "$ERR" "Never post it again by hand" "and never by hand"
assert_eq "$(jq -r '.comment' plans/PROJ-1/ticket-check.json)" "null" "nothing recorded"

t "notify --questions: no pending questions is a refusal (exit 2, nothing posted); a bad key or marker is exit 1"
sandbox; use_fixtures basic
run "$S/jira-notify.sh" --questions PROJ-1; assert_eq "$CODE" "2" "no state file"; assert_eq "$(posts)" "[]" "no POST"
qstate '{"template":"bug","missing":[]}'
run "$S/jira-notify.sh" --questions PROJ-1; assert_eq "$CODE" "2" "nothing missing"; assert_eq "$(posts)" "[]" "no POST"
qstate '{"template":"task","missing":["Goal"]}'
run "$S/jira-notify.sh" --questions PROJ-1; assert_eq "$CODE" "2" "a template that is not bug or feature"
run "$S/jira-notify.sh" --questions notakey; assert_eq "$CODE" "1" "a bad key"
sandbox 'PIPELINE_COMMENT_MARKER='; use_fixtures basic; qstate
run "$S/jira-notify.sh" --questions PROJ-1; assert_eq "$CODE" "1" "an empty marker"; assert_eq "$(posts)" "[]" "no POST"
sandbox; use_fixtures basic; qstate
run env -u ASDLC_FIXTURES -u JIRA_EMAIL -u JIRA_TOKEN "$S/jira-notify.sh" --questions PROJ-1
assert_eq "$CODE" "1" "no Jira login: a setup problem (exit 1)"; assert_not_contains "$OUT" "COMMENT" "not posted"

t "notify --questions / --questions-adf refuse (exit 2, nothing posted) unless the state's verdict is needs-info"
sandbox; use_fixtures basic
for v in '"verdict":"plan"' '"verdict":null' '"verdict":"blocked"'; do
  qstate "{\"mode\":\"strict\",\"template\":\"bug\",$v,\"missing\":[\"What should happen\"]}"
  for m in --questions --questions-adf; do
    run "$S/jira-notify.sh" $m PROJ-1; assert_eq "$CODE" "2" "$m with $v"; assert_eq "$(posts)" "[]" "no POST ($m, $v)"
    assert_contains "$ERR" "verdict is not needs-info" "says why ($m, $v)"
  done
done
assert_eq "$(ls -A plans/PROJ-1/.mcp 2>/dev/null)" "" "no MCP request was opened"
qstate; run "$S/jira-notify.sh" --questions PROJ-1; assert_eq "$CODE" "0" "a needs-info verdict posts"

t "notify --questions-adf (MCP): the request carries questions_tag, the body is on stdout, no REST, no watcher"
sandbox; use_fixtures basic; qstate
run "$S/jira-notify.sh" --questions-adf PROJ-1; assert_eq "$CODE" "0" "exit (NOTIFY_ACCOUNT_IDS is not set)"; QADF="$OUT"
assert_eq "$(jq -r '.questions_tag' plans/PROJ-1/.mcp/$SESS/request.json)" "$(qtag)" "the request carries the tag"
assert_eq "$(jq -r '.kind' plans/PROJ-1/.mcp/$SESS/request.json)" "comment" "a comment request"
assert_eq "$(jq -r '.content[0].content[0].text | startswith("[asdlc] ")' <<<"$QADF")" "true" "marker first"
assert_eq "$(jq -r '.content[-1].content[0].text' <<<"$QADF")" "asdlc-check: $(qtag)" "tag last"
assert_contains "$ERR" "mcp__fixture_atlassian__addCommentToJiraIssue" "stderr names the tool"
assert_not_contains "$ERR$OUT" "watcher" "no watchers step"
no_rest
mkcap PROJ-1 addCommentToJiraIssue addCommentToJiraIssue '{"id":"10042"}'
run "$S/jira-notify.sh" --from-mcp PROJ-1
assert_eq "$CODE/$OUT" "0/COMMENT 10042" "--from-mcp prints COMMENT <id>"
assert_eq "$(jq -c '.comment | [.tag, .id]' plans/PROJ-1/ticket-check.json)" "[\"$(qtag)\",\"10042\"]" "and records the id"
assert_eq "$(ls -A plans/PROJ-1/.mcp 2>/dev/null)" "" "the request is closed"
run "$S/jira-notify.sh" --questions-adf PROJ-1
assert_eq "$CODE/$OUT" "0/ALREADY_POSTED 10042" "the same list again: ALREADY_POSTED on stdout"
assert_eq "$(ls -A plans/PROJ-1/.mcp 2>/dev/null)" "" "and no request was opened"
t "notify --questions-adf: --from-mcp records unknown when the hook kept no id; a plain --adf request records nothing"
sandbox 'NOTIFY_ACCOUNT_IDS=acc-1'; use_fixtures basic; qstate
run "$S/jira-notify.sh" --questions-adf PROJ-1 >/dev/null 2>&1
mkcap PROJ-1 addCommentToJiraIssue addCommentToJiraIssue '{"id":null}'
run "$S/jira-notify.sh" --from-mcp PROJ-1; assert_eq "$CODE/$OUT" "0/COMMENT unknown" "no id kept"
assert_eq "$(jq -r '.comment.id' plans/PROJ-1/ticket-check.json)" "unknown" "recorded as unknown"
qstate '{"comment":null}'
run "$S/jira-notify.sh" --adf PROJ-1 "x" >/dev/null 2>&1; assert_eq "$(jq -r 'has("questions_tag")' plans/PROJ-1/.mcp/$SESS/request.json)" "false" "a mention request has no tag"
mkcap PROJ-1 addCommentToJiraIssue addCommentToJiraIssue '{"id":"5"}'
run "$S/jira-notify.sh" --from-mcp PROJ-1; assert_eq "$OUT" "COMMENT 5" "as today"
assert_eq "$(jq -r '.comment' plans/PROJ-1/ticket-check.json)" "null" "no questions record from a mention comment"

t "notify --questions-adf: a refused request is never ALREADY_POSTED (no session: non-zero, nothing on stdout)"
sandbox; use_fixtures basic; qstate
run env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID ASDLC_SESSION_COMM=no-such-session-process "$S/jira-notify.sh" --questions-adf PROJ-1
assert_eq "$CODE" "2" "mcp-request's own code"; assert_eq "$OUT" "" "nothing on stdout, so not posted"
qstate '{"comment":{"tag":"deadbeef","id":"7","posted_at":"x"}}'
run "$S/jira-notify.sh" --questions-adf PROJ-1; assert_not_contains "$OUT" "ALREADY_POSTED" "a recorded tag for another list does not count"; assert_eq "$CODE" "0" "a new request"
run "$S/jira-context.sh" mcp-request PROJ-1 --for comment --tag nothex; assert_eq "$CODE" "2" "a bad --tag is a usage error"
run "$S/jira-context.sh" mcp-request PROJ-1 --for fetch --tag deadbeef; assert_eq "$CODE" "2" "--tag is for comment only"
run "$S/jira-context.sh" mcp-request PROJ-1 --for comment --tag deadbeef; assert_eq "$CODE" "0" "a good --tag"
assert_eq "$(jq -r '.questions_tag' plans/PROJ-1/.mcp/$SESS/request.json)" "deadbeef" "carried"

t "the mention modes still need NOTIFY_ACCOUNT_IDS; the questions modes do not (critic #9)"
sandbox; use_fixtures basic; qstate
for m in "" --adf --watchers; do
  run "$S/jira-notify.sh" $m PROJ-1; assert_eq "$CODE" "1" "mode [$m] needs it"; assert_contains "$ERR" "NOTIFY_ACCOUNT_IDS" "reason [$m]"
done
run "$S/jira-notify.sh" --questions-adf PROJ-1; assert_eq "$CODE" "0" "--questions-adf does not"

finish
