#!/usr/bin/env bash
# escape-mine.sh: comment-only fixes (fix_kind), and the "maybe broken later" hints (touched_after, later_in_file, fix_siblings).
# Every repository is synthetic (invented names and dates).
. "$(dirname "$0")/helpers.sh"
EM="$RT/escape-mine.sh"

newrepo() { R="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$R"); cd "$R"; git init -q -b main .; nlines 10 base > m.txt; ci "init"; }
mine() { local n="$1"; shift; run "$BASH" "$EM" --repo "$R" --base main --out "$TEST_TMP/$n.jsonl" ${1+"$@"}; }
cnt() { wc -l < "$TEST_TMP/$1.jsonl" | tr -d ' '; }
of() { jq -r --arg f "$2" "select(.fix == \$f) | $3" "$TEST_TMP/$1.jsonl"; }
# pr <n> <file> <content>: a branch adds <file> with <content> (a shell string, printf %b), merged as PR #<n>
pr() { git checkout -q -b "b$1"; mkdir -p "$(dirname "$2")"; printf '%b' "$3" > "$2"; ci "add $2"; git checkout -q main; days 1; merge_pr "b$1" "Merge pull request #$1 from o/b$1"; }
fixc() { days 1; ci "fix: $1"; head_sha; }   # commit what is staged or changed as a fix; prints the sha

# ---- 1. each comment syntax: a fix that only rewrites a comment line is dropped -------------------
t "a comment-only fix is dropped by default and kept with --keep-comment-only, for every comment syntax in the table"
newrepo
N=0; FIXES=""
syn() {  # <ext> <comment line>: the PR adds code, the comment, code; the fix rewrites the comment
  N=$((N + 1)); pr "$N" "src/f$N.$1" "code1\n$2\ncode3\n"
  sed "s/note 2/note 2b/" "src/f$N.$1" > "src/f$N.tmp" && mv "src/f$N.tmp" "src/f$N.$1"; FIXES="$FIXES $(fixc "$1 comment")"
}
for e in py sh rb yaml yml toml conf PY; do syn "$e" "# note 2"; done
for e in js ts jsx tsx java kt go c cpp cs swift scss css; do syn "$e" "// note 2"; done
syn js "/* note 2 */"; syn css "/* note 2 */"
for e in sql lua; do syn "$e" "-- note 2"; done
for e in html xml md; do syn "$e" "<!-- note 2 -->"; done
mine c1 --exclude ''
assert_eq "$CODE" "0" "exit ($ERR)"; assert_contains "$OUT" "candidates: 0" "none kept"; assert_contains "$OUT" "dropped comment-only: $N" "all $N counted as dropped"
mine c2 --exclude '' --keep-comment-only
assert_contains "$OUT" "candidates: $N" "all kept with the flag"
assert_eq "$(jq -s '[.[].fix_kind] | unique | join(",")' "$TEST_TMP/c2.jsonl")" '"comment-only"' "every one says comment-only"
assert_eq "$(jq -c 'keys_unsorted' "$TEST_TMP/c2.jsonl" | sort -u)" '["pr","pr_merge","pr_time","pr_files","pr_lines","key","fix","fix_time","fix_lines","gap_days","blames","fix_kind","touched_after","later_in_file","fix_siblings","score","v"]' "new keys in schema order, before score and v"

# ---- 2. code stays code ---------------------------------------------------------------------------
t "a mixed fix, code lines in the look-alike syntaxes, an unlisted extension: all stay code"
newrepo
pr 1 src/a.js 'code1\n// note 2\ncode3\n'
pr 2 src/p.go 'package p\n*p = x\ncode3\n'
pr 3 src/p.c 'int a;\n*p = x;\ncode3\n'
pr 4 src/s.css 'a { x: 1 }\n* { margin: 0 }\nb { y: 2 }\n'
pr 5 src/q.py 'import os\nq = """\n# SELECT a\nFROM t\n"""\nx = 2\n'
pr 6 src/n.pl 'code1\n# note 2\ncode3\n'
pr 7 Makefile 'all:\n# note 2\n\techo hi\n'
pr 8 src/t.sh 'code1\nx=1  # note 2\ncode3\n'
pr 9 src/b.js 'code1\n/* start\ninterior without star\ninterior two\n*/\ncode2\n'
pr 10 src/q2.py 'q = """\nSELECT note2\nFROM t\n"""\n'
# 1 mixed: the comment and a code line change
sed 's/note 2/note 2b/; s/^code3$/code3b/' src/a.js > src/a.tmp && mv src/a.tmp src/a.js; F1="$(fixc mixed)"
sed 's/^\*p = x$/*p = y/' src/p.go > src/p.tmp && mv src/p.tmp src/p.go; F2="$(fixc go-star)"
sed 's/^\*p = x;$/*p = y;/' src/p.c > src/p.tmp && mv src/p.tmp src/p.c; F3="$(fixc c-star)"
sed 's/^\* { margin: 0 }$/* { margin: 1 }/' src/s.css > src/s.tmp && mv src/s.tmp src/s.css; F4="$(fixc css-star)"
sed 's/^# SELECT a$/# SELECT b/' src/q.py > src/q.tmp && mv src/q.tmp src/q.py; F5="$(fixc py-string-hash)"
sed 's/note 2/note 2b/' src/n.pl > src/n.tmp && mv src/n.tmp src/n.pl; F6="$(fixc unlisted-ext)"
sed 's/note 2/note 2b/' Makefile > Makefile.tmp && mv Makefile.tmp Makefile; F7="$(fixc no-extension)"
sed 's/note 2/note 2b/' src/t.sh > src/t.tmp && mv src/t.tmp src/t.sh; F8="$(fixc trailing-comment)"
sed 's/interior without star/interior changed/' src/b.js > src/b.tmp && mv src/b.tmp src/b.js; F9="$(fixc block-interior)"
sed 's/SELECT note2/SELECT note3/' src/q2.py > src/q2.tmp && mv src/q2.tmp src/q2.py; F10="$(fixc sql-string)"
mine k1 --exclude ''
assert_eq "$CODE" "0" "exit ($ERR)"
for pair in "$F1:code" "$F2:code" "$F3:code" "$F4:code" "$F5:code" "$F6:code" "$F7:code" "$F8:code" "$F10:code"; do
  assert_eq "$(of k1 "${pair%%:*}" .fix_kind)" "${pair##*:}" "kept as code: $(git log -1 --format=%s "${pair%%:*}")"
done
assert_eq "$(of k1 "$F9" .fix_kind)" "" "a block-comment interior line without a star is a comment: dropped"
assert_contains "$OUT" "dropped comment-only: 1" "only that one"

# ---- 3. docstrings --------------------------------------------------------------------------------
t "Python docstrings are read from the file: a docstring-only fix is dropped, a SQL string is code"
newrepo
pr 1 src/d.py '"""module doc"""\nimport os\n\ndef f(a,\n      b):\n    """doc one\n    doc two\n    """\n    return a\n\nclass K:\n\n    # a comment\n    """class doc"""\n    x = 1\n\nz = """\nnot a doc\n"""\n'
sed 's/^"""module doc"""$/"""module doc v2"""/; s/^    doc two$/    doc two v2/; s/^    """class doc"""$/    """class doc v2"""/' src/d.py > src/d.tmp && mv src/d.tmp src/d.py; FD="$(fixc docstrings)"
mine d1 --exclude ''
assert_contains "$OUT" "candidates: 0" "module, multi-line (multi-line signature) and class docstrings: comment-only"
assert_contains "$OUT" "dropped comment-only: 1" "counted"
git reset -q --hard "$FD"
sed 's/^not a doc$/not a doc v2/' src/d.py > src/d.tmp && mv src/d.tmp src/d.py; FS="$(fixc sql-string)"
mine d2 --exclude ''
assert_eq "$(of d2 "$FS" .fix_kind)" "code" "a change inside a multi-line string assigned to a variable stays code"
git reset -q --hard "$FD"
sed 's/^    return a$/    return b/' src/d.py > src/d.tmp && mv src/d.tmp src/d.py; FR="$(fixc ret)"
mine d3 --exclude ''
assert_eq "$(of d3 "$FR" .fix_kind)" "code" "a plain code line"

# ---- 4. whole fix vs the pair's own hunks, trivial hunks -----------------------------------------
t "a fix that rewrites the PR's comment and changes code elsewhere is kept as comment-blames, minus 15"
newrepo
pr 1 src/a.js 'code1\n// note 2\ncode3\n'
sed 's/note 2/note 2b/' src/a.js > src/a.tmp && mv src/a.tmp src/a.js; printf 'extra code\n' >> src/a.js; FM="$(fixc "comment and code")"
mine m1
assert_contains "$OUT" "candidates: 1" "kept"; assert_eq "$(of m1 "$FM" .fix_kind)" "comment-blames" "comment-blames"
assert_eq "$(of m1 "$FM" .score)" "$((8 + 20 + 15 - 15))" "score 8 (1 blame) + 20 (small fix) + 15 (quick) - 15"
assert_eq "$(of m1 "$FM" '[.touched_after, .later_in_file, .fix_siblings] | join(",")')" "0,0,0" "no hints"

t "trivial hunks: a blank-line-only fix is dropped; a whitespace-only change to a line with text is code (whitespace can be meaning)"
newrepo
pr 1 src/w.js 'a  =  1\ncode2\n\ncode4\n'
sed 's/^a  =  1$/a = 1/' src/w.js > src/w.tmp && mv src/w.tmp src/w.js; FW="$(fixc whitespace)"
mine w1; assert_contains "$OUT" "candidates: 1" "a whitespace-only fix is kept"; assert_eq "$(of w1 "$FW" .fix_kind)" "code" "as code"
git reset -q --hard "$FW"~1; sed '3d' src/w.js > src/w.tmp && mv src/w.tmp src/w.js; FB="$(fixc blank)"
mine w2; assert_contains "$OUT" "candidates: 0" "a blank-line-only fix is dropped"
newrepo
pr 1 src/w.py 'if x:\n    y = 1\n    z = 2\n'
sed 's/^    y = 1$/  y = 1/' src/w.py > src/w.tmp && mv src/w.tmp src/w.py; FP="$(fixc reindent)"
mine w3; assert_eq "$(of w3 "$FP" .fix_kind)" "code" "whitespace is syntax in Python"
newrepo
pr 1 src/w.sh 'if [ -z $x ]; then\n  y=1\nfi\n'
sed 's/\[ -z/[-z/' src/w.sh > src/w.tmp && mv src/w.tmp src/w.sh; FH="$(fixc sh-space)"
mine w4; assert_eq "$(of w4 "$FH" .fix_kind)" "code" "whitespace is meaning in sh too"

# ---- 5. touched_after, later_in_file, fix_siblings ------------------------------------------------
t "touched_after: a later PR next to the blamed line, outside the window, before the PR; 2 commits in the later PR count once"
newrepo
# the PR edits line 5 of m.txt (older lines around it came before the PR)
git checkout -q -b pr1; edit m.txt 's/^base 5$/base 5 pr/'; ci "edit 5"; git checkout -q main; days 1; merge_pr pr1 "Merge pull request #1 from o/pr1"
git checkout -q -b pr2; edit m.txt 's/^base 6$/base 6 later/'; ci "edit 6"; edit m.txt 's/^base 7$/base 7 later/'; ci "edit 7"
git checkout -q main; days 1; merge_pr pr2 "Merge pull request #2 from o/pr2"
edit m.txt 's/^base 5 pr$/base 5 fixed/'; F1="$(fixc five)"
mine t1
assert_eq "$(of t1 "$F1" '[.touched_after, .later_in_file] | join(",")')" "1,1" "two commits of one later merge, next to the line: touched_after 1, later_in_file 1"
assert_eq "$(of t1 "$F1" .score)" "$((8 + 20 + 15 - 10 - 10))" "-10 for each signal present, not per count"
# a later PR outside the window: later_in_file only
newrepo
git checkout -q -b pr1; edit m.txt 's/^base 5$/base 5 pr/'; ci "edit 5"; git checkout -q main; days 1; merge_pr pr1 "Merge pull request #1 from o/pr1"
git checkout -q -b pr2; edit m.txt 's/^base 9$/base 9 later/'; ci "edit 9"; git checkout -q main; days 1; merge_pr pr2 "Merge pull request #2 from o/pr2"
edit m.txt 's/^base 5 pr$/base 5 fixed/'; F2="$(fixc five)"
mine t2; assert_eq "$(of t2 "$F2" '[.touched_after, .later_in_file] | join(",")')" "0,1" "outside the window (4 lines away): touched_after 0, later_in_file 1"
mine t2w --touch-window 4; assert_eq "$(of t2w "$F2" .touched_after)" "1" "--touch-window 4 reaches it"
mine t2z --touch-window 0; assert_eq "$(of t2z "$F2" .touched_after)" "0" "--touch-window 0: the blamed line only"
run "$BASH" "$EM" --repo "$R" --base main --touch-window x --out "$TEST_TMP/bad.jsonl"; assert_eq "$CODE" "2" "a non-number window"
# a commit before the PR's merge that wrote the neighbour: 0, 0
newrepo
edit m.txt 's/^base 6$/base 6 early/'; days 1; ci "early edit 6"
git checkout -q -b pr1; edit m.txt 's/^base 5$/base 5 pr/'; ci "edit 5"; git checkout -q main; days 1; merge_pr pr1 "Merge pull request #1 from o/pr1"
edit m.txt 's/^base 5 pr$/base 5 fixed/'; F3="$(fixc five)"
mine t3; assert_eq "$(of t3 "$F3" '[.touched_after, .later_in_file, .fix_siblings] | join(",")')" "0,0,0" "a neighbour written before the PR's merge does not count"
assert_eq "$(of t3 "$F3" .score)" "$((8 + 20 + 15))" "no penalty"

t "window clamped at the first and last line of the file; the score floors at 0"
newrepo
git checkout -q -b pr1; edit m.txt 's/^base 1$/base 1 pr/; s/^base 10$/base 10 pr/'; ci "edit ends"; git checkout -q main; days 1; merge_pr pr1 "Merge pull request #1 from o/pr1"
git checkout -q -b pr2; edit m.txt 's/^base 3$/base 3 later/; s/^base 8$/base 8 later/'; ci "edit 3 and 8"; git checkout -q main; days 1; merge_pr pr2 "Merge pull request #2 from o/pr2"
edit m.txt 's/^base 1 pr$/base 1 fixed/'; F4="$(fixc first)"
edit m.txt 's/^base 10 pr$/base 10 fixed/'; F5="$(fixc last)"
mine t4
assert_eq "$CODE" "0" "exit ($ERR)"; assert_eq "$(cnt t4)" "2" "both mined"
assert_eq "$(of t4 "$F4" .touched_after)/$(of t4 "$F5" .touched_after)" "1/1" "line 1 and the last line (ranges clamped to 1..N): the later PR is seen at +2 and -2"
newrepo
pr 1 src/a.js 'code1\n// note 2\ncode3\n'
git checkout -q -b pr2; printf 'more\n' >> src/a.js; ci "append"; git checkout -q main; days 1; merge_pr pr2 "Merge pull request #2 from o/pr2"
days 40
sed 's/note 2/note 2b/' src/a.js > src/a.tmp && mv src/a.tmp src/a.js; nlines 61 extra >> src/a.js; FF="$(fixc floor)"
mine f1
assert_eq "$(of f1 "$FF" '[.fix_kind, .touched_after, .later_in_file, .fix_lines, .gap_days > 30] | join(",")')" "comment-blames,1,1,63,true" "every signal set on a large, slow fix"
assert_eq "$(of f1 "$FF" .score)" "0" "8 - 15 - 10 - 10 is clamped to 0"

t "fix_siblings: another mined fix in the fix's own merge touching the same file; a fix in its own merge does not count as later"
newrepo
pr 1 src/s.js 'code1\ncode2\ncode3\ncode4\n'
git checkout -q -b fixes; edit src/s.js 's/^code2$/code2a/'; days 1; ci "fix: a"; FA="$(head_sha)"; edit src/s.js 's/^code3$/code3a/'; ci "fix: b"; FB2="$(head_sha)"
git checkout -q main; days 1; merge_pr fixes "Merge pull request #2 from o/fixes"
mine s1
assert_eq "$(cnt s1)" "2" "both fixes mined"
assert_eq "$(of s1 "$FA" .fix_siblings)/$(of s1 "$FB2" .fix_siblings)" "1/1" "each has one sibling"
assert_eq "$(of s1 "$FA" '[.touched_after, .later_in_file] | join(",")')/$(of s1 "$FB2" '[.touched_after, .later_in_file] | join(",")')" "0,0/0,0" "the fix's own merge is not 'later'"

# ---- 6. strings that hold an opener never open a comment; a real block still does ----------------
t "a /* or // inside a string, regex or template does not swallow the code below it; a line-start block comment still counts"
newrepo
pr 1 src/g.js 'const a = 1;\nconst g = glob("src/*.js");\nfoo();\nbar();\n'
pr 2 src/r.js 'app.get("/api/*", h);\nfoo();\nbar();\n'
pr 3 src/t.js 'const u = `a // b /* c`;\nfoo();\nbar();\n'
pr 4 src/x.js 'const re = /a\\/*b/;\nfoo();\nbar();\n'
pr 5 src/b.js 'code1\n/* start\ninterior\n*/\ncode2\n'
pr 6 src/h.html '<p class="x"><!-- not closed\n<b>text</b>\n'
for n in g r t x; do sed 's/^foo();$/foo2();/' "src/$n.js" > "src/$n.tmp" && mv "src/$n.tmp" "src/$n.js"; eval "F$n=\"\$(fixc \"code after \$n\")\""; done
sed 's/^interior$/interior v2/' src/b.js > src/b.tmp && mv src/b.tmp src/b.js; FBL="$(fixc block)"
sed 's/<b>text<\/b>/<i>text<\/i>/' src/h.html > src/h.tmp && mv src/h.tmp src/h.html; FHT="$(fixc html-code)"
mine s1 --exclude ''
assert_eq "$CODE" "0" "exit ($ERR)"
for pair in "$Fg:glob" "$Fr:route" "$Ft:template" "$Fx:regex" "$FHT:html inline opener"; do
  assert_eq "$(of s1 "${pair%%:*}" .fix_kind)" "code" "kept as code: ${pair##*:}"
done
assert_eq "$(of s1 "$FBL" .fix_kind)" "" "a real line-start block comment: the edit inside it is dropped"
assert_contains "$OUT" "dropped comment-only: 1" "only the real block"

# ---- 7. Python docstring prefixes, async def, the pair-level trivial rule ------------------------
t "Python docstrings with r/u/b/f prefixes and in an async def are docstrings"
newrepo
pr 1 src/p.py 'def f1():\n    r"""raw doc"""\n    return 1\n\ndef f2():\n    u"""uni doc"""\n    return 2\n\ndef f3():\n    b"""byte doc"""\n    return 3\n\ndef f4():\n    f"""fmt doc"""\n    return 4\n\ndef f5():\n    Rb"""rb doc"""\n    return 5\n'
sed 's/ doc"""/ doc v2"""/' src/p.py > src/p.tmp && mv src/p.tmp src/p.py; fixc prefixes >/dev/null
mine y1; assert_contains "$OUT" "candidates: 0" "every prefixed docstring edit is comment-only"; assert_contains "$OUT" "dropped comment-only: 1" "counted"
newrepo
pr 1 src/q.py 'async def g():\n    """async doc"""\n    return 2\n'
sed 's/async doc/async doc v2/' src/q.py > src/q.tmp && mv src/q.tmp src/q.py; fixc async >/dev/null
mine y2; assert_contains "$OUT" "dropped comment-only: 1" "an async def docstring edit is dropped"

t "a blank-line-only hunk behind the blames counts as non-code for comment-blames"
newrepo
pr 1 src/e.js 'code1\n\ncode3\n'
sed '2d' src/e.js > src/e.tmp && mv src/e.tmp src/e.js; edit m.txt 's/^base 5$/base 5 fixed/'; FE="$(fixc "blank line and code elsewhere")"
mine e1; assert_eq "$(of e1 "$FE" .fix_kind)" "comment-blames" "the only blamed hunk is blank: comment-blames, not code"

# ---- 8. a fix branch forked before a later merge --------------------------------------------------
t "later_in_file sees a merge that landed after the fix branch forked; touched_after sees only history reachable from the fix's parent (documented)"
newrepo
git checkout -q -b pr1; edit m.txt 's/^base 5$/base 5 pr/'; ci "edit 5"; git checkout -q main; days 1; merge_pr pr1 "Merge pull request #1 from o/pr1"
git checkout -q -b fixb; edit m.txt 's/^base 5 pr$/base 5 fixed/'; days 1; ci "fix: five"; FK="$(head_sha)"
git checkout -q main; days 1; git checkout -q -b pr2; edit m.txt 's/^base 8$/base 8 later/'; ci "edit 8"; git checkout -q main; days 1; merge_pr pr2 "Merge pull request #2 from o/pr2"
days 1; merge_pr fixb "Merge pull request #3 from o/fixb"
mine k2; assert_eq "$CODE" "0" "exit ($ERR)"
assert_eq "$(of k2 "$FK" .later_in_file)" "1" "later_in_file counts PR #2, which merged before the merge that brought the fix (exact)"
assert_eq "$(of k2 "$FK" .touched_after)" "0" "touched_after is blind to it: the window blame is taken at the fix's parent (documented limit)"

# ---- 9. a scan failure, a binary file -------------------------------------------------------------
t "a failed comment scan keeps the pair as fix_kind unknown, with no score change and one warning"
newrepo
pr 1 src/a.js 'code1\n// note 2\ncode3\n'
sed 's/note 2/note 2b/' src/a.js > src/a.tmp && mv src/a.tmp src/a.js; FU="$(fixc comment)"
SHIM="$TEST_TMP/shim"; mkdir -p "$SHIM"; REALAWK="$(command -v awk)"
printf '#!/bin/sh\ncase "$*" in *scan.awk*) echo boom >&2; exit 2 ;; esac\nexec "%s" "$@"\n' "$REALAWK" > "$SHIM/awk"; chmod +x "$SHIM/awk"
PATH="$SHIM:$PATH" mine u1
assert_eq "$CODE" "0" "exit ($ERR)"; assert_contains "$OUT" "candidates: 1" "kept"
assert_eq "$(of u1 "$FU" .fix_kind)" "unknown" "unknown, never a guess"
assert_eq "$(of u1 "$FU" .score)" "$((8 + 20 + 15))" "no score change"
assert_contains "$ERR" "1 pair(s)" "one warning with the count"
mine u2; assert_contains "$OUT" "dropped comment-only: 1" "without the failure the same fix is dropped"

t "a fix that also changes a binary file is never comment-only"
newrepo
git checkout -q -b b1; mkdir -p src; printf 'code1\n// note 2\ncode3\n' > src/a.js; printf '\000\001\002' > src/x.dat; ci "add"; git checkout -q main; days 1; merge_pr b1 "Merge pull request #1 from o/b1"
sed 's/note 2/note 2b/' src/a.js > src/a.tmp && mv src/a.tmp src/a.js; printf '\000\003\004' > src/x.dat; FN="$(fixc "comment and binary")"
mine n1; assert_contains "$OUT" "candidates: 1" "kept"; assert_contains "$OUT" "dropped comment-only: 0" "not dropped"
assert_eq "$(of n1 "$FN" .fix_kind)" "comment-blames" "the blamed hunk is a comment, the fix is not comment-only"


t "a file the fix adds or deletes is not a scan failure (the missing side is empty)"
newrepo
pr 1 src/a.js 'code1\n// note 2\ncode3\n'
sed 's/note 2/note 2b/' src/a.js > src/a.tmp && mv src/a.tmp src/a.js; printf 'newcode()\n' > src/new.js; FA="$(fixc "comment and a new code file")"
mine w1; assert_eq "$CODE" "0" "exit ($ERR)"; assert_not_contains "$ERR" "scan failed" "no scan failure for an added file"
assert_eq "$(of w1 "$FA" .fix_kind)" "comment-blames" "the added code file makes it not comment-only, never unknown"
newrepo
pr 1 src/a.js 'code1\n// note 2\ncode3\n'
git checkout -q -b extra; printf '// only a comment\n' > src/old.js; ci "add old"; git checkout -q main; days 1; merge_pr extra "Merge pull request #2 from o/extra"
sed 's/note 2/note 2b/' src/a.js > src/a.tmp && mv src/a.tmp src/a.js; git rm -q src/old.js; FD="$(fixc "comment and a deleted comment-only file")"
mine w2; assert_eq "$CODE" "0" "exit ($ERR)"; assert_not_contains "$ERR" "scan failed" "no scan failure for a deleted file"
assert_not_contains "$(of w2 "$FD" .fix_kind)" "unknown" "a deleted file counts as code (fail-safe: the escape is kept), never unknown"
assert_contains "$OUT" "dropped comment-only: 0" "and nothing is dropped"

finish
