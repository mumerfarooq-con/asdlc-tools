#!/usr/bin/env bash
# review-report.sh: the "Human must read" section parsed to JSON, fail-closed cases, the skim
# check against the diff, the docs-only downgrade, and the prompt hygiene for the five review agents.
. "$(dirname "$0")/helpers.sh"
RR="$SHARED/review-report.sh"; FX="$FIXTURES/review-report"; P="$ROOT/plugins/asdlc"

t "high: rows, distinct reasons, no why text"
run "$RR" must-read "$FX/high.md"
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, reasons, skim, warnings}')" \
  '{"tier":"high","reasons":["migration","api-contract"],"skim":null,"warnings":[]}' "summary"
assert_eq "$(printf '%s' "$OUT" | jq -c '.rows[0], .rows[1]')" \
  "$(printf '%s\n%s' '{"n":1,"file":"app/migrations/0002_add_col.py","start":1,"end":30,"reason":"migration"}' \
     '{"n":2,"file":"app/api/views.py","start":40,"end":58,"reason":"api-contract"}')" "rows (backticks read through)"
assert_eq "$(printf '%s' "$OUT" | jq '.rows | length')" "4" "row count"
assert_not_contains "$OUT" "SECRET-WHY" "why text"; assert_not_contains "$ERR" "SECRET-WHY" "why text on stderr"

t "a one-line hunk (path:line) reads as line-line"
sandbox
printf '## Human must read\nRisk tier: high\n| # | Hunk | Reason | Why |\n|---|---|---|---|\n| 1 | `app/settings.py:7` | env-config | x |\n' > "$SB/one-line.md"
run "$RR" must-read "$SB/one-line.md"
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '.rows[0]')" '{"n":1,"file":"app/settings.py","start":7,"end":7,"reason":"env-config"}' "row"

t "normal: only other rows"
run "$RR" must-read "$FX/normal.md"
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, reasons, skim}')" '{"tier":"normal","reasons":[],"skim":null}'
assert_not_contains "$OUT" "SECRET-WHY" "why text"

t "skim: no rows, the claim reported"
run "$RR" must-read "$FX/skim-docs.md"
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, reasons, rows, skim}')" '{"tier":"skim","reasons":[],"rows":[],"skim":"docs-only"}'
run "$RR" must-read "$FX/skim-tests.md"
assert_eq "$(printf '%s' "$OUT" | jq -r '.skim')" "tests-only"

t "fail closed: exit 3, tier high, a warning, no why text"
failcase() {  # <fixture> <warning fragment>
  run "$RR" must-read "$FX/$1.md"
  assert_eq "$CODE" "3" "$1 exit"
  assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "$1 tier"
  assert_contains "$(printf '%s' "$OUT" | jq -r '.warnings[0]')" "$2" "$1 warning"
  assert_eq "$(printf '%s' "$OUT" | jq -c '.rows')" "[]" "$1 rows"
}
failcase bad-no-section          "no '## Human must read' section"
failcase bad-unknown-reason      "unknown reason"
failcase bad-six-rows            "more than 5 rows"
failcase bad-hunk                "malformed hunk"
failcase bad-hunk-range          "malformed hunk range"
failcase bad-hunk-path           "malformed hunk path"
failcase bad-high-only-other     "tier high"
failcase bad-normal-with-reason  "tier normal"
failcase bad-skim-with-rows      "tier skim but the table has rows"
failcase bad-skim-no-line        "Skim OK"
failcase bad-no-tier             "Risk tier"
failcase bad-unknown-tier        "unknown risk tier"
failcase bad-high-no-rows        "tier high"
run "$RR" must-read "$FX/does-not-exist.md"
assert_eq "$CODE" "3" "missing report"; assert_contains "$OUT" "report not found"
run "$RR" must-read "$FX"
assert_eq "$CODE" "3" "a directory is not a report"
assert_not_contains "$(run "$RR" must-read "$FX/bad-unknown-reason.md"; echo "$OUT")" "vibes" "an unknown reason is not echoed"

t "usage errors exit 2"
run "$RR"; assert_eq "$CODE" "2" "no args"
run "$RR" nope x; assert_eq "$CODE" "2" "unknown command"
run "$RR" must-read; assert_eq "$CODE" "2" "no report"
run "$RR" must-read "$FX/high.md" --diff main; assert_eq "$CODE" "2" "--diff needs two refs"
run "$RR" must-read "$FX/high.md" --diff --output=x HEAD; assert_eq "$CODE" "2" "option-like base"
run "$RR" must-read "$FX/high.md" --diff main --output=x; assert_eq "$CODE" "2" "option-like head"

t "--diff: skim holds when only docs and tests changed"
sandbox
echo base > README.md; git add -A; git commit -qm base; git checkout -qb feature
mkdir -p docs tests/unit web/__tests__; echo a > docs/guide.rst; echo b > tests/unit/x.py
echo c > web/__tests__/a.js; echo d > NOTES.md; echo e > src_test.go; echo f > a.spec.ts; echo g > test_b.py
git add -A; git commit -qm docs
run "$RR" must-read "$FX/skim-docs.md" --diff main feature
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, skim, warnings}')" '{"tier":"skim","skim":"docs-only","warnings":[]}'

t "--diff: skim becomes normal when a changed path is not docs or tests"
echo code > app.py; git add -A; git commit -qm code
run "$RR" must-read "$FX/skim-docs.md" --diff main feature
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, reasons, rows, skim}')" '{"tier":"normal","reasons":[],"rows":[],"skim":null}'
assert_contains "$(printf '%s' "$OUT" | jq -r '.warnings[0]')" "not docs or tests"
run "$RR" must-read "$FX/skim-tests.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal" "tests-only claim too"

t "--diff: a skim claim that cannot be checked becomes normal; other tiers are untouched"
run "$RR" must-read "$FX/skim-docs.md" --diff main no-such-branch
assert_eq "$CODE" "0" "exit"; assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal"
assert_contains "$(printf '%s' "$OUT" | jq -r '.warnings[0]')" "could not be checked"
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "high stays high"
run "$RR" must-read "$FX/normal.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal" "normal stays normal"

t "hygiene: the five review agents name the section, the chair names the cap"
for a in pr-review-chair pr-reviewer; do
  assert_contains "$(cat "$P/agents/$a.md")" "## Human must read" "$a names the section heading"
done
for a in security architecture correctness; do
  assert_contains "$(cat "$P/agents/pr-reviewer-$a.md")" "## Human-must-read candidates" "$a names the candidates heading"
done
assert_contains "$(cat "$P/agents/pr-review-chair.md")" "At most 5 rows" "chair names the 5-row cap"
assert_contains "$(cat "$P/agents/pr-reviewer.md")" "At most 5 rows" "solo reviewer names the 5-row cap"
assert_contains "$(cat "$P/commands/review-pr.md")" "--id" "review-pr parses --id"

t "a comma in a hunk path fails closed"
printf '# R\n\n## Human must read\nRisk tier: high\n| # | Hunk | Reason | Why |\n|---|---|---|---|\n| 1 | app/a,b.py:1-2 | migration | x |\n' > "$SB/comma.md"
run "$RR" must-read "$SB/comma.md"
assert_eq "$CODE" "3" "exit"; assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "tier high"
assert_contains "$(printf '%s' "$OUT" | jq -r '.warnings[0]')" "malformed hunk path" "warning"; assert_eq "$(printf '%s' "$OUT" | jq -c .rows)" "[]" "no rows"

t "--diff: a rename into docs/ or tests/ does not hide the old path (skim is normal)"
for dest in docs tests; do
  sandbox
  mkdir -p app; seq 1 30 > app/old.py; echo base > README.md; git add -A; git commit -qm base; git checkout -qb feature
  mkdir -p "$dest"; git mv app/old.py "$dest/old.py"; git commit -qm "move into $dest"
  run "$RR" must-read "$FX/skim-docs.md" --diff main feature
  assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal" "rename into $dest/"
  assert_contains "$(printf '%s' "$OUT" | jq -r '.warnings[0]')" "not docs or tests" "warning for $dest/"
done

# A repo whose main has README.md and whose branch "feature" adds or changes each path given.
dbox() {  # <extra config line or ""> <path>...
  local c="$1" p; shift
  if [ -n "$c" ]; then sandbox "$c"; else sandbox; fi
  echo base > README.md; git add -A; git commit -qm base; git checkout -qb feature
  for p in "$@"; do mkdir -p "$(dirname "$p")"; echo x > "$p"; done
  git add -A; git commit -qm change
}
DOCS_WARN() { printf 'the report says %s but the diff changes only docs: tier skim' "$1"; }

t "--diff: a docs-only diff turns high into skim, with the warning"
dbox "" README.md docs/guide.md notes/plan.rst api/spec.adoc docs/deep/x.md
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, reasons, rows, skim}')" '{"tier":"skim","reasons":[],"rows":[],"skim":"docs-only"}' "skim"
assert_eq "$(printf '%s' "$OUT" | jq -c '.warnings')" "[\"$(DOCS_WARN high)\"]" "one warning"
assert_not_contains "$OUT$ERR" "SECRET-WHY" "no why text"

t "--diff: a docs-only diff turns normal into skim, with the warning"
run "$RR" must-read "$FX/normal.md" --diff main feature
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, reasons, rows, skim}')" '{"tier":"skim","reasons":[],"rows":[],"skim":"docs-only"}' "skim"
assert_eq "$(printf '%s' "$OUT" | jq -c '.warnings')" "[\"$(DOCS_WARN normal)\"]" "one warning"
run "$RR" must-read "$FX/skim-docs.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, skim, warnings}')" '{"tier":"skim","skim":"docs-only","warnings":[]}' "a skim report is untouched"

t "--diff: a fail-closed report stays exit 3 and high on a docs-only diff"
run "$RR" must-read "$FX/bad-hunk.md" --diff main feature
assert_eq "$CODE" "3" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, skim, rows}')" '{"tier":"high","skim":null,"rows":[]}' "high"
assert_not_contains "$OUT" "only docs" "no downgrade warning"

t "--diff: a diff that cannot be read, or an empty one, leaves high and normal as they are"
for rep in high normal; do
  run "$RR" must-read "$FX/$rep.md" --diff main no-such-branch
  assert_eq "$CODE" "0" "$rep exit"
  assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, warnings}')" "{\"tier\":\"$rep\",\"warnings\":[]}" "$rep, unreadable diff"
  run "$RR" must-read "$FX/$rep.md" --diff main main
  assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, warnings}')" "{\"tier\":\"$rep\",\"warnings\":[]}" "$rep, empty diff"
done

t "--diff: docs plus one test file stays high (and a skim claim holds)"
dbox "" docs/guide.md tests/test_refund.py
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, warnings}')" '{"tier":"high","warnings":[]}' "high stays high"
run "$RR" must-read "$FX/skim-docs.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "skim" "docs plus tests is still a skim"

t "--diff: Markdown that steers a tool, the checklists, the rules files and non-doc names are never docs"
# Each path beside a plain doc change, on its own branch: high stays high; for the first list a
# docs-only skim claim also becomes normal.
sandbox; echo base > README.md; git add -A; git commit -qm base; i=0
never_doc() {  # <check skim too: 0|1> <path>
  i=$((i + 1)); git checkout -q -b "n$i" main
  mkdir -p "$(dirname "$2")"; echo x > README.md; echo x > "$2"; git add -A; git commit -qm "n$i"
  run "$RR" must-read "$FX/high.md" --diff main "n$i"
  assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, warnings}')" '{"tier":"high","warnings":[]}' "$2: high stays high"
  [ "$1" = 1 ] || return 0
  run "$RR" must-read "$FX/skim-docs.md" --diff main "n$i"
  assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal" "$2: a docs-only skim is normal"
}
for p in CLAUDE.md commands/x.md docs/known-traps.md requirements.txt NOTES.txt docs/conf.py app/api/docs/views.py \
         CLAUDE.local.md sub/GEMINI.md .windsurf/rules/x.md .clinerules/x.md a/.kiro/steering/x.md .continue/rules/x.md; do
  never_doc 1 "$p"
done
for p in sub/AGENTS.md .github/x.md .claude/agents/x.md a/.cursor/rules.md .asdlc/notes.md \
         plugins/p/agents/y.md skills/s/SKILL.md hooks/h.md prompts/p.md docs/review-checklist.md \
         docs/threat-checklist.md docs/access-rules.md DOCS/KNOWN-TRAPS.MD; do
  never_doc 0 "$p"
done

t "--diff: the rules files' paths come from the config at the head, compared ignoring case"
dbox "KNOWN_TRAPS_PATH=notes/traps.md" notes/traps.md
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "the configured traps path is not a doc"
run "$RR" must-read "$FX/skim-docs.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal" "a skim claim on it is normal"
dbox "ACCESS_RULES_PATH=./Rules/Access.md" rules/access.md
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "the configured access path, another case and ./"
dbox "KNOWN_TRAPS_PATH=notes/traps.md" docs/known-traps.md
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "skim" "the configured path replaces the default"
# The working tree's config is not read: only the head's.
dbox "" notes/traps.md
echo "KNOWN_TRAPS_PATH=notes/traps.md" >> .asdlc/jira.conf
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "skim" "an uncommitted config change is ignored"
# A symlinked config at the head is not read: the defaults apply.
sandbox; printf 'KNOWN_TRAPS_PATH=notes/traps.md\n' > real.conf; rm .asdlc/jira.conf; ln -s ../real.conf .asdlc/jira.conf
echo base > README.md; git add -A; git commit -qm base; git checkout -qb feature
mkdir -p notes docs; echo x > notes/traps.md; git add -A; git commit -qm change
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "skim" "a symlinked config: notes/traps.md is a doc"
echo x > docs/known-traps.md; git add -A; git commit -qm change2
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "a symlinked config: the default traps path holds"

t "--diff: the config is read at the head, not at the base"
# main changes the config after the branch: the head still has the defaults, so notes/traps.md is a
# doc there and docs/known-traps.md is not.
sandbox; echo base > README.md; git add -A; git commit -qm base
git checkout -qb feature; mkdir -p notes; echo x > notes/traps.md; git add -A; git commit -qm change
git checkout -qb feature2 main; mkdir -p docs; echo x > docs/known-traps.md; git add -A; git commit -qm change2
git checkout -q main; echo "KNOWN_TRAPS_PATH=notes/traps.md" >> .asdlc/jira.conf; git add -A; git commit -qm "conf on main"
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "skim" "the head's default config: notes/traps.md is a doc"
run "$RR" must-read "$FX/high.md" --diff main feature2
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "the head's default config: docs/known-traps.md is not a doc"

t "--diff: a .md path that is a symbolic link or a submodule is not a doc"
for kind in link gitlink link-gone; do
  sandbox; mkdir -p docs; echo base > README.md
  [ "$kind" = link-gone ] && ln -s ../README.md docs/old.md
  git add -A; git commit -qm base; git checkout -qb feature; echo x > README.md
  case "$kind" in
    link) ln -s ../CLAUDE.md docs/link.md ;;
    gitlink) git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),docs/sub.md" ;;
    link-gone) rm docs/old.md; echo x > docs/old.md ;;
  esac
  git add README.md; [ "$kind" = gitlink ] || git add -A   # add -A would drop a gitlink with no directory
  git commit -qm change
  run "$RR" must-read "$FX/high.md" --diff main feature
  assert_eq "$(printf '%s' "$OUT" | jq -c '{tier, warnings}')" '{"tier":"high","warnings":[]}' "$kind: high stays high"
  run "$RR" must-read "$FX/skim-docs.md" --diff main feature
  assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal" "$kind: a docs-only skim is normal"
done

t "--diff: a non-ASCII doc path is read by its real name; a path git still quotes is not a doc"
sandbox; git config core.quotepath true; echo base > README.md; git add -A; git commit -qm base
git checkout -qb feature; mkdir -p docs; echo x > "docs/caf$(printf '\303\251').md"; git add -A; git commit -qm change
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "skim" "docs/cafe.md with an accent is a doc"
git checkout -qb feature2 main; mkdir -p docs; echo x > 'docs/a"b.md'; git add -A; git commit -qm change2
run "$RR" must-read "$FX/high.md" --diff main feature2
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "a quoted path is not a doc"

t "--diff: a rename from code into docs shows the old path, so high stays high"
sandbox
mkdir -p app; seq 1 30 > app/old.py; echo base > README.md; git add -A; git commit -qm base; git checkout -qb feature
mkdir -p docs; git mv app/old.py docs/old.md; git commit -qm "move into docs"
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "renamed out of code"

t "--diff: every file and directory the header's exclusion sentence names is not a doc (a list entry the code lacks fails)"
hdr="$(grep '^# A doc here is' "$RR")"; [ -n "$hdr" ] && ok || nok "the header sentence is missing"
ex_files="$(printf '%s' "${hdr#*except }" | grep -oE '[A-Za-z][A-Za-z./_-]*\.md' || true)"
ex_dirs="$(printf '%s' "${hdr#*anything under }" | sed 's/, docs\/.*//' | grep -oE '[.A-Za-z]+/' || true)"
assert_eq "$(printf '%s\n' "$ex_files" | wc -l | tr -d ' ')" "6" "six named files"
assert_eq "$(printf '%s\n' "$ex_dirs" | wc -l | tr -d ' ')" "13" "thirteen named directories"
# doc_path itself, taken from the script, run in this shell: fast, and the CLI cases above cover the wiring.
dp_src="$(sed -n '/^doc_path() {/,/^}/p' "$RR")"; [ -n "$dp_src" ] && ok || nok "doc_path is missing from review-report.sh"
eval "$dp_src"
conf_read=1; conf_failed=0; ACCESS_LC=docs/access-rules.md; TRAPS_LC=docs/known-traps.md; i=0
pin_not_doc() {  # <path>: doc_path says it is not a doc
  i=$((i + 1))
  if doc_path "$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z')"; then nok "$1 is a doc here, but the header excludes it"; else ok; fi
}
doc_path readme.md && doc_path sub/guide.rst && ok || nok "doc_path no longer takes a plain doc"
for f in $ex_files; do
  pin_not_doc "$f"
  case "$f" in */*) ;; *) pin_not_doc "sub/$f" ;; esac
done
for d in $ex_dirs; do pin_not_doc "${d}x.md"; pin_not_doc "sub/${d}x.md"; done
[ "$i" -eq 36 ] && ok || nok "expected 36 pinned paths, got $i"
unset -f doc_path pin_not_doc

t "--diff: a config at the head that cannot be read fails closed: no path counts as a doc, with a warning"
sandbox; echo base > README.md; git add -A; git commit -qm base
git checkout -qb feature; mkdir -p docs; echo x > docs/guide.md; git add -A; git commit -qm change
run "$RR" must-read "$FX/high.md" --diff main feature
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "skim" "readable config: a docs-only change is skim"
confsha="$(git rev-parse feature:.asdlc/jira.conf)"; realgit="$(command -v git)"
mkdir "$TEST_TMP/stubbin"
printf '#!/bin/sh\ncf=0; hit=0\nfor a in "$@"; do [ "$a" = cat-file ] && cf=1; [ "$a" = "%s" ] && hit=1; done\n[ "$cf$hit" = 11 ] && exit 128\nexec "%s" "$@"\n' "$confsha" "$realgit" > "$TEST_TMP/stubbin/git"
chmod +x "$TEST_TMP/stubbin/git"
oldpath="$PATH"; PATH="$TEST_TMP/stubbin:$PATH"
run "$RR" must-read "$FX/high.md" --diff main feature
PATH="$oldpath"
assert_eq "$CODE" "0" "exit"
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "high" "an unreadable config: the docs-only downgrade does not happen"
assert_contains "$OUT" "the config at the head could not be read: no path counts as a doc" "the warning"
PATH="$TEST_TMP/stubbin:$PATH"
run "$RR" must-read "$FX/skim-docs.md" --diff main feature
PATH="$oldpath"
assert_eq "$(printf '%s' "$OUT" | jq -r '.tier')" "normal" "an unreadable config: a skim claim is normal"
assert_contains "$OUT" "the config at the head could not be read" "the warning with a skim claim"

finish
