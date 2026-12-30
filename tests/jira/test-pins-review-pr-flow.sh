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

t "review-pr pre-approves exactly its six rules; jira-run has them all"
rules_of() { sed -n 's/^allowed-tools: //p' "$1" | tr ',' '\n' | sed 's/^ *//'; }
assert_eq "$(rules_of "$RP")" 'Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/review-mode.sh:*)
Bash(git worktree list --porcelain)
Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-traps.sh:*)
Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-brief.sh:*)
Bash(${CLAUDE_PLUGIN_ROOT}/scripts/review-report.sh:*)
Bash(${CLAUDE_PLUGIN_ROOT}/jira/scripts/jira-conf.sh:*)' "review-pr's rules"
while IFS= read -r r; do
  rules_of "$JR" | grep -xF -- "$r" >/dev/null && ok || nok "jira-run lacks review-pr's rule $r"
done <<EOF
$(rules_of "$RP")
EOF
for w in 'Bash(gh' 'Bash(git fetch' 'bb-'; do assert_not_contains "$rpfm" "$w" "review-pr pre-approves [$w]: posting must prompt"; done
for w in '[--brief]' '[--brief-plan <plans/ID.plan.md>]' '[--no-hints]'; do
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

finish
