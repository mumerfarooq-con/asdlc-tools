#!/usr/bin/env bash
# Pins for learn-lib.sh and the places that use its path rule (the access-rules and known-traps files).
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
LIB="$P/scripts/learn-lib.sh"

t "learn-lib.sh is sourced, not run, and sets no shell option"
assert_not_contains "$(head -n1 "$LIB")" "#!" "no shebang"
assert_eq "$(grep -cE '^[[:space:]]*(set -[euxo]|set \+[euxo]|trap )' "$LIB" || true)" "0" "no set or trap line"
assert_eq "$(bash -c ". '$LIB'; echo \$-")" "$(bash -c 'echo $-')" "sourcing leaves the shell options alone"
# Compared with a bare shell: a runner may start bash with a signal ignored, which trap -p lists.
assert_eq "$(bash -c ". '$LIB'; trap -p")" "$(bash -c 'trap -p')" "and sets no trap"
[ ! -x "$LIB" ] && ok || nok "learn-lib.sh is executable"
for L2 in learn-draft-lib.sh key-lib.sh; do
  F="$P/scripts/$L2"
  assert_not_contains "$(head -n1 "$F")" "#!" "$L2: no shebang"
  assert_eq "$(grep -cE '^[[:space:]]*(set -[euxo]|set \+[euxo]|trap )' "$F" || true)" "0" "$L2: no set or trap line"
  assert_eq "$(bash -c ". '$F'; echo \$-")" "$(bash -c 'echo $-')" "$L2: sourcing leaves the shell options alone"
  assert_eq "$(bash -c ". '$F'; trap -p")" "$(bash -c 'trap -p')" "$L2: and sets no trap"
  [ ! -x "$F" ] && ok || nok "$L2 is executable"
done

t "the marker constants are the templates' lines; the open-question words are one string"
. "$LIB"
assert_eq "$(grep -cxF "$LEARN_ACCESS_MARKER" "$P/jira/templates/docs/access-rules.md")" "1" "access marker"
assert_eq "$(grep -cxF "$LEARN_TRAPS_MARKER" "$P/jira/templates/docs/known-traps.md")" "1" "traps marker"
assert_eq "$LEARN_ASK_MISSING" "access rules missing for" "the open question"
assert_contains "$(cat "$P/jira/templates/docs/access-rules.md")" "\"$LEARN_ASK_MISSING <thing>\"" "the access-rules template says it the same way"

t "the path regex is one: learn-lib's equals the reviewers' prose allowlist"
assert_eq "$(grep -c "^LEARN_PATH_RE=" "$LIB")" "1" "defined once"
assert_eq "$(grep -c '\$LEARN_PATH_RE' "$LIB")" "1" "and used once, by learn_path_ok"
for f in agents/pr-reviewer.md agents/pr-reviewer-security.md agents/pr-reviewer-correctness.md agents/prd-reviewer.md docs/threat-checklist.md; do
  assert_contains "$(cat "$P/$f")" "\`$LEARN_PATH_RE\`" "$f quotes the same regex"
done
assert_eq "$LEARN_PATH_RE" '^[A-Za-z0-9._/-]+$' "the regex"

t "the scripts that read the files use learn_path_ok and keep no case pattern of their own"
for f in jira/scripts/jira-setup.sh scripts/tree-lib.sh; do
  assert_contains "$(cat "$P/$f")" "learn_path_ok" "$f calls the rule"
  assert_eq "$(grep -cE "case \"\\\$f\" in ''\|/\*\|\*\.\.\*\)" "$P/$f" || true)" "0" "$f: no case pattern for the path"
done
assert_contains "$(cat "$P/jira/scripts/jira-setup.sh")" "learn_paths_ok" "jira-setup checks the pair"
assert_contains "$(cat "$P/jira/scripts/jira-setup.sh")" 'learn-lib.sh' "jira-setup sources the library"
assert_contains "$(cat "$P/scripts/tree-lib.sh")" 'learn-lib.sh' "tree-lib sources the library"

t "the trap entry and trap test readers live in learn-lib.sh, and jira-setup uses the one definition-line rule"
for fn in learn_trap_entries learn_trap_tests; do
  assert_eq "$(grep -c "^$fn()" "$LIB")" "1" "$fn is defined in learn-lib.sh"
  assert_contains "$(sed -n '1,/^if declare -F/p' "$LIB")" "#   $fn <file>" "$fn is in the header"
  assert_eq "$(grep -c "$fn" "$P/scripts/learn-draft-lib.sh" || true)" "0" "$fn is not in learn-draft-lib.sh"
done
SETUP_SRC="$(cat "$P/jira/scripts/jira-setup.sh")"
assert_contains "$SETUP_SRC" '. "$ASDLC_SHARED_SCRIPTS/msw-lib.sh"' "jira-setup sources msw-lib.sh"
assert_contains "$SETUP_SRC" 'msw_defined "$TOP/$p" "$n"' "and checks a trap test with msw_defined"
assert_contains "$SETUP_SRC" 'learn_guard_path_ok "$p" "$TOP"' "and the guard-test path rule"
assert_contains "$SETUP_SRC" '< <(learn_trap_tests "$TOP/$f")' "reading the Test lines through learn_trap_tests"
assert_eq "$(grep -cE 'specify|scenario' "$P/jira/scripts/jira-setup.sh" || true)" "0" "no definition keywords of its own"
assert_eq "$(bash -c 'v1="$(set)"; . "$1" >/dev/null 2>&1; v2="$(set)"; diff <(printf "%s\n" "$v1" | grep -E "^[A-Z_]+=" | grep -v "^BASH_\|^_=\|^PIPESTATUS=\|^v1=") <(printf "%s\n" "$v2" | grep -E "^[A-Z_]+=" | grep -v "^BASH_\|^_=\|^PIPESTATUS=\|^v1=\|^v2=") | grep "^>" | sed "s/=.*//"' _ "$P/scripts/msw-lib.sh")" "> MSW_MAX_ITEMS" "sourcing msw-lib.sh sets only MSW_MAX_ITEMS"

t "the planner prompts skip a path marked (refused)"
assert_contains "$(grep -F 'known-traps files (paths are in' "$P/agents/prd-planner.md")" 'skip a path marked `(refused)`' "prd-planner"
assert_contains "$(grep -F 'known-traps paths from' "$P/docs/plan-only-flow.md")" '`(refused)`' "plan-only-flow"
assert_contains "$(grep -F 'jira-setup.sh' "$P/commands/jira-setup.md" | head -n 3)$(sed -n 20,30p "$P/commands/jira-setup.md")" "is refused" "the jira-setup command says a bad path is refused"

t "the word pass covers tests/"
assert_contains "$(grep -F 'IDENT_DIRS=' "$ROOT/tests/jira/test-hygiene.sh")" '$ROOT/tests' "IDENT_DIRS"
assert_contains "$(grep -F 'project-specific words in tests/' "$ROOT/tests/jira/test-hygiene.sh")" "tests/" "the whole-word scan"

t "no private plan ids in the files of this change"
files="$LIB $P/jira/scripts/jira-setup.sh $P/scripts/tree-lib.sh $P/commands/jira-setup.md $P/docs/plan-only-flow.md $P/agents/prd-planner.md"
files="$files $ROOT/tests/jira/test-learn.sh $ROOT/tests/jira/test-pins-learn.sh $ROOT/tests/jira/fixtures/learn/known-traps.md $ROOT/tests/jira/fixtures/learn/access-rules.md"
files="$files $ROOT/tests/jira/fixtures/learn/known-traps-tests.md $ROOT/tests/jira/test-setup.sh"
hits="$(grep -nE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' $files || true)"
assert_eq "$hits" "" "private ids"
assert_eq "$(grep -nE '(Task [0-9]|S[0-9] Task)' "$LIB" || true)" "" "learn-lib.sh names no plan task"
assert_eq "$(sed -n '/learn-lib.sh/p' "$P/jira/README.md" | grep -cE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' || true)" "0" "README line"

t "learn_match asks the matcher for every word on a token, once per route, with no pass loop"
MATCH_SRC="$(sed -n '/^learn__match_run()/,/^}/p' "$LIB")"
assert_eq "$(printf '%s\n' "$MATCH_SRC" | grep -c -- '"$LEARN_CORE" --topic-hits-all ')" "3" "route (a), route (b) and the terms' topics"
assert_eq "$(printf '%s\n' "$MATCH_SRC" | grep -c -- '--topic-hits ' || true)" "0" "never the first-word-only flag"
assert_eq "$(grep -c 'LEARN_TERM_PASSES\|while ' "$LIB" || true)" "0" "no drop-and-rerun loop and no pass knob"
assert_contains "$(sed -n '1,12p' "$LIB" | tr '\n' ' ' | tr -s ' #' ' ')" "scripts/review-traps.sh, jira/scripts/jira-context.sh trap-hint" "the header names every reader of the traps file"
assert_eq "$(grep -cE '(^|[^A-Za-z0-9])[SMPT][0-9]($|[^0-9])' "$LIB" || true)" "0" "no private plan or eval id"
[ "$(wc -l < "$LIB")" -lt 600 ] && ok || nok "learn-lib.sh has 600 lines or more"

t "the docs give the term cap the library uses"
assert_eq "$LEARN_TERM_ENTRIES_MAX" "2" "the cap"
assert_contains "$(cat "$P/jira/README.md")" "A term that more than $LEARN_TERM_ENTRIES_MAX entries name counts for none of them" "README"
assert_contains "$(cat "$ROOT/CHANGELOG.md")" "A term that more than $LEARN_TERM_ENTRIES_MAX entries name counts for none of them" "CHANGELOG"

t "the release files say the same thing"
assert_eq "$(grep -c '^## \[1.23.0\] - 2026-12-29$' "$ROOT/CHANGELOG.md")" "1" "CHANGELOG has the 1.23.0 entry"
cl="$(sed -n '/^## \[1.23.0\]/,/^## \[1.22.2\]/p' "$ROOT/CHANGELOG.md")"
for h in "### Added" "### Changed" "### Upgrading"; do assert_contains "$cl" "$h" "CHANGELOG 1.23.0 has $h"; done
assert_eq "$(printf '%s\n' "$cl" | grep -cE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' || true)" "0" "no private ids in the CHANGELOG entry"
assert_eq "$(grep -c '^## Access rules and known traps' "$P/jira/README.md")" "1" "README section"
assert_eq "$(sed -n '/^## Access rules and known traps/,/^## The ticket context/p' "$P/jira/README.md" | grep -cE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' || true)" "0" "no private ids in the README section"

finish
