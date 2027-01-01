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
# works even when the ledger is off, skips a file over 20 MiB or one it cannot read (note on stderr; when nothing is left it says
# so, not "no ledger found"; check notes them too and still exits 0 for a big file), skips every line that is not a valid event (invalid JSON, wrong v, unknown ev, a missing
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
# Pairing is done over ALL events of an id; --since then keeps the samples whose END event is on or after that day (a phase that
# starts before the day and ends on it counts). Re-review overlap: when a plan is reviewed again before it is done, each
# `review_mode` pairs with the same end event, so the AI review samples overlap and their sum is not elapsed time.
# Approval edits (first `approval_edit` per id and stamp, taken over all events before any filter; then --id and --since filter
# by the event): plans approved with planner edits (sections > 0) vs without, median sections and lines over the edited plans
# only (those with sections > 0), total changed lines per required section and how many plans touched each, answered questions and accepted critic rows (forced by approval, not planner errors, so they are not
# in sections), and "stale copy" = the stamp matches no `plan_stamp` sha of the id (or has no stamp).
# Counts: per-role verdicts (executor blocked, review changes_requested, test fail, and every other role/verdict seen),
# tier mix (the last `review_tier` per id), review modes, review_queue invocations and how many were full (invocations, not
# runs), ticket-check results, and review tours (`review_tour`, per id and overall, filtered by their own time): tours with outcomes,
# hunks answered, counts per outcome (match, partly, mismatch-code, mismatch-reader, mismatch undecided), tours with plain hunks
# (no outcomes, counted apart), and the code mismatches with the AI risk tier at the time (a PR-level proxy, not a rating of
# the hunk): each tour pairs with the latest `review_tier`
# of the same base id at or before the tour's own time (taken over all events, before --since); an exit=3 tier, or no tier, shows as
# "no report". Tours before 1.30.0 are not in the ledger.
# Review tests (`review_tests`, written by review-tests.sh summary since 1.31.0): one line, only when there are any, with the runs by
# result (ran, environment, none or not run) and the new and pre-existing failures summed.
#
# Exit codes:
#   0  digest printed (also when there is no ledger yet), check ok or off (also with a skipped-file note), path printed
#   1  check found a problem (its location cannot be resolved, a symlink, not a directory, not owned by you, not writable, the
#      live file not a regular file, a rotated-name entry that is a symlink, not a regular file or not readable, a file not writable;
#      a file over 20 MiB is only noted, not a problem); path: the ledger is
#      off or its location cannot be resolved; digest: location unresolvable or a symlink where the ledger directory is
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

# Sets L_FILES (an array): the regular, non-symlink ledger files, rotated ones first (asdlc_ledger_rotated, the one rotated-name
# rule), the live one last. A file over 20 MiB, or one that cannot be read, is left out with a note on stderr (a reader must not
# load a runaway file, and an unreadable one never aborts a digest); L_SKIP counts them.
list_files() {
  local n f sz
  L_FILES=(); L_SKIP=0
  while IFS= read -r n; do
    [ -z "$n" ] || L_FILES+=("$L_DIR/$n")
  done < <(asdlc_ledger_rotated "$L_DIR")
  if [ -f "$L_FILE" ] && [ ! -L "$L_FILE" ]; then L_FILES+=("$L_FILE"); fi
  local kept=()
  for f in ${L_FILES[@]+"${L_FILES[@]}"}; do
    if [ ! -r "$f" ]; then echo "note: skipped ${f##*/} (not readable)" >&2; L_SKIP=$((L_SKIP + 1)); continue; fi
    sz="$(wc -c < "$f" 2>/dev/null)" || sz=0; sz="${sz//[[:space:]]/}"
    if [ "${sz:-0}" -gt 20971520 ]; then echo "note: skipped ${f##*/} (over 20 MiB)" >&2; L_SKIP=$((L_SKIP + 1)); continue; fi
    kept+=("$f")
  done
  L_FILES=(${kept[@]+"${kept[@]}"})
}

cmd_path() {
  [ $# -eq 0 ] || usage
  asdlc_ledger_on || { echo "ledger is off" >&2; exit 1; }
  asdlc_ledger_path || { echo "ledger location cannot be resolved" >&2; exit 1; }
}

cmd_check() {
  [ $# -eq 0 ] || usage
  if ! asdlc_ledger_on; then echo "ledger: off"; exit 0; fi
  local f lines=0 files=0 n st
  if st="$(asdlc_ledger_state)"; then :; else
    case "$st" in
      no-home) echo "ledger: broken - no ledger root: HOME is unset and ASDLC_LEDGER_HOME is not an absolute path" ;;
      no-repo) echo "ledger: broken - not in a git work tree (or no repository identity)" ;;
      symlink) echo "ledger: broken - the ledger root, the repository directory or the ledger file is a symlink" ;;
      not-dir) echo "ledger: broken - the ledger root or the repository directory is not a directory" ;;
      not-owned) echo "ledger: broken - the ledger root or the repository directory is not owned by you" ;;
      not-writable) echo "ledger: broken - the repository directory is not writable" ;;
      not-file) echo "ledger: broken - ledger.jsonl is not a regular file" ;;
      *) echo "ledger: broken - ${st:-the location cannot be resolved}" ;;
    esac
    exit 1
  fi
  locate || { echo "ledger: broken - $L_ERR"; exit 1; }
  # A name that follows the rotated-name rule but is not a regular file (asdlc_ledger_rotated skips those) is a problem.
  for f in "$L_DIR"/ledger.*.jsonl; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    n="${f##*/}"
    [[ $n =~ ^ledger\.[0-9]+\.[0-9]+\.jsonl$ ]] || continue
    if [ -L "$f" ]; then echo "ledger: broken - $n is a symlink"; exit 1; fi
    if [ ! -f "$f" ]; then echo "ledger: broken - $n is not a regular file"; exit 1; fi
    if [ ! -r "$f" ]; then echo "ledger: broken - $n is not readable"; exit 1; fi
  done
  if [ -f "$L_FILE" ] && [ ! -L "$L_FILE" ] && [ ! -r "$L_FILE" ]; then echo "ledger: broken - ${L_FILE##*/} is not readable"; exit 1; fi
  list_files
  for f in ${L_FILES[@]+"${L_FILES[@]}"}; do
    if [ ! -w "$f" ]; then echo "ledger: broken - ${f##*/} is not writable"; exit 1; fi
    n="$(wc -l < "$f")"; n="${n//[[:space:]]/}"
    lines=$((lines + ${n:-0})); files=$((files + 1))
  done
  echo "ledger: ok - $lines line(s) in $files file(s)$([ "$L_SKIP" -eq 0 ] || echo ", $L_SKIP skipped (over 20 MiB or not readable)")"
  exit 0
}

# Sets TYPES_JSON ({key: "s"|"n"}) and REQS_JSON ({event: [required keys]}) from the writer's own event table
# (asdlc_ledger__table in ledger-lib.sh), so the reader and the writer cannot drift apart.
build_tables() {
  local ev spec k rule req tj="" rj="" rl
  for ev in impact_scan plan_stamp plan_status approval_edit plan_log ticket_check review_mode review_tier review_queue review_tour review_tests; do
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
def insince: $since == "" or .at >= ($since + "T00:00:00Z");
# A group is all events of one id (unfiltered): phases pair over all of them, then --since keeps the samples whose END event
# (the stamp, the executing, the passing test or the done/waiting) is in the window.
def phases:
  . as $E
  | {
    planning: [ range(0; length) as $i | $E[$i] | select(.ev == "plan_stamp") | . as $s
      | ([range(0; $i) | select($E[.].ev == "plan_stamp")] | last // -1) as $ps
      | ([range($ps + 1; $i) | $E[.] | select(.ev == "impact_scan" and .pass == 1)] | last) as $c
      | select($c != null and ($s | insince)) | (($s.at | ts) - ($c.at | ts)) | select(. >= 0) ],
    s2e: [ range(0; length) as $i | $E[$i] | select(.ev == "plan_stamp") | . as $s
      | ([range($i + 1; $E | length) | select($E[.].ev == "plan_status" and $E[.].to == "executing")] | first) as $xi
      | select($xi != null and ($E[$xi] | insince) and ([range($i + 1; $xi) | select($E[.].ev == "plan_stamp")] | length) == 0)
      | $E[$xi] as $x | (($x.at | ts) - ($s.at | ts)) | select(. >= 0) ],
    build: [ range(0; length) as $i | $E[$i] | select(.ev == "plan_log" and .role == "test" and .verdict == "pass") | . as $l
      | ([$E[0:$i][] | select(.ev == "plan_log" and .role == "test" and .verdict == "pass")] | last) as $p
      | ([$E[0:$i][] | select(.ev == "plan_status" and .to == "executing")] | last) as $x
      | ([$p, $x] | map(select(. != null) | .at | ts) | max) as $st
      | select($st != null and ($l | insince)) | (($l.at | ts) - $st) | select(. >= 0) ],
    review: [ range(0; length) as $i | $E[$i] | select(.ev == "review_mode") | . as $r
      | ([$E[$i + 1:][] | select(.ev == "plan_status" and (.to == "done" or .to == "waiting"))] | first) as $x
      | select($x != null and ($x | insince)) | (($x.at | ts) - ($r.at | ts)) | select(. >= 0) ]
  };
def apprkeys: ["l_what_else", "l_must_still_work", "l_changes", "l_tests", "l_risk", "l_other"];
def approvals($A):
  if ($A | length) == 0 then "  approval edits: none" else
    ($A | map(select((.sections // 0) > 0)) | length) as $w
    | "  approval edits (first per id and stamp): n=\($A | length), \($w) with planner edits, \($A | length - $w) without, \([$A[] | select(.stale)] | length) stale copy",
      (if $w == 0 then "    median over the edited plans: none"
       else "    median over the \($w) edited plan(s): sections=\([$A[] | select((.sections // 0) > 0) | .sections] | med) lines=\([$A[] | select((.sections // 0) > 0) | (.lines // 0)] | med)" end),
      "    changed lines per section: " + ([apprkeys[] as $k | "\($k[2:]) \([$A[] | (.[$k] // 0)] | add)"] | join(", ")),
      "    plans touching each section: " + ([apprkeys[] as $k | "\($k[2:]) \([$A[] | select((.[$k] // 0) > 0)] | length)"] | join(", ")),
      "    forced by approval: answered \([$A[] | (.answered // 0)] | add), accepted \([$A[] | (.accepted // 0)] | add)"
  end;
def tourtier($all):
  . as $t
  | ([$all[] | select(.ev == "review_tier" and (.id | base) == ($t.id | base) and .at <= $t.at)] | last) as $r
  | if $r == null or $r.exit == 3 then "no report" else ($r.tier | safe) end;
def tours($evs; $all):
  ([$evs[] | select(.ev == "review_tour" and .has_outcomes == 1)]) as $o
  | ([$evs[] | select(.ev == "review_tour" and .has_outcomes != 1)] | length) as $plain
  | def sum($k): [$o[] | (.[$k] // 0)] | add // 0;
    if ($o | length) == 0 and $plain == 0 then "    none" else
      "    tours with outcomes: \($o | length), hunks answered: \(sum("hunks"))",
      "    match \(sum("match")), partly \(sum("partly")), mismatch-code \(sum("mismatch_code")), mismatch-reader \(sum("mismatch_reader")), mismatch undecided \(sum("mismatch"))",
      ([$o[] | select((.mismatch_code // 0) > 0) | {t: tourtier($all), n: .mismatch_code}] | group_by(.t)
        | map({t: .[0].t, n: (map(.n) | add)}) | sort_by(-.n, .t)) as $b
      | "    code mismatches: \(sum("mismatch_code"))" + (if ($b | length) == 0 then ""
          elif ($b | length) == 1 then " (AI tier at the time: \($b[0].t))"
          else " (AI tier at the time: " + ($b | map("\(.t) \(.n)") | join(", ")) + ")" end),
      "    tours with plain hunks (no outcomes): \($plain)"
    end;
def counts($evs; $q; $all):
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
  (([$evs[] | select(.ev == "review_tests")]) as $rt
    | if ($rt | length) == 0 then empty
      else "  review tests: \($rt | length) run(s): \([$rt[] | select(.result == "ran")] | length) ran, \([$rt[] | select(.result == "environment")] | length) environment, \([$rt[] | select(.result != "ran" and .result != "environment")] | length) none or not run; new failures \([$rt[] | .new_failures // 0] | add), pre-existing \([$rt[] | .pre_existing // 0] | add)"
      end),
  ("  ticket checks:"),
  (([$evs[] | select(.ev == "ticket_check")] | group_by(.result | safe) | map("    \(.[0].result | safe): \(length)")) as $v
    | if ($v | length) == 0 then "    none" else $v[] end),
  ("  review tours:"),
  tours($evs; $all);
[inputs | select(test("[^[:space:]]"))] as $lines
| [ $lines[] | (try fromjson catch null) | select(try valid catch false) ] as $ok
| ($lines | length) as $nl
| ($ok | . as $a | [range(0; length) | . as $i | $a[$i] + {_i: $i}] | sort_by([.at, ._i])) as $all
| [ $all[] | select(.ev == "plan_stamp") ] as $stamps
| ([ $all[] | select(.ev == "approval_edit") ] | group_by([(.id | base), (.stamp // "")]) | map(first)
    | map(. as $e | . + {stale: ((.stamp // "") as $st | [$stamps[] | select((.id | base) == ($e.id | base) and .sha == $st)] | length == 0)})) as $apps0
| [ $all[] | select($id == "" or (((.id // "") | base) == $id)) ] as $idev
| [ $idev[] | select(insince) ] as $evs
| [ $apps0[] | select(($id == "" or ((.id | base) == $id)) and insince) ] as $apps
| ([ $evs[] | [.role, .verdict, .tier, .mode, .result | select(. != null) | select(isenum | not)] | length ] | add // 0) as $bad
| ($idev | map(select(.id != null)) | group_by(.id | base) | map(select(any(.[]; insince)))) as $groups
| ($groups | map((.[0].id | base) as $g | {id: $g, ph: phases, evs: [.[] | select(insince)], apps: [$apps[] | select((.id | base) == $g)]})) as $per
| "ledger digest: \($evs | length) event(s)" + (if $since != "" then " since \($since)" else "" end)
  + (if $id != "" then " for id \($id)" else "" end)
  + (if $nl > ($ok | length) then ", \($nl - ($ok | length)) invalid line(s) skipped" else "" end)
  + (if $bad > 0 then ", \($bad) invalid value(s) shown as ?" else "" end),
  ($per[] | "", "id \(.id)", (.ph.planning | phase("planning")), (.ph.s2e | phase("stamp to execute")),
     (.ph.build | phase("task build")), (.ph.review | phase("AI review")), approvals(.apps), counts(.evs; false; $all)),
  (if $id == "" then
     "", "overall (\($per | length) id(s))",
     ([$per[].ph.planning[]] | phase("planning")), ([$per[].ph.s2e[]] | phase("stamp to execute")),
     ([$per[].ph.build[]] | phase("task build")), ([$per[].ph.review[]] | phase("AI review")), approvals($apps), counts($evs; true; $all)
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
  if [ "${#L_FILES[@]}" -eq 0 ]; then
    if [ "$L_SKIP" -gt 0 ]; then echo "ledger digest: nothing read - $L_SKIP file(s) skipped (over 20 MiB or not readable), see the notes on stderr"
    else echo "ledger digest: no ledger found for this repository"; fi
    exit 0
  fi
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
