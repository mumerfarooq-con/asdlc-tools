#!/usr/bin/env bash
# learn-lib.sh: the path rule, the entry parsers and the match. Offline; no repo needed beyond a sandbox.
. "$(dirname "$0")/helpers.sh"
LIB="$ROOT/plugins/asdlc/scripts/learn-lib.sh"
CORE="$ROOT/shared/scripts/impact-core.sh"
TPL="$ROOT/plugins/asdlc/jira/templates/docs"
FX="$FIXTURES/learn"
TAB=$'\t'
. "$LIB"
. "$ROOT/plugins/asdlc/scripts/learn-draft-lib.sh"   # learn__key_ok, learn__causes_ok (the record parser's shapes)
D="$TEST_TMP/d"; mkdir -p "$D"

yes_() { if learn_path_ok "$1" "$SB"; then ok; else nok "path '$1' was refused"; fi; }
no_()  { if learn_path_ok "$1" "$SB"; then nok "path '$1' was accepted"; else ok; fi; }

t "the path rule: plain relative .md paths pass"
sandbox; mkdir docs
yes_ docs/a.md; yes_ a.md; yes_ docs/sub/a.b-c_d.MD; yes_ not-plans/a.md; yes_ plans.md

t "the path rule: bad shapes are refused"
for p in /a.md ../a.md docs/../a.md ./a.md a//b.md -a.md "a b.md" docs/a.txt docs/a.md/ "" 'a;b.md' 'a$b.md'; do no_ "$p"; done
no_ "$(printf 'a\nb.md')"

t "the path rule: the deny list, case-insensitive"
for p in plans/a.md PLANS/a.md Plans/x/a.md prds/a.md .git/a.md .GIT/a.md .worktrees/a.md .Claude/a.md .claude/x/a.md .asdlc/a.md .ASDLC/a.md claude.md CLAUDE.md Claude.MD; do no_ "$p"; done
yes_ docs/claude-notes.md

t "the path rule: CLAUDE.md and AGENTS.md at any depth, .git and .claude at any depth, and .github"
for p in docs/CLAUDE.md a/b/claude.MD AGENTS.md agents.md docs/AGENTS.md x/Agents.md docs/.git/x.md a/.GIT/b/x.md docs/.claude/x.md a/b/.Claude/x.md .github/copilot-instructions.md .GitHub/x.md; do no_ "$p"; done
yes_ docs/github/x.md; yes_ docs/agents-notes.md; yes_ docs/gitlab/x.md; yes_ a/.gitignore-notes.md

t "the path rule: a symbolic link anywhere in the path is refused"
sandbox; mkdir real; ln -s real docs
no_ docs/a.md
mkdir -p a/real; ln -s real a/b; : > a/real/c.md
no_ a/b/c.md; yes_ a/real/c.md
: > real/f.md; ln -s real/f.md link.md
no_ link.md

t "the path rule: the root is the git top level when none is given"
sandbox; mkdir docs; ln -s docs lnk
learn_path_ok docs/a.md && ok || nok "default root, plain"
learn_path_ok lnk/a.md && nok "default root: a link was accepted" || ok

t "the two keys: refused values and equal keys (also in another case)"
sandbox
learn_paths_ok docs/a.md docs/t.md "$SB"; assert_eq "$?" "0" "both fine"
learn_paths_ok ../a.md docs/t.md "$SB"; assert_eq "$?" "1" "access refused"
learn_paths_ok docs/a.md plans/t.md "$SB"; assert_eq "$?" "2" "traps refused"
learn_paths_ok docs/a.md docs/a.md "$SB"; assert_eq "$?" "3" "equal"
learn_paths_ok docs/a.md DOCS/A.md "$SB"; assert_eq "$?" "3" "equal in another case"

t "the shipped templates parse to zero entries (marker and no marker)"
for f in access-rules known-traps; do
  kind=traps; [ "$f" = access-rules ] || kind=access
  nm="$D/$f.nomarker.md"; grep -v 'Entries start below' "$TPL/$f.md" > "$nm"
  for doc in "$TPL/$f.md" "$nm"; do
    assert_eq "$(learn_traps "$doc"; learn_trap_ids "$doc"; learn_access "$doc"; learn_traps_check "$doc"; learn_access_check "$doc")" "" "$f: nothing parsed"
    assert_eq "$(learn_count "$doc" "$kind")" "0" "$f: no entries"
  done
done

t "learn_traps: valid entries only, a fenced heading is not read, the prose before the marker is skipped"
assert_eq "$(learn_traps "$FX/known-traps.md")" "T-003${TAB}2026-02-10${TAB}PROJ-7${TAB}PROJ-3
T-001${TAB}2026-01-05${TAB}PROJ-2${TAB}unknown" "valid entries"
assert_eq "$(learn_count "$FX/known-traps.md" traps)" "3" "count: the near miss counts, the fenced one does not"
assert_eq "$(learn_traps "$D/none.md")" "" "a missing file"
ln -s "$FX/known-traps.md" "$D/link.md"; assert_eq "$(learn_traps "$D/link.md")" "" "a symbolic link is not read"
assert_eq "$(learn_traps "$D")" "" "a directory"

t "learn_traps: headings outside the format are not valid entries"
{ printf '<!-- Entries start below this line, newest first. -->\n'
  printf '## T-12 | 2026-01-01 | PROJ-1 (caused by PROJ-2)\nTrap: a\n'            # two digits
  printf '## T-012 | 2026-1-01 | PROJ-1 (caused by PROJ-2)\nTrap: a\n'           # date
  printf '## T-013 | 2026-01-01 | proj-1 (caused by PROJ-2)\nTrap: a\n'          # key
  printf '## T-014 | 2026-01-01 | PROJ-1 (caused by who)\nTrap: a\n'             # cause
  printf '## T-015 | 2026-01-01 | PROJ-1\nTrap: a\n'                             # no cause
  printf '## T-016 | 2026-01-01 | PROJ-1 (caused by PROJ-2) | x\nTrap: a\n'      # extra part
  printf '### T-017 | 2026-01-01 | PROJ-1 (caused by PROJ-2)\nTrap: a\n'         # level 3
  printf '##T-018 | 2026-01-01 | PROJ-1 (caused by PROJ-2)\nTrap: a\n'
  printf '## T-1000 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: ok\n'; } > "$D/bad.md"
assert_eq "$(learn_traps "$D/bad.md")" "T-1000${TAB}2026-01-01${TAB}PROJ-1${TAB}unknown" "only the well-formed one"

t "learn_trap_ids: every T-<digits> heading outside fences counts, valid or not"
{ printf '```\n## T-999 | x\n```\n<!-- Entries start below this line, newest first. -->\n'
  printf '## T-4 near miss\n## T-012 | bad\n## t-7 lower\n## T-003 | 2026-02-10 | PROJ-7 (caused by PROJ-3)\n'
  printf '## T-12345678901234 huge\n## Other\n## T-x\n'; } > "$D/ids.md"
assert_eq "$(learn_trap_ids "$D/ids.md" | tr '\n' ' ')" "T-4 T-012 T-7 T-003 T-999999999 " "ids"
assert_eq "$(learn_trap_ids "$FX/known-traps.md" | tr '\n' ' ')" "T-003 T-004 T-001 " "the fixture: the near miss counts"
printf '## T-5 before the marker\n<!-- Entries start below this line, newest first. -->\n## T-6 after\n' > "$D/ids2.md"
assert_eq "$(learn_trap_ids "$D/ids2.md" | tr '\n' ' ')" "T-6 " "with a marker, only after it"
printf '## T-5 no marker\n```\n## T-8\n' > "$D/ids3.md"
assert_eq "$(learn_trap_ids "$D/ids3.md" | tr '\n' ' ')" "T-5 " "no marker: anywhere; an unclosed fence hides the rest"
printf '~~~\n## T-1 in tilde fence\n~~~\n## T-2 out\n```\n~~~\n## T-3 still fenced\n```\n## T-4 out\n' > "$D/ids4.md"
assert_eq "$(learn_trap_ids "$D/ids4.md" | tr '\n' ' ')" "T-2 T-4 " "a fence closes only on its own kind"

t "learn_access: headings and check files, the check file cut at its FIRST colon"
assert_eq "$(learn_access "$FX/access-rules.md")" "HD downloads${TAB}downloads/permissions.py
Live chat${TAB}chat/views.py,chat/mixins.py" "the fixture"
{ printf '## A\nWhere the check lives: a/b.py::f\n## B\nWhere the check lives: views.py:BadgeView.get\n'
  printf '## C\nWhere the check lives: ../x.py:f\n## D\nWhere the check lives: the BadgeView in views.py\n'
  printf '## E\nWhere the check lives: `m/n.py`, /abs.py:f; -dash.py; a/../b.py; c/./d.py; plain; ok.py, ok.py\n'
  printf '## F\nNo check line here\n## G\nWhere the check lives: https://x/y.py\n'; } > "$D/acc.md"
assert_eq "$(learn_access "$D/acc.md")" "A${TAB}a/b.py
B${TAB}views.py
C${TAB}
D${TAB}
E${TAB}m/n.py,ok.py
F${TAB}
G${TAB}" "check files"
assert_eq "$(learn_count "$D/acc.md" access)" "7" "count"
{ printf '## A\nWhere the check lives: a/b.py (get_queryset)\n## B\nWhere the check lives: views.py line 40, c/d.py\t(x), e/f.py:g (h)\n'; } > "$D/acc2.md"
assert_eq "$(learn_access "$D/acc2.md")" "A${TAB}a/b.py
B${TAB}views.py,c/d.py,e/f.py" "an item cut at the first space as well as at the first colon"
assert_eq "$(learn_count "$D/acc.md" bogus)" "" "an unknown kind"

t "the check functions: problems by id or heading and field"
{ printf '<!-- Entries start below this line, newest first. -->\n'
  printf '## T-002 | 2026-01-01 | PROJ-1 (caused by PROJ-2)\nTrap: a\nHow to spot it: b\nTest: c\n'
  printf '## T-002 | 2026-01-02 | PROJ-3 (caused by unknown)\nTrap: a\nHow to spot it:\nRule: r\nTest: t\n'
  printf '## T-004 near miss\nTrap: a\nHow to spot it: b\nRule: r\nTest: t\n'
  printf '## Not a trap\n'; } > "$D/tc.md"
assert_eq "$(learn_traps_check "$D/tc.md")" 'T-002 lacks "Rule:"
T-002 "How to spot it:" is empty
T-002 id used twice
T-004 heading is not "T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)"
entry 4 heading is not "T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)"
entry 4 lacks "Trap:"
entry 4 lacks "How to spot it:"
entry 4 lacks "Rule:"
entry 4 lacks "Test:"' "traps check"
assert_eq "$(learn_traps_check "$FX/known-traps.md")" 'T-004 heading is not "T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)"
T-004 lacks "How to spot it:"
T-004 lacks "Rule:"
T-004 lacks "Test:"' "the fixture"
{ printf '## HD downloads\nWho can access: m\nWhat grants it:\nLast checked: yesterday\n## hd DOWNLOADS\nWho can access: m\n'; } > "$D/ac.md"
assert_eq "$(learn_access_check "$D/ac.md")" '"HD downloads" "What grants it:" is empty
"HD downloads" lacks "Where the check lives:"
"HD downloads" lacks "Also shown on screen as:"
"HD downloads" "Last checked:" is not YYYY-MM-DD
"hd DOWNLOADS" lacks "What grants it:"
"hd DOWNLOADS" lacks "Where the check lives:"
"hd DOWNLOADS" lacks "Also shown on screen as:"
"hd DOWNLOADS" lacks "Last checked:"
"hd DOWNLOADS" heading used twice' "access check"
assert_eq "$(learn_access_check "$FX/access-rules.md")" "" "the fixture is clean"

t "learn_trap_entries: the listed valid entries, heading and four fields, file order"
want="## T-003 | 2026-02-10 | PROJ-7 (caused by PROJ-3)
Trap: a session value cached for a label was also compared by a permission check
How to spot it: a ticket that changes the format or meaning of a cached or session value that a screen shows (badge_level, any *_level or *_tier)
Rule: before reformatting a shared value, list every reader outside the screen; give the screen its own value instead
Test: tests/test_downloads.py::test_member_keeps_hd_download (lands with PROJ-7's fix)

## T-001 | 2026-01-05 | PROJ-2 (caused by unknown)
Trap: a total rounded in two places drifted by a cent
How to spot it: a ticket that changes how an invoice total is rounded
Rule: round once, at the end
Test: tests/test_totals.py::test_total_rounds_once
"
# $(...) drops the last empty line; the x keeps it
assert_eq "$(learn_trap_entries "$FX/known-traps.md" T-001 T-003; echo x)" "${want}
x" "both, in the file's order whatever the argument order, each followed by one empty line"
learn_trap_entries "$FX/known-traps.md" T-001 >/dev/null; assert_eq "$?" "0" "status 0"
assert_eq "$(learn_trap_entries "$FX/known-traps.md" T-001)" "$(printf '%s\n' "$want" | sed -n '7,11p')" "one id: that entry only"
{ printf '<!-- Entries start below this line, newest first. -->\n'
  printf '## T-031 | 2026-01-01 | PROJ-1 (caused by PROJ-2)\nNote: not a field\nRule: first\nTrap: t\tx\nRule: second\nHow to spot it:\n'; } > "$D/te.md"
printf '## T-032 | 2026-01-01 | PROJ-1 (caused by\tPROJ-2)\nTrap: t\n' >> "$D/te.md"
assert_eq "$(learn_trap_entries "$D/te.md" T-032)" "" "a tab in the heading: not a valid entry, nothing"
assert_eq "$(learn_trap_entries "$D/te.md" T-031)" "## T-031 | 2026-01-01 | PROJ-1 (caused by PROJ-2)
Trap: t x
How to spot it:
Rule: first
Test:" "the four keys in the fixed order, first value wins, a tab is a space, a missing or empty value gives the key alone"

t "learn_trap_entries: an invalid or unlisted entry, a fenced heading, a missing file: nothing"
assert_eq "$(learn_trap_entries "$FX/known-traps.md" T-004)" "" "the near miss (not a valid entry)"
assert_eq "$(learn_trap_entries "$FX/known-traps.md" T-009)" "" "the fenced heading"
assert_eq "$(learn_trap_entries "$FX/known-traps.md" T-002)" "" "an id the file does not have"
assert_eq "$(learn_trap_entries "$FX/known-traps.md" T-0001)" "" "an id is compared as written (T-0001 is not T-001)"
assert_eq "$(learn_trap_entries "$D/none.md" T-001)" "" "a missing file"
assert_eq "$(learn_trap_entries "$D/link.md" T-001)" "" "a symbolic link"
assert_eq "$(learn_trap_entries "$D" T-001)" "" "a directory"
printf '## T-005 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: before\n<!-- Entries start below this line, newest first. -->\n## T-006 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: after\n' > "$D/te2.md"
assert_eq "$(learn_trap_entries "$D/te2.md" T-005 T-006 | head -n 2)" "## T-006 | 2026-01-01 | PROJ-1 (caused by unknown)
Trap: after" "with a marker, only the entries after it"

t "learn_trap_entries: a bad id argument: status 2"
for bad in "" t-001 T-01 T-1234567890 "T-001 " " T-001" "T-00x" "$(printf 'T-001\nT-002')" "T-001,T-002" '.*' "T-0[0-9]1" -T-001; do
  o="$(learn_trap_entries "$FX/known-traps.md" T-001 "$bad")"; rc=$?
  assert_eq "$rc:$o" "2:" "bad id [$bad]: status 2, nothing printed"
done
o="$(learn_trap_entries "$FX/known-traps.md")"; assert_eq "$?:$o" "2:" "no id: status 2"
o="$(learn_trap_entries)"; assert_eq "$?:$o" "2:" "no argument: status 2"
learn_trap_entries "$FX/known-traps.md" T-123456789 >/dev/null; assert_eq "$?" "0" "nine digits pass"

t "learn_trap_tests: id and value, empty Test skipped"
assert_eq "$(learn_trap_tests "$FX/known-traps.md")" "T-003${TAB}tests/test_downloads.py::test_member_keeps_hd_download (lands with PROJ-7's fix)
T-001${TAB}tests/test_totals.py::test_total_rounds_once" "the fixture: valid entries only, the value as written"
{ printf '<!-- Entries start below this line, newest first. -->\n'
  printf '## T-041 | 2026-01-01 | PROJ-1 (caused by unknown)\nTest:\n'
  printf '## T-042 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: no Test line\n'
  printf '## T-043 near miss\nTest: a.py::b\n'
  printf '## T-044 | 2026-01-01 | PROJ-1 (caused by unknown)\nTest: a.py::first\tx\nTest: a.py::second\n'; } > "$D/tt.md"
assert_eq "$(learn_trap_tests "$D/tt.md")" "T-044${TAB}a.py::first x" "empty and missing Test skipped, a near miss skipped, first value wins, a tab is a space"
assert_eq "$(learn_trap_tests "$D/none.md"; learn_trap_tests "$D/link.md")" "" "a missing file, a symbolic link"

t "CRLF files parse like LF files"
sed 's/$/\r/' "$FX/known-traps.md" > "$D/crlf.md"
assert_eq "$(learn_traps "$D/crlf.md")" "$(learn_traps "$FX/known-traps.md")" "traps"
sed 's/$/\r/' "$FX/access-rules.md" > "$D/crlf2.md"
assert_eq "$(learn_access "$D/crlf2.md")" "$(learn_access "$FX/access-rules.md")" "access"

# Hostile bytes: every entry carries an escape, a NUL or a byte that is not UTF-8.
t "hostile-bytes docs: nothing but fixed text reaches any stream"
ESC=$'\033'
{ printf '<!-- Entries start below this line, newest first. -->\n'
  printf '## T-021 | 2026-01-01 | PROJ-1 (caused by PROJ-2)%s[31m\nTrap: a\n' "$ESC"
  printf '## T-022 | 2026-01-01 | PROJ-1 (caused by PRO\377J-2)\nTrap: a\n'
  printf '## T-02\0 | 2026-01-01 | PROJ-1 (caused by PROJ-2)\nTrap: a\n'
  printf '## T-024 | 2026-01-01 | PROJ-1 (caused by PROJ-2)\nTrap: a\377b\nHow to spot it: x%sy\nRule: r\nTest: t\n' "$ESC"; } > "$D/h1.md"
{ printf '## A%s[2J\nWho can access: m\n' "$ESC"; printf '## B\377\n'; printf '## C\nWhere the check lives: a%sb.py\n' "$ESC"; } > "$D/h2.md"
printf 'badge_level\n%s[2J\n\377\377\nbadge\0level\n' "$ESC" > "$D/hterms.txt"
bytes() { LC_ALL=C grep -c '[^[:print:][:space:]]' || true; }
OUTS="$( { learn_traps "$D/h1.md"; learn_trap_ids "$D/h1.md"; learn_access "$D/h2.md"; learn_traps_check "$D/h1.md"; learn_access_check "$D/h2.md"
          learn_trap_entries "$D/h1.md" T-021 T-022 T-024; learn_trap_tests "$D/h1.md"
          learn_match "$D/hterms.txt" badge "$D/h1.md" traps all; learn_match "$D/hterms.txt" badge "$D/h2.md" access all; } 2>&1 )"
assert_eq "$(printf '%s' "$OUTS" | bytes)" "0" "no control or non-ASCII byte"
assert_eq "$(learn_traps "$D/h1.md")" "T-024${TAB}2026-01-01${TAB}PROJ-1${TAB}PROJ-2" "only the entry whose heading is printable (its text is cleaned before it is matched)"
assert_eq "$(learn_access "$D/h2.md")" "C${TAB}" "only the printable heading (its hostile check file is dropped)"
assert_eq "$(learn_trap_entries "$D/h1.md" T-021 T-022 T-024)" "## T-024 | 2026-01-01 | PROJ-1 (caused by PROJ-2)
Trap: a b
How to spot it: x y
Rule: r
Test: t" "trap entries: only the printable heading, a hostile byte in a value printed as a space"
assert_eq "$(learn_traps_check "$D/h1.md")" "T-021 heading is not \"T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)\"
T-021 text has a byte outside printable ASCII
T-021 lacks \"How to spot it:\"
T-021 lacks \"Rule:\"
T-021 lacks \"Test:\"
T-022 heading is not \"T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)\"
T-022 text has a byte outside printable ASCII
T-022 lacks \"How to spot it:\"
T-022 lacks \"Rule:\"
T-022 lacks \"Test:\"
T-02 heading is not \"T-<nnn> | <YYYY-MM-DD> | <bug key> (caused by <key>)\"
T-02 lacks \"How to spot it:\"
T-02 lacks \"Rule:\"
T-02 lacks \"Test:\"
T-024 text has a byte outside printable ASCII" "traps check, byte for byte"
assert_eq "$(learn_access_check "$D/h2.md" | head -n 2)" 'entry 1 text has a byte outside printable ASCII
entry 1 lacks "What grants it:"' "access check labels"
assert_eq "$(learn_match "$D/hterms.txt" badge "$D/h2.md" access all)" "" "no match, nothing printed"

# ---- learn_match -------------------------------------------------------------------------------
TT="$D/terms.txt"
m() {  # <terms, one per line, \n escapes allowed> <topics> <doc> [kind] [all]
  printf "$1\n" > "$TT"
  learn_match "$TT" "$2" "$3" "${4:-traps}" ${5:+"$5"}
}
entries() {  # <how to spot it text>... : a traps doc with one valid entry each (T-101, T-102...)
  local n=100 x
  printf '<!-- Entries start below this line, newest first. -->\n'
  for x in "$@"; do n=$((n + 1)); printf '## T-%s | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: t\nHow to spot it: %s\nRule: r\nTest: x\n' "$n" "$x"; done
}

t "learn_match route (a): a term meets an identifier made of its parts"
LEARN_TERM_ENTRIES_MAX=99   # these docs name one term in every entry; the cap has its own block below
entries 'badge_level' 'BadgeLevel' 'badge_levels' 'badge_level_id' 'badgelevelx' 'BADGE_LEVEL' 'the badge level text' 'badge-level' 'a Badge, then Level' > "$D/m1.md"
assert_eq "$(m 'badge_level' "" "$D/m1.md" traps all)" "T-101${TAB}term${TAB}badge_level
T-102${TAB}term${TAB}badge_level
T-103${TAB}term${TAB}badge_level
T-104${TAB}term${TAB}badge_level
T-106${TAB}term${TAB}badge_level
T-108${TAB}term${TAB}badge_level" "badge_level: forms that match (not badgelevelx, not words apart)"
assert_eq "$(m 'BadgeLevel' "" "$D/m1.md" traps all | cut -f1 | tr '\n' ' ')" "T-101 T-102 T-103 T-104 T-106 T-108 " "the term in camel case"
assert_eq "$(m 'badge level' "" "$D/m1.md" traps all | cut -f1 | tr '\n' ' ')" "T-101 T-102 T-103 T-104 T-106 T-108 " "a term of two words: the same word"
LEARN_TERM_ENTRIES_MAX=2

t "learn_match route (a): a term that meets more than LEARN_TERM_ENTRIES_MAX entries names none of them"
assert_eq "$LEARN_TERM_ENTRIES_MAX" "2" "the cap"
entries 'course_id' 'course_id and refund_total' 'course_id' > "$D/m3.md"
assert_eq "$(m 'course_id' "" "$D/m3.md" traps all)" "" "three entries: none"
assert_eq "$(m 'refund_total' "" "$D/m3.md" traps all)" "T-102${TAB}term${TAB}refund_total" "one entry"
assert_eq "$(m 'course_id\nrefund_total' "" "$D/m3.md" traps all)" "T-102${TAB}term${TAB}refund_total" "an entry still matches through another term"
entries 'course_id' 'course_id, CourseId, course_ids' 'x' > "$D/m4.md"
assert_eq "$(m 'course_id' "" "$D/m4.md" traps all | cut -f1 | tr '\n' ' ')" "T-101 T-102 " "two entries: both (an entry naming it three times counts once)"
entries 'BadgeLevelAdmin' 'Badge' 'Badge' > "$D/m7.md"
assert_eq "$(m 'Badge\nBadgeLevelAdmin' "" "$D/m7.md" traps all)" "T-101${TAB}term${TAB}BadgeLevelAdmin" "a capped word does not hide a narrower one on the same token"
entries 'AlphaBeta' 'AlphaBeta' 'AlphaBeta' 'Beta' > "$D/m8.md"
assert_eq "$(m 'alpha\nbeta' "" "$D/m8.md" traps all)" "" "a word capped only after the first drop (beta, once alpha is gone)"
entries 'AlphaBeta' 'AlphaBeta' 'Beta' 'Beta' > "$D/m15.md"
assert_eq "$(m 'alpha\nbeta' "" "$D/m15.md" traps all)" "T-101${TAB}term${TAB}alpha
T-102${TAB}term${TAB}alpha" "the term order does not change which entries match: beta meets four entries, alpha two"
assert_eq "$(m 'beta\nalpha' "" "$D/m15.md" traps all)" "$(m 'alpha\nbeta' "" "$D/m15.md" traps all)" "the same entries with the terms swapped"
assert_eq "$(LEARN_TERM_ENTRIES_MAX=x; m 'beta' "" "$D/m8.md" traps all; echo "rc=$?")" "rc=1" "a cap that is not a number: the match could not run"
entries 'course_id badge_x' 'course_id' 'course_id' > "$D/m5.md"
assert_eq "$(m 'course_id' "badge" "$D/m5.md" traps all)" "" "route (b) needs a term that names the topic"
assert_eq "$(m 'course_id\nbadge_color' "badge" "$D/m5.md" traps all)" "T-101${TAB}topic${TAB}badge" "a capped entry still matches through route (b)"

t "learn_match: the first term or topic in the entry's text is named, whatever the list order"
entries 'refund_total then badge_level' > "$D/m16.md"
assert_eq "$(m 'badge_level\nrefund_total' "" "$D/m16.md" traps all)" "T-101${TAB}term${TAB}refund_total" "two uncapped terms: the first in the text"
entries 'payment then voucher' > "$D/m17.md"
assert_eq "$(m 'payment_x\nvoucher_x' "voucher,payment" "$D/m17.md" traps all)" "T-101${TAB}topic${TAB}payment" "two topics: the first in the text"
entries 'refund_total' 'refund_total' 'RefundTotalAudit' 'RefundTotalAudit' > "$D/m18.md"
assert_eq "$(m 'refund_total_audit\nrefund_total' "" "$D/m18.md" traps all)" "T-103${TAB}term${TAB}refund_total_audit
T-104${TAB}term${TAB}refund_total_audit" "a word behind an uncapped one on the same token counts toward the cap (refund_total meets four entries)"

t "learn_match route (a): not a match"
{ printf '<!-- Entries start below this line, newest first. -->\n'
  printf '## T-201 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: plain\nHow to spot it: nothing\nRule: refund_total must be checked, also level2\nTest: access\n'
  printf '## T-202 | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: x\nHow to spot it: level2 here\nRule: r\nTest: t\n'; } > "$D/m2.md"
assert_eq "$(m 'refund_total' "" "$D/m2.md")" "" "a term only in Rule:"
assert_eq "$(m 'access' "" "$D/m2.md")" "" "only in Test:"
assert_eq "$(m 'spot' "" "$D/m2.md")" "" "a field key is never matched (How to spot it:)"
assert_eq "$(m 'plain' "" "$D/m2.md")" "T-201${TAB}term${TAB}plain" "the value of Trap: is matched"
assert_eq "$(m 'level2' "" "$D/m2.md")" "" "a term with a digit is skipped"
assert_eq "$(m '# a comment\n\n   \na' "" "$D/m2.md")" "" "comments, blanks and one-letter terms"

t "learn_match route (a): on the access rules a term of one identifier part names no entry"
acc() {  # <grants text>... : an access doc with one entry each (One, Two...)
  local n=0 x names="One Two Three Four Five"
  printf '<!-- Entries start below this line. -->\n'
  for x in "$@"; do n=$((n + 1)); printf '\n## %s\nWho can access: x\nWhat grants it: %s\nWhere the check lives: y\nAlso shown on screen as: none\nLast checked: 2026-01-01\n' "$(echo $names | cut -d' ' -f$n)" "$x"; done
}
acc 'Gadget email join HTML' 'my_quota OrderLineItem' 'HTTPServer is-visible a.b' 'e_mail' > "$D/m9.md"
for w in Gadget email join HTML gadget; do
  assert_eq "$(m "$w" "" "$D/m9.md" access all)" "" "$w names nothing on access"
  assert_eq "$(m "$w" "" "$D/m9.md" access)" "" "$w names nothing on access (the capped run too)"
done
assert_eq "$(m 'my_quota' "" "$D/m9.md" access all)" "Two${TAB}term${TAB}my_quota" "my_quota (two parts)"
assert_eq "$(m 'OrderLineItem' "" "$D/m9.md" access all)" "Two${TAB}term${TAB}OrderLineItem" "OrderLineItem (camel)"
assert_eq "$(m 'HTTPServer' "" "$D/m9.md" access all)" "Three${TAB}term${TAB}HTTPServer" "HTTPServer (acronym then word)"
assert_eq "$(m 'is-visible' "" "$D/m9.md" access all)" "Three${TAB}term${TAB}is-visible" "is-visible"
assert_eq "$(m 'a.b' "" "$D/m9.md" access all)" "Three${TAB}term${TAB}a.b" "a.b"
assert_eq "$(m 'email\ne_mail' "" "$D/m9.md" access all)" "One${TAB}term${TAB}e_mail
Four${TAB}term${TAB}e_mail" "email listed first does not hide e_mail"
assert_eq "$(m 'Gadget\nmy_quota' "" "$D/m9.md" access all)" "Two${TAB}term${TAB}my_quota" "a one-part term beside a real one"
assert_eq "$(m '_Gadget_' "" "$D/m9.md" access all)" "" "edge separators do not make a second part"
acc 'iOS' 'McDonald' > "$D/m12.md"
acc 'badge_level' > "$D/m13.md"
acc 'Gadget my_quota my_role' 'Gadget my_quota my_role' 'Gadget my_role' > "$D/m14.md"
assert_eq "$(m 'iOS\nMcDonald' "" "$D/m12.md" access all)" "One${TAB}term${TAB}iOS
Two${TAB}term${TAB}McDonald" "iOS and McDonald (lower to upper inside one word) count as multi-part"
assert_eq "$(m 'badge level' "" "$D/m13.md" access all)" "One${TAB}term${TAB}badgelevel" "a spaced term on access: the space is a separator, so two parts"
# A skipped one-part word and the cap: Gadget is skipped and counts for no entry; my_quota meets exactly
# LEARN_TERM_ENTRIES_MAX (2) entries and is still named, my_role meets 3 and names none.
assert_eq "$(m 'Gadget\nmy_quota\nmy_role' "" "$D/m14.md" access all)" "One${TAB}term${TAB}my_quota
Two${TAB}term${TAB}my_quota" "a skipped one-part word does not count toward the entry cap"
acc 'badge_x' > "$D/m10.md"
assert_eq "$(m 'badge' "badge" "$D/m10.md" access all)" "One${TAB}topic${TAB}badge" "a one-part term that is also a topic still matches through route (b)"

t "learn_match route (a): known-trap entries keep matching one-part terms, limited to access"
entries 'Gadget email join HTML' 'my_quota' > "$D/m11.md"
for w in Gadget email join HTML; do
  assert_eq "$(m "$w" "" "$D/m11.md" traps all)" "T-101${TAB}term${TAB}$w" "$w names the trap"
done
assert_eq "$(m 'my_quota' "" "$D/m11.md" traps all)" "T-102${TAB}term${TAB}my_quota" "a two-part term too"

t "learn_match route (b): a shared topic, the term and the entry both name it"
assert_eq "$(m 'badge_color' "access,badge" "$FX/known-traps.md")" "T-003${TAB}topic${TAB}badge" "badge_color meets badge_level through badge"
assert_eq "$(m 'badge_color' "access" "$FX/known-traps.md")" "" "the topic is not in the list"
assert_eq "$(m 'payment_x' "badge,payment" "$FX/known-traps.md")" "" "the entry does not name payment"
assert_eq "$(m 'badge_color' "" "$FX/known-traps.md")" "" "no topics: route (a) only"
assert_eq "$(m 'badge_level\nbadge_color' "badge" "$FX/known-traps.md")" "T-003${TAB}term${TAB}badge_level" "an entry matched by route (a) is listed once, as a term"
acc 'payment_access' > "$D/m19.md"
assert_eq "$(m 'payment_x' "access,payment" "$D/m19.md" access all)" "One${TAB}topic${TAB}payment" "route (b): a token naming access and payment reports payment on the access rules"
assert_eq "$(m 'payment_access_x' "access,payment" "$D/m19.md" access all)" "One${TAB}topic${TAB}payment" "a term token naming both topics names payment too"
assert_eq "$(m 'x_badge' "badge, access" "$FX/known-traps.md")" "T-003${TAB}topic${TAB}badge" "a topic in capitals and spaces in the list"
assert_eq "$(m 'a_b_c_d_badge' "badge" "$FX/known-traps.md")" "T-003${TAB}topic${TAB}badge" "a term of four parts matches through route (b)"
assert_eq "$(m 'a_b_c_d_e' "" "$FX/known-traps.md")" "" "and not through route (a)"

t "learn_match on the access rules: heading, grants, check and screen text, keys never"
{ printf '<!-- Entries start below this line. -->\n'
  printf '## HD downloads\nWho can access: members\nWhat grants it: the level\nWhere the check lives: x\nAlso shown on screen as: the header_label\nLast checked: 2026-02-01\n\n'
  printf '## Live_chat\nWho can access: staff\nWhat grants it: a staff_flag\nWhere the check lives: y\nAlso shown on screen as: none\nLast checked: 2026-02-02\n'; } > "$D/a4.md"
assert_eq "$(m 'badge_level' "" "$FX/access-rules.md" access)" "HD downloads${TAB}term${TAB}badge_level" "the grants text"
assert_eq "$(m 'can_download_hd' "" "$FX/access-rules.md" access)" "HD downloads${TAB}term${TAB}can_download_hd" "the check text"
assert_eq "$(m 'header_label' "" "$D/a4.md" access)" "HD downloads${TAB}term${TAB}header_label" "the screen text"
assert_eq "$(m 'live_chat' "" "$D/a4.md" access)" "Live_chat${TAB}term${TAB}live_chat" "the heading"
assert_eq "$(m 'who_can_access\naccess\nlast_checked\nwhere' "" "$FX/access-rules.md" access)" "" "a field key (Who can access:) is not text"
assert_eq "$(m 'badge_color' "badge" "$FX/access-rules.md" access)" "HD downloads${TAB}topic${TAB}badge" "route (b) on an access entry"
assert_eq "$(m 'staff\nstaff_flag' "" "$D/a4.md" access)" "Live_chat${TAB}term${TAB}staff_flag" "the Who-can-access value is not text, the grants value is"
{ printf '<!-- Entries start below this line. -->\n'
  printf '## Reports\nWho can access: staff\nWhat grants it: report_access and report_permission\nWhere the check lives: x\nAlso shown on screen as: y\nLast checked: 2026-01-01\n'; } > "$D/a3.md"
assert_eq "$(m 'access_level\npermission_set' "access,permission" "$D/a3.md" access)" "" "route (b) on the access rules: access and permission do not count"
assert_eq "$(m 'report_x' "report" "$D/a3.md" access)" "Reports${TAB}topic${TAB}report" "another topic does"
entries 'report_access' > "$D/m6.md"
assert_eq "$(m 'access_level' "access" "$D/m6.md")" "T-101${TAB}topic${TAB}access" "on the traps they do"

t "learn_match: at most 20 entries, then (+n more); all lists every one"
{ printf '<!-- Entries start below this line, newest first. -->\n'
  for i in $(seq 101 125); do printf '## T-%s | 2026-01-01 | PROJ-1 (caused by unknown)\nTrap: t\nHow to spot it: badge_level\nRule: r\nTest: x\n' "$i"; done; } > "$D/m25.md"
LEARN_TERM_ENTRIES_MAX=99
R="$(m 'badge_level' "" "$D/m25.md")"
assert_eq "$(printf '%s\n' "$R" | wc -l | tr -d ' ')" "21" "20 and the last line"
assert_eq "$(printf '%s\n' "$R" | tail -n 1)" "(+5 more)" "the rest"
assert_eq "$(printf '%s\n' "$R" | sed -n 20p | cut -f1)" "T-120" "the twentieth"
assert_eq "$(m 'badge_level' "" "$D/m25.md" traps all | wc -l | tr -d ' ')" "25" "all"
assert_eq "$(m 'badge_level' "" "$D/m25.md" traps all | grep -c more || true)" "0" "no more-line with all"
R="$(printf 'badge_level\n' > "$TT"; learn_match "$TT" "" "$D/m25.md" traps all; echo "rc=$?")"
assert_eq "$(printf '%s\n' "$R" | tail -n 1)" "rc=0" "status"
LEARN_TERM_ENTRIES_MAX=2

t "learn_match: a missing, linked or odd file is no match (status 0); wrong arguments are status 2"
printf 'badge_level\n' > "$TT"
learn_match "$TT" "" "$D/none.md" traps >/dev/null; assert_eq "$?" "0" "no doc"
learn_match "$D/none.txt" "" "$FX/known-traps.md" traps >/dev/null; assert_eq "$?" "0" "no terms"
ln -s "$TT" "$D/tlink.txt"; assert_eq "$(learn_match "$D/tlink.txt" "" "$FX/known-traps.md" traps; echo "rc=$?")" "rc=0" "terms: a link"
assert_eq "$(learn_match "$TT" "" "$D/link.md" traps; echo "rc=$?")" "rc=0" "doc: a link"
learn_match "$TT" "" "$FX/known-traps.md" bogus >/dev/null; assert_eq "$?" "2" "kind"
learn_match "$TT" "" "$FX/known-traps.md" traps few >/dev/null; assert_eq "$?" "2" "fifth argument"
learn_match "$TT" "" "$FX/known-traps.md" >/dev/null; assert_eq "$?" "2" "too few"

t "learn_match: the matcher missing, failing, or answering with a malformed line is status 1"
SAVE="$LEARN_CORE"
LEARN_CORE="$D/no-core"; learn_match "$TT" "" "$FX/known-traps.md" traps >/dev/null; assert_eq "$?" "1" "the link is missing"
printf '#!/usr/bin/env bash\nexit 3\n' > "$D/core3"; chmod +x "$D/core3"
LEARN_CORE="$D/core3"; learn_match "$TT" "" "$FX/known-traps.md" traps >/dev/null; assert_eq "$?" "1" "exit 3"
printf '#!/usr/bin/env bash\necho "not a line"\n' > "$D/corebad"; chmod +x "$D/corebad"
LEARN_CORE="$D/corebad"; assert_eq "$(learn_match "$TT" "" "$FX/known-traps.md" traps; echo "rc=$?")" "rc=1" "a malformed line, nothing printed"
printf '#!/usr/bin/env bash\nprintf "99\\tbadgelevel\\n"\n' > "$D/coreoob"; chmod +x "$D/coreoob"
LEARN_CORE="$D/coreoob"; learn_match "$TT" "" "$FX/known-traps.md" traps >/dev/null; assert_eq "$?" "1" "a line number out of range"
printf '#!/usr/bin/env bash\nprintf "1\\tzzz\\n"\n' > "$D/coreword"; chmod +x "$D/coreword"
LEARN_CORE="$D/coreword"; learn_match "$TT" "" "$FX/known-traps.md" traps >/dev/null; assert_eq "$?" "1" "a word that was not asked for"
printf '#!/bin/bash\ncase " $* " in *" --topic-hits-all "*) exit 2 ;; esac\nexec "%s" "$@"\n' "$CORE" > "$D/coreall"; chmod +x "$D/coreall"
LEARN_CORE="$D/coreall"; assert_eq "$(learn_match "$TT" "badge" "$FX/known-traps.md" traps; echo "rc=$?")" "rc=1" "a matcher that fails on --topic-hits-all: status 1, nothing printed"
printf 'badge\n' > "$D/tt2.txt"
assert_eq "$(learn_match "$D/tt2.txt" "badge" "$FX/access-rules.md" access; echo "rc=$?")" "rc=1" "route (b) alone (a one-part term on the access rules) asks --topic-hits-all too"
LEARN_CORE="$SAVE"
learn_match "$TT" "two words" "$FX/known-traps.md" traps >/dev/null; assert_eq "$?" "1" "a bad topic word is the matcher's refusal"
assert_eq "$(learn_match "$TT" "two words" "$FX/known-traps.md" traps 2>&1 >/dev/null)" "" "and nothing on stderr"

t "learn_match: no temp files are left behind"
TMPDIR="$D/tmp" ; mkdir -p "$TMPDIR"
learn_match "$TT" "badge" "$FX/known-traps.md" traps >/dev/null; LEARN_CORE="$D/core3" learn_match "$TT" "" "$FX/known-traps.md" traps >/dev/null
assert_eq "$(ls "$TMPDIR" | wc -l | tr -d ' ')" "0" "temp dir removed"
unset TMPDIR

t "the library is a plain library: the matcher link is the shared one"
assert_eq "$(readlink "$ROOT/plugins/asdlc/scripts/impact-core.sh")" "../../../shared/scripts/impact-core.sh" "the link"
assert_eq "$(cmp "$LEARN_CORE" "$CORE" && echo same)" "same" "LEARN_CORE reaches impact-core.sh"

# ---- jira-setup.sh docs and check, the cases that do not need to be in test-setup.sh ----------------
SETUP="$S/jira-setup.sh"
t "jira-setup docs: every refused value is a FAIL, nothing is written"
OUTSIDE="$(mktemp -d)"; SANDBOXES+=("$OUTSIDE")
for kv in 'ACCESS_RULES_PATH=/etc/x.md' 'ACCESS_RULES_PATH=docs/a.txt' 'ACCESS_RULES_PATH=.Claude/a.md' 'KNOWN_TRAPS_PATH=CLAUDE.md' 'KNOWN_TRAPS_PATH=a b.md' 'KNOWN_TRAPS_PATH=./t.md'; do
  sandbox "$kv"; run "$SETUP" docs
  assert_eq "$CODE" "1" "$kv: exit"; assert_contains "$OUT" "FAIL  ${kv%%=*}" "$kv: names the key"
  assert_eq "$(find . -path ./.git -prune -o -path ./.asdlc -prune -o -type f -print | wc -l | tr -d ' ')" "0" "$kv: nothing written"
done
sandbox 'ACCESS_RULES_PATH=docs/x.md' 'KNOWN_TRAPS_PATH=Docs/X.md'; run "$SETUP" docs
assert_eq "$CODE" "1" "equal keys in another case: exit"; assert_contains "$OUT" "FAIL  ACCESS_RULES_PATH and KNOWN_TRAPS_PATH name the same file"
sandbox 'ACCESS_RULES_PATH=/a.md' 'KNOWN_TRAPS_PATH=/b.md'; run "$SETUP" docs
assert_contains "$OUT" "FAIL  ACCESS_RULES_PATH" "both refused: the access key"; assert_contains "$OUT" "FAIL  KNOWN_TRAPS_PATH" "both refused: the traps key"
sandbox 'KNOWN_TRAPS_PATH=notes/t.md'; mkdir notes; ln -s "$OUTSIDE" notes/sub; conf_set KNOWN_TRAPS_PATH notes/sub/t.md
run "$SETUP" docs; assert_eq "$CODE" "1" "a link in the middle: exit"; assert_contains "$OUT" "FAIL  KNOWN_TRAPS_PATH"
assert_eq "$(ls "$OUTSIDE" | wc -l | tr -d ' ')" "0" "nothing in the link's target"
sandbox; mkdir -p docs/access-rules.md
run "$SETUP" docs; assert_eq "$CODE" "1" "a directory in the way: exit"; assert_contains "$OUT" "FAIL  docs/access-rules.md exists and is not a plain file"

t "jira-setup docs: a good path creates the files, a nested directory too"
sandbox 'ACCESS_RULES_PATH=a/b/rules.md'; run "$SETUP" docs
assert_eq "$CODE" "0" "exit"; assert_file a/b/rules.md; assert_file docs/known-traps.md

t "jira-setup docs: a copy that fails is a FAIL, never 'created', and no temp file stays"
sandbox; mkdir docs; chmod 555 docs
run "$SETUP" docs
chmod 755 docs
assert_eq "$CODE" "1" "read-only directory: exit"; assert_contains "$OUT" "FAIL  cannot create docs/access-rules.md" "FAIL line"
assert_not_contains "$OUT" "created:" "never says created"
assert_eq "$(ls -A docs | wc -l | tr -d ' ')" "0" "no file and no temp file left"
sandbox; run "$SETUP" docs; assert_eq "$(ls -A docs | wc -l | tr -d ' ')" "2" "a good run leaves exactly the two files"

t "jira-setup check: a refused docs path fails"
sandbox 'ACCESS_RULES_PATH=../outside.md'; use_fixtures basic
JIRA_TOKEN=x run "$SETUP" check
assert_eq "$CODE" "1" "exit"; assert_contains "$OUT" "FAIL  ACCESS_RULES_PATH '../outside.md' is refused"

t "jira-setup check: an empty file warns, a bad entry warns by id"
sandbox; use_fixtures basic; "$SETUP" docs >/dev/null
JIRA_TOKEN=x run "$SETUP" check
assert_contains "$OUT" "ok    docs/access-rules.md exists (0 entries)" "access count"
assert_contains "$OUT" "warn  docs/known-traps.md has no entries yet: filling it is a human task" "empty traps"

t "one key rule: the bash check, the awk twin, the causes list and the shared helpers agree on the samples"
K64="$(printf 'A%.0s' $(seq 1 62))-1"; K65="$(printf 'A%.0s' $(seq 1 63))-1"
ISKEY_AWK="$(printf '%s\n' "$LEARN_AWK" | grep -E '^function iskey')"
for k in PROJ-1 A_B-12 proj-1 PROJ- -1 PROJ1 PROJ-1x "PROJ-1 " "$K64" "$K65" "Ä-1" ""; do
  if LC_ALL=C bash -c '[[ $1 =~ ^[A-Z][A-Z0-9_]*-[0-9]+$ ]] && [ ${#1} -le 64 ]' _ "$k"; then want=0; else want=1; fi
  asdlc_is_key64 "$k"; assert_eq "$?" "$want" "asdlc_is_key64 [$k]"
  learn__key_ok "$k"; assert_eq "$?" "$want" "learn__key_ok [$k]"
  LC_ALL=C awk -v s="$k" "$ISKEY_AWK BEGIN { exit !iskey(s) }"; assert_eq "$?" "$want" "awk iskey [$k]"
  if [ "${#k}" -le 64 ]; then learn__causes_ok "$k"; assert_eq "$?" "$want" "causes list, one key [$k]"; fi
done
learn__causes_ok "PROJ-1,A_B-2"; assert_eq "$?" "0" "causes list: two keys"
learn__causes_ok "PROJ-1,proj-2"; assert_eq "$?" "1" "causes list: a bad second key"
asdlc_hex_of "sha256:$(printf 'a%.0s' $(seq 1 64))" >/dev/null; assert_eq "$?" "0" "asdlc_hex_of: sha256: form"
assert_eq "$(asdlc_hex_of "$(printf 'a%.0s' $(seq 1 64))")" "$(printf 'a%.0s' $(seq 1 64))" "asdlc_hex_of: bare form is printed"
asdlc_hex_of "$(printf 'A%.0s' $(seq 1 64))" >/dev/null; assert_eq "$?" "1" "asdlc_hex_of: upper case refused"
asdlc_hex_of "$(printf 'a%.0s' $(seq 1 63))" >/dev/null; assert_eq "$?" "1" "asdlc_hex_of: 63 hex refused"
sandbox; mkdir real; : > real/f; ln -s real link; ln -s real/f lf
asdlc_plain_file real/f; assert_eq "$?" "0" "asdlc_plain_file: a regular file"
asdlc_plain_file lf; assert_eq "$?" "1" "asdlc_plain_file: a symlinked file"
asdlc_plain_file link/f; assert_eq "$?" "1" "asdlc_plain_file: a symlink on the way"
asdlc_plain_file real; assert_eq "$?" "1" "asdlc_plain_file: a directory"
asdlc_plain_file real/nope; assert_eq "$?" "1" "asdlc_plain_file: absent"
# key-lib.sh alone (with review-lib.sh, as the trap scripts get it): the walk's own die function, so a symlinked
# parent is refused and never fails open (it once used learn__die, which key-lib.sh must not need).
KL="$ROOT/plugins/asdlc/scripts/key-lib.sh"
assert_eq "$(bash -c '. "$1"; . "$2"; asdlc_plain_file link/f && echo open || echo refused; asdlc_plain_file real/f && echo ok || echo no' _ "$KL" "$ROOT/plugins/asdlc/jira/scripts/review-lib.sh")" $'refused\nok' "key-lib.sh alone: a symlinked parent is refused, a plain file passes"
assert_eq "$(bash -c '. "$1"; declare -F learn__die >/dev/null && echo has || echo none' _ "$KL")" "none" "key-lib.sh needs nothing from learn-lib.sh"
assert_eq "$(bash -c '. "$1"; . "$1"; echo $-; trap -p' _ "$KL" | head -n1)" "$(bash -c 'echo $-')" "key-lib.sh: sourced twice, the options are the same"
asdlc_plain_file real/../real/f; assert_eq "$?" "1" "asdlc_plain_file: a '..' part"

finish
