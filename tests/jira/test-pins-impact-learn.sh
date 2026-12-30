#!/usr/bin/env bash
# impact.md's three learning-loop lines (known traps matched, access rules matched, access topics) and the
# path rule on the header line; pins for the files this change touched. Offline; a fixture repo per test.
. "$(dirname "$0")/helpers.sh"
SCAN="$SHARED/impact-scan.sh"
P="$ROOT/plugins/asdlc"
export ASDLC_IMPACT_NOW="2000-01-01T00:00:00Z"

# A repo with a terms file and the fixture docs' directory; extra args are config lines.
repo() {
  sandbox "$@"
  mkdir -p plans/PROJ-1 src docs
  printf 'access\n' > plans/PROJ-1/terms.txt
  printf 'def access(x):\n    return access_level + access\n' > src/views.py
}

# ---- the three learning-loop lines (known traps matched, access rules matched, access topics) ----
t "known traps and access rules that share a term or a topic are named, and the project's words count as access topics"
repo "SENSITIVE_TOPICS=badge"
cp "$FIXTURES/learn/access-rules.md" docs/access-rules.md; cp "$FIXTURES/learn/known-traps.md" docs/known-traps.md
printf 'badge_level\nbadge_color\n' > plans/PROJ-1/terms.txt
run "$SCAN" PROJ-1
assert_eq "$CODE" "0" "exit"
H="$(sed -n '3,7p' plans/PROJ-1/impact.md)"
assert_eq "$H" "Access rules: docs/access-rules.md (present) | Known traps: docs/known-traps.md (present)
Known traps matched: T-003 (badge_level)
Access rules matched: HD downloads (badge_level)
Access topics: access, permission, badge
Sensitive topics: access, permission, payment, billing, pii, secret, migration, badge | Sensitive paths: $(grep -o 'Sensitive paths: .*' plans/PROJ-1/impact.md | cut -c18-)" "header lines, exact"
t "a shared topic alone (route b) is listed as 'topic <word>'; two entries are joined with ';'"
printf 'badge_color\nchat_view\n' > plans/PROJ-1/terms.txt
run "$SCAN" PROJ-1 --reset
M="$(cat plans/PROJ-1/impact.md)"
assert_contains "$M" "
Known traps matched: T-003 (topic badge)
" "trap by topic"
assert_contains "$M" "
Access rules matched: HD downloads (topic badge); Live chat (chat_view)
" "two access entries"
t "no match: none; no files: (file missing); no config: Access topics has no project words"
printf 'nothingmatches\n' > plans/PROJ-1/terms.txt
run "$SCAN" PROJ-1 --reset
M="$(cat plans/PROJ-1/impact.md)"
assert_contains "$M" "
Known traps matched: none
Access rules matched: none
" "none"
repo; rm .asdlc/jira.conf
run "$SCAN" PROJ-1
M="$(cat plans/PROJ-1/impact.md)"
assert_contains "$M" "
Known traps matched: (file missing)
Access rules matched: (file missing)
Access topics: access, permission
" "missing files, no config"
t "a refused path is marked, never read, and the scan still exits 0"
repo "ACCESS_RULES_PATH=lnk/a.md" "KNOWN_TRAPS_PATH=../t.md"
mkdir real; cp "$FIXTURES/learn/access-rules.md" real/a.md; ln -s real lnk
printf 'badge_level\n' > plans/PROJ-1/terms.txt
run "$SCAN" PROJ-1
assert_eq "$CODE" "0" "exit"
M="$(cat plans/PROJ-1/impact.md)"
assert_contains "$M" "Access rules: lnk/a.md (refused) | Known traps: ../t.md (refused)" "values marked"
assert_contains "$M" "
Known traps matched: (path refused)
Access rules matched: (path refused)
" "nothing read through a refused path"
assert_not_contains "$M" "HD downloads" "the entry behind the link was not read"
repo "ACCESS_RULES_PATH=docs/same.md" "KNOWN_TRAPS_PATH=DOCS/SAME.md"
run "$SCAN" PROJ-1
assert_contains "$(cat plans/PROJ-1/impact.md)" "Access rules: docs/same.md (refused) | Known traps: DOCS/SAME.md (refused)" "the same file twice: both refused"
t "a refused value shown in impact.md is ASCII only, under a UTF-8 locale too"
repo "ACCESS_RULES_PATH=docs/caf$(printf '\303\251\342\200\213\342\200\256')x.md" "KNOWN_TRAPS_PATH=docs/t.md"
LC_ALL=en_US.UTF-8 run "$SCAN" PROJ-1
assert_eq "$CODE" "0" "exit"
assert_eq "$(sed -n 3p plans/PROJ-1/impact.md | LC_ALL=C grep -c '[^ -~]' || true)" "0" "no byte outside printable ASCII"
assert_contains "$(sed -n 3p plans/PROJ-1/impact.md)" "(refused)" "marked refused"
t "a matcher failure is said in the line; the scan still exits 0 and the other lines stay"
repo "SENSITIVE_TOPICS=badge"
cp "$FIXTURES/learn/access-rules.md" docs/access-rules.md; cp "$FIXTURES/learn/known-traps.md" docs/known-traps.md
P2="$TEST_TMP/plug"; rm -rf "$P2"; mkdir -p "$P2"
cp -R "$ROOT/plugins/asdlc/." "$P2/"; rm "$P2/scripts/impact-core.sh"
printf '#!/bin/bash\ncase " $* " in *" --topic-hits "*|*" --topic-hits-all "*) exit 2 ;; esac\nexec "%s/shared/scripts/impact-core.sh" "$@"\n' "$ROOT" > "$P2/scripts/impact-core.sh"
chmod +x "$P2/scripts/impact-core.sh"
printf 'badge_level\n' > plans/PROJ-1/terms.txt
run "$P2/scripts/impact-scan.sh" PROJ-1
assert_eq "$CODE" "0" "exit"
M="$(cat plans/PROJ-1/impact.md)"
assert_contains "$M" "
Known traps matched: (could not be read)
Access rules matched: (could not be read)
Access topics: access, permission, badge
" "the failure, and the topics line"
assert_contains "$M" "## \`badge_level\`" "the scan body is there"
t "a heading is shown cleaned: no ; or |, 80 bytes at most"
repo
printf '<!-- Entries start below this line. -->\n\n## Q;A | live %090d\nWho can access: x\nWhat grants it: a zorb_flag\nWhere the check lives: a/b.py\nAlso shown on screen as: none\nLast checked: 2026-01-01\n' 0 > docs/access-rules.md
printf 'zorb_flag\n' > plans/PROJ-1/terms.txt
run "$SCAN" PROJ-1
line="$(grep '^Access rules matched:' plans/PROJ-1/impact.md)"
assert_eq "$line" "Access rules matched: QA  live $(printf '%090d' 0 | cut -c1-71) (zorb_flag)" "cleaned and cut"

t "the topic reader: lib.sh alone knows the built-in list; the scan asks it for the project's words"
assert_contains "$(cat "$P/scripts/impact-scan.sh")" "asdlc_topics project" "the new argument"
assert_eq "$(grep -c 'ASDLC_TOPICS_BUILTIN' "$P/scripts/impact-scan.sh" || true)" "0" "the scan never reads the built-in list itself"
t "the scan uses the one path rule and the one matcher, and keeps no pattern of its own"
assert_contains "$(cat "$P/scripts/impact-scan.sh")" "learn_path_ok" "path rule"
assert_contains "$(cat "$P/scripts/impact-scan.sh")" "learn_match" "matcher"
assert_eq "$(grep -cE "^[[:space:]]*case .* in ''\|/\*|\*\.\.\*\)" "$P/scripts/impact-scan.sh" || true)" "0" "no case pattern for paths"
t "shared/ is unchanged by this task (the plugin calls impact-core.sh through its link)"
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  git -C "$ROOT" diff --quiet HEAD -- shared/ && ok || nok "shared/ has uncommitted changes"
  git -C "$ROOT" diff --quiet HEAD -- tests/ovo/ && ok || nok "tests/ovo has uncommitted changes"
fi
t "no private plan ids in the files this task touched"
for f in plugins/asdlc/scripts/impact-scan.sh plugins/asdlc/jira/scripts/lib.sh tests/jira/test-pins-impact-learn.sh; do
  assert_eq "$(grep -cE "(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)" "$ROOT/$f" | tr -d ' ')" "0" "$f"
done
t "the README says what the three lines are"
R="$(cat "$P/jira/README.md")"
assert_contains "$R" "Known traps matched:" "traps line"
assert_contains "$R" "Access rules matched:" "access line"
assert_contains "$R" "Access topics:" "topics line"

finish
