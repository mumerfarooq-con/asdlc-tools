#!/usr/bin/env bash
# Pins for known-traps.sh and learn-lib.sh's known-trap draft pieces: documented where scripts are,
# read-only on the docs files, printing nothing of the ticket or the draft, and one source for each rule.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
KTS="$P/jira/scripts/known-traps.sh"
LIB="$P/scripts/learn-lib.sh"
DLIB="$P/scripts/learn-draft-lib.sh"
KLIB="$P/scripts/key-lib.sh"
RM="$P/jira/README.md"
hdr="$(sed -n '/^set -euo pipefail/q;p' "$KTS")"
ec="$(awk '/^# Exit codes/ {on = 1} /^set -euo pipefail/ {exit} on' "$KTS")"
code="$(grep -vE '^[[:space:]]*#' "$KTS")"
fn() { awk -v f="$1" 'index($0, f "() {") == 1 {on = 1} on {print} on && /^}/ {exit}' "$2"; }

t "known-traps.sh: a run script with the usage, the output lines and the exit codes in its header"
[ -x "$KTS" ] && ok || nok "not executable"
assert_eq "$(head -n1 "$KTS")" "#!/usr/bin/env bash" "shebang"
assert_eq "$(grep -c '^set -euo pipefail' "$KTS")" "1" "strict mode"
assert_eq "$(grep -c '^asdlc_home_from_plan_tree || exit 2' "$KTS")" "1" "moves to the main checkout once"
assert_eq "$(grep -c '^asdlc_refuse_test_modes "known-traps.sh"' "$KTS")" "1" "--conf and --fixtures refused outside tests"
a="$(grep -n '^asdlc_init ' "$KTS" | cut -d: -f1)"; b="$(grep -n '^asdlc_refuse_test_modes ' "$KTS" | cut -d: -f1)"
[ -n "$a" ] && [ "$b" = $((a + 1)) ] && ok || nok "the test-mode refusal right after asdlc_init ($a, $b)"
for u in "known-traps.sh next-id" "known-traps.sh gather <BUG> [--cause <KEY>] [--fix <commit>]" "known-traps.sh prepare <BUG> <record sha256>" \
         "GATHER <BUG>: next T-<n>; cause <k> (<m> with a plan); related <r>; fix diff <l> lines; context fetched <date>; record sha256:<hex>" \
         "DRAFT T-<n> <BUG> sha256:<hex>" "pass --cause <KEY> if it was linked later" "pass --fix <commit>" "files changed since gather"; do
  assert_contains "$hdr" "$u" "header: $u"
done
assert_contains "$hdr" "not found in the last 500 commits of <TARGET_BRANCH>; pass --fix <commit>" "header: the merge-window hint"
for c in "#   0 printed" "#   1 no config" "#   2 refused" "--conf or --fixtures outside tests" "the known-traps
#     file missing" "an entry for <BUG> in the known-traps file" "#   3 gather: no plan file and no context" "#   4 gather: a plan file and no context"; do
  assert_contains "$ec" "$c" "Exit codes: $c"
done
assert_contains "$(grep '^usage()' "$KTS")" "next-id | gather <BUG> [--cause <KEY>] [--fix <commit>] | prepare <BUG> <record sha256>" "usage()"

t "known-traps.sh reads the docs files and never writes them; the rules come from learn-lib.sh and learn-draft-lib.sh"
assert_eq "$(printf '%s\n' "$code" | grep -cE '(>|>>|mv[^;|]*|cp[^;|]*|tee[^;|]*)[[:space:]]*"?\$(KNOWN_TRAPS_PATH|ACCESS_RULES_PATH)' || true)" "0" "no write to either docs file"
assert_contains "$code" '. "$ASDLC_SHARED_SCRIPTS/learn-draft-lib.sh"' "sources learn-draft-lib.sh (which sources learn-lib.sh)"
for f in learn_paths_ok learn_path_ok learn_next_id learn_hash learn_tree_fingerprint learn_record_write learn_record_read learn_since_gather learn_draft_check; do
  assert_contains "$code" "$f " "uses $f"
done
assert_eq "$(printf '%s\n' "$code" | grep -c 'trap-draft\|LEARN_DRAFT_AWK\|LEARN_PATH_RE' || true)" "1" "no draft parser or path regex of its own (the one temp file name only)"
assert_contains "$code" '"$JC" links "$bug"' "the causes come from jira-context.sh links"
assert_contains "$code" '"$ASDLC_SHARED_SCRIPTS/impact-core.sh" --secret-globs' "the secret files come from the one list"
assert_eq "$(printf '%s\n' "$code" | grep -cE 'asdlc_http|curl|mcp-request|jira-context.sh fetch|"\$JC" fetch' || true)" "0" "no network and no fetch"
assert_contains "$(fn cmd_gather "$KTS")" 'if ! asdlc_plain_file "plans/$bug/context.md"; then' "gather looks for the context before anything is written"
assert_contains "$(fn cmd_gather "$KTS")" 'exit 4' "a plan with no context is 4"
assert_contains "$(fn cmd_prepare "$KTS")" 'files changed since gather: $out' "prepare names what changed"
assert_contains "$(fn need_paths "$KTS")" 'is missing: create it with /asdlc:jira-setup' "gather and prepare refuse a missing known-traps file"
assert_eq "$(printf '%s\n' "$code" | grep -c '^  need_paths$')" "2" "need_paths runs in gather and prepare"
g="$(fn cmd_gather "$KTS")"
d="$(printf '%s\n' "$g" | grep -nF 'exists already ($k); one entry per bug' | cut -d: -f1)"; x="$(printf '%s\n' "$g" | grep -nF 'if ! asdlc_plain_file "plans/$bug/context.md"' | cut -d: -f1)"
[ -n "$d" ] && [ -n "$x" ] && [ "$d" -lt "$x" ] && ok || nok "the one-entry-per-bug refusal comes before the context check ($d, $x)"
assert_contains "$g" 'learn_traps "$KNOWN_TRAPS_PATH"' "the duplicate check reads the entries with learn_traps"
assert_contains "$g" 'the merge was not found in the last $MERGE_WINDOW commits of $TARGET_BRANCH' "a merge-window miss says so"
assert_eq "$(grep -c '^asdlc_plain_file() {.*\[ -f "$1" \] && \[ ! -L "$1" \]' "$KLIB")" "1" "asdlc_plain_file (key-lib.sh, shared with trap-write.sh) refuses a symlink"
assert_eq "$(cat "$KTS" "$P/jira/scripts/trap-write.sh" | grep -cE '^(is_key|plain_file|hex_of|walk_fail)\(\)')" "0" "the trap scripts keep no private copy of the shared helpers"
assert_contains "$(fn merged_by "$KTS")" 'git rev-list --first-parent -n "$MERGE_WINDOW"' "the merged-branch rule searches the first-parent line"
assert_contains "$code" 'MERGE_WINDOW=500' "over the last 500 commits"
assert_contains "$code" 'FIX_MAX=307200' "the fix diff is cut at 300 KB"
assert_eq "$(printf '%s\n' "$code" | grep -c 'ASDLC_TEST_MERGE_WINDOW')" "1" "the window seam is on one code line"
assert_eq "$(printf '%s\n' "$code" | grep 'ASDLC_TEST_MERGE_WINDOW' | grep -c 'asdlc_test_seam ASDLC_TEST_MERGE_WINDOW int')" "1" "the window seam is read only through asdlc_test_seam"
assert_eq "$(printf '%s\n' "$code" | grep -c 'ASDLC_TRAP_TODAY\|ASDLC_TEST_FIXTURE_CHECK' || true)" "3" "known-traps.sh names the date seam and the test gate on three code lines (the seam call, its refusal and the message)"
assert_eq "$(printf '%s\n' "$code" | grep -c 'MERGE_WINDOW=')" "2" "MERGE_WINDOW is assigned twice (the default and the seam)"
assert_contains "$hdr" "Tests only: ASDLC_TEST_MERGE_WINDOW=<n>" "header: the window seam"

t "known-traps.sh prints only fixed shapes on stdout"
outs="$(printf '%s\n' "$code" | grep -E '^[[:space:]]*(echo|printf) ' | grep -v '>&2' | grep -v '^[[:space:]]*echo "- ' | grep -v '^[[:space:]]*echo "#\|^[[:space:]]*echo$\|^[[:space:]]*echo "Written by' || true)"
assert_eq "$(printf '%s\n' "$outs" | sed 's/^[[:space:]]*//')" 'printf '"'%s\\n'"' "$m"
echo "$d"
echo "GATHER $bug: no context for $bug and a plan exists (${st:-UNKNOWN}): re-plan it with /asdlc:jira-run, or run /asdlc:jira-trap after it is planned"
echo "GATHER $bug: no context and no plan file: fetch the ticket, then gather again"
echo "GATHER $bug: next $nid; $cpart; related $nrel; $fpart; context fetched $fdate; record $rh"
echo "DRAFT $LR_ID $bug $dh"' "the print statements (inputs.md lines aside)"

t "learn-draft-lib.sh: the draft pieces are in its header, print no draft text, and leave no shell option"
lh="$(sed -n '/^_ldl=/q;p' "$DLIB")$(sed -n '/^LEARN_PATH_RE=/q;p' "$LIB")"   # the draft lib's header, and the path rule's (learn_guard_path_ok)
for f in "learn_next_id <traps file>" "learn_hash <file>" "learn_tree_fingerprint <access path> <traps path> [<root>]" \
         "learn_record_write <file> <bug> <id> <date> <causes>" "learn_record_read <file>" "learn_since_gather <record> <access path> <traps path> [<root>]" \
         "learn_draft_check <draft> <record> [<root>]" "learn_guard_path_ok <path> [<root>]" "asdlc trap record v1" "<!-- asdlc trap draft v1 | bug <BUG> | id T-<n> -->"; do
  assert_contains "$lh" "$f" "header: $f"
done
assert_contains "$lh" "learn_trap_insert_point <traps file>" "header: learn_trap_insert_point"
for f in learn_next_id learn_hash learn_tree_fingerprint learn_record_write learn_record_read learn_since_gather learn_draft_check learn_guard_path_ok learn_trap_insert_point; do
  assert_eq "$(cat "$LIB" "$DLIB" | grep -c "^$f() {")" "1" "$f defined once"
done
awkp="$(sed -n "/^LEARN_DRAFT_AWK='/,/^}'/p" "$DLIB")"
assert_eq "$(printf '%s\n' "$awkp" | grep -oE 'print [^;}]*' | sort | tr '\n' '|')" 'print "Q " p|print "draft: " m|' "the draft check prints problems and the path only"
assert_contains "$(fn learn_next_id "$DLIB")" 'learn_trap_ids' "next id counts every heading, valid or not"
assert_contains "$(fn learn__tree_manifest "$DLIB")" "for f in .claude .asdlc; do" "the fingerprint walks .claude/ and .asdlc/, ignored or not"
assert_contains "$(fn learn__tree_manifest "$DLIB")" "CLAUDE.md CLAUDE.local.md" "and CLAUDE.md"
assert_eq "$(fn learn__tree_manifest "$DLIB" | grep -c "':(exclude)plans' ':(exclude)prds'")" "4" "plans/ and prds/ never count (diff, untracked)"
assert_contains "$(fn learn_draft_check "$DLIB")" 'learn_guard_path_ok "$p" "$root"' "the guard test path goes through the path rule"
assert_contains "$awkp" 'the heading cause is not one the record allows' "the cause is checked against the record"
# The split: no draft-flow function in learn-lib.sh, nothing of the match flow in learn-draft-lib.sh.
assert_eq "$(grep -cE '^(learn_(next_id|trap_insert_point|hash|tree_fingerprint|record_write|record_read|since_gather|draft_check)|learn__(sha|fp_list|tree_manifest|key_ok|causes_ok|rpath_ok|dochash_ok))\(\) \{' "$LIB" || true)" "0" "learn-lib.sh defines no function of the draft flow"
assert_eq "$(grep -cE '^(learn_(match|traps|trap_ids|access|count|traps_check|access_check|path_ok|paths_ok|guard_path_ok)|learn__(match_run|awk|path_rule|die))\(\) \{' "$DLIB" || true)" "0" "learn-draft-lib.sh defines nothing of the match, parser or path flow"
assert_eq "$(bash -c ". '$DLIB'; echo \$-")" "$(bash -c 'echo $-')" "sourcing leaves the shell options alone"

t "the README has the script line and the exit-code rows"
assert_contains "$(grep -F -- '- `known-traps.sh` —' "$RM")" "next-id | gather <BUG> [--cause <KEY>] [--fix <commit>] | prepare <BUG> <record sha256>" "script line"
for r in '| `known-traps.sh next-id` | `0` printed;' '| `known-traps.sh gather <BUG> [--cause <KEY>] [--fix <commit>]` | `0` written' '| `known-traps.sh prepare <BUG> <record sha256>` | `0` prints `DRAFT T-<n> <BUG> sha256:<hex>`'; do
  assert_contains "$(cat "$RM")" "$r" "exit-code row: $r"
done
assert_contains "$(grep -F -- '- `known-traps.sh` —' "$RM")" "never a byte of the ticket, a plan, the diff or the draft" "the README says what is never printed"
assert_contains "$(grep -F -- '- `learn-draft-lib.sh` —' "$RM")" "learn_draft_check" "the learn-draft-lib line names the draft pieces"

t "the trap fixtures use synthetic keys and neutral words only"
TF="$ROOT/tests/jira/fixtures/trap"
keys="$(cat "$TF"/*.md "$TF"/docs/*.md "$TF"/repo/* | grep -oE '[A-Z][A-Z0-9_]*-[0-9]+' | LC_ALL=C sort -u | tr '\n' ' ')"
assert_eq "$keys" "PROJ-1 PROJ-2 PROJ-3 PROJ-7 T-001 T-004 T-005 T-050 " "keys and ids"

t "no private plan ids in the files of this change"
files="$KTS $LIB $DLIB $KLIB $ROOT/tests/jira/test-known-traps-gather.sh $ROOT/tests/jira/test-known-traps-prepare.sh $ROOT/tests/jira/trap-common.sh $ROOT/tests/jira/test-pins-known-traps.sh $(find "$ROOT/tests/jira/fixtures/trap" -type f | tr '\n' ' ')"
assert_eq "$(grep -nE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' $files || true)" "" "private ids"
assert_eq "$(grep -F 'known-traps.sh' "$RM" | grep -cE '(D-[A-Z]+[0-9]+|OPEN-[0-9]+|S[0-9] Task)' || true)" "0" "README lines"

finish
