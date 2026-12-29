#!/usr/bin/env bash
# Shared by plan-state.sh and plan-approve.sh (sourced, never run): header and hash helpers,
# the state computation, and the plan validator. Both scripts must agree on the hash and the
# state, so they use one copy. It sets no shell options; the sourcing script owns those.
# The sourcing script sets the global "plan" (the plan file path) before calling anything here.
# Exit codes: a sourced library with no literal exit code. die <code> <message> exits with the code its
# caller passes, and the sourcing script's header (plan-state.sh, plan-approve.sh, run-state.sh) is the
# specification of what each code means. The functions here return a status instead, described at each:
# compute_state sets STATE_CODE (plan-state.sh check's codes), restore_approved returns 2 or 11, and the
# validator returns 20 (INVALID).
MARKER='<!-- asdlc'
# jira-run:approval is read so plans written by the pre-plugin in-repo version keep working;
# drop that alternation once those plans are retired.
MARKER_RE='^<!-- (asdlc|jira-run:approval)[ \t]*$'
PROGRESS='<!-- asdlc:progress -->'
_pld="${BASH_SOURCE[0]%/*}"; [ "$_pld" != "${BASH_SOURCE[0]}" ] || _pld=.   # dirname without a process
. "$_pld/fp-sources.sh"   # FP_SOURCES, fp_source_ok
. "$_pld/learn-lib.sh"   # the access-rules and known-traps parsers and the match (validate's W1-W4)

die() { echo "$2" >&2; exit "$1"; }

# Temp files are removed on every exit path, including a refused or failed stamp.
btmp=""; otmp=""
cleanup() {
  if [ -n "$btmp" ]; then rm -f "$btmp"; fi
  if [ -n "$otmp" ]; then rm -f "$otmp"; fi
}
trap cleanup EXIT

# A temp file for a new copy of the plan, made in the plan's own directory: the mv that replaces
# the plan is then a rename inside one directory (atomic, never a copy across file systems), and no
# write depends on TMPDIR. The name starts with a dot and does not end .plan.md, so no plans/*.plan.md
# glob ever sees it; the EXIT trap above removes it on every exit path.
plan_tmp() {  # dirname and basename of $plan without a process
  local d="${plan%/*}" b="${plan##*/}"
  [ "$d" != "$plan" ] || d=.
  [ -n "$d" ] || d=/
  mktemp "$d/.$b.tmp.XXXXXX"
}
# plan_base: the plan's file name without .plan.md, in PLAN_BASE (basename "$plan" .plan.md, no process).
plan_base() { PLAN_BASE="${plan##*/}"; [ "$PLAN_BASE" = .plan.md ] || PLAN_BASE="${PLAN_BASE%.plan.md}"; }

sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}';
        else shasum -a 256 | awk '{print $1}'; fi; }

has_block() { head -n1 "$1" 2>/dev/null | grep -E "$MARKER_RE" >/dev/null; }

# True if the whole value matches the ERE. [[ =~ ]] anchors on the whole string, so a value
# with a newline in it cannot pass by matching only its first line (grep would).
re_ok() { ( LC_ALL=C; [[ $1 =~ $2 ]] ); }
has_eol() { case "$1" in *$'\n'*|*$'\r'*) return 0 ;; esac; return 1; }

# plan body = everything after the block's closing "-->"; whole file if no block.
# Always piped through awk so hashing is byte-identical between stamp and check.
body_of() {
  if has_block "$1"; then
    awk 'BEGIN{inb=1} inb && /^-->[ \t]*$/ {inb=0; next} !inb {print}' "$1"
  else
    awk '{print}' "$1"
  fi
}

# The approved part of a body on stdin: every line before the progress line. The hash is taken
# over this, so everything a run logs below the line stays outside the approval.
PROGRESS_AWK='^[ \t]*<!--[ \t]*asdlc:progress[ \t]*-->[ \t\r]*$'
# It keeps reading after the line (no early exit) so the writer upstream never gets SIGPIPE.
approved_part() { awk -v re="$PROGRESS_AWK" '$0 ~ re {done=1} !done {print}'; }

progress_count() { body_of "$1" | awk -v re="$PROGRESS_AWK" '$0 ~ re {n++} END {print n+0}'; }

# Hash of a body on stdin; $1 = number of progress lines in it. With a line: the v2 form over
# the approved part. Without: the legacy whole-body hash, byte-identical to pre-1.2.0.
# This is the APPROVAL hash: plan-approve.sh writes it, and only it makes a plan RUNNABLE.
hash_body() {
  if [ "$1" -gt 0 ]; then { printf 'asdlc-plan-v2\n'; approved_part; } | sha
  else approved_part | sha; fi
}

# The kinds of plan_hash value (1.17.0). The prefix only names the kind; what binds is the digest.
#   approved-sha256:<v2>   written by plan-approve.sh (1.17.0 on): the approval hash (hash_body).
#   stamped-sha256:<hex>   written by stamp (1.17.0 on): sha256 of "asdlc-plan-stamp-v1\n" + the approved
#                          part. A different domain, so it never equals an approval hash: editing the
#                          status line of a stamped plan to "approved" does not make it RUNNABLE.
#                          Nothing compares it today: it only records what was stamped.
#   sha256:<hex>           written by stamp AND plan-approve.sh up to 1.16.0, which used one formula
#                          for both. It is read as an approval hash, so plans approved under 1.16.0 stay
#                          RUNNABLE. The known limitation: a plan stamped by 1.16.0 or earlier and still
#                          pending keeps a hash that IS its approval hash, so a hand edit of its status
#                          line still makes it RUNNABLE, until it is re-stamped or approved. New approvals
#                          carry the approved- prefix, so a later release can stop reading this form.
APPROVED_PREFIX='approved-sha256:'
STAMPED_PREFIX='stamped-sha256:'
stamp_hash_body() { { printf 'asdlc-plan-stamp-v1\n'; approved_part; } | sha; }

# The stored hash of $plan as an approval hash. Sets HASH_KIND (approved, stamped or legacy) and
# STORED_HASH: the digest for approved and legacy, EMPTY for stamped, so every compare-and-set on
# CUR_HASH = STORED_HASH fails for a plan that was stamped but never approved.
read_plan_hash() {
  local raw; raw="$(hdr_get "$plan" plan_hash)"
  case "$raw" in
    "$APPROVED_PREFIX"*) HASH_KIND=approved; STORED_HASH="${raw#"$APPROVED_PREFIX"}" ;;
    "$STAMPED_PREFIX"*)  HASH_KIND=stamped;  STORED_HASH="" ;;
    *)                   HASH_KIND=legacy;   STORED_HASH="${raw#sha256:}" ;;
  esac
}

# Does the file have a closing "-->" line (same pattern body_of uses)?
has_close() { awk '/^-->[ \t]*$/ {f=1} END{exit !f}' "$1"; }

hdr_get() {  # <file> <field>
  awk -v k="$2:" '/^-->[ \t]*$/ {exit} $1==k {sub(/^[^:]*:[ \t]*/,""); print; exit}' "$1"
}

hdr_count() {  # <file> <field>: how many header lines carry this field
  awk -v k="$2:" '/^-->[ \t]*$/ {exit} $1==k {n++} END {print n+0}' "$1"
}

# The slice header: absent (an older plan: slice 1) or exactly one whole number 1..999.
slice_hdr_ok() {
  local n v; n="$(hdr_count "$plan" slice)"
  [ "$n" -eq 0 ] && return 0
  [ "$n" -eq 1 ] || return 1
  v="$(hdr_get "$plan" slice)"
  re_ok "$v" '^[1-9][0-9]{0,2}$'
}

# A stub (1.19.0): the file `plan-state.sh stub` writes for a ticket that waits on the ticket itself
# (needs-info) or on another ticket (blocked). It has a `stub:` header line and a fixed shape. is_stub <file>
# returns 0 and sets STUB_KIND (needs-info|blocked) only for a file of exactly that shape: a closed header with
# one stub: line of that value, a ticket: line, no plan_hash, fingerprint, slice, branch or pr line, no progress
# line, and a first non-blank body line "# <ticket>: stub (<value>)". Anything else returns 1: a file that has a
# stub: line but not this shape is never a stub (compute_state calls it EDITED). The value of the stub: line,
# not status:, decides the state, so a hand edit of status: cannot make a stub look like a plan.
is_stub() {  # <file>
  local f="$1" k t first
  STUB_KIND=""
  [ -f "$f" ] && has_block "$f" && has_close "$f" || return 1
  [ "$(hdr_count "$f" stub)" -eq 1 ] || return 1
  k="$(hdr_get "$f" stub)"
  case "$k" in needs-info|blocked) ;; *) return 1 ;; esac
  for t in plan_hash ticket_fingerprint fingerprint_at fingerprint_source slice branch pr; do
    [ "$(hdr_count "$f" "$t")" -eq 0 ] || return 1
  done
  [ "$(hdr_count "$f" ticket)" -eq 1 ] && [ "$(hdr_count "$f" status)" -le 1 ] || return 1
  t="$(hdr_get "$f" ticket)"
  [ -n "$t" ] || return 1
  [ "$(progress_count "$f")" -eq 0 ] || return 1
  first="$(body_of "$f" | awk 'NF && !d {print; d=1}')"
  [ "$first" = "# $t: stub ($k)" ] || return 1
  STUB_KIND="$k"
  return 0
}

# Shared by check, set and reset-executing so they cannot disagree about the state.
# Sets STATE, STATE_CODE, STATE_MSG (stderr text, may be empty), CUR_HASH, STORED_HASH, HASH_KIND.
# RUNNABLE needs status approved AND an approval hash (read_plan_hash) equal to CUR_HASH. Status
# approved with a stamp hash is PENDING: /asdlc:plan approve never ran on it.
compute_state() {
  STATE_MSG=""; CUR_HASH=""; STORED_HASH=""; HASH_KIND=""
  if [ ! -f "$plan" ] || ! has_block "$plan"; then STATE=MISSING; STATE_CODE=16; return 0; fi
  # hdr_get takes the first match, so a second status:/plan_hash: line is tampering.
  # The fingerprint fields are read by the stale check, so a second line is tampering too.
  if [ "$(hdr_count "$plan" status)" -gt 1 ] || [ "$(hdr_count "$plan" plan_hash)" -gt 1 ] \
     || [ "$(hdr_count "$plan" ticket_fingerprint)" -gt 1 ] || [ "$(hdr_count "$plan" fingerprint_at)" -gt 1 ] \
     || [ "$(hdr_count "$plan" fingerprint_source)" -gt 1 ] || [ "$(hdr_count "$plan" slice)" -gt 1 ] \
     || [ "$(hdr_count "$plan" stub)" -gt 1 ]; then
    STATE=EDITED; STATE_CODE=11
    STATE_MSG="  duplicate header field — re-stamp and re-approve"
    return 0
  fi
  # A stub: its stub: line decides, before status: is read (fail closed). A stub: line on a file that is
  # not stub-shaped is tampering, never a stub.
  if [ "$(hdr_count "$plan" stub)" -eq 1 ]; then
    if is_stub "$plan"; then
      case "$STUB_KIND" in
        needs-info) STATE=NEEDS_INFO; STATE_CODE=18 ;;
        blocked)    STATE=BLOCKED;    STATE_CODE=19 ;;
      esac
      STATE_MSG="  a stub, not a plan: fix the ticket in Jira; the next /asdlc:jira-run re-checks it"
      return 0
    fi
    STATE=EDITED; STATE_CODE=11
    STATE_MSG="  a stub: line on a file that is not the shape of a stub — delete the file; the next planning run writes a plan or a stub"
    return 0
  fi
  # slice picks which approved tasks run next, so a value that is not a plain number is tampering.
  if ! slice_hdr_ok; then
    STATE=EDITED; STATE_CODE=11
    STATE_MSG="  the slice header is not a whole number from 1 to 999 — re-stamp and re-approve"
    return 0
  fi
  # A second progress line could move part of the approved plan out of the hash.
  if [ "$(progress_count "$plan")" -gt 1 ]; then
    STATE=EDITED; STATE_CODE=11
    STATE_MSG="  more than one '$PROGRESS' line — delete the extra line, then re-approve"
    return 0
  fi
  local st
  st="$(hdr_get "$plan" status)"
  read_plan_hash
  CUR_HASH="$(body_of "$plan" | hash_body "$(progress_count "$plan")")"
  local never="  the header says $st, but this plan was never approved with /asdlc:plan approve (its plan_hash is the stamp's)"
  local byhand="  set by hand, not a stub: re-plan it, or set skip"
  case "$st" in
    approved) if [ -n "$STORED_HASH" ] && [ "$CUR_HASH" = "$STORED_HASH" ]; then STATE=RUNNABLE; STATE_CODE=0
              elif [ "$HASH_KIND" = stamped ]; then STATE=PENDING; STATE_CODE=10
                   plan_base; STATE_MSG="$never — run /asdlc:plan approve $PLAN_BASE"
              else STATE=EDITED; STATE_CODE=11
                   STATE_MSG="  plan body changed since it was approved — 'plan-state.sh diff-approved' shows the change; re-approve it (/asdlc:plan approve), or re-plan"
              fi ;;
    pending)       STATE=PENDING;   STATE_CODE=10 ;;
    executing)     STATE=EXECUTING; STATE_CODE=12; if [ "$HASH_KIND" = stamped ]; then STATE_MSG="$never"; fi ;;
    waiting)       STATE=WAITING;   STATE_CODE=21; if [ "$HASH_KIND" = stamped ]; then STATE_MSG="$never"; fi ;;
    done)          STATE=DONE;      STATE_CODE=13 ;;
    failed)        STATE=FAILED;    STATE_CODE=14 ;;
    skip|rejected) STATE=SKIP;      STATE_CODE=15 ;;
    stale)         STATE=STALE;     STATE_CODE=17 ;;
    needs-info)    STATE=NEEDS_INFO; STATE_CODE=18; STATE_MSG="$byhand" ;;
    blocked)       STATE=BLOCKED;   STATE_CODE=19; STATE_MSG="$byhand" ;;
    *)             STATE=PENDING;   STATE_CODE=10 ;;
  esac
  return 0
}

# The fingerprint file jira-context.sh build writes: exactly three lines, each once, in any
# order. Prints them in header order and returns 0, or prints nothing and returns 1.
read_fingerprint() {  # <file>
  local line k v fp="" at="" src="" n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    k="${line%%: *}"; v="${line#*: }"
    [ "$k" != "$line" ] || return 1
    has_eol "$v" && return 1
    case "$k" in
      ticket_fingerprint) [ -z "$fp" ] || return 1; re_ok "$v" '^sha256:[0-9a-f]{64}$' || return 1; fp="$v" ;;
      fingerprint_at) [ -z "$at" ] || return 1; re_ok "$v" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1; at="$v" ;;
      fingerprint_source) [ -z "$src" ] || return 1; fp_source_ok "$v" || return 1; src="$v" ;;
      *) return 1 ;;
    esac
  done < "$1"
  [ "$n" -eq 3 ] && [ -n "$fp" ] && [ -n "$at" ] && [ -n "$src" ] || return 1
  printf 'ticket_fingerprint: %s\nfingerprint_at: %s\nfingerprint_source: %s\n' "$fp" "$at" "$src"
}

# D8: a writer that went through claim_guard looks at the plan's claim again right before its mv
# (claim_guard_final, claim-lib.sh; exit 10, and the EXIT trap removes $otmp, when another session took
# the claim meanwhile). Only when claim-lib.sh is loaded: plan-state.sh and run-state.sh load it;
# plan-approve.sh, which also sources this file, does not, and its writes are a human's approval.
plan_guard_final() {
  if declare -F claim_guard_final >/dev/null 2>&1; then claim_guard_final; fi
  return 0
}

# Replace one header line and bump "updated". Values go into awk through ENVIRON, not -v,
# because -v expands backslash escapes ('a\nb' would inject a header line).
write_field() {  # <field> <val>
  local now; now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; otmp="$(plan_tmp)"
  K="$1:" V="$2" NOW="$now" awk '
    NR==1 {inb=1; print; next}
    inb && /^-->[ \t]*$/ {inb=0; print; next}
    inb && $1==ENVIRON["K"] {print ENVIRON["K"] " " ENVIRON["V"]; next}
    inb && $1=="updated:" {print "updated: " ENVIRON["NOW"]; next}
    {print}
  ' "$plan" > "$otmp"
  plan_guard_final
  mv "$otmp" "$plan"
}

# The ONLY two scripted paths back to "approved", and both are compare-and-set on the hash the
# human approved: plan-state.sh reset-executing (executing -> approved, a crashed run) and
# run-state.sh next-slice (waiting -> approved, once the slice's PR is merged). The status moves
# only if the plan is in the expected state AND its approved part still hashes to the stored
# plan_hash, so no approval is ever created here: a new hash is approved by plan-approve.sh alone.
# tests/jira/test-hygiene.sh pins this: no other file may write "status approved" or call this.
# One atomic rewrite: status=approved, "updated", the extra header fields, and one optional line
# appended to the end of the file (the run log, below the progress line, outside the hash).
# Usage: restore_approved <expected STATE> <log line or ""> [field=value ...]
# Returns 0; 2 the plan is not in the expected state; 11 the approved part changed (nothing written).
restore_approved() {
  local want="$1" logl="$2" now e edits=""; shift 2
  compute_state
  [ "$STATE" = "$want" ] || return 2
  [ -n "$CUR_HASH" ] && [ "$CUR_HASH" = "$STORED_HASH" ] || return 11
  for e in "$@"; do edits="$edits$e"$'\n'; done
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; otmp="$(plan_tmp)"
  EDITS="status=approved"$'\n'"$edits" LOGL="$logl" NOW="$now" awk '
    BEGIN { n = split(ENVIRON["EDITS"], L, "\n")
            for (i = 1; i <= n; i++) { if (L[i] == "") continue; p = index(L[i], "="); k = substr(L[i], 1, p - 1); V[k] = substr(L[i], p + 1); want[k] = 1 } }
    NR==1 {inb=1; print; next}
    inb && /^-->[ \t]*$/ { for (k in want) if (!(k in seen)) print k ": " V[k]; inb=0; print; next }
    inb && $1=="updated:" {print "updated: " ENVIRON["NOW"]; next}
    inb { k = $1; sub(/:$/, "", k); if ((k in want) && $1 == k ":") { print k ": " V[k]; seen[k]=1; next } }
    {print}
    END { if (ENVIRON["LOGL"] != "") print ENVIRON["LOGL"] }
  ' "$plan" > "$otmp"
  plan_guard_final
  mv "$otmp" "$plan"
}

# Sections every plan must have (exact "## " text, case-insensitive), and the ones that must
# hold real content. Shared with the plan-template hygiene test: keep each on one line.
REQUIRED_SECTIONS='Goal|Context used|What else uses this|Must still work|Changes|Tests|Risk|Open questions|Critic notes'
NONEMPTY_SECTIONS='Goal|Must still work|Changes|Tests'

# The one hint rule. A hint line is empty content: after an optional bullet it is wholly <...>, or
# "Key: <...>" with a key of 1 to 30 letters and spaces. Anything else is content ("Note: see <x>
# below" and "<x> and text" are not hints). "Wholly <...>" means one pair: no "<" or ">" inside, so
# "<a> and <b>" and "<a>, <b>" are content. (ticket-lib.sh has its own, configurable ishint for
# ticket sections; it is a different rule.) ISHINT_AWK is the awk function, for programs that read
# plan text (prepend it to the program: awk "$ISHINT_AWK"'...'); ishint <line> is the same rule from
# bash (status 0 for a hint). No other file defines a hint.
ISHINT_AWK='
function ishint(s,   p, k, r) {
  sub(/^[ \t]*([-*][ \t]+)?/, "", s); sub(/[ \t\r]+$/, "", s)
  if (s ~ /^<[^<>]*>$/) return 1
  p = index(s, ":"); if (p < 2) return 0
  k = substr(s, 1, p - 1); r = substr(s, p + 1); sub(/^[ \t]+/, "", r)
  return (k ~ /^[A-Za-z ]+$/ && length(k) <= 30 && r ~ /^<[^<>]*>$/) ? 1 : 0
}'
ishint() { printf '%s\n' "$1" | LC_ALL=C awk "$ISHINT_AWK"'{ exit !ishint($0) }'; }

# The one Topics reader, for validate and for review-mode.sh. The Topics line sits under "## Risk",
# after an optional bullet, with the key in any case. Its value is "unfilled" only when it is empty,
# "<>" or exactly the template's placeholder (PLAN_TOPICS_HINT, pinned to templates/plan.md by the
# hygiene test). Any other value is content: one outer <...> pair is stripped and the rest is
# scanned for topic words (so "Topics: <payment, voucher>" counts, which fails closed).
PLAN_TOPICS_HINT='<the sensitive topics this change itself edits, or "none">'
# TOPICS_AWK: function topics_val(line) -> the value, or "" when the line is no Topics line or unfilled.
TOPICS_AWK='
function topics_val(s,   v) {
  sub(/^[ \t]*([-*][ \t]+)?/, "", s)
  if (tolower(substr(s, 1, 7)) != "topics:") return ""
  v = substr(s, 8); gsub(/^[ \t]+/, "", v); gsub(/[ \t\r]+$/, "", v)
  if (v == "" || v == ENVIRON["PLAN_TOPICS_HINT"]) return ""
  if (v ~ /^<.*>$/) { v = substr(v, 2, length(v) - 2); gsub(/^[ \t]+/, "", v); gsub(/[ \t]+$/, "", v) }
  return v
}'
# plan_topics_value: the approved part on stdin; prints the first filled Topics value under Risk
# (HTML comments skipped), nothing if there is none.
plan_topics_value() {
  PLAN_TOPICS_HINT="$PLAN_TOPICS_HINT" awk "$TOPICS_AWK"'
    incom { if (index($0, "-->")) incom = 0; next }
    /^[ \t]*<!--/ { if (!index($0, "-->")) incom = 1; next }
    /^##[ \t]+[^#]/ { t = substr($0, 3); gsub(/^[ \t]+/, "", t); gsub(/[ \t\r]+$/, "", t); sec = tolower(t); next }
    sec == "risk" && !done { v = topics_val($0); if (v != "") { print v; done = 1 } }'
}

# The one section walk (headings, HTML comments, blank lines, table rows with the "\|" cell split, hint
# lines), shared by validate_part, slices_part, msw_items and plan_section_lines. WALK_AWK is awk source to prepend after
# ISHINT_AWK (awk "$ISHINT_AWK$WALK_AWK"'...'); a program calls walk($0) for EVERY line, in order, and acts on
# the kind it returns:
#   comment   inside or opening an HTML comment (never a heading or content)
#   heading   a "## " line: W_SEC is its text, trimmed and lower-cased
#   blank     an empty line (it ends a table)
#   thead     the first row of a table; tsep the separator row; thint a row whose cells are all empty or <...>
#   trow      any other table row (data)
#   text      any other line;  hint  a line the one hint rule (ishint) calls empty content
# For a table row, W_LINE is the row with "\|" hidden as \001 and the closing pipe dropped, W_N the number of
# fields of split(W_LINE, W_C, "|"), and W_C[2..W_N] the cells (the field before the first pipe is W_C[1]);
# the callers write \001 back as "|" where they show it. For any other kind W_LINE is the line as it was.
WALK_AWK='
function wtrim(s) { gsub(/^[ \t\r]+/, "", s); gsub(/[ \t\r]+$/, "", s); return s }
function walk(line,   i, c, allph) {
  W_LINE = line
  if (w_incom) { if (index(line, "-->")) w_incom = 0; return "comment" }
  if (line ~ /^[ \t]*<!--/) { if (!index(line, "-->")) w_incom = 1; return "comment" }
  if (line ~ /^##[ \t]+[^#]/) { W_SEC = tolower(wtrim(substr(line, 3))); w_tbl = 0; return "heading" }
  if (wtrim(line) == "") { w_tbl = 0; return "blank" }
  if (line ~ /^[ \t]*\|/) {
    gsub(/\\\|/, "\001", line); sub(/\|[ \t\r]*$/, "", line)
    W_LINE = line; w_tbl++
    W_N = split(line, W_C, "|")
    if (w_tbl == 1) return "thead"
    if (line ~ /^[ \t]*\|[ \t\r:|-]+$/ && line ~ /-/) return "tsep"
    allph = 1
    for (i = 2; i <= W_N; i++) { c = wtrim(W_C[i]); if (c != "" && c !~ /^<.*>$/) allph = 0 }
    return allph ? "thint" : "trow"
  }
  w_tbl = 0
  return ishint(line) ? "hint" : "text"
}'

# Table rows: "\|" is cell text. In Critic notes a row whose cell count differs from the header is a
# problem (fail closed), and severity "blocker" matches case- and markup-insensitively.
# Checks the approved part on stdin. $1 = 1 if ./plans/<ID>/impact.md exists. One stderr line per
# problem, each starting with the section name; "warn:" lines are not problems. Exit 1 if any.
validate_part() {
  PLAN_TOPICS_HINT="$PLAN_TOPICS_HINT" awk -v req="$REQUIRED_SECTIONS" -v ne="$NONEMPTY_SECTIONS" -v has_impact="$1" "$ISHINT_AWK$TOPICS_AWK$WALK_AWK"'
    function trim(s) { gsub(/^[ \t\r]+/, "", s); gsub(/[ \t\r]+$/, "", s); return s }
    function problem(sec, msg) { print sec ": " msg > "/dev/stderr"; bad++ }
    # severity / response text without markup: no * _ `, trimmed, lower-case
    function norm(s) { gsub(/[*_`]/, "", s); return tolower(trim(s)) }
    BEGIN {
      PH = "\001"
      nreq = split(req, R, "|")
      for (i = 1; i <= nreq; i++) canon[tolower(R[i])] = 1
    }
    {
      k = walk($0); line = W_LINE
      # HTML comments (the template opens with one) are neither headings nor content
      if (k == "comment") next
      if (k == "heading") {
        name = W_SEC
        cur = (name in canon) ? name : "?"
        if (cur != "?") seen[cur] = 1
        next
      }
      if (cur == "" || cur == "?") next
      if (k == "blank") next
      if (k == "thead" || k == "tsep" || k == "thint" || k == "trow") {
        n = W_N
        if (k == "thead") {   # header row: not data; note where the critic columns are
          if (cur == "critic notes") {
            sevc = 0; respc = 0; hn = n; crow = 0
            for (i = 2; i <= n; i++) {
              h = tolower(trim(W_C[i]))
              if (index(h, "severity")) sevc = i
              if (index(h, "response")) respc = i
            }
          }
          next
        }
        if (k == "tsep" || k == "thint") next   # a separator, or an unfilled hint row, is not data
        data[cur]++; content[cur]++
        if (cur == "critic notes") {
          crow++
          # a split that disagrees with the header is unreadable: fail closed, not open
          if (hn && n != hn) {
            lbl = trim(W_C[2]); gsub(PH, "|", lbl)
            problem("Critic notes", "row " (lbl != "" ? lbl : crow) ": cell count differs from the header (unescaped |? write it as \\|)")
            next
          }
        }
        if (cur == "what else uses this") {
          for (i = 2; i <= n; i++) if (tolower(trim(W_C[i])) == "unsure") { unsure++; break }
        }
        if (cur == "critic notes") {
          sc = sevc ? sevc : 3; rc = respc ? respc : 6
          lbl = trim(W_C[2]); gsub(PH, "|", lbl)
          resp = trim(W_C[rc]); if (resp ~ /^<.*>$/) resp = ""
          # first word "blocker": blocker, Blocker., **Blocker**, blocker (access)
          if (norm(W_C[sc]) ~ /^blocker([^a-z]|$)/) {
            if (resp == "") problem("Critic notes", "blocker row " lbl " has no Planner response")
            else if (norm(resp) ~ /^disagree/ && index(norm(resp), "human accepted:") == 0)
              problem("Critic notes", "blocker row " lbl " is disagreed with but not accepted (add \"human accepted: <reason>\")")
          }
        }
        next
      }
      if (cur == "risk" && topics_val(line) != "") topics = 1
      if (k == "hint") next
      content[cur]++
      if (cur == "what else uses this" && index(tolower(line), "no other uses found")) noother = 1
      if (cur == "changes" && tolower(line) ~ /^###[ \t]+task[ \t]+[0-9]+/) task = 1
      if (cur == "open questions") {
        q = line; sub(/^[ \t]*[-*][ \t]+\[.\][ \t]*/, "", q); q = trim(q)
        if (line ~ /^[ \t]*[-*][ \t]+\[ \]/) problem("Open questions", "unanswered: " q)
        else if (line ~ /^[ \t]*[-*][ \t]+\[[xX]\]/ && index(line, "Answer:") == 0)
          problem("Open questions", "checked but no \"Answer:\" on the line: " q)
      }
    }
    END {
      for (i = 1; i <= nreq; i++) {
        k = tolower(R[i])
        if (!(k in seen)) { problem(R[i], "missing section (## " R[i] ")"); miss[k] = 1 }
      }
      nn = split(ne, N, "|")
      for (i = 1; i <= nn; i++) {
        k = tolower(N[i])
        if (!(k in miss) && content[k] + 0 == 0) problem(N[i], "section is empty")
      }
      if (("what else uses this" in seen) && data["what else uses this"] + 0 == 0) {
        if (!noother) problem("What else uses this", "no table rows (list each usage, or write \"No other uses found\" after an impact scan)")
        else if (has_impact != 1) problem("What else uses this", "says \"No other uses found\" but ./plans/<ID>/impact.md does not exist")
      }
      if (("changes" in seen) && !task) problem("Changes", "no \"### Task <n>\" heading (the executor works task by task)")
      if (("risk" in seen) && !topics) print "warn: Risk has no \"Topics:\" line (review depth reads it)" > "/dev/stderr"
      if (unsure > 0) print "warn: " unsure " row(s) in \"What else uses this\" marked unsure" > "/dev/stderr"
      exit (bad > 0)
    }'
}

# The "## PR slices" section of the approved part on stdin. No section, or only
# the template's hint row: prints nothing and succeeds (the plan is one slice). Otherwise it checks
#   - at most 3 rows, numbered 1..n in order in the Slice column;
#   - the Tasks cell is a list like "1, 2" or "1-2" or "1-2, 4" (a range is first-last, inclusive);
#   - every "### Task <n>" of Changes is in exactly one slice, and every listed task exists;
#   - all of slice k's tasks come before slice k+1's in the Changes order.
# One stderr line per problem, each starting "PR slices:". On success prints one line per slice,
# "<k> <task numbers in Changes order>", and exits 0; exits 1 on any problem.
slices_part() {
  awk "$ISHINT_AWK$WALK_AWK"'
    function trim(s) { gsub(/^[ \t\r]+/, "", s); gsub(/[ \t\r]+$/, "", s); return s }
    function problem(msg) { print "PR slices: " msg > "/dev/stderr"; bad++ }
    function posof(n,   i) { for (i = 1; i <= nt; i++) if (T[i] == n) return i; return 0 }
    function addtask(k, t) {
      if (!(t in TC)) { problem("slice " k " lists task " t ", which has no \"### Task " t "\" heading in Changes"); return }
      own[t]++
      if (own[t] == 2) problem("task " t " is in more than one slice (or listed twice)")
      if (!(t in first)) first[t] = k
      mem[k, t] = 1
    }
    {
      kind = walk($0); line = W_LINE
      if (kind == "comment") next
      if (kind == "heading") {
        name = W_SEC
        sec = ""
        if (name == "changes") sec = "c"
        else if (name == "pr slices") { sec = "s"; nsec++ }
        next
      }
      if (sec == "c") {
        if ((kind == "text" || kind == "hint") && tolower(line) ~ /^###[ \t]+task[ \t]+[0-9]+/) {
          s = line; sub(/^###[ \t]+[A-Za-z]+[ \t]+/, "", s); match(s, /^[0-9]+/)
          n = substr(s, 1, RLENGTH) + 0
          if (n in TC) problem("\"### Task " n "\" appears more than once in Changes")
          TC[n] = 1; T[++nt] = n
        }
        next
      }
      if (sec != "s") next
      if (kind != "trow") next   # blank, text, header, separator and hint rows are not slice rows
      rows++
      n = W_N
      cs = trim(W_C[2]); ct = trim(W_C[3])
      if (n < 3) { problem("row " rows ": needs a Slice cell and a Tasks cell"); next }
      if (cs !~ /^[0-9]+$/ || cs + 0 != rows) problem("row " rows ": the Slice cell must be " rows " (slices are numbered 1..n in order), not \"" cs "\"")
      gsub(/[ \t]/, "", ct)
      if (ct == "") { problem("slice " rows " has no tasks"); next }
      np = split(ct, P, ",")
      for (i = 1; i <= np; i++) {
        p = P[i]
        if (p ~ /^[0-9]+$/) addtask(rows, p + 0)
        else if (p ~ /^[0-9]+-[0-9]+$/) {
          a = p; sub(/-.*/, "", a); b = p; sub(/^[0-9]+-/, "", b); a += 0; b += 0
          if (b < a) problem("slice " rows ": the range \"" p "\" runs backwards")
          else if (b - a > 500) problem("slice " rows ": the range \"" p "\" is too long")
          else for (t = a; t <= b; t++) addtask(rows, t)
        } else problem("slice " rows ": \"" p "\" in the Tasks cell is not a task number or a range like 1-2")
      }
    }
    END {
      if (nsec > 1) problem("more than one \"## PR slices\" heading")
      if (rows > 0) {
        if (rows > 3) problem("at most 3 slices, found " rows)
        for (i = 1; i <= nt; i++) if (own[T[i]] + 0 == 0) problem("task " T[i] " is in no slice")
        for (k = 1; k < rows; k++) {
          mx = 0; mn = 0
          for (i = 1; i <= nt; i++) {
            if (mem[k, T[i]]) mx = i
            if (mem[k + 1, T[i]] && (mn == 0 || i < mn)) mn = i
          }
          if (mx > 0 && mn > 0 && mx > mn) problem("slice " (k + 1) " has a task (" T[mn] ") ahead of a task of slice " k " (" T[mx] ") in the Changes order")
        }
        if (!bad) for (k = 1; k <= rows; k++) {
          o = k
          for (i = 1; i <= nt; i++) if (mem[k, T[i]]) o = o " " T[i]
          print o
        }
      }
      exit (bad > 0)
    }'
}

# The current slice of the plan. Sets SL_CUR, SL_N (slices in the approved part, 1 with no section)
# and SL_TASKS (a comma list for the current slice, or "all" with no section). Returns 1 with a
# stderr line if the section is invalid, the header slice is malformed, or it is past the last slice.
slice_info() {
  local out cur
  out="$(body_of "$plan" | approved_part | slices_part)" || return 1
  slice_hdr_ok || { echo "the slice header is not a whole number from 1 to 999" >&2; return 1; }
  cur="$(hdr_get "$plan" slice)"; [ -n "$cur" ] || cur=1
  SL_CUR=$((10#$cur)); SL_TASKS=all; SL_N=1
  if [ -n "$out" ]; then
    SL_N="$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
    if [ "$SL_CUR" -gt "$SL_N" ]; then echo "the plan is on slice $SL_CUR but has only $SL_N slice(s)" >&2; return 1; fi
    SL_TASKS="$(printf '%s\n' "$out" | awk -v k="$SL_CUR" '$1 == k { $1 = ""; sub(/^ /, ""); gsub(/ /, ","); print }')"
  elif [ "$SL_CUR" -gt 1 ]; then
    echo "the plan is on slice $SL_CUR but has no slices section" >&2; return 1
  fi
  return 0
}

# The items the tester maps to tests, from the approved part on stdin; one line each, "<id><TAB><text>".
#   MSW-<n>  in "## Must still work": a bullet (after at most one space: -, * or <n>.), a data row of a table
#            (the text between its outer pipes), or any other prose line; a line indented by two or more spaces
#            or a tab that is not a table row continues the item above it (joined by one space), nested
#            bullets included. A blank line, heading, hint line or table row ends the item.
#   EX-<n>   in "## Tests": a bullet whose text starts "Example:" (any case), continuations as above.
# HTML comments and hint lines (ishint) are never items. The text is the line without its bullet, trimmed;
# a carriage return is dropped, and NUL, \001 and \034 (the separators the readers use) become a space, so
# the same bytes come back from the table. The caller applies the limits (none here).
msw_items() {
  tr '\000\001\034' '   ' | tr -d '\r' | LC_ALL=C awk "$ISHINT_AWK$WALK_AWK"'
    function trim(s) { gsub(/^[ \t]+/, "", s); gsub(/[ \t]+$/, "", s); return s }
    function close_item() {
      if (open && cur != "") {
        if (kind == "m") id = "MSW-" (++nm); else id = "EX-" (++ne)
        print id "\t" cur
      }
      open = 0; cur = ""
    }
    # A bullet starts after at most one space; sets btext to the text after the marker.
    function bullet(l,   t) {
      if (l !~ /^ ?([-*]|[0-9]+\.)[ \t]+[^ \t]/) return 0
      t = l; sub(/^ ?([-*]|[0-9]+\.)[ \t]+/, "", t); btext = trim(t)
      return 1
    }
    function indented(l) { return (l ~ /^\t/ || l ~ /^  /) }
    function begin(k, t) { close_item(); open = 1; kind = k; cur = t }
    function more(t) { cur = (cur == "" ? "" : cur " ") t }
    {
      k = walk($0); line = W_LINE
      if (k == "comment") next
      if (k == "heading") { close_item(); sec = W_SEC; next }
      if (sec != "must still work" && sec != "tests") next
      if (k == "blank" || k == "hint") { close_item(); next }
      if (k == "thead" || k == "tsep" || k == "thint") { close_item(); next }
      if (k == "trow") {
        close_item()
        if (sec == "must still work") {
          t = $0; sub(/^[ \t]*\|/, "", t); sub(/\|[ \t]*$/, "", t); t = trim(t)
          if (t != "") { begin("m", t); close_item() }
        }
        next
      }
      # k == "text"
      if (trim(line) ~ /^([-*]|[0-9]+\.)$/) { close_item(); next }
      if (sec == "must still work") {
        if (bullet(line)) { begin("m", btext); next }
        if (indented(line) && open) { more(trim(line)); next }
        begin("m", trim(line)); next
      }
      # Tests
      if (bullet(line)) {
        if (tolower(substr(btext, 1, 8)) == "example:") begin("e", btext); else close_item()
        next
      }
      if (indented(line) && open) { more(trim(line)); next }
      close_item()
    }
    END { close_item() }'
}

# The number of examples the plan's ticket lists, from ticket-check.sh examples (it reads plans/<KEY>/raw/).
# Prints the number and returns 0; returns 3, printing nothing, when there is nothing to count (no ticket:
# header, not a ticket key, no raw/ directory); returns 1 when the count cannot be read. Never prints
# ticket text. The plan is in $plan; run from the main checkout.
# ASDLC_KEY_RE comes from key-lib.sh, via learn-lib.sh (sourced at the top of this library).
plan_ticket_examples() {
  local key out rc=0
  has_block "$plan" || return 3
  key="$(hdr_get "$plan" ticket)"
  if has_eol "$key" || ! re_ok "$key" "^${ASDLC_KEY_RE}\$"; then return 3; fi
  [ -d "$(dirname "$plan")/$key/raw" ] && [ ! -L "$(dirname "$plan")/$key" ] || return 3
  out="$("$BASH" "$_pld/../jira/scripts/ticket-check.sh" examples "$key" 2>/dev/null)" || rc=$?
  [ "$rc" -eq 0 ] || return 1
  re_ok "$out" '^EXAMPLES [0-9]{1,6}$' || return 1
  printf '%s\n' "${out#EXAMPLES }"
}

# ---- validate warnings W1-W4: the access-rules and known-traps files (warn only, never INVALID) ----
# plan_section_lines <section, lower-case>: the text lines of that "## " section of the approved part on
# stdin (HTML comments, hint lines and blank lines left out). The one section walk (WALK_AWK).
plan_section_lines() {
  awk -v want="$1" "$ISHINT_AWK$WALK_AWK"'
    { k = walk($0); if (k == "heading") { cur = W_SEC; next }
      if (cur == want && (k == "text" || k == "trow" || k == "thead")) print $0 }'
}

# learn__cited <needle> word|text: the text on stdin holds the needle, case-insensitive (status 0 or 1).
# word: the needle is no part of a longer name (T-0031 does not satisfy T-003); text: a plain substring.
learn__cited() {
  N="$1" M="$2" awk '
    BEGIN { n = tolower(ENVIRON["N"]); w = (ENVIRON["M"] == "word"); L = length(n) }
    { h = tolower($0); pos = 1
      while (L > 0 && (i = index(substr(h, pos), n)) > 0) {
        s = pos + i - 1
        b = (s > 1) ? substr(h, s - 1, 1) : ""; a = substr(h, s + L, 1)
        if (!w || (b !~ /[a-z0-9_-]/ && a !~ /[a-z0-9_-]/)) { found = 1; exit }
        pos = s + 1
      } }
    END { exit !found }'
}

# learn__header_value <impact.md> <key>: the value of the header line "<key>: <value>" (the lines above
# and including "Sensitive topics:", never the hit lines below); empty when there is no such line.
learn__header_value() {
  LC_ALL=C awk -v key="$2" '
    { if (index($0, key ": ") == 1) { print substr($0, length(key) + 3); exit }
      if (index($0, "Sensitive topics: ") == 1) exit }' "$1"
}

# learn__words <text>: the words of letters (2 to 40) in a comma or "|" separated list, lower-cased,
# as a comma list. "none" and anything else are dropped.
learn__words() {
  printf '%s\n' "${1%% | *}" | LC_ALL=C tr 'A-Z,' 'a-z\n' | LC_ALL=C awk '
    { gsub(/^[ \t]+|[ \t]+$/, ""); if ($0 ~ /^[a-z][a-z]+$/ && length($0) <= 40 && $0 != "none" && !($0 in seen)) {
        seen[$0] = 1; printf "%s%s", (c++ ? "," : ""), $0 } } END { print "" }'
}

# learn_warnings <ID>: warnings on stderr, always status 0. It runs only for a plan whose impact.md has
# the "Known traps matched:" header line (a scan from 1.23.0 on), so earlier plans stay quiet. It does not
# use the display lines: it recomputes the match over plans/<ID>/terms.txt and the current docs
# (learn_match). The plan is in $plan; run from the main checkout. Nothing of the plan or the docs but
# ids, headings of the docs files and the one access topic word reaches stderr.
#   W1 a known trap matches the terms and its id is not in Context used
#   W2 an access-rules entry matches the terms and its heading is not in Context used
#   W3 the plan's Topics names an access topic, no access-rules heading is cited in Context used, and no
#      open question says "access rules missing for"
#   W4 a task names a file where an entry's access check lives, and no task names the access-rules file
learn_warnings() {
  local id="$1" imp="plans/$1/impact.md" terms="plans/$1/terms.txt" top conf apath tpath
  local sens acct approved ctx oq changes cut=0 hit w tmp hits pairs rc
  [ -f "$imp" ] && [ ! -L "$imp" ] && [ -f "$terms" ] && [ ! -L "$terms" ] || return 0
  [ -n "$(learn__header_value "$imp" "Known traps matched")" ] || return 0
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || top="$PWD"
  conf="$( ( ASDLC_CONF_OPTIONAL=1; . "$_pld/../jira/scripts/lib.sh"; asdlc_load_conf
             printf '%s\n%s\n' "$ACCESS_RULES_PATH" "$KNOWN_TRAPS_PATH" ) 2>/dev/null )" || cut=1
  if [ "$cut" -eq 0 ]; then
    apath="${conf%%$'\n'*}"; tpath="${conf#*$'\n'}"
    learn_path_ok "$apath" "$top" || apath=""
    learn_path_ok "$tpath" "$top" || tpath=""
  fi
  sens="$(learn__words "$(learn__header_value "$imp" "Sensitive topics")")"
  acct="$(learn__words "$(learn__header_value "$imp" "Access topics")")"
  approved="$(body_of "$plan" | approved_part)" || approved=""
  ctx="$(printf '%s\n' "$approved" | plan_section_lines "context used")"
  oq="$(printf '%s\n' "$approved" | plan_section_lines "open questions")"
  changes="$(printf '%s\n' "$approved" | plan_section_lines "changes")"
  if [ "$cut" -eq 0 ] && [ -n "$tpath" ]; then       # W1
    hits="$(learn_match "$terms" "$sens" "$top/$tpath" traps all)" || cut=1
    if [ "$cut" -eq 0 ]; then
      while IFS= read -r hit; do
        w="${hit%%$'\t'*}"; [ -n "$w" ] || continue
        printf '%s\n' "$ctx" | learn__cited "$w" word ||
          echo "warn: Context used: known trap $w matches this change's terms but is not cited" >&2
      done <<EOT
$hits
EOT
    fi
  fi
  if [ "$cut" -eq 0 ] && [ -n "$apath" ]; then       # W2
    hits="$(learn_match "$terms" "$sens" "$top/$apath" access all)" || cut=1
    if [ "$cut" -eq 0 ]; then
      while IFS= read -r hit; do
        w="${hit%%$'\t'*}"; [ -n "$w" ] || continue
        printf '%s\n' "$ctx" | learn__cited "$w" text ||
          echo "warn: Context used: access-rules entry \"$w\" matches this change's terms but is not cited" >&2
      done <<EOT
$hits
EOT
    fi
  fi
  if [ "$cut" -eq 0 ] && [ -n "$acct" ]; then        # W3
    tmp="$(mktemp "${TMPDIR:-/tmp}/learn-topics.XXXXXX")" || tmp=""
    if [ -n "$tmp" ]; then
      plan_topics_value <<EOT | head -n 1 | head -c 4096 > "$tmp" || true
$approved
EOT
      if [ -s "$tmp" ]; then
        rc=0; hit="$("$LEARN_CORE" --topic-hits "$acct" "$tmp" 2>/dev/null)" || rc=$?
        [ "$rc" -eq 0 ] || cut=1
      else
        hit=""
      fi
      rm -f "$tmp"
    else
      cut=1; hit=""
    fi
    if [ -n "$hit" ]; then
      w="${hit#*$'\t'}"; w="${w%%$'\n'*}"
      hits=0
      if [ -n "$apath" ]; then
        while IFS= read -r pairs; do
          [ -n "$pairs" ] || continue
          printf '%s\n' "$ctx" | learn__cited "${pairs%%$'\t'*}" text && { hits=1; break; }
        done <<EOT
$(learn_access "$top/$apath")
EOT
      fi
      if [ "$hits" -eq 0 ] && ! printf '%s\n' "$oq" | learn__cited "$LEARN_ASK_MISSING" text; then
        echo "warn: Risk names the access topic \"$w\" but no access-rules entry is cited and no open question says \"$LEARN_ASK_MISSING <thing>\"" >&2
      fi
    fi
  fi
  if [ "$cut" -eq 0 ] && [ -n "$apath" ]; then      # W4
    pairs="$(learn_access "$top/$apath")"
    hits="$(printf '%s\n' "$changes" | PAIRS="$pairs" APATH="$apath" LC_ALL=C awk '
      BEGIN { np = split(ENVIRON["PAIRS"], P, "\n"); ap = ENVIRON["APATH"]; task = 0 }
      { s = $0
        if (s ~ /^###[ \t]+[Tt][Aa][Ss][Kk][ \t]+[0-9]/) { t = s; sub(/^###[ \t]+[Tt][Aa][Ss][Kk][ \t]+/, "", t); match(t, /^[0-9]+/); task = substr(t, 1, RLENGTH) + 0; next }
        # Only the files a task changes count: its "Files:" line, not a path named in passing ("x.py has no diff").
        if (s !~ /^[ \t]*([-*+][ \t]*)?(\*\*)?[Ff][Ii][Ll][Ee][Ss](\*\*)?[ \t]*:/) next
        gsub(/[^A-Za-z0-9._\/-]/, " ", s); nt = split(s, T, " ")
        for (i = 1; i <= nt; i++) {
          sub(/[.,;:)]+$/, "", T[i]); if (T[i] == "") continue
          if (T[i] == ap) upd = 1
          if (task == 0) continue
          for (j = 1; j <= np; j++) {
            nf = split(P[j], F, "\t"); head = F[1]; nc = split(F[nf], C, ",")
            for (c = 1; c <= nc; c++) if (C[c] == T[i] && !((task SUBSEP j) in seen)) {
              seen[task SUBSEP j] = 1; out[++no] = task "\t" head "\t" T[i] } } } }
      END { if (!upd) for (k = 1; k <= no; k++) print out[k] }')" || cut=1
    if [ "$cut" -eq 0 ]; then
      while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        w="${hit#*$'\t'}"
        echo "warn: Changes: Task ${hit%%$'\t'*} changes ${w#*$'\t'}, where the access check for \"${w%%$'\t'*}\" lives, and no task updates $apath" >&2
      done <<EOT
$hits
EOT
    fi
  fi
  [ "$cut" -eq 0 ] || echo "warn: the access-rules and known-traps match could not run" >&2
  return 0
}

# VALID (0) or INVALID (20) on stdout; the problems go to stderr. Checks only the approved part.
do_validate() {
  local id="" has=0 rc=0
  if has_block "$plan"; then id="$(hdr_get "$plan" ticket)"; fi
  if [ -z "$id" ]; then plan_base; id="$PLAN_BASE"; fi
  if ! has_eol "$id" && re_ok "$id" '^[A-Za-z0-9][A-Za-z0-9._-]*$' && [ -f "plans/$id/impact.md" ]; then has=1; fi
  body_of "$plan" | approved_part | validate_part "$has" || rc=$?
  body_of "$plan" | approved_part | slices_part >/dev/null || rc=$?
  # A warning only (never INVALID): fewer Example: lines than the ticket lists examples.
  local n_ex="" m_ex=0 ex_rc=0
  n_ex="$(plan_ticket_examples)" || ex_rc=$?
  if [ "$ex_rc" -eq 0 ] && [ -n "$n_ex" ]; then
    m_ex="$(body_of "$plan" | approved_part | msw_items | grep -c '^EX-' || true)"
    if [ "$m_ex" -lt "$n_ex" ]; then echo "warn: Tests: the ticket lists $n_ex examples, the plan has $m_ex Example: lines" >&2; fi
  fi
  # Warnings only: an ignored known trap or access-rules entry, a missing access question (learn_warnings).
  if [ "$has" -eq 1 ]; then learn_warnings "$id" || true; fi
  if [ "$rc" -eq 0 ]; then echo VALID; return 0; fi
  echo INVALID; return 20
}
