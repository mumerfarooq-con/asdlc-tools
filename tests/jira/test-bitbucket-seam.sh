#!/usr/bin/env bash
# The Bitbucket MCP seam (D-M7): BB_TRANSPORT, the profile file, bb-open-pr.sh / bb-pr-comment.sh
# --mcp-args and --from-mcp, and the capture hook's bb mode. Synthetic tool names, no network.
. "$(dirname "$0")/helpers.sh"
# The session these scripts and the hook see (never the developer's own; $$ stands in for the claude process).
BS=bb-seam-session; export CLAUDE_PID=$$ CLAUDE_CODE_SESSION_ID="$BS"
OPEN="$S/bb-open-pr.sh"; CMT="$S/bb-pr-comment.sh"; HOOK="$ROOT/plugins/asdlc/hooks/mcp-capture.sh"
PROFILE="$ROOT/plugins/asdlc/jira/mcp/bitbucket-test.json"
SRV=bbfixture
OT="mcp__${SRV}__testOpenPullRequest"; CT="mcp__${SRV}__testCreatePrComment"
URL="https://bitbucket.example.test/acme/widgets/pull-requests/42"
use_test_profile() { export ASDLC_BB_MCP_SERVER="$SRV" ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1; }
no_profile_env() { unset ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE; }
bbhook() {  # <stdin json> [mode]
  local in="$1"; shift
  run env CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "$1" | "$2" "${@:3}"' _ "$in" "$HOOK" "${@:-bb}"
}
hook_in() {  # <tool_name> <tool_input json> <response json|array> [session id, default this session's]
  jq -nc --arg tn "$1" --argjson ti "$2" --arg r "$3" --arg sid "${4:-$BS}" \
    '{session_id: $sid, cwd: "/x", hook_event_name: "PostToolUse", tool_name: $tn, tool_input: $ti,
      tool_response: [{type: "text", text: $r}], tool_use_id: "toolu_x"}'
}
# The request slots: open-<branch slug> for opening a PR (feature/x has a / so it gets a checksum), pr-<id> for a
# comment, each with @<session> after it: this session's slots end in @$BS.
OS="open-feature-x-$(printf '%s' feature/x | cksum | cut -d' ' -f1)@$BS"
reqargs() { jq -c '.args' "$SB/plans/.mcp/bb/${1:-$OS}/request.json"; }
ncap() { find "$SB/plans/.mcp/bb" -name 'cap-*.json' 2>/dev/null | grep -c . || true; }
receipt() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.updatedMCPToolOutput // empty' 2>/dev/null; }
OK_RESP="$(jq -nc --arg u "$URL" '{id: 42, title: "never stored", links: {html: {href: $u}}, description: "SENTINEL-PR-BODY"}')"

t "the profile file is valid, synthetic, and flagged test; the hook and lib name no tool of it"
jq -e '.test == true and .profile == "test" and (.open_pr.tool | test("^test")) and (.pr_comment.tool | test("^test"))' "$PROFILE" >/dev/null && ok || nok "profile shape"
for f in "$ROOT/plugins/asdlc/hooks/mcp-capture.sh" "$ROOT/plugins/asdlc/jira/scripts/lib.sh" "$ROOT/plugins/asdlc/hooks/hooks.json"; do
  assert_eq "$(grep -c 'testOpenPullRequest\|testCreatePrComment' "$f")" "0" "no hard-coded Bitbucket tool in $(basename "$f")"
done
assert_contains "$(jq -r '.hooks.PostToolUse[].hooks[].command' "$ROOT/plugins/asdlc/hooks/hooks.json")" "mcp-capture.sh\" bb" "bb mode registered"

t "transport validation: a bad value, a missing server, a missing or test-only profile all stop with a message"
sandbox 'BB_TRANSPORT=pigeon'; no_profile_env
run "$OPEN" --mcp-args feature/x "Add x"; assert_eq "$CODE" "2" "bad BB_TRANSPORT"; assert_contains "$ERR" "BB_TRANSPORT must be rest or mcp"
sandbox 'BB_TRANSPORT=mcp'
run "$OPEN" --mcp-args feature/x "Add x"; assert_eq "$CODE" "2" "no server"; assert_contains "$ERR" "needs ASDLC_BB_MCP_SERVER"
ASDLC_BB_MCP_SERVER=nosuch run "$OPEN" --mcp-args feature/x "Add x"
assert_eq "$CODE" "2" "no profile"; assert_contains "$ERR" "no Bitbucket MCP profile 'nosuch'"; assert_contains "$ERR" "BB_TRANSPORT=rest"
ASDLC_BB_MCP_SERVER=test run "$OPEN" --mcp-args feature/x "Add x"
assert_eq "$CODE" "2" "test profile without the allowance"; assert_contains "$ERR" "for tests only"
ASDLC_BB_MCP_SERVER=test run "$CMT" --mcp-args 7 "[asdlc] hi"; assert_eq "$CODE" "2" "comment: same"
ASDLC_BB_MCP_SERVER=test run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "from-mcp: same"; assert_contains "$ERR" "for tests only"
ASDLC_BB_MCP_SERVER='a b' run "$OPEN" --mcp-args feature/x "Add x"; assert_eq "$CODE" "2" "server name shape"
[ ! -e plans ] && ok || nok "no request was opened by a refused call"
use_test_profile
run "$OPEN" feature/x "Add x"; assert_eq "$CODE" "2" "a plain call under mcp never falls back to REST"; assert_contains "$ERR" "--mcp-args"
run "$CMT" 7 "hi"; assert_eq "$CODE" "2" "comment: plain call refused"
sandbox; use_test_profile
run "$OPEN" --mcp-args feature/x "Add x"; assert_eq "$CODE" "2" "rest: --mcp-args refused"; assert_contains "$ERR" "BB_TRANSPORT is rest"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "rest: --from-mcp refused"

t "default behaviour (rest) is unchanged: a plain call still goes over REST"
sandbox; use_fixtures basic; BITBUCKET_TOKEN=x run "$OPEN" feature/x "Add x"
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" " https://" "id and url"

t "open_pr --mcp-args: the request, and the one call printed"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
run "$OPEN" --mcp-args feature/x 'Add "x" & {title}'
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -r '.tool')" "$OT" "tool"
assert_eq "$(printf '%s' "$OUT" | jq -c '.args')" '{"workspace":"acme","repo_slug":"widgets","title":"Add \"x\" & {title}","source_branch":"feature/x","destination_branch":"main","description":"","close_source_branch":true}' "args (a literal brace title is data)"
assert_eq "$(jq -r '[.v, .kind, .op, .server, .tool, .id_path, .url_path] | join(" ")' "plans/.mcp/bb/$OS/request.json")" "1 bb open_pr $SRV testOpenPullRequest id links.html.href" "request"
assert_eq "$(jq '.expires_epoch - .created_epoch' "plans/.mcp/bb/$OS/request.json")" "600" "ten minutes"
run "$OPEN" --mcp-args feature/x "Add x" release; assert_eq "$(printf '%s' "$OUT" | jq -r '.args.destination_branch')" "release" "dest argument"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "no capture yet"; assert_contains "$ERR" "no valid capture"

t "open_pr: the hook captures only id and url, hands back a receipt, and --from-mcp keeps the '<id> <url>' contract"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
"$OPEN" --mcp-args feature/x "Add x" >/dev/null
bbhook "$(hook_in "$OT" "$(reqargs)" "$OK_RESP")"
assert_eq "$CODE" "0" "hook exit"; assert_contains "$(receipt)" "captured the Bitbucket response (id 42)" "receipt"
assert_not_contains "$OUT" "SENTINEL-PR-BODY" "response text"; assert_eq "$(ncap)" "1" "one capture"
assert_eq "$(jq -c '.response' plans/.mcp/bb/$OS/cap-*.json)" "{\"id\":\"42\",\"url\":\"$URL\"}" "only id and url stored"
assert_not_contains "$(cat plans/.mcp/bb/$OS/cap-*.json)" "SENTINEL-PR-BODY" "capture text"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE/$OUT" "0/42 $URL" "contract"
[ ! -e plans/.mcp/bb ] && ok || nok "request and capture used up"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "use once"

t "the default hook mode never touches a bb request, and bb mode never touches a Jira call"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
"$OPEN" --mcp-args feature/x "Add x" >/dev/null
bbhook "$(hook_in "$OT" "$(reqargs)" "$OK_RESP")" capture; assert_eq "$CODE/$OUT" "0/" "default mode: silent"; assert_eq "$(ncap)" "0" "no capture"
bbhook "$(hook_in "mcp__${SRV}__getJiraIssue" '{"issueIdOrKey":"PROJ-1"}' '{}')"; assert_eq "$CODE/$OUT" "0/" "another tool: silent"
bbhook "$(hook_in "mcp__other__testOpenPullRequest" "$(reqargs)" "$OK_RESP")"; assert_eq "$CODE/$OUT" "0/" "another server: silent"
assert_eq "$(ncap)" "0" "nothing stored"
sandbox; bbhook "$(hook_in "$OT" '{}' "$OK_RESP")"; assert_eq "$CODE/$OUT/$ERR" "0//" "no request: a no-op"
[ ! -e plans ] && ok || nok "no request: no files"

t "open_pr: rejections give a receipt with no response text and store nothing"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
"$OPEN" --mcp-args feature/x "Add x" >/dev/null
bbhook "$(hook_in "$OT" "$(reqargs | jq -c '.title = "other"')" "$OK_RESP")"
assert_contains "$(receipt)" "arguments differ"; assert_eq "$(ncap)" "0" "args differ: stored"
bbhook "$(hook_in "$OT" "$(reqargs)" '{"error":true,"message":"nope","statusCode":403}')"
assert_contains "$(receipt)" "tool reported an error"; assert_eq "$(ncap)" "0" "error: stored"
bbhook "$(hook_in "$OT" "$(reqargs)" '{"title":"SENTINEL-PR-BODY"}')"
assert_contains "$(receipt)" "no PR or comment id"; assert_not_contains "$OUT" "SENTINEL-PR-BODY" "no id: text"; assert_eq "$(ncap)" "0" "no id: stored"
bbhook "$(hook_in "$OT" "$(reqargs)" 'not json')"; assert_contains "$(receipt)" "not valid JSON"
bbhook "$(hook_in "$OT" "$(reqargs)" '{"id":"../../x","links":{"html":{"href":"https://a.test/p"}}}')"
assert_contains "$(receipt)" "no PR or comment id"; assert_eq "$(ncap)" "0" "bad id: stored"
ASDLC_MCP_MAX_BYTES=50 bbhook "$(hook_in "$OT" "$(reqargs)" "$OK_RESP")"; assert_contains "$(receipt)" "larger than the capture limit"
jq '.expires_epoch = 1' "plans/.mcp/bb/$OS/request.json" > r.tmp && mv r.tmp "plans/.mcp/bb/$OS/request.json"
bbhook "$(hook_in "$OT" "$(reqargs)" "$OK_RESP")"; assert_contains "$(receipt)" "request has expired"; assert_eq "$(ncap)" "0" "expired: stored"
"$OPEN" --mcp-args feature/x "Add x" >/dev/null; mv plans/.mcp/bb "$SB/real-bb"; ln -s "$SB/real-bb" plans/.mcp/bb
bbhook "$(hook_in "$OT" "$(reqargs)" "$OK_RESP")"; assert_contains "$(receipt)" "symbolic link"
rm plans/.mcp/bb; mv "$SB/real-bb" plans/.mcp/bb
mv "plans/.mcp/bb/$OS" "$SB/real-slot"; ln -s "$SB/real-slot" "plans/.mcp/bb/$OS"
bbhook "$(hook_in "$OT" "$(reqargs)" "$OK_RESP")"; assert_contains "$(receipt)" "symbolic link" "a symlinked slot"
assert_eq "$(find "$SB/real-slot" -name 'cap-*' | wc -l | tr -d ' ')" "0" "nothing written through the slot link"
rm "plans/.mcp/bb/$OS"; mv "$SB/real-slot" "plans/.mcp/bb/$OS"

t "open_pr: --from-mcp ignores a stale capture, another nonce, another tool, and a missing url; an expired request"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
"$OPEN" --mcp-args feature/x "Add x" >/dev/null
req="plans/.mcp/bb/$OS/request.json"; nonce="$(jq -r .nonce $req)"; created="$(jq -r .created_epoch $req)"
mkcap() {  # <file> <nonce> <tool_name> <captured_epoch> <response json>
  jq -n --arg n "$2" --arg t "$3" --argjson c "$4" --argjson r "$5" '{nonce:$n, tool_name:$t, session_id:"s", captured_epoch:$c, role:"bb", response:$r}' > "plans/.mcp/bb/$OS/$1"
}
mkcap cap-1-a.json "$nonce" "$OT" $((created - 5)) "{\"id\":\"1\",\"url\":\"$URL\"}"
mkcap cap-1-b.json "ffffffffffffffff" "$OT" $((created + 1)) "{\"id\":\"2\",\"url\":\"$URL\"}"
mkcap cap-1-c.json "$nonce" "mcp__${SRV}__somethingElse" $((created + 1)) "{\"id\":\"3\",\"url\":\"$URL\"}"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "none valid"; assert_not_contains "$OUT" "$URL" "nothing printed"
mkcap cap-1-d.json "$nonce" "$OT" $((created + 1)) '{"id":"4","url":""}'
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "no url"; assert_contains "$ERR" "no PR URL"
mkcap cap-1-e.json "$nonce" "$OT" $((created + 2)) "{\"id\":\"5\",\"url\":\"$URL\"}"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE/$OUT" "0/5 $URL" "the valid one"
"$OPEN" --mcp-args feature/x "Add x" >/dev/null; jq '.expires_epoch = 1' $req > r.tmp && mv r.tmp $req
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "expired"; assert_contains "$ERR" "expired"
# Slots keep a comment request out of the open_pr slot; the op check still holds if one lands there.
"$CMT" --mcp-args 7 "[asdlc] hi" >/dev/null; cp plans/.mcp/bb/pr-7@$BS/request.json "$req"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE" "1" "a comment request is not an open_pr request"; assert_contains "$ERR" "is for pr_comment"

t "pr_comment: --mcp-args, capture and --from-mcp"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
run "$CMT" --mcp-args 7 "[asdlc] looks good"
assert_eq "$CODE" "0" "exit"; assert_eq "$(printf '%s' "$OUT" | jq -r '.tool')" "$CT" "tool"
assert_eq "$(printf '%s' "$OUT" | jq -c '.args')" '{"workspace":"acme","repo_slug":"widgets","pull_request_id":"7","content":"[asdlc] looks good"}' "args"
run "$CMT" --mcp-args 7 <<<"[asdlc] from stdin"; assert_contains "$OUT" '"content":"[asdlc] from stdin' "text from stdin"
run "$CMT" --mcp-args 7x "[asdlc] hi"; assert_eq "$CODE" "2" "pr id must be a number"
nreq() { find plans/.mcp/bb -name request.json 2>/dev/null | grep -c . || true; }
before="$(nreq)"
for bad in '12/../x' '1;rm' '' '-1' 'abc' ' 1' '0' '007' "$(printf '7\n8')" '1234567890123456789'; do
  run "$CMT" --mcp-args "$bad" "[asdlc] hi"; assert_eq "$CODE/$OUT" "2/" "--mcp-args refuses [$bad]"
  run "$CMT" --from-mcp "$bad"; assert_eq "$CODE/$OUT" "2/" "--from-mcp refuses [$bad]"
done
assert_eq "$(nreq)" "$before" "no request opened for a bad id"
"$CMT" --mcp-args 7 "[asdlc] looks good" >/dev/null
run "$CMT" --from-mcp 7; assert_eq "$CODE" "1" "no capture"
bbhook "$(hook_in "$CT" "$(reqargs "pr-7@$BS")" '{"id": 501, "links": {"html": {"href": "https://bitbucket.example.test/c/501"}}}')"
assert_contains "$(receipt)" "(id 501)" "receipt"
run "$CMT" --from-mcp 7; assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "the REST contract line"
run "$CMT" --from-mcp 7; assert_eq "$CODE" "1" "use once"

t "pr_comment over MCP: the marker rule, --record and --file shape the request text"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
run "$CMT" --mcp-args 7 "unmarked"; assert_eq "$CODE" "2" "unmarked"; assert_eq "$OUT" "" "no request printed"
assert_eq "$([ -e plans/.mcp/bb/pr-7@$BS/request.json ] && echo open || echo none)" "none" "no request opened"
REC="[asdlc] Human review: hunks a.py:1-2 at 0123456789abcdef0123456789abcdef01234567"
run "$CMT" --mcp-args 7 "$REC"; assert_eq "$CODE" "2" "record without --record"
run "$CMT" --mcp-args 7 --record "$REC"; assert_eq "$CODE" "0" "record with --record"; assert_contains "$OUT" "Human review: hunks a.py:1-2" "text in the request"
mkdir -p plans/PROJ-1; printf '[asdlc] Reviewer brief — PROJ-1 at abc1234\nline2\n' > plans/PROJ-1/review-brief.md
run "$CMT" --mcp-args 7 --file plans/PROJ-1/review-brief.md
assert_eq "$CODE" "0" "--file"; assert_eq "$(printf '%s' "$OUT" | jq -r '.args.content')" "$(printf '[asdlc] Reviewer brief — PROJ-1 at abc1234\nline2')" "file text in the request"
ln -s review-brief.md plans/PROJ-1/l.md; run "$CMT" --mcp-args 7 --file plans/PROJ-1/l.md; assert_eq "$CODE" "2" "symlink refused"

t "open_pr over MCP: --description-file in every order puts the file text in args.description"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
mkdir -p plans/PROJ-1; printf 'Line "one" \\ back\nline two\n' > plans/PROJ-1/pr-description.md
want="$(printf 'Line "one" \\ back\nline two\n')"
D=plans/PROJ-1/pr-description.md
run "$OPEN" --description-file $D --mcp-args feature/x "Add x"; A="$OUT"
assert_eq "$CODE" "0" "flag first"; assert_eq "$(printf '%s' "$A" | jq -r '.args.source_branch')" "feature/x" "source"
assert_eq "$(printf '%s' "$A" | jq -r '.args.description')" "$want" "description"
run "$OPEN" --mcp-args --description-file $D feature/x "Add x"; assert_eq "$OUT" "$A" "flag after --mcp-args"
run "$OPEN" --mcp-args feature/x "Add x" --description-file $D; assert_eq "$OUT" "$A" "flag last"
run "$OPEN" --from-mcp --description-file $D; assert_eq "$CODE" "2" "--from-mcp with the flag refused"
run "$OPEN" --mcp-args feature/x "Add x" --description-file; assert_eq "$CODE" "2" "flag without a path"

t "open_pr over MCP: a bad description file is refused before a request opens; a profile without {description} warns"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
mkdir -p plans; : > plans/empty.md
run "$OPEN" --mcp-args --description-file plans/empty.md feature/x "Add x"; assert_eq "$CODE" "2" "empty refused"
[ ! -e plans/.mcp ] && ok || nok "no request opened by a refused file"
printf 'body\n' > plans/d.md
nodesc="$(mktemp -d)"; cp -R "$ROOT/plugins/asdlc" "$nodesc/asdlc"
jq 'del(.open_pr.args.description)' "$PROFILE" > "$nodesc/asdlc/jira/mcp/bitbucket-test.json"
run "$nodesc/asdlc/jira/scripts/bb-open-pr.sh" --mcp-args --description-file plans/d.md feature/x "Add x"
assert_eq "$CODE" "0" "still opens"; assert_contains "$ERR" "profile has no {description}" "warning"
assert_eq "$(printf '%s' "$OUT" | jq -r '.args | has("description")')" "false" "no description arg"
rm -rf "$nodesc"

t "slots: open-<branch slug> per source branch, pr-<id> per PR; an empty slug and a missing branch are refused"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
run "$OPEN" --mcp-args main "Add"; assert_eq "$CODE" "0" "a plain branch name"
[ -f plans/.mcp/bb/open-main@$BS/request.json ] && ok || nok "open-main slot"
run "$OPEN" --mcp-args feature/x "Add x"; [ -f "plans/.mcp/bb/$OS/request.json" ] && ok || nok "feature/x slot $OS"
run "$OPEN" --mcp-args feature-x "Add x"; [ -f plans/.mcp/bb/open-feature-x@$BS/request.json ] && ok || nok "feature-x has a slot of its own"
[ -f "plans/.mcp/bb/$OS/request.json" ] && ok || nok "feature-x did not touch feature/x's slot"
run "$OPEN" --mcp-args "$(printf 'x%.0s' $(seq 1 120))/../y" "Add"; assert_eq "$CODE" "0" "a long branch"
assert_eq "$(ls plans/.mcp/bb | sed 's/@.*//' | awk 'length > 85' | wc -l | tr -d ' ')" "0" "slot names stay short (before the @<session>)"
assert_eq "$(ls plans/.mcp/bb | sed 's/@.*//' | grep -c '[^A-Za-z0-9._-]' || true)" "0" "slot names are [A-Za-z0-9._-] (before the @<session>)"
assert_eq "$(ls plans/.mcp/bb | grep -vc "@$BS\$" || true)" "0" "every slot ends in @<this session>"
run "$OPEN" --mcp-args "///" "Add"; assert_eq "$CODE" "2" "an empty slug"; assert_contains "$ERR" "empty slot name"
run "$OPEN" --mcp-args "..." "Add"; assert_eq "$CODE" "2" "dots only"
run "$OPEN" --from-mcp; assert_eq "$CODE" "2" "--from-mcp without the branch"; assert_contains "$ERR" "--from-mcp <source-branch>"
run "$CMT" --mcp-args 7 "[asdlc] a"; [ -f plans/.mcp/bb/pr-7@$BS/request.json ] && ok || nok "pr-7 slot"

t "two bb requests for different PRs, and an open_pr next to them, all complete"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
"$CMT" --mcp-args 7 "[asdlc] on seven" >/dev/null
"$CMT" --mcp-args 8 "[asdlc] on eight" >/dev/null
"$OPEN" --mcp-args feature/x "Add x" >/dev/null
assert_eq "$(ls plans/.mcp/bb | sort | tr '\n' ' ')" "$OS pr-7@$BS pr-8@$BS " "three slots"
bbhook "$(hook_in "$CT" "$(reqargs "pr-8@$BS")" '{"id": 801, "links": {"html": {"href": "https://bitbucket.example.test/c/801"}}}')"
assert_contains "$(receipt)" "(id 801)" "PR 8 captured"
bbhook "$(hook_in "$CT" "$(reqargs "pr-7@$BS")" '{"id": 701, "links": {"html": {"href": "https://bitbucket.example.test/c/701"}}}')"
assert_contains "$(receipt)" "(id 701)" "PR 7 captured"
bbhook "$(hook_in "$OT" "$(reqargs)" "$OK_RESP")"; assert_contains "$(receipt)" "(id 42)" "open_pr captured"
assert_eq "$(find plans/.mcp/bb/pr-7@$BS -name 'cap-*' | wc -l | tr -d ' ')/$(find plans/.mcp/bb/pr-8@$BS -name 'cap-*' | wc -l | tr -d ' ')/$(find "plans/.mcp/bb/$OS" -name 'cap-*' | wc -l | tr -d ' ')" "1/1/1" "each capture in its own slot"
assert_eq "$(jq -r .response.id plans/.mcp/bb/pr-7@$BS/cap-*.json)/$(jq -r .response.id plans/.mcp/bb/pr-8@$BS/cap-*.json)" "701/801" "the right id in each slot"
run "$CMT" --from-mcp 7; assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "PR 7 completes"
run "$CMT" --from-mcp 8; assert_eq "$CODE/$OUT" "0/Posted comment to PR 8" "PR 8 completes"
run "$OPEN" --from-mcp feature/x; assert_eq "$CODE/$OUT" "0/42 $URL" "open_pr completes"
[ ! -e plans/.mcp ] && ok || nok "all three used up"
# A call that matches no slot's arguments, while slots of its tool are open, is still withheld.
"$CMT" --mcp-args 7 "[asdlc] on seven" >/dev/null
bbhook "$(hook_in "$CT" "$(reqargs "pr-7@$BS" | jq -c '.pull_request_id = "9"')" '{"id": 901}')"
assert_contains "$(receipt)" "arguments differ" "PR 9 call: withheld"; assert_eq "$(ncap)" "0" "PR 9 call: nothing stored"

# ---- S2 Task 5 (D11 m3, D9): a bb slot per PR (or branch) AND per session -----------------------
t "D11 m3: two sessions comment on one PR: neither replaces the other's request, and both complete"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
"$CMT" --mcp-args 7 "[asdlc] from A" >/dev/null
env CLAUDE_CODE_SESSION_ID=bb-seam-b "$CMT" --mcp-args 7 "[asdlc] from B" >/dev/null
assert_eq "$(ls plans/.mcp/bb | sort | tr '\n' ' ')" "pr-7@bb-seam-b pr-7@$BS " "two slots on PR 7"
assert_eq "$(jq -r .args.content "plans/.mcp/bb/pr-7@$BS/request.json")" "[asdlc] from A" "A's request is still A's"
bbhook "$(hook_in "$CT" "$(reqargs "pr-7@$BS")" '{"id": 701, "links": {"html": {"href": "https://bitbucket.example.test/c/701"}}}')"
assert_contains "$(receipt)" "(id 701)" "A's call is captured, not rejected as arguments that differ"
bbhook "$(hook_in "$CT" "$(reqargs pr-7@bb-seam-b)" '{"id": 702, "links": {"html": {"href": "https://bitbucket.example.test/c/702"}}}' bb-seam-b)"
assert_contains "$(receipt)" "(id 702)" "B's call is captured"
assert_eq "$(jq -r .response.id "plans/.mcp/bb/pr-7@$BS"/cap-*.json)/$(jq -r .response.id plans/.mcp/bb/pr-7@bb-seam-b/cap-*.json)" "701/702" "each id in its own session's slot"
run "$CMT" --from-mcp 7; assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "A completes"
run env CLAUDE_CODE_SESSION_ID=bb-seam-b "$CMT" --from-mcp 7; assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "B completes"
[ ! -e plans/.mcp ] && ok || nok "both used up"
# Two sessions opening a PR from one branch keep two requests too.
"$OPEN" --mcp-args feature/x "Add x" >/dev/null; env CLAUDE_CODE_SESSION_ID=bb-seam-b "$OPEN" --mcp-args feature/x "Add x (B)" >/dev/null
assert_eq "$(ls plans/.mcp/bb | wc -l | tr -d ' ')/$(jq -r .args.title "plans/.mcp/bb/$OS/request.json")" "2/Add x" "open_pr: two slots, A's untouched"

t "D9: another session's open bb request never withholds this session's call; this session's own still does"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
env CLAUDE_CODE_SESSION_ID=bb-seam-b "$CMT" --mcp-args 7 "[asdlc] from B" >/dev/null
bbhook "$(hook_in "$CT" "$(reqargs pr-7@bb-seam-b | jq -c '.content = "[asdlc] mine"')" '{"id": 703}')"
assert_eq "$CODE/$OUT/$ERR" "0//" "another session's request: this call passes"; assert_eq "$(ncap)" "0" "nothing stored"
jq '.expires_epoch = 1' plans/.mcp/bb/pr-7@bb-seam-b/request.json > r.tmp && mv r.tmp plans/.mcp/bb/pr-7@bb-seam-b/request.json
bbhook "$(hook_in "$CT" "$(reqargs pr-7@bb-seam-b)" '{"id": 704}')"
assert_eq "$CODE/$OUT/$ERR" "0//" "another session's expired request: passes"
"$CMT" --mcp-args 8 "[asdlc] mine" >/dev/null
bbhook "$(hook_in "$CT" "$(reqargs "pr-8@$BS" | jq -c '.content = "[asdlc] other"')" '{"id": 705}')"
assert_contains "$(receipt)" "arguments differ" "this session's own request: an unmatched call is withheld"
jq '.expires_epoch = 1' "plans/.mcp/bb/pr-8@$BS/request.json" > r.tmp && mv r.tmp "plans/.mcp/bb/pr-8@$BS/request.json"
bbhook "$(hook_in "$CT" "$(reqargs "pr-8@$BS")" '{"id": 706}')"; assert_contains "$(receipt)" "request has expired" "this session's own expired request"

t "a legacy bb slot (no @<session>, 1.13-1.14) is not read by the hook or by --from-mcp"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
"$CMT" --mcp-args 7 "[asdlc] hi" >/dev/null; mv "plans/.mcp/bb/pr-7@$BS" plans/.mcp/bb/pr-7
bbhook "$(hook_in "$CT" "$(reqargs pr-7)" '{"id": 707}')"; assert_eq "$CODE/$OUT/$ERR" "0//" "the hook ignores it"
assert_eq "$(ncap)" "0" "nothing stored"
run "$CMT" --from-mcp 7; assert_eq "$CODE" "1" "--from-mcp does not read it"; assert_contains "$ERR" "no open Bitbucket MCP request" "message"

t "no session: a bb request is refused (exit 2) and nothing is written"
sandbox 'BB_TRANSPORT=mcp'; use_test_profile
nosess() { run env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_PID ASDLC_SESSION_COMM=no-such-session-process "$@"; }
nosess "$CMT" --mcp-args 7 "[asdlc] hi"; assert_eq "$CODE" "2" "--mcp-args"; assert_contains "$ERR" "no Claude Code session" "message"
nosess "$OPEN" --mcp-args feature/x "Add x"; assert_eq "$CODE" "2" "open_pr --mcp-args"
nosess "$CMT" --from-mcp 7; assert_eq "$CODE" "2" "--from-mcp"
[ ! -e plans ] && ok || nok "a request was written without a session"

finish
