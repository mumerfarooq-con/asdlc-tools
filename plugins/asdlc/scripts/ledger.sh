#!/usr/bin/env bash
# Reads the run ledger of the current repository (written by ledger-lib.sh). Run by a person; no command pre-approves it.
# It only reads: it never deletes, edits or creates anything.
#
#   ledger.sh digest [--id <ID>] [--since <YYYY-MM-DD>]   plain-text summary of the phases and counts below
#   ledger.sh check                                       off, ok (line and file count), or what is wrong
#   ledger.sh path                                        prints the ledger file path
#
# --id takes a ticket key as is; any other id (a PRD basename, a review id) is hashed the way the writer hashes it
# (asdlc_ledger_id). A -s<k> slice suffix is ignored when events are matched and grouped. --since keeps events at or after
# that UTC day. digest reads ledger*.jsonl (the live file and the rotated ones; symlinks and non-regular files are skipped),
# works even when the ledger is off, skips every line that is not a valid event (invalid JSON, wrong v, unknown ev, a missing
# or mistyped key, a bad timestamp; extra keys are tolerated) and says how many it skipped. Events are ordered by their
# timestamp, ties by file order. It needs jq. Output holds counts, minutes, ticket keys and hashed ids only: there is no
# ticket text in the ledger.
#
# Phases (times in minutes; count and median, per id, then overall; negative durations are dropped):
#   planning          = the last `impact_scan pass=1` of the id that lies after the id's previous `plan_stamp` (any, when
#                       there is none) and before this `plan_stamp` -> this `plan_stamp`. No such scan: no sample.
#   stamp to execute  = `plan_stamp` -> the first `plan_status to=executing` of the id after it (includes the human's wait;
#                       there is no approval event by design), only when no other `plan_stamp` of the id lies between
#                       them: a stamp superseded by a re-stamp gets no sample.
#   task build        = for each `plan_log role=test verdict=pass` of a task: from the later of the id's previous
#                       `plan_log role=test verdict=pass` (the end of the previous task, any task; each task also logs an
#                       executor and a review line, which do not start or stop the clock) and the latest
#                       `plan_status to=executing` -> it (the clock resets at every `to=executing`, so slice and crash gaps
#                       are not counted).
#   AI review         = `review_mode` of the id -> the next `plan_status to=done` or `to=waiting` of it (ids joined after
#                       stripping -s<k>).
# Counts: per-role verdicts (executor blocked, review changes_requested, test fail, and every other role/verdict seen),
# tier mix (the last `review_tier` per id), review modes, review_queue invocations and how many were full (invocations, not
# runs), ticket-check results.
#
# Exit codes:
#   0  digest printed (also when there is no ledger yet), check ok or off, path printed
#   1  check found a problem; path: the ledger is off or its location cannot be resolved; digest: location unresolvable or a
#      symlink where the ledger directory is
#   2  usage (unknown command or option, missing or bad value), or jq is not installed
set -euo pipefail

SELF_DIR="${BASH_SOURCE[0]%/*}"; [ "$SELF_DIR" != "${BASH_SOURCE[0]}" ] || SELF_DIR=.
# shellcheck source=ledger-lib.sh
. "$SELF_DIR/ledger-lib.sh"

usage() {
  echo "usage: ledger.sh digest [--id <ID>] [--since <YYYY-MM-DD>] | check | path" >&2
  exit 2
}

# Sets L_ROOT, L_DIR (the ledger directory) and L_FILE. Returns 1 with the reason in L_ERR when it cannot be resolved.
locate() {
  local slug
  L_ERR=""
  asdlc_ledger_root || { L_ERR="no ledger root: HOME is unset and ASDLC_LEDGER_HOME is not an absolute path"; return 1; }
  slug="$(asdlc_ledger_slug)" || { L_ERR="not in a git work tree (or no repository identity)"; return 1; }
  L_ROOT="$ASDLC_LEDGER__R"; L_DIR="$L_ROOT/$slug"; L_FILE="$L_DIR/ledger.jsonl"
}

# Sets L_FILES (an array): the regular, non-symlink ledger*.jsonl files, rotated ones first, the live one last.
list_files() {
  local f
  L_FILES=()
  for f in "$L_DIR"/ledger.[0-9]*.jsonl "$L_FILE"; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case "${f##*/}" in ledger.jsonl) ;; *) [[ ${f##*/} =~ ^ledger\.[0-9]+\.[0-9]+\.jsonl$ ]] || continue ;; esac
    L_FILES+=("$f")
  done
}

cmd_path() {
  [ $# -eq 0 ] || usage
  asdlc_ledger_on || { echo "ledger is off" >&2; exit 1; }
  asdlc_ledger_path || { echo "ledger location cannot be resolved" >&2; exit 1; }
}

cmd_check() {
  [ $# -eq 0 ] || usage
  if ! asdlc_ledger_on; then echo "ledger: off"; exit 0; fi
  local f lines=0 files=0 n
  if ! locate; then echo "ledger: broken - $L_ERR"; exit 1; fi
  if [ -L "$L_ROOT" ]; then echo "ledger: broken - the ledger root is a symlink"; exit 1; fi
  if [ -e "$L_ROOT" ] && [ ! -d "$L_ROOT" ]; then echo "ledger: broken - the ledger root is not a directory"; exit 1; fi
  if [ -L "$L_DIR" ]; then echo "ledger: broken - the repository directory is a symlink"; exit 1; fi
  if [ -e "$L_DIR" ] && [ ! -d "$L_DIR" ]; then echo "ledger: broken - the repository directory is not a directory"; exit 1; fi
  if [ -d "$L_DIR" ] && [ ! -w "$L_DIR" ]; then echo "ledger: broken - the repository directory is not writable"; exit 1; fi
  for f in "$L_DIR"/ledger.jsonl "$L_DIR"/ledger.[0-9]*.jsonl; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    if [ -L "$f" ]; then echo "ledger: broken - ${f##*/} is a symlink"; exit 1; fi
    if [ ! -f "$f" ]; then echo "ledger: broken - ${f##*/} is not a regular file"; exit 1; fi
    if [ ! -w "$f" ]; then echo "ledger: broken - ${f##*/} is not writable"; exit 1; fi
    n="$(wc -l < "$f")"; n="${n//[[:space:]]/}"
    lines=$((lines + ${n:-0})); files=$((files + 1))
  done
  echo "ledger: ok - $lines line(s) in $files file(s)"
  exit 0
}

# Sets TYPES_JSON ({key: "s"|"n"}) and REQS_JSON ({event: [required keys]}) from the writer's own event table
# (asdlc_ledger__table in ledger-lib.sh), so the reader and the writer cannot drift apart.
build_tables() {
  local ev spec k rule req tj="" rj="" rl
  for ev in impact_scan plan_stamp plan_status plan_log ticket_check review_mode review_tier review_queue; do
    asdlc_ledger__table "$ev" || { echo "ledger.sh: the event table has no $ev" >&2; exit 1; }
    rl=""
    for spec in $ASDLC_LEDGER__T; do
      k="${spec%%:*}"; rule="${spec#*:}"; req=0
      case "$rule" in *'!') req=1; rule="${rule%!}" ;; esac
      case "$rule" in int) tj="$tj\"$k\":\"n\"," ;; *) tj="$tj\"$k\":\"s\"," ;; esac
      [ "$req" -eq 0 ] || rl="$rl\"$k\","
    done
    rj="$rj\"$ev\":[${rl%,}],"
  done
  TYPES_JSON="{${tj%,}}"; REQS_JSON="{${rj%,}}"
}

# The jq program. Input: the raw lines of the ledger files (jq -nR, inputs). Variables: $id (base id or ""), $since ("" or a
# day), $types and $reqs (from build_tables). Every printed value is a count, a number, or a word that passed `safe`.
read -r -d '' DIGEST_JQ <<'JQ' || true
def base: sub("-s[0-9]+$"; "");
def isstr: type == "string";
def isnum: type == "number" and . == floor and . >= 0;
def types: $types;
def reqs: $reqs;
def valid:
  . as $o
  | type == "object" and .v == 1
  and (.at | isstr and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") and (try (fromdateiso8601 | true) catch false))
  and (.ev | isstr) and (reqs | has($o.ev))
  and all(reqs[$o.ev][]; . as $k | $o | has($k))
  and all($o | to_entries[]; (types[.key] // null) as $t
      | $t == null or ($t == "s" and (.value | isstr)) or ($t == "n" and (.value | isnum)))
  and (($o.id // "x") | test("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z"));
# A word from the file is printed only when it passes the writer's enum rule; anything else shows as "?".
def isenum: isstr and test("\\A[a-z][a-z0-9_-]{0,31}\\z");
def safe: if isenum then . else "?" end;
def ts: fromdateiso8601;
def m: (. / 60 * 10 | round) as $r | "\($r / 10 | floor).\($r % 10)";
def med: sort | length as $n | if $n == 0 then null elif $n % 2 == 1 then .[($n - 1) / 2] else (.[$n / 2 - 1] + .[$n / 2]) / 2 end;
def phase($label): if length == 0 then "  \($label): none" else "  \($label): n=\(length) median=\(med | m) min" end;
def phases:
  . as $E
  | {
    planning: [ range(0; length) as $i | $E[$i] | select(.ev == "plan_stamp") | . as $s
      | ([range(0; $i) | select($E[.].ev == "plan_stamp")] | last // -1) as $ps
      | ([range($ps + 1; $i) | $E[.] | select(.ev == "impact_scan" and .pass == 1)] | last) as $c
      | select($c != null) | (($s.at | ts) - ($c.at | ts)) | select(. >= 0) ],
    s2e: [ range(0; length) as $i | $E[$i] | select(.ev == "plan_stamp") | . as $s
      | ([range($i + 1; $E | length) | select($E[.].ev == "plan_status" and $E[.].to == "executing")] | first) as $xi
      | select($xi != null and ([range($i + 1; $xi) | select($E[.].ev == "plan_stamp")] | length) == 0)
      | $E[$xi] as $x | (($x.at | ts) - ($s.at | ts)) | select(. >= 0) ],
    build: [ range(0; length) as $i | $E[$i] | select(.ev == "plan_log" and .role == "test" and .verdict == "pass") | . as $l
      | ([$E[0:$i][] | select(.ev == "plan_log" and .role == "test" and .verdict == "pass")] | last) as $p
      | ([$E[0:$i][] | select(.ev == "plan_status" and .to == "executing")] | last) as $x
      | ([$p, $x] | map(select(. != null) | .at | ts) | max) as $st
      | select($st != null) | (($l.at | ts) - $st) | select(. >= 0) ],
    review: [ range(0; length) as $i | $E[$i] | select(.ev == "review_mode") | . as $r
      | ([$E[$i + 1:][] | select(.ev == "plan_status" and (.to == "done" or .to == "waiting"))] | first) as $x
      | select($x != null) | (($x.at | ts) - ($r.at | ts)) | select(. >= 0) ]
  };
def counts($evs; $q):
  ("  verdicts (role verdict):"),
  (([$evs[] | select(.ev == "plan_log")] | group_by((.role | safe) + " " + (.verdict | safe)) | map("    \(.[0].role | safe) \(.[0].verdict | safe): \(length)")) as $v
    | if ($v | length) == 0 then "    none" else $v[] end),
  ("  tier (last review_tier per id):"),
  (([$evs[] | select(.ev == "review_tier")] | group_by(.id) | map(last) | group_by(.tier | safe) | map("    \(.[0].tier | safe): \(length)")) as $v
    | if ($v | length) == 0 then "    none" else $v[] end),
  ("  review modes:"),
  (([$evs[] | select(.ev == "review_mode")] | group_by(.mode | safe) | map("    \(.[0].mode | safe): \(length)")) as $v
    | if ($v | length) == 0 then "    none" else $v[] end),
  (if $q then "  review queue: \([$evs[] | select(.ev == "review_queue")] | length) invocation(s), \([$evs[] | select(.ev == "review_queue" and .full == 1)] | length) full" else empty end),
  ("  ticket checks:"),
  (([$evs[] | select(.ev == "ticket_check")] | group_by(.result | safe) | map("    \(.[0].result | safe): \(length)")) as $v
    | if ($v | length) == 0 then "    none" else $v[] end);
[inputs | select(test("[^[:space:]]"))] as $lines
| [ $lines[] | (try fromjson catch null) | select(try valid catch false) ] as $ok
| ($lines | length) as $nl
| ([ $ok[] | [.role, .verdict, .tier, .mode, .result | select(. != null) | select(isenum | not)] | length ] | add // 0) as $bad
| ($ok | . as $a | [range(0; length) | . as $i | $a[$i] + {_i: $i}] | sort_by([.at, ._i])) as $all
| [ $all[] | select(($since == "" or .at >= ($since + "T00:00:00Z"))
    and ($id == "" or (((.id // "") | base) == $id))) ] as $evs
| ($evs | map(select(.id != null)) | group_by(.id | base)) as $groups
| ($groups | map({id: (.[0].id | base), ph: phases, evs: .})) as $per
| "ledger digest: \($evs | length) event(s)" + (if $since != "" then " since \($since)" else "" end)
  + (if $id != "" then " for id \($id)" else "" end)
  + (if $nl > ($ok | length) then ", \($nl - ($ok | length)) invalid line(s) skipped" else "" end)
  + (if $bad > 0 then ", \($bad) invalid value(s) shown as ?" else "" end),
  ($per[] | "", "id \(.id)", (.ph.planning | phase("planning")), (.ph.s2e | phase("stamp to execute")),
     (.ph.build | phase("task build")), (.ph.review | phase("AI review")), counts(.evs; false)),
  (if $id == "" then
     "", "overall (\($per | length) id(s))",
     ([$per[].ph.planning[]] | phase("planning")), ([$per[].ph.s2e[]] | phase("stamp to execute")),
     ([$per[].ph.build[]] | phase("task build")), ([$per[].ph.review[]] | phase("AI review")), counts($evs; true)
   else empty end)
JQ

cmd_digest() {
  local id="" since="" have_id=0 have_since=0 d f
  while [ $# -gt 0 ]; do
    case "$1" in
      --id) [ "$have_id" -eq 0 ] && [ $# -ge 2 ] || usage; have_id=1; id="$2"; shift 2 ;;
      --since) [ "$have_since" -eq 0 ] && [ $# -ge 2 ] || usage; have_since=1; since="$2"; shift 2 ;;
      *) usage ;;
    esac
  done
  if [ "$have_id" -eq 1 ]; then
    id="$(asdlc_ledger_id "$id")" || { echo "ledger.sh: --id is not a usable id" >&2; exit 2; }
    if [[ $id =~ ^(.*)-s[0-9]+$ ]]; then id="${BASH_REMATCH[1]}"; fi   # only a trailing -s<k> is dropped
  fi
  if [ "$have_since" -eq 1 ]; then
    [[ $since =~ ^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]] || { echo "ledger.sh: --since must be YYYY-MM-DD" >&2; exit 2; }
  fi
  command -v jq >/dev/null 2>&1 || { echo "ledger.sh: jq is required" >&2; exit 2; }
  locate || { echo "ledger.sh: $L_ERR" >&2; exit 1; }
  if [ -L "$L_ROOT" ] || [ -L "$L_DIR" ]; then echo "ledger.sh: the ledger directory is a symlink" >&2; exit 1; fi
  list_files
  if [ "${#L_FILES[@]}" -eq 0 ]; then echo "ledger digest: no ledger found for this repository"; exit 0; fi
  build_tables
  # Each file is read on its own and ends with a newline (awk 1), so a last line cut short never merges with the next file.
  d="$(for f in "${L_FILES[@]}"; do awk 1 "$f"; done | jq -nRr --arg id "$id" --arg since "$since" --argjson types "$TYPES_JSON" --argjson reqs "$REQS_JSON" "$DIGEST_JQ")" || { echo "ledger.sh: jq failed" >&2; exit 1; }
  printf '%s\n' "$d"
}

[ $# -ge 1 ] || usage
cmd="$1"; shift
case "$cmd" in
  digest) cmd_digest "$@" ;;
  check) cmd_check "$@" ;;
  path) cmd_path "$@" ;;
  *) usage ;;
esac
