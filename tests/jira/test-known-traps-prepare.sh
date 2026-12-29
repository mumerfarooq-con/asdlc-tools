#!/usr/bin/env bash
# known-traps.sh, the second half: prepare (the draft checked against the record and the tree) and
# learn-draft-lib.sh's pieces. The first half (next-id, gather) is test-known-traps-gather.sh. Offline: the
# trap fixtures (PROJ-7, "is caused by" PROJ-3) and sandbox git repos built here; no network.
# Shared setup: trap-common.sh.
. "$(dirname "$0")/helpers.sh"
. "$(dirname "$0")/trap-common.sh"
. "$LIB"
base_repo() { TRAP_REPO_HISTORY=1 trap_base_repo "$@"; }

# ---- prepare: the record and the tree ---------------------------------------------------------------------
t "prepare: the record must be the one gather wrote"
gathered
run "$KT" prepare PROJ-7 "sha256:$(printf '%064d' 0)"; assert_eq "$CODE/$OUT" "2/" "a wrong hash"
assert_contains "$ERR" "its hash differs" "says why"
for bad in "" sha256: "sha256:${REC#sha256:}0" "SHA256:${REC#sha256:}" "$(printf '%s' "${REC#sha256:}" | tr a-f A-F)"; do
  run "$KT" prepare PROJ-7 "$bad"; assert_eq "$CODE/$OUT" "2/" "hash '$bad'"
done
cp plans/PROJ-7/trap/record "$TEST_TMP/rec"
sed 's/^causes PROJ-3$/causes PROJ-3,PROJ-9/' "$TEST_TMP/rec" > plans/PROJ-7/trap/record
refused "a cause added to the record after gather" "its hash differs"
printf ' ' >> plans/PROJ-7/trap/record; refused "a byte added" "its hash differs"
rm plans/PROJ-7/trap/record; refused "no record" "no record for PROJ-7"
cp "$TEST_TMP/rec" plans/PROJ-7/trap/record
accepted "the record restored"
run "$KT" prepare PROJ-8 "$REC"; assert_eq "$CODE" "2" "another bug"
run "$KT" prepare PROJ-7; assert_eq "$CODE" "2" "usage"

t "prepare: files changed since gather are refused, plans/ never counts"
since() {  # <what> <change command> <fragment>
  gathered; eval "$2"
  refused "$1" "files changed since gather: $3"
}
since "CLAUDE.md" "printf 'x\n' >> CLAUDE.md" "the working tree"
since "the ignored .claude/settings.local.json" "printf '{}\n' > .claude/settings.local.json" "the working tree"
since "a new file in .claude/" "mkdir -p .claude/agents; printf 'x\n' > .claude/agents/a.md" "the working tree"
since "a new file in .asdlc/" "printf 'x\n' > .asdlc/notes" "the working tree"
since "a new untracked file outside plans/" "printf 'x\n' > notes.md" "the working tree"
since "a tracked file" "printf 'x\n' >> downloads/permissions.py" "the working tree"
since "a staged file" "printf 'x\n' > staged.py; git add staged.py" "the working tree"
since "a commit" "git commit -q --allow-empty -m empty" "the working tree"
since "git's own exclude file" "printf 'notes.md\n' >> .git/info/exclude" "the working tree"
since "a git hook" "mkdir -p .git/hooks; printf '#!/bin/sh\n' > .git/hooks/pre-commit" "the working tree"
since "the known-traps file" "printf 'x\n' >> docs/known-traps.md" "the known-traps file"
since "the access-rules file" "printf 'x\n' >> docs/access-rules.md" "the access-rules file"
since "KNOWN_TRAPS_PATH moved" "cp docs/known-traps.md docs/traps2.md; git add docs/traps2.md; git commit -qm t2; conf_set KNOWN_TRAPS_PATH docs/traps2.md" "the known-traps file"
gathered; printf 'x\n' >> docs/known-traps.md; printf 'x\n' >> CLAUDE.md
refused "two at once" "files changed since gather: the known-traps file, the working tree"
gathered
printf 'scratch\n' > plans/PROJ-7/trap/scratch.md; printf 'x\n' >> plans/PROJ-3.plan.md; mkdir -p prds; printf 'x\n' > prds/a.md
accepted "a change under plans/PROJ-7/trap/, plans/ and prds/"
git init -q .claude/worktrees/w; printf 'x\n' > .claude/worktrees/w/f
run "$KT" gather PROJ-7; REC="${OUT##*record }"; cp "$TFX/draft-good.md" "$DRAFT"
printf 'y\n' > .claude/worktrees/w/f; printf 'z\n' > .claude/worktrees/w/g
accepted "a change in a Claude Code worktree under .claude/worktrees/"

# ---- prepare: the draft format ---------------------------------------------------------------------------
t "prepare: each break of the draft format is refused, by line and field, with no draft text"
gathered
dv 'NR == 1 { sub(/T-005/, "T-006") } 1';                    refused "line 1, another id" 'line 1 is not "<!-- asdlc trap draft v1 | bug PROJ-7 | id T-005 -->"'
dv 'NR == 1 { $0 = "" } 1';                                  refused "no draft marker" "line 1 is not"
dv 'NR == 2 { sub(/T-005/, "T-006") } 1';                    refused "the heading id" "the heading id is not T-005"
dv 'NR == 2 { sub(/2026-12-29/, "2026-12-28") } 1';          refused "the heading date" "the heading date is not 2026-12-29"
dv 'NR == 2 { sub(/\| PROJ-7 /, "| PROJ-8 ") } 1';           refused "the heading bug" "the heading bug is not PROJ-7"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by PROJ-9") } 1'; refused "a related ticket as the cause" "the heading cause is not one the record allows (PROJ-3)"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by PROJ-11") } 1'; refused "a ticket PROJ-7 caused, as the cause" "the heading cause is not one the record allows (PROJ-3)"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by unknown") } 1'; refused "unknown when a cause is linked" "the heading cause is not one the record allows (PROJ-3)"
dv 'NR == 2 { sub(/caused by PROJ-3/, "caused by someone") } 1'; refused "not a key" "the heading cause is not a ticket key or unknown"
dv 'NR == 2 { sub(/^## /, "### ") } 1';                       refused "not a level-2 heading" "line 2 is not the entry heading"
dv 'NR == 2 { sub(/ \(caused by PROJ-3\)/, "") } 1';         refused "no cause part" 'line 2 is not "## T-005 | 2026-12-29 | PROJ-7 (caused by <key>)"'
dv 'NR == 5 { next } 1';                                     refused "a field missing" 'line 5 is not "Rule: <value>"'
dv 'NR == 4 { $0 = "Trap: again" } 1';                       refused "a field twice" 'line 4 is not "How to spot it: <value>"'
dv 'NR == 5 { r = $0; next } NR == 6 { print; print r; next } 1'; refused "fields out of order" 'line 5 is not "Rule: <value>"'
dv 'NR == 5 { $0 = "Rule:" } 1';                             refused "an empty field" '"Rule:" is empty'
dv 'NR == 5 { $0 = "Rule: " } 1';                            refused "an empty field after the space" '"Rule:" is empty'
dv 'NR == 3 { $0 = "Trap: " sprintf("%401s", "x") } 1';      refused "a field over 400 bytes" '"Trap:" is over 400 bytes'
dv 'NR == 5 { $0 = "Rule: <what the planner must do>" } 1';  refused "a template hint" '"Rule:" is a template hint'
dv 'NR == 3 { $0 = $0 " <!-- note" } 1';                     refused "a comment opener" '"Trap:" holds "<!--" or "-->"'
dv 'NR == 4 { $0 = $0 " -->" } 1';                           refused "a comment closer" '"How to spot it:" holds "<!--" or "-->"'
dv 'NR == 5 { $0 = "Rule: ## T-001" } 1';                    refused "a value starting with ##" '"Rule:" starts with "##"'
dv 'NR == 3 { $0 = $0 "\tx" } 1';                            refused "a tab" "line 3 has a byte outside printable ASCII"
dv 'NR == 3 { $0 = $0 " caf\303\251" } 1';                   refused "a UTF-8 byte in the entry" "line 3 has a byte outside printable ASCII"
dv 'NR == 6 { print; print "Note: one more line"; next } 1'; refused "another line in the block" "line 7 is not blank"
dv 'NR == 7 { next } 1';                                     refused "no blank line" "line 7 is not blank"
dv 'NR == 8 { $0 = "## Guard" } 1';                          refused "no guard test heading" 'line 8 is not "## Guard test"'
dv 'NR == 9 { $0 = "Where: tests/test_downloads.py" } 1';    refused "no Path line" 'line 9 is not "Path: <path>"'
dv '{ gsub(/tests\/test_downloads.py/, "tests/test_other.py") } NR == 6 { sub(/tests\/test_other.py/, "tests/test_downloads.py") } 1'
refused "Test not under Path" '"Test:" does not start with "<Path>::"'
for p in ../x.py /tmp/x.py plans/x.py prds/x.py .claude/x.py .asdlc/x.py .git/x.py CLAUDE.md AGENTS.md 'tests/a b.py' 'tests/$(x).py' -x.py tests//x.py; do
  P="$p" LC_ALL=C awk 'NR == 9 { $0 = "Path: " ENVIRON["P"] } NR == 6 { $0 = "Test: " ENVIRON["P"] "::test_x" } 1' "$TFX/draft-good.md" > "$DRAFT"
  refused "Path $p" '"Path:" is refused by the path rule'
done
# The paths below are made before a fresh gather: made after it, they change the tree.
mkdir -p "$TEST_TMP/real"; ln -s "$TEST_TMP/real" tests/link; ln -s "$TEST_TMP/real/f.py" tests/f.py; mkdir -p tests/dir.py
run "$KT" gather PROJ-7; REC="${OUT##*record }"
dv '{ gsub(/tests\/test_downloads.py/, "tests/link/test_x.py") } 1'; refused "a symlink on the Path" '"Path:" is refused by the path rule'
dv '{ gsub(/tests\/test_downloads.py/, "tests/f.py") } 1'; refused "a symlinked Path file" '"Path:" is refused by the path rule'
dv '{ gsub(/tests\/test_downloads.py/, "tests/dir.py") } 1'; refused "a directory at Path" '"Path:" is not a regular file'
dv '{ gsub(/tests\/test_downloads.py/, "tests/test_new.py") } 1'; accepted "a Path that does not exist yet"
dv 'NR == 10 { $0 = "def x():" } 1';                         refused "no fence" "line 10 does not open a code fence"
dv 'NR == 10 { $0 = "```python bad" } 1';                    refused "a fence with two words" "line 10 does not open a code fence"
dv '$0 == "```" { next } 1';                                 refused "the fence not closed" "the guard test fence is not closed"
dv 'NR > 10 && NR < 14 { next } 1';                          refused "an empty guard test" "the guard test is empty"
dv 'NR == 11 { for (i = 0; i < 201; i++) print "    pass"; next } NR < 14 && NR > 11 { next } 1'
refused "201 lines" "the guard test has more than 200 lines"
dv '1; END { print ""; print "trailing text" }';             refused "text after the fence" "is after the guard test fence"
dv 'NR == 12 { $0 = $0 "\033[31m" } 1';                      refused "an escape byte in the guard test" "line 12 (the guard test) has a control character"
dv '{ printf "%s\r\n", $0 }';                                refused "CRLF line ends" "line 1 is not"
printf 'x\000y\n' >> "$DRAFT";                               refused "a NUL byte" "draft: a NUL byte"
rm "$DRAFT";                                                 refused "no draft" "draft: no draft"
mkdir "$DRAFT";                                              refused "a directory as the draft" "draft: no draft"
rmdir "$DRAFT"; ln -s "$TFX/draft-good.md" "$DRAFT";         refused "a symlinked draft" "draft: no draft"
rm "$DRAFT"; awk 'BEGIN { for (i = 0; i < 70000; i++) printf "x" }' > "$DRAFT"; refused "over 64 KiB" "draft: over 64 KiB"
dv '1; END { print "" }';                                    accepted "a trailing blank line"
dv 'NR == 10 { $0 = "~~~" } $0 == "```" { $0 = "~~~" } 1';   accepted "a ~~~ fence"
dv 'NR == 10 { $0 = "```" } 1';                              accepted "a fence with no language"

t "prepare: many problems are listed, at most 20 lines"
gathered
printf 'nothing like a draft\n' > "$DRAFT"
run "$KT" prepare PROJ-7 "$REC"
assert_eq "$CODE" "2" "exit"
n="$(printf '%s\n' "$ERR" | grep -c '^draft: ')"
[ "$n" -ge 8 ] && [ "$n" -le 20 ] && ok || nok "problem lines: $n"

t "a hostile-bytes draft: accepted when well-formed; nothing of it is printed; nothing runs"
gathered
{ printf '<!-- asdlc trap draft v1 | bug PROJ-7 | id T-005 -->\n## T-005 | 2026-12-29 | PROJ-7 (caused by PROJ-3)\n'
  printf '%s\n' 'Trap: $(touch pwned1) `touch pwned2` %s %n \ "quoted" '"'single'"' ;|& <b> > < ${IFS}'
  printf '%s\n' 'How to spot it: $((1+1)) [[ -x ]] *?[a] ~root !! #comment'
  printf '%s\n' 'Rule: %%s \\n \x41 $HOME'
  printf '%s\n' 'Test: tests/test_downloads.py::test_x $(touch pwned3)'
  printf '\n## Guard test\nPath: tests/test_downloads.py\n```python\n'
  printf 'def test_x():  # caf\303\251 \377\376 \342\200\256 $(touch pwned4) `touch pwned5`\n'
  printf '\tassert "%%s" != "\\x1b"\n```\n'; } > "$DRAFT"
accepted "hostile bytes"
no_text "hostile, accepted"
for i in 1 2 3 4 5; do [ ! -e "pwned$i" ] && ok || nok "pwned$i was created"; done
LC_ALL=C awk 'NR == 3 { $0 = $0 " \033]0;title\007 $(touch pwned6)" } 1' "$DRAFT" > "$SB/h" && mv "$SB/h" "$DRAFT"
refused "hostile bytes with an escape sequence in a field" "line 3 has a byte outside printable ASCII"
[ ! -e pwned6 ] && ok || nok "pwned6 was created"

# ---- the library pieces trap-write builds on --------------------------------------------------------------
t "learn_hash, learn_record_read and learn_record_write: shapes, symlinks and atomic writes"
sandbox
assert_eq "$(learn_hash "$SB/none")" "missing" "nothing there"
printf 'abc' > "$SB/f"; assert_eq "$(learn_hash "$SB/f")" "sha256:$(sha "$SB/f")" "a file"
mkdir "$SB/d"; learn_hash "$SB/d" >/dev/null && nok "a directory hashed" || ok
ln -s "$SB/f" "$SB/l"; assert_eq "$(learn_hash "$SB/l"; echo "rc=$?")" "rc=1" "a symlink: nothing printed, status 1"
H="sha256:$(printf '%064d' 1)"
learn_record_write "$SB/r" PROJ-7 T-005 2026-12-29 PROJ-3,PROJ-12 docs/a.md missing docs/t.md "$H" "$H" && ok || nok "write"
learn_record_read "$SB/r" && ok || nok "read back"
assert_eq "$LR_BUG $LR_ID $LR_DATE $LR_CAUSES $LR_ACCESS_PATH $LR_ACCESS_HASH $LR_TRAPS_PATH $LR_TRAPS_HASH $LR_TREE" \
  "PROJ-7 T-005 2026-12-29 PROJ-3,PROJ-12 docs/a.md missing docs/t.md $H $H" "the values"
assert_eq "$(ls -a "$SB" | grep -c '^\.record\.')" "0" "no temp file left"
for args in "proj-7 T-005 2026-12-29 unknown" "PROJ-7 T-05 2026-12-29 unknown" "PROJ-7 T-005 2026-1-29 unknown" \
            "PROJ-7 T-005 2026-12-29 PROJ-3," "PROJ-7 T-005 2026-12-29 Unknown"; do
  set -- $args
  learn_record_write "$SB/r2" "$1" "$2" "$3" "$4" docs/a.md missing docs/t.md "$H" "$H" && nok "written: $args" || ok
done
learn_record_write "$SB/r2" PROJ-7 T-005 2026-12-29 unknown "../a.md" missing docs/t.md "$H" "$H" && nok "a ../ path written" || ok
learn_record_write "$SB/r2" PROJ-7 T-005 2026-12-29 unknown "a b.md" missing docs/t.md "$H" "$H" && nok "a path with a space written" || ok
[ ! -e "$SB/r2" ] && ok || nok "a refused record was written"
ln -s "$SB/f" "$SB/rl"
learn_record_write "$SB/rl" PROJ-7 T-005 2026-12-29 unknown docs/a.md missing docs/t.md "$H" "$H" && nok "written through a symlink" || ok
assert_eq "$(cat "$SB/f")" "abc" "the symlink's target is untouched"
bad_rec() {  # <what> <awk program over the good record>
  LC_ALL=C awk "$2" "$SB/r" > "$SB/rb"
  learn_record_read "$SB/rb" && nok "read: $1" || ok
}
bad_rec "a ninth line" '1; END { print "extra x" }'
bad_rec "a partial last line" '1; END { printf "x" }'
bad_rec "a line missing" 'NR != 5'
bad_rec "lines swapped" 'NR == 3 { s = $0; next } NR == 4 { print; print s; next } 1'
bad_rec "another head" 'NR == 1 { $0 = "asdlc trap record v2" } 1'
bad_rec "a CR" '{ printf "%s\r\n", $0 }'
bad_rec "a cause with a space" 'NR == 5 { $0 = "causes PROJ-3, PROJ-4" } 1'
bad_rec "a path with a space" 'NR == 6 { $0 = "access-rules docs/a.md x missing" } 1'
ln -s "$SB/r" "$SB/rs"; learn_record_read "$SB/rs" && nok "read through a symlink" || ok

t "learn_draft_check: an id that is no longer the next one is refused (the second fence behind learn_since_gather)"
sandbox; mkdir docs; cp "$TFX/docs/known-traps.md" docs/
H="sha256:$(printf '%064d' 1)"
learn_record_write "$SB/rec" PROJ-7 T-005 2026-12-29 PROJ-3 docs/access-rules.md missing docs/known-traps.md "$H" "$H" && ok || nok "record"
cp "$TFX/draft-good.md" "$SB/d"
rc=0; out="$(learn_draft_check "$SB/d" "$SB/rec" "$SB")" || rc=$?
assert_eq "$rc/$out" "0/" "T-005 is the next id: clean"
printf '\n## T-005 | 2026-12-28 | PROJ-8 (caused by unknown)\n' >> docs/known-traps.md
rc=0; out="$(learn_draft_check "$SB/d" "$SB/rec" "$SB")" || rc=$?
assert_eq "$rc/$out" "1/draft: T-005 is not the next id now (T-006)" "a T-005 added since: not the next id now"

t "learn_trap_insert_point: where the block goes; nothing for a missing or linked file"
assert_eq "$(learn_trap_insert_point "$TFX/docs/known-traps.md")" "$(m="$(grep -n 'Entries start below this line' "$TFX/docs/known-traps.md" | cut -d: -f1)"; echo "$((m + 1)) 0 1")" "after the marker and its blank line"
printf '# Known traps\n' > "$SB/t.md"; assert_eq "$(learn_trap_insert_point "$SB/t.md")" "1 1 0" "no marker, no entry: at the end, a blank before"
: > "$SB/e.md"; assert_eq "$(learn_trap_insert_point "$SB/e.md")" "0 0 0" "an empty file"
ln -s "$SB/t.md" "$SB/l.md"
assert_eq "$(learn_trap_insert_point "$SB/l.md"; echo "rc=$?")" "rc=1" "a symlink: nothing, status 1"
assert_eq "$(learn_trap_insert_point "$SB/none.md"; echo "rc=$?")" "rc=1" "missing: nothing, status 1"

t "learn_guard_path_ok: the path rule without the .md ending"
sandbox; mkdir tests
learn_guard_path_ok tests/test_x.py "$SB" && ok || nok "a test file"
learn_guard_path_ok tests/a.md "$SB" && ok || nok "a .md file too"
for p in ../x.py plans/x.py .claude/x.py .github/x.py CLAUDE.md "a b.py" tests/; do
  learn_guard_path_ok "$p" "$SB" && nok "accepted '$p'" || ok
done
learn_path_ok tests/test_x.py "$SB" && nok "learn_path_ok still wants .md" || ok

t "learn_tree_fingerprint: stable, and plans/ and prds/ never count"
base_repo
a="$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")"
[[ $a =~ ^sha256:[0-9a-f]{64}$ ]] && ok || nok "shape: $a"
assert_eq "$(cd "$SB/docs" && learn_tree_fingerprint docs/access-rules.md docs/known-traps.md)" "$a" "the root defaults to the top level"
mkdir -p prds; printf 'x\n' > plans/new.md; printf 'x\n' > prds/new.md
assert_eq "$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")" "$a" "plans/ and prds/ changes"
printf 'x' > "$SB/odd\"name"; b="$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")"
[ "$b" != "$a" ] && ok || nok "a file whose name starts with a quote counts"
printf 'y' > "$SB/odd\"name"
[ "$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")" != "$b" ] && ok || nok "and its content"
ln -s /nowhere "$SB/.claude/dangling"
[ "$(learn_tree_fingerprint docs/access-rules.md docs/known-traps.md "$SB")" != "$b" ] && ok || nok "a dangling link in .claude/"
learn_tree_fingerprint a.md b.md "$TEST_TMP/nogit-$$" >/dev/null 2>&1 && nok "a missing root" || ok

finish
