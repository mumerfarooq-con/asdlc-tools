#!/usr/bin/env bash
# replay-score.sh on synthetic reports (invented paths and keys; nothing real is scored).
. "$(dirname "$0")/helpers.sh"
SC="$RT/replay-score.sh"   # run with the shell running this test, so /bin/bash (3.2) covers the tool too
CAND="$RFIX/candidate-1.jsonl"
# The fixture candidate: line 1 blames src/calc/total.txt at head lines 4 and 5 (file lines 34, 35 are the old numbers);
# line 2 blames "src/with space/note.txt" 2 and 9; line 3 blames src/naïve/parse.txt line 12 (head_line null: file/line count).

# score <report> <candidate line> [extra args]: sets V (the verdict) and J (the whole line)
score() {
  local r="$1" n="$2"; shift 2
  run "$BASH" "$SC" --candidate "$CAND" --report "$r" --line "$n" "$@"
  J="$OUT"; V="$(printf '%s' "$OUT" | jq -r '.verdict' 2>/dev/null || true)"
}
rep() { printf '%s\n' "$2" > "$TEST_TMP/$1"; echo "$TEST_TMP/$1"; }   # rep <name> <text>: a report file

t "usage and refusals"
run "$BASH" "$SC" --help; assert_eq "$CODE" "0" "help"; assert_contains "$OUT" "Output, one JSON line" "help says what it prints"; assert_contains "$OUT" "--window" "help lists the window"
run "$BASH" "$SC"; assert_eq "$CODE" "2" "no arguments"
run "$BASH" "$SC" --candidate "$CAND"; assert_eq "$CODE" "2" "no report"
run "$BASH" "$SC" --candidate "$CAND" --report "$TEST_TMP/nope.md"; assert_eq "$CODE" "2" "unreadable report"
run "$BASH" "$SC" --candidate "$TEST_TMP/nope" --report "$RFIX/report-solo.md"; assert_eq "$CODE" "2" "unreadable candidate"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --window x; assert_eq "$CODE" "2" "a window that is not a number"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --window; assert_eq "$CODE" "2" "a window with no value"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --line 0; assert_eq "$CODE" "2" "line 0"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --line 9; assert_eq "$CODE" "2" "a line beyond the file"; assert_contains "$ERR" "no candidate on line 9" "says so"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --bogus; assert_eq "$CODE" "2" "an unknown option"
printf 'not json\n' > "$TEST_TMP/bad.jsonl"
run "$BASH" "$SC" --candidate "$TEST_TMP/bad.jsonl" --report "$RFIX/report-solo.md"; assert_eq "$CODE" "2" "an invalid candidate file"
: > "$TEST_TMP/empty.jsonl"
run "$BASH" "$SC" --candidate "$TEST_TMP/empty.jsonl" --report "$RFIX/report-solo.md"; assert_eq "$CODE" "0" "an empty candidate file"; assert_eq "$OUT" "" "scores nothing"

t "markdown reader: the solo review fixture (heading severity, ./ stripped, backticked path with a space, must-read table)"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md"
assert_eq "$CODE" "0" "exit"; assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "3" "one line per escape"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '[.verdict, .best.file, .best.line, .best.severity, .best.source]' | sed -n 1p)" '["caught","src/calc/total.txt",4,"MAJOR","review"]' "escape 1"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '[.verdict, .best.file, .best.line, .best.severity, .best.source]' | sed -n 2p)" '["weak","src/with space/note.txt",14,"MINOR","review"]' "escape 2"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '[.verdict, .best.file, .best.line, .best.severity, .best.source]' | sed -n 3p)" '["weak","src/naïve/parse.txt",12,"unrated","must-read"]' "escape 3: the must-read row only"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '[.fix, .pr, .cited_files]' | sed -n 1p)" '["a1b2c3d4e5f60718293a4b5c6d7e8f9012345678",12,3]' "fix, pr and cited_files"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '.pr' | sed -n 2p)" "null" "a null pr stays null"

t "markdown reader: the council and chair fixtures"
score "$RFIX/report-council.md" 1; assert_eq "$V" "caught" "BLOCKER with N,M"; assert_eq "$(jq -c '[.best.line, .best.severity]' <<<"$J")" '[5,"BLOCKER"]' "the line that is within the window and the severity"
score "$RFIX/report-council.md" 2; assert_eq "$V" "missed" "no citation of that file"; assert_eq "$(jq -c '.best' <<<"$J")" "null" "best is null"
score "$RFIX/report-council.md" 3; assert_eq "$V" "weak" "(~line N) after a path, MINOR"; assert_eq "$(jq -c '[.best.line, .best.severity]' <<<"$J")" '[13,"MINOR"]' "line 13"
score "$RFIX/report-chair.md" 1; assert_eq "$V" "caught" "the finding's heading gives MAJOR"
score "$RFIX/report-chair.md" 2; assert_eq "$V" "weak" "nit heading"; assert_eq "$(jq -r '.best.severity' <<<"$J")" "nit" "nit"

t "markdown reader: every citation form, backticked or not"
for form in 'src/calc/total.txt:4' '`src/calc/total.txt:4`' './src/calc/total.txt:4' '`./src/calc/total.txt:4`' 'src/calc/total.txt:4-9' 'src/calc/total.txt:2,4' \
            'src/calc/total.txt:~4' '`src/calc/total.txt:~4`' 'src/calc/total.txt (~line 4)' '`src/calc/total.txt` (~line 4)' 'src/calc/total.txt (line 4)' \
            'src/calc/total.txt (lines 3-9)' '[src/calc/total.txt:4](http://example.invalid/x)' '(src/calc/total.txt:4).' 'src/calc/total.txt:4:9'; do
  score "$(rep form.md "- MAJOR: $form is wrong")" 1; assert_eq "$V" "caught" "form: $form"
done
score "$(rep form.md '- MAJOR: `src/with space/note.txt:2` is wrong')" 2; assert_eq "$V" "caught" "a backticked path with spaces"
score "$(rep form.md '- MAJOR: `src/with space/note.txt` (~line 2) is wrong')" 2; assert_eq "$V" "caught" "a backticked path with spaces and (~line N)"
score "$(rep form.md '- MAJOR: src/calc/total.txt:60-70 is wrong')" 1; assert_eq "$V" "file-only" "a far range"
score "$(rep form.md '- MAJOR: src/calc/total.txt:60,5')" 1; assert_eq "$V" "caught" "N,M where only M is near"

t "the window edges (blamed head lines 4 and 5)"
score "$(rep w.md '- MAJOR: src/calc/total.txt:15')" 1; assert_eq "$V" "caught" "15 is 10 from 5: inside the default window"
score "$(rep w.md '- MAJOR: src/calc/total.txt:16')" 1; assert_eq "$V" "file-only" "16 is 11 from 5: outside"
score "$(rep w.md '- MAJOR: src/calc/total.txt:16')" 1 --window 11; assert_eq "$V" "caught" "--window 11 takes 16"
score "$(rep w.md '- MAJOR: src/calc/total.txt:8')" 1 --window 3; assert_eq "$V" "caught" "8 is 3 from 5"
score "$(rep w.md '- MAJOR: src/calc/total.txt:9')" 1 --window 3; assert_eq "$V" "file-only" "9 is 4 from 5"
score "$(rep w.md '- MAJOR: src/calc/total.txt:9')" 1 --window 0; assert_eq "$V" "file-only" "window 0, off by 4"
score "$(rep w.md '- MAJOR: src/calc/total.txt:5')" 1 --window 0; assert_eq "$V" "caught" "window 0, exact"
score "$(rep w.md '- MAJOR: src/calc/total.txt:10-12')" 1 --window 5; assert_eq "$V" "caught" "a range counts from its nearer end"
score "$(rep w.md '- MAJOR: src/calc/total.txt:34')" 1; assert_eq "$V" "file-only" "the file line (34) is not the head line"
score "$(rep w.md '- MAJOR: src/naïve/parse.txt:12')" 3; assert_eq "$V" "caught" "head_line null: file and line are used"
score "$(rep w.md '- MAJOR: src/naïve/parse.txt:22')" 3; assert_eq "$V" "caught" "...with the same window (22 is 10 from 12)"
score "$(rep w.md '- MAJOR: src/naïve/parse.txt:23')" 3; assert_eq "$V" "file-only" "...and its edge"

t "paths match when equal or when one is a suffix of the other, on a directory boundary"
score "$(rep p.md '- MAJOR: calc/total.txt:4')" 1; assert_eq "$V" "caught" "the report path is a suffix"
score "$(rep p.md '- MAJOR: total.txt:4')" 1; assert_eq "$V" "caught" "a base name"
score "$(rep p.md '- MAJOR: app/src/calc/total.txt:4')" 1; assert_eq "$V" "caught" "the candidate path is a suffix of the report path"
score "$(rep p.md '- MAJOR: otal.txt:4')" 1; assert_eq "$V" "missed" "half a name is no suffix"
score "$(rep p.md '- MAJOR: xsrc/calc/total.txt:4')" 1; assert_eq "$V" "missed" "not on a directory boundary"
score "$(rep p.md '- MAJOR: src/calc/other.txt:4')" 1; assert_eq "$V" "missed" "another file"

t "severity rules"
for pair in 'BLOCKER:caught' 'MAJOR:caught' 'MINOR:weak' 'should-fix:weak' 'nit:weak' '[T4]:caught' '[TODO]:weak' '**Major**:caught' 'minor:weak'; do
  sv="${pair%%:*}"; want="${pair##*:}"
  score "$(rep s.md "- $sv src/calc/total.txt:4 text")" 1
  case "$sv" in minor|\[TODO\]) w2=weak ;; *) w2="$want" ;; esac
  assert_eq "$V" "$w2" "same-line severity $sv"
done
score "$(rep s.md '- see src/calc/total.txt:4')" 1; assert_eq "$V" "weak" "no severity: unrated is weak"; assert_eq "$(jq -r '.best.severity' <<<"$J")" "unrated" "unrated"
score "$(rep s.md '- A major refactor happens in src/calc/total.txt:4')" 1; assert_eq "$V" "weak" "lowercase major in prose is no rating"
score "$(rep s.md "### BLOCKER one
- see src/calc/total.txt:4")" 1; assert_eq "$V" "caught" "heading severity reaches the citation below"
score "$(rep s.md "### Blockers
- see src/calc/total.txt:4")" 1; assert_eq "$V" "caught" "a Blockers section heading"
score "$(rep s.md "### Minor
- see src/calc/total.txt:4")" 1; assert_eq "$V" "weak" "a Minor heading"
score "$(rep s.md "### [MAJOR] one
- MINOR src/calc/total.txt:4")" 1; assert_eq "$V" "weak" "the line's own severity wins over the heading's"
score "$(rep s.md "### [MAJOR] one
- Evidence
- src/calc/total.txt:4")" 1; assert_eq "$V" "caught" "bullets under a MAJOR heading inherit it"
score "$(rep s.md "### [MAJOR] one
- src/calc/other.txt:1
### two
- src/calc/total.txt:4")" 1; assert_eq "$V" "weak" "the next heading drops the severity"
score "$(rep s.md "- **[BLOCKER] total wrong**
  detail in src/calc/total.txt:4")" 1; assert_eq "$V" "caught" "a severity title line reaches its indented detail"
score "$(rep s.md "- **[BLOCKER] total wrong**
- detail in src/calc/total.txt:4")" 1; assert_eq "$V" "weak" "...but not the next bullet"
score "$(rep s.md "| Sev | Where |
| --- | --- |
| MAJOR | src/calc/total.txt:4 |
| nit | src/calc/other.txt:1 |")" 1; assert_eq "$V" "caught" "a table row carries its own severity"; assert_eq "$(jq -r '.best.severity' <<<"$J")" "MAJOR" "from the row"
score "$(rep s.md "- [T7] BLOCKER src/calc/total.txt:4")" 1; assert_eq "$(jq -r '.best.severity' <<<"$J")" "BLOCKER" "the name outranks a tag"
score "$(rep s.md "- [T7] src/calc/total.txt:4")" 1; assert_eq "$(jq -r '.best.severity' <<<"$J")" "[T7]" "a tag is kept as the severity"

t "the best finding wins: a stronger one, an in-window one over a file-only one"
score "$(rep b.md "- MINOR src/calc/total.txt:4
- MAJOR src/calc/total.txt:5")" 1; assert_eq "$V" "caught" "MAJOR beats MINOR"; assert_eq "$(jq -r '.best.line' <<<"$J")" "5" "and is the best"
score "$(rep b.md "- The file src/calc/total.txt is odd
- MINOR src/calc/total.txt:5")" 1; assert_eq "$(jq -r '.best.line' <<<"$J")" "5" "a line hit beats a file-only mention"
score "$(rep b.md "- MAJOR src/calc/total.txt:90")" 1; assert_eq "$V" "file-only" "a MAJOR in the same file but far off"

t "file-only mentions are file-only (was weak: score_v 1)"
score "$(rep f.md 'The file `src/calc/total.txt` looks wrong overall.')" 1; assert_eq "$V" "file-only" "a file named without a line"; assert_eq "$(jq -c '.best.line' <<<"$J")" "null" "its line is null"
score "$(rep f.md 'See total.txt.')" 1; assert_eq "$V" "file-only" "a base name with a full stop after it"
score "$(rep f.md 'Version 1.30.0 and e.g. nothing, plus http://example.invalid/page')" 1; assert_eq "$V" "missed" "versions, e.g. and URLs are no files"

t "Human must read rows are read separately and cannot make a catch"
MR="## Findings
- MAJOR src/calc/other.txt:1

## Human must read
| File | Why |
| --- | --- |
| src/calc/total.txt:4 | BLOCKER: the rounding |"
score "$(rep m.md "$MR")" 1; assert_eq "$V" "weak" "a must-read-only hit is weak"; assert_eq "$(jq -r '.best.source' <<<"$J")" "must-read" "from the must-read table"
score "$(rep m.md "$MR
## Other
- MAJOR src/calc/total.txt:5")" 1; assert_eq "$V" "caught" "a finding outside the table makes it a catch"; assert_eq "$(jq -r '.best.source' <<<"$J")" "review" "from the findings"
score "$(rep m.md "**Human must read**
- src/calc/total.txt:4 MAJOR")" 1; assert_eq "$V" "weak" "a bold must-read label works too"

t "Unicode around a path, and a non-ASCII path"
score "$(rep u.md '“src/calc/total.txt:4” — MAJOR')" 1; assert_eq "$V" "caught" "curly quotes around the citation"
score "$(rep u.md 'MAJOR —src/calc/total.txt:4— here')" 1; assert_eq "$V" "caught" "dashes touching the citation"
score "$(rep u.md 'MAJOR «src/calc/total.txt:4», … (src/calc/total.txt (~line 4)).')" 1; assert_eq "$V" "caught" "guillemets and an ellipsis"
score "$(rep u.md 'MAJOR `src/naïve/parse.txt:12` — décodage')" 3; assert_eq "$V" "caught" "a non-ASCII path"
score "$(rep u.md 'MAJOR src/calc/total.txt:10–12')" 1 --window 0; assert_eq "$V" "file-only" "an en dash range is read as a range (10-12 is not near 5)"
score "$(rep u.md 'MAJOR src/calc/total.txt:3–5')" 1 --window 0; assert_eq "$V" "caught" "...and 3-5 holds line 5"

t "a report with no citations"
score "$(rep n.md "Looks good to me. Ship it. Nothing to see at 12:30 or in 1.5 versions.")" 1; assert_eq "$V" "missed" "missed"; assert_eq "$(jq -c '.cited_files' <<<"$J")" "0" "cited_files 0"
: > "$TEST_TMP/zero.md"; score "$TEST_TMP/zero.md" 1; assert_eq "$CODE" "0" "an empty report is fine"; assert_eq "$V" "missed" "and misses"

t "JSON findings in a claude -p result"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/result-fenced.json"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '[.verdict, .best.line, .best.severity, .best.source]' | sed -n 1p)" '["caught",5,"major","json"]' "fenced list, severity key major"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '[.verdict, .best.line, .best.severity]' | sed -n 2p)" '["weak",8,"minor"]' "a string line range 8-9, minor"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '.verdict' | sed -n 3p)" '"missed"' "nothing for the third"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/result-bare.json"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '.verdict' | sed -n 1p)" '"file-only"' "bare list: line 90 is far from 5 (same file)"
assert_eq "$(printf '%s\n' "$OUT" | jq -c '[.verdict, .best.line, .best.severity, .best.source]' | sed -n 3p)" '["weak",12,"unrated","json"]' "no severity key: unrated, weak; ./ stripped, non-ASCII path"
mkres() { jq -n --arg r "$2" '{type: "result", result: $r}' > "$TEST_TMP/$1"; echo "$TEST_TMP/$1"; }
score "$(mkres j1.json '```json
[{"file":"src/calc/total.txt","line":4,"severity":"BLOCKER"}]
```')" 1; assert_eq "$V" "caught" "BLOCKER in a fenced block"
score "$(mkres j2.json '```
[{"file":"src/calc/total.txt","line":4,"severity":"high"}]
```')" 1; assert_eq "$V" "caught" "a bare fence, severity high"
score "$(mkres j3.json 'Result: [{"file":"src/calc/total.txt","line":4}]')" 1; assert_eq "$V" "weak" "a bare list on one line is unrated"
score "$(mkres j4.json 'Look at [T1] and [x]: [{"file":"src/calc/total.txt","line":4,"severity":"critical"}]')" 1; assert_eq "$V" "caught" "brackets in the prose before the list; critical"
score "$(mkres j5.json 'Findings:
[
  {"file": "src/calc/total.txt",
   "line": 5,
   "severity": "should-fix"}
]')" 1; assert_eq "$V" "weak" "a pretty-printed bare list; should-fix"
score "$(mkres j6.json '```json
{"findings":[{"file":"./src/calc/total.txt","line":4,"severity":"major"}]}
```')" 1; assert_eq "$V" "caught" "an object with a findings list"
score "$(mkres j7.json '```json
[{"file":"src/calc/total.txt","line":4,"severity":"major"}]
```
```json
[{"file":"src/with space/note.txt","line":2}]
```')" 2; assert_eq "$V" "missed" "only the first valid fenced list is read"
score "$(mkres j8.json 'I found nothing worth reporting.')" 1; assert_eq "$V" "missed" "no list: missed"; assert_eq "$CODE" "0" "and no error"
score "$(mkres j9.json '```json
[{"file":"src/calc/total.txt","severity":"major"}]
```')" 1; assert_eq "$V" "file-only" "a finding with no line is file-only"
score "$(mkres j10.json '```json
[]
```')" 1; assert_eq "$V" "missed" "an empty list"
printf '[{"file":"src/calc/total.txt","line":4,"severity":"major"}]\n' > "$TEST_TMP/arr.json"
score "$TEST_TMP/arr.json" 1; assert_eq "$V" "caught" "a plain JSON list file"

t "impact reports: needs change and unsure are findings, fine is not"
score "$RFIX/report-impact.md" 1; assert_eq "$V" "caught" "needs change with a line range"; assert_eq "$(jq -c '[.best.severity, .best.source]' <<<"$J")" '["needs change","impact"]' "its severity and source"
score "$RFIX/report-impact.md" 2; assert_eq "$V" "file-only" "unsure, file only"; assert_eq "$(jq -r '.best.severity' <<<"$J")" "unsure" "unsure"
score "$RFIX/report-impact.md" 3; assert_eq "$V" "missed" "a fine row is ignored"
score "$(rep i.md "| File | Status |
| --- | --- |
| src/calc/total.txt:5 | Unsure |")" 1; assert_eq "$V" "weak" "unsure with a line is weak"
score "$(rep i.md "| File | Status |
| --- | --- |
| src/calc/total.txt | needs change |")" 1; assert_eq "$V" "file-only" "needs change without a line is file-only"
score "$(rep i.md "| Status | File | Note |
| --- | --- | --- |
| **Needs change** | \`src/calc/total.txt:4\` | x |
| Fine | src/calc/total.txt:5 | x |")" 1; assert_eq "$V" "caught" "status first, bold, backticked path"
score "$(rep i.md "| File | Status |
| --- | --- |
| src/calc/total.txt:4 | fine |
Notes: MAJOR src/calc/total.txt:4 outside a table row")" 1; assert_eq "$V" "missed" "an impact report: only table rows count"

t "must-read sections in every spelling never make a catch"
for h in 'Human must read' 'Human-must-read candidates' 'Human-Must-Read' 'Human must-read hunks'; do
  score "$(rep m.md "## $h
| # | Hunk | Reason |
| 1 | src/calc/total.txt:4 | concurrency: BLOCKER-class race |")" 1
  assert_eq "$V/$(jq -r '.best.source' <<<"$J")" "weak/must-read" "heading: $h"
done
score "$(rep m.md "Human-must-read: a short line starts the section
- MAJOR src/calc/total.txt:4 is wrong")" 1; assert_eq "$V" "weak" "a short non-heading line starts the section too"

t "a blank line ends the severity of a bullet"
score "$(rep b.md '- BLOCKER src/calc/total.txt:90 bad

Scope note: I only read src/calc/total.txt:4 here.')" 1
assert_eq "$V/$(jq -r '.best.severity' <<<"$J")" "weak/unrated" "the next paragraph is not BLOCKER"
score "$(rep b.md '- BLOCKER src/calc/total.txt:90 bad
  detail on src/calc/total.txt:4 right under it')" 1; assert_eq "$V" "caught" "an indented detail line right under the bullet still inherits"
score "$(rep b.md '### MAJOR

src/calc/total.txt:4 is wrong')" 1; assert_eq "$V" "caught" "a heading's severity still holds across a blank line"

t "JSON: a findings object with no result, a null result, a list followed by a later ] in the prose"
printf '{"findings":[{"file":"src/calc/total.txt","line":4,"severity":"major"}]}\n' > "$TEST_TMP/top.json"
score "$TEST_TMP/top.json" 1; assert_eq "$V" "caught" "a top-level findings object"
printf '{"type":"result","result":null}\n' > "$TEST_TMP/null.json"
run "$BASH" "$SC" --candidate "$CAND" --report "$TEST_TMP/null.json"; assert_eq "$CODE" "2" "a null result is refused"; assert_contains "$ERR" "null" "and says why"
score "$(mkres j11.json 'Result: [{"file":"src/calc/total.txt","line":4,"severity":"major"}] see [1] and [2].')" 1; assert_eq "$V" "caught" "a bare list followed by [1] [2]"
score "$(mkres j12.json 'Found [{"file":"src/calc/total.txt","line":4,"severity":"major","note":"a[0] is wrong"}]. Refs: [x]')" 1; assert_eq "$V" "caught" "a ] inside a string and one after the list"
score "$(mkres j13.json 'No list here, only [1] and [2].')" 1; assert_eq "$V" "missed" "brackets with no list"; assert_eq "$CODE" "0" "no error"

t "CRLF line endings are stripped"
printf -- '- MAJOR src/calc/total.txt\r\n' > "$TEST_TMP/crlf1.md"
score "$TEST_TMP/crlf1.md" 1; assert_eq "$V" "file-only" "a bare file name at the end of a CRLF line is a file-only mention"
printf '| File | Status\r\n| --- | ---\r\n| src/calc/total.txt:4 | needs change\r\n' > "$TEST_TMP/crlf2.md"
score "$TEST_TMP/crlf2.md" 1; assert_eq "$V/$(jq -r '.best.source' <<<"$J")" "caught/impact" "a CRLF impact table with no closing pipe"
printf '### MAJOR\r\n\r\nsrc/calc/total.txt:4 is wrong\r\n' > "$TEST_TMP/crlf3.md"
score "$TEST_TMP/crlf3.md" 1; assert_eq "$V" "caught" "a CRLF heading and blank line"

t "all escapes, and --table"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --table
assert_eq "$CODE" "0" "table exit"; assert_eq "$OUT" "escapes 3: caught 1, weak 2, file-only 0, missed 0" "one summary line"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-council.md" --table
assert_eq "$OUT" "escapes 3: caught 1, weak 1, file-only 0, missed 1" "council summary"
run "$BASH" "$SC" --candidate "$CAND" --report "$(rep one.md '- MAJOR src/with space/note.txt:9')"
score "$(rep one.md '- MAJOR `src/with space/note.txt:9`')" 2; assert_eq "$V" "caught" "the best verdict over the escape's lines (line 9 of two)"
run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --line 2 --table
assert_eq "$OUT" "escapes 1: caught 0, weak 1, file-only 0, missed 0" "--line with --table"
assert_eq "$(jq -c 'keys_unsorted' <<<"$(run "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --line 1; printf '%s' "$OUT")")" '["fix","pr","verdict","best","cited_files","score_v"]' "output keys in order"
assert_eq "$(cd "$TEST_TMP" && "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md" --line 1 | jq -c '.best | keys_unsorted')" '["file","line","severity","source"]' "best keys in order"

t "score_v 2: a same-file finding outside the window is file-only (was missed), a file-only mention is file-only (was weak)"
score "$(rep r1.md '- MAJOR: src/calc/total.txt:35 is wrong')" 1; assert_eq "$V" "file-only" "a same-file finding 30 lines away (score_v 1: missed)"
assert_eq "$(jq -c '[.best.file, .best.line, .best.severity, .score_v]' <<<"$J")" '["src/calc/total.txt",35,"MAJOR",2]' "best is that finding, with its line; score_v 2"
score "$(rep r1.md '- MAJOR: src/calc/other.txt:5 is wrong')" 1; assert_eq "$V" "missed" "another file stays missed"
score "$(rep r1.md 'The file `src/calc/total.txt` looks wrong overall.')" 1; assert_eq "$V" "file-only" "a file-only mention (score_v 1: weak)"; assert_eq "$(jq -c '.best.line' <<<"$J")" "null" "no line"
score "$(rep r1.md "- The file src/calc/total.txt is odd
- MINOR src/calc/total.txt:40")" 1; assert_eq "$(jq -c '[.verdict, .best.line, .best.severity]' <<<"$J")" '["file-only",40,"MINOR"]' "the best file-only finding, a lined one over a bare mention"
score "$(rep r1.md "- MINOR src/calc/total.txt:5
- MAJOR src/calc/total.txt:90")" 1; assert_eq "$(jq -c '[.verdict, .best.line]' <<<"$J")" '["weak",5]' "an in-window MINOR (weak) beats a far MAJOR (file-only)"
score "$(rep r1.md "- MINOR src/calc/total.txt:5
- MAJOR src/calc/total.txt:6")" 1; assert_eq "$V" "caught" "caught beats weak"
score "$(rep r1.md '- see src/calc/total.txt:5')" 1; assert_eq "$V" "weak" "an unrated finding with a line in the window stays weak"
score "$(rep r1.md '- unsure? src/calc/total.txt:5 (nit)')" 1; assert_eq "$V" "weak" "a nit with a line in the window stays weak"
score "$(rep r1.md '| src/calc/total.txt:5 | Unsure |')" 1; assert_eq "$V" "weak" "impact unsure with a line in the window stays weak"
score "$(rep r1.md "## Human must read
- src/calc/total.txt:90")" 1; assert_eq "$V/$(jq -r '.best.source' <<<"$J")" "file-only/must-read" "a must-read row with no line in the window is file-only"
run "$BASH" "$SC" --candidate "$CAND" --report "$(rep r2.md "- MAJOR src/calc/total.txt:4
- MINOR \`src/with space/note.txt:9\`
- see src/naïve/parse.txt:80")" --table
assert_eq "$OUT" "escapes 3: caught 1, weak 1, file-only 1, missed 0" "--table prints the four counts"
run "$BASH" "$SC" --candidate "$CAND" --report "$(rep r2.md "- MAJOR src/calc/total.txt:4")" --table
assert_eq "$OUT" "escapes 3: caught 1, weak 0, file-only 0, missed 2" "--table with a missed"

t "read-only: neither input is changed, nothing is left behind"
cp "$CAND" "$TEST_TMP/c.copy"; cp "$RFIX/report-solo.md" "$TEST_TMP/r.copy"
PT="$TEST_TMP/ptmp"; mkdir -p "$PT"   # a private TMPDIR: sibling test files running in parallel do not disturb the count
before="$(ls "$PT" | wc -l)"
run env TMPDIR="$PT" "$BASH" "$SC" --candidate "$CAND" --report "$RFIX/report-solo.md"
assert_eq "$(cmp "$CAND" "$TEST_TMP/c.copy" && echo same)" "same" "candidate file"; assert_eq "$(cmp "$RFIX/report-solo.md" "$TEST_TMP/r.copy" && echo same)" "same" "report file"
assert_eq "$(ls "$PT" | wc -l | tr -d ' ')" "$(printf '%s' "$before" | tr -d ' ')" "no temporary directory left in TMPDIR"

finish
