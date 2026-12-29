#!/usr/bin/env bash
# Pins for trap-write.sh, the human-only writer of a known-trap entry: never pre-approved by a command or
# an agent, the only script that writes the known-traps file, one copy of the draft, the re-check before
# the mv, test hooks only under the test opt-in, and learn-lib.sh and learn-draft-lib.sh as the one source of every rule.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
TWS="$P/jira/scripts/trap-write.sh"
LIB="$P/scripts/learn-lib.sh"
DLIB="$P/scripts/learn-draft-lib.sh"
RM="$P/jira/README.md"
hdr="$(sed -n '/^set -euo pipefail/q;p' "$TWS")"
ec="$(awk '/^# Exit codes/ {on = 1} /^set -euo pipefail/ {exit} on' "$TWS")"
code="$(grep -vE '^[[:space:]]*#' "$TWS")"
lnum() { printf '%s\n' "$code" | grep -nF -- "$1" | head -n1 | cut -d: -f1; }   # first code line holding it

t "trap-write.sh: HUMAN ONLY in its header, with the usage, the WROTE line and the exit codes"
[ -x "$TWS" ] && ok || nok "not executable"
assert_eq "$(head -n1 "$TWS")" "#!/usr/bin/env bash" "shebang"
assert_eq "$(sed -n 2p "$TWS" | cut -c1-13)" "# HUMAN ONLY." "the header's first words"
assert_eq "$(grep -c '^set -euo pipefail' "$TWS")" "1" "strict mode"
assert_eq "$(grep -c '^export LC_ALL=C' "$TWS")" "1" "bytes, not characters"
assert_eq "$(grep -c '^asdlc_home_from_plan_tree || exit 2' "$TWS")" "1" "moves to the main checkout once"
assert_eq "$(grep -c '^asdlc_refuse_test_modes "trap-write.sh"' "$TWS")" "1" "--conf and --fixtures refused outside tests"
for u in "trap-write.sh <BUG> <draft sha256> <record sha256>" "WROTE T-<n> to <KNOWN_TRAPS_PATH>" "never pre-approved" \
         "no command's" "allowed-tools and no agent's tools may mention" "copies plans/<BUG>/trap/draft.md once" \
         "ASDLC_TRAP_WRITE_TEST_SWAP=1" "ASDLC_TRAP_WRITE_TEST_RACE=1" "through asdlc_test_seam (lib.sh), the one gate" "(ignored otherwise)"; do
  assert_contains "$(printf '%s\n' "$hdr" | sed 's/^# *//' | tr '\n' ' ')" "$u" "header: $u"
done
for c in "#   0 written" "#   1 no config" "#   2 refused, nothing written"; do assert_contains "$ec" "$c" "Exit codes: $c"; done
assert_contains "$(grep '^usage()' "$TWS")" 'usage: trap-write.sh <BUG> <draft sha256> <record sha256>' "usage()"

t "no command's allowed-tools and no agent's tools name trap-write; no pre-approved rule covers it by prefix"
for f in "$P"/commands/*.md; do
  fm="$(sed -n '/^---$/,/^---$/p' "$f")"
  assert_not_contains "$fm" "trap-write" "$(basename "$f") front matter"
  for rule in $(printf '%s' "$fm" | grep -oE 'Bash\([^)]*\)' | sed -E 's/^Bash\(//; s/\)$//; s/:?\*$//'); do
    case '${CLAUDE_PLUGIN_ROOT}/jira/scripts/trap-write.sh' in "$rule"*) nok "$(basename "$f"): rule '$rule' covers trap-write.sh" ;; *) ok ;; esac
  done
done
for f in "$P"/agents/*.md; do
  assert_not_contains "$(sed -n '/^---$/,/^---$/p' "$f")" "trap-write" "$(basename "$f") front matter"
done
assert_eq "$(grep -rlF 'trap-write' "$P"/hooks "$P"/.claude-plugin "$ROOT"/.claude-plugin 2>/dev/null || true)" "" "no hook or manifest names it"

t "only trap-write.sh writes the known-traps file, through one mv (and the test-only race hook)"
writes() {  # <file>: its code lines that write to $KNOWN_TRAPS_PATH
  grep -vE '^[[:space:]]*#' "$1" | grep -E '(>|>>|mv[^;|]*|cp[^;|]*|tee[^;|]*|ln[^;|]*|rm[^;|]*)[[:space:]]+"?\$\{?KNOWN_TRAPS_PATH' || true
}
for f in "$P"/jira/scripts/*.sh "$P"/scripts/*.sh "$P"/hooks/*.sh "$ROOT"/shared/scripts/*.sh; do
  [ -f "$f" ] || continue
  case "$f" in "$TWS") continue ;; esac
  assert_eq "$(writes "$f")" "" "$(basename "$f") writes KNOWN_TRAPS_PATH"
done
want="$(cat <<'EOF_W'
if [ -n "$(asdlc_test_seam ASDLC_TRAP_WRITE_TEST_RACE flag)" ]; then printf 'raced\n' >> "$KNOWN_TRAPS_PATH"; fi
mv -f "$NEW" "$KNOWN_TRAPS_PATH" || die 1 "could not replace the known-traps file"
EOF_W
)"
assert_eq "$(writes "$TWS" | sed 's/^[[:space:]]*//')" "$want" "trap-write.sh's writes: the race hook and the one mv"
assert_contains "$(cat "$LIB")" "the human-only writer of a confirmed entry" "learn-lib.sh names the one writer"

t "one copy of the draft: read once, then hashed, checked and inserted from the copy"
assert_eq "$(printf '%s\n' "$code" | grep -c '"$DRAFT"' || true)" "3" "the draft path: the plain-file check, the one read, the test swap"
assert_eq "$(printf '%s\n' "$code" | grep -c 'cat < "$DRAFT" > "$COPY"' || true)" "1" "the one read"
assert_contains "$code" '[ "$(learn_hash "$COPY")" = "sha256:$DH" ]' "the hash is the copy's"
assert_contains "$code" 'learn_draft_check "$COPY" "$REC" "$PWD"' "the check is on the copy"
assert_contains "$code" "sed -n '2,6p' \"\$COPY\"" "the inserted lines are the copy's entry block, lines 2-6 only"
a="$(lnum 'cat < "$DRAFT" > "$COPY"')"; b="$(lnum 'ASDLC_TRAP_WRITE_TEST_SWAP')"; c="$(lnum 'learn_hash "$COPY"')"
[ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && ok || nok "copy ($a) < swap hook ($b) < hash ($c)"

t "one copy of the record: read once, then hashed, read and compared from the copy"
assert_eq "$(printf '%s\n' "$code" | grep -c '"$RECORD"' || true)" "2" "the record path: the plain-file check and the one read"
assert_eq "$(printf '%s\n' "$code" | grep -c 'cat < "$RECORD" > "$REC"' || true)" "1" "the one read"
assert_contains "$code" 'REC="$WORK/record"' "REC is the copy in the temp directory"
a="$(lnum 'cat < "$RECORD" > "$REC"')"
for s in '[ "$(learn_hash "$REC")" = "sha256:$RH" ]' 'learn_record_read "$REC"' 'learn_since_gather "$REC"' 'learn_draft_check "$COPY" "$REC"'; do
  n="$(lnum "$s")"; [ -n "$n" ] && [ "$a" -lt "$n" ] && ok || nok "after the one read: $s"
done
[ "$(lnum 'WORK="$(mktemp -d')" -lt "$a" ] && ok || nok "the temp directory is made before the record is read"

t "the checks come before the write, and the file is checked again just before the mv"
for s in 'learn_paths_ok "$ACCESS_RULES_PATH" "$KNOWN_TRAPS_PATH" "$PWD"' '[ "$(learn_hash "$REC")" = "sha256:$RH" ]' \
         'learn_since_gather "$REC" "$ACCESS_RULES_PATH" "$KNOWN_TRAPS_PATH" "$PWD"' '[ "$H0" = "$LR_TRAPS_HASH" ]' \
         'an entry for $BUG exists already' 'NEW="$(mktemp "$KD/.known-traps.XXXXXX")"'; do
  n="$(lnum "$s")"
  [ -n "$n" ] && [ "$n" -lt "$(lnum 'mv -f "$NEW" "$KNOWN_TRAPS_PATH"')" ] && ok || nok "before the mv: $s"
done
r="$(lnum '[ "$(learn_hash "$KNOWN_TRAPS_PATH")" = "$H0" ] || refuse')"; race="$(lnum 'ASDLC_TRAP_WRITE_TEST_RACE')"; mv="$(lnum 'mv -f "$NEW" "$KNOWN_TRAPS_PATH"')"
[ -n "$r" ] && [ "$race" -lt "$r" ] && [ "$r" -eq $((mv - 1)) ] && ok || nok "race hook ($race) < re-check ($r) < mv ($mv), the re-check right before"
assert_contains "$code" 'learn_path_ok "$KNOWN_TRAPS_PATH" "$PWD" && asdlc_plain_file "$KNOWN_TRAPS_PATH" &&' "the re-check walks the path again"
assert_contains "$code" 'KD="${KNOWN_TRAPS_PATH%/*}"' "the temp file is in the same directory"
assert_contains "$code" "trap 'rm -rf \"\$WORK\"; [ -z \"\$NEW\" ] || rm -f \"\$NEW\"' EXIT" "temp files removed on every way out"

t "test hooks only under ASDLC_TEST_FIXTURE_CHECK=1"
assert_eq "$(printf '%s\n' "$code" | grep -c 'test_hook' || true)" "0" "no private gate: the hooks go through asdlc_test_seam"
assert_eq "$(printf '%s\n' "$code" | grep -F 'ASDLC_TRAP_WRITE_TEST_' | grep -vcF 'if [ -n "$(asdlc_test_seam ASDLC_TRAP_WRITE_TEST_' || true)" "0" "each hook is read only through asdlc_test_seam"
assert_eq "$(printf '%s\n' "$code" | grep -c 'ASDLC_TEST_FIXTURE_CHECK' || true)" "0" "trap-write.sh reads the test gate only through asdlc_test_seam and asdlc_refuse_test_modes"

t "the rules come from learn-lib.sh: no path rule, draft parser or entry parser of its own"
assert_contains "$code" '. "$ASDLC_SHARED_SCRIPTS/learn-draft-lib.sh"' "sources learn-draft-lib.sh (which sources learn-lib.sh)"
for f in learn_paths_ok learn_path_ok learn_hash learn_record_read learn_since_gather learn_draft_check learn_traps; do
  assert_contains "$code" "$f " "uses $f"
done
assert_eq "$(printf '%s\n' "$code" | grep -cE 'LEARN_PATH_RE|LEARN_DRAFT_AWK|asdlc trap draft|A-Za-z0-9\._/-|caused by' || true)" "0" "no path regex, draft format or heading format of its own"
assert_contains "$code" 'where="$(learn_trap_insert_point "$SNAP")"' "where the entry goes is learn-draft-lib's insert point"
assert_eq "$(printf '%s\n' "$code" | grep -c 'LEARN_AWK\|_AWK=' || true)" "0" "no awk program of its own over the parsers"
ip="$(awk 'index($0, "learn_trap_insert_point() {") == 1 {on = 1} on {print} on && /^}/ {exit}' "$DLIB")"
assert_contains "$ip" '"$LEARN_AWK$LEARN_WHERE_AWK"' "the insert point is read with the parsers' own program"
assert_contains "$ip" 'marker="$LEARN_TRAPS_MARKER"' "and the parsers' marker"
assert_contains "$ip" 'head -c 1048576' "and their 1 MiB limit"
# LEARN_WHERE_AWK's END block uses what the parsers' END sets: keep those names and the entry heading rule in step.
lawk="$(sed -n "/^LEARN_AWK='/,/^}'/p" "$LIB")"
wawk="$(sed -n "/^LEARN_WHERE_AWK='/,/^}'/p" "$DLIB")"
for s in '{ s = $0; sub(/\r$/, "", s); L[NR] = s; n = NR }' 's = L[i]; fl[i] = infence' 'if (!fl[i] && trim(L[i]) == marker) { mk = i; break }' \
         'function trim(s)' 'if (s ~ /^##([ \t]|$)/) {'; do
  assert_contains "$lawk" "$s" "the parsers still set: $s"
done
assert_contains "$wawk" 'L[i] ~ /^##([ \t]|$)/' "the same entry heading rule"
assert_eq "$(printf '%s\n' "$lawk" | grep -cwE 'keep|pre|post|first|nl' || true)" "0" "LEARN_WHERE_AWK's own names are not the parsers'"

t "trap-write.sh prints only fixed shapes on stdout"
outs="$(printf '%s\n' "$code" | grep -E '(^|[^a-z_])(echo|printf|print) ' | grep -v '>&2' | grep -vF "printf '\\n'" || true)"
want="$(cat <<'EOF_P'
dup="$(learn_traps "$SNAP" | awk -F '\t' -v b="$BUG" '$3 == b && !d { print $1; d = 1 }')"
if [ -n "$(asdlc_test_seam ASDLC_TRAP_WRITE_TEST_RACE flag)" ]; then printf 'raced\n' >> "$KNOWN_TRAPS_PATH"; fi
echo "WROTE $LR_ID to $KNOWN_TRAPS_PATH"
EOF_P
)"
assert_eq "$(printf '%s\n' "$outs" | sed 's/^[[:space:]]*//')" "$want" "the print statements (the duplicate's id, the race hook, the WROTE line)"

t "the README has the script line and the exit-code row"
sl="$(grep -F -- '- `trap-write.sh` —' "$RM")"
assert_contains "$sl" '`<BUG> <draft sha256> <record sha256>`: **human only**' "script line"
assert_contains "$sl" 'No command'"'"'s `allowed-tools` and no agent'"'"'s `tools` may name it' "says it is never pre-approved"
assert_contains "$sl" 'It prints `WROTE T-<n> to <path>`' "the output line"
assert_contains "$(cat "$RM")" '| `trap-write.sh <BUG> <draft sha256> <record sha256>` (human only) | `0` written, prints `WROTE T-<n> to <path>`;' "exit-code row"

t "no private plan ids in the files of this change"
assert_eq "$(grep -nE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task|C[0-9]+\))' "$TWS" "$ROOT/tests/jira/test-trap-write.sh" "$ROOT/tests/jira/trap-common.sh" "$ROOT/tests/jira/test-pins-trap-write.sh" | grep -v 'grep -nE' || true)" "" "private ids"
assert_eq "$(grep -F 'trap-write' "$RM" "$ROOT/tests/jira/test-hygiene.sh" | grep -cE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' || true)" "0" "README and hygiene lines"

finish
