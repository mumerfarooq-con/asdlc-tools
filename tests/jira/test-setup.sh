#!/usr/bin/env bash
# jira-setup.sh: init from template + legacy env, docs templates, checks.
. "$(dirname "$0")/helpers.sh"
SETUP="$S/jira-setup.sh"

t "init pre-fills from the env vars older setups used"
sandbox; rm .asdlc/jira.conf
JIRA_URL=https://legacy.atlassian.net/ JIRA_PROJECT=LEG JIRA_TODO_STATUS="Open, Idea" \
JIRA_TESTING_STATUS=QA JIRA_NOTIFY_ACCOUNTIDS=a,b JIRA_BOARD_ID=12 \
BITBUCKET_WORKSPACE=ws BITBUCKET_REPO=rp BITBUCKET_DEST_BRANCH=trunk REVIEW_COUNCIL_FILES=7 \
  run "$SETUP" init
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "wrote: $SB/.asdlc/jira.conf"
for kv in JIRA_BASE_URL=https://legacy.atlassian.net JIRA_PROJECT_KEY=LEG "STATUS_DEFAULT=Open, Idea" \
          STATUS_TODO=Open STATUS_TESTING=QA NOTIFY_ACCOUNT_IDS=a,b JIRA_BOARD_ID=12 \
          BB_WORKSPACE=ws BB_REPO=rp TARGET_BRANCH=trunk REVIEW_COUNCIL_FILES=7; do
  assert_eq "$("$S/jira-conf.sh" "${kv%%=*}")" "${kv#*=}" "${kv%%=*}"
done
assert_not_contains "$OUT" "still empty"

t "init: a legacy JIRA_PROJECT holding the display name fills the name, not the key"
sandbox; rm .asdlc/jira.conf
JIRA_PROJECT="Widget Works" run "$SETUP" init
assert_eq "$("$S/jira-conf.sh" JIRA_PROJECT_NAME)" "Widget Works" "name"
assert_eq "$("$S/jira-conf.sh" JIRA_PROJECT_KEY)" "" "key"
assert_contains "$OUT" "still empty (fill these in): JIRA_BASE_URL JIRA_PROJECT_KEY"

t "init leaves an existing config alone unless --force"
echo "# mine" >> .asdlc/jira.conf
run "$SETUP" init; assert_contains "$OUT" "exists:"
assert_contains "$(cat .asdlc/jira.conf)" "# mine"
run "$SETUP" init --force; assert_not_contains "$(cat .asdlc/jira.conf)" "# mine" "after --force"

t "init without env names the keys still to fill"
sandbox; rm .asdlc/jira.conf
run "$SETUP" init
assert_contains "$OUT" "still empty (fill these in): JIRA_BASE_URL JIRA_PROJECT_KEY BB_WORKSPACE BB_REPO TARGET_BRANCH"
assert_eq "$("$S/jira-conf.sh" STATUS_IN_PROGRESS)" "In Progress" "template default"

t "the template parses cleanly and covers every config key"
run "$S/jira-conf.sh"
assert_eq "$ERR" "" "no parse warnings"
for k in $(. "$S/lib.sh"; echo $ASDLC_CONF_KEYS); do
  grep -q "^$k=" .asdlc/jira.conf && ok || nok "template lacks $k"
done

t "docs: created once from templates at the configured paths"
sandbox 'KNOWN_TRAPS_PATH=notes/traps.md'
run "$SETUP" docs
assert_file docs/access-rules.md; assert_file notes/traps.md
assert_contains "$(cat notes/traps.md)" "## T-<nnn>"
echo "edited" >> docs/access-rules.md
run "$SETUP" docs; assert_contains "$OUT" "exists: docs/access-rules.md"
assert_contains "$(cat docs/access-rules.md)" "edited"

t "check: all good against fixtures; tokens never printed"
sandbox 'JIRA_PROJECT_NAME=Widgets' 'STATUS_DEFAULT=To Do,Idea'; use_fixtures basic
"$SETUP" docs >/dev/null
JIRA_TOKEN=s3cr3t-value run "$SETUP" check
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "All checks passed."
assert_contains "$OUT" "Jira: signed in as Test User at example.atlassian.net" "destination host"
assert_contains "$OUT" 'status STATUS_DEFAULT: "To Do"'
assert_contains "$OUT" 'status STATUS_DEFAULT: "Idea"'
assert_contains "$OUT" 'status STATUS_NEEDS_INFO: "Needs info"'
assert_contains "$OUT" "Bitbucket: acme/widgets"
assert_contains "$OUT" "Bitbucket branch: main"
assert_not_contains "$OUT$ERR" "s3cr3t-value" "token value"

t "check: missing Needs info is a warning; a missing used status fails"
sandbox 'STATUS_NEEDS_INFO=Waiting' 'STATUS_TESTING=testing'; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" 'warn  status STATUS_NEEDS_INFO: "Waiting" is not in the PROJ workflow'
assert_contains "$OUT" "a Jira admin must add it"
assert_contains "$OUT" 'FAIL  status STATUS_TESTING: "testing" differs in case'
assert_contains "$OUT" "warn  JIRA_PROJECT_NAME is empty"
assert_eq "$CODE" "1" "exit"

t "check: auth failure and empty required keys"
sandbox; use_fixtures basic; echo 401 > fx/jira/rest/api/2/myself.code
run "$SETUP" check
assert_contains "$OUT" "FAIL  Jira test call (HTTP 401)"; assert_contains "$OUT" "Auth failed"
sandbox 'JIRA_PROJECT_KEY=Widgets'; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" "FAIL  Jira project Widgets (HTTP 404)"; assert_contains "$OUT" "not its display name"
sandbox 'TARGET_BRANCH=' 'TICKET_CHECK_MODE=loud'; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" "FAIL  TARGET_BRANCH is empty"; assert_contains "$OUT" "TICKET_CHECK_MODE must be strict or warn"
assert_eq "$CODE" "1" "exit"

t "check: fails on a non-integer image cap and on an empty or blank marker"
sandbox 'MAX_IMAGES=ten' 'MAX_IMAGE_MB=-1' 'PIPELINE_COMMENT_MARKER='; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" "FAIL  MAX_IMAGES must be a whole number (is 'ten')"
assert_contains "$OUT" "FAIL  MAX_IMAGE_MB must be a whole number (is '-1')"
assert_contains "$OUT" "FAIL  PIPELINE_COMMENT_MARKER must not be empty"
assert_eq "$CODE" "1" "exit"
sandbox 'PIPELINE_COMMENT_MARKER=   '; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" "FAIL  PIPELINE_COMMENT_MARKER must not be empty" "blank marker"
sandbox 'MAX_IMAGES=0' 'MAX_IMAGE_MB=5'; use_fixtures basic
run "$SETUP" check
assert_not_contains "$OUT" "MAX_IMAGE" "0 is valid (downloads off)"
assert_not_contains "$OUT" "PIPELINE_COMMENT_MARKER" "default marker passes"
assert_eq "$CODE" "0" "exit"

t "check: warns (never fails) when plans/ and prds/ are not git-ignored"
sandbox; use_fixtures basic
run "$SETUP" check
assert_eq "$CODE" "0" "exit without .gitignore"
assert_contains "$OUT" "warn  not git-ignored: plans/.jira-run.lock plans/x.plan.md plans/x/impact.md plans/x.plan.prev.md prds/x.md" "warning"
assert_contains "$OUT" "plans/*.plan.md, plans/*/, plans/*.plan.prev.md, prds/" "suggested patterns"
printf '%s\n' 'plans/.jira-run.lock' 'plans/*.plan.md' 'plans/*/' 'plans/*.plan.prev.md' 'prds/' > .gitignore
run "$SETUP" check
assert_eq "$CODE" "0" "exit with .gitignore"
assert_not_contains "$OUT" "not git-ignored" "no warning"
printf '%s\n' 'prds/' > .gitignore
run "$SETUP" check
assert_contains "$OUT" "warn  not git-ignored: plans/.jira-run.lock plans/x.plan.md plans/x/impact.md plans/x.plan.prev.md" "partial"
assert_not_contains "$OUT" "prds/x.md" "prds ignored"
# Only the two newer entries missing (a 1.2-era .gitignore).
printf '%s\n' 'plans/.jira-run.lock' 'plans/*.plan.md' 'prds/' > .gitignore
run "$SETUP" check
assert_eq "$CODE" "0" "exit with old .gitignore"
assert_contains "$OUT" "warn  not git-ignored: plans/x/impact.md plans/x.plan.prev.md —" "only the new two"
assert_not_contains "$OUT" "not git-ignored: plans/.jira-run.lock" "old three ignored"

t "check: token env vars required outside fixture mode (JIRA_TRANSPORT=rest)"
sandbox 'JIRA_TRANSPORT=rest'
run "$SETUP" check
assert_contains "$OUT" "FAIL  env JIRA_TOKEN is not set"; assert_eq "$CODE" "1" "exit"
assert_not_contains "$OUT" "warn  no Jira login" "rest is not the mcp path"

t "check: JIRA_TRANSPORT and BB_TRANSPORT are validated"
sandbox 'JIRA_TRANSPORT=sometimes' 'BB_TRANSPORT=carrier-pigeon'; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" "FAIL  JIRA_TRANSPORT must be auto, mcp or rest (is 'sometimes')"
assert_contains "$OUT" "FAIL  BB_TRANSPORT must be rest or mcp (is 'carrier-pigeon')"
assert_eq "$CODE" "1" "exit"
assert_eq "$(requests | jq length)" "0" "nothing was sent"
sandbox; run "$S/jira-conf.sh" JIRA_TRANSPORT; assert_eq "$OUT" "auto" "default JIRA_TRANSPORT"
run "$S/jira-conf.sh" BB_TRANSPORT; assert_eq "$OUT" "rest" "default BB_TRANSPORT"
sandbox 'JIRA_TRANSPORT=mcp'; JIRA_TRANSPORT=rest run "$S/jira-conf.sh" JIRA_TRANSPORT; assert_eq "$OUT" "mcp" "the environment does not override the config"

t "check: JIRA_TRANSPORT=mcp skips the Jira calls and warns what is lost, even with a token"
sandbox 'JIRA_TRANSPORT=mcp' 'BB_TRANSPORT=mcp'; use_fixtures basic
ASDLC_BB_MCP_SERVER=test ASDLC_ALLOW_TEST_BB_PROFILE=1 JIRA_EMAIL=a@example.com JIRA_TOKEN=s3cr3t-value run env -u ASDLC_FIXTURES "$SETUP" check
assert_contains "$OUT" "warn  JIRA_TRANSPORT=mcp: the Jira token checks and REST test calls are skipped"
for w in images watchers sprints "status-name check" "REST fallback for truncated comment threads"; do
  assert_contains "$OUT" "$w" "lost: $w"
done
assert_not_contains "$OUT" "Jira: signed in" "no Jira call"
assert_not_contains "$OUT" "s3cr3t-value" "token value"
assert_eq "$CODE" "0" "warnings alone exit 0"
sandbox 'JIRA_TRANSPORT=mcp'; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" "warn  JIRA_TRANSPORT=mcp: the Jira token checks"
assert_eq "$(requests | jq '[.[] | select(.path | test("/rest/api/"))] | length')" "0" "no Jira request under mcp"
assert_contains "$OUT" "Bitbucket: acme/widgets" "Bitbucket REST unchanged"

t "check: auto without a Jira login takes the mcp path; auto with a login keeps the REST checks"
sandbox 'BB_TRANSPORT=mcp'
ASDLC_BB_MCP_SERVER=test ASDLC_ALLOW_TEST_BB_PROFILE=1 run env -u JIRA_EMAIL -u JIRA_TOKEN "$SETUP" check
assert_contains "$OUT" "warn  no Jira login (JIRA_EMAIL/JIRA_TOKEN) with JIRA_TRANSPORT=auto" "warns"
assert_not_contains "$OUT" "FAIL" "no failure"; assert_eq "$CODE" "0" "exit"
sandbox 'STATUS_DEFAULT=To Do,Idea' 'JIRA_PROJECT_NAME=Widgets'; use_fixtures basic
run "$SETUP" check
assert_contains "$OUT" "Jira: signed in as Test User" "a login (fixture) keeps the REST path"
assert_not_contains "$OUT" "you lose" "no loss warning"

t "check: BB_TRANSPORT=mcp needs a server and a real profile; the test profile is refused; no REST call"
sandbox 'BB_TRANSPORT=mcp'; use_fixtures basic
run env -u ASDLC_BB_MCP_SERVER "$SETUP" check
assert_contains "$OUT" "FAIL  BB_TRANSPORT=mcp needs ASDLC_BB_MCP_SERVER"; assert_eq "$CODE" "1" "no server"
run env ASDLC_BB_MCP_SERVER=nosuchserver "$SETUP" check
assert_contains "$OUT" "no Bitbucket MCP profile 'nosuchserver'"; assert_contains "$OUT" "use BB_TRANSPORT=rest" "advice"; assert_eq "$CODE" "1" "no profile"
run env ASDLC_BB_MCP_SERVER=test "$SETUP" check
assert_contains "$OUT" "is for tests only"; assert_eq "$CODE" "1" "test profile refused"
run env ASDLC_BB_MCP_SERVER=anyserver ASDLC_BB_MCP_PROFILE=test ASDLC_ALLOW_TEST_BB_PROFILE=1 "$SETUP" check
assert_contains "$OUT" "ok    BB_TRANSPORT=mcp: server anyserver, profile test"; assert_eq "$CODE" "0" "exit"
assert_not_contains "$OUT" "Bitbucket: acme" "no Bitbucket REST call"
assert_not_contains "$OUT" "BITBUCKET_TOKEN" "no Bitbucket token check"
assert_eq "$(requests | jq '[.[] | select(.path | test("/repositories/"))] | length')" "0" "no Bitbucket request"

t "templates: copies the shipped ticket templates once and never overwrites; check validates an override"
sandbox 'JIRA_PROJECT_NAME=Widgets' 'STATUS_DEFAULT=To Do,Idea'; use_fixtures basic
TPLD="$ROOT/plugins/asdlc/jira/templates/tickets"
run "$SETUP" templates
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "created: .asdlc/ticket-templates/bug.md"; assert_contains "$OUT" "created: .asdlc/ticket-templates/feature.md"
assert_contains "$OUT" "Paste your team's exact template text over these files" "says what to do next"
assert_eq "$(cmp "$TPLD/bug.md" .asdlc/ticket-templates/bug.md && echo same)" "same" "bug copy is the shipped file"
assert_eq "$(cmp "$TPLD/feature.md" .asdlc/ticket-templates/feature.md && echo same)" "same" "feature copy is the shipped file"
echo "# team text" >> .asdlc/ticket-templates/bug.md
run "$SETUP" templates
assert_contains "$OUT" "exists: .asdlc/ticket-templates/bug.md (left unchanged)"; assert_contains "$(cat .asdlc/ticket-templates/bug.md)" "# team text" "never overwritten"
"$SETUP" docs >/dev/null
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "0" "check passes with the copies"; assert_contains "$OUT" "ok    ticket template override: .asdlc/ticket-templates/bug.md keeps every required heading"
grep -v '^## Goal' "$TPLD/feature.md" > .asdlc/ticket-templates/feature.md
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "1" "an override without Goal fails"; assert_contains "$OUT" 'FAIL  ticket template override: ticket template: '; assert_contains "$OUT" 'has no "Goal" heading'
rm .asdlc/ticket-templates/feature.md; ln -s "$TPLD/feature.md" .asdlc/ticket-templates/feature.md
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "1" "a symlinked override fails"; assert_contains "$OUT" "FAIL  ticket template override feature.md is a symbolic link"
sandbox; rm -rf .asdlc/x; mkdir -p "$SB/real"; ln -s "$SB/real" .asdlc/ticket-templates
run "$SETUP" templates; assert_eq "$CODE" "1" "templates refuses a symlinked directory"; assert_eq "$(ls "$SB/real" | wc -l | tr -d ' ')" "0" "and writes nothing through it"
sandbox; use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=x run "$SETUP" check; assert_contains "$OUT" "ok    ticket templates: the shipped generic ones are used" "no override: said once"

t "check: strict needs the Needs-info status (M4b S3-2, fail closed): FAIL when REST shows it missing and when it cannot be read (MCP only)"
sandbox 'TICKET_CHECK_MODE=strict' 'JIRA_PROJECT_NAME=Widgets'; use_fixtures basic; "$SETUP" docs >/dev/null
run "$SETUP" check
assert_eq "$CODE" "0" "strict, status present (REST fixture): exit"
assert_contains "$OUT" 'ok    status STATUS_NEEDS_INFO: "Needs info"' "present"
assert_contains "$OUT" "ok    TICKET_CHECK_MODE=strict" "strict is real now: no 'checked as warn' warning"
assert_not_contains "$OUT" "arrives in" "no promise left"
sandbox 'TICKET_CHECK_MODE=strict' 'STATUS_NEEDS_INFO=Waiting' 'JIRA_PROJECT_NAME=Widgets'; use_fixtures basic; "$SETUP" docs >/dev/null
run "$SETUP" check
assert_eq "$CODE" "1" "strict, status missing over REST: exit"
assert_contains "$OUT" 'FAIL  status STATUS_NEEDS_INFO: "Waiting" is not in the PROJ workflow' "FAIL, not warn"
assert_contains "$OUT" "a Jira admin must add it"
sandbox 'TICKET_CHECK_MODE=strict' 'STATUS_NEEDS_INFO=needs info' 'JIRA_PROJECT_NAME=Widgets'; use_fixtures basic; "$SETUP" docs >/dev/null
run "$SETUP" check; assert_contains "$OUT" 'FAIL  status STATUS_NEEDS_INFO: "needs info" differs in case' "a case difference fails in strict"
sandbox 'TICKET_CHECK_MODE=strict' 'JIRA_TRANSPORT=mcp' 'JIRA_PROJECT_NAME=Widgets'; use_fixtures basic; "$SETUP" docs >/dev/null
run "$SETUP" check
assert_eq "$CODE" "1" "strict over MCP only: exit"
assert_contains "$OUT" "FAIL  TICKET_CHECK_MODE=strict: strict needs one REST read to confirm STATUS_NEEDS_INFO" "fail closed; with a login set the message says the transport is the problem"
assert_contains "$OUT" "set JIRA_TRANSPORT=auto (or rest)" "and what to change"
assert_not_contains "$OUT" "set JIRA_EMAIL and JIRA_TOKEN" "not the misleading advice"
run env -u ASDLC_FIXTURES -u JIRA_EMAIL -u JIRA_TOKEN "$SETUP" check
assert_contains "$OUT" "FAIL  TICKET_CHECK_MODE=strict: strict needs a Jira login once" "explicit mcp and no login: the login message"
assert_eq "$(requests | jq '[.[] | select(.path | test("/rest/api/"))] | length')" "0" "and no Jira request was made"
sandbox 'TICKET_CHECK_MODE=strict'; use_fixtures basic; "$SETUP" docs >/dev/null
run env -u ASDLC_FIXTURES -u JIRA_EMAIL -u JIRA_TOKEN "$SETUP" check
assert_contains "$OUT" "FAIL  TICKET_CHECK_MODE=strict: strict needs a Jira login once" "auto without a login is MCP only too"
sandbox 'TICKET_CHECK_MODE=warn' 'JIRA_TRANSPORT=mcp' 'JIRA_PROJECT_NAME=Widgets'; use_fixtures basic; "$SETUP" docs >/dev/null
run "$SETUP" check; assert_not_contains "$OUT" "strict needs a Jira login" "warn mode over MCP only: unchanged"
sandbox 'STATUS_NEEDS_INFO=Waiting' 'JIRA_PROJECT_NAME=Widgets'; use_fixtures basic; "$SETUP" docs >/dev/null
run "$SETUP" check; assert_contains "$OUT" 'warn  status STATUS_NEEDS_INFO: "Waiting"' "warn mode: still a warning"


t "check: the topic list is shown (built-ins plus the project's words); a bad word fails and says why"
sandbox 'SENSITIVE_TOPICS=Voucher, access ,loyalty'; use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "ok    topics: access,permission,payment,billing,pii,secret,migration,voucher,loyalty" "built-ins first, then the project's words, no duplicate"
sandbox; use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=x run "$SETUP" check
assert_contains "$OUT" "ok    topics: access,permission,payment,billing,pii,secret,migration" "no project words: the built-ins"
sandbox 'SENSITIVE_TOPICS=voucher,two words,v0ucher'; use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "1" "a bad word fails the check"
assert_contains "$OUT" "FAIL  SENSITIVE_TOPICS: 'two words' is not a single word of letters: every review is council until it is fixed" "the bad word is named"

t "docs: a path the path rule refuses is a FAIL naming the key, and nothing is written (the rule itself: test-learn.sh)"
OUTSIDE="$(mktemp -d)"; SANDBOXES+=("$OUTSIDE")
for kv in 'ACCESS_RULES_PATH=plans/a.md' 'KNOWN_TRAPS_PATH=../t.md'; do
  sandbox "$kv"; run "$SETUP" docs
  assert_eq "$CODE" "1" "$kv: exit"; assert_contains "$OUT" "FAIL  ${kv%%=*}" "$kv: names the key"
  assert_eq "$(find . -path ./.git -prune -o -path ./.asdlc -prune -o -type f -print | wc -l | tr -d ' ')" "0" "$kv: nothing written"
done
sandbox; ln -s "$OUTSIDE" docs
run "$SETUP" docs; assert_eq "$CODE" "1" "a symbolic link: exit"; assert_contains "$OUT" "FAIL  ACCESS_RULES_PATH"
assert_eq "$(ls "$OUTSIDE" | wc -l | tr -d ' ')" "0" "nothing in the link's target"

t "check: a refused docs path fails; entry counts and format warnings otherwise"
sandbox; use_fixtures basic; "$SETUP" docs >/dev/null
cp "$FIXTURES/learn/known-traps.md" docs/known-traps.md; cp "$FIXTURES/learn/access-rules.md" docs/access-rules.md
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "0" "warnings only"
assert_contains "$OUT" "ok    docs/known-traps.md exists (3 entries)" "traps count"
assert_contains "$OUT" "ok    docs/access-rules.md exists (2 entries)" "access count"
assert_contains "$OUT" 'warn  docs/known-traps.md: T-004 lacks "Rule:"' "a missing field"
assert_not_contains "$OUT" "docs/access-rules.md:" "the clean file has no warning"

t "check: trap Test lines are checked for a file and a definition line"
sandbox; use_fixtures basic; "$SETUP" docs >/dev/null
cp "$FIXTURES/learn/known-traps-tests.md" docs/known-traps.md
mkdir -p tests web plans
printf 'import pytest\n\n# def test_commented():\ndef test_refund_capped():\n    assert True\n\nclass TestRefund:\n    def test_partial(self):\n        pass\n' > tests/test_refund.py
printf "describe('refunds', () => {\n  it('caps the refund', () => {});\n});\n" > web/refund.test.js
ln -s test_refund.py tests/test_link.py
printf 'def test_t():\n    pass\n' > plans/x.py
LONG="tests/$(printf 'a%.0s' $(seq 1 90)).py"
printf '\n## T-117 | 2026-03-01 | PROJ-1 (caused by unknown)\nTest: %s::%s\n' "$LONG" "test_$(printf 'b%.0s' $(seq 1 90))" >> docs/known-traps.md
JIRA_TOKEN=x run "$SETUP" check
W="warn  docs/known-traps.md:"
for id in T-101 T-102 T-103 T-113; do assert_not_contains "$OUT" "$W $id " "$id: found, no warning"; done
assert_contains "$OUT" "$W T-104 Test file tests/test_gone.py not found" "a missing file"
assert_contains "$OUT" "$W T-105 Test \"test_absent\" has no definition line in tests/test_refund.py" "a missing name"
assert_contains "$OUT" "$W T-106 Test path tests/test_link.py is refused by the path rule" "a symlinked test file"
assert_contains "$OUT" "$W T-107 Test path ../x.py is refused by the path rule" "a path outside the repo"
assert_contains "$OUT" "$W T-108 Test path plans/x.py is refused by the path rule" "a path under plans/ (the file exists)"
assert_contains "$OUT" "$W T-109 Test is not \"<path>::<test name>\", so it cannot be checked" "free text"
assert_contains "$OUT" "$W T-110 Test is not \"<path>::<test name>\", so it cannot be checked" "the placeholder"
assert_contains "$OUT" "$W T-111 Test file tests/test_later.py not found: it lands with PROJ-9's fix and may not have landed yet" "pending, no file yet"
assert_contains "$OUT" "$W T-112 Test \"test_soon\" has no definition line in tests/test_refund.py: it lands with PROJ-9's fix and may not have landed yet" "pending, no name yet"
assert_contains "$OUT" "$W T-114 Test \"test_refund_capped (lands with proj-8's fix)\" has no definition line in tests/test_refund.py" "a suffix without a key stays part of the name"
assert_not_contains "$(printf '%s\n' "$OUT" | grep -F "$W T-114")" "may not have landed" "and is not pending"
assert_contains "$OUT" "$W T-115 Test \"test_commented\" has no definition line" "a comment line is not a definition"
assert_not_contains "$OUT" "$W T-116 Test" "an empty Test is not looked up (the format check says it is empty)"
assert_contains "$OUT" "$W T-116 \"Test:\" is empty" "the format warning"
assert_contains "$OUT" "$W T-117 Test file ${LONG:0:80} not found" "the path cut at 80 bytes"
assert_not_contains "$OUT" "${LONG:0:81}" "and not longer"
assert_eq "$(printf '%s\n' "$OUT" | grep -cE "^$W T-1[0-9]+ Test( |$)")" "12" "one Test warning per entry that has a problem (T-104 to T-112, T-114, T-115, T-117), no other"

t "check: these are warnings only (exit 0 when nothing else fails)"
assert_eq "$CODE" "0" "exit"
assert_not_contains "$OUT" "FAIL" "no FAIL line"
assert_contains "$OUT" "All checks passed." "passed"
{ printf '<!-- Entries start below this line, newest first. -->\n'
  for i in $(seq 201 253); do printf '## T-%s | 2026-03-01 | PROJ-1 (caused by unknown)\nTest: tests/test_gone.py::test_%s\n' "$i" "$i"; done; } > docs/known-traps.md
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "0" "53 entries: exit"
assert_eq "$(printf '%s\n' "$OUT" | grep -c "Test file tests/test_gone.py not found")" "50" "at most 50 Test lines checked"
assert_contains "$OUT" "$W (3 more Test lines not checked)" "then one line for the rest"
assert_not_contains "$OUT" "$W T-251 Test" "the 51st is not checked"

finish
