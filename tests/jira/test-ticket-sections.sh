#!/usr/bin/env bash
# M4b S1-4: the generic ticket templates and the section parser (ticket-lib.sh), offline.
# Every ticket fixture exists as Jira wiki markup (what a REST read gives) and as Markdown (what an
# MCP read gives); both must parse the same.
. "$(dirname "$0")/helpers.sh"
. "$S/ticket-lib.sh"

F="$FIXTURES/tickets"
TPL="$ROOT/plugins/asdlc/jira/templates/tickets"
sandbox; TMP="$SB/tmp"; mkdir -p "$TMP"
unset TEMPLATE_BUG_TYPES TICKET_BOLD_HEADINGS

mkissue() {  # <text file> <issue type> <out>
  jq -n --rawfile d "$1" --arg t "$2" '{fields: {issuetype: {name: $t}, description: $d}}' > "$3"
}
# parse <fixture> <rest|mcp> <issue type> -> J (the parsed JSON); uses the shipped template
parse() {
  mkissue "$F/$1.$2.txt" "$3" "$TMP/i.json"
  local src=md; [ "$2" = rest ] && src=wiki
  ticket_parse "$TMP/i.json" "$TPL/$(ticket_template_for "$3").md" "$TMP/o.json" "$src"; PCODE=$?
  J="$(cat "$TMP/o.json")"
}
q() { printf '%s' "$J" | jq -c "$1"; }
COMBO="What changes, per user type / Examples"
ALL4='["What'"'"'s wrong","What should happen","How to reproduce","Must still work"]'

t "templates: generic lines are pinned exactly"
feat="$(cat "$TPL/feature.md")"; bug="$(cat "$TPL/bug.md")"
assert_contains "$feat" 'Screens, apps or clients that use it (e.g. a web page, a mobile app).' "who depends on this"
assert_eq "$(sed -n '/^## What changes, per user type/,/^## Examples/p' "$TPL/feature.md" | grep -vc '^$')" "7" "table section length (heading, header, separator, 3 rows, next heading)"
assert_eq "$(grep -c '^| <user type> | | |$' "$TPL/feature.md")" "3" "three generic user-type rows"
assert_eq "$(sed -n '/^## What changes, per user type/,/^## Examples/p' "$TPL/feature.md" | grep -c '^|')" "5" "the table holds only the header, the separator and the three generic rows"
assert_contains "$feat" '| User type                    | Today | After |' "the header row is kept"
assert_contains "$feat" '- <user type> does <action> -> gets <result>' "examples line"
assert_contains "$feat" '- Include at least one "this should NOT change" example' "examples line 2"
for f in "$feat" "$bug"; do
  assert_contains "$f" '- What to look at: <one line, e.g. "the Save button and the list below it">' "visual reference line"
  assert_contains "$f" '- Label which image is "before" and which is "after"' "label line"
  assert_contains "$f" '- Blur real user data (names, emails, phone numbers)' "blur line"
  assert_contains "$f" 'If the image and the text disagree, the text wins.' "text wins line"
done
assert_contains "$bug" '1. Log in as <type of user>' "bug reproduce step"
assert_contains "$bug" 'Environment: staging / prod | Logs or request ID: <if any>' "bug environment line"
[ "$(grep -n "^## Reporter's guess" "$TPL/bug.md" | cut -d: -f1)" -lt "$(grep -n '^## Visual reference' "$TPL/bug.md" | cut -d: -f1)" ] && ok || nok "bug: Reporter's guess comes before Visual reference"
[ "$(grep -n '^## Suggested approach' "$TPL/feature.md" | cut -d: -f1)" -lt "$(grep -n '^## Visual reference' "$TPL/feature.md" | cut -d: -f1)" ] && ok || nok "feature: Suggested approach comes before Visual reference"
assert_eq "$(grep '^## ' "$TPL/feature.md" | sed -E 's/ +\(.*//; s/ +$//' | tr '\n' ',')" "## Goal,## Who depends on this,## What changes, per user type,## Examples,## Must still work,## Out of scope,## Open questions,## Suggested approach,## Visual reference," "feature headings, in order"
assert_eq "$(grep '^## ' "$TPL/bug.md" | sed -E 's/ +\(.*//; s/ +$//' | tr '\n' ',')" "## What's wrong,## What should happen,## How to reproduce,## Who is affected,## Must still work,## Reporter's guess,## Visual reference," "bug headings, in order"
t "one list of sections: the shipped templates, the required sets and the either-or come from it"
for k in bug feature; do
  spec="$(ticket_spec $k)"
  assert_eq "$(printf '%s' "$spec" | jq -c .canon)" "$(grep '^## ' "$TPL/$k.md" | sed -E 's/^## //; s/ +\(.*//; s/ +$//' | jq -R . | jq -sc .)" "$k: the template's headings equal the list, in order"
  assert_eq "$(printf '%s' "$spec" | jq -r '(.required + .either) - .canon | length')" "0" "$k: required and either-or names are in the list"
done
assert_eq "$(ticket_spec bug | jq -c '[.required, .either]')" '[["What'"'"'s wrong","What should happen","How to reproduce","Must still work"],[]]' "bug: required set, no either-or"
assert_eq "$(ticket_spec feature | jq -c '[.required, .either]')" '[["Goal","Must still work"],["What changes, per user type","Examples"]]' "feature: required set and the either-or pair"
run ticket_spec nope; assert_eq "$CODE" "2" "an unknown kind"
assert_eq "$(grep -c 'What is wrong\|What changes per user type' "$S/ticket-lib.sh")" "0" "ticket-lib.sh spells no section a second time"
rules="$(cat "$TPL/ai-writer-rules.md")"
assert_contains "$rules" 'Use the matching template' "rules: matching template"
assert_contains "$rules" 'Set `Written by: AI`' "rules: written by AI"
assert_contains "$rules" 'Leave "Reporter'"'"'s guess" and "Suggested approach" empty unless you read the code' "rules: guess empty unless the code was read"
assert_contains "$rules" 'Write open questions instead of confident guesses' "rules: open questions"
assert_contains "$rules" 'asdlc itself writes no tickets' "rules: says no agent writes tickets today"

t "the parser makes no network call and reads no config but TEMPLATE_BUG_TYPES"
assert_eq "$(grep -vE '^[[:space:]]*#' "$S/ticket-lib.sh" | grep -cE 'curl|asdlc_http|JIRA_|asdlc_load_conf|jira\.conf|STATUS_|\. .*lib\.sh')" "0" "no network, no config load"
assert_eq "$(grep -ohE '\b[A-Z][A-Z_]{5,}\b' "$S/ticket-lib.sh" | grep -E '^(TEMPLATE_BUG_TYPES|TICKET_BOLD_HEADINGS)$' | sort -u | tr '\n' ' ')" "TEMPLATE_BUG_TYPES TICKET_BOLD_HEADINGS " "the only knobs read"

t "template picked by issue type: TEMPLATE_BUG_TYPES, trimmed, case-insensitive (rule: bug vs feature)"
assert_eq "$(ticket_template_for Bug)" "bug" "Bug"
assert_eq "$(ticket_template_for bug)" "bug" "lower case"
assert_eq "$(ticket_template_for ' BUG ')" "bug" "padded, upper case"
assert_eq "$(ticket_template_for Story)" "feature" "Story"
assert_eq "$(ticket_template_for Task)" "feature" "Task"
assert_eq "$(ticket_template_for '')" "feature" "no type"
assert_eq "$(ticket_template_for Bugfix)" "feature" "a prefix is not a match"
assert_eq "$(TEMPLATE_BUG_TYPES='Bug, Defect ,Issue' ticket_template_for defect)" "bug" "a listed second type, any case"
assert_eq "$(TEMPLATE_BUG_TYPES='Bug, Defect ,Issue' ticket_template_for issue)" "bug" "a listed third type"
assert_eq "$(TEMPLATE_BUG_TYPES='Defect' ticket_template_for Bug)" "feature" "Bug is not special once the list is set"
assert_eq "$(TEMPLATE_BUG_TYPES='' ticket_template_for Bug)" "feature" "an empty list has no bug type"

t "helpers: issue type -> template kind, template validation with a one-line reason"
printf '{"fields":{"issuetype":{"name":"Bug"}}}' > "$TMP/k1.json"; printf '{"fields":{"issuetype":{"name":"Story"}}}' > "$TMP/k2.json"
printf '{"fields":{"issuetype":{"name":7}}}' > "$TMP/k3.json"; printf '{"fields":{}}' > "$TMP/k4.json"; printf 'not json' > "$TMP/k5.json"
assert_eq "$(ticket_kind_of "$TMP/k1.json")" "bug" "ticket_kind_of: Bug"
assert_eq "$(ticket_kind_of "$TMP/k2.json")" "feature" "ticket_kind_of: Story"
assert_eq "$(ticket_kind_of "$TMP/k3.json")" "feature" "ticket_kind_of: a type that is not a string"
assert_eq "$(ticket_kind_of "$TMP/k4.json")" "feature" "ticket_kind_of: no type"
assert_eq "$(TEMPLATE_BUG_TYPES='Defect' ticket_kind_of "$TMP/k1.json")" "feature" "ticket_kind_of reads TEMPLATE_BUG_TYPES"
run ticket_kind_of "$TMP/k5.json"; assert_eq "$CODE" "2" "ticket_kind_of: not JSON"
run ticket_template_validate "$TPL/bug.md" bug; assert_eq "$CODE:$OUT:$ERR" "0::" "validate: a good template prints nothing"
printf '## Goal\nx\n' > "$TMP/v.md"; run ticket_template_validate "$TMP/v.md" feature
assert_eq "$CODE:$ERR" "2:" "validate: a bad template returns 2 and prints nothing on stderr"
assert_eq "$OUT" "ticket template: $TMP/v.md has no \"Who depends on this\" heading" "validate: the reason is on stdout"
printf '## Goal\n## Must still work\n' > "$TMP/v2.md"; mv "$TMP/v2.md" "$TMP/v	ab.md"; run ticket_template_validate "$TMP/v	ab.md" feature
assert_not_contains "$OUT" "$(printf '\t')" "validate: control characters are removed"

t "the parser's named jq defs work on their own (jq -n)"
D="$TICKET_JQ_DEFS"
assert_eq "$(jq -nc "$D"'"What'"'"'s wrong (required)" | hn')" '"what is wrong"' "hn"
assert_eq "$(jq -nc --argjson spec "$(ticket_spec feature)" "$D"'
  tmpl_model("## Goal\n## Examples (x)\n## Must still work\n"; $spec) as $m
  | parse_sections("## Goal\nwhy\n## Must still work\nn/a\n"; $m; true; "md") as $s
  | [($s | map(select(.empty | not) | .n)), compute_missing($s; $m; $spec), not_sure($s)]')" '[["goal"],["What changes, per user type / Examples","Must still work"],false]' "tmpl_model, parse_sections, compute_missing, not_sure"
assert_eq "$(jq -nc --argjson spec "$(ticket_spec feature)" "$D"'
  tmpl_model("## Suggested approach\n"; $spec) as $m
  | parse_sections("## Suggested approach\nWritten by: AI\nConfidence: high\n"; $m; true; "md") as $s
  | parse_guess($s; "suggested approach")')" '{"written_by":"ai","confidence":"high"}' "parse_guess"

t "rule 1: headings match ignoring case, punctuation, levels and the (required) suffix; What's = What is"
for v in rest mcp; do
  parse heading-variants $v Bug; assert_eq "$(q .missing)" "[]" "heading-variants $v: nothing missing"
  assert_eq "$(q '[.sections[].canonical]')" "[\"What's wrong\",\"What should happen\",\"How to reproduce\",\"Must still work\"]" "heading-variants $v: canonical names"
  parse smart-apostrophe $v Bug; assert_eq "$(q .missing)" "[]" "smart-apostrophe $v: nothing missing"
done
parse bug-complete mcp Bug
assert_eq "$(q '[.sections[]|select(.known)|.name]')" "[\"What's wrong\",\"What should happen\",\"How to reproduce\",\"Who is affected\",\"Must still work\",\"Reporter's guess\"]" "bug-complete: names are the template's (suffix gone)"
printf '## what is wrong\nx\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c '.sections[0].canonical' "$TMP/o.json")" "\"What's wrong\"" "What is wrong matches What's wrong"

t "heading syntax depends on the markup: wiki only h1.-h6.; Markdown # to ######"
printf '####### What'"'"'s wrong\nx\n\n#What should happen\ny\n\n## How to reproduce\n1. Log in as an admin\n2. Open the page\n' > "$TMP/h.txt"
mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json" md
assert_eq "$(jq -c '[.sections[]|.name]' "$TMP/o.json")" '["Preamble","How to reproduce"]' "md: only the real heading starts a section"
assert_contains "$(jq -r '.sections[0].body' "$TMP/o.json")" "####### What's wrong" "md: the seven-hash line stays text"
assert_eq "$(jq -c '.sections[1].empty' "$TMP/o.json")" "false" "md: a numbered list is content"
printf 'h2. How to reproduce\n# Log in as an admin\n# Open the page\n## nested\n* a bullet\n- a dash\n' > "$TMP/h.txt"
mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json" wiki
assert_eq "$(jq -c '[.sections[]|.name]' "$TMP/o.json")" '["How to reproduce"]' "wiki: #, ##, * and - are list items, not headings"
assert_eq "$(jq -c '.sections[0].empty' "$TMP/o.json")" "false" "wiki: the steps are content"
printf '# Goal\nx\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Story "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json" md;   assert_eq "$(jq -c '.sections[0].canonical' "$TMP/o.json")" '"Goal"' "md: a single # is a heading"
ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json" wiki; assert_eq "$(jq -c '.sections[0].name' "$TMP/o.json")" '"Preamble"' "wiki: a single # is not"
ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json";      assert_eq "$(jq -c '.sections[0].canonical' "$TMP/o.json")" '"Goal"' "no markup given, no h2. line: detected as md"
printf 'h2. Goal\n# x\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Story "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json";      assert_eq "$(jq -c '[.sections[]|.name]' "$TMP/o.json")" '["Goal"]' "no markup given, an h2. line: detected as wiki"
run ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json" html; assert_eq "$CODE" "2" "an unknown markup is refused"
parse bug-steps rest Bug
assert_eq "$(q '[.missing, ([.sections[]|select(.known|not)]|length)]')" "[[],0]" "wiki bug with # steps: nothing missing, no unknown section"
assert_eq "$(q '[.sections[]|select(.canonical=="How to reproduce")|.empty]')" "[false]" "wiki bug with # steps: How to reproduce is filled"
parse bug-steps mcp Bug
assert_eq "$(q '[.missing, ([.sections[]|select(.known|not)]|length)]')" "[[],0]" "md bug with a numbered list: nothing missing, no unknown section"
assert_eq "$(q '[.sections[]|select(.canonical=="How to reproduce")|.empty]')" "[false]" "md bug with a numbered list: filled"

t "rule 2: text before the first heading is Preamble; an unknown heading is kept under its own name"
for v in rest mcp; do
  parse unknown-heading $v Bug
  assert_eq "$(q '[.sections[]|[.name,.known]]')" '[["Preamble",true],["What'"'"'s wrong",true],["What should happen",true],["Rollout notes",false],["How to reproduce",true],["Must still work",true]]' "unknown-heading $v: sections in order"
  assert_eq "$(q '.sections[3]|[.canonical,.body]')" '[null,"Ship on Friday."]' "unknown-heading $v: kept with its body"
  assert_eq "$(q '.sections[0].body')" '"Context for the reader."' "unknown-heading $v: the preamble"
  assert_eq "$(q .missing)" "[]" "unknown-heading $v: nothing missing"
done
parse legacy mcp Bug
assert_eq "$(q '[.sections[]|[.name,.empty]]')" '[["Preamble",false]]' "legacy: one preamble"
assert_eq "$(q .missing)" "$ALL4" "legacy bug: all four required are missing"
parse legacy rest Story
assert_eq "$(q .missing)" "[\"Goal\",\"$COMBO\",\"Must still work\"]" "legacy feature: Goal, the either-or, Must still work, in template order"

t "rule 3: a section is empty when blank, hint-only, placeholder-only, or N/A, TBD, -, none"
for v in rest mcp; do
  parse hints-only $v Bug
  assert_eq "$(q .missing)" "$ALL4" "hints-only $v: every required section is missing"
  assert_eq "$(q '[.sections[]|.empty]|all')" "true" "hints-only $v: every section is empty (hint lines of the same section)"
  parse na-tbd $v Bug
  assert_eq "$(q .missing)" "$ALL4" "na-tbd $v: N/A, TBD, -, none all count as empty"
  assert_eq "$(q '[.sections[]|.empty]|all')" "true" "na-tbd $v: empty"
done
printf '## What'"'"'s wrong\nIt breaks.\n\n## What should happen\n\n\n## How to reproduce\n<type of user>\n2. ...\n| a | |\n\n## Must still work\nThe home page.\n' > "$TMP/h.txt"
mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c '.missing' "$TMP/o.json")" '["What should happen","How to reproduce"]' "blank, and placeholder-only plus a stray table row"
printf '## What'"'"'s wrong\nIt breaks.\n\n## What should happen\nIt works.\n\n## How to reproduce\n<type of user>\n2. ...\n\n## Must still work\nThe home page.\n' > "$TMP/h.txt"
mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c '.missing' "$TMP/o.json")" '["How to reproduce"]' "a placeholder-only line is not content"
printf '## What'"'"'s wrong\nIt breaks.\n\n## What should happen\nIt works.\n\n## How to reproduce\n1. Log in as an admin\n\n## Must still work\nThe home page.\n' > "$TMP/h.txt"
mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c '.missing' "$TMP/o.json")" '[]' "a template line with one real word changed is content"
printf '## Goal\nWe need it.\n\n## What changes, per user type\n| User type | Today | After |\n|---|---|---|\n| <user type> | | |\n| Admin | | |\n\n## Must still work\nThe list.\n' > "$TMP/h.txt"
mkissue "$TMP/h.txt" Story "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json"
assert_eq "$(jq -c '.missing' "$TMP/o.json")" "[\"$COMBO\"]" "a table row with empty cells after the first is a hint"
assert_eq "$(jq -c '[.sections[]|select(.canonical=="What changes, per user type")|.empty]' "$TMP/o.json")" '[true]' "and the table section is empty"
for v in rest mcp; do
  parse feature-table $v Story; assert_eq "$(q .missing)" "[]" "feature-table $v: a filled table satisfies the either-or"
  assert_eq "$(q '[.sections[]|select(.canonical=="Examples")]|length')" "0" "feature-table $v: no Examples section needed"
  parse feature-examples $v Story; assert_eq "$(q .missing)" "[]" "feature-examples $v: Examples alone satisfies the either-or"
  parse feature-bare $v Story
  assert_eq "$(q .missing)" "[\"Goal\",\"$COMBO\",\"Must still work\"]" "feature-bare $v: TBD goal, nothing else"
done

t "rule 4: Not sure under Must still work is an answer (filled, not_sure) and only then"
for v in rest mcp; do
  parse not-sure $v Bug
  assert_eq "$(q .missing)" "[]" "not-sure $v: filled"
  assert_eq "$(q .not_sure)" "true" "not-sure $v: flagged"
  parse bug-complete $v Bug; assert_eq "$(q .not_sure)" "false" "bug-complete $v: not flagged"
  parse na-tbd $v Bug; assert_eq "$(q .not_sure)" "false" "na-tbd $v: not flagged"
done
printf '## Must still work\nnot sure!\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c '.not_sure' "$TMP/o.json")" "true" "any case or punctuation"
printf '## Must still work\nNot sure about the export.\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c '[.not_sure,(.missing|index("Must still work"))]' "$TMP/o.json")" '[false,null]' "more than Not sure is plain content"

t "rules 5 and 6: required sections per template, listed in template order"
parse hints-only mcp Bug; assert_eq "$(q .template)" '"bug"' "template name"
parse legacy mcp Story; assert_eq "$(q .template)" '"feature"' "template name (feature)"
printf '## Goal\nA goal.\n\n## Must still work\nThe list.\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Story "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json"
assert_eq "$(jq -c .missing "$TMP/o.json")" "[\"$COMBO\"]" "Goal and Must still work alone: only the either-or is missing"
printf '## Goal\nA goal.\n\n## Examples\n- An admin saves -> gets a message\n\n## What changes, per user type\n| User type | Today | After |\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Story "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json"
assert_eq "$(jq -c .missing "$TMP/o.json")" '["Must still work"]' "an empty table plus filled Examples satisfies the either-or"
printf '## What should happen\nx\n## Must still work\ny\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c .missing "$TMP/o.json")" '["What'"'"'s wrong","How to reproduce"]' "bug: missing names come in template order"

t "rule 7: Reporter's guess and Suggested approach carry Written by and Confidence in a fixed vocabulary"
for v in rest mcp; do
  parse bug-complete $v Bug; assert_eq "$(q .guesses)" '{"reporters_guess":{"written_by":"human","confidence":"medium"},"suggested_approach":null}' "bug-complete $v"
  parse guess-filled $v Bug; assert_eq "$(q .guesses.reporters_guess)" '{"written_by":"ai","confidence":"high"}' "guess-filled $v (bold labels, any case)"
  assert_eq "$(q '[.sections[]|select(.canonical=="Reporter'"'"'s guess")|.empty]')" "[false]" "guess-filled $v: filled"
  parse guess-unfilled $v Bug; assert_eq "$(q .guesses.reporters_guess)" '{"written_by":"unknown","confidence":"unknown"}' "guess-unfilled $v: the unfilled line is unknown"
  assert_eq "$(q '[.sections[]|select(.canonical=="Reporter'"'"'s guess")|.empty]')" "[true]" "guess-unfilled $v: a section holding only that line is empty"
  parse feature-bare $v Story; assert_eq "$(q .guesses)" '{"reporters_guess":null,"suggested_approach":{"written_by":"ai","confidence":"low"}}' "feature-bare $v: Suggested approach only"
  parse not-sure $v Bug; assert_eq "$(q .guesses)" '{"reporters_guess":null,"suggested_approach":null}' "not-sure $v: no guess section, no guess"
done
printf '## Reporter'"'"'s guess\nWritten by: robot | Confidence: certain\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Bug "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"
assert_eq "$(jq -c .guesses.reporters_guess "$TMP/o.json")" '{"written_by":"unknown","confidence":"unknown"}' "values outside the vocabulary are unknown"
assert_eq "$(jq -c '.guesses|tostring|test("robot")' "$TMP/o.json")" "false" "guesses never hold the typed value"
printf '## Goal\nx\n## Suggested approach\nWritten by: AI | Confidence: Low\n## Reporter'"'"'s guess\nWritten by: human\n' > "$TMP/h.txt"; mkissue "$TMP/h.txt" Story "$TMP/i.json"; ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json"
assert_eq "$(jq -c .guesses "$TMP/o.json")" '{"reporters_guess":{"written_by":"human","confidence":"unknown"},"suggested_approach":{"written_by":"ai","confidence":"low"}}' "both guess sections are read separately, whatever their order"

t "bold-only lines are headings only when they name a known section, behind one flag"
for v in rest mcp; do
  parse bold-headings $v Bug
  assert_eq "$(q .missing)" "[]" "bold-headings $v: bold section names are headings"
  assert_contains "$(q '[.sections[]|select(.canonical=="Must still work")|.body]')" "Please note" "bold-headings $v: an unknown bold line stays body text"
  assert_eq "$(q '[.sections[]|select(.known==false)]|length')" "0" "bold-headings $v: it starts no section"
  TICKET_BOLD_HEADINGS=0 parse bold-headings $v Bug
  assert_eq "$(q .missing)" "$ALL4" "bold-headings $v: the flag off turns the rule off"
  assert_eq "$(q '[.sections[]|.name]')" '["Preamble"]' "bold-headings $v: all text is preamble with the flag off"
done

t "descriptions that are not text"
printf '{"fields":{"issuetype":{"name":"Bug"},"description":{"type":"doc","content":[]}}}' > "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"; J="$(cat "$TMP/o.json")"
assert_eq "$(q '[.nonstring,.sections,.missing]')" "[true,[],$ALL4]" "an ADF object: nonstring, empty, everything missing"
printf '{"fields":{"issuetype":{"name":"Bug"},"description":null}}' > "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"; J="$(cat "$TMP/o.json")"
assert_eq "$(q '[.nonstring,.sections]')" "[false,[]]" "null: empty but plain"
printf '{"fields":{"issuetype":{"name":"Bug"}}}' > "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"; assert_eq "$?" "0" "no description field at all"
printf '{"fields":{"description":"## Goal\\nx"}}' > "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TPL/feature.md" "$TMP/o.json"; J="$(cat "$TMP/o.json")"
assert_eq "$(q '.template')" '"feature"' "no issue type: the feature template"

t "REST (wiki) and MCP (Markdown) versions of one ticket give the same parse except body"
for n in bug-steps bug-complete feature-examples feature-table hints-only na-tbd not-sure legacy heading-variants smart-apostrophe bold-headings unknown-heading guess-filled guess-unfilled feature-bare feature-ac feature-ac-bold feature-ac-nogoal feature-ac-both feature-ac-both-rev; do
  ty=Bug; case "$n" in feature-*) ty=Story ;; esac
  parse "$n" rest "$ty"; r="$(q 'del(.sections[].body)')"
  parse "$n" mcp "$ty"; m="$(q 'del(.sections[].body)')"
  assert_eq "$r" "$m" "$n: same JSON without bodies"
done

t "bodies are verbatim: backslashes in code and text survive, for wiki and Markdown"
EXPECT_WRONG=$'Saving prints a log line outside the code: {"msg":"say \\"hi\\""} and src\\*.js\n'
for v in rest mcp; do
  parse verbatim $v Bug
  if [ "$v" = rest ]; then
    LOGBLK=$'{code}\n{"msg":"say \\"hi\\""}\n^\\d+\\.\\d$\nsrc\\*.js\n\\\\\n{code}'
  else
    LOGBLK=$'```\n{"msg":"say \\"hi\\""}\n^\\d+\\.\\d$\nsrc\\*.js\n\\\\\n```'
  fi
  want="$(jq -n --arg b "$EXPECT_WRONG$LOGBLK" '$b')"
  assert_eq "$(q '.sections[0].body')" "$want" "verbatim $v: What's wrong body is byte-exact"
  assert_eq "$(q '.sections[0].body | contains("say \\\"hi\\\"")')" "true" "verbatim $v: the escaped quotes stay"
  assert_eq "$(q '.sections[0].body | contains("^\\d+\\.\\d$")')" "true" "verbatim $v: the regex stays"
  assert_eq "$(q '.missing')" "[]" "verbatim $v: nothing missing"
  assert_eq "$(q '.guesses.reporters_guess')" "null" "verbatim $v: no guess section"
done
parse verbatim mcp Bug
assert_eq "$(q '.sections[3].body')" '"The home page.\n\\# Must still work\nkept as text"' "md: an escaped \\# line is text of the section, not a heading"
assert_eq "$(q '[.sections[]|.name]')" '["What'"'"'s wrong","What should happen","How to reproduce","Must still work"]' "md: no extra section from \\#"
mkissue /dev/stdin Bug "$TMP/i.json" <<<'## What is wrong
\# not a heading'
ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json" md; J="$(cat "$TMP/o.json")"
assert_eq "$(q '.sections[0] | [.name, .empty]')" '["What'"'"'s wrong",false]' "md: an escaped heading line alone is content (filled)"
mkissue /dev/stdin Bug "$TMP/i.json" <<<'h2. What\-s wrong
text \[x\] and \- here'
ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json" wiki; J="$(cat "$TMP/o.json")"
assert_eq "$(q '.sections[0].body')" '"text \\[x\\] and \\- here"' "wiki: \\[ \\] and \\- stay in the body as written"

t "output file: atomic, no temp files left, refuses a symlink, bad input exits 2"
ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/out.json"; assert_eq "$(ls -A "$TMP" | grep -c 'ticket-parse')" "0" "no temp file left"
jq -e '.v == 1' "$TMP/out.json" >/dev/null && ok || nok "v is 1"
ln -sf "$TMP/elsewhere" "$TMP/link.json"; run ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/link.json"; assert_eq "$CODE" "2" "a symlinked output is refused"
assert_eq "$([ -e "$TMP/elsewhere" ] && echo wrote || echo clean)" "clean" "and not followed"
run ticket_parse "$TMP/nope.json" "$TPL/bug.md" "$TMP/o2.json"; assert_eq "$CODE" "2" "a missing issue file"
printf 'not json' > "$TMP/bad.json"; run ticket_parse "$TMP/bad.json" "$TPL/bug.md" "$TMP/o2.json"; assert_eq "$CODE" "2" "malformed issue JSON"

t "override templates: the project's file replaces the shipped one whole; only hints and extra headings change"
mkdir -p "$SB/.asdlc/ticket-templates"
assert_eq "$(ticket_template_file bug)" "$TPL/bug.md" "no override: the shipped file"
cp "$F/override-bug.md" "$SB/.asdlc/ticket-templates/bug.md"
assert_eq "$(ticket_template_file bug)" "$SB/.asdlc/ticket-templates/bug.md" "an override is used"
assert_eq "$(ticket_template_file feature)" "$TPL/feature.md" "per template"
mkissue "$F/override-ticket.mcp.txt" Bug "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TPL/bug.md" "$TMP/o.json"; J="$(cat "$TMP/o.json")"
assert_eq "$(q .missing)" "[]" "shipped template: the changed hint reads as content"
assert_eq "$(q '.sections[]|select(.name=="Rollout plan")|[.known,.canonical]')" '[false,null]' "shipped template: Rollout plan is unknown"
ticket_parse "$TMP/i.json" "$(ticket_template_file bug)" "$TMP/o.json"; J="$(cat "$TMP/o.json")"
assert_eq "$(q .missing)" '["What should happen"]' "override: the changed hint line is now a hint"
assert_eq "$(q '.sections[]|select(.name=="Rollout plan")|[.known,.canonical,.empty]')" '[true,"Rollout plan",false]' "override: the extra heading is known"
ticket_template_ok "$F/override-bug.md" bug; assert_eq "$?" "0" "an override with an extra heading is accepted"
ticket_template_ok "$TPL/bug.md" bug; assert_eq "$?" "0" "shipped bug template is accepted"
ticket_template_ok "$TPL/feature.md" feature; assert_eq "$?" "0" "shipped feature template is accepted"

t "an override missing a canonical heading is refused"
sed '/^## Goal/,/^$/d' "$TPL/feature.md" > "$TMP/nogoal.md"
run ticket_template_ok "$TMP/nogoal.md" feature; assert_eq "$CODE" "2" "missing Goal: exit 2"
assert_contains "$ERR" '"Goal"' "the missing name is reported"
sed 's/^## Must still work.*/## Keep working/' "$TPL/bug.md" > "$TMP/nomsw.md"
run ticket_template_ok "$TMP/nomsw.md" bug; assert_eq "$CODE" "2" "missing Must still work: exit 2"
assert_contains "$ERR" '"Must still work"' "named"
sed 's/^## What changes.*/## Changes/; s/^## Examples.*/## Samples/' "$TPL/feature.md" > "$TMP/noeither.md"
run ticket_template_ok "$TMP/noeither.md" feature; assert_eq "$CODE" "2" "a feature template without the either-or headings"
sed "s/^## What's wrong.*/## What is wrong?/" "$TPL/bug.md" > "$TMP/variant.md"
run ticket_template_ok "$TMP/variant.md" bug; assert_eq "$CODE" "0" "a heading spelled the way the parser reads it is fine"
run ticket_template_ok "$TMP/none.md" bug; assert_eq "$CODE" "2" "a missing file"
run ticket_template_ok "$TPL/bug.md" nope; assert_eq "$CODE" "2" "an unknown template name"
ln -sf "$TPL/bug.md" "$TMP/linked.md"; run ticket_template_ok "$TMP/linked.md" bug; assert_eq "$CODE" "2" "a symlinked file"

t "a symlinked override is ignored with a warning (shipped file used)"
rm -f "$SB/.asdlc/ticket-templates/bug.md"; ln -s "$F/override-bug.md" "$SB/.asdlc/ticket-templates/bug.md"
run ticket_template_file bug
assert_eq "$OUT" "$TPL/bug.md" "the shipped file is used"
assert_contains "$ERR" "warn: ignoring the symlinked ticket template" "with a warning"
rm -f "$SB/.asdlc/ticket-templates/bug.md"
mv "$SB/.asdlc/ticket-templates" "$SB/.asdlc/real-templates"; ln -s "$SB/.asdlc/real-templates" "$SB/.asdlc/ticket-templates"
cp "$F/override-bug.md" "$SB/.asdlc/real-templates/bug.md"
run ticket_template_file bug
assert_eq "$OUT" "$TPL/bug.md" "a symlinked override directory is ignored too"
run ticket_template_file other; assert_eq "$CODE" "2" "an unknown template name"

t "the parse of the shipped templates themselves: hints only, so nothing is filled"
for n in bug feature; do
  jq -n --rawfile d "$TPL/$n.md" '{fields:{issuetype:{name:"Bug"},description:$d}}' > "$TMP/i.json"
  ticket_parse "$TMP/i.json" "$TPL/$n.md" "$TMP/o.json"; J="$(cat "$TMP/o.json")"
  assert_eq "$(q '[.sections[]|.empty]|all')" "true" "$n template as a ticket: every section is empty"
done

# parse_text <text> <rest|mcp> <issue type>: like parse, for text written in the test
parse_text() {
  printf '%s\n' "$1" > "$TMP/pt.txt"
  mkissue "$TMP/pt.txt" "$3" "$TMP/i.json"
  local src=md; [ "$2" = rest ] && src=wiki
  ticket_parse "$TMP/i.json" "$TPL/$(ticket_template_for "$3").md" "$TMP/o.json" "$src"; PCODE=$?
  J="$(cat "$TMP/o.json")"
}
body_of() { printf '%s' "$J" | jq -r "[.sections[] | select(.name == \"$1\") | .body][0]"; }  # one section's body
FOUR='["What'"'"'s wrong","What should happen","How to reproduce","Must still work"]'

t "gap: a bold heading with the colon outside the bold counts as a heading (known names only)"
for v in rest mcp; do
  parse bold-colon $v Bug
  assert_eq "$(q .missing)" "[]" "bold-colon $v: nothing missing"
  assert_eq "$(q '[.sections[].name]')" "$FOUR" "bold-colon $v: four sections, the unknown bold line is text"
  assert_contains "$(body_of 'Must still work')" "Please note" "bold-colon $v: an unknown bold line stays in the body"
  TICKET_BOLD_HEADINGS=0 parse bold-colon $v Bug
  assert_eq "$(q '.missing | length')" "4" "bold-colon $v: with TICKET_BOLD_HEADINGS=0 none counts"
done
parse_text '**Goal**:
Fewer clicks.
**Must still work** :
Saving.' mcp Story; assert_eq "$(q '[.sections[].canonical]')" '["Goal","Must still work"]' "md: Goal and Must still work with the colon outside, spaces before it"
parse_text '*Goal*:
Fewer clicks.' rest Story; assert_eq "$(q '[.sections[].canonical]')" '["Goal"]' "wiki: *Goal*: is a heading"
parse_text '**Goal**: fewer clicks' mcp Story; assert_eq "$(q '[.sections[].known]')" '[true]' "text after the colon makes it a sentence, not a heading (Preamble only)"
assert_eq "$(q '[.sections[].name]')" '["Preamble"]' "  and no section starts"

t "gap: numbered headings match (## 1. Goal, h2. 1. Goal, 2) Name)"
for v in rest mcp; do
  parse numbered $v Bug
  assert_eq "$(q .missing)" "[]" "numbered $v: nothing missing"
  assert_eq "$(q '[.sections[] | select(.known) | .name]')" "$FOUR" "numbered $v: the template's names"
  assert_eq "$(q '[.sections[] | select(.known | not) | .name]')" '["5. Notes"]' "numbered $v: an unknown numbered heading keeps its text"
done
parse_text '## 1. Goal
x
## 2) Must still work
y' mcp Story; assert_eq "$(q '[.sections[].canonical]')" '["Goal","Must still work"]' "md: 1. and 2) prefixes"
parse_text '## 10.Goal
x' mcp Story; assert_eq "$(q '[.sections[].canonical]')" '[null]' "a number with no space after the dot is not stripped"

t "gap: a # line inside a code block is content, never a heading"
for v in rest mcp; do
  parse fenced $v Bug
  assert_eq "$(q .missing)" "[]" "fenced $v: nothing missing"
  assert_eq "$(q '[.sections[].name]')" "$FOUR" "fenced $v: the code block's lines start no section"
  parse fenced-hidden $v Bug
  assert_eq "$(q .missing)" '["Must still work"]' "fenced-hidden $v: a heading inside a code block is not the section"
done
parse fenced mcp Bug
assert_contains "$(body_of 'How to reproduce')" '# run it' "fenced mcp: the code line is in the body"
assert_contains "$(body_of 'How to reproduce')" '# also text' "fenced mcp: a tilde fence too"
assert_contains "$(body_of 'How to reproduce')" '# inside a longer fence' "fenced mcp: a four-backtick fence holding three backticks"
parse fenced rest Bug
assert_contains "$(body_of 'How to reproduce')" 'h1. run it' "fenced rest: the {code} line is in the body"
assert_contains "$(body_of 'How to reproduce')" 'h1. also text' "fenced rest: {noformat} too"
assert_contains "$(body_of 'How to reproduce')" 'h2. one line{code}' "fenced rest: a one-line {code}..{code} opens nothing"
parse_text '## What'"'"'s wrong
a
```
## What should happen
never closed' mcp Bug; assert_eq "$(q '[.sections[].name]')" '["What'"'"'s wrong"]' "an unclosed fence runs to the end of the text"
parse_text '## What'"'"'s wrong
a
```js
x
```
## What should happen
b' mcp Bug; assert_eq "$(q '[.sections[].name]')" '["What'"'"'s wrong","What should happen"]' "a fence with an info string closes on a bare fence; the next heading counts"
parse_text '## What'"'"'s wrong
a
```
x
~~~
## What should happen
```
## How to reproduce
b' mcp Bug; assert_eq "$(q '[.sections[].name]')" '["What'"'"'s wrong","How to reproduce"]' "a tilde line does not close a backtick fence"
parse_text '## What'"'"'s wrong
a
````
x
```
## What should happen
````
## How to reproduce
b' mcp Bug; assert_eq "$(q '[.sections[].name]')" '["What'"'"'s wrong","How to reproduce"]' "a shorter fence does not close a longer one"
parse_text 'h2. What'"'"'s wrong
a
{noformat}
{code}
h2. What should happen
{noformat}
h2. How to reproduce
b' rest Bug; assert_eq "$(q '[.sections[].name]')" '["What'"'"'s wrong","How to reproduce"]' "wiki: {code} inside {noformat} does not close it"
parse_text '## What'"'"'s wrong
Run `# not a fence` inline.
## What should happen
b' mcp Bug; assert_eq "$(q '[.sections[].name]')" '["What'"'"'s wrong","What should happen"]' "inline backticks are no fence"

t "gap: an escaped bold line stays text"
for v in rest mcp; do
  parse escaped-bold $v Bug
  assert_eq "$(q '[.sections[].name]')" '["What'"'"'s wrong"]' "escaped-bold $v: no new section"
  assert_eq "$(q '.missing | length')" "3" "escaped-bold $v: the three other sections read missing"
done
parse escaped-bold mcp Bug; assert_contains "$(body_of "What's wrong")" '\*\*What should happen\*\*' "escaped-bold mcp: kept verbatim in the body"
parse escaped-bold rest Bug; assert_contains "$(body_of "What's wrong")" '\*How to reproduce\*:' "escaped-bold rest: kept verbatim (colon form too)"

t "a heading that is a leading part of a canonical name, up to the comma, matches it"
for v in rest mcp; do
  parse leading-part $v Story
  assert_eq "$(q .missing)" "[]" "leading-part $v: What changes satisfies the either-or"
  assert_eq "$(q '[.sections[] | select(.canonical != null) | .name]')" '["Goal","What changes, per user type","Must still work"]' "leading-part $v: the canonical name is reported"
  assert_eq "$(q '[.sections[] | select(.known | not) | .name]')" '["What changes for the app"]' "leading-part $v: a longer heading is not a match"
  assert_eq "$(q '[.sections[] | select(.canonical == "What changes, per user type") | .empty]')" "[false]" "leading-part $v: its table is content"
done
parse_text '## What changes (per user type)
| a | b | c |' mcp Story; assert_eq "$(q '[.sections[].canonical]')" '["What changes, per user type"]' "a (..) group after the leading part is ignored as for any heading"
parse_text '## What changes, per user type
| User type | Today | After |
|---|---|---|' mcp Story; assert_eq "$(q '.missing | length')" "3" "the full name still works, and a hint-only table is empty (Goal, Must still work, either-or missing)"
parse_text '## Goal
x
## Must still work
y
## What' mcp Story; assert_eq "$(q '.missing')" '["What changes, per user type / Examples"]' "a single word is not a leading part"
printf '## Goal\n## Must still work\n## What changes, per user type\n## Examples\n' > "$TMP/ot.md"
printf '## Goal\nx\n## Must still work\ny\n## Examples\n- a\n' > "$TMP/ot.txt"; mkissue "$TMP/ot.txt" Story "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TMP/ot.md" "$TMP/o.json" md; assert_eq "$(jq -c .missing "$TMP/o.json")" "[]" "an Examples heading in a template with both: unchanged"

t "an override template with both \"What changes, per user type\" and \"What changes\" keeps them apart (no alias)"
printf '## Goal\n## What changes, per user type\n## What changes\n' > "$TMP/ct.md"
printf '## Goal\nx\n## What changes\nonly this\n' > "$TMP/ct.txt"; mkissue "$TMP/ct.txt" Story "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TMP/ct.md" "$TMP/o.json" md
assert_eq "$(jq -c '[.sections[] | select(.canonical != null) | .canonical]' "$TMP/o.json")" '["Goal","What changes"]' "the ticket's What changes fills the template's own What changes slot"
assert_eq "$(jq -c .missing "$TMP/o.json")" '["What changes, per user type / Examples"]' "the per-user-type slot is still missing"

t "alias: an \"Acceptance criteria\" heading is the feature template's Examples (REST wiki and MCP Markdown)"
for v in rest mcp; do
  for n in feature-ac feature-ac-bold; do
    parse $n $v Story
    assert_eq "$(q .missing)" "[]" "$n $v: the alias satisfies the either-or"
    assert_eq "$(q '[.sections[] | select(.canonical == "Examples") | .empty]')" "[false]" "$n $v: reported under the canonical name Examples"
    assert_eq "$(q '[.sections[] | select(.known and .canonical == null and .name != "Preamble")] | length')" "0" "$n $v: no unknown section"
  done
  parse feature-ac-nogoal $v Story
  assert_eq "$(q .missing)" '["Goal","Must still work"]' "feature-ac-nogoal $v: Goal stays required (no What changes / Examples gap: the alias satisfies the either-or)"
  assert_eq "$(q '[.sections[] | select(.canonical != null) | .canonical]')" '["Examples"]' "feature-ac-nogoal $v: only Examples is known (Applies to and Design are other sections)"
done
parse feature-ac rest Bug; assert_contains "$(q .missing)" "What's wrong" "a bug template has no such alias: its sections are still missing"
assert_eq "$(q '[.sections[] | select(.name | test("Acceptance"; "i")) | .canonical]')" "[null]" "the bug template reads Acceptance criteria as an unknown section"

t "alias: with both Examples and Acceptance criteria the first stays the section and the second is an unknown section"
for v in rest mcp; do
  parse feature-ac-both $v Story
  assert_eq "$(q '[.sections[] | select(.canonical == "Examples") | .body | gsub("\\n"; " ") | test("clicks Export")]')" "[true]" "both $v: Examples (first) is the section"
  assert_eq "$(q '[.sections[] | select(.canonical == null and .known == false) | .name]')" '["Acceptance criteria"]' "both $v: the later alias heading is an unknown section, named as typed"
  assert_eq "$(q .missing)" "[]" "both $v: still satisfied"
  parse feature-ac-both-rev $v Story
  assert_eq "$(q '[.sections[] | select(.canonical == "Examples") | .body | test("viewer sees")]')" "[true]" "reversed $v: the alias heading came first and is the section"
  assert_eq "$(q '[.sections[] | select(.canonical == null and .known == false) | .name]')" '["Examples"]' "reversed $v: the later Examples heading is the unknown section"
  assert_eq "$(q '[.sections[] | select(.canonical == "Examples")] | length')" "1" "reversed $v: one Examples section"
done
t "alias: an empty Examples heading first and a filled Acceptance criteria after it: the filled one counts"
for v in rest mcp; do
  parse feature-ac-empty-first $v Story
  assert_eq "$(q .missing)" "[]" "empty-first $v: the filled alias satisfies the either-or"
  assert_eq "$(q '[.sections[] | select(.canonical == "Examples") | .body | test("viewer sees")]')" "[true]" "empty-first $v: the filled alias is the Examples section"
  assert_eq "$(q '[.sections[] | select(.canonical == "Examples")] | length')" "1" "empty-first $v: one Examples section"
done
# an override template without an Examples section: the alias has no target and does nothing
printf '## Goal\n## Must still work\n## What changes, per user type\n' > "$TMP/nt.md"
printf '## Goal\nx\n## Must still work\ny\n## Acceptance criteria\n- a\n' > "$TMP/nt.txt"; mkissue "$TMP/nt.txt" Story "$TMP/i.json"
ticket_parse "$TMP/i.json" "$TMP/nt.md" "$TMP/o.json" md
assert_eq "$(jq -c '[.sections[] | select(.canonical != null) | .canonical]' "$TMP/o.json")" '["Goal","Must still work"]' "no Examples in the template: the alias heading stays unknown"
assert_eq "$(ticket_spec feature | jq -c .aliases)" '[{"n":"Examples","alias":"Acceptance criteria"}]' "the alias is one field of the one section list"
assert_eq "$(ticket_spec bug | jq -c .aliases)" "[]" "bug has none"

finish
