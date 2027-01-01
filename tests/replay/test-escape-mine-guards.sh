#!/usr/bin/env bash
# escape-mine.sh guards: no repository-named program runs, redaction shapes, and the rules the first test file does not pin
# (clock-skew guard, blame -w, non-PR merges, hunk-level --exclude, --since and score boundaries, tie-break, fix words,
# renames). Every repository is synthetic (invented names and dates).
. "$(dirname "$0")/helpers.sh"
EM="$RT/escape-mine.sh"
SC="$RT/replay-score.sh"

newrepo() { R="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$R"); cd "$R"; git init -q -b main .; nlines 3 base > base.txt; ci "init"; }
# mine <name> [options]: sets OUT, ERR, CODE from a run; the candidates are in $TEST_TMP/<name>.jsonl
mine() { local n="$1"; shift; run "$BASH" "$EM" --repo "$R" --base main --out "$TEST_TMP/$n.jsonl" ${1+"$@"}; }
cnt() { wc -l < "$TEST_TMP/$1.jsonl" | tr -d ' '; }
# of <name> <fix> <jq>: a field of the candidate with that fix
of() { jq -r --arg f "$2" "select(.fix == \$f) | $3" "$TEST_TMP/$1.jsonl"; }
rep() { awk -v n="$1" -v c="$2" 'BEGIN { for (i = 0; i < n; i++) printf "%s", c; print "" }'; }   # rep <n> <char>
# a one-PR repository: branch <b> adds <file> with 10 lines, merged as PR #<n>
addpr() { git checkout -q -b "$1"; nlines "${4:-10}" "$1" > "$2"; ci "add $2"; git checkout -q main; days 1; merge_pr "$1" "Merge pull request #$3 from o/$1"; }

# ---- 1. no program named by the mined repository runs ----------------------------------------
t "a planted textconv, external diff, gpg.program and fsmonitor never run (and the plants do run when git is used plainly)"
MARKS="$TEST_TMP/marks"; HOOKS="$TEST_TMP/hooks"; mkdir -p "$MARKS" "$HOOKS"
hook() { printf '#!/bin/sh\n: > "%s/%s"\ncat "${1:-/dev/null}" 2>/dev/null\nexit 0\n' "$MARKS" "$1" > "$HOOKS/$1.sh"; chmod +x "$HOOKS/$1.sh"; }
for h in textconv extdiff gpg fsmon gtextconv; do hook "$h"; done
newrepo
addpr f1 x.txt 1
edit x.txt 's/^f1 2$/f1 2 b/'; days 1; ci "fix: x"
printf '*.txt diff=evil\n' > .git/info/attributes
git config diff.evil.textconv "$HOOKS/textconv.sh"; git config diff.evil.command "$HOOKS/extdiff.sh"
# a signed-looking fix commit on top: showSignature would run gpg.program on it
edit x.txt 's/^f1 3$/f1 3 b/'; git add -A
tree="$(git write-tree)"; par="$(head_sha)"; stamp
sc="$(printf 'tree %s\nparent %s\nauthor T <t@example.invalid> %s +0000\ncommitter T <t@example.invalid> %s +0000\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n abc\n -----END PGP SIGNATURE-----\n\nfix: signed\n' "$tree" "$par" "$CLOCK" "$CLOCK" | git hash-object -t commit -w --stdin)"
git update-ref refs/heads/main "$sc"; git reset -q --hard main
git config core.fsmonitor "$HOOKS/fsmon.sh"
git config gpg.program "$HOOKS/gpg.sh"; git config log.showSignature true
# controls: plain git does start them
git blame x.txt >/dev/null 2>&1; git diff HEAD~1 HEAD >/dev/null 2>&1; git log -1 --show-signature >/dev/null 2>&1; git status >/dev/null 2>&1
for h in textconv extdiff gpg fsmon; do [ -e "$MARKS/$h" ] && ok || nok "control: plain git runs the planted $h program"; done
rm -f "$MARKS"/*
mine g1
assert_eq "$CODE" "0" "the mine succeeds"; assert_eq "$(cnt g1)" "2" "both fixes found"
assert_eq "$(ls -A "$MARKS" | tr '\n' ' ')" "" "no planted program ran"
# the user's own global config is no more trusted: a textconv driver there
gc="$TEST_TMP/global.gitconfig"; printf '[diff "evil"]\n\ttextconv = %s\n' "$HOOKS/gtextconv.sh" > "$gc"
git config --unset diff.evil.textconv; git config --unset diff.evil.command; git config --unset core.fsmonitor
rm -f "$MARKS"/*; GIT_CONFIG_GLOBAL="$gc" git blame x.txt >/dev/null 2>&1; [ -e "$MARKS/gtextconv" ] && ok || nok "control: the global driver runs for plain git"
rm -f "$MARKS"/*; GIT_CONFIG_GLOBAL="$gc" mine g2
assert_eq "$CODE" "0" "global-config run succeeds"; assert_eq "$(ls -A "$MARKS" | tr '\n' ' ')" "" "the global config is not read"

# ---- 2. the secret shapes: the miner covers every shape review-lib.sh looks for ----------------
t "redaction: every secret shape in review-lib.sh is in the miner's list (drift fails), plus the wider shapes"
RL="$ROOT/plugins/asdlc/jira/scripts/review-lib.sh"
sed -n '/^asdlc_secret_count()/,/^}/p' "$RL" | grep -o -e "-e '[^']*'" | sed "s/^-e '//; s/'\$//" | LC_ALL=C sort -u > "$TEST_TMP/rl.pats"
sed -n 's/^  | gsub("\(.*\)"; "\[redacted\]")$/\1/p' "$EM" | sed 's/\\\\/\\/g; s/\[A-Za-z0-9_-\]\*$//' | LC_ALL=C sort -u > "$TEST_TMP/em.pats"   # the miner also takes a JWT's signature part
[ "$(wc -l < "$TEST_TMP/rl.pats" | tr -d ' ')" -ge 8 ] && ok || nok "found the review-lib shapes ($(wc -l < "$TEST_TMP/rl.pats" | tr -d ' '))"
[ "$(wc -l < "$TEST_TMP/em.pats" | tr -d ' ')" -ge 8 ] && ok || nok "found the miner shapes"
assert_eq "$(LC_ALL=C comm -23 "$TEST_TMP/rl.pats" "$TEST_TMP/em.pats" | tr '\n' ' ')" "" "no review-lib shape is missing from escape-mine.sh"
newrepo
git checkout -q -b sec
{ printf 'Authorization: Bearer abcdefghijklmnop12345\n'
  printf 'dsn = postgres://dbuser:pa55w0rdx@db.example.invalid/x\n'
  printf 'k1 sk-%s\n' "ant-api03-abcdefghijklmnopqrstuv"
  printf 'k2 sk_%s%s\n' "live_" "abcdefghijklmnop1234"
  printf 'k3 glpat-%s\n' "abcdefghijklmnopqrst12"
  printf 'k4 npm_%s\n' "$(rep 36 n)"
  printf 'k5 AIza%s\n' "$(rep 35 q)"
  printf 'k6 gho_%s\n' "$(rep 36 o)"
  printf 'passwd=hunter22\n'
  printf 'pwd: "p w x"\n'
  printf 'DB_PASS=abc123xyz\n'
  printf 'plain text line\n'; } > src.txt
ci "secrets"; git checkout -q main; days 1; merge_pr sec "Merge pull request #1 from o/sec"
sed 's/$/ changed/' src.txt > src.new; mv src.new src.txt; days 1; ci "fix: all"
mine sec; assert_eq "$CODE" "0" "exit 0"
bodies="abcdefghijklmnop12345 pa55w0rdx ant-api03 live_abcdefghijklmnop1234 glpat-abcdefghijklmnopqrst12 hunter22 abc123xyz"
for b in $bodies; do assert_not_contains "$(jq -r '.blames[].text' "$TEST_TMP/sec.jsonl")" "$b" "gone: $b"; done
assert_not_contains "$(jq -r '.blames[].text' "$TEST_TMP/sec.jsonl")" "p w x" "a quoted password"
assert_not_contains "$(jq -r '.blames[].text' "$TEST_TMP/sec.jsonl")" "$(rep 36 n)" "an npm_ token body"
assert_not_contains "$(jq -r '.blames[].text' "$TEST_TMP/sec.jsonl")" "$(rep 35 q)" "an AIza key body"
assert_not_contains "$(jq -r '.blames[].text' "$TEST_TMP/sec.jsonl")" "$(rep 36 o)" "a gho_ token body"
assert_eq "$(jq -r '[.blames[].text | select(contains("[redacted]"))] | length' "$TEST_TMP/sec.jsonl")" "11" "eleven redacted lines"
assert_eq "$(jq -r '.blames[] | select(.text | test("^plain")) | .text' "$TEST_TMP/sec.jsonl")" "plain text line" "an ordinary line stays"
assert_contains "$(jq -r '.blames[].text' "$TEST_TMP/sec.jsonl")" "postgres://[redacted]@db.example.invalid/x" "a URL keeps its scheme and host"

# ---- 3. the bug key ---------------------------------------------------------------------------
t "the default key shape: two capitals or more, a dash, digits; SHA-256, UTF-8 and the like are not keys"
newrepo; addpr kb k.txt 1 14
kfix() { edit k.txt "$1"; days 1; ci "$2" ${3:+-m "$3"}; eval "$4=$(head_sha)"; }
kfix 's/^kb 1$/kb 1 b/' "fix: SHA-256 digest" "" K1
kfix 's/^kb 2$/kb 2 b/' "fix: UTF-8 decoding" "" K2
kfix 's/^kb 3$/kb 3 b/' "fix: ISO-8601 parse" "" K3
kfix 's/^kb 4$/kb 4 b/' "fix: CVE-2024-1 patch" "" K4
kfix 's/^kb 5$/kb 5 b/' "fix: A-12 single letter" "" K5
kfix 's/^kb 6$/kb 6 b/' "fix: UTF-8 and ABC-123 handling" "" K6
kfix 's/^kb 7$/kb 7 b/' "fix: PRJ2-7 something" "" K7
kfix 's/^kb 8$/kb 8 b/' "fix: handle ab-5 lowercase" "" K8
kfix 's/^kb 9$/kb 9 b/' "$(printf 'fix: K a\tb Z')" "" K9
kfix 's/^kb 10$/kb 10 b/' "fix: broken K" "Z" K10
mine k1; assert_eq "$CODE" "0" "exit"; assert_eq "$(cnt k1)" "10" "ten fixes"
for k in K1 K2 K3 K4 K5 K8; do eval "f=\$$k"; assert_eq "$(of k1 "$f" .key)" "null" "$k: no key"; done
assert_eq "$(of k1 "$K6" .key)" "ABC-123" "the first real key after a UTF-8"
assert_eq "$(of k1 "$K7" .key)" "PRJ2-7" "capitals and a digit before the dash"
mine k2 --key-re 'SHA-[0-9]+'; assert_eq "$(of k2 "$K1" .key)" "SHA-256" "an own --key-re has no deny list"
mine k3 --key-re 'K[^Z]*Z'; assert_eq "$CODE" "0" "a key with a tab or newline: exit 0"
assert_eq "$(of k3 "$K9" .key)" "null" "a key holding a tab is dropped"
assert_eq "$(of k3 "$K10" .key)" "null" "a key holding a newline is dropped"
assert_eq "$(cnt k3)" "10" "no row was shifted or lost"

# ---- 4. mutation survivors --------------------------------------------------------------------
t "a fix that reached the base before its PR (clock skew) is no candidate; gap is never negative"
newrepo
addpr s1 s1.txt 1; days 10; addpr s2 s2.txt 2
days -5; edit s2.txt 's/^s2 2$/s2 2 b/'; ci "fix: s2 early"; FS2="$(head_sha)"
days 8; edit s1.txt 's/^s1 2$/s1 2 b/'; ci "fix: s1"; FS1="$(head_sha)"
mine sk; assert_eq "$CODE" "0" "exit"; assert_eq "$(cnt sk)" "1" "only the ordered pair"
assert_eq "$(of sk "$FS1" .pr)" "1" "the ordered one"; assert_eq "$(of sk "$FS2" .pr)" "" "the skewed one is dropped"

t "blame -w: a whitespace-only reindent keeps the line with its PR"
newrepo; addpr w1 w.txt 1
sed 's/^/    /' w.txt > w.new; mv w.new w.txt; days 1; ci "Reindent"
edit w.txt 's/^    w1 2$/    w1 2 b/'; days 1; ci "fix: w"; FW="$(head_sha)"
mine w; assert_eq "$(cnt w)" "1" "a candidate"; assert_eq "$(of w "$FW" .pr)" "1" "blamed on the PR, not the reindent"

t "non-PR merges and direct commits are not PRs"
newrepo
git checkout -q -b side; nlines 4 side > side.txt; ci "side work"; git checkout -q main; days 1; merge_pr side "Merge branch 'side'"
nlines 4 dir > dir.txt; days 1; ci "direct work"
addpr p1 p.txt 5
edit side.txt 's/^side 2$/side 2 b/'; days 1; ci "fix: side"; FSD="$(head_sha)"
edit dir.txt 's/^dir 2$/dir 2 b/'; days 1; ci "fix: dir"; FDR="$(head_sha)"
edit p.txt 's/^p1 2$/p1 2 b/'; days 1; ci "fix: p"; FPR="$(head_sha)"
mine np; assert_eq "$(cnt np)" "1" "only the PR's line"
assert_eq "$(of np "$FPR" .pr)" "5" "PR #5"

t "--exclude applies to hunks too: one fix editing an included and an excluded file blames only the included one"
newrepo; git checkout -q -b hx; mkdir src; nlines 5 ha > src/a.txt; nlines 5 hs > src/skip.txt; ci "add both"
git checkout -q main; days 1; merge_pr hx "Merge pull request #1 from o/hx"
edit src/a.txt 's/^ha 2$/ha 2 b/'; edit src/skip.txt 's/^hs 2$/hs 2 b/'; days 1; ci "fix: both"; FH="$(head_sha)"
mine hx; assert_eq "$(of hx "$FH" '[.blames[].file] | join(",")')" "src/a.txt,src/skip.txt" "by default both are blamed"
mine hx --exclude 'skip\.txt$'; assert_eq "$(of hx "$FH" '[.blames[].file] | join(",")')" "src/a.txt" "the excluded file's hunk is not blamed"

t "--since: a fix at exactly midnight UTC is in, one second before is out"
CLOCK=1699900000; newrepo
addpr sn x.txt 1
CLOCK=1700006339; edit x.txt 's/^sn 1$/sn 1 b/'; ci "fix: before"; FB="$(head_sha)"   # 1700006399 = 2023-11-14 23:59:59 UTC
CLOCK=1700006340; edit x.txt 's/^sn 2$/sn 2 b/'; ci "fix: at"; FA="$(head_sha)"       # 1700006400 = 2023-11-15 00:00:00 UTC
assert_eq "$(git log -1 --format=%ct "$FB")/$(git log -1 --format=%ct "$FA")" "1700006399/1700006400" "the synthetic times"
mine sn0; assert_eq "$(cnt sn0)" "2" "both without --since"
mine sn1 --since 2023-11-15; assert_eq "$(cnt sn1)" "1" "--since the day of the later one"; assert_eq "$(of sn1 "$FA" .fix_time)" "1700006400" "the one at midnight is kept"
mine sn2 --since 2023-11-16; assert_eq "$(cnt sn2)" "0" "--since the next day drops it"
mine sn3 --since 2023-11-14; assert_eq "$(cnt sn3)" "2" "--since the day before keeps both"

t "score boundaries: gap 14/15 and 30/31 days, fix size 20/22 and 60/62 lines, and the tie-break by fix sha"
newrepo
bpair() { addpr "bp$1" "f$1.txt" "$1" 40; days "$2"; edit "f$1.txt" "1,${3}s/\$/ x/"; ci "fix: f$1"; eval "FX$1=$(head_sha)"; }
bpair 1 14 10; bpair 2 15 10; bpair 3 30 10; bpair 4 31 10; bpair 5 1 11; bpair 6 1 30; bpair 7 1 31
for i in 8 9 10 11 12 13; do bpair "$i" 1 2; done
mine bp; assert_eq "$CODE" "0" "exit"; assert_eq "$(cnt bp)" "13" "thirteen pairs"
sc() { eval "of bp \$FX$1 .score"; }
assert_eq "$(sc 1)" "75" "gap 14 (15 points), 20 fix lines (20 points), 5+ blames (40)"
assert_eq "$(sc 2)" "65" "gap 15: 5 points"
assert_eq "$(sc 3)" "65" "gap 30: 5 points"
assert_eq "$(sc 4)" "60" "gap 31: none"
assert_eq "$(sc 5)" "65" "22 fix lines: 10 points"
assert_eq "$(sc 6)" "65" "60 fix lines: 10 points"
assert_eq "$(sc 7)" "55" "62 fix lines: none"
assert_eq "$(sc 8)" "51" "2 blames (16), 4 lines (20), gap 1 (15)"
jq -r 'select(.score == 51) | .fix' "$TEST_TMP/bp.jsonl" > "$TEST_TMP/tie.got"; LC_ALL=C sort "$TEST_TMP/tie.got" > "$TEST_TMP/tie.want"
assert_eq "$(wc -l < "$TEST_TMP/tie.got" | tr -d ' ')" "6" "six tied candidates"
assert_eq "$(cmp "$TEST_TMP/tie.got" "$TEST_TMP/tie.want" && echo same)" "same" "equal score and gap: ordered by fix sha"

t "the default fix words: whole words only"
newrepo; addpr fw f.txt 1 24
n=0
fx() { n=$((n + 1)); edit f.txt "s/^fw $n\$/fw $n b/"; days 1; ci "$1"; eval "G$n=$(head_sha)"; }
fx "prefix the names"; fx "fixture refresh"; fx "debug output"; fx "bugs list"; fx "affixed label"; fx "suffixed rows"
fx "Fixes crash"; fx "fix"; fx "hotfix: x"; fx "Regression in y"; fx "(bugfix)"; fx "a bug-fix"; fx "fixed it"
mine fw; assert_eq "$CODE" "0" "exit"; assert_eq "$(cnt fw)" "7" "the seven word matches, none of the six look-alikes"
for i in 1 2 3 4 5 6; do eval "g=\$G$i"; assert_eq "$(of fw "$g" .pr)" "" "look-alike $i is not a fix"; done
for i in 7 8 9 10 11 12 13; do eval "g=\$G$i"; assert_eq "$(of fw "$g" .pr)" "1" "word match $i"; done

t "a pure insertion hunk next to a changed line does not lose the blame"
newrepo; addpr ins i.txt 1 12
edit i.txt 's/^ins 2$/ins 2 b/'; awk '{ print } NR == 8 { print "inserted" }' i.txt > i.new; mv i.new i.txt; days 1; ci "fix: ins"; FI="$(head_sha)"
mine ins; assert_eq "$(of ins "$FI" '[.blames[].line] | join(",")')" "2" "the changed line only"

t "renames in the fix: -M keeps a rename-and-edit to the edited line; {a => b} paths are read for --exclude"
newrepo; git config diff.renames false; mkdir src lib; git checkout -q -b rn; nlines 10 old > src/old.txt; nlines 10 mv > src/mv.txt; ci "add"
git checkout -q main; days 1; merge_pr rn "Merge pull request #1 from o/rn"
git mv src/old.txt src/new.txt; edit src/new.txt 's/^old 3$/old 3 b/'; days 1; ci "fix: rename and edit"; FR1="$(head_sha)"
git mv src/mv.txt lib/mv.txt; edit lib/mv.txt 's/^mv 4$/mv 4 b/'; days 1; ci "fix: move and edit"; FR2="$(head_sha)"
mine rn; assert_eq "$(cnt rn)" "2" "both fixes"
assert_eq "$(of rn "$FR1" '[.blames[] | "\(.file):\(.line)"] | join(",")')" "src/old.txt:3" "one blamed line, at the old path"
assert_eq "$(of rn "$FR1" .fix_lines)/$(of rn "$FR2" .fix_lines)" "2/2" "the fix size is the edit, not the whole file"
assert_eq "$(of rn "$FR2" '[.blames[] | "\(.file):\(.line)"] | join(",")')" "src/mv.txt:4" "a move to another directory"
mine rn1 --exclude 'new\.txt$'; assert_eq "$(of rn1 "$FR1" .fix)" "" "src/{old.txt => new.txt}: excluded by its new name"; assert_eq "$(of rn1 "$FR2" .fix)" "$FR2" "the other stays"
mine rn2 --exclude '^lib/'; assert_eq "$(of rn2 "$FR2" .fix)" "" "{src => lib}/mv.txt: excluded by its new directory"; assert_eq "$(of rn2 "$FR1" .fix)" "$FR1" "the other stays"

t "a file renamed between the PR head and the fix keeps its head coordinates, and the scorer reads the miner's output"
newrepo; git config diff.renames false; addpr hr a.txt 1 10
git mv a.txt b.txt; days 1; ci "Rename a to b"
{ nlines 3 top; cat b.txt; } > b.new; mv b.new b.txt; days 1; ci "Prepend"
edit b.txt 's/^hr 4$/hr 4 b/'; days 1; ci "fix: hr"; FHR="$(head_sha)"
mine hr; assert_eq "$CODE" "0" "exit"
assert_eq "$(of hr "$FHR" '.blames[0] | "\(.file) \(.line) \(.head_file) \(.head_line)"')" "b.txt 7 a.txt 4" "the head coordinates follow the rename"
assert_eq "$(of hr "$FHR" '[.v, (keys_unsorted | last)] | join(",")')" "1,v" "schema version 1, last key"
printf -- '- MAJOR a.txt:4 off by one\n' > "$TEST_TMP/hr.md"
run "$BASH" "$SC" --candidate "$TEST_TMP/hr.jsonl" --report "$TEST_TMP/hr.md"
assert_eq "$CODE" "0" "round trip: exit"; assert_eq "$(jq -c '[.verdict, .best.file, .best.line]' <<<"$OUT")" '["caught","a.txt",4]' "a report of the PR's own coordinates catches it"
printf -- '- MAJOR b.txt:7 off by one\n' > "$TEST_TMP/hr2.md"
run "$BASH" "$SC" --candidate "$TEST_TMP/hr.jsonl" --report "$TEST_TMP/hr2.md" --table
assert_eq "$OUT" "escapes 1: caught 0, weak 0, file-only 0, missed 1" "a citation of the later path is not what the review saw"

# ---- 5. the output location --------------------------------------------------------------------
t "a pre-existing wider directory is closed to 0700; the output goes through a unique temp file that does not stay"
newrepo; addpr o o.txt 1; edit o.txt 's/^o 2$/o 2 b/'; days 1; ci "fix: o"
SLUG="$( . "$ROOT/plugins/asdlc/scripts/ledger-lib.sh"; asdlc_ledger_slug )"
H3="$TEST_TMP/home3"; mkdir -p "$H3/$SLUG"; chmod 755 "$H3"; chmod 775 "$H3/$SLUG"
ASDLC_REPLAY_HOME="$H3" run "$BASH" "$EM" --repo "$R" --base main
assert_eq "$CODE" "0" "exit"
assert_eq "$(ls -ld "$H3" | cut -c1-10)/$(ls -ld "$H3/$SLUG" | cut -c1-10)" "drwx------/drwx------" "both 0700 now"
assert_eq "$(ls -A "$H3/$SLUG")" "candidates.jsonl" "only the output file is left (no temp file)"
assert_eq "$(ls -l "$H3/$SLUG/candidates.jsonl" | cut -c1-10)" "-rw-------" "0600"
OD="$TEST_TMP/outdir"; mkdir -p "$OD"; ln -s "$TEST_TMP/victim" "$OD/cand.jsonl.tmp.1"
run "$BASH" "$EM" --repo "$R" --base main --out "$OD/cand.jsonl"
assert_eq "$CODE" "0" "--out exit"; assert_eq "$(ls -A "$OD" | tr '\n' ' ')" "cand.jsonl cand.jsonl.tmp.1 " "no stray temp file"
assert_eq "$(ls "$TEST_TMP/victim" 2>/dev/null)" "" "nothing written through a planted link"

finish
