#!/usr/bin/env bash
# trap-write.sh, the human-only writer of a confirmed known-trap entry: bound to the draft and record
# hashes, working from one copy of the draft, refusing any change since gather, writing the entry block
# only, newest first, atomically. Offline: the trap fixtures (PROJ-7, "is caused by" PROJ-3) and sandbox
# git repos built here. Every refusal compares the known-traps file with a copy saved before the call.
. "$(dirname "$0")/helpers.sh"
KT="$S/known-traps.sh"
TW="$S/trap-write.sh"
TFX="$FIXTURES/trap"
export ASDLC_TEST_FIXTURE_CHECK=1 ASDLC_TRAP_TODAY=2026-12-29
DRAFT=plans/PROJ-7/trap/draft.md
TRAPS=docs/known-traps.md
sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# The badge incident's repo (as test-known-traps.sh builds it): the docs, PROJ-3's change on main,
# PROJ-7's saved context, PROJ-3's plan, an ignored .claude/settings.local.json and a CLAUDE.md.
W="$TEST_TMP/w"   # scratch copies, outside the repo (a file in the repo would change its tree)
base_repo() {  # [conf lines...]
  rm -rf "$W"; mkdir "$W"
  sandbox "SENSITIVE_TOPICS=badge" "$@"
  printf '.claude/settings.local.json\n' > .gitignore
  mkdir -p docs downloads header tests .claude
  cp "$TFX/docs/known-traps.md" "$TFX/docs/access-rules.md" docs/
  cp "$TFX/repo/permissions.py" downloads/permissions.py
  cp "$TFX/repo/member_badge-cause.py" header/member_badge.py
  printf '# Project rules\n' > CLAUDE.md
  printf '{"permissions": {"allow": []}}\n' > .claude/settings.local.json
  git add -A && git commit -qm base
  mkdir -p plans/PROJ-7
  cp -R "$TFX/raw-rest" plans/PROJ-7/raw
  cp "$TFX/context-PROJ-7.md" plans/PROJ-7/context.md
  cp "$TFX/plan-PROJ-3.md" plans/PROJ-3.plan.md
}
# gather, the draft (the good one, its id set to <id>), prepare: REC and DH are the two hashes the
# person confirms; SAVED is the known-traps file as it was.
ready() {  # [id]
  local id="${1:-T-005}"
  run "$KT" gather PROJ-7
  REC="${OUT##*record }"
  [[ $REC =~ ^sha256:[0-9a-f]{64}$ ]] && ok || nok "gather failed: $CODE $OUT $ERR"
  ID="$id" LC_ALL=C awk 'NR <= 2 { sub(/T-005/, ENVIRON["ID"]) } 1' "$TFX/draft-good.md" > "$DRAFT"
  run "$KT" prepare PROJ-7 "$REC"
  DH="${OUT##* }"
  assert_eq "$CODE/$OUT" "0/DRAFT $id PROJ-7 sha256:$(sha "$DRAFT")" "prepare"
  save
}
save() { rm -f "$W/saved"; [ ! -e "$TRAPS" ] || cp -p "$TRAPS" "$W/saved"; }
same() {  # <what>: the known-traps file is byte-identical to the saved copy
  cmp -s "$TRAPS" "$W/saved" && ok || nok "$1: the known-traps file changed"
}
no_temp() { assert_eq "$(ls -a docs | grep -c '^\.known-traps\.' || true)" "0" "$1: no temp file left"; }
no_text() {  # <what>: no draft or ticket text on either stream
  local w
  for w in Gold gold member session badge 'caused by' download Guard swapped; do
    assert_not_contains "$OUT$ERR" "$w" "$1: no '$w'"
  done
}
refused() {  # <what> <fragment of stderr> [trap-write args...]: exit 2, nothing on stdout, the file unchanged
  local what="$1" frag="$2"; shift 2
  run "$TW" "$@"
  assert_eq "$CODE" "2" "$what: exit"
  assert_eq "$OUT" "" "$what: nothing on stdout"
  assert_contains "$ERR" "$frag" "$what: the reason"
  same "$what"; no_temp "$what"; no_text "$what"
}
block() { sed -n '2,6p' "$TFX/draft-good.md"; }   # the entry block of the good draft
minus() {  # <file> <first line> <count>: the file without those lines
  awk -v a="$2" -v c="$3" 'NR < a || NR >= a + c' "$1"
}
line_of() { grep -n -F -x -- "$2" "$1" | head -n1 | cut -d: -f1; }   # <file> <exact line>

# ---- the write ---------------------------------------------------------------------------------------
t "the write: the entry block only, after the marker and one blank line, above T-004 and T-001; the rest byte-identical"
base_repo; ready
chmod 640 "$TRAPS"; save
run /bin/bash "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$ERR" "0/" "exit and stderr (under /bin/bash)"
assert_eq "$OUT" "WROTE T-005 to docs/known-traps.md" "the WROTE line"
m="$(line_of "$TRAPS" '<!-- Entries start below this line, newest first. -->')"
assert_eq "$(sed -n "$((m + 1))p" "$TRAPS")" "" "one blank line after the marker"
assert_eq "$(sed -n "$((m + 2)),$((m + 6))p" "$TRAPS")" "$(block)" "then the entry block"
assert_eq "$(sed -n "$((m + 7))p" "$TRAPS")" "" "a blank line after it"
assert_eq "$(sed -n "$((m + 8))p" "$TRAPS")" "## T-004 near miss" "then the older entries"
n5="$(line_of "$TRAPS" '## T-005 | 2026-12-29 | PROJ-7 (caused by PROJ-3)')"; n1="$(grep -n '^## T-001 ' "$TRAPS" | cut -d: -f1)"
[ -n "$n5" ] && [ "$n5" -lt "$n1" ] && ok || nok "T-005 is not above T-001 ($n5, $n1)"
minus "$TRAPS" $((m + 2)) 6 > "$W/minus"
cmp -s "$W/minus" "$W/saved" && ok || nok "the file minus the block is not the old file"
assert_eq "$(( $(wc -l < "$TRAPS") - $(wc -l < "$W/saved") ))" "6" "six lines added (five of the block, one blank)"
assert_not_contains "$(cat "$TRAPS")" "Guard test" "no guard-test section"
assert_not_contains "$(cat "$TRAPS")" "def test_gold" "no guard-test code"
assert_not_contains "$(cat "$TRAPS")" "asdlc trap draft" "no draft marker"
run "$KT" next-id; assert_eq "$OUT" "T-006" "next-id moves on"
cmp -s "$DRAFT" "$TFX/draft-good.md" && ok || nok "the draft changed"
cmp -s docs/access-rules.md "$TFX/docs/access-rules.md" && ok || nok "the access-rules file changed"
assert_eq "$(ls -l "$TRAPS" | cut -c1-10)" "-rw-r-----" "the file's mode is kept"
no_temp "the write"; no_text "the write"

t "a second run is refused: the file changed since gather"
save
refused "a second run" "files changed since gather: the known-traps file" PROJ-7 "$DH" "$REC"

# ---- the hashes --------------------------------------------------------------------------------------
t "no write without the confirmed hashes"
base_repo; ready
z="sha256:$(printf '%064d' 0)"
refused "no draft hash" "usage" PROJ-7 "$REC"
refused "no hashes" "usage" PROJ-7
refused "a wrong draft hash" "the draft is not the one shown (its hash differs)" PROJ-7 "$z" "$REC"
refused "a truncated draft hash" "the draft hash must be sha256:<64 hex>" PROJ-7 "${DH%?}" "$REC"
refused "a draft hash with a byte more" "the draft hash must be sha256:<64 hex>" PROJ-7 "${DH}0" "$REC"
refused "an upper-case draft hash" "the draft hash must be sha256:<64 hex>" PROJ-7 "$(printf '%s' "$DH" | tr a-f A-F)" "$REC"
refused "the two hashes swapped" "the record is not the one gather wrote" PROJ-7 "$REC" "$DH"
refused "a wrong record hash" "the record is not the one gather wrote (its hash differs)" PROJ-7 "$DH" "$z"
refused "a truncated record hash" "the record hash must be sha256:<64 hex>" PROJ-7 "$DH" "${REC%?}"
refused "another bug" "no record for PROJ-8" PROJ-8 "$DH" "$REC"
refused "a bad key" "the bug must be a ticket key" proj-7 "$DH" "$REC"
cp "$DRAFT" "$W/d"; printf 'x' >> "$DRAFT"
refused "a byte added to the draft after prepare" "the draft is not the one shown (its hash differs)" PROJ-7 "$DH" "$REC"
LC_ALL=C sed 's/give the screen its own value/give the screen its own valve/' "$W/d" > "$DRAFT"
refused "one byte of the draft changed after prepare" "its hash differs" PROJ-7 "$DH" "$REC"
cp plans/PROJ-7/trap/record "$W/rec"
printf ' ' >> plans/PROJ-7/trap/record; cp "$W/d" "$DRAFT"
refused "the record edited after gather" "the record is not the one gather wrote" PROJ-7 "$DH" "$REC"
rm plans/PROJ-7/trap/record
refused "no record" "no record for PROJ-7" PROJ-7 "$DH" "$REC"
cp "$W/rec" plans/PROJ-7/trap/record; rm "$DRAFT"
refused "no draft" "no draft (a regular file)" PROJ-7 "$DH" "$REC"
ln -s "$W/d" "$DRAFT"
refused "a symlinked draft" "no draft (a regular file)" PROJ-7 "$DH" "$REC"
rm "$DRAFT"; cp "$W/d" "$DRAFT"
run "$TW" PROJ-7 "${DH#sha256:}" "${REC#sha256:}"
assert_eq "$CODE/$OUT" "0/WROTE T-005 to docs/known-traps.md" "the bare hex is taken too"

t "a draft swapped after trap-write took its copy: the copy's bytes are inserted (test hook)"
base_repo; ready
run env ASDLC_TRAP_WRITE_TEST_SWAP=1 "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT/$ERR" "0/WROTE T-005 to docs/known-traps.md/" "written"
assert_contains "$(cat "$DRAFT")" "Rule: swapped after the copy was taken" "the hook swapped the draft on disk"
m="$(line_of "$TRAPS" '<!-- Entries start below this line, newest first. -->')"
assert_eq "$(sed -n "$((m + 2)),$((m + 6))p" "$TRAPS")" "$(block)" "the inserted block is the copy's"
assert_not_contains "$(cat "$TRAPS")" "swapped" "nothing of the swapped draft"
t "the swap hook does nothing without ASDLC_TEST_FIXTURE_CHECK=1"
base_repo; ready; cp "$DRAFT" "$W/d"
run env -u ASDLC_TEST_FIXTURE_CHECK ASDLC_TRAP_WRITE_TEST_SWAP=1 ASDLC_TRAP_WRITE_TEST_RACE=1 "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT" "0/WROTE T-005 to docs/known-traps.md" "written"
cmp -s "$DRAFT" "$W/d" && ok || nok "the draft was swapped without the opt-in"
assert_not_contains "$(cat "$TRAPS")" "raced" "the race hook did nothing"
base_repo; ready
run env -u ASDLC_TEST_FIXTURE_CHECK "$TW" PROJ-7 "$DH" "$REC" --conf .asdlc/jira.conf
assert_eq "$CODE/$OUT" "2/" "--conf outside tests is refused"; same "--conf"

t "a draft that breaks the format is refused even with its own hash"
base_repo; ready
LC_ALL=C awk 'NR == 5 { $0 = "Rule:" } 1' "$TFX/draft-good.md" > "$DRAFT"
refused "an empty Rule" '"Rule:" is empty' PROJ-7 "sha256:$(sha "$DRAFT")" "$REC"
LC_ALL=C awk 'NR <= 2 { sub(/T-005/, "T-006") } 1' "$TFX/draft-good.md" > "$DRAFT"
refused "not the next id" "line 1 is not" PROJ-7 "sha256:$(sha "$DRAFT")" "$REC"

# ---- since gather ------------------------------------------------------------------------------------
t "a change since gather is refused: the tree, either docs file, a T-005 added by hand"
since() {  # <what> <change command> <fragment>
  base_repo; ready; eval "$2"; save
  refused "$1" "files changed since gather: $3" PROJ-7 "$DH" "$REC"
}
since "CLAUDE.md" "printf 'x\n' >> CLAUDE.md" "the working tree"
since "the ignored .claude/settings.local.json" "printf '{}\n' > .claude/settings.local.json" "the working tree"
since "a new untracked file" "printf 'x\n' > notes.md" "the working tree"
since "a tracked file" "printf 'x\n' >> downloads/permissions.py" "the working tree"
since "the access-rules file" "printf 'x\n' >> docs/access-rules.md" "the access-rules file"
since "a T-005 added by hand" "printf '\n## T-005 | 2026-12-29 | PROJ-8 (caused by unknown)\nTrap: x\n' >> docs/known-traps.md" "the known-traps file"

t "one entry per bug: an entry for the bug already there is refused"
base_repo
printf '\n## T-005 | 2026-12-20 | PROJ-7 (caused by PROJ-3)\nTrap: a\nHow to spot it: b\nRule: c\nTest: d\n' >> "$TRAPS"
run "$KT" gather PROJ-7
assert_eq "$CODE/$OUT" "2/" "gather refuses first"; assert_contains "$ERR" "an entry for PROJ-7 exists already (T-005)" "gather says which"
# The writer's own fence: a record gather would not write, made here, with the draft for it.
mkdir -p plans/PROJ-7/trap
( . "$SHARED/learn-lib.sh"
  learn_record_write plans/PROJ-7/trap/record PROJ-7 T-006 2026-12-29 PROJ-3 docs/access-rules.md "$(learn_hash docs/access-rules.md)" \
    "$TRAPS" "$(learn_hash "$TRAPS")" "$(learn_tree_fingerprint docs/access-rules.md "$TRAPS" "$PWD")" ) && ok || nok "the record"
LC_ALL=C awk 'NR <= 2 { sub(/T-005/, "T-006") } 1' "$TFX/draft-good.md" > "$DRAFT"
save
refused "an entry for PROJ-7 exists" "an entry for PROJ-7 exists already (T-005)" PROJ-7 "sha256:$(sha "$DRAFT")" "sha256:$(sha plans/PROJ-7/trap/record)"

# ---- where the entry goes ----------------------------------------------------------------------------
t "no marker: before the first entry heading outside code fences"
base_repo; grep -v -F 'Entries start below this line' "$TFX/docs/known-traps.md" > "$TRAPS"; ready
run "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT" "0/WROTE T-005 to docs/known-traps.md" "written"
h="$(line_of "$TRAPS" '## T-005 | 2026-12-29 | PROJ-7 (caused by PROJ-3)')"
assert_eq "$(sed -n "$((h + 6))p" "$TRAPS")" "## T-004 near miss" "right above the first entry"
assert_eq "$(sed -n "$((h - 1))p" "$TRAPS")" "" "after a blank line"
f="$(line_of "$TRAPS" '## T-050 | 2026-01-01 | PROJ-1 (caused by PROJ-2)')"
[ "$f" -lt "$h" ] && ok || nok "inserted inside or before the fenced example"
minus "$TRAPS" "$h" 6 > "$W/minus"; cmp -s "$W/minus" "$W/saved" && ok || nok "the rest is not byte-identical"

t "no entries: the template's marker at the end gets one blank line, then the block"
base_repo; cp "$ROOT/plugins/asdlc/jira/templates/docs/known-traps.md" "$TRAPS"; ready T-001
run "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT" "0/WROTE T-001 to docs/known-traps.md" "written"
{ cat "$W/saved"; printf '\n'; block | sed '1s/T-005/T-001/'; } > "$W/want"
cmp -s "$TRAPS" "$W/want" && ok || nok "the template plus a blank line and the block"

t "no marker and no entries: at the end; a missing last newline is added; an empty file gets the block alone"
end_case() {  # <what> <printf format of the file>
  base_repo; printf "$2" > "$TRAPS"; ready T-001
  run "$TW" PROJ-7 "$DH" "$REC"
  assert_eq "$CODE" "0" "$1: exit"
}
end_case "text" '# Known traps\n\nText.\n'
{ printf '# Known traps\n\nText.\n\n'; block | sed '1s/T-005/T-001/'; } > "$W/want"
cmp -s "$TRAPS" "$W/want" && ok || nok "text: a blank line, then the block"
end_case "no last newline" '# Known traps'
{ printf '# Known traps\n\n'; block | sed '1s/T-005/T-001/'; } > "$W/want"
cmp -s "$TRAPS" "$W/want" && ok || nok "no last newline"
end_case "a blank last line" '# Known traps\n\n'
{ printf '# Known traps\n\n'; block | sed '1s/T-005/T-001/'; } > "$W/want"
cmp -s "$TRAPS" "$W/want" && ok || nok "a blank last line: no second blank"
end_case "empty" ''
block | sed '1s/T-005/T-001/' > "$W/want"
cmp -s "$TRAPS" "$W/want" && ok || nok "empty: the block alone"

t "CRLF lines and a marker with no blank after it: the rest stays byte-identical"
base_repo
LC_ALL=C awk '{ printf "%s\r\n", $0 }' "$TFX/docs/known-traps.md" > "$TRAPS"; ready
run "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE" "0" "CRLF: exit"
m="$(grep -n 'Entries start below this line' "$TRAPS" | cut -d: -f1)"
minus "$TRAPS" $((m + 2)) 6 > "$W/minus"; cmp -s "$W/minus" "$W/saved" && ok || nok "CRLF: the rest is not byte-identical"
base_repo
LC_ALL=C awk '/Entries start below/ { print; getline; next } 1' "$TFX/docs/known-traps.md" > "$TRAPS"; ready
run "$TW" PROJ-7 "$DH" "$REC"
m="$(line_of "$TRAPS" '<!-- Entries start below this line, newest first. -->')"
assert_eq "$(sed -n "$((m + 1))p;$((m + 7))p" "$TRAPS" | tr '\n' '|')" "||" "a blank line before and after the block"
assert_eq "$(sed -n "$((m + 8))p" "$TRAPS")" "## T-004 near miss" "then the entries"
minus "$TRAPS" $((m + 1)) 7 > "$W/minus"; cmp -s "$W/minus" "$W/saved" && ok || nok "the rest is not byte-identical"

# ---- the path ----------------------------------------------------------------------------------------
t "a symlinked file or middle directory, a missing file, a refused path: refused, nothing written"
base_repo; ready
mkdir "$W/real"; cp "$TRAPS" "$W/real/known-traps.md"; cp "$TRAPS" "$W/saved"
rm "$TRAPS"; ln -s "$W/real/known-traps.md" "$TRAPS"
run "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT" "2/" "a symlinked file"; assert_contains "$ERR" "KNOWN_TRAPS_PATH is refused by the path rule (refused)" "says refused"
cmp -s "$W/real/known-traps.md" "$W/saved" && ok || nok "the link's target was written"
[ -L "$TRAPS" ] && ok || nok "the link was replaced"
base_repo "KNOWN_TRAPS_PATH=docs/sub/known-traps.md"; mkdir docs/sub; mv "$TRAPS" docs/sub/; TRAPS=docs/sub/known-traps.md; ready
mv docs/sub "$W/realsub"; ln -s "$W/realsub" docs/sub; cp "$W/realsub/known-traps.md" "$W/saved"
run "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT" "2/" "a symlinked middle directory"; assert_contains "$ERR" "(refused)" "says refused"
cmp -s "$W/realsub/known-traps.md" "$W/saved" && ok || nok "written through the linked directory"
assert_eq "$(ls -a "$W/realsub" | grep -c '^\.known-traps\.' || true)" "0" "no temp file in the linked directory"
TRAPS=docs/known-traps.md
base_repo; rm "$TRAPS"
run "$KT" gather PROJ-7
assert_eq "$CODE/$OUT" "2/" "a missing file: gather refuses first"; assert_contains "$ERR" "create it with /asdlc:jira-setup" "with the jira-setup hint"
# The writer's own fence: a record that says "missing" (gather no longer writes one), with the draft for it.
mkdir -p plans/PROJ-7/trap
( . "$SHARED/learn-lib.sh"
  learn_record_write plans/PROJ-7/trap/record PROJ-7 T-001 2026-12-29 PROJ-3 docs/access-rules.md "$(learn_hash docs/access-rules.md)" \
    "$TRAPS" missing "$(learn_tree_fingerprint docs/access-rules.md "$TRAPS" "$PWD")" ) && ok || nok "the record"
LC_ALL=C awk 'NR <= 2 { sub(/T-005/, "T-001") } 1' "$TFX/draft-good.md" > "$DRAFT"
run "$TW" PROJ-7 "sha256:$(sha "$DRAFT")" "sha256:$(sha plans/PROJ-7/trap/record)"
assert_eq "$CODE/$OUT" "2/" "a missing file"; assert_contains "$ERR" "is missing or not a regular file" "says missing"
[ ! -e "$TRAPS" ] && ok || nok "a missing file was created"
base_repo; ready; mkdir -p .claude; cp "$TRAPS" .claude/known-traps.md; cp "$TRAPS" "$W/saved"
conf_set KNOWN_TRAPS_PATH .claude/known-traps.md
run "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT" "2/" "a refused path"; assert_contains "$ERR" "(refused)" "says refused"
cmp -s .claude/known-traps.md "$W/saved" && ok || nok "the refused path was written"
same "the configured file"
conf_set KNOWN_TRAPS_PATH docs/access-rules.md
run "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE" "2" "both keys naming one file"; same "one file"
conf_set KNOWN_TRAPS_PATH docs/known-traps.md
mv plans/PROJ-7/trap "$W/t"; ln -s "$W/t" plans/PROJ-7/trap
refused "a symlinked trap/" "is a symlink" PROJ-7 "$DH" "$REC"

t "the race: the file changes between its read and the mv (test hook)"
base_repo; ready
run env ASDLC_TRAP_WRITE_TEST_RACE=1 "$TW" PROJ-7 "$DH" "$REC"
assert_eq "$CODE/$OUT" "2/" "refused"
assert_contains "$ERR" "the known-traps file changed while the entry was being written" "says why"
{ cat "$W/saved"; printf 'raced\n'; } > "$W/want"
cmp -s "$TRAPS" "$W/want" && ok || nok "the file is not the hook's (the entry was written)"
no_temp "the race"

t "no config is 1; not a git repository is 2"
base_repo; ready; mv .asdlc/jira.conf "$W/conf"
run "$TW" PROJ-7 "$DH" "$REC"; assert_eq "$CODE" "1" "no config"; same "no config"
mkdir "$TEST_TMP/nogit"; cd "$TEST_TMP/nogit"
run "$TW" PROJ-7 "$DH" "$REC" --conf "$W/conf"; assert_eq "$CODE" "2" "not a git repository"

finish
