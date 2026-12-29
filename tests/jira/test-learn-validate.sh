#!/usr/bin/env bash
# plan-state.sh validate: the warnings W1-W4 for the access-rules and known-traps files (warn only).
# Offline. impact.md is written here, line by line, the way impact-scan.sh writes it; validate must not
# read the display lines for the match, only for the gate and the topic words.
. "$(dirname "$0")/helpers.sh"
PS="$SHARED/plan-state.sh"
FX="$FIXTURES/learn"
TAB=$'\t'
W1="warn: Context used: known trap T-003 matches this change's terms but is not cited"
W2="warn: Context used: access-rules entry \"HD downloads\" matches this change's terms but is not cited"
W3a='warn: Risk names the access topic "'
W3b='" but no access-rules entry is cited and no open question says "access rules missing for <thing>"'
W4="warn: Changes: Task 1 changes downloads/permissions.py, where the access check for \"HD downloads\" lives, and no task updates docs/access-rules.md"
WX="warn: the access-rules and known-traps match could not run"

# repo [conf line...]: a sandbox with the fixture docs, the terms and a scan's impact.md.
repo() {
  sandbox "$@"; mkdir -p docs plans/PROJ-7
  cp "$FX/access-rules.md" docs/access-rules.md; cp "$FX/known-traps.md" docs/known-traps.md
  printf 'badge_level\n' > plans/PROJ-7/terms.txt
  impact "badge"
}
# impact <extra project word, or empty>: the header of a 1.23.0 scan (the match lines are display only).
impact() {
  local w="${1:-}" acc="access, permission" sens="access, permission, payment, billing, pii, secret, migration"
  [ -z "$w" ] || { acc="$acc, $w"; sens="$sens, $w"; }
  {
    printf '# Impact scan: PROJ-7\n'
    printf 'Pass: 1 | Terms: 1 | Roots: . | Generated: 2026-01-01T00:00:00Z\n'
    printf 'Access rules: docs/access-rules.md (present) | Known traps: docs/known-traps.md (present)\n'
    printf 'Known traps matched: %s\n' "${KT:-none}"
    printf 'Access rules matched: %s\n' "${AR:-none}"
    printf 'Access topics: %s\n' "$acc"
    printf 'Sensitive topics: %s | Sensitive paths: x\n' "$sens"
    printf -- '- Known traps matched: T-009 (a hit line, never the header)\n'
  } > plans/PROJ-7/impact.md
}
# plan: the complete plan. TOPICS, CTX, OQ and CHG are the values under Risk, Context used, Open questions
# and Changes (a task text); the defaults cite nothing and touch the access check's file.
plan() {
  cat > plans/PROJ-7.plan.md <<PLAN
# PROJ-7: header label

## Goal
${GOAL-Show the member level as a label.}

## Context used
- ${CTX-ticket description}

## What else uses this
| # | Where | Verdict | Why |
|---|-------|---------|-----|
| 1 | api/export.py:10 | needs change | reads the flag |

## Must still work
- Members can still download.

## Changes
### Task 1: label
Goal: ${TGOAL-do it}
Files: ${CHG-downloads/permissions.py}

## Tests
- test_label covers it

## Risk
Topics: ${TOPICS-badge}
- low

## Open questions
${OQ-None}

## Critic notes
| # | Severity | Finding | Evidence | Planner response |
|---|----------|---------|----------|------------------|
| 1 | note | nothing missing | PROJ-7 | addressed in Changes |
PLAN
}
v() { run "$PS" validate PROJ-7; }
warns() { printf '%s\n' "$ERR" | grep -c '^warn:' || true; }
unset TOPICS CTX OQ CHG GOAL KT AR

t "all four warnings fire on a minimal plan, and the verdict stays VALID"
repo; plan; v
assert_eq "$OUT/$CODE" "VALID/0" "verdict"
assert_contains "$ERR" "$W1" "W1"; assert_contains "$ERR" "$W2" "W2"
assert_contains "$ERR" "${W3a}badge${W3b}" "W3"; assert_contains "$ERR" "$W4" "W4"
assert_eq "$(warns)" "4" "exactly four warnings"


t "W1: citing the trap id silences it, and only it"
CTX="ticket description, known trap T-003 applied (the header gets its own value)"; plan; v
assert_not_contains "$ERR" "known trap T-003" "W1 silent"
assert_contains "$ERR" "$W2" "W2 still"; assert_eq "$(warns)" "3" "three left"

t "W1 boundary: T-0031 and T-003x do not satisfy T-003, T-003. and (T-003) do"
for c in "cites T-0031" "cites T-003x" "cites XT-003" "cites T-003-b"; do
  CTX="$c"; plan; v; assert_contains "$ERR" "$W1" "W1 stays for [$c]"
done
for c in "cites T-003." "(T-003)" "t-003, then" "T-003"; do
  CTX="$c"; plan; v; assert_not_contains "$ERR" "known trap T-003" "W1 silent for [$c]"
done

t "W2: citing the heading silences it (case-insensitive)"
CTX="the entry HD downloads, who can access it: members"; plan; v
assert_not_contains "$ERR" "access-rules entry \"" "W2 silent"; assert_contains "$ERR" "$W1" "W1 still"
CTX="the entry hd DOWNLOADS"; plan; v
assert_not_contains "$ERR" "access-rules entry \"" "W2 silent, other case"

t "W3: an open question or a cited entry silences it; so does a cited heading"
OQ="- [x] access rules missing for hd downloads -> Answer: none needed, the entry exists"; plan; v
assert_not_contains "$ERR" "Risk names the access topic" "the open question"
assert_contains "$ERR" "$W4" "W4 still"
OQ="- [ ] access rules missing for hd downloads"; plan; v
assert_not_contains "$ERR" "Risk names the access topic" "an open (unanswered) question also counts"
OQ="None"; CTX="HD downloads"; plan; v
assert_not_contains "$ERR" "Risk names the access topic" "a cited entry"
OQ="None"; CTX="Live chat"; plan; v
assert_not_contains "$ERR" "Risk names the access topic" "any heading of the file counts"
unset OQ CTX

t "W3 trigger: an access topic fires; another topic, none and no value do not"
for tp in badge BADGE "badge, payment" access permission "payment, access"; do
  TOPICS="$tp"; plan; v; assert_contains "$ERR" "$W3a" "fires for [$tp]"
done
for tp in payment "payment, billing" none "" "<the sensitive topics this change itself edits, or \"none\">"; do
  TOPICS="$tp"; plan; v; assert_not_contains "$ERR" "Risk names the access topic" "silent for [$tp]"
done
TOPICS="payment, badge"; plan; v; assert_contains "$ERR" "${W3a}badge${W3b}" "the word printed is the access topic"
TOPICS="accessor"; plan; v; assert_not_contains "$ERR" "Risk names the access topic" "a substring is no topic"
unset TOPICS

t "W3: the access topics are the header's: no project word, no badge trigger"
impact ""; plan; v
assert_not_contains "$ERR" "Risk names the access topic" "badge is no access topic here"
TOPICS=access; plan; v; assert_contains "$ERR" "${W3a}access${W3b}" "access always is"
unset TOPICS

t "W3 with an empty or a missing access-rules file: it still fires (no entry for that thing means ask)"
repo; : > docs/access-rules.md; plan; v
assert_contains "$ERR" "${W3a}badge${W3b}" "empty file"; assert_not_contains "$ERR" "access-rules entry \"" "no W2"
assert_not_contains "$ERR" "where the access check" "no W4"
rm docs/access-rules.md; v
assert_contains "$ERR" "${W3a}badge${W3b}" "missing file"; assert_eq "$OUT" "VALID" "still VALID"

t "W4: a task's file token fires it; the rules file named in Changes silences it"
repo; CHG="downloads/permissions.py and docs/access-rules.md"; plan; v
assert_not_contains "$ERR" "where the access check" "W4 silent when the rules file is named"
CHG="docs/access-rules.md downloads/permissions.py"; plan; v
assert_not_contains "$ERR" "where the access check" "any order"
CHG="downloads/permissions.py (see docs/access-rules.md)"; plan; v
assert_not_contains "$ERR" "where the access check" "inside brackets"
CHG="downloads/permissions.py"; plan; v; assert_contains "$ERR" "$W4" "W4"
CHG="downloads/permissions.py, then x"; plan; v; assert_contains "$ERR" "$W4" "W4 after a comma"
CHG="downloads/permissions.py:can_download_hd"; plan; v; assert_contains "$ERR" "$W4" "W4 for a path:function token"
CHG="Edit downloads/permissions.py."; plan; v; assert_contains "$ERR" "$W4" "W4 for a check file at the end of a sentence"
CHG="Edit downloads/permissions.py and update docs/access-rules.md."; plan; v; assert_not_contains "$ERR" "where the access check" "silent for the rules file at the end of a sentence"
CHG="Edit downloads/permissions.py. Then docs/access-rules.md,"; plan; v; assert_not_contains "$ERR" "where the access check" "silent for the rules file before a comma"
# Only a task's Files: line counts: a check file named in passing ("has no diff") is not a change.
CHG="header/labels.py"; TGOAL="keep downloads/permissions.py as it is (no diff)"; plan; v
assert_not_contains "$ERR" "where the access check" "silent for a check file named outside Files:"
CHG="downloads/permissions.py"; TGOAL="see docs/access-rules.md"; plan; v
assert_contains "$ERR" "$W4" "the rules file named outside Files: does not count as an update"
unset CHG TGOAL

t "W4 is an exact token: .pyc, a longer path and a prefix do not fire it"
for c in downloads/permissions.pyc x/downloads/permissions.py downloads/permissions.py.bak downloads/permissions permissions.py xdownloads/permissions.py; do
  CHG="$c"; plan; v; assert_not_contains "$ERR" "where the access check" "silent for [$c]"
done
unset CHG

t "W4: the check file on a second task, and several tasks"
CHG="x.py"; plan
{ cat plans/PROJ-7.plan.md; } | sed 's|^## Tests|### Task 2: more\nFiles: chat/views.py and downloads/permissions.py\n\n## Tests|' > plans/p.tmp; mv plans/p.tmp plans/PROJ-7.plan.md; v
assert_contains "$ERR" "warn: Changes: Task 2 changes downloads/permissions.py, where the access check for \"HD downloads\" lives, and no task updates docs/access-rules.md" "Task 2 named"
assert_contains "$ERR" "warn: Changes: Task 2 changes chat/views.py, where the access check for \"Live chat\" lives" "the second entry"
assert_not_contains "$ERR" "Task 1 changes" "Task 1 is not named"
unset CHG

t "W2 reads the raw heading: an entry with | and & is found when cited as written"
repo
cat > docs/access-rules.md <<'DOC'
# Access rules

<!-- Entries start below this line. -->

## Q&A | live_chat
Who can access: members
What grants it: a flag
Where the check lives: qa/views.py:QaView.get
Also shown on screen as: none
Last checked: 2026-02-01
DOC
printf 'live_chat\n' > plans/PROJ-7/terms.txt
TOPICS=none; plan; v
assert_contains "$ERR" 'warn: Context used: access-rules entry "Q&A | live_chat" matches this change'"'"'s terms but is not cited' "the raw heading"
CTX="Q&A | live_chat (members)"; plan; v
assert_not_contains "$ERR" "access-rules entry \"" "cited verbatim"
unset TOPICS CTX

t "route (b): a term that shares a project topic with a trap, and the same without the topic"
repo; printf 'badge_color\n' > plans/PROJ-7/terms.txt; TOPICS=none; plan; v
assert_contains "$ERR" "$W1" "badge is in the topic list: badge_color meets a trap naming badge_level"
impact ""; v; assert_not_contains "$ERR" "known trap" "no shared topic, no match"
unset TOPICS

t "W1 and W2 are recomputed: the display lines are not read"
repo; KT="T-003 (badge_level)"; AR="HD downloads (badge_level)"; impact badge; printf 'unrelated_thing\n' > plans/PROJ-7/terms.txt; TOPICS=none; plan; v
assert_not_contains "$ERR" "known trap" "display says T-003, the terms do not match: no W1"
assert_not_contains "$ERR" "access-rules entry \"" "no W2"
KT=""; AR=""; printf 'badge_level\n' > plans/PROJ-7/terms.txt; impact badge; v
assert_contains "$ERR" "$W1" "display says none, the terms match: W1"; assert_contains "$ERR" "$W2" "and W2"
unset KT AR TOPICS

t "the docs change after the scan: the current docs are what counts"
repo; TOPICS=none; plan; sed 's/badge_level/token_value/g' docs/known-traps.md > docs/k.tmp; mv docs/k.tmp docs/known-traps.md; v
assert_not_contains "$ERR" "known trap" "the trap no longer names the term"
unset TOPICS

t "the paths come from the config; a refused path is never read and the default is not used instead"
repo "ACCESS_RULES_PATH=rules/access.md" "KNOWN_TRAPS_PATH=rules/traps.md"; mkdir rules
mv docs/access-rules.md rules/access.md; mv docs/known-traps.md rules/traps.md; TOPICS=none; plan; v
assert_contains "$ERR" "$W1" "traps from the configured path"
CHG="downloads/permissions.py"; plan; v
assert_contains "$ERR" "and no task updates rules/access.md" "W4 names the configured path"
repo "ACCESS_RULES_PATH=plans/a.md" "KNOWN_TRAPS_PATH=../k.md"; TOPICS=badge; plan; v
assert_not_contains "$ERR" "known trap" "a refused traps path"
assert_not_contains "$ERR" "access-rules entry \"" "a refused access path"
assert_not_contains "$ERR" "where the access check" "no W4 for a refused path"
assert_contains "$ERR" "$W3a" "W3 does not need the file"
assert_eq "$OUT/$CODE" "VALID/0" "verdict"
unset TOPICS CHG

t "quiet cases: an older impact.md, no impact.md, no terms.txt, a symlinked impact.md"
repo; sed '/^Known traps matched:/d;/^Access rules matched:/d;/^Access topics:/d' plans/PROJ-7/impact.md > plans/i.tmp; mv plans/i.tmp plans/PROJ-7/impact.md
plan; v; assert_eq "$(warns)" "0" "a scan from before 1.23.0: no W-warning"; assert_eq "$OUT/$CODE" "VALID/0" "verdict"
repo; rm plans/PROJ-7/impact.md; plan; v
assert_eq "$(warns)" "0" "no impact.md: nothing"
repo; rm plans/PROJ-7/terms.txt; plan; v; assert_eq "$(warns)" "0" "no terms.txt"
repo; mv plans/PROJ-7/impact.md plans/real.md; ln -s ../real.md plans/PROJ-7/impact.md; plan; v; assert_eq "$(warns)" "0" "a symlinked impact.md"
repo; mv plans/PROJ-7/terms.txt plans/real.txt; ln -s ../real.txt plans/PROJ-7/terms.txt; plan; v; assert_eq "$(warns)" "0" "a symlinked terms.txt"
repo; sed 's/^Known traps matched:/known traps matched:/' plans/PROJ-7/impact.md > plans/i.tmp; mv plans/i.tmp plans/PROJ-7/impact.md; plan; v
assert_eq "$(warns)" "0" "the header key is exact"
repo; { sed '/^Known traps matched:/d' plans/PROJ-7/impact.md; echo 'Known traps matched: T-003'; } > plans/i.tmp; mv plans/i.tmp plans/PROJ-7/impact.md; plan; v
assert_eq "$(warns)" "0" "a gate line below the header (in the hits) does not count"

t "the matcher failing gives the one warning, and the verdict stays"
PLUG="$TEST_TMP/plug"; cp -RP "$ROOT/plugins/asdlc" "$PLUG"; PSX="$PLUG/scripts/plan-state.sh"
rm -f "$PLUG/scripts/impact-core.sh"; printf '#!/bin/sh\nexit 3\n' > "$PLUG/scripts/impact-core.sh"; chmod +x "$PLUG/scripts/impact-core.sh"
repo; plan; run "$PSX" validate PROJ-7
assert_eq "$OUT/$CODE" "VALID/0" "verdict"; assert_contains "$ERR" "$WX" "could not run"
assert_eq "$(printf '%s\n' "$ERR" | grep -c "could not run")" "1" "once"
assert_not_contains "$ERR" "known trap" "no W1"; assert_not_contains "$ERR" "Risk names" "no W3"
rm -f "$PLUG/scripts/impact-core.sh"; ln -s /nonexistent "$PLUG/scripts/impact-core.sh"
run "$PSX" validate PROJ-7; assert_eq "$OUT/$CODE" "VALID/0" "missing core: verdict"; assert_contains "$ERR" "$WX" "missing core"
rm -f "$PLUG/scripts/impact-core.sh"; ln -s "$ROOT/shared/scripts/impact-core.sh" "$PLUG/scripts/impact-core.sh"
run "$PSX" validate PROJ-7; assert_contains "$ERR" "$W1" "a good core again: W1"; assert_not_contains "$ERR" "could not run" "no failure line"

t "verdicts: an INVALID plan stays INVALID with the same problems; the warnings do not add one"
repo; GOAL=""; plan; v
assert_eq "$OUT/$CODE" "INVALID/20" "an empty Goal"; assert_contains "$ERR" "Goal: section is empty" "the problem"
assert_contains "$ERR" "$W1" "and the warnings still print"
unset GOAL
repo; plan; v; assert_eq "$OUT/$CODE" "VALID/0" "valid with warnings"
sed 's/^## Open questions/## Open questions\n- [ ] one open one/' plans/PROJ-7.plan.md > plans/p.tmp; mv plans/p.tmp plans/PROJ-7.plan.md; v
assert_eq "$OUT/$CODE" "INVALID/20" "an unanswered question is still the old rule"

t "a stamped plan is read above the progress line only"
repo; plan; "$PS" stamp plans/PROJ-7.plan.md >/dev/null
printf '%s\n' "- T-003 and HD downloads in the log" >> plans/PROJ-7.plan.md; v
assert_contains "$ERR" "$W1" "a mention below the progress line is no citation"; assert_contains "$ERR" "$W2" "nor for the entry"
assert_eq "$OUT/$CODE" "VALID/0" "valid"

t "the hint lines of the template do not count as citations"
repo; CTX="x"; plan
sed 's|^- x$|- Access rules and traps: <the access-rules entries (by heading) and known-trap ids (T-003) that apply, or "none apply">|' plans/PROJ-7.plan.md > plans/p.tmp; mv plans/p.tmp plans/PROJ-7.plan.md; v
assert_contains "$ERR" "$W1" "an unfilled hint names T-003 and is not a citation"
unset CTX

t "output: stderr holds no plan text but the W3 word; ids and headings of the docs only"
repo; TOPICS="badge ZZPLANTEXT1"; GOAL="ZZPLANTEXT2"; CTX="ZZPLANTEXT3"; OQ="ZZPLANTEXT4 access rules missing for ZZPLANTEXT5"; CHG="downloads/permissions.py ZZPLANTEXT6"; plan; v
assert_not_contains "$ERR$OUT" "ZZPLANTEXT" "no plan text"
assert_not_contains "$ERR" "ZZPLANTEXT" "stderr"
unset TOPICS GOAL CTX OQ CHG
repo; printf 'bad\tterm\x01\x02\n\xff\xfe\n' >> plans/PROJ-7/terms.txt; printf '## Hostile \xff\x01 heading\nWho can access: x\n' >> docs/access-rules.md
printf '## T-077 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: \xff\x01 bad bytes\n' >> docs/known-traps.md; plan; v
assert_eq "$(printf '%s' "$ERR" | LC_ALL=C tr -d '\n' | LC_ALL=C tr -d '[:print:]' | wc -c | tr -d ' ')" "0" "hostile docs and terms: stderr is printable"
assert_eq "$OUT/$CODE" "VALID/0" "verdict"

finish
