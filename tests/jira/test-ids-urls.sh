#!/usr/bin/env bash
# 1.17.0: one rule for a Bitbucket PR id (asdlc_pr_id_ok, review-lib.sh) and one check of JIRA_BASE_URL
# (asdlc_jira_url_ok / asdlc_need_jira_base, lib.sh) in every script that takes them, REST or MCP.
# Offline: fixtures, the curl stub, a synthetic session; no network.
. "$(dirname "$0")/helpers.sh"
PATH="$ROOT/tests/jira/fakebin:$PATH"
SID=ids-urls-session; export CLAUDE_PID=$$ CLAUDE_CODE_SESSION_ID="$SID"
HOOK="$ROOT/plugins/asdlc/hooks/mcp-capture.sh"
RR="$S/review-record.sh"; JC="$S/jira-context.sh"
SHA=0123456789abcdef0123456789abcdef01234567
BAD_IDS=('0' '00' '007' '01' '' ' 1' '1 ' '+7' '-1' '7x' '1e3' '0x1' $'7\n' $'7\n8' '1234567890123456789' '١')
GOOD_IDS=(1 7 10 100 123456789012345678)
pr() { printf '%s' "$1" | tr -cd '[:print:]'; }

# ---- E1: the PR id ------------------------------------------------------------------------------
t "asdlc_pr_id_ok: digits only, no leading zero, at most 18; the same from lib.sh and from review-lib.sh alone"
sandbox
okid()  { ( set +e; . "$S/lib.sh"; asdlc_pr_id_ok "$1"; echo $? ); }
okid2() { ( set +e; . "$S/review-lib.sh"; asdlc_pr_id_ok "$1"; echo $? ); }
for id in "${GOOD_IDS[@]}"; do assert_eq "$(okid "$id")/$(okid2 "$id")" "0/0" "accepted: $id"; done
for id in "${BAD_IDS[@]}"; do assert_eq "$(okid "$id")/$(okid2 "$id")" "1/1" "refused: [$(pr "$id")]"; done
assert_eq "$(LC_ALL=en_US.UTF-8 okid '١')" "1" "a non-ASCII digit is refused in a UTF-8 locale too"
assert_eq "$( ( set +e; . "$S/lib.sh"; asdlc_pr_id_ok; echo $? ) )" "1" "no argument: refused, no unbound-variable crash"

t "every copy of the PR id rule agrees: review-lib's asdlc_pr_id_ok, plan-state.sh's find-pr, mcp-lib's MCP_FILTER_BB and the capture hook"
# The rule is written four times (bash in review-lib.sh and plan-state.sh, which sources no jira lib; jq in
# mcp-lib.sh and in the hook, which sources nothing). Each pattern is read from its file, so editing one
# copy alone fails here.
re_of() { grep -oE "$2" "$1" | head -n1; }
P_LIB="$(re_of "$S/review-lib.sh" '\^\[1-9\][^ ]*\$' )"
P_PS="$(re_of "$SHARED/plan-state.sh" "re_ok \"\\\$fb\" '\\^\\[1-9\\][^']*'" | sed -E "s/^re_ok \"\\\$fb\" '(.*)'$/\1/")"
J_LIB="$(re_of "$S/mcp-lib.sh" 'test\("[^"]*\[1-9\][^"]*"\)')"
J_HOOK="$(re_of "$HOOK" 'test\("[^"]*\[1-9\][^"]*"\)')"
for v in P_LIB P_PS J_LIB J_HOOK; do [ -n "${!v}" ] && ok || nok "could not read the $v pattern"; done
assert_eq "$P_PS" "$P_LIB" "plan-state.sh's pattern is review-lib's"
assert_eq "$J_HOOK" "$J_LIB" "the hook's jq test is mcp-lib's"
bash_ok() { ( LC_ALL=C; [[ $2 =~ $1 ]] ) && echo 1 || echo 0; }
jq_ok() { jq -rn --arg i "$2" "if (\$i | $1) then 1 else 0 end"; }
for id in "${GOOD_IDS[@]}" "${BAD_IDS[@]}"; do
  want="$( ( . "$S/review-lib.sh"; asdlc_pr_id_ok "$id" ) && echo 1 || echo 0)"
  assert_eq "$(bash_ok "$P_PS" "$id")/$(jq_ok "$J_LIB" "$id")/$(jq_ok "$J_HOOK" "$id")" "$want/$want/$want" "id [$(pr "$id")]: every copy says $want"
done

t "the MCP slot: pr-<id> takes the same rule (asdlc_bb_slot_pr exits 2, asdlc_bb_slot_ok refuses)"
sandbox
slot_pr() { ( set +e; . "$S/lib.sh"; asdlc_bb_slot_pr "$1" ) 2>/dev/null; echo "/$?"; }
slot_ok() { ( set +e; . "$S/lib.sh"; asdlc_bb_slot_ok "$1" 2>/dev/null; echo $? ); }
assert_eq "$(slot_pr 7)" "pr-7/0" "pr-7"
assert_eq "$(slot_pr 123456789012345678)" "pr-123456789012345678/0" "18 digits"
for id in 0 007 01 '' 1234567890123456789 7x; do
  assert_eq "$(slot_pr "$id")" "/2" "slot_pr refuses [$id]"
  assert_eq "$(slot_ok "pr-$id")" "1" "slot_ok refuses pr-[$id]"
done
assert_eq "$(slot_ok pr-7)" "0" "slot_ok takes pr-7"
assert_eq "$(slot_ok open-feature-x)" "0" "an open- slot is unchanged"
assert_eq "$(slot_ok open-)" "1" "an empty open- slot is still refused"
assert_eq "$(slot_ok "pr-7@x")" "1" "the slot name never carries the session"

t "the MCP filter for a Bitbucket capture takes only an id asdlc_pr_id_ok would"
sandbox
filt() { ( . "$S/lib.sh"; jq -n --arg id "$1" "{response: {id: \$id}} | $MCP_FILTER_BB" ); }
assert_eq "$(filt 42)" "true" "42"
for id in 0 007 '' $'42\n' 1234567890123456789 4x; do assert_eq "$(filt "$id")" "false" "refused: [$(pr "$id")]"; done

t "review-record.sh add and last: a non-canonical PR id is refused (2), nothing written"
sandbox; mkdir -p plans/PROJ-1
for id in 0 007 01 '+7' 1234567890123456789 $'7\n'; do
  run "$RR" add PROJ-1 "$id" "$SHA" a.py:1-2
  assert_eq "$CODE" "2" "add refuses [$(pr "$id")]"; assert_contains "$ERR" "PR id must be a number" "add reason [$(pr "$id")]"
  run "$RR" last PROJ-1 "$id"; assert_eq "$CODE/$OUT" "2/" "last refuses [$(pr "$id")]"
done
[ ! -e plans/PROJ-1/human-review.jsonl ] && ok || nok "no record was written for a bad id"
run "$RR" add PROJ-1 123456789012345678 "$SHA" a.py:1-2; assert_eq "$CODE" "0" "18 digits is taken"
run "$RR" add PROJ-1 7 "$SHA" a.py:1-2; assert_eq "$CODE" "0" "7 is taken"
run "$RR" last PROJ-1 7; assert_eq "$CODE/$OUT" "0/$SHA" "last finds it"

t "review-record.sh last: an old record that holds 007 (as a string) or a junk pr is skipped, not a crash"
sandbox; mkdir -p plans/PROJ-1
OTHER=89abcdef0123456789abcdef0123456789abcdef
{ printf '{"v":1,"pr":7,"sha":"%s","hunks":["a.py:1-2"],"at":1}\n' "$SHA"
  printf '{"v":1,"pr":"007","sha":"%s","hunks":["a.py:1-2"],"at":2}\n' "$OTHER"
  printf '{"v":1,"pr":null,"sha":"%s","at":3}\n' "$OTHER"; printf 'not json\n'; } > plans/PROJ-1/human-review.jsonl
run "$RR" last PROJ-1 7; assert_eq "$CODE/$OUT" "0/$SHA" "only the record of PR 7 counts; the 007 one is another name, never matched"
run "$RR" last PROJ-1; assert_eq "$CODE" "0" "no PR filter: no crash"

t "bb-open-pr.sh (REST): an answer without a plain PR id or an https URL exits 1, never prints it"
sandbox; use_fixtures basic
PF="$SB/fx/bb/repositories/acme/widgets/pullrequests.POST.json"
run "$S/bb-open-pr.sh" feature/x "Add x"; assert_eq "$CODE/$OUT" "0/7 https://bitbucket.org/acme/widgets/pull-requests/7" "the fixture's answer"
for body in '{"id":0,"links":{"html":{"href":"https://bitbucket.org/acme/widgets/pull-requests/0"}}}' \
            '{"id":"007","links":{"html":{"href":"https://bitbucket.org/acme/widgets/pull-requests/7"}}}' \
            '{"links":{"html":{"href":"https://bitbucket.org/acme/widgets/pull-requests/7"}}}' \
            '{"id":7,"links":{"html":{"href":"http://bitbucket.org/acme/widgets/pull-requests/7"}}}' \
            '{"id":7}' '{"id":7.5,"links":{"html":{"href":"https://x/7"}}}' '{"id":1e19,"links":{"html":{"href":"https://x/7"}}}'; do
  printf '%s' "$body" > "$PF"
  run "$S/bb-open-pr.sh" feature/x "Add x"
  assert_eq "$CODE/$OUT" "1/" "refused: $body"; assert_contains "$ERR" "without a usable PR id" "reason: $body"
done
printf '%s' '{"id":"42","links":{"html":{"href":"https://bitbucket.org/acme/widgets/pull-requests/42"}}}' > "$PF"
run "$S/bb-open-pr.sh" feature/x "Add x"; assert_eq "$CODE/$OUT" "0/42 https://bitbucket.org/acme/widgets/pull-requests/42" "a string id is fine"

t "the capture hook (bb mode) rejects a Bitbucket answer whose id is 0 or has a leading zero"
sandbox 'BB_TRANSPORT=mcp'
export ASDLC_BB_MCP_SERVER=bbfixture ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1
CT="mcp__bbfixture__testCreatePrComment"
bbhook() { run env CLAUDE_PROJECT_DIR="$SB" bash -c 'printf "%s" "$1" | "$2" bb' _ "$1" "$HOOK"; }
hook_in() { jq -nc --arg tn "$1" --argjson ti "$2" --arg r "$3" --arg sid "$SID" \
  '{session_id: $sid, cwd: "/x", hook_event_name: "PostToolUse", tool_name: $tn, tool_input: $ti,
    tool_response: [{type: "text", text: $r}], tool_use_id: "toolu_x"}'; }
for id in '0' '"007"' '"0"' '1234567890123456789'; do
  "$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] hi" >/dev/null
  bbhook "$(hook_in "$CT" "$(jq -c .args "plans/.mcp/bb/pr-7@$SID/request.json")" "{\"id\": $id}")"
  assert_eq "$CODE" "0" "hook exit [$id]"
  assert_contains "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.updatedMCPToolOutput')" "holds no PR or comment id" "rejected [$id]"
  run "$S/bb-pr-comment.sh" --from-mcp 7; assert_eq "$CODE" "1" "nothing to take [$id]"
done
"$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] hi" >/dev/null
bbhook "$(hook_in "$CT" "$(jq -c .args "plans/.mcp/bb/pr-7@$SID/request.json")" '{"id": 501}')"
run "$S/bb-pr-comment.sh" --from-mcp 7; assert_eq "$CODE/$OUT" "0/Posted comment to PR 7" "a plain id still goes through"

t "an old slot named pr-007@<session> (state from before 1.17.0): refused or ignored, never a crash"
sandbox 'BB_TRANSPORT=mcp'
"$S/bb-pr-comment.sh" --mcp-args 7 "[asdlc] hi" >/dev/null
mv "plans/.mcp/bb/pr-7@$SID" "plans/.mcp/bb/pr-007@$SID"
run "$S/bb-pr-comment.sh" --from-mcp 007; assert_eq "$CODE/$OUT" "2/" "--from-mcp 007 refused before the slot is read"
run "$S/bb-pr-comment.sh" --from-mcp 7; assert_eq "$CODE" "1" "--from-mcp 7 finds no request of its own"
take() { ( set +e; . "$S/lib.sh"; asdlc_bb_mcp_take pr-007 pr_comment 2>&1; echo "/$?" ); }
assert_contains "$(take)" "not a Bitbucket request slot: pr-007" "asdlc_bb_mcp_take refuses the old name"
assert_contains "$(take)" "/1" "with 1, not a crash"
bbhook "$(hook_in "$CT" "$(jq -c .args "plans/.mcp/bb/pr-007@$SID/request.json")" '{"id": 501}')"
assert_eq "$CODE" "0" "the hook exits 0 with the old slot open"
assert_eq "$(jq -e '.hookSpecificOutput.updatedMCPToolOutput | type == "string"' <<<"$OUT" 2>/dev/null)" "true" "and answers with a receipt"
[ -f "plans/.mcp/bb/pr-007@$SID/request.json" ] && ok || nok "the old slot is left for run-state.sh lock's sweep"
unset ASDLC_BB_MCP_SERVER ASDLC_BB_MCP_PROFILE ASDLC_ALLOW_TEST_BB_PROFILE

# ---- E2: JIRA_BASE_URL -------------------------------------------------------------------------
BAD_URLS=('http://example.atlassian.net' 'https://evil.example.com' 'https://user@example.atlassian.net'
          'https://example.atlassian.net/path' 'http://example.atlassian.net:443' 'example.atlassian.net' 'ftp://example.atlassian.net')
nreq() { find plans -name request.json 2>/dev/null | grep -c . || true; }

t "every Jira script refuses the same JIRA_BASE_URLs, REST or MCP, with 1 and nothing opened or sent"
for u in "${BAD_URLS[@]}"; do
  sandbox "JIRA_BASE_URL=$u" "NOTIFY_ACCOUNT_IDS=acc-1"; export FAKECURL_LOG="$SB/curl.log"; : > "$FAKECURL_LOG"
  run "$JC" mcp-request PROJ-1 --for fetch
  assert_eq "$CODE/$OUT" "1/" "jira-context mcp-request [$u]"; assert_contains "$ERR" "JIRA_BASE_URL" "mcp-request reason [$u]"
  run "$S/jira-mine.sh" --mcp-args;          assert_eq "$CODE/$OUT" "1/" "jira-mine --mcp-args [$u]"
  run "$S/jira-mine.sh" --from-mcp;          assert_eq "$CODE/$OUT" "1/" "jira-mine --from-mcp [$u]"
  run "$S/jira-transition.sh" --mcp-args PROJ-1; assert_eq "$CODE/$OUT" "1/" "jira-transition --mcp-args [$u]"
  run "$S/jira-transition.sh" --verify-args PROJ-1; assert_eq "$CODE/$OUT" "1/" "jira-transition --verify-args [$u]"
  run "$S/jira-notify.sh" --adf PROJ-1;      assert_eq "$CODE/$OUT" "1/" "jira-notify --adf [$u]"
  JIRA_EMAIL=me@example.com JIRA_TOKEN=s3cr3t run "$S/jira-notify.sh" --watchers PROJ-1
  assert_eq "$CODE/$OUT" "1/" "jira-notify --watchers with a login [$u]"
  run "$S/jira-notify.sh" --watchers PROJ-1; assert_eq "$CODE/$OUT" "1/" "jira-notify --watchers without a login [$u]"
  JIRA_EMAIL=me@example.com JIRA_TOKEN=s3cr3t run "$S/jira-mine.sh"; assert_eq "$CODE" "1" "jira-mine REST [$u]"
  run "$S/jira-setup.sh" check; assert_contains "$OUT" "FAIL  JIRA_BASE_URL" "jira-setup check [$u]"
  assert_eq "$(nreq)" "0" "no request opened [$u]"
  assert_eq "$(wc -l < "$FAKECURL_LOG" | tr -d ' ')" "0" "curl never ran, so the token went nowhere [$u]"
done

t "jira-context.sh mcp-request: JIRA_BASE_URL unset is 1 too (was 2), as for every other Jira script"
sandbox; sed -i.bak '/^JIRA_BASE_URL=/d' .asdlc/jira.conf; rm -f .asdlc/jira.conf.bak
run "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE/$OUT" "1/" "exit"; assert_contains "$ERR" "JIRA_BASE_URL is not set" "reason"
run "$S/jira-mine.sh" --mcp-args; assert_eq "$CODE" "1" "jira-mine --mcp-args agrees"

t "the host rules hold over MCP: a host the environment allows is the cloudId; the repo config cannot allow one"
sandbox 'JIRA_BASE_URL=https://jira.example.com:8443/'
run "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "1" "not allowed: refused"; assert_contains "$ERR" "ASDLC_JIRA_ALLOWED_HOSTS" "the opt-in is named"
ASDLC_JIRA_ALLOWED_HOSTS=jira.example.com run "$JC" mcp-request PROJ-1 --for fetch
assert_eq "$CODE" "0" "allowed by the environment"; assert_eq "$(printf '%s' "$OUT" | jq -r .args.cloudId)" "jira.example.com" "cloudId is the host"
ASDLC_JIRA_ALLOWED_HOSTS=jira.example.com run "$S/jira-mine.sh" --mcp-args
assert_eq "$CODE" "0" "jira-mine agrees"; assert_eq "$(printf '%s' "$OUT" | jq -r .args.cloudId)" "jira.example.com" "same cloudId"
sandbox 'JIRA_BASE_URL=https://jira.example.com' 'ASDLC_JIRA_ALLOWED_HOSTS=jira.example.com'
run "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "1" "the config key grants nothing"
sandbox 'JIRA_BASE_URL=https://Example.atlassian.net/'
run "$JC" mcp-request PROJ-1 --for fetch; assert_eq "$CODE" "0" "an atlassian.net site needs no opt-in"

t "the library: asdlc_mcp_cloud and asdlc_curl_args refuse a bad URL themselves"
sandbox
cloud() { ( set +e; . "$S/lib.sh"; JIRA_BASE_URL="$1"; asdlc_mcp_cloud 2>/dev/null; echo "/$?" ); }
assert_eq "$(cloud https://example.atlassian.net)" "example.atlassian.net/0" "good"
assert_eq "$(cloud https://example.atlassian.net:443)" "example.atlassian.net/0" "port dropped"
assert_eq "$(cloud http://example.atlassian.net)" "/1" "http refused (it was cloudId \"http\")"
assert_eq "$(cloud https://evil.example.com)" "/1" "a host not allowed"
assert_eq "$(cloud '')" "/1" "empty"
cargs() { ( . "$S/lib.sh"; asdlc_conf_defaults; JIRA_BASE_URL="$1" JIRA_EMAIL=me JIRA_TOKEN=s3cr3t
            asdlc_curl_args jira GET /rest/api/2/myself /dev/null; printf '%s\n' "${ASDLC_CURL_ARGV[@]}" ) 2>&1; echo "/$?"; }
assert_contains "$(cargs https://example.atlassian.net)" "https://example.atlassian.net/rest/api/2/myself" "good URL built"
out="$(cargs http://example.atlassian.net)"
assert_contains "$out" "/1" "http: exit 1"; assert_not_contains "$out" "s3cr3t" "http: the token is never put in argv"

t "each rule is written once: the PR id pattern in review-lib.sh (the hook's jq copy, the id it stores, equals mcp-lib's), the URL check in lib.sh"
P="$ROOT/plugins/asdlc"
hits="$(grep -rnE '\[0-9\]\{1,18\}|\[1-9\]\[0-9\]\{0,17\}|pr-\[0-9\]' "$P" --include='*.sh' \
        | grep -vE '^[^:]*/jira/scripts/review-lib\.sh:[0-9]+:asdlc_pr_id_ok\(\)|^[^:]*/jira/scripts/mcp-lib\.sh:[0-9]+:MCP_FILTER_BB=|^[^:]*/hooks/mcp-capture\.sh:|^[^:]*/scripts/plan-state\.sh:[0-9]+: +re_ok "\$fb(_id)?" ' || true)"   # plan-state sources no jira lib; the test above pins its copy
assert_eq "$hits" "" "a second copy of the PR id pattern"
jqpat() { grep -F '{id: (if $i != null' "$1" | grep -oE 'test\("\\\\A[^"]*\\\\z"\)'; }
assert_eq "$(jqpat "$P/hooks/mcp-capture.sh")" "$(grep '^MCP_FILTER_BB=' "$P/jira/scripts/mcp-lib.sh" | grep -oE 'test\("\\\\A[^"]*\\\\z"\)')" "the hook's id pattern is mcp-lib's"
assert_contains "$(jqpat "$P/hooks/mcp-capture.sh")" '[1-9][0-9]{0,17}' "and it is the asdlc_pr_id_ok rule"
for f in bb-pr-comment.sh review-record.sh; do assert_contains "$(cat "$P/jira/scripts/$f")" "asdlc_pr_id_ok" "$f uses the helper"; done
hits="$(grep -rnE 'JIRA_BASE_URL is not set|asdlc_check_jira_url "' "$P" --include='*.sh' | grep -v '/jira/scripts/lib\.sh:' || true)"
assert_eq "$hits" "" "a JIRA_BASE_URL check outside lib.sh (scripts call asdlc_need_jira_base or asdlc_jira_url_ok)"

finish
