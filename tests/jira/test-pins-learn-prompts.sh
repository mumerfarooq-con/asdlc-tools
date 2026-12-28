#!/usr/bin/env bash
# Pins for the planner's rules 16-17 (and rule 5), the critic's checks 6 and 15, and the plan template's hint.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
PL="$P/agents/prd-planner.md"
CR="$P/agents/plan-critic.md"
TP="$P/templates/plan.md"
. "$P/scripts/learn-lib.sh"
pl="$(cat "$PL")"; cr="$(cat "$CR")"; tp="$(cat "$TP")"

t "planner rules 16 and 17 and rule 5 carry the known-trap and access-rules duties"
assert_contains "$pl" "16. For every known trap whose How to spot it matches this ticket or its impact (impact.md's \`Known traps matched:\` line lists those that share a term or a sensitive topic; check the rest yourself), cite its id under Context used and follow its Rule; say in the plan where you applied it." "rule 16"
assert_contains "$pl" "17. If the change touches who can access something (rule 8), cite the access-rules entry for each protected thing by its heading; if there is none, add \`- [ ] $LEARN_ASK_MISSING <thing>\`" "rule 17 asks the open question"
assert_contains "$pl" "If the plan changes an access rule (who can access, what grants it, or where the check lives), one task updates that entry in the access-rules file and sets Last checked." "rule 17 updates the entry"
assert_contains "$pl" "If this ticket is a bug caused by a linked ticket's work, say under Context used what that earlier plan missed." "rule 5"

t "critic checks 6 and 15"
assert_contains "$cr" "6. Every known trap that applies is cited, and the plan does what its Rule says." "check 6"
assert_contains "$cr" "15. Access rules: each protected thing whose access the change touches has its entry cited, or the open question \`$LEARN_ASK_MISSING <thing>\`; a plan that changes an access rule has a task updating that entry. A missing one is a should-fix." "check 15"

t "the open-question words are one string in the planner, the critic, the template doc and learn-lib"
for f in "$PL" "$CR" "$P/jira/templates/docs/access-rules.md"; do
  assert_contains "$(cat "$f")" "$LEARN_ASK_MISSING <thing>" "$(basename "$f") says it the same way"
done
assert_eq "$(grep -c "^LEARN_ASK_MISSING='access rules missing for'$" "$P/scripts/learn-lib.sh")" "1" "learn-lib defines it once"

t "the template hint keeps the prefix the hygiene pin checks and names headings and ids"
assert_contains "$tp" '- Access rules and traps: <the access-rules entries (by heading) and known-trap ids (T-001) that apply, or "none apply">' "template hint"

t "rules are numbered 1-17 and checks 1-15 with no gap"
rn="$(sed -n '/^### Planner rules/,/^In this mode/p' "$PL" | grep -oE '^[0-9]+\. ' | tr -d '. ' | tr '\n' ' ')"
assert_eq "$rn" "1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 " "planner rules"
cn="$(sed -n '/^## Check/,/^## Severity/p' "$CR" | grep -oE '^[0-9]+\. ' | tr -d '. ' | tr '\n' ' ')"
assert_eq "$cn" "1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 " "critic checks"

t "no private plan ids in the files this task touched"
assert_eq "$(grep -nE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' "$PL" "$CR" "$TP" "$0" | grep -v 'grep -nE' || true)" "" "none"
finish
