#!/usr/bin/env bash
# Pins for /asdlc:review-pr's own steps around the reviewers: the known-traps step before any agent,
# the tier from review-report.sh after the verdict, the reviewer brief with --brief, and the --no-hints
# flag that /asdlc:jira-run passes. Also jira-run's tier-high line and implement-prd's --brief-plan hint.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
RP="$P/commands/review-pr.md"; JR="$P/commands/jira-run.md"; IP="$P/commands/implement-prd.md"
rpfm="$(sed -n '/^---$/,/^---$/p' "$RP")"
rpb="$(sed '1,/^---$/d' "$RP")"   # the body, without the front matter
jr="$(cat "$JR")"; ip="$(cat "$IP")"
traps="$(sed -n '/^## Known traps/,/^## Automatic depth/p' "$RP")"
tier="$(sed -n '/^## Tier/,/^## Handle verdict/p' "$RP")"
hv="$(sed -n '/^## Handle verdict/,/^## Reviewer brief/p' "$RP")"
brief="$(sed -n '/^## Reviewer brief/,/^## Rules/p' "$RP")"
rules="$(sed -n '/^## Rules/,$p' "$RP")"
HIGH_LINE="Before merge, a person reads these rows: a teammate's approval where the team has one; working alone, read them yourself with /asdlc:review-tour."
APPROVE_HIGH="APPROVE with tier high: no blocking defects found; a person must still read the rows before merge."
ID_RE="$(. "$P/scripts/key-lib.sh" && printf '^%s$' "$ASDLC_REVIEW_ID_RE")"
count() { grep -oF -- "$2" "$1" | wc -l | tr -d ' '; }  # <file> <fixed string> -> occurrences

t "review-pr pre-approves exactly its seven rules; jira-run has all but review-tests.sh (deliberate)"
rules_of() { sed -n 's/^allowed-tools: //p' "$1" | tr ',' '\n' | sed 's/^ *//'; }
assert_eq "$(rules_of "$RP")" 'Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-mode.sh:*)
Bash(git worktree list --porcelain)
Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-traps.sh:*)
Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-brief.sh:*)
Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh:*)
Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh:*)
Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-tests.sh:*)' "review-pr's rules"
while IFS= read -r r; do
  # jira-run never passes --tests (E9), so it deliberately lacks the review-tests.sh rule.
  case "$r" in *review-tests.sh*) continue ;; esac
  rules_of "$JR" | grep -xF -- "$r" >/dev/null && ok || nok "jira-run lacks review-pr's rule $r"
done <<EOF
$(rules_of "$RP")
EOF
for w in 'Bash(gh' 'Bash(git fetch' 'bb-'; do assert_not_contains "$rpfm" "$w" "review-pr pre-approves [$w]: posting must prompt"; done
for w in '[--brief]' '[--brief-plan <plans/ID.plan.md>]' '[--no-hints]' '[--tests]' '[--tests-consent <sha>]'; do
  assert_contains "$(sed -n 's/^argument-hint: //p' "$RP")" "$w" "argument-hint [$w]"
done

t "the known-traps step: one exact call, between Resolve and Automatic depth"
txc='`${CLAUDE_PLUGIN_ROOT}/scripts/review-traps.sh '"'"'<id>'"'"' '"'"'<base>'"'"' '"'"'<head-sha>'"'"'`'
calls="$(printf '%s\n' "$rpb" | grep -oE '`[^`]*/scripts/review-traps\.sh[^`]*`' || true)"
assert_eq "$calls" "$txc" "one review-traps.sh call, exactly <id> <base> <head-sha>, no option"
assert_eq "$(printf '%s\n' "$rpb" | grep -o 'review-traps\.sh' | grep -c . || true)" "1" "review-traps.sh is named once in the body (the call)"
lres="$(grep -n '^## Resolve the head and base' "$RP" | cut -d: -f1)"; ltr="$(grep -n '^## Known traps (every depth)' "$RP" | cut -d: -f1)"
laut="$(grep -n '^## Automatic depth' "$RP" | cut -d: -f1)"
[ -n "$lres" ] && [ -n "$ltr" ] && [ -n "$laut" ] && [ "$lres" -lt "$ltr" ] && [ "$ltr" -lt "$laut" ] && ok || nok "Resolve ($lres), then Known traps ($ltr), then Automatic depth ($laut)"
for w in 'before any agent runs' 'when the head resolved and `<id>` passes the review id rule' 'never an option' \
         'the path is the line'"'"'s last word' 'Pass `known traps <path>` to every agent you invoke except the chair' \
         'Never give it to `pr-review-chair`' 'Known traps: none (no known-traps file at the merge base)' \
         'relay it once in this run' 'Never Read `plans/<id>/review-traps.md`'; do
  assert_contains "$traps" "$w" "known-traps step [$w]"
done
# review-traps.sh puts the path last on a match line, as the step reads it.
assert_contains "$(cat "$P/scripts/review-traps.sh")" 'echo "TRAPS $K matched ($NENT entries)$CUT$NOCONF -> $OUT"' "the script's match line ends with -> <path>"
assert_contains "$(cat "$P/scripts/review-traps.sh")" 'asdlc_is_review_id' "review-traps.sh calls the one review id check"
assert_contains "$(cat "$P/scripts/review-brief.sh")" 'asdlc_is_review_id' "review-brief.sh calls the one review id check"
assert_contains "$(sed -n '/^brief_first_id_ok()/,/^}/p' "$P/scripts/review-brief.sh")" '(${ASDLC_REVIEW_ID_RE})' "brief_first_id_ok builds its pattern from the one rule"
assert_contains "$rpb" "matches \`$ID_RE\`" "review-pr states the review id rule"

t "every reviewer but the chair gets the traps path"
assert_eq "$(count "$RP" 'and `known traps <path>` when *Known traps* gave one')" "3" "solo, the security lens (pr-reviewer gets the same inputs) and the council panelists"
chair="$(grep -F 'invoke `pr-review-chair`' "$RP" || true)"
assert_contains "$chair" 'and no traps path: the chair never reads it' "the chair gets no traps path"
assert_not_contains "$chair" 'known traps <path>' "the chair's line passes none"
assert_contains "$hv" 'The chair gets no traps path.' "nor on a re-run"

t "--brief, --brief-plan and --no-hints"
assert_contains "$rpb" '`--brief-plan <path>` → the plan the brief compares the change with; it implies `--brief`' "--brief-plan implies --brief"
assert_contains "$rpb" 'refuse the whole command, naming the path, unless it matches `^(\./)?plans/[A-Za-z0-9][A-Za-z0-9._-]*\.plan\.md$`' "--brief-plan is checked by its text"
assert_contains "$rpb" 'Never open it: it holds plan and ticket text.' "the plan is never opened"
assert_not_contains "$rpb" '--plan' "the body names no --plan (the automatic depth passes no plan)"
assert_contains "$rpb" '`--no-hints` (`/asdlc:jira-run` passes it; it prints its own lines) → print no `--brief` hint, and on `APPROVE` with tier `high` neither of the two tier-high lines' "--no-hints drops the hints"
assert_contains "$rpb" 'The tier is still relayed.' "--no-hints still relays the tier"
assert_contains "$hv" 'Without `--brief`, unless `--no-hints`, add one line: "A reviewer brief: run this again with --brief."' "the --brief hint on APPROVE"
assert_contains "$hv" 'With `--brief`, do *Reviewer brief* (below) first, before any posting offer: the brief is the first comment.' "the brief comes before any posting offer"

t "the tier: review-report.sh must-read with the diff, relayed from its JSON"
assert_contains "$tier" "\`\${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh must-read plans/pr-review-<id>.md --diff '<base>' '<head-sha>'\`" "must-read with --diff '<base>' '<head-sha>'"
assert_contains "$tier" 'or without `--diff` and its two refs when the head did not resolve' "no --diff without a head"
assert_contains "$tier" 'never the report'"'"'s own text' "the report's text is never relayed"
assert_contains "$tier" 'Exit 3: the tier is `high`; say "the report'"'"'s Human must read section could not be read".' "exit 3"
assert_contains "$tier" 'The head did not resolve and the tier is `skim`: relay it as `normal`' "an unchecked skim is normal"
assert_contains "$tier" 'On `APPROVE` with tier `high`, unless `--no-hints`, print these two lines, word for word:' "the two lines on APPROVE with tier high"
assert_contains "$tier" "\`$APPROVE_HIGH\`" "APPROVE_HIGH in the tier step"
assert_contains "$tier" "\`$HIGH_LINE\`" "HIGH_LINE in the tier step"
assert_eq "$(count "$RP" "$APPROVE_HIGH")" "1" "APPROVE_HIGH once in review-pr"
assert_eq "$(count "$RP" "$HIGH_LINE")" "1" "HIGH_LINE once in review-pr"
for d in 'Continue to "Tier", then "Handle verdict".' 'Continue to "Tier", then "Handle verdict" using `pr-reviewer`'"'"'s verdict.' 'Continue to "Tier", then "Handle verdict" using the CHAIR'"'"'s verdict'; do
  assert_contains "$rpb" "$d" "every depth goes through the tier [$d]"
done
assert_not_contains "$rpb" 'the risk tier from its `## Human must read` section' "no depth reads the tier from the reviewer's reply"
lt="$(grep -n '^## Tier' "$RP" | cut -d: -f1)"; lhv="$(grep -n '^## Handle verdict' "$RP" | cut -d: -f1)"
[ -n "$lt" ] && [ -n "$lhv" ] && [ "$lt" -lt "$lhv" ] && ok || nok "Tier ($lt) comes before Handle verdict ($lhv)"

t "a re-review runs the trap step again, then the tier"
assert_contains "$hv" 'then resolve the new head SHA, run *Known traps* again with it before any agent, and re-run the review in the same depth, then *Tier* after the new verdict, max 2 cycles, then escalate' "the re-review order"
assert_contains "$hv" 'solo: re-run `pr-reviewer`, with the new traps path' "solo gets the new path"
assert_contains "$hv" 'each with the new traps path' "security gets the new path"
assert_contains "$hv" 'A new trap line that matches more entries than the last one is a change of scope: re-run the three panelists with the new path, then the chair' "more matches re-run the panelists"

t "the reviewer brief: diff --id, the agent on paths, check --id, posting only on approval"
assert_contains "$brief" "\`\${CLAUDE_PLUGIN_ROOT}/scripts/review-brief.sh diff --id '<id>' '<base>' '<head-sha>'\`" "diff --id"
assert_contains "$brief" "\`\${CLAUDE_PLUGIN_ROOT}/scripts/review-brief.sh check --id '<id>'\`" "check --id"
assert_eq "$(printf '%s\n' "$rpb" | grep -oE 'review-brief\.sh (diff|check) [^`]*' | grep -vc -- ' --id ' || true)" "0" "every review-brief.sh call uses --id"
assert_contains "$brief" 'or run again with `--id <name>`' "no brief: says how (--id)"
for w in 'Invoke `review-brief` (`run_in_background: false`) with paths only, and say that each may be missing' \
         'the `--brief-plan` path, `plans/<PID>/context.md` and `plans/<PID>/must-still-work.md`' \
         '`<PID>` is the plan'"'"'s file name without `.plan.md`' 'each `--contract` path, `plans/pr-review-<id>.md`, `plans/<id>/review.diff`, and the id `<id>`' \
         'Exit 2 → invoke the agent once more, then check again; still exit 2 → say "reviewer brief invalid — not posted" and post nothing.'; do
  assert_contains "$brief" "$w" "the brief agent [$w]"
done
assert_contains "$brief" 'Posting, each only after the user approves that action:' "posting needs approval"
assert_contains "$brief" '- GitHub mode: show, then run `gh pr comment <n> --body-file plans/<id>/review-brief.md`.' "GitHub posting"
assert_contains "$brief" '- Bitbucket mode: run `${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh BB_WORKSPACE`, then the same with `BB_REPO` and with `BB_TRANSPORT`. Only when the first two print a value and the third prints `rest`' "Bitbucket needs the REST config"
assert_contains "$brief" '`${CLAUDE_PLUGIN_ROOT}/jira/scripts/bb-pr-comment.sh <n> --file plans/<id>/review-brief.md`' "Bitbucket posting with --file"
assert_contains "$brief" 'Never run it with `--mcp-args` or `--from-mcp`.' "no MCP handshake"
assert_contains "$brief" '- Local mode, a Bitbucket config that does not allow it, or a `bb-pr-comment.sh` exit 1: nothing is posted. Print one line: `The brief stays local at plans/<id>/review-brief.md: paste it into the PR as a comment.`' "local mode names the file"
assert_contains "$rules" '- Never Read the brief, `review.diff`, `review-traps.md`, the `--brief-plan` file or a contract source; pass paths only.' "the never-read rule"

t "jira-run: --no-hints in its review-pr call, its own tier-high line, review-traps.sh pre-approved"
assert_contains "$jr" 'Run `/asdlc:review-pr <BRANCH> <TARGET_BRANCH> --id <ID> --no-hints --contract plans/<KEY>/context.md --tree <WT>`' "jira-run passes --no-hints before --contract"
assert_not_contains "$(grep -F 'Run `/asdlc:review-pr' "$JR" || true)" '--brief' "jira-run never passes --brief (it writes its own brief)"
assert_contains "$jr" "For tier \`high\`, add: \"$HIGH_LINE\"" "jira-run's step 6 uses HIGH_LINE"
assert_eq "$(count "$JR" "$HIGH_LINE")" "1" "HIGH_LINE once in jira-run"
assert_contains "$jr" 'Never read
  `plans/<ID>/review-traps.md` either' "jira-run never reads the traps file"
for f in "$P"/commands/*.md; do
  assert_eq "$(grep -i 'teammate' "$f" | grep -ci 'on Bitbucket' || true)" "0" "${f##*/}: no teammate's approval on Bitbucket"
done

t "implement-prd suggests --brief-plan, never under --claimed"
assert_contains "$ip" 'Before merging, run `/asdlc:review-pr <branch> <base> --contract <PRD path>`' "the review-pr sentence stays"
assert_contains "$ip" 'Then, unless `--claimed` (only `/asdlc:jira-run` passes it, and it writes its own brief), add "Add `--brief-plan plans/<ID>.plan.md` for a reviewer brief after an APPROVE."' "the --brief-plan hint, not under --claimed"

t "jira-run never passes --tests and does not pre-approve review-tests.sh"
assert_contains "$jr" 'Never pass `--tests` or `--tests-consent`: the build already runs the suite.' "jira-run says it never passes --tests or --tests-consent"
assert_not_contains "$(grep -F 'Run `/asdlc:review-pr' "$JR" || true)" '--tests' "jira-run's review-pr call has no --tests"
assert_not_contains "$(grep -F 'Run `/asdlc:review-pr' "$JR" || true)" '--tests-consent' "jira-run's review-pr call has no --tests-consent"
assert_not_contains "$(sed -n 's/^allowed-tools: //p' "$JR")" 'review-tests.sh' "jira-run pre-approves no review-tests.sh"

t "--tests (E1-E5, E7, E8, E10, E11): flag, question, three exact calls, cleanup, results, run no tests"
tests="$(sed -n '/^## Tests (--tests, after Known traps)/,/^## Automatic depth/p' "$RP")"
ltests="$(grep -n '^## Tests (--tests, after Known traps)' "$RP" | cut -d: -f1)"
[ -n "$ltests" ] && [ "$ltr" -lt "$ltests" ] && [ "$ltests" -lt "$laut" ] && ok || nok "Tests ($ltests) sits after Known traps ($ltr) and before Automatic depth ($laut)"
flag="$(grep -F -- '- `--tests`' "$RP" || true)"
for w in 'Without it nothing changes' 'Tests: not run — <reason>' 'when the head did not resolve' 'fails the review id rule or ends in `-base`' 'BEFORE the question'; do
  assert_contains "$flag" "$w" "--tests bullet [$w]"
done
assert_contains "$rpb" 'isCrossRepository,author`' "GitHub gh pr view asks for author"
for w in 'ask once with AskUserQuestion' 'Never skip it and never pre-fill it, except for the one headless case below.' 'Only the user answers it' 'headless' 'the head sha (the first 12 characters) and the provider'          'GitHub `author.login`' 'claimed by the provider, unverified' 'printable ASCII only, at most 80 characters' '`(not shown)`' 'run no `git log` or `git config`'          '`isCrossRepository`' 'the source repository'"'"'s full name' '`origin unknown`' 'Unknown counts as a fork'          'with your rights' '`node_modules` and `.venv`' 'leave processes running' 'rewrite `plans/`' 'A fork'"'"'s code is untrusted.' 'run the tests, or review code only'; do
  assert_contains "$tests" "$w" "the question [$w]"
done
RT='${CLAUDE_PLUGIN_ROOT}/scripts/review-tests.sh'
rtcalls="$(printf '%s\n' "$rpb" | grep -oE '`[^`]*/scripts/review-tests\.sh[^`]*`' || true)"
assert_eq "$rtcalls" "\`$RT prepare '<id>' '<head-sha>' --onto '<base>'\`
\`$RT summary '<id>'\`
\`$RT cleanup '<id>'\`" "the three exact review-tests.sh calls, word for word (plus one in the summary retry text)" || true
assert_eq "$(printf '%s\n' "$rpb" | grep -oE 'review-tests\.sh (prepare|summary|cleanup|path|gc)' | sort | uniq -c | tr -s ' ' | tr '\n' ';')" " 2 review-tests.sh cleanup; 1 review-tests.sh prepare; 1 review-tests.sh summary;" "no other verb (no path, gc, --remove) is named with review-tests.sh"
assert_not_contains "$rpb" '--no-ledger' "no --no-ledger in this release"
assert_not_contains "$rpb" 'gc --remove' "never gc --remove"
assert_contains "$tests" 'Check that `head_sha:` equals `<head-sha>`' "the head_sha check"
assert_contains "$tests" '`Tests: not run — prepare made another head`' "another head: not run"
assert_contains "$tests" 'On any exit other than 0 (10, 20, 2, 1 or another), relay the stderr line word for word (the script'"'"'s own recovery text included)' "any prepare exit other than 0 is relayed"
assert_contains "$tests" 'This run owns nothing then: run no cleanup.' "no cleanup after a failed prepare"
assert_contains "$tests" 'Run it once prepare exited 0, whatever steps 2 and 3 did (a failed tester or summary included), and never when prepare exited anything else.' "cleanup after a prepare exit 0, whatever steps 2 and 3 did, never otherwise"
assert_contains "$tests" 'Right after the last summary, and before any reviewer starts' "cleanup before any reviewer"
assert_contains "$tests" 'The results file and the facts file stay.' "both files stay"
assert_contains "$tests" 'relay the message word for word (with its "discard the change" text)' "cleanup exits are relayed"
assert_contains "$tests" 'the next prepare takes the trees over, and `gc` lists them' "interrupt recovery"
assert_contains "$tests" 'invoke the tester once more, then run `summary '"'"'<id>'"'"'` again' "summary retry"
assert_contains "$tests" '`Tests: not run — the results file was not valid`' "a second bad summary: not run"
assert_contains "$tests" 'Invoke `prd-tester` (`run_in_background: false`) with "review mode", the id, `<HEAD_TREE>`, `<BASE_TREE>` and `<BASE_SHA>`. Nothing else.' "the tester's inputs"
assert_contains "$tests" 'Pass `test results <FACTS>` to every reviewer only when this cycle'"'"'s summary exited 0' "the facts path only after summary exit 0"
assert_contains "$tests" 'pass `run no tests` to every reviewer' "otherwise run no tests"
assert_contains "$tests" 'The chair gets neither.' "the chair gets neither"
assert_contains "$tests" 'The tester'"'"'s own results file (`plans/<id>/review-tests.md`) is never passed to a reviewer or the brief, and never Read in this session' "the raw results file goes to no reviewer and no brief"
assert_eq "$(count "$RP" 'or `run no tests`, as *Tests* step 5 says')" "3" "solo, security lens and council panelists each get the tests line (pr-reviewer in security: same inputs)"
assert_contains "$hv" 'If the new head is a descendant of the approved head (`git merge-base --is-ancestor '"'"'<approved>'"'"' '"'"'<new-head>'"'"'`) and `git rev-list '"'"'<approved>..<new-head>'"'"'` lists only' "fix loop: the descendant condition, both git commands exact"
assert_contains "$hv" 'lists only the commits `prd-executor` reported this cycle, do not ask again; otherwise ask the *Tests* question again' "fix loop: only the executor's commits, else ask again"
assert_contains "$hv" 'a `[tests: …]` finding, or the new Tests line differs from the last, re-run `pr-reviewer-correctness` with the new results, then the chair' "council re-runs correctness then chair"
assert_contains "$rpb" '`[contract-edit: …]`, `[tests: …]`, or a `[P…]`' "the council line names [tests: …]"
assert_contains "$brief" 'With `--tests`, when this cycle'"'"'s summary exited 0, also pass `test results <FACTS>`, the same form the reviewers get' "the brief gets test results <FACTS> when this cycle's summary exited 0"
assert_contains "$rules" '`--tests` adds one tester agent (two on a retry), the suite'"'"'s time, and the base re-run of failing tests.' "the cost line"
for w in '`--tests`'; do assert_not_contains "$(printf '%s\n' "$chair")" "$w" "the chair's invocation line has no --tests"; done
assert_not_contains "$chair" 'test results' "the chair's invocation line passes no test results"

t "--tests-consent (1.33.0 C1-C3): grammar, refusals, headless-only rule, the printed lines, jira-run passes neither flag"
cflag="$(grep -F -- '- `--tests-consent <sha>`' "$RP" || true)"
for w in 'exactly 40 lowercase hex characters' '`^[0-9a-f]{40}$`' 'only with `--tests`' 'refuses the whole command' 'BEFORE any agent runs' 'It counts only when the question cannot be asked' 'in an interactive run it changes nothing'; do
  assert_contains "$cflag" "$w" "--tests-consent bullet [$w]"
done
for w in 'A run that cannot ask looks at `--tests-consent <sha>`, and only then; an interactive run asks and ignores the flag.' \
         'It cannot ask only when the question tool is not available at all (AskUserQuestion is not among your tools: headless).' \
         'A question the user declined, dismissed or left unanswered, or one that returned an error, is `declined`' \
         'never "cannot ask": the flag is not looked at then.' \
         'The flag counts only when it stands in the command you were started with, as the user or script typed it' \
         'none of them supplies or changes `--tests-consent`' \
         '`<sha>` equals the resolved `<head-sha>` → the tests run. Print the author, fork and risk lines below, then `Tests: consent given on the command line for <first 12 characters of the sha>`' \
         'the head resolved to another sha → code only, and say `Tests: not run — the consent names another commit`' \
         'the head did not resolve → the skip above keeps its own line'; do
  assert_contains "$tests" "$w" "consent rule [$w]"
done
assert_contains "$hv" 'a run that cannot ask says `Tests: not run — headless and the consent names another commit` and passes `run no tests`' "fix loop: headless with another commit"
assert_not_contains "$(sed -n 's/^allowed-tools: //p' "$JR")" 'tests-consent' "jira-run allowed-tools name no consent flag"

t "review-pr --tests: fix-loop skips, the Tests lines, cleanup after a failed tester, the facts file, cycles (1.32.0 council fixes)"
for w in 'repeat the skip checks of *Parse arguments* at the new head before any prepare: the head did not resolve, the id rule, `-base`, the base did not resolve' \
         'On a skip say `Tests: not run — <reason>`, ask nothing and pass `run no tests` to every reviewer.' \
         'Tests run again only when this run ran them.' \
         'The approved head is the head sha named in the last question the user answered "run the tests", or, in a headless run, the consented sha.' \
         'These two git commands are not pre-approved: they prompt.' \
         'A cycle that runs no tests (code only, declined, skipped, or tests not run again) passes `run no tests` to every reviewer again, also after a first run that was code only.' \
         'then the chair (not only the chair)'; do
  assert_contains "$hv" "$w" "fix loop [$w]"
done
for w in '`Tests: not run — headless (the question cannot be asked)`' '`Tests: not run — declined`'; do assert_contains "$tests" "$w" "the Tests line [$w]"; done
assert_contains "$flag" 'or when the base did not resolve' "--tests skips when the base did not resolve"
assert_contains "$tests" 'any exit other than 0, and a tester call that failed, mean `Tests: not run' "after the retry: any non-zero summary or a failed tester is not run"
assert_contains "$tests" 'step 4 still runs' "and cleanup still runs"
assert_contains "$tests" '`<FACTS>` is the last word of that line, the absolute path after `-> `' "FACTS is the path after -> in summary's line"
assert_not_contains "$rpb" '<RESULTS>' "no <RESULTS> anywhere: the reviewers and the brief get <FACTS>"
assert_contains "$tests" 'never the display name when a nickname exists' "Bitbucket: the nickname, not the display name"
assert_contains "$tests" 'a process left running can do so even after the check' "the risk text: a leftover process rewrites plans/"

t "review-pr names only what the script and the tester provide (the keys, the TESTS line, the tester's inputs)"
RTS="$P/scripts/review-tests.sh"
prep_out="$(sed -n '/^rt_print()/,/^}/p' "$RTS")"
step1="$(printf '%s\n' "$tests" | grep '^1\. Run exactly')"
for k in head base base_sha head_sha; do
  assert_contains "$step1" "\`$k:\`" "review-pr reads the key $k:"
  assert_contains "$prep_out" "$k: " "review-tests.sh prepare prints $k:"
done
assert_contains "$prep_out" 'results: ' "prepare still prints results: (the tester's file; review-pr does not read it)"
assert_contains "$(grep -F "printf 'TESTS " "$RTS")" "printf 'TESTS %s" "summary's line starts with TESTS "
assert_contains "$(grep -F "printf 'TESTS " "$RTS")" ' -> %s\n' "summary's line ends with -> <path>"
assert_contains "$tests" 'relay `Tests: <the line without TESTS>`' "review-pr strips the TESTS prefix"
tstr="$(grep -F 'The caller gives four inputs' "$P/agents/prd-tester.md")"
assert_contains "$tstr" 'the review id `<id>`, the head tree path `<WT>`, the base tree path and the base sha' "prd-tester's review-mode inputs"
assert_contains "$tests" 'with "review mode", the id, `<HEAD_TREE>`, `<BASE_TREE>` and `<BASE_SHA>`' "review-pr passes the same four, in the same order"

finish
