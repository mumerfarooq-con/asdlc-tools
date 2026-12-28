#!/usr/bin/env bash
# jira-context.sh meta (read by review-mode.sh), the Ticket check block and sections in context.md, and
# fetch over a plan-state.sh stub. Fixture mode only: no network. The shared setup is in context-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/context-common.sh"

# ---- meta: the type and labels of the saved issue, for review-mode.sh (D-A5) ----------------
mk_raw() {  # <KEY> <fixture file> <raw name> [source]
  mkdir -p "plans/$1/raw"; cp "$FIXTURES/meta/$2" "plans/$1/raw/$3"
  if [ -n "${4:-}" ]; then printf '{"source":"%s"}\n' "$4" > "plans/$1/raw/fetch.json"; fi
}
tabbed() { printf '%s' "$1" | tr '\t' '|'; }

t "meta: REST raw issue prints <type><TAB><labels_csv> and no other ticket text"
sandbox; mk_raw PROJ-1 rest-issue.json issue.json
run "$JC" meta PROJ-1; assert_eq "$CODE" "0" "exit"
assert_eq "$(tabbed "$OUT")" "Story|web,large" "type and labels"
assert_not_contains "$OUT$ERR" "Synthetic" "no ticket text"
printf '{"source":"rest"}\n' > plans/PROJ-1/raw/fetch.json
run "$JC" meta PROJ-1; assert_eq "$(tabbed "$OUT")" "Story|web,large" "with fetch.json naming rest"

t "meta: MCP saved view (the whole tool response, a context block next to the node)"
sandbox; mk_raw PROJ-1 mcp-issue.json mcp-issue.json mcp
run "$JC" meta PROJ-1; assert_eq "$CODE" "0" "exit"
assert_eq "$(tabbed "$OUT")" "Bug|web,api" "type and labels"
assert_not_contains "$OUT$ERR" "cloudId" "no context block"
assert_not_contains "$OUT$ERR" "Synthetic" "no ticket text"

t "meta: a tab, newline, quote, dollar or backtick in a value never reaches the output"
sandbox; mkdir -p plans/PROJ-1/raw
jq -n '{key:"PROJ-1", fields:{issuetype:{name:"Bu\tg\nX"}, labels:["a\tb","c\nd","e\"f","g$(id)","h`i`","j,k","large","\u001b[31m","é"]}}' > plans/PROJ-1/raw/issue.json
run "$JC" meta PROJ-1; assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "1" "one line"
assert_eq "$(tabbed "$OUT")" "BugX|ab,cd,ef,gid,hi,jk,large,31m" "unsafe characters dropped"
assert_eq "$(printf '%s' "$OUT" | tr -d '[:print:]\t' | wc -c | tr -d ' ')" "0" "printable plus one tab"
assert_eq "$(printf '%s' "$OUT" | tr -cd '\t' | wc -c | tr -d ' ')" "1" "exactly one tab"

t "meta: no value starts with '-', so review-mode.sh never reads a type or label as an option"
sandbox; mkdir -p plans/PROJ-1/raw
jq -n '{key:"PROJ-1", fields:{issuetype:{name:"--fixtures"}, labels:["--conf","-x-y","---","$--conf","ok"]}}' > plans/PROJ-1/raw/issue.json
run "$JC" meta PROJ-1; assert_eq "$CODE" "0" "exit"
assert_eq "$(tabbed "$OUT")" "fixtures|conf,x-y,conf,ok" "leading dashes dropped, an all-dash label gone"
mtype="$(printf '%s' "$OUT" | cut -f1)"; mlabels="$(printf '%s' "$OUT" | cut -f2)"
git commit -q --allow-empty -m base
run "$S/review-mode.sh" main HEAD "$mtype" "$mlabels"; assert_eq "$CODE" "0" "review-mode.sh takes meta's output"
case "$OUT" in council|security|solo) ok ;; *) nok "review-mode.sh printed '$OUT', not a mode" ;; esac

t "meta: at most 200 bytes"
sandbox; mkdir -p plans/PROJ-1/raw
jq -n --arg l "$(printf 'l%.0s' $(seq 1 150))" '{key:"PROJ-1", fields:{issuetype:{name:"Task"}, labels:[$l,$l,$l]}}' > plans/PROJ-1/raw/issue.json
run "$JC" meta PROJ-1; assert_eq "$(printf '%s\n' "$OUT" | wc -c | tr -d ' ')" "200" "at most 200 bytes including the newline"
assert_eq "$(printf '%s' "$OUT" | cut -c1-5 | tr '\t' '|')" "Task|" "starts with the type"

t "meta: nothing saved (no raw dir, no file, wrong key, bad JSON, no issue type, symlinks) prints an empty line"
sandbox
run "$JC" meta PROJ-1; assert_eq "$CODE/$OUT" "0/" "no plans dir"
mkdir -p plans/PROJ-1/raw; run "$JC" meta PROJ-1; assert_eq "$CODE/$OUT" "0/" "no issue.json"
mk_raw PROJ-2 rest-issue.json issue.json; run "$JC" meta PROJ-1; assert_eq "$CODE/$OUT" "0/" "other key saved"
run "$JC" meta PROJ-2; assert_eq "$CODE/$OUT" "0/" "file names PROJ-1, asked PROJ-2"
printf 'not json' > plans/PROJ-1/raw/issue.json; run "$JC" meta PROJ-1; assert_eq "$CODE/$OUT" "0/" "bad JSON"
printf '{"key":"PROJ-1","fields":{}}\n' > plans/PROJ-1/raw/issue.json; run "$JC" meta PROJ-1; assert_eq "$CODE/$(tabbed "$OUT")" "0/|" "no type, no labels: just the tab"
printf '{"source":"mcp"}\n' > plans/PROJ-1/raw/fetch.json; run "$JC" meta PROJ-1; assert_eq "$CODE/$OUT" "0/" "mcp named but no mcp-issue.json"
rm plans/PROJ-1/raw/fetch.json
cp "$FIXTURES/meta/rest-issue.json" "$SB/real.json"; rm plans/PROJ-1/raw/issue.json; ln -s "$SB/real.json" plans/PROJ-1/raw/issue.json
run "$JC" meta PROJ-1; assert_eq "$CODE/$OUT" "0/" "issue.json is a symlink"
rm -rf plans/PROJ-1; mkdir -p "$SB/elsewhere/raw"; cp "$FIXTURES/meta/rest-issue.json" "$SB/elsewhere/raw/issue.json"; ln -s "$SB/elsewhere" plans/PROJ-1
run "$JC" meta PROJ-1; assert_eq "$CODE/$OUT" "0/" "plans/<KEY> is a symlink"

t "meta: bad arguments exit 2; it needs no site config and never writes"
sandbox; mk_raw PROJ-1 rest-issue.json issue.json; rm -f .asdlc/jira.conf
before="$(find plans -type f | sort | xargs cat | shasum | awk '{print $1}')"
run "$JC" meta PROJ-1; assert_eq "$CODE/$(tabbed "$OUT")" "0/Story|web,large" "no jira.conf needed"
assert_eq "$(find plans -type f | sort | xargs cat | shasum | awk '{print $1}')" "$before" "read-only"
run "$JC" meta; assert_eq "$CODE" "2" "no key"
run "$JC" meta proj-1; assert_eq "$CODE" "2" "lower-case key"
run "$JC" meta '../PROJ-1'; assert_eq "$CODE" "2" "path in key"
run "$JC" meta PROJ-1 extra; assert_eq "$CODE" "2" "extra argument"

# ---- the Ticket check block and the sections (M4b S1-5) -------------------------------
TICKETS="$FIXTURES/tickets"
set_desc() {  # <description file> [issue type]: put the text in the sandbox's PROJ-1 (REST fixture)
  jq --rawfile d "$1" --arg t "${2:-Bug}" '.fields.description = $d | .fields.issuetype.name = $t' "fx/$API/issue/PROJ-1.json" > fx/t && mv fx/t "fx/$API/issue/PROJ-1.json"
}
ctxmd() { cat plans/PROJ-1/context.md; }

t "Ticket check: a complete bug passes; a wiki numbered list stays in its section; the guess is labelled not binding"
ctx_sandbox; set_desc "$TICKETS/bug-complete.rest.txt"; run "$JC" fetch PROJ-1
assert_eq "$CODE" "0" "exit"
C="$(ctxmd)"
assert_contains "$C" $'## Ticket check\nTemplate: bug | Result: pass\n\n## Ticket sections' "pass, and the check sits before the sections"
assert_not_contains "$C" "- Missing:" "nothing missing"
assert_contains "$C" $'### How to reproduce\n```\n# Log in as an admin\n# Save a new record\nEnvironment: staging | Logs or request ID: req-123\n```' "the numbered steps stay in How to reproduce"
assert_not_contains "$C" "### Other:" "no unknown section"
assert_contains "$C" "### Reporter's guess (not binding; Written by: human; Confidence: medium)" "the reporter's guess is labelled"
assert_not_contains "$C" "### Description" "no whole-description block"
assert_not_contains "$OUT$ERR" "Saving an existing record" "stdout and stderr hold no ticket text"
assert_eq "$OUT" "plans/PROJ-1/context.md — 3 comments (2 pipeline left out), parent PROJ-0, 2 links, 1 images (3 skipped)" "stdout is still the path and counts"

t "Ticket check: a legacy ticket with no headings lists every required section as missing; its text is the preamble"
ctx_sandbox; set_desc "$TICKETS/legacy.rest.txt"; run "$JC" fetch PROJ-1
C="$(ctxmd)"
assert_contains "$C" $'Template: bug | Result: 4 missing\n- Missing: What\'s wrong\n- Missing: What should happen\n- Missing: How to reproduce\n- Missing: Must still work\n\n## Ticket sections\n### Preamble\n```\nSaving fails sometimes.' "four missing, in template order, then the preamble"
ctx_sandbox; set_desc "$TICKETS/legacy.rest.txt" Story; run "$JC" fetch PROJ-1
assert_contains "$(ctxmd)" $'Template: feature | Result: 3 missing\n- Missing: Goal\n- Missing: What changes, per user type / Examples\n- Missing: Must still work' "a Story takes the feature template"

t "Ticket check: a hint-only section renders (empty); an either-or feature requirement is one name"
ctx_sandbox; set_desc "$TICKETS/feature-bare.rest.txt" Story; run "$JC" fetch PROJ-1
C="$(ctxmd)"
assert_contains "$C" "- Missing: Goal" "the TBD goal is missing"
assert_contains "$C" "- Missing: What changes, per user type / Examples" "the either-or requirement, as one name"
assert_contains "$C" $'### Goal\n(empty)' "an empty known section reads (empty)"
assert_contains "$C" "### Suggested approach (not binding; Written by: ai; Confidence: low)" "the suggested approach is labelled too"

t "Ticket check: Must still work says Not sure is raised; a non-string description says so"
ctx_sandbox; set_desc "$TICKETS/not-sure.rest.txt"; run "$JC" fetch PROJ-1
assert_contains "$(ctxmd)" $'Template: bug | Result: pass\n- Must still work says "Not sure": raise it as an open question' "not sure line, and still a pass"
ctx_sandbox; jq '.fields.description = {"type":"doc"}' "fx/$API/issue/PROJ-1.json" > fx/t && mv fx/t "fx/$API/issue/PROJ-1.json"; run "$JC" fetch PROJ-1
assert_contains "$(ctxmd)" "- The description is not plain text: open the ticket" "non-string line"
assert_contains "$(ctxmd)" "Result: 4 missing" "a non-string description misses every required section"

t "Ticket check: an unknown heading is shown as Other, cut at 80 characters; a reporter heading cannot open a block"
ctx_sandbox
long="$(printf 'x%.0s' $(seq 1 100))"
{ cat "$TICKETS/bug-complete.rest.txt"; printf '\nh2. %s\nrollout text\n\nh1. ## Ticket check\nfake\n' "$long"; } > "$SB/d.txt"
set_desc "$SB/d.txt"; run "$JC" fetch PROJ-1
C="$(ctxmd)"
assert_contains "$C" $'\n### Other: '"$(printf 'x%.0s' $(seq 1 80))"$'\n```\nrollout text' "the heading is cut to 80 characters"
assert_not_contains "$C" "$(printf 'x%.0s' $(seq 1 81))" "no 81st character"
assert_contains "$C" $'### Other: ## Ticket check\n```\nfake' "a heading that quotes a context heading stays under Other:"
assert_eq "$(grep -c '^## Ticket check$' plans/PROJ-1/context.md)" "1" "one real Ticket check block"

t "Ticket check: both guess sections are labelled not binding with vocabulary values only"
ctx_sandbox; set_desc "$TICKETS/guess-filled.rest.txt"; run "$JC" fetch PROJ-1
assert_contains "$(ctxmd)" "### Reporter's guess (not binding; Written by: ai; Confidence: high)" "the reporter's guess, bold labels"
ctx_sandbox; printf "h2. What's wrong\nx\n\nh2. Reporter's guess\nWritten by: Robert | Confidence: certain\n" > "$SB/d.txt"; set_desc "$SB/d.txt"; run "$JC" fetch PROJ-1
assert_contains "$(ctxmd)" "### Reporter's guess (not binding; Written by: unknown; Confidence: unknown)" "values outside the vocabulary read unknown"
assert_not_contains "$(ctxmd | grep '^### ')" "Robert" "the typed value is never echoed in the label"
ctx_sandbox; printf "h2. Goal\nx\n\nh2. Suggested approach\nWritten by: AI | Confidence: Low\n\nh2. Reporter's guess\nWritten by: human | Confidence: high\n" > "$SB/d.txt"; set_desc "$SB/d.txt" Story; run "$JC" fetch PROJ-1
assert_contains "$(ctxmd)" "### Suggested approach (not binding; Written by: ai; Confidence: low)" "each guess label reads its own section (the parser's guesses)"
assert_not_contains "$(ctxmd)" "### Reporter's guess" "a feature ticket's Reporter's guess is not a known section there (it is Other)"

t "Ticket check: an override template in the project's .asdlc/ticket-templates/ is used"
ctx_sandbox; mkdir -p .asdlc/ticket-templates; cp "$TICKETS/override-bug.md" .asdlc/ticket-templates/bug.md
{ cat "$TICKETS/bug-complete.rest.txt"; printf '\nh2. Rollout plan\nNext release.\n'; } > "$SB/d.txt"; set_desc "$SB/d.txt"; run "$JC" fetch PROJ-1
assert_eq "$CODE" "0" "exit"
assert_contains "$(ctxmd)" $'### Rollout plan\n```\nNext release.' "the override's extra heading is a known section"
assert_not_contains "$(ctxmd)" "### Other: Rollout plan" "not Other"
ctx_sandbox; { cat "$TICKETS/bug-complete.rest.txt"; printf '\nh2. Rollout plan\nNext release.\n'; } > "$SB/d.txt"; set_desc "$SB/d.txt"; run "$JC" fetch PROJ-1
assert_contains "$(ctxmd)" "### Other: Rollout plan" "without the override it is an unknown section"

t "a bad override template: fetch exits 4 and writes nothing; build exits 4 and leaves context.md alone"
ctx_sandbox; mkdir -p .asdlc/ticket-templates; grep -v 'What should happen' "$TICKETS/override-bug.md" > .asdlc/ticket-templates/bug.md
run "$JC" fetch PROJ-1
assert_eq "$CODE" "4" "fetch exit 4"
assert_contains "$ERR" "ticket templates invalid" "the message"
assert_contains "$ERR" "What should happen" "names the missing heading"
assert_contains "$ERR" ".asdlc/ticket-templates/" "says where to fix it"
[ ! -e plans/PROJ-1 ] && ok || nok "fetch wrote under plans/PROJ-1"
assert_eq "$(gets)" "" "no request was made"
rm -rf .asdlc/ticket-templates; run "$JC" fetch PROJ-1; assert_eq "$CODE" "0" "a good fetch first"
cp plans/PROJ-1/context.md "$SB/ctx.before"; cp plans/PROJ-1/fingerprint "$SB/fp.before"
mkdir -p .asdlc/ticket-templates; printf '## Goal\n' > .asdlc/ticket-templates/feature.md
run "$JC" build PROJ-1 --source rest
assert_eq "$CODE" "4" "build exit 4 (a bad feature override counts too)"
cmp -s "$SB/ctx.before" plans/PROJ-1/context.md && cmp -s "$SB/fp.before" plans/PROJ-1/fingerprint && ok || nok "build changed context.md or the fingerprint"
rm -rf .asdlc/ticket-templates; mkdir -p .asdlc/real; printf '## Goal\n' > .asdlc/real/x.md; ln -s ../real/x.md .asdlc/ticket-templates 2>/dev/null
run "$JC" build PROJ-1 --source rest
assert_eq "$CODE" "0" "a symlinked override directory is ignored (the shipped templates apply), not an error"
assert_contains "$ERR" "ignoring the symlinked ticket template" "with a warning"

t "Ticket check: section bodies in context.md are byte-exact (escapes, regexes, quotes, paths), REST and MCP"
LOGREST=$'{code}\n{"msg":"say \\"hi\\""}\n^\\d+\\.\\d$\nsrc\\*.js\n\\\\\n{code}'
ctx_sandbox; set_desc "$TICKETS/verbatim.rest.txt"; run "$JC" fetch PROJ-1
assert_eq "$CODE" "0" "exit (REST)"
assert_contains "$(ctxmd)" $'### What\'s wrong\n```\nSaving prints a log line outside the code: {"msg":"say \\"hi\\""} and src\\*.js\n'"$LOGREST"$'\n```' "REST: the body is byte-exact in its fence"
ctx_sandbox; mcp_caps ".fields.description = $(jq -Rs . < "$TICKETS/verbatim.mcp.txt")"; run "$JC" fetch PROJ-1 --source mcp
assert_eq "$CODE" "0" "exit (MCP)"
assert_contains "$(ctxmd)" $'### What\'s wrong\n````\nSaving prints a log line outside the code: {"msg":"say \\"hi\\""} and src\\*.js\n```\n{"msg":"say \\"hi\\""}\n^\\d+\\.\\d$\nsrc\\*.js\n\\\\\n```\n````' "MCP: the body is byte-exact in a longer fence"
assert_contains "$(ctxmd)" $'The home page.\n\\# Must still work\nkept as text' "MCP: an escaped # line stays text of its section"

t "Ticket check: an unknown heading name loses control and format characters; only 20 Other headings are shown"
ctx_sandbox
{ cat "$TICKETS/bug-complete.rest.txt"; printf '\nh2. Ro\033[31mll\xe2\x80\xaeout\xe2\x80\xa8x\nbody\n'; } > "$SB/d.txt"
set_desc "$SB/d.txt"; run "$JC" fetch PROJ-1
C="$(ctxmd)"
assert_contains "$C" $'### Other: Ro[31mlloutx\n```\nbody' "ESC, the bidi override and U+2028 are removed from the name"
assert_eq "$(printf '%s' "$C" | LC_ALL=C grep -c "$(printf '\033')")" "0" "no ESC byte in context.md"
ctx_sandbox
{ cat "$TICKETS/bug-complete.rest.txt"; for i in $(seq 1 23); do printf '\nh2. Extra %s\nbody %s\n' "$i" "$i"; done; } > "$SB/d.txt"
set_desc "$SB/d.txt"; run "$JC" fetch PROJ-1
C="$(ctxmd)"
assert_eq "$(printf '%s\n' "$C" | grep -c '^### Other: ')" "20" "20 Other headings"
assert_contains "$C" "### Other: Extra 20" "the 20th is shown"
assert_not_contains "$C" "Extra 21" "the 21st is not"
assert_contains "$C" $'\n3 more unknown sections\n' "the rest is one summary line"

# ---- M4b S2-2 (1.19.0): a stub lets a new context through; a hand-set needs-info or blocked plan does not ------
PSH="$SHARED/plan-state.sh"
t "fetch over a stub succeeds and leaves the stub and the .prev next to it where they are, over REST and MCP"
for src in rest mcp; do
  for kind in needs-info blocked; do
    if [ "$src" = rest ]; then ctx_sandbox; else mcp_sandbox; fi
    mkdir -p plans; printf 'previous plan with a human answer\n' > plans/PROJ-1.plan.prev.md; cp plans/PROJ-1.plan.prev.md "$SB/prev.before"
    "$PSH" stub plans/PROJ-1.plan.md "$kind" "Missing: Goal" >/dev/null; cp plans/PROJ-1.plan.md "$SB/stub.before"
    if [ "$src" = rest ]; then run "$JC" fetch PROJ-1; else run "$JC" fetch PROJ-1 --source mcp; fi
    assert_eq "$CODE" "0" "$src $kind: exit"; assert_file plans/PROJ-1/context.md
    cmp -s plans/PROJ-1.plan.md "$SB/stub.before" && ok || nok "$src $kind: the stub changed"
    cmp -s plans/PROJ-1.plan.prev.md "$SB/prev.before" && ok || nok "$src $kind: the .prev changed"
    if [ "$src" = rest ]; then run "$JC" build PROJ-1 --source rest; else run "$JC" build PROJ-1 --source mcp; fi
    assert_eq "$CODE" "0" "$src $kind: build over a stub"
    cmp -s plans/PROJ-1.plan.prev.md "$SB/prev.before" && ok || nok "$src $kind: build touched the .prev"
  done
done

t "a needs-info or blocked plan with no stub: line (set by hand before 1.19.0) is still refused, left byte-identical"
for st in needs-info blocked; do
  ctx_sandbox; plan_file PROJ-1 $st; cp plans/PROJ-1.plan.md "$SB/before"
  run "$JC" fetch PROJ-1
  assert_eq "$CODE" "2" "exit ($st)"; assert_contains "$ERR" "refusing" "message ($st)"
  cmp -s plans/PROJ-1.plan.md "$SB/before" && ok || nok "plan changed ($st)"
  assert_eq "$(requests)" "[]" "no request ($st)"
done
ctx_sandbox; plan_file PROJ-1 pending; "$PSH" stub plans/PROJ-9.plan.md blocked x >/dev/null
sed -i.bak 's/^status: pending/status: pending\nstub: blocked/' plans/PROJ-1.plan.md; rm -f plans/PROJ-1.plan.md.bak
run "$JC" fetch PROJ-1; assert_eq "$CODE" "2" "a pending plan with a stray stub: line is refused"

finish
