#!/usr/bin/env bash
# HUMAN ONLY. The one place a known-trap entry is written into the known-traps file (KNOWN_TRAPS_PATH),
# after a person has read the draft and confirmed it. It is in its own script so that "never
# pre-approved" is one plain rule: no command's allowed-tools and no agent's tools may mention
# trap-write.sh, and no pre-approved rule may cover it by prefix (tests/jira/test-hygiene.sh and
# tests/jira/test-pins-trap-write.sh check this). /asdlc:jira-trap calls it only after the person says
# yes, so the harness asks the human to confirm the call and shows the full hashes, which bind the
# write to the draft they were shown and to the gather record.
# Usage:
#   trap-write.sh <BUG> <draft sha256> <record sha256>
#       <draft sha256>   the hash known-traps.sh prepare printed (DRAFT T-<n> <BUG> sha256:<hex>)
#       <record sha256>  the hash known-traps.sh gather printed (record sha256:<hex>)
#       Each is sha256:<64 hex> or the bare 64 hex.
#   It copies plans/<BUG>/trap/draft.md once to a temp file and does everything from that copy: the
#   hash, the draft check (learn-lib.sh learn_draft_check, which also wants the id to be the next id
#   now) and the insert. It writes the entry block only (the heading and its four field lines, never the
#   guard test), newest first: after the marker line and one blank line; with no marker, before the
#   first entry heading outside code fences; with neither, at the end. The write is atomic (a temp file
#   in the same directory, then mv), and the file's hash is checked again just before the mv. Then:
#     WROTE T-<n> to <KNOWN_TRAPS_PATH>
# Shared options: --conf <file> | --fixtures <dir> (refused unless ASDLC_TEST_FIXTURE_CHECK=1)
# Refusals (exit 2, the known-traps file byte-identical), one line on stderr each:
#   the draft hash or the record hash differs; the draft breaks the draft format ("draft: <problem>"
#   lines); files changed since gather (a docs file or the working tree); an entry for <BUG> exists
#   already; KNOWN_TRAPS_PATH refused by the path rule (a symbolic link anywhere on it included),
#   missing or not a regular file, or over 1 MiB; the file changed between its read and the mv.
# Output: the WROTE line, ids, keys, hashes, fixed words and the path that passed the path rule; never a
# byte of the draft, the ticket or either docs file.
# Tests only, with ASDLC_TEST_FIXTURE_CHECK=1 (ignored otherwise):
#   ASDLC_TRAP_WRITE_TEST_SWAP=1  rewrites draft.md's Rule line just after the copy is taken
#   ASDLC_TRAP_WRITE_TEST_RACE=1  appends a line to the known-traps file just before the re-check
# Exit codes:
#   0 written
#   1 no config, or a step that should not fail did (git, a hash, a temp file, the write)
#   2 refused, nothing written: usage, a bad key or hash, --conf or --fixtures outside tests, not a
#     git repository, a refused docs path, a symlinked plans/<BUG> or trap/, no record, the record's
#     hash, files changed since gather, no draft, the draft's hash, draft problems, an entry for the
#     bug exists, the known-traps file missing or not a regular file or too large, or changed before
#     the mv
set -euo pipefail
export LC_ALL=C
_sd="${0%/*}"; [ "$_sd" != "$0" ] || _sd=.   # dirname "$0" without a process
. "$_sd/lib.sh"
. "$ASDLC_SHARED_SCRIPTS/learn-lib.sh"     # the path rule, hashes, record, since-gather, draft check, parsers
asdlc_home_from_plan_tree || exit 2   # from a plan worktree: work in the main checkout (worktree-lib.sh)
asdlc_init "$@"; set -- ${ASDLC_ARGS[@]+"${ASDLC_ARGS[@]}"}
asdlc_refuse_test_modes "trap-write.sh"

KT_MAX=1048576       # bytes of the known-traps file the parsers read; a larger file is refused
usage() { echo "usage: trap-write.sh <BUG> <draft sha256> <record sha256>" >&2; exit 2; }
die() { local c="$1"; shift; echo "trap-write.sh: $*" >&2; exit "$c"; }
refuse() { die 2 "refusing: $*; nothing was written"; }
die2() { refuse "$*"; }                                   # asdlc_plain_walk's die function
walk_fail() { exit 1; }                                   # only ever runs in a subshell
is_key() { ( asdlc_is_key "${1-}" ) && [ "${#1}" -le 64 ]; }
plain_file() { ( asdlc_plain_walk "$1" walk_fail ) >/dev/null 2>&1 && [ -f "$1" ] && [ ! -L "$1" ]; }
hex_of() {  # <sha256:hex or hex>: the 64 hex, or status 1
  local h="${1#sha256:}"
  [[ $h =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$h"
}
test_hook() { [ "${ASDLC_TEST_FIXTURE_CHECK:-}" = 1 ] && [ "${1:-}" = 1 ]; }

[ $# -eq 3 ] || usage
BUG="$1"
is_key "$BUG" || refuse "the bug must be a ticket key like PROJ-1"
DH="$(hex_of "$2")" || refuse "the draft hash must be sha256:<64 hex>"
RH="$(hex_of "$3")" || refuse "the record hash must be sha256:<64 hex>"

TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || TOP=""
[ -n "$TOP" ] || refuse "not in a git repository"
cd "$TOP"

rc=0; learn_paths_ok "$ACCESS_RULES_PATH" "$KNOWN_TRAPS_PATH" "$PWD" || rc=$?
case "$rc" in
  0) ;;
  1) refuse "ACCESS_RULES_PATH is refused by the path rule (refused)" ;;
  2) refuse "KNOWN_TRAPS_PATH is refused by the path rule (refused)" ;;
  *) refuse "ACCESS_RULES_PATH and KNOWN_TRAPS_PATH name the same file" ;;
esac

# The record gather wrote, unchanged, for this bug.
DIR="plans/$BUG/trap"
asdlc_plain_walk "$DIR" die2
REC="$DIR/record"
plain_file "$REC" || refuse "no record for $BUG: run gather first"
[ "$(learn_hash "$REC")" = "sha256:$RH" ] || refuse "the record is not the one gather wrote (its hash differs)"
learn_record_read "$REC" && [ "$LR_BUG" = "$BUG" ] || refuse "the record is not a record for $BUG"

# Nothing a drafter could change has changed since gather.
rc=0; out="$(learn_since_gather "$REC" "$ACCESS_RULES_PATH" "$KNOWN_TRAPS_PATH" "$PWD")" || rc=$?
case "$rc" in
  0) ;;
  1) refuse "files changed since gather: $out" ;;
  *) die 1 "could not compare the working tree with the record (git)" ;;
esac

plain_file "$KNOWN_TRAPS_PATH" || refuse "the known-traps file ($KNOWN_TRAPS_PATH) is missing or not a regular file"
[ "$(( $(wc -c < "$KNOWN_TRAPS_PATH") ))" -le "$KT_MAX" ] || refuse "the known-traps file is over 1 MiB"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/trap-write.XXXXXX")" || die 1 "could not make a temp directory"
NEW=""
trap 'rm -rf "$WORK"; [ -z "$NEW" ] || rm -f "$NEW"' EXIT

# One copy of the draft: what is hashed and checked is what is inserted.
DRAFT="$DIR/draft.md"
plain_file "$DRAFT" || refuse "no draft (a regular file) at $DRAFT"
COPY="$WORK/draft"
cat < "$DRAFT" > "$COPY" || die 1 "could not read the draft"
if test_hook "${ASDLC_TRAP_WRITE_TEST_SWAP:-}"; then
  awk 'NR == 5 { $0 = "Rule: swapped after the copy was taken" } 1' "$DRAFT" > "$WORK/swap" && cat "$WORK/swap" > "$DRAFT"
fi
[ "$(learn_hash "$COPY")" = "sha256:$DH" ] || refuse "the draft is not the one shown (its hash differs): run prepare again and confirm the new draft"
rc=0; out="$(learn_draft_check "$COPY" "$REC" "$PWD")" || rc=$?
if [ "$rc" -ne 0 ]; then
  { echo "trap-write.sh: refusing: the draft has problems; nothing was written:"; printf '%s\n' "$out"; } >&2
  exit 2
fi

# One copy of the known-traps file, the one gather hashed: the insert is built from it.
SNAP="$WORK/known-traps"
cat < "$KNOWN_TRAPS_PATH" > "$SNAP" || die 1 "could not read the known-traps file"
H0="$(learn_hash "$SNAP")" || die 1 "could not hash the known-traps file"
[ "$H0" = "$LR_TRAPS_HASH" ] || refuse "files changed since gather: the known-traps file"
dup="$(learn_traps "$SNAP" | awk -F '\t' -v b="$BUG" '$3 == b { print $1; exit }')"
[ -z "$dup" ] || refuse "an entry for $BUG exists already ($dup); one entry per bug"

# Where the entry goes, by learn-lib.sh's own reading of the file (its fences and its marker): this END
# block runs after the parsers' END, which has set L[] (the lines, CR dropped), n, fl[] (in a fence or a
# fence line) and mk (the marker's line, 0 when none). Prints "<lines kept> <blank before> <blank after>".
WHERE_AWK='
END {
  keep = 0; pre = 0; post = 0; nl = n + 0
  if (mk) {
    if (mk < nl && trim(L[mk + 1]) == "") keep = mk + 1; else { keep = mk; pre = 1 }
  } else {
    first = 0
    for (i = 1; i <= nl; i++) if (!fl[i] && L[i] ~ /^##([ \t]|$)/) { first = i; break }
    if (first) { keep = first - 1; if (keep > 0 && trim(L[keep]) != "") pre = 1 }
    else { keep = nl; if (nl > 0 && trim(L[nl]) != "") pre = 1 }
  }
  if (keep < nl) post = 1
  print keep " " pre " " post
}'
where="$(head -c "$KT_MAX" "$SNAP" | tr '\0' ' ' | awk -v op=where -v kind=traps -v marker="$LEARN_TRAPS_MARKER" "$LEARN_AWK$WHERE_AWK")" ||
  die 1 "could not read the known-traps file"
[[ $where =~ ^([0-9]+)\ ([01])\ ([01])$ ]] || die 1 "could not find where the entry goes"
KEEP="${BASH_REMATCH[1]}"; PRE="${BASH_REMATCH[2]}"; POST="${BASH_REMATCH[3]}"
NL_END=1   # the kept part ends in a newline: it does unless it is the whole file and that lacks a last one
if [ "$POST" = 0 ] && [ "$KEEP" -gt 0 ] && [ "$(( $(tail -c 1 "$SNAP" | wc -l) ))" -eq 0 ]; then NL_END=0; fi

# The new file, next to the old one, then the re-check, then the mv.
KD="${KNOWN_TRAPS_PATH%/*}"; [ "$KD" != "$KNOWN_TRAPS_PATH" ] || KD=.
NEW="$(mktemp "$KD/.known-traps.XXXXXX")" || die 1 "could not write in $KD"
{
  head -n "$KEEP" "$SNAP"
  [ "$NL_END" = 1 ] || printf '\n'
  [ "$PRE" = 0 ] || printf '\n'
  sed -n '2,6p' "$COPY"
  [ "$POST" = 0 ] || printf '\n'
  tail -n +"$((KEEP + 1))" "$SNAP"
} > "$NEW" || die 1 "could not write the new known-traps file"
mode="$(stat -c %a "$KNOWN_TRAPS_PATH" 2>/dev/null || stat -f %Lp "$KNOWN_TRAPS_PATH" 2>/dev/null)" || mode=""
if [[ $mode =~ ^[0-7]{3,4}$ ]]; then chmod "$mode" "$NEW" || die 1 "could not set the new file's mode"; fi

if test_hook "${ASDLC_TRAP_WRITE_TEST_RACE:-}"; then printf 'raced\n' >> "$KNOWN_TRAPS_PATH"; fi
learn_path_ok "$KNOWN_TRAPS_PATH" "$PWD" && plain_file "$KNOWN_TRAPS_PATH" &&
  [ "$(learn_hash "$KNOWN_TRAPS_PATH")" = "$H0" ] || refuse "the known-traps file changed while the entry was being written"
mv -f "$NEW" "$KNOWN_TRAPS_PATH" || die 1 "could not replace the known-traps file"
NEW=""
echo "WROTE $LR_ID to $KNOWN_TRAPS_PATH"
