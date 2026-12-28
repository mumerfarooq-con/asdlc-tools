#!/usr/bin/env bash
# Config loading: parse rules, allowlist, defaults, lookup order.
. "$(dirname "$0")/helpers.sh"

t "parse: quotes, comments, CRLF, spaces, '=' and '#' inside values"
sandbox
printf '%s\r\n' '# a comment' '' '  JIRA_PROJECT_NAME = "Widget Works"  ' \
  "STATUS_DEFAULT='To Do, Idea'" 'REVIEW_COUNCIL_PATHS=(a=b|#c)' >> .asdlc/jira.conf
run "$S/jira-conf.sh" JIRA_PROJECT_NAME;    assert_eq "$OUT" "Widget Works"
run "$S/jira-conf.sh" STATUS_DEFAULT;       assert_eq "$OUT" "To Do, Idea"
run "$S/jira-conf.sh" REVIEW_COUNCIL_PATHS; assert_eq "$OUT" "(a=b|#c)"
assert_eq "$ERR" "" "stderr"

t "allowlist: unknown keys and shell variables are ignored with a warning"
sandbox 'PATH=/nowhere' 'IFS=x' 'STATUS_TESTNG=QA' 'not a pair'
run "$S/jira-conf.sh" STATUS_TESTING
assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" "Testing" "default kept"
assert_contains "$ERR" "unknown key 'PATH' ignored"
assert_contains "$ERR" "unknown key 'STATUS_TESTNG' ignored"
assert_contains "$ERR" "no '=', line ignored"

t "values never execute"
sandbox 'JIRA_PROJECT_NAME=$(touch pwned)' 'BB_REPO=`touch pwned2`'
run "$S/jira-conf.sh" JIRA_PROJECT_NAME
assert_eq "$OUT" '$(touch pwned)'
[ ! -e pwned ] && [ ! -e pwned2 ] && ok || nok "a config value was executed"

t "defaults fill keys the config leaves out"
sandbox
run "$S/jira-conf.sh"
assert_contains "$OUT" "STATUS_IN_PROGRESS=In Progress"
assert_contains "$OUT" "PIPELINE_COMMENT_MARKER=[asdlc]"
assert_contains "$OUT" "REVIEW_COUNCIL_FILES=10"
assert_contains "$OUT" "TICKET_CHECK_MODE=warn"
assert_contains "$OUT" "# config: $SB/.asdlc/jira.conf"

t "trailing slash on the site URL is dropped"
sandbox 'JIRA_BASE_URL=https://example.atlassian.net/'
run "$S/jira-conf.sh" JIRA_BASE_URL; assert_eq "$OUT" "https://example.atlassian.net"

t "found from a subdirectory via the git root"
sandbox 'JIRA_PROJECT_NAME=Root'
mkdir -p a/b && cd a/b
run "$S/jira-conf.sh" JIRA_PROJECT_NAME; assert_eq "$OUT" "Root"

t "--conf and ASDLC_JIRA_CONF override the lookup"
sandbox
printf 'JIRA_PROJECT_NAME=Other\n' > other.conf
run "$S/jira-conf.sh" --conf other.conf JIRA_PROJECT_NAME; assert_eq "$OUT" "Other" "--conf"
ASDLC_JIRA_CONF=other.conf run "$S/jira-conf.sh" JIRA_PROJECT_NAME; assert_eq "$OUT" "Other" "env"

t "missing config points at /asdlc:jira-setup"
sandbox; rm .asdlc/jira.conf
run "$S/jira-conf.sh"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "/asdlc:jira-setup"

t "unknown key lookup fails"
sandbox
run "$S/jira-conf.sh" JIRA_TOKEN
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "unknown key: JIRA_TOKEN"

t "Jira scripts need token env vars outside fixture mode"
sandbox
run "$S/jira-mine.sh"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "JIRA_EMAIL"

t "missing fixtures directory is an error"
sandbox
run "$S/jira-mine.sh" --fixtures "$SB/nope"
assert_eq "$CODE" "1" "exit"; assert_contains "$ERR" "fixtures directory not found"

t "REVIEW_SECURITY_CONTENT round-trips byte-identical: the default, the template's line, a custom value"
# The D-S7 default, written out once here: lib.sh, the template and this copy must agree.
IFS= read -r want <<'EOF'
(^|[^[:alnum:]_])(set_cookie|set-cookie|samesite|httponly|csrf[[:alnum:]_]*|allowed_hosts|check_host|trustedhost[[:alnum:]_]*|tmux|websocket|popen|subprocess|child_process|execsync|spawnsync|os\.system|authenticat[[:alnum:]_]*|authoriz[[:alnum:]_]*|permission_classes|login_required|jwt|apirouter|urlpatterns|pickle\.loads?|yaml\.load|openpty|forkpty|pty\.fork|send_file|fileresponse|send_from_directory)([^[:alnum:]_]|$)|@(app|router|bp|blueprint)\.(get|post|put|patch|delete|websocket|route)[[:space:]]*\(|shell[[:space:]]*=[[:space:]]*true|headers(\.get\(|\[|\.)[[:space:]]*["']?(origin|host)([^[:alnum:]_]|$)|(^|[^[:alnum:]_.])(eval|exec)[[:space:]]*\(
EOF
sandbox
run "$S/jira-conf.sh" REVIEW_SECURITY_CONTENT; assert_eq "$OUT" "$want" "default from lib.sh"
for c in '|' '[' '"' "'"; do assert_contains "$OUT" "$c" "default has $c"; done
TPL="$ROOT/plugins/asdlc/jira/templates/jira.conf"
assert_eq "$(grep -c '^REVIEW_SECURITY_CONTENT=' "$TPL")" "1" "the template sets it once"
assert_eq "$(grep -c "^REVIEW_SECURITY_CONTENT='.*'\$" "$TPL")" "1" "single-quoted in the template"
grep '^REVIEW_SECURITY_CONTENT=' "$TPL" >> .asdlc/jira.conf
run "$S/jira-conf.sh" REVIEW_SECURITY_CONTENT; assert_eq "$OUT" "$want" "template line"
assert_eq "$ERR" "" "no parse warnings"
cat >> .asdlc/jira.conf <<'EOF'
REVIEW_SECURITY_CONTENT='a|[b]"c'd'
EOF
run "$S/jira-conf.sh" REVIEW_SECURITY_CONTENT; assert_eq "$OUT" "a|[b]\"c'd" "custom value with | [ \" '"

# asdlc_topics: the built-in words, then the project's, one line. Run in a subshell so lib.sh's
# state stays out of this test.
topics() {  # <SENSITIVE_TOPICS value>
  ( . "$S/lib.sh"; SENSITIVE_TOPICS="$1"; asdlc_topics ) 2>"$TD_ERR"
}
topics_p() {  # <SENSITIVE_TOPICS value>
  ( . "$S/lib.sh"; SENSITIVE_TOPICS="$1"; asdlc_topics project ) 2>"$TD_ERR"
}
TD_ERR="$(mktemp)"; SANDBOXES+=("$TD_ERR")
BUILTIN="access,permission,payment,billing,pii,secret,migration"
t "asdlc_topics: the built-in list alone, and the project's words after it"
out="$(topics "")"; assert_eq "$out" "$BUILTIN" "built-ins only"
out="$(topics "Voucher, refund")"; assert_eq "$out" "$BUILTIN,voucher,refund" "built-in first, then project words in config order, lower-cased"
t "asdlc_topics: a repeated word (any case, also a built-in) is listed once"
out="$(topics "Payment, voucher, VOUCHER, Access")"; assert_eq "$out" "$BUILTIN,voucher" "de-duplicated"
t "asdlc_topics: a bad word is named and left out, status 2, the rest still printed"
for bad in v0ucher "two words" user_x x "$(printf 'a%.0s' $(seq 1 41))"; do
  out="$(topics "voucher,$bad,refund")"; rc=0; ( . "$S/lib.sh"; SENSITIVE_TOPICS="voucher,$bad,refund"; asdlc_topics >/dev/null 2>&1 ) || rc=$?
  assert_eq "$out" "$BUILTIN,voucher,refund" "good words kept around [$bad]"; assert_eq "$rc" "2" "status for [$bad]"
  assert_contains "$(cat "$TD_ERR")" "SENSITIVE_TOPICS: '" "one warning for [$bad]"
done
topics "v0ucher" >/dev/null; assert_eq "$(cat "$TD_ERR")" "SENSITIVE_TOPICS: 'v0ucher' is not a single word of letters" "the exact warning"
topics "$(printf 'a%.0s' $(seq 1 45))" >/dev/null; assert_eq "$(cat "$TD_ERR")" "SENSITIVE_TOPICS: '$(printf 'a%.0s' $(seq 1 40))' is not a single word of letters" "a long bad word is cut to 40 bytes"
topics "$(printf 'a\001b')" >/dev/null; assert_eq "$(tr -d '[:print:]\n' < "$TD_ERR" | wc -c | tr -d ' ')" "0" "a control byte is never echoed"
t "asdlc_topics: at most 100 words; more is status 2 with the first 100 printed"
many="$(for i in $(seq 1 120); do printf 'w%s,' "$i"; done | tr '0123456789' 'abcdefghij')"
rc=0; out="$( . "$S/lib.sh"; SENSITIVE_TOPICS="$many"; asdlc_topics 2>/dev/null )" || rc=$?
assert_eq "$(printf '%s' "$out" | awk -F, '{print NF}')" "100" "100 words"
rc=0; ( . "$S/lib.sh"; SENSITIVE_TOPICS="$many"; asdlc_topics >/dev/null 2>&1 ) || rc=$?; assert_eq "$rc" "2" "status"
t "asdlc_topics project: only the project's words; none with no config; warnings and status as for the full list"
out="$(topics_p "Voucher, refund, Payment")"; assert_eq "$out" "voucher,refund" "project words only, a built-in repeated by the project is not one"
out="$(topics_p "")"; assert_eq "$out" "" "no project words: empty"
rc=0; out="$( . "$S/lib.sh"; SENSITIVE_TOPICS="v0ucher,refund"; asdlc_topics project 2>/dev/null )" || rc=$?
assert_eq "$out" "refund" "a bad word is left out"; assert_eq "$rc" "2" "status 2 as before"
assert_eq "$(topics "Voucher")" "$BUILTIN,voucher" "without the argument the full list is unchanged"
t "asdlc_topics: the template's SENSITIVE_TOPICS is empty, so a fresh project gets the built-in list alone"
assert_eq "$(grep -c '^SENSITIVE_TOPICS=$' "$ROOT/plugins/asdlc/jira/templates/jira.conf")" "1" "template line"

finish
