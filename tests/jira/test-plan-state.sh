#!/usr/bin/env bash
# plan-state.sh: header block, hash binding, states, transitions, injection, legacy markers.
. "$(dirname "$0")/helpers.sh"
PS="$SHARED/plan-state.sh"; PA="$SHARED/plan-approve.sh"

body() { printf '# PROJ-1: plan\n\n## Changes\n1. do it\n'; }
bodyhash() { body | shasum -a 256 | awk '{print $1}'; }
# stamp appends a blank line, the progress line and "## Progress"; the hash covers the body
# plus that blank line, i.e. everything above the progress line.
PROGRESS='<!-- asdlc:progress -->'
# plan_hash is sha256("asdlc-plan-v2\n" + approved part), computed here independently.
approvedhash() { { printf 'asdlc-plan-v2\n'; body; echo; } | shasum -a 256 | awk '{print $1}'; }
# stamp's own hash (1.17.0): another domain over the same part, so it is never an approval hash.
stampedhash() { { printf 'asdlc-plan-stamp-v1\n'; body; echo; } | shasum -a 256 | awk '{print $1}'; }
stamped_body() { body; echo; echo "$PROGRESS"; echo "## Progress"; }
# Edit the approved part: insert a line just above the progress line (or append if none).
edit_approved() {  # <plan> <line>
  L="$2" awk -v p="$PROGRESS" '!done && index($0, p) == 1 {print ENVIRON["L"]; done=1} {print} END {if (!done) print ENVIRON["L"]}' \
    "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}
log_progress() { printf '%s\n' "$2" >> "$1"; }  # <plan> <line>: what an agent appends during a run

# A hand edit of the status line, to force any state (it no longer approves: approve() below does): through
# a temp file, because sed -i differs between BSD and GNU.
human_status() {  # <plan> <status>
  sed "1,/^-->/s/^status: .*/status: $2/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}
approve() { approve_plan "$1"; }   # what plan-approve.sh writes (helpers.sh), minus its checks
mk() { body > "plans/$1.plan.md"; "$PS" stamp "plans/$1.plan.md" >/dev/null; }  # <KEY>: fresh, pending
assert_status() { assert_eq "$("$PS" get "$1" status)" "$2" "${3:-status}"; }
assert_same() { if cmp -s "$1" "$2"; then ok; else nok "${3:-file} changed"; fi; }

t "stamp writes the header over the body hash"
sandbox; mkdir plans; body > plans/PROJ-1.plan.md
run "$PS" stamp plans/PROJ-1.plan.md
assert_eq "$CODE" "0" "exit"
assert_eq "$(head -n1 plans/PROJ-1.plan.md)" "<!-- asdlc" "marker"
assert_eq "$("$PS" get plans/PROJ-1.plan.md ticket)" "PROJ-1" "ticket from filename"
assert_eq "$("$PS" get plans/PROJ-1.plan.md status)" "pending"
assert_eq "$("$PS" get plans/PROJ-1.plan.md plan_hash)" "stamped-sha256:$(stampedhash)" "stamp's hash of the approved part"
assert_eq "$(sed '1,/^-->$/d' plans/PROJ-1.plan.md)" "$(stamped_body)" "body kept, progress section added"

t "pending -> PENDING (10); a human-approved plan -> RUNNABLE (0)"
run "$PS" check plans/PROJ-1.plan.md; assert_eq "$OUT/$CODE" "PENDING/10"
approve plans/PROJ-1.plan.md
run "$PS" check plans/PROJ-1.plan.md; assert_eq "$OUT/$CODE" "RUNNABLE/0"

t "set branch/pr keeps the hash valid and bumps updated"
"$PS" set plans/PROJ-1.plan.md branch feature/PROJ-1-x >/dev/null
"$PS" set plans/PROJ-1.plan.md pr https://example.org/pr/1 >/dev/null
assert_eq "$("$PS" get plans/PROJ-1.plan.md branch)" "feature/PROJ-1-x"
assert_eq "$("$PS" get plans/PROJ-1.plan.md pr)" "https://example.org/pr/1"
run "$PS" check plans/PROJ-1.plan.md; assert_eq "$OUT" "RUNNABLE"

t "editing the body after approval -> EDITED (11)"
edit_approved plans/PROJ-1.plan.md "2. sneak in"
run "$PS" check plans/PROJ-1.plan.md; assert_eq "$OUT/$CODE" "EDITED/11"
assert_contains "$ERR" "plan body changed"

t "re-stamp resets to pending over the edited body"
"$PS" stamp plans/PROJ-1.plan.md PROJ-1 >/dev/null
run "$PS" check plans/PROJ-1.plan.md; assert_eq "$OUT" "PENDING"

t "check maps every status to its word and exit code"
for pair in executing/EXECUTING/12 done/DONE/13 failed/FAILED/14 skip/SKIP/15 rejected/SKIP/15 weird/PENDING/10; do
  human_status plans/PROJ-1.plan.md "${pair%%/*}"
  run "$PS" check plans/PROJ-1.plan.md; assert_eq "$OUT/$CODE" "${pair#*/}" "status ${pair%%/*}"
done

t "missing file or no header -> MISSING (16)"
run "$PS" check plans/nope.plan.md; assert_eq "$OUT/$CODE" "MISSING/16"
body > plans/PROJ-2.plan.md
run "$PS" check plans/PROJ-2.plan.md; assert_eq "$OUT/$CODE" "MISSING/16"
run "$PS" set plans/PROJ-2.plan.md status pending
assert_eq "$CODE" "16" "set without header"
assert_eq "$(cat plans/PROJ-2.plan.md)" "$(body)" "file untouched"
run "$PS" reset-executing plans/PROJ-2.plan.md
assert_eq "$CODE" "16" "reset-executing without header"

t "set rejects other fields"
run "$PS" set plans/PROJ-1.plan.md plan_hash sha256:0; assert_eq "$CODE" "2"

# ---- SF-1: the state machine behind "set <plan> status <v>" ----------------------------

t "set status approved is refused from every state, and changes nothing"
for s in pending approved executing done failed skip; do
  mk T; P=plans/T.plan.md; human_status "$P" "$s"; cp "$P" "$SB/orig"
  run "$PS" set "$P" status approved
  assert_eq "$CODE" "2" "approved from $s"
  assert_contains "$ERR" "/asdlc:plan approve" "approved from $s"
  assert_same "$P" "$SB/orig" "plan after refused approve from $s"
done

t "executing needs RUNNABLE: refused from pending, stale, executing, done, failed, skip"
mk T; P=plans/T.plan.md
for s in pending executing done failed skip; do
  human_status "$P" "$s"; cp "$P" "$SB/orig"
  run "$PS" set "$P" status executing
  assert_eq "$CODE" "2" "executing from $s"
  assert_contains "$ERR" "RUNNABLE" "executing from $s"
  assert_same "$P" "$SB/orig" "plan after refused executing from $s"
done
mk T; approve "$P"; edit_approved "$P" "3. sneak in"; cp "$P" "$SB/orig"
run "$PS" set "$P" status executing
assert_eq "$CODE" "2" "executing from EDITED"
assert_same "$P" "$SB/orig" "plan after refused executing from EDITED"

t "executing from RUNNABLE is allowed"
mk T; approve "$P"
run "$PS" set "$P" status executing
assert_eq "$CODE" "0" "exit"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "EXECUTING/12"

t "done and failed only follow executing"
for v in done failed; do
  for s in pending approved done failed skip; do
    mk T; human_status "$P" "$s"; cp "$P" "$SB/orig"
    run "$PS" set "$P" status "$v"
    assert_eq "$CODE" "2" "$v from $s"
    assert_contains "$ERR" "executing" "$v from $s"
    assert_same "$P" "$SB/orig" "plan after refused $v from $s"
  done
  mk T; approve "$P"; "$PS" set "$P" status executing >/dev/null
  run "$PS" set "$P" status "$v"
  assert_eq "$CODE" "0" "$v from executing"
  assert_status "$P" "$v" "status after $v"
done

t "pending, skip and rejected are always allowed (they fail closed)"
for v in pending skip rejected; do
  for s in pending approved executing done failed skip; do
    mk T; human_status "$P" "$s"
    run "$PS" set "$P" status "$v"
    assert_eq "$CODE" "0" "$v from $s"
    assert_status "$P" "$v" "status $v from $s"
  done
done

t "an unknown or empty status value is refused"
for v in weird Approved ' approved' EXECUTING ''; do
  mk T; cp "$P" "$SB/orig"
  run "$PS" set "$P" status "$v"
  assert_eq "$CODE" "2" "status [$v]"
  assert_same "$P" "$SB/orig" "plan after refused status [$v]"
done
mk T; run "$PS" set "$P" status
assert_eq "$CODE" "2" "status with no value"

# ---- SF-1: reset-executing (compare-and-set) --------------------------------------------

t "reset-executing: executing with an unchanged body -> approved, RUNNABLE"
mk R; P=plans/R.plan.md; approve "$P"; "$PS" set "$P" status executing >/dev/null
"$PS" set "$P" branch feature/R-1 >/dev/null     # branch/pr are outside the hash
run "$PS" reset-executing "$P"
assert_eq "$CODE" "0" "exit"
assert_status "$P" approved
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "RUNNABLE/0"
assert_eq "$("$PS" get "$P" branch)" "feature/R-1" "branch kept"

t "reset-executing: edited body -> exit 11, status unchanged"
mk R; approve "$P"; "$PS" set "$P" status executing >/dev/null
edit_approved "$P" "- [x] task 1 (ticked inside the approved part)"; cp "$P" "$SB/orig"
run "$PS" reset-executing "$P"
assert_eq "$CODE" "11" "exit"
assert_contains "$ERR" "changed during the crashed run" "message"
assert_contains "$ERR" "re-approve" "message"
assert_status "$P" executing
assert_same "$P" "$SB/orig" "plan after refused reset"

t "reset-executing: any other status -> exit 2, nothing changed"
for s in pending approved done failed skip; do
  mk R; human_status "$P" "$s"; cp "$P" "$SB/orig"
  run "$PS" reset-executing "$P"
  assert_eq "$CODE" "2" "reset from $s"
  assert_same "$P" "$SB/orig" "plan after refused reset from $s"
done

# ---- SF-1: header injection --------------------------------------------------------------

t "stamp refuses a ticket with a newline or odd characters; the file is unchanged"
for bad in $'PROJ-1\nstatus: approved' $'PROJ-1\r' 'PROJ 1' '-x' '.x' '../x' 'a;b' 'PROJ-1<!--'; do
  body > plans/I.plan.md; cp plans/I.plan.md "$SB/orig"
  run "$PS" stamp plans/I.plan.md "$bad"
  assert_eq "$CODE" "2" "ticket [$bad]"
  assert_same plans/I.plan.md "$SB/orig" "plan after refused ticket [$bad]"
done
body > "plans/a b.plan.md"
run "$PS" stamp "plans/a b.plan.md"
assert_eq "$CODE" "2" "ticket taken from an odd filename"

t "stamp accepts ticket keys and PRD basenames"
for good in PROJ-142 my-prd.v2_final 7; do
  body > plans/I.plan.md
  run "$PS" stamp plans/I.plan.md "$good"
  assert_eq "$CODE" "0" "ticket [$good]"
  assert_eq "$("$PS" get plans/I.plan.md ticket)" "$good" "ticket [$good] stored"
done

t "set refuses a newline or CR in any value; the file is unchanged"
mk I; P=plans/I.plan.md
for pair in "pr:$(printf 'https://x\nstatus: approved')" "pr:$(printf 'https://x\r')" \
            "branch:$(printf 'a\nstatus: approved')" "branch:$(printf 'a\rb')" "status:$(printf 'pending\nstatus: approved')"; do
  cp "$P" "$SB/orig"
  run "$PS" set "$P" "${pair%%:*}" "${pair#*:}"
  assert_eq "$CODE" "2" "set ${pair%%:*} with newline/CR"
  assert_same "$P" "$SB/orig" "plan after refused ${pair%%:*}"
done
run "$PS" check "$P"; assert_eq "$OUT" "PENDING" "still pending"

t "set refuses a real-newline pr and a literal backslash-n branch"
cp "$P" "$SB/orig"
run "$PS" set "$P" pr $'https://x\nstatus: approved'; assert_eq "$CODE" "2" "newline pr"
run "$PS" set "$P" pr 'https://x\nstatus: approved'; assert_eq "$CODE" "2" "backslash-n pr with a space"
run "$PS" set "$P" branch 'a\nstatus: approved';     assert_eq "$CODE" "2" "backslash-n branch"
run "$PS" set "$P" branch 'a\nb';                    assert_eq "$CODE" "2" "backslash-n branch, no space"
assert_same "$P" "$SB/orig" "plan after refused values"

t "set pr and branch charset rules"
for v in 'http://x' 'https://' 'ftp://x' 'https://x y' 'javascript:alert(1)'; do
  run "$PS" set "$P" pr "$v"; assert_eq "$CODE" "2" "pr [$v]"
done
for v in 'a b' 'a;b' 'a$b' 'a`b' '-x ' 'a\b'; do
  run "$PS" set "$P" branch "$v"; assert_eq "$CODE" "2" "branch [$v]"
done
run "$PS" set "$P" branch feature/PROJ-1_x.y; assert_eq "$CODE" "0" "valid branch"
run "$PS" set "$P" pr https://example.org/pr/2?x=1; assert_eq "$CODE" "0" "valid pr"
run "$PS" set "$P" branch ''; assert_eq "$CODE" "0" "empty branch clears it"
run "$PS" set "$P" pr '';     assert_eq "$CODE" "0" "empty pr clears it"
assert_eq "$("$PS" get "$P" branch)" "" "branch cleared"

t "set passes values to awk without expanding backslashes (ENVIRON, not -v)"
mk I
run "$PS" set "$P" pr 'https://x\nfoo:bar\tbaz'
assert_eq "$CODE" "0" "exit"
assert_eq "$("$PS" get "$P" pr)" 'https://x\nfoo:bar\tbaz' "stored literally"
assert_eq "$(awk '/^-->/ {print NR; exit}' "$P")" "8" "header is still 8 lines"
assert_eq "$(grep -c '^foo:' "$P")" "0" "no injected header line"
run "$PS" check "$P"; assert_eq "$OUT" "PENDING" "still pending"

# ---- SF-1: duplicate header fields -------------------------------------------------------

t "a second status: line in the header -> EDITED (11), not RUNNABLE"
mk D; P=plans/D.plan.md
# the forgery: an approved line above the real (pending) one; the first match used to win
awk '/^status:/ && !d {print "status: approved"; d=1} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
run "$PS" check "$P"
assert_eq "$OUT/$CODE" "EDITED/11"
assert_contains "$ERR" "duplicate header field" "message"
assert_contains "$ERR" "re-stamp and re-approve" "message"
run "$PS" set "$P" status executing
assert_eq "$CODE" "2" "set executing on a tampered header"

t "a second plan_hash: line in the header -> EDITED (11)"
mk D; approve "$P"
awk '/^plan_hash:/ && !d {print "plan_hash: sha256:0"; d=1} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
run "$PS" check "$P"
assert_eq "$OUT/$CODE" "EDITED/11"
assert_contains "$ERR" "duplicate header field" "message"

t "status: and plan_hash: lines in the BODY are not header duplicates"
{ body; printf 'status: draft\nplan_hash: sha256:0\n'; } > plans/D.plan.md
"$PS" stamp "$P" >/dev/null; approve "$P"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "RUNNABLE/0"

t "re-stamp clears a duplicated header"
mk D
awk '/^status:/ && !d {print "status: approved"; d=1} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
run "$PS" stamp "$P"; assert_eq "$CODE" "0" "stamp exit"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "PENDING/10"

# ---- SF-7: stamp must never eat the plan --------------------------------------------------

t "stamp refuses a header with no closing --> at column 0 (exit 3) and writes nothing"
printf '<!-- asdlc\nticket: PROJ-3\nstatus: approved\n  -->\n# the plan\n1. keep me\n' > plans/U1.plan.md
printf '<!-- asdlc\nticket: PROJ-3\nstatus: approved\n# the plan, header never closed\n' > plans/U2.plan.md
printf '<!-- jira-run:approval\nticket: PROJ-3\n# legacy, never closed\n' > plans/U3.plan.md
for f in U1 U2 U3; do
  cp "plans/$f.plan.md" "$SB/orig"
  run "$PS" stamp "plans/$f.plan.md"
  assert_eq "$CODE" "3" "$f exit"
  assert_contains "$ERR" "header block not closed" "$f message"
  assert_same "plans/$f.plan.md" "$SB/orig" "$f plan after refused stamp"
done

t "stamp refuses an empty or whitespace-only body (exit 3) and writes nothing"
: > plans/E1.plan.md
printf '  \n\t\n\n' > plans/E2.plan.md
printf '<!-- asdlc\nticket: PROJ-4\nstatus: approved\nplan_hash: sha256:0\n-->\n' > plans/E3.plan.md
printf '<!-- asdlc\nticket: PROJ-4\nstatus: approved\n-->\n \n\t\n' > plans/E4.plan.md
for f in E1 E2 E3 E4; do
  cp "plans/$f.plan.md" "$SB/orig"
  run "$PS" stamp "plans/$f.plan.md"
  assert_eq "$CODE" "3" "$f exit"
  assert_contains "$ERR" "empty plan body" "$f message"
  assert_same "plans/$f.plan.md" "$SB/orig" "$f plan after refused stamp"
done

t "a refused stamp leaves no temp files behind"
mkdir "$SB/tmp"
TMPDIR="$SB/tmp" "$PS" stamp plans/E1.plan.md >/dev/null 2>&1
TMPDIR="$SB/tmp" "$PS" stamp plans/U1.plan.md >/dev/null 2>&1
assert_eq "$(ls "$SB/tmp" | wc -l | tr -d ' ')" "0" "temp files left in TMPDIR"

# ---- legacy marker ------------------------------------------------------------------------

t "the legacy in-repo marker still checks, sets and resets"
for marker in '<!-- jira-run:approval'; do
  { echo "$marker"; echo "ticket: PROJ-9"; echo "status: approved"
    echo "plan_hash: sha256:$(bodyhash)"; echo "branch:"; echo "pr:"
    echo "updated: 2026-01-01T00:00:00Z"; echo "-->"; body; } > plans/PROJ-9.plan.md
  run "$PS" check plans/PROJ-9.plan.md; assert_eq "$OUT" "RUNNABLE" "$marker check"
  "$PS" set plans/PROJ-9.plan.md status executing >/dev/null
  assert_eq "$("$PS" get plans/PROJ-9.plan.md status)" "executing" "$marker set"
  assert_eq "$(head -n1 plans/PROJ-9.plan.md)" "$marker" "$marker kept by set"
  "$PS" reset-executing plans/PROJ-9.plan.md >/dev/null
  run "$PS" check plans/PROJ-9.plan.md; assert_eq "$OUT" "RUNNABLE" "$marker reset-executing"
  "$PS" stamp plans/PROJ-9.plan.md >/dev/null
  assert_eq "$(head -n1 plans/PROJ-9.plan.md)" "<!-- asdlc" "$marker upgraded by stamp"
  assert_eq "$("$PS" get plans/PROJ-9.plan.md plan_hash)" "stamped-sha256:$(stampedhash)" "$marker re-stamped over the approved part"
done

# ---- The progress log: outside the approval hash, so a crashed run can resume ----------

t "progress logged below the progress line keeps the plan RUNNABLE"
mk G; P=plans/G.plan.md; approve "$P"
log_progress "$P" "- Task 1: DONE — files a.py"
log_progress "$P" "- Task 1: TEST: PASS (3 tests)"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "RUNNABLE/0"

t "a crash after progress: reset-executing restores the approval"
mk G; approve "$P"; "$PS" set "$P" status executing >/dev/null
log_progress "$P" "- Task 1: DONE — files a.py"
run "$PS" reset-executing "$P"
assert_eq "$CODE" "0" "exit"; assert_status "$P" approved
run "$PS" check "$P"; assert_eq "$OUT" "RUNNABLE" "after reset"
assert_contains "$(cat "$P")" "- Task 1: DONE — files a.py" "progress kept"

t "a task edited above the progress line still invalidates the approval"
mk G; approve "$P"; edit_approved "$P" "### Task 9: something new"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "EDITED/11"

t "a second progress line is tampering: check says EDITED, stamp refuses"
mk G; approve "$P"; edit_approved "$P" "$PROGRESS"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "EDITED/11"
assert_contains "$ERR" "more than one" "message"
cp "$P" "$SB/orig"
run "$PS" stamp "$P"
assert_eq "$CODE" "3" "stamp exit"; assert_same "$P" "$SB/orig" "plan after refused stamp"

t "re-stamp keeps one progress section but empties what it logged (MF-2)"
mk G; log_progress "$P" "- Task 1: TEST PASS — ok"; log_progress "$P" "- Task 2: EXECUTOR DONE — x"
run "$PS" stamp "$P"
assert_eq "$CODE" "0" "exit"
assert_contains "$ERR" "dropped 2 progress log line(s)" "stderr"
assert_eq "$(grep -c "^$PROGRESS" "$P")" "1" "one progress line"
assert_not_contains "$(cat "$P")" "TEST PASS" "log emptied"
assert_eq "$(sed '1,/^-->$/d' "$P")" "$(stamped_body)" "body, canonical line, empty section"
assert_eq "$("$PS" get "$P" plan_hash)" "stamped-sha256:$(stampedhash)" "same stamp hash"
mk G; run "$PS" stamp "$P"
assert_eq "$ERR" "" "no drop message for an empty log"

t "stamp's stored hash is the stamp-domain hash of the approved part: neither the v2 nor the legacy approval hash"
mk G
want="$({ printf 'asdlc-plan-stamp-v1\n'; sed '1,/^-->$/d' "$P" | awk -v p="$PROGRESS" '$0==p {exit} {print}'; } | shasum -a 256 | awk '{print $1}')"
assert_eq "$("$PS" get "$P" plan_hash)" "stamped-sha256:$want" "stamp hash"
v2="$({ printf 'asdlc-plan-v2\n'; sed '1,/^-->$/d' "$P" | awk -v p="$PROGRESS" '$0==p {exit} {print}'; } | shasum -a 256 | awk '{print $1}')"
legacy="$(sed '1,/^-->$/d' "$P" | awk -v p="$PROGRESS" '$0==p {exit} {print}' | shasum -a 256 | awk '{print $1}')"
case "$("$PS" get "$P" plan_hash)" in *"$v2"|*"$legacy") nok "stamp wrote an approval digest" ;; *) ok ;; esac

t "MF-1: first stamp refuses a progress line already in the body (fenced, plain, CRLF)"
for kind in fenced plain crlf indented; do
  case "$kind" in
    fenced)   { body; printf '```\n%s\n```\n3. below\n' "$PROGRESS"; } > plans/M.plan.md ;;
    plain)    { body; printf '%s\n3. below\n' "$PROGRESS"; } > plans/M.plan.md ;;
    crlf)     { body; printf '%s\r\n## Progress\r\n' "$PROGRESS"; } > plans/M.plan.md ;;
    indented) { body; printf '  %s \n3. below\n' "$PROGRESS"; } > plans/M.plan.md ;;
  esac
  cp plans/M.plan.md "$SB/orig"
  run "$PS" stamp plans/M.plan.md
  assert_eq "$CODE" "3" "$kind exit"
  assert_contains "$ERR" "stamp adds the progress line itself" "$kind message"
  assert_same plans/M.plan.md "$SB/orig" "$kind plan after refused stamp"
done

t "MF-1: re-stamp with the line followed by something other than ## Progress -> exit 3, unchanged"
mk G; { sed '/^## Progress$/,$d' "$P"; printf '## Tasks\n- Task 1: a\n'; } > "$P.tmp" && mv "$P.tmp" "$P"; cp "$P" "$SB/orig"
run "$PS" stamp "$P"
assert_eq "$CODE" "3" "exit"; assert_contains "$ERR" "## Progress" "message"
assert_same "$P" "$SB/orig" "plan after refused re-stamp"
mk G; { sed '/^## Progress$/,$d' "$P"; printf '\n\n## Progress\n- Task 1: TEST PASS\n'; } > "$P.tmp" && mv "$P.tmp" "$P"
run "$PS" stamp "$P"; assert_eq "$CODE" "0" "blank lines before the heading are fine"

t "probe: stamp, approve, then a fenced progress line mid-plan hides an edited task -> not RUNNABLE"
mk G; approve "$P"
awk '/^2\. |^1\. do it/ && !d {print; print "```"; print "'"$PROGRESS"'"; print "```"; d=1; next} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
printf '3. sneak in below the fake line\n' > "$SB/add"
awk -v add="$(cat "$SB/add")" '{print} /^```$/ {c++; if (c==2) print add}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
run "$PS" check "$P"
assert_eq "$OUT/$CODE" "EDITED/11" "state"
run "$PS" set "$P" status executing; assert_eq "$CODE" "2" "executing refused"

t "SF-1: a legacy approved plan (no line, plain body hash) is RUNNABLE; with the line and a new task it is EDITED"
{ echo "<!-- asdlc"; echo "ticket: PROJ-8"; echo "status: approved"
  echo "plan_hash: sha256:$(bodyhash)"; echo "branch:"; echo "pr:"
  echo "updated: 2026-01-01T00:00:00Z"; echo "-->"; body; } > plans/L.plan.md
run "$PS" check plans/L.plan.md; assert_eq "$OUT/$CODE" "RUNNABLE/0" "legacy"
{ echo "3. appended task"; echo "$PROGRESS"; echo "## Progress"; } >> plans/L.plan.md
run "$PS" check plans/L.plan.md; assert_eq "$OUT/$CODE" "EDITED/11" "legacy plan that gained a line"
sed 's/^3\. appended task$//' plans/L.plan.md > plans/L2.plan.md
run "$PS" check plans/L2.plan.md; assert_eq "$OUT" "EDITED" "even without a new task the v2 hash differs"

t "N-1: executing + duplicated progress line (EDITED): set failed works, executing does not"
mk G; approve "$P"; "$PS" set "$P" status executing >/dev/null
edit_approved "$P" "$PROGRESS"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "EDITED/11"
assert_contains "$ERR" "delete the extra" "message"
assert_not_contains "$ERR" "re-stamp" "message no longer says re-stamp"
run "$PS" set "$P" status failed; assert_eq "$CODE" "0" "failed from executing+EDITED"
mk G; approve "$P"; edit_approved "$P" "$PROGRESS"
run "$PS" set "$P" status failed; assert_eq "$CODE" "2" "failed from approved+EDITED still refused"

t "stamp refuses a plan whose approved part is empty"
printf '<!-- asdlc\nticket: PROJ-4\nstatus: approved\n-->\n%s\n%s\n- Task 1: DONE\n' "$PROGRESS" "## Progress" > plans/E.plan.md; cp plans/E.plan.md "$SB/orig"
run "$PS" stamp plans/E.plan.md
assert_eq "$CODE" "3" "exit"; assert_contains "$ERR" "empty plan body"
assert_same plans/E.plan.md "$SB/orig" "plan after refused stamp"

# ---- M2: new statuses, ID resolution, validate, approve, replan, progress ------------------

t "new statuses map to their word and exit code; set allows stale from any state (needs-info and blocked: only stub writes them, 1.19.0)"
mk N; P=plans/N.plan.md
for pair in stale/STALE/17 needs-info/NEEDS_INFO/18 blocked/BLOCKED/19; do
  human_status "$P" "${pair%%/*}"
  run "$PS" check "$P"; assert_eq "$OUT/$CODE" "${pair#*/}" "status ${pair%%/*}"
done
for v in stale; do
  for s in pending approved executing done failed skip; do
    mk N; human_status "$P" "$s"
    run "$PS" set "$P" status "$v"
    assert_eq "$CODE" "0" "$v from $s"
    assert_status "$P" "$v" "status $v from $s"
  done
done
# Edited on purpose (1.19.0): set no longer writes the two stub states.
for v in needs-info blocked; do
  for s in pending approved skip; do
    mk N; human_status "$P" "$s"; cp "$P" "$SB/orig"
    run "$PS" set "$P" status "$v"
    assert_eq "$CODE" "2" "$v from $s is refused"; assert_contains "$ERR" "only 'plan-state.sh stub' writes $v" "$v: says who writes it"
    assert_same "$P" "$SB/orig" "plan after refused set $v from $s"
  done
done

t "a bare ID and a path give the same result; a bad bare ID is refused"
mk PROJ-5; P=plans/PROJ-5.plan.md
for c in check get validate progress; do
  case "$c" in get) a="status" ;; *) a="" ;; esac
  run "$PS" $c PROJ-5 $a; o1="$OUT/$CODE/$ERR"
  run "$PS" $c "$P" $a;   o2="$OUT/$CODE/$ERR"
  assert_eq "$o1" "$o2" "$c by id vs path"
done
run "$PS" check 'PROJ 5'; assert_eq "$CODE" "2" "bad bare id"
run "$PS" check '-x';     assert_eq "$CODE" "2" "bare id with a leading dash"
run "$PS" check nope.md;  assert_eq "$OUT/$CODE" "MISSING/16" "a .md argument is a path"

# A complete, valid plan body. vbody <open-questions block>; vplan <ID> [block] writes the file.
vbody() {
  cat <<EOF
# PROJ-7: widget

## Goal
Let users export widgets.

## Context used
- ticket description

## What else uses this
| # | Where | Verdict | Why |
|---|-------|---------|-----|
| 1 | api/export.py:10 | needs change | reads the flag |

## Must still work
- An admin can still list widgets.

## Changes
### Task 1: add export
Goal: do it
Files: api/export.py

## Tests
- test_export covers the flag

## Risk
Topics: none
- low

## Open questions
$1

## Critic notes
| # | Severity | Finding | Evidence | Planner response |
|---|----------|---------|----------|------------------|
| 1 | note | nothing missing | PROJ-7 | addressed in Changes |
EOF
}
vplan() { vbody "${2:-None}" > "plans/$1.plan.md"; }

t "validate: a complete plan is VALID (exit 0); the unsure warning is not a failure"
vplan V; run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "valid"; assert_eq "$ERR" "" "no stderr"
vbody None | sed 's/needs change/unsure/' > plans/V.plan.md
run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "valid with unsure"
assert_contains "$ERR" 'warn: 1 row(s) in "What else uses this" marked unsure' "warning"

t "validate: a stamped plan is checked above the progress line only"
vplan V; "$PS" stamp plans/V.plan.md >/dev/null
printf '%s\n' '## Goal' '' >> plans/V.plan.md     # junk below the line must not matter
run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "stamped, valid"

t "validate: each rule fails INVALID (20) and names its section"
for sec in "Goal" "Context used" "What else uses this" "Must still work" "Changes" "Tests" "Risk" "Open questions" "Critic notes"; do
  vbody None | awk -v h="## $sec" '$0==h {skip=1; next} /^## / {skip=0} !skip {print}' > plans/X.plan.md
  run "$PS" validate X
  assert_eq "$OUT/$CODE" "INVALID/20" "missing $sec"
  assert_contains "$ERR" "$sec: missing section" "missing $sec"
done
vbody None | sed 's/^## Goal$/## GOAL/' > plans/X.plan.md
run "$PS" validate X; assert_eq "$OUT" "VALID" "headings are case-insensitive"
vbody None | sed 's/^Let users export widgets\.$/<describe the goal>/' > plans/X.plan.md
run "$PS" validate X; assert_contains "$ERR" "Goal: section is empty" "placeholder-only Goal"
vbody None | sed '/^- An admin can still/d' > plans/X.plan.md
run "$PS" validate X; assert_contains "$ERR" "Must still work: section is empty" "empty Must still work"
vbody None | sed '/^### Task 1/d;/^Goal: do it/d;/^Files: api/d' > plans/X.plan.md
run "$PS" validate X; assert_contains "$ERR" "Changes: section is empty" "empty Changes"
vbody None | sed '/^- test_export/d' > plans/X.plan.md
run "$PS" validate X; assert_contains "$ERR" "Tests: section is empty" "empty Tests"
vbody None | sed 's/^### Task 1: add export/Do the export./' > plans/X.plan.md
run "$PS" validate X; assert_eq "$OUT/$CODE" "INVALID/20" "no Task heading"
assert_contains "$ERR" 'Changes: no "### Task <n>" heading' "no Task heading"
vbody None | sed '/^| 1 | api\/export.py/d' > plans/X.plan.md
run "$PS" validate X; assert_contains "$ERR" "What else uses this: no table rows" "no usage rows"
vbody None | sed 's/^| 1 | api\/export.py.*$/No other uses found./' | sed '/^|---/d;/^| # | Where/d' > plans/X.plan.md
run "$PS" validate X; assert_contains "$ERR" "What else uses this: says" "No other uses found without impact.md"
mkdir -p plans/X; echo "# Impact scan: X" > plans/X/impact.md
run "$PS" validate X; assert_eq "$OUT/$CODE" "VALID/0" "No other uses found with impact.md"
rm -rf plans/X

t "validate: open questions (unchecked, checked without an answer, answered, None)"
vplan X '- [ ] Which format?'; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "unchecked"; assert_contains "$ERR" "Open questions: unanswered: Which format?" "unchecked"
vplan X '- [x] Which format?'; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "checked, no answer"; assert_contains "$ERR" "Open questions: checked but no" "checked, no answer"
assert_contains "$ERR" "Which format?" "names the question"
vplan X '- [x] Which format? -> Answer: CSV'; run "$PS" validate X; assert_eq "$OUT/$CODE" "VALID/0" "answered"

t "validate: critic blockers need a Planner response, and a disagree needs human accepted:"
crit() {  # <planner response>
  vbody None | sed "s/^| 1 | note | nothing missing | PROJ-7 | addressed in Changes |/| 1 | blocker | breaks export | api\/export.py:10 | $1 |/" > plans/X.plan.md
}
crit ''; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "blocker, empty response"; assert_contains "$ERR" "Critic notes: blocker row 1 has no Planner response" "empty"
crit 'disagree: not an issue'; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "blocker, disagree"; assert_contains "$ERR" "Critic notes: blocker row 1 is disagreed with" "disagree"
crit 'disagree: not an issue. human accepted: owner agrees'; run "$PS" validate X
assert_eq "$OUT/$CODE" "VALID/0" "blocker, human accepted"
crit 'addressed in Changes'; run "$PS" validate X; assert_eq "$OUT/$CODE" "VALID/0" "blocker, addressed"

# Rows written whole (the sed helper above cannot carry a pipe). Critic notes is the last section.
crow() {  # <full table row>
  vbody None | grep -v '^| 1 | note | nothing missing' > plans/X.plan.md; printf '%s\n' "$1" >> plans/X.plan.md
}
t "validate: critic rows fail closed on an unescaped pipe, an escaped one is text, severity is normalised"
crow "| 1 | blocker | uses grep -E 'a|b' | f.py:3 | |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "unescaped pipe"; assert_contains "$ERR" "Critic notes: row 1: cell count differs from the header" "names the cell count"
crow "| 1 | blocker | uses grep -E 'a\\|b' | f.py:3 | addressed in Changes |"; run "$PS" validate X
assert_eq "$OUT/$CODE/$ERR" "VALID/0/" "escaped pipe, answered"
crow "| 1 | blocker | uses grep -E 'a\\|b' | f.py:3 | |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "escaped pipe, no response"; assert_contains "$ERR" "blocker row 1 has no Planner response" "escaped pipe, empty"
crow "| 1 | **Blocker** | breaks export | f.py:3 | |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "**Blocker**, empty"
crow "| 1 | Blocker. | breaks export | f.py:3 | disagree: x |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "Blocker., disagree"; assert_contains "$ERR" "is disagreed with" "Blocker. disagree message"
crow "| 1 | blocker (access) | breaks export | f.py:3 | |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "INVALID/20" "blocker (access), empty"
crow "| 1 | blocker | breaks export | f.py:3 | disagree: x — human accepted: y |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "VALID/0" "disagree with human accepted"
crow "| 1 | should-fix | slow | f.py:3 | |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "VALID/0" "should-fix, empty response"
crow "| 1 | note | fine | f.py:3 | |"; run "$PS" validate X
assert_eq "$OUT/$CODE" "VALID/0" "note, empty response"

# ---- approve --------------------------------------------------------------------------------

t "approve: answering the open questions, then approving, recomputes the hash and makes the plan RUNNABLE"
vplan A '- [ ] Which format?'; "$PS" stamp plans/A.plan.md >/dev/null; P=plans/A.plan.md
old="$("$PS" get "$P" plan_hash)"
cp "$P" "$SB/orig"; run "$PA" A
assert_eq "$CODE" "20" "refused while a question is open"; assert_contains "$OUT" "INVALID" "says INVALID"
assert_contains "$ERR" "Open questions: unanswered" "names the question"
assert_same "$P" "$SB/orig" "invalid plan after refused approve"
sed 's/^- \[ \] Which format?/- [x] Which format? -> Answer: CSV/' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
log_progress "$P" "- Task 1: EXECUTOR DONE — earlier note"
progress_before="$(sed -n '/^<!-- asdlc:progress -->/,$p' "$P")"
run "$PA" A
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "approved A (approved-sha256:" "message"
assert_status "$P" approved
[ "$("$PS" get "$P" plan_hash)" != "$old" ] && ok || nok "hash not recomputed"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "RUNNABLE/0" "after approve"
assert_eq "$(sed -n '/^<!-- asdlc:progress -->/,$p' "$P")" "$progress_before" "progress section untouched"

t "approve: an approved plan edited by a human is re-approved with a new hash"
h1="$("$PS" get "$P" plan_hash)"
edit_approved "$P" "- an extra risk the human added"
run "$PS" check "$P"; assert_eq "$OUT" "EDITED" "edited"
run "$PA" A; assert_eq "$CODE" "0" "re-approve exit"
run "$PS" check "$P"; assert_eq "$OUT" "RUNNABLE" "runnable again"
[ "$("$PS" get "$P" plan_hash)" != "$h1" ] && ok || nok "hash unchanged after human edit"

t "approve: refused from needs-info and blocked whatever the header (1.19.0), stale (D9), RUNNABLE, executing, done, failed, skip"
for s in stale needs-info blocked approved executing done failed skip; do
  vplan A; "$PS" stamp "$P" >/dev/null
  if [ "$s" = approved ]; then "$PA" A >/dev/null; else human_status "$P" "$s"; fi
  cp "$P" "$SB/orig"; run "$PA" A
  assert_eq "$CODE" "2" "approve from $s"; assert_same "$P" "$SB/orig" "plan after refused approve from $s"
done
vplan A; "$PS" stamp "$P" >/dev/null; human_status "$P" stale; cp "$P" "$SB/orig"; run "$PA" A
assert_contains "$ERR" "STALE" "says STALE"; assert_contains "$ERR" "re-plan" "says to re-plan"
assert_same "$P" "$SB/orig" "stale plan after refused approve"

t "approve: there is no plan-state.sh approve (the approve path is plan-approve.sh only)"
vplan A; "$PS" stamp "$P" >/dev/null; cp "$P" "$SB/orig"
run "$PS" approve A; assert_eq "$CODE" "2" "exit"; assert_contains "$ERR" "unknown command" "message"
assert_same "$P" "$SB/orig" "plan"
run "$PA"; assert_eq "$CODE" "2" "no argument is a usage error"
run "$PA" 'a;b'; assert_eq "$CODE" "2" "bad bare id"
run "$PA" plans/nope.plan.md; assert_eq "$CODE" "2" "missing plan"

t "approve: a duplicated header field or progress line is not re-approvable"
vplan A; "$PS" stamp "$P" >/dev/null; "$PA" A >/dev/null
awk '/^status:/ && !d {print "status: approved"; d=1} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
cp "$P" "$SB/orig"; run "$PA" A; assert_eq "$CODE" "2" "duplicate header"; assert_same "$P" "$SB/orig" "plan"
vplan A; "$PS" stamp "$P" >/dev/null; "$PA" A >/dev/null; edit_approved "$P" "$PROGRESS"
cp "$P" "$SB/orig"; run "$PA" A; assert_eq "$CODE" "2" "duplicate progress line"; assert_same "$P" "$SB/orig" "plan"

t "approve: no header block -> 16, nothing written"
vplan A; cp "$P" "$SB/orig"; run "$PA" A
assert_eq "$CODE" "16" "exit"; assert_same "$P" "$SB/orig" "plan"

# ---- 1.17.0: only plan-approve.sh makes a plan RUNNABLE; the approved copy; diff-approved ------
apart() { sed '1,/^-->$/d' "$1" | awk -v p="$PROGRESS" '$0==p {exit} {print}'; }   # the approved part
v2of() { { printf 'asdlc-plan-v2\n'; apart "$1"; } | shasum -a 256 | awk '{print $1}'; }
set_hash() {  # <plan> <plan_hash value>: a hand edit of the plan_hash line
  H="$2" awk '!d && /^plan_hash:/ {print "plan_hash: " ENVIRON["H"]; d=1; next} {print}' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

t "1.17.0: the status line of a stamped plan edited to approved is PENDING (10), not RUNNABLE, and nothing builds it"
vplan A; "$PS" stamp "$P" >/dev/null; human_status "$P" approved
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "PENDING/10" "flipped"
assert_contains "$ERR" "never approved with /asdlc:plan approve" "says it was never approved"
assert_contains "$ERR" "/asdlc:plan approve A" "names the command"
run "$PS" validate "$P"; assert_eq "$OUT" "VALID" "a valid plan: only the check stops it"
cp "$P" "$SB/orig"; run "$PS" set "$P" status executing
assert_eq "$CODE" "2" "set executing refused"; assert_same "$P" "$SB/orig" "plan after refused executing"
# the kind prefix changed by hand too: the digest is still the stamp's, so it is EDITED, never RUNNABLE
for pre in sha256: approved-sha256:; do
  vplan A; "$PS" stamp "$P" >/dev/null; human_status "$P" approved
  h="$("$PS" get "$P" plan_hash)"; set_hash "$P" "$pre${h#stamped-sha256:}"
  run "$PS" check "$P"; assert_eq "$OUT/$CODE" "EDITED/11" "flipped, prefix rewritten to $pre"
done
# executing or waiting by hand: no scripted path back to approved, because there is no approval hash
vplan A; "$PS" stamp "$P" >/dev/null; human_status "$P" executing
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "EXECUTING/12" "executing by hand"
assert_contains "$ERR" "never approved" "executing by hand: says so"
cp "$P" "$SB/orig"; run "$PS" reset-executing "$P"
assert_eq "$CODE" "11" "reset-executing refused"; assert_contains "$ERR" "no approval hash" "message"
assert_same "$P" "$SB/orig" "plan after refused reset-executing"

t "1.17.0: plan-approve.sh makes the flipped plan RUNNABLE, with an approved-sha256: v2 hash"
vplan A; "$PS" stamp "$P" >/dev/null; human_status "$P" approved
run "$PA" A; assert_eq "$CODE" "0" "approve the hand-flipped plan (PENDING)"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "RUNNABLE/0" "after plan-approve"
assert_eq "$("$PS" get "$P" plan_hash)" "approved-sha256:$(v2of "$P")" "the approval hash, computed here"

t "1.17.0: a 1.16.0-approved plan (sha256:<v2>, no approved- prefix, no copy) stays RUNNABLE"
vplan A; "$PS" stamp "$P" >/dev/null; rm -rf plans/A
set_hash "$P" "sha256:$(v2of "$P")"; human_status "$P" approved
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "RUNNABLE/0" "1.16.0 approval"
run "$PS" set "$P" status executing; assert_eq "$CODE" "0" "set executing"
run "$PS" reset-executing "$P"; assert_eq "$CODE" "0" "reset-executing restores it"
run "$PS" check "$P"; assert_eq "$OUT" "RUNNABLE" "RUNNABLE again"
run "$PS" diff-approved "$P"; assert_eq "$CODE" "2" "no copy: diff-approved refuses"
assert_contains "$ERR" "no approved copy" "says there is no copy"
edit_approved "$P" "- a later human edit"
run "$PS" check "$P"; assert_eq "$OUT" "EDITED" "edited"
run "$PA" A; assert_eq "$CODE" "0" "re-approved"
assert_contains "$("$PS" get "$P" plan_hash)" "approved-sha256:" "now carries the approved- prefix"
assert_file plans/A/.approved.md

t "1.17.0 known limitation (pinned so a change is deliberate): a plan stamped by 1.16.0 and still pending can be flipped"
vplan A; "$PS" stamp "$P" >/dev/null
set_hash "$P" "sha256:$(v2of "$P")"      # what 1.16.0's stamp wrote: one formula for stamp and approval
run "$PS" check "$P"; assert_eq "$OUT" "PENDING" "pending"
human_status "$P" approved
run "$PS" check "$P"; assert_eq "$OUT" "RUNNABLE" "indistinguishable from a 1.16.0 approval"
"$PS" stamp "$P" >/dev/null; human_status "$P" approved
run "$PS" check "$P"; assert_eq "$OUT" "PENDING" "a re-stamp closes it"

t "1.17.0: plan-approve.sh writes plans/<ID>/.approved.md, the approved part it approved, and replaces it at each approval"
vplan A; rm -rf plans/A; "$PS" stamp "$P" >/dev/null; log_progress "$P" "- Task 1: EXECUTOR DONE — x"
"$PA" A >/dev/null
assert_file plans/A/.approved.md
assert_eq "$(cat plans/A/.approved.md)" "$(apart "$P")" "the copy is the approved part"
assert_not_contains "$(cat plans/A/.approved.md)" "EXECUTOR DONE" "no progress log in the copy"
edit_approved "$P" "- an extra risk the human added"; "$PA" A >/dev/null
assert_eq "$(cat plans/A/.approved.md)" "$(apart "$P")" "replaced by the re-approval"
assert_contains "$(cat plans/A/.approved.md)" "an extra risk the human added" "has the edit"
assert_eq "$(ls -A plans/A | tr '\n' ' ')" ".approved.md " "no temp file left"
edit_approved "$P" "- a second edit"; run "$PA" A
assert_eq "$CODE" "0" "not git-ignored: still approved"
assert_contains "$ERR" "warn: plans/A/ is not git-ignored, so the approved copy could be committed: add plans/*/ to .gitignore" "not git-ignored: warns"
printf 'plans/*/\n' >> .gitignore; edit_approved "$P" "- a third edit"; run "$PA" A
assert_eq "$CODE" "0" "git-ignored: approved"; assert_not_contains "$ERR" "git-ignored" "git-ignored: no warning"

t "1.17.0: diff-approved: 0 no change, 1 the diff after an edit, read-only"
vplan A; rm -rf plans/A; "$PS" stamp "$P" >/dev/null; "$PA" A >/dev/null
log_progress "$P" "- Task 1: TEST PASS — below the line"
run "$PS" diff-approved A; assert_eq "$OUT/$CODE" "no change since approval/0" "unchanged (the log is not the approved part)"
edit_approved "$P" "- an extra risk the human added"
sed 's/^Let users export widgets\.$/Let users export and delete widgets./' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
cp "$P" "$SB/orig"; cp plans/A/.approved.md "$SB/orig.copy"
run "$PS" diff-approved "$P"; assert_eq "$CODE" "1" "changed"
assert_contains "$OUT" "--- approved (plans/A/.approved.md)" "approved label"
assert_contains "$OUT" "+++ current (plans/A.plan.md)" "current label"
assert_contains "$OUT" "-Let users export widgets." "removed line"
assert_contains "$OUT" "+Let users export and delete widgets." "added line"
assert_contains "$OUT" "+- an extra risk the human added" "added line at the end"
assert_not_contains "$OUT" "TEST PASS" "the log stays out"
assert_same "$P" "$SB/orig" "plan after diff-approved"; assert_same plans/A/.approved.md "$SB/orig.copy" "copy after diff-approved"
assert_eq "$(ls -A plans | grep -c tmp || true)" "0" "no temp file"
run "$PS" check "$P"; assert_eq "$OUT" "EDITED" "still EDITED"
run "$PA" A; assert_eq "$CODE" "0" "re-approved after the diff"
run "$PS" diff-approved A; assert_eq "$OUT/$CODE" "no change since approval/0" "nothing to show after re-approval"

t "1.17.0: diff-approved refuses (2) or says no header (16), and writes nothing"
run "$PS" diff-approved; assert_eq "$CODE" "2" "no argument"
run "$PS" diff-approved A extra; assert_eq "$CODE" "2" "two arguments"
run "$PS" diff-approved plans/none.plan.md; assert_eq "$CODE" "2" "no such plan"
vplan N; run "$PS" diff-approved N; assert_eq "$CODE" "16" "no header block"
"$PS" stamp plans/N.plan.md >/dev/null; human_status plans/N.plan.md approved
run "$PS" diff-approved N; assert_eq "$CODE" "2" "stamped, never approved"; assert_contains "$ERR" "no approval hash" "message"
vplan A; rm -rf plans/A; "$PS" stamp "$P" >/dev/null; "$PA" A >/dev/null
printf 'forged\n' >> plans/A/.approved.md
run "$PS" diff-approved A; assert_eq "$CODE" "2" "a copy that is not what the hash covers"
assert_contains "$ERR" "is not the text this plan's approval hash covers" "message"
apart "$P" > "$SB/real"; rm plans/A/.approved.md; ln -s "$SB/real" plans/A/.approved.md
run "$PS" diff-approved A; assert_eq "$CODE" "2" "a symlinked copy"
rm plans/A/.approved.md; run "$PS" diff-approved A; assert_eq "$CODE" "2" "no copy"
mkdir -p "$SB/elsewhere"; apart "$P" > "$SB/elsewhere/.approved.md"; rm -rf plans/A; ln -s "$SB/elsewhere" plans/A
run "$PS" diff-approved A; assert_eq "$CODE" "2" "a symlinked plans/<ID>"
rm plans/A

t "1.17.0: plan-approve.sh refuses a symlinked plans/<ID> or copy, and approves nothing"
vplan A; "$PS" stamp "$P" >/dev/null; mkdir -p "$SB/elsewhere2"; rm -rf plans/A; ln -s "$SB/elsewhere2" plans/A
cp "$P" "$SB/orig"; run "$PA" A
assert_eq "$CODE" "2" "symlinked directory"; assert_same "$P" "$SB/orig" "plan"
rm plans/A; mkdir plans/A; ln -s "$SB/elsewhere2" plans/A/.approved.md
run "$PA" A; assert_eq "$CODE" "2" "symlinked copy"; assert_same "$P" "$SB/orig" "plan"
assert_eq "$(ls -A "$SB/elsewhere2" | wc -l | tr -d ' ')" "0" "nothing written through the link"
rm -rf plans/A

t "1.17.0: a plan path not ending .plan.md is approved with a warning and no copy"
vbody None > plans/other.md; "$PS" stamp plans/other.md A >/dev/null
run "$PA" plans/other.md; assert_eq "$CODE" "0" "exit"; assert_contains "$ERR" "no approved copy is kept" "warning"
run "$PS" check plans/other.md; assert_eq "$OUT" "RUNNABLE" "runnable"
run "$PS" diff-approved plans/other.md; assert_eq "$CODE" "2" "diff-approved refuses it"
[ ! -e plans/other ] && ok || nok "a copy directory was made"

# ---- ticket fingerprint -----------------------------------------------------------------------
FP="sha256:$(printf 'x' | shasum -a 256 | awk '{print $1}')"; FP2="sha256:$(printf 'y' | shasum -a 256 | awk '{print $1}')"
fpfile() {  # <key> [hash] [at] [source]: what jira-context.sh build writes
  mkdir -p "plans/$1"
  printf 'ticket_fingerprint: %s\nfingerprint_at: %s\nfingerprint_source: %s\n' "${2:-$FP}" "${3:-2026-01-02T03:04:05Z}" "${4:-rest}" > "plans/$1/fingerprint"
}

t "stamp copies the fingerprint file into the header, after plan_hash and outside the hash"
mk F; fpfile F; P=plans/F.plan.md; "$PS" stamp "$P" >/dev/null
assert_eq "$("$PS" get "$P" ticket_fingerprint)" "$FP" "fingerprint"
assert_eq "$("$PS" get "$P" fingerprint_at)" "2026-01-02T03:04:05Z" "at"
assert_eq "$("$PS" get "$P" fingerprint_source)" "rest" "source"
assert_eq "$(sed -n '1,/^-->/p' "$P" | sed -n '5,8p' | cut -d: -f1 | tr '\n' ' ')" "ticket_fingerprint fingerprint_at fingerprint_source branch " "order"
assert_eq "$("$PS" get "$P" plan_hash)" "stamped-sha256:$(stampedhash)" "hash unchanged by the fields"
"$PA" F >/dev/null 2>&1 || true
run "$PS" check "$P"; assert_eq "$OUT" "PENDING" "pending"
mk F; fpfile F "$FP" 2026-01-02T03:04:05Z mcp; "$PS" stamp "$P" >/dev/null
assert_eq "$("$PS" get "$P" fingerprint_source)" "mcp" "mcp source accepted"

t "stamp without a fingerprint file writes none of the three fields; a re-stamp picks up or drops it"
mk F2; P=plans/F2.plan.md
assert_eq "$(grep -c 'fingerprint' "$P")" "0" "no fields"
fpfile F2; "$PS" stamp "$P" >/dev/null; assert_eq "$("$PS" get "$P" ticket_fingerprint)" "$FP" "picked up"
fpfile F2 "$FP2"; "$PS" stamp "$P" >/dev/null; assert_eq "$("$PS" get "$P" ticket_fingerprint)" "$FP2" "new value on re-stamp"
rm plans/F2/fingerprint; "$PS" stamp "$P" >/dev/null; assert_eq "$(grep -c 'fingerprint' "$P")" "0" "dropped when the file is gone"

t "stamp with a malformed fingerprint file: exit 2, nothing written"
mk F3; P=plans/F3.plan.md; cp "$P" "$SB/orig"
bad() {  # <label> <printf format> [args]: write the file, then stamp (no pipe: counters must stay in this shell)
  local label="$1"; shift; printf "$@" > plans/F3/fingerprint; run "$PS" stamp "$P"
  assert_eq "$CODE" "2" "$label"; assert_same "$P" "$SB/orig" "plan after $label"
}
mkdir -p plans/F3
bad "short hash" 'ticket_fingerprint: sha256:abc\nfingerprint_at: 2026-01-02T03:04:05Z\nfingerprint_source: rest\n'
bad "bad time" 'ticket_fingerprint: %s\nfingerprint_at: yesterday\nfingerprint_source: rest\n' "$FP"
bad "bad source" 'ticket_fingerprint: %s\nfingerprint_at: 2026-01-02T03:04:05Z\nfingerprint_source: soap\n' "$FP"
bad "missing line" 'ticket_fingerprint: %s\nfingerprint_at: 2026-01-02T03:04:05Z\n' "$FP"
bad "duplicate line" 'ticket_fingerprint: %s\nticket_fingerprint: %s\nfingerprint_at: 2026-01-02T03:04:05Z\nfingerprint_source: rest\n' "$FP" "$FP"
bad "extra line" 'ticket_fingerprint: %s\nfingerprint_at: 2026-01-02T03:04:05Z\nfingerprint_source: rest\nstatus: approved\n' "$FP"
bad "CR" 'ticket_fingerprint: %s\r\nfingerprint_at: 2026-01-02T03:04:05Z\nfingerprint_source: rest\n' "$FP"
bad "long hash" 'ticket_fingerprint: %sX\nfingerprint_at: 2026-01-02T03:04:05Z\nfingerprint_source: rest\n' "$FP"
bad "empty file" ""

t "set refuses the three fingerprint fields; a duplicated field line makes check say EDITED"
mk F4; fpfile F4; P=plans/F4.plan.md; "$PS" stamp "$P" >/dev/null; cp "$P" "$SB/orig"
for f in ticket_fingerprint fingerprint_at fingerprint_source; do
  run "$PS" set "$P" "$f" "$FP2"; assert_eq "$CODE" "2" "set $f"; assert_same "$P" "$SB/orig" "plan after refused set $f"
done
for f in ticket_fingerprint fingerprint_at fingerprint_source; do
  cp "$SB/orig" "$P"; "$PS" stamp "$P" >/dev/null
  awk -v f="$f:" '$1==f && !d {print; print; d=1; next} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
  run "$PS" check "$P"; assert_eq "$OUT/$CODE" "EDITED/11" "duplicate $f"
  assert_contains "$ERR" "duplicate header field" "message for $f"
done

t "approve leaves the fingerprint fields unchanged"
vplan F5; P=plans/F5.plan.md; fpfile F5; "$PS" stamp "$P" >/dev/null
for f in ticket_fingerprint fingerprint_at fingerprint_source; do eval "b_$f=\$(\"\$PS\" get \"\$P\" \$f)"; done
run "$PA" F5; assert_eq "$CODE" "0" "approve exit"
assert_eq "$("$PS" get "$P" ticket_fingerprint)" "$b_ticket_fingerprint" "fingerprint"
assert_eq "$("$PS" get "$P" fingerprint_at)" "$b_fingerprint_at" "at"
assert_eq "$("$PS" get "$P" fingerprint_source)" "$b_fingerprint_source" "source"
run "$PS" check "$P"; assert_eq "$OUT" "RUNNABLE" "runnable with the fields"
edit_approved "$P" "- human edit"; run "$PA" F5; assert_eq "$CODE" "0" "re-approve after an edit"
assert_eq "$("$PS" get "$P" ticket_fingerprint)" "$FP" "fingerprint after re-approve"
awk '$1=="fingerprint_at:" && !d {print; print; d=1; next} {print}' "$P" > "$P.tmp" && mv "$P.tmp" "$P"; cp "$P" "$SB/orig"
run "$PA" F5; assert_eq "$CODE" "2" "a duplicated fingerprint field is not re-approvable"; assert_same "$P" "$SB/orig" "plan"

# ---- replan ---------------------------------------------------------------------------------

t "replan: moves the plan to .prev (replacing an older one); refused while executing"
vplan R; "$PS" stamp plans/R.plan.md >/dev/null; echo old > plans/R.plan.prev.md
cp plans/R.plan.md "$SB/orig"
run "$PS" replan R
assert_eq "$CODE" "0" "exit"; assert_contains "$OUT" "re-plan" "message"; assert_contains "$OUT" "plans/R.plan.prev.md" "names .prev"
if [ ! -e plans/R.plan.md ]; then ok; else nok "plan still in place"; fi
assert_same plans/R.plan.prev.md "$SB/orig" "moved byte-identical"
vplan R; "$PS" stamp plans/R.plan.md >/dev/null; "$PA" R >/dev/null; "$PS" set R status executing >/dev/null
cp plans/R.plan.md "$SB/orig"; run "$PS" replan R
assert_eq "$CODE" "2" "refused while executing"; assert_same plans/R.plan.md "$SB/orig" "plan after refused replan"
run "$PS" replan plans/nope.plan.md; assert_eq "$CODE" "2" "missing plan"

# ---- progress -------------------------------------------------------------------------------

t "progress: latest entry per task wins, non-grammar lines are ignored, ordered by task"
vplan G; "$PS" stamp plans/G.plan.md >/dev/null; P=plans/G.plan.md
log_progress "$P" "- Task 10: EXECUTOR DONE — ten"
log_progress "$P" "- Task 2: EXECUTOR DONE — two"
log_progress "$P" "- Task 2: TEST FAIL — broke"
log_progress "$P" "  - Task 2: TEST PASS — indented sub-bullet is not an entry"
log_progress "$P" "- Task 2: TEST: PASS (not the grammar)"
log_progress "$P" "- Task 1: REVIEW APPROVED — one"
log_progress "$P" "- Task 2: TEST PASS — fixed"
log_progress "$P" "- Task 3: SOMETHING ELSE — nope"
log_progress "$P" "Task 4: TEST PASS — no bullet"
run "$PS" progress G
assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "Task 1: REVIEW APPROVED
Task 2: TEST PASS
Task 10: EXECUTOR DONE" "output"
vplan G; "$PS" stamp "$P" >/dev/null
run "$PS" progress G; assert_eq "$OUT/$CODE" "/0" "no entries"
vplan H; run "$PS" progress H; assert_eq "$OUT/$CODE" "/0" "no progress line"
printf -- '- Task 1: TEST PASS — above the line\n' >> plans/H.plan.md
run "$PS" progress H; assert_eq "$OUT/$CODE" "/0" "entries without a line are ignored"
vplan G; "$PS" stamp "$P" >/dev/null; log_progress "$P" "- Task 1: TEST PASS — ok"
edit_approved "$P" "- Task 7: TEST FAIL — above the line, not progress"
run "$PS" progress G; assert_eq "$OUT" "Task 1: TEST PASS" "only below the line"

# ---- log: the one writer of Progress lines (D-A4) ------------------------------------------
tbody() { printf '# PROJ-1: plan\n\n## Changes\n\n### Task 1: first\n\n### Task 2: second\n\n### Task 10: tenth\n'; }
tplan() { tbody > "plans/$1.plan.md"; "$PS" stamp "plans/$1.plan.md" >/dev/null; }  # <KEY>: stamped, with three tasks

t "log appends one line below the progress line, and the approval hash stays valid"
sandbox; mkdir plans; tplan L; P=plans/L.plan.md; approve "$P"
h0="$("$PS" get "$P" plan_hash)"; ap0="$(sed -n '1,/^<!-- asdlc:progress -->$/p' "$P" | sed '1,/^-->$/d')"
run "$PS" log "$P" 1 EXECUTOR DONE "files a.py"; assert_eq "$OUT/$CODE" "logged Task 1: EXECUTOR DONE/0" "first log"
run "$PS" log "$P" 1 REVIEW CHANGES_REQUESTED "fix x"; assert_eq "$CODE" "0" "second log"
run "$PS" log L 10 TEST PASS "all green"; assert_eq "$CODE" "0" "bare id, task 10"
assert_eq "$(tail -n 3 "$P")" "- Task 1: EXECUTOR DONE — files a.py
- Task 1: REVIEW CHANGES_REQUESTED — fix x
- Task 10: TEST PASS — all green" "lines as appended"
assert_eq "$("$PS" get "$P" plan_hash)" "$h0" "stored hash untouched"
assert_eq "$("$PS" check "$P" 2>/dev/null)" "RUNNABLE" "still RUNNABLE after log (hash valid)"
assert_eq "$(sed -n '1,/^<!-- asdlc:progress -->$/p' "$P" | sed '1,/^-->$/d')" "$ap0" "approved part byte-identical"
assert_eq "$(sed -n '/^<!-- asdlc:progress -->$/,$p' "$P" | head -n2)" "<!-- asdlc:progress -->
## Progress" "progress section header intact"

t "log: the parser reads what log wrote"
run "$PS" progress "$P"
assert_eq "$OUT" "Task 1: REVIEW CHANGES_REQUESTED
Task 10: TEST PASS" "latest entry per task"
"$PS" log "$P" 2 EXECUTOR BLOCKED "" >/dev/null
assert_contains "$(tail -n1 "$P")" "- Task 2: EXECUTOR BLOCKED — no note" "an empty note gets a placeholder"
assert_contains "$("$PS" progress "$P")" "Task 2: EXECUTOR BLOCKED" "parser reads the placeholder line"

t "log: the contract vocabulary, and nothing else"
for v in "REVIEWER APPROVED" "TESTER PASS" "EXECUTOR PASS" "REVIEW DONE" "TEST APPROVED" "executor done" "TEST: PASS"; do
  set -- $v; cp "$P" "$P.before"
  run "$PS" log "$P" 1 "$1" "${2:-}" "x"; assert_eq "$CODE" "2" "[$v] exit"; assert_contains "$ERR" "refusing" "[$v] message"
  cmp -s "$P" "$P.before" && ok || nok "[$v] changed the plan"
done
run "$PS" log "$P" 1 "EXECUTOR DONE" "x"; assert_eq "$CODE" "2" "role and verdict as one argument"
run "$PS" log "$P" 1 EXECUTOR DONE "a" "b"; assert_eq "$CODE" "2" "two note arguments"

t "log: a task that is not a '### Task <n>' above the progress line"
cp "$P" "$P.before"
for n in 3 0 01 1x "" "1 2" "-1" 99999 "1
2"; do
  run "$PS" log "$P" "$n" TEST PASS "x"; assert_eq "$CODE" "2" "[$n] exit"
done
cmp -s "$P" "$P.before" && ok || nok "a refused task changed the plan"
printf -- '### Task 3: only in the log\n' >> "$P"
run "$PS" log "$P" 3 TEST PASS "x"; assert_eq "$CODE" "2" "a heading below the progress line is not a task"
cp "$P.before" "$P"

t "log: a note with a newline or a control character is refused, and a long note is capped at 300 bytes"
cp "$P" "$P.before"
for n in "a
b" "a"$'\r'"b" "a"$'\t'"b" "a"$'\033'"[31m" "a"$'\001'; do
  run "$PS" log "$P" 1 TEST PASS "$n"; assert_eq "$CODE" "2" "control note exit"
done
cmp -s "$P" "$P.before" && ok || nok "a refused note changed the plan"
long="$(printf 'x%.0s' $(seq 1 400))"
run "$PS" log "$P" 1 TEST FAIL "$long"; assert_eq "$CODE" "0" "long note exit"
assert_eq "$(tail -n1 "$P" | wc -c | tr -d ' ')" "$(printf -- '- Task 1: TEST FAIL — ' | wc -c | tr -d ' ' | awk '{print $1+300+1}')" "note capped at 300 bytes"
run "$PS" log "$P" 1 TEST PASS "naïve — café"; assert_eq "$CODE" "0" "non-ASCII note allowed"
assert_contains "$(tail -n1 "$P")" "naïve — café" "non-ASCII kept"
# A cut through a multibyte character drops the broken part (299 bytes, then an em dash).
split="$(printf 'x%.0s' $(seq 1 299))—"
run "$PS" log "$P" 1 TEST PASS "$split"; assert_eq "$CODE" "0" "split note exit"
if tail -n1 "$P" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then ok; else nok "the cut left a broken UTF-8 character"; fi
assert_eq "$(tail -n1 "$P" | wc -c | tr -d ' ')" "$(printf -- '- Task 1: TEST PASS — ' | wc -c | tr -d ' ' | awk '{print $1+299+1}')" "cut back to the last whole character"
# A note of invalid bytes only: iconv prints nothing, and the line says "no note", never the raw bytes.
run "$PS" log "$P" 1 TEST PASS $'\xe2\x80'; assert_eq "$CODE" "0" "invalid-only note exit"
assert_eq "$(tail -n1 "$P")" "- Task 1: TEST PASS — no note" "invalid-only note logged as no note"
assert_eq "$("$PS" check "$P" 2>/dev/null)" "RUNNABLE" "check still RUNNABLE after an invalid-only note"

t "log with no iconv on PATH keeps printable ASCII only, so the line stays valid UTF-8"
# Every PATH directory linked into one, minus iconv.
noiconv="$SB/noiconv"; mkdir -p "$noiconv"
( IFS=:; for d in $PATH; do [ -d "$d" ] && ln -s "$d"/* "$noiconv/" 2>/dev/null; done; true )
rm -f "$noiconv/iconv"
if PATH="$noiconv" command -v iconv >/dev/null 2>&1; then nok "iconv still on the test PATH"; else ok; fi
cut150="a$(printf '—%.0s' $(seq 1 150))"
run env PATH="$noiconv" "$PS" log "$P" 1 TEST PASS "$cut150"; assert_eq "$CODE" "0" "no-iconv exit"
assert_eq "$(tail -n1 "$P")" "- Task 1: TEST PASS — a" "no-iconv: the split character and the rest are dropped"
if tail -n1 "$P" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then ok; else nok "no-iconv left a broken UTF-8 character"; fi
run env PATH="$noiconv" "$PS" log "$P" 1 TEST PASS "——"; assert_eq "$CODE" "0" "no-iconv non-ASCII-only exit"
assert_eq "$(tail -n1 "$P")" "- Task 1: TEST PASS — no note" "no-iconv: nothing printable left is no note"
assert_eq "$("$PS" check "$P" 2>/dev/null)" "RUNNABLE" "check still RUNNABLE after the no-iconv notes"

t "log: no header, no progress line, a second progress line, no file"
printf '# plain\n\n### Task 1: x\n' > plans/N.plan.md
run "$PS" log plans/N.plan.md 1 TEST PASS "x"; assert_eq "$CODE" "16" "no header block"
{ printf '<!-- asdlc\nticket: N\nstatus: pending\nplan_hash: sha256:0\n-->\n### Task 1: x\n'; } > plans/M.plan.md
run "$PS" log plans/M.plan.md 1 TEST PASS "x"; assert_eq "$CODE" "2" "header but no progress line"
assert_contains "$ERR" "progress" "names the progress line"
tplan D; printf '%s\n' "$PROGRESS" >> plans/D.plan.md
run "$PS" log D 1 TEST PASS "x"; assert_eq "$CODE" "2" "two progress lines"
run "$PS" log plans/none.plan.md 1 TEST PASS "x"; assert_eq "$CODE" "2" "no such plan"

t "log: a plan whose last line has no newline still gets a clean line"
tplan E; printf '%s' "- Task 1: TEST PASS — a" >> plans/E.plan.md
run "$PS" log E 2 TEST PASS "b"; assert_eq "$CODE" "0" "exit"
assert_eq "$(tail -n2 plans/E.plan.md)" "- Task 1: TEST PASS — a
- Task 2: TEST PASS — b" "two separate lines"
assert_eq "$("$PS" check plans/E.plan.md 2>/dev/null)" "PENDING" "hash fine (pending, not EDITED)"

t "log: an unapproved or executing plan is logged the same (it never reads or sets status)"
tplan F; h1="$("$PS" get F plan_hash)"; st1="$("$PS" get F status)"
"$PS" log F 1 EXECUTOR DONE "x" >/dev/null
assert_eq "$("$PS" get F plan_hash)/$("$PS" get F status)" "$h1/$st1" "header fields unchanged"

t "log on a pending plan (implement-prd --pipeline): it logs, the plan stays PENDING, and progress resumes from it"
sandbox; mkdir plans; tplan PL; P=plans/PL.plan.md
h0="$("$PS" get "$P" plan_hash)"
run "$PS" log "$P" 1 EXECUTOR DONE "a"; assert_eq "$CODE" "0" "log on a pending plan"
"$PS" log "$P" 1 REVIEW APPROVED "b" >/dev/null; "$PS" log "$P" 1 TEST PASS "c" >/dev/null
"$PS" log "$P" 2 EXECUTOR DONE "d" >/dev/null
assert_eq "$("$PS" check "$P" 2>/dev/null)" "PENDING" "still PENDING: logging never approves"
assert_eq "$("$PS" get "$P" status)/$("$PS" get "$P" plan_hash)" "pending/$h0" "status and hash unchanged"
assert_eq "$("$PS" progress "$P")" "Task 1: TEST PASS
Task 2: EXECUTOR DONE" "a resumed run skips task 1 and restarts task 2"
run "$PS" set "$P" status executing; assert_eq "$CODE" "2" "a pending plan cannot be set executing"
approve "$P"
assert_eq "$("$PS" check "$P" 2>/dev/null)" "RUNNABLE" "approving it later: the log does not void the approval"
assert_contains "$("$PS" progress "$P")" "Task 1: TEST PASS" "and --execute resumes from the same log"

t "environment stop (P-3): an environment: TEST FAIL logs as is, and reset-executing keeps the log for the resume"
sandbox; mkdir plans; tplan EN; P=plans/EN.plan.md; approve "$P"
"$PS" set "$P" status executing >/dev/null
"$PS" log "$P" 1 TEST PASS "12 passed, 0 failed, 0 skipped (baseline 10/0/0)" >/dev/null
run "$PS" log "$P" 2 TEST FAIL "environment: fakebin missing (3 skipped)"; assert_eq "$CODE" "0" "no new verdict word: TEST FAIL with an environment: note"
assert_contains "$(cat "$P")" "- Task 2: TEST FAIL — environment: fakebin missing (3 skipped)" "the note is kept verbatim"
run "$PS" reset-executing "$P"; assert_eq "$CODE" "0" "implement-prd puts the plan back to approved"
assert_eq "$("$PS" check "$P" 2>/dev/null)" "RUNNABLE" "the plan runs again after the fix"
assert_eq "$("$PS" progress "$P")" "Task 1: TEST PASS
Task 2: TEST FAIL" "the resume skips task 1 and restarts task 2"

# ---- atomic writes (parallel builds S1 Task 3) ----------------------------------------------------

t "every writer makes its temp file in the plan's own directory, never in TMPDIR"
# TMPDIR names a directory nobody can write: a writer that still used it would fail. macOS mktemp
# with no template ignores TMPDIR, so a mktemp wrapper first on PATH honours it the way GNU mktemp
# does and logs every file it makes; each must sit next to the plan. Each writer (stamp, set, log,
# reset-executing; set and reset-executing cover plan-lib's write_field and restore_approved) must
# succeed and leave nothing behind.
sandbox; mkdir plans "$SB/notmp" "$SB/mkbin"; chmod 555 "$SB/notmp"
NOTMP="$SB/notmp"; MKLOG="$SB/mktemp.log"; : > "$MKLOG"
REAL_MKTEMP="$(command -v mktemp)"
cat > "$SB/mkbin/mktemp" <<MK
#!/bin/bash
# no template: GNU behaviour, \$TMPDIR/tmp.XXXXXXXXXX
for a in "\$@"; do case "\$a" in -*) ;; *) f="\$("$REAL_MKTEMP" "\$@")" || exit 1; echo "\$f" >> "$MKLOG"; echo "\$f"; exit 0 ;; esac; done
f="\$("$REAL_MKTEMP" "\${TMPDIR:-/tmp}/tmp.XXXXXXXXXX")" || exit 1
echo "\$f" >> "$MKLOG"; echo "\$f"
MK
chmod +x "$SB/mkbin/mktemp"
aw() { env PATH="$SB/mkbin:$PATH" TMPDIR="$NOTMP" "$PS" "$@"; }
tbody > plans/AW.plan.md; P=plans/AW.plan.md
run aw stamp "$P"; assert_eq "$CODE" "0" "stamp with an unwritable TMPDIR"
approve "$P"
run aw set "$P" status executing; assert_eq "$CODE" "0" "set (write_field)"
run aw log "$P" 1 EXECUTOR DONE "atomic"; assert_eq "$CODE" "0" "log"
run aw reset-executing "$P"; assert_eq "$CODE" "0" "reset-executing (restore_approved)"
assert_eq "$("$PS" check "$P" 2>/dev/null)" "RUNNABLE" "the plan is whole and approved again"
assert_eq "$("$PS" progress "$P")" "Task 1: EXECUTOR DONE" "the log line landed"
run aw stamp "$P"; assert_eq "$CODE" "0" "re-stamp (the second temp file of stamp)"
assert_eq "$(ls -A plans)" "AW.plan.md" "no temp file left beside the plan"
assert_eq "$(ls -A "$NOTMP")" "" "nothing in TMPDIR"
# stamp x2 (body + header), set, log, reset-executing, re-stamp x2
assert_eq "$(wc -l < "$MKLOG" | tr -d ' ')" "7" "one temp file per write"
assert_eq "$(grep -cvE '^(\./)?plans/\.AW\.plan\.md\.tmp\.' "$MKLOG")" "0" "every temp file was made next to the plan"
t "a refused write leaves no temp file beside the plan either"
cp "$P" "$SB/aw.before"
run aw set "$P" status done; assert_eq "$CODE" "2" "refused set"
printf '<!-- asdlc\nticket: AW\n' > plans/AX.plan.md
run aw stamp plans/AX.plan.md; assert_eq "$CODE" "3" "refused stamp (header not closed)"
printf '  \n' > plans/AY.plan.md
run aw stamp plans/AY.plan.md; assert_eq "$CODE" "3" "refused stamp (empty body, after its temp file exists)"
assert_same "$P" "$SB/aw.before" "plan after a refused set"
assert_eq "$(ls -A plans | tr '\n' ' ')" "AW.plan.md AX.plan.md AY.plan.md " "no temp file left"
chmod 755 "$NOTMP"


t "1.17.0: find-pr takes the one PR id rule (no leading zero, at most 18 digits) and compares ids as written"
sandbox; mkdir plans
U=https://bitbucket.org/acme/widgets/pull-requests
printf '%s\n' '<!-- asdlc' 'ticket: B-1' 'status: waiting' 'branch: feature/B-1-x' "pr: $U/007" '-->' '# body' > plans/B-1.plan.md
printf '%s\n' '<!-- asdlc' 'ticket: B-2' 'status: done' 'branch: feature/B-2-y' "pr: $U/123456789012345678" '-->' '# body' > plans/B-2.plan.md
for bad in 007 0 00 1234567890123456789; do
  run "$PS" find-pr "$bad"; assert_eq "$CODE/$OUT" "2/" "find-pr $bad refused"
  assert_contains "$ERR" "no leading zero, at most 18" "find-pr $bad: the rule is named"
done
run "$PS" find-pr 7; assert_eq "$CODE/$OUT" "1/" "a plan URL ending /007 is not PR 7's"
run "$PS" find-pr 123456789012345678; assert_eq "$CODE/$OUT" "0/plans/B-2.plan.md" "18 digits: taken, and matched"
printf '%s\n' '<!-- asdlc' 'ticket: B-3' 'status: waiting' 'branch: feature/B-3-z' "pr: $U/7" '-->' '# body' > plans/B-3.plan.md
run "$PS" find-pr 7; assert_eq "$CODE/$OUT" "0/plans/B-3.plan.md" "with a /7 plan beside the /007 one: only that one, not two"

t "a missing argument exits 2, not 0, under every bash (1.16.0: bash 3.2's EXIT trap turned \${1:?} into 0)"
sandbox; mkdir plans; body > plans/PROJ-1.plan.md
RS="$ROOT/plugins/asdlc/jira/scripts/run-state.sh"
for bash_bin in "$BASH" /bin/bash; do
  [ -x "$bash_bin" ] || continue
  run "$bash_bin" "$PS"; assert_eq "$CODE" "2" "$bash_bin: no subcommand"
  run "$bash_bin" "$PS" check; assert_eq "$CODE" "2" "$bash_bin: check with no plan (0 is RUNNABLE)"
  run "$bash_bin" "$PS" check ""; assert_eq "$CODE" "2" "$bash_bin: check with an empty plan"
  run "$bash_bin" "$PS" set plans/PROJ-1.plan.md; assert_eq "$CODE" "2" "$bash_bin: set with no field"
  run "$bash_bin" "$PS" get plans/PROJ-1.plan.md; assert_eq "$CODE" "2" "$bash_bin: get with no field"
  run "$bash_bin" "$RS"; assert_eq "$CODE" "2" "$bash_bin: run-state.sh with no subcommand"
  run "$bash_bin" "$RS" next-slice; assert_eq "$CODE" "2" "$bash_bin: run-state.sh next-slice with no plan"
done

# ---- M4b S2-1 (1.19.0): the stub writer ------------------------------------

stub_hdr() { printf '%s\n' '<!-- asdlc' "ticket: $1" "status: $2" "stub: $2" 'updated: 2026-01-01T00:00:00Z' '-->' "# $1: stub ($2)" '' 'why' '' 'This is a stub, not a plan.'; }
t "stub writes the fixed shape in one write, over a missing plan"
sandbox; mkdir plans
run "$PS" stub PROJ-9 needs-info "Missing: Goal"; assert_eq "$CODE" "0" "exit"
assert_contains "$OUT" "stubbed" "says stubbed"
P=plans/PROJ-9.plan.md
assert_eq "$(sed -n '1p;2p;3p;4p;6p' "$P")" "$(printf '%s\n' '<!-- asdlc' 'ticket: PROJ-9' 'status: needs-info' 'stub: needs-info' '-->')" "header lines"
assert_contains "$(sed -n 5p "$P")" "updated: 20" "updated line"
assert_eq "$(sed -n '7,$p' "$P")" "$(printf '%s\n' '# PROJ-9: stub (needs-info)' '' 'Missing: Goal' '' 'This is a stub, not a plan. asdlc re-checks the ticket on every planning run; it cannot be approved.')" "body"
assert_not_contains "$(cat "$P")" "plan_hash" "no hash line"; assert_not_contains "$(cat "$P")" "asdlc:progress" "no progress line"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "NEEDS_INFO/18" "check says NEEDS_INFO"
run "$PS" get "$P" stub; assert_eq "$OUT" "needs-info" "get stub"
assert_eq "$(ls -A plans | grep -c 'tmp' || true)" "0" "no temp file left"

t "stub rewrites a stub (the kind may change) and refuses every other plan state"
run "$PS" stub PROJ-9 blocked "Blocked by unfinished PROJ-1"; assert_eq "$CODE" "0" "rewrite"
run "$PS" check "$P"; assert_eq "$OUT/$CODE" "BLOCKED/19" "now BLOCKED"
assert_contains "$(cat "$P")" "# PROJ-9: stub (blocked)" "heading follows the kind"
for st in pending approved stale executing; do
  mk R; human_status plans/R.plan.md "$st"; cp plans/R.plan.md "$SB/orig"
  run "$PS" stub R needs-info "x"; assert_eq "$CODE" "2" "over $st"; assert_contains "$ERR" "not a stub" "over $st: says so"
  assert_same plans/R.plan.md "$SB/orig" "plan over $st"
done
mk R; "$PA" R >/dev/null 2>&1 || approve plans/R.plan.md; cp plans/R.plan.md "$SB/orig"
run "$PS" stub R needs-info "x"; assert_eq "$CODE" "2" "over a stamped plan"; assert_same plans/R.plan.md "$SB/orig" "plan"
printf 'hello\n' > plans/J.plan.md; run "$PS" stub J needs-info "x"; assert_eq "$CODE" "2" "over a file with no header"
assert_eq "$(cat plans/J.plan.md)" "hello" "untouched"
rm -f plans/J.plan.md

t "stub refuses a bad kind, reason, path and a symlinked plan"
run "$PS" stub N1 wait "x"; assert_eq "$CODE" "2" "bad kind"
run "$PS" stub N1 needs-info ""; assert_eq "$CODE" "2" "empty reason"
run "$PS" stub N1 needs-info "$(printf 'a\nb')"; assert_eq "$CODE" "2" "newline in the reason"
run "$PS" stub N1 needs-info "$(printf 'a\tb')"; assert_eq "$CODE" "2" "control character in the reason"
run "$PS" stub N1 needs-info "$PROGRESS"; assert_eq "$CODE" "2" "the progress line as a reason"
run "$PS" stub N1 needs-info "$(printf 'x%.0s' $(seq 1 301))"; assert_eq "$CODE" "2" "301 bytes"
run "$PS" stub N1 needs-info "$(printf 'x%.0s' $(seq 1 300))"; assert_eq "$CODE" "0" "300 bytes is fine"
run "$PS" stub N1; assert_eq "$CODE" "2" "missing arguments"
run "$PS" stub plans/N1.txt needs-info "x"; assert_eq "$CODE" "2" "not a .plan.md path"
run "$PS" stub 'a b' needs-info "x"; assert_eq "$CODE" "2" "bad bare id"
ln -s N1.plan.md plans/N2.plan.md; run "$PS" stub N2 needs-info "x"; assert_eq "$CODE" "2" "symlinked plan"; rm -f plans/N2.plan.md

t "a stub hand-edited to status: approved is still NEEDS_INFO (the stub: line decides); two stub: lines are EDITED"
stub_hdr S1 needs-info > plans/S1.plan.md; human_status plans/S1.plan.md approved
run "$PS" check plans/S1.plan.md; assert_eq "$OUT/$CODE" "NEEDS_INFO/18" "approved header, stub line"
human_status plans/S1.plan.md pending; run "$PS" check plans/S1.plan.md; assert_eq "$OUT/$CODE" "NEEDS_INFO/18" "pending header"
stub_hdr S2 blocked > plans/S2.plan.md; human_status plans/S2.plan.md needs-info
run "$PS" check plans/S2.plan.md; assert_eq "$OUT/$CODE" "BLOCKED/19" "the stub: value wins over status:"
sed 's/^stub: blocked$/stub: blocked\nstub: blocked/' plans/S2.plan.md > plans/S3.plan.md
run "$PS" check plans/S3.plan.md; assert_eq "$OUT/$CODE" "EDITED/11" "two stub: lines"

t "a stub: line on a file that is not stub-shaped is EDITED and unstub refuses it"
mk X; sed 's/^status: pending$/status: pending\nstub: blocked/' plans/X.plan.md > plans/X2.plan.md
run "$PS" check plans/X2.plan.md; assert_eq "$OUT/$CODE" "EDITED/11" "a plan with a stub line"
cp plans/X2.plan.md "$SB/orig"; run "$PS" unstub X2; assert_eq "$CODE" "2" "unstub refuses"; assert_same plans/X2.plan.md "$SB/orig" "file kept"
[ ! -e plans/X2/last-stub.md ] && ok || nok "last-stub written for a non-stub"
stub_hdr S4 blocked | sed 's/^# S4: stub (blocked)$/# S4: a plan/' > plans/S4.plan.md
run "$PS" check plans/S4.plan.md; assert_eq "$OUT/$CODE" "EDITED/11" "wrong heading"
stub_hdr S5 blocked | sed 's/^stub: blocked$/stub: blocked\nplan_hash: sha256:00/' > plans/S5.plan.md
run "$PS" check plans/S5.plan.md; assert_eq "$OUT/$CODE" "EDITED/11" "a stub with a hash line"
{ stub_hdr S6 blocked; echo "$PROGRESS"; echo "## Progress"; } > plans/S6.plan.md
run "$PS" check plans/S6.plan.md; assert_eq "$OUT/$CODE" "EDITED/11" "a stub with a progress line"
stub_hdr S7 maybe > plans/S7.plan.md; run "$PS" check plans/S7.plan.md; assert_eq "$OUT/$CODE" "EDITED/11" "unknown stub kind"
for k in S4 S5 S6 S7 X2; do run "$PS" unstub "$k"; assert_eq "$CODE" "2" "unstub $k"; done

t "unstub moves a stub to last-stub.md, replacing an older one; no file is nothing to remove"
run "$PS" unstub PROJ-9; assert_eq "$CODE" "0" "exit"
[ ! -e plans/PROJ-9.plan.md ] && ok || nok "stub left in place"
assert_contains "$(cat plans/PROJ-9/last-stub.md)" "# PROJ-9: stub (blocked)" "moved, not deleted"
run "$PS" unstub PROJ-9; assert_eq "$CODE" "0" "nothing to remove"; assert_contains "$OUT" "nothing to remove" "says so"
run "$PS" stub PROJ-9 needs-info "again"; run "$PS" unstub PROJ-9
assert_contains "$(cat plans/PROJ-9/last-stub.md)" "stub (needs-info)" "the older last-stub is replaced"
mk U1; cp plans/U1.plan.md "$SB/orig"; run "$PS" unstub U1; assert_eq "$CODE" "2" "unstub refuses a plan"; assert_same plans/U1.plan.md "$SB/orig" "plan kept"

t "approve on a stub exits 2 before validation and writes no .approved.md; that holds whatever the header"
run "$PS" stub A1 needs-info "x"; run "$PA" A1
assert_eq "$CODE" "2" "approve a stub"; assert_contains "$ERR" "a stub is not a plan: fix the ticket in Jira; the next /asdlc:jira-run re-checks it" "message"
[ ! -e plans/A1/.approved.md ] && [ ! -d plans/A1 ] && ok || nok "approve touched plans/A1/"
run "$PS" stub A1 blocked "x"; human_status plans/A1.plan.md approved; run "$PA" A1; assert_eq "$CODE" "2" "approve a hand-edited stub"
assert_not_contains "$ERR" "INVALID" "refused before do_validate (not exit 20)"
mk A2; human_status plans/A2.plan.md needs-info; run "$PA" A2; assert_eq "$CODE" "2" "approve a legacy hand-set needs-info plan"
assert_contains "$ERR" "stub is not a plan" "legacy message"

t "stamp and replan refuse a stub; set refuses every change but skip|rejected"
run "$PS" stub B1 needs-info "x"; printf 'answers\n' > plans/B1.plan.prev.md; cp plans/B1.plan.md "$SB/orig"
run "$PS" stamp B1; assert_eq "$CODE" "2" "stamp"; assert_contains "$ERR" "is a stub" "stamp says stub"; assert_same plans/B1.plan.md "$SB/orig" "stub after stamp"
run "$PS" replan B1; assert_eq "$CODE" "2" "replan"; assert_contains "$ERR" "is a stub" "replan says stub"
assert_same plans/B1.plan.md "$SB/orig" "stub after replan"; assert_eq "$(cat plans/B1.plan.prev.md)" "answers" ".prev untouched"
for v in pending stale done failed executing waiting; do run "$PS" set B1 status "$v"; assert_eq "$CODE" "2" "set status $v on a stub"; done
run "$PS" set B1 branch feature/x; assert_eq "$CODE" "2" "set branch on a stub"
run "$PS" set B1 status needs-info; assert_eq "$CODE" "2" "set status needs-info"
assert_same plans/B1.plan.md "$SB/orig" "stub after refused sets"
run "$PS" set B1 status approved; assert_eq "$CODE" "2" "set status approved"

t "set status skip|rejected parks a stub as an ordinary skipped header (the stub body kept)"
for v in skip rejected; do
  run "$PS" stub B2 blocked "Blocked by unfinished PROJ-2"; run "$PS" set B2 status "$v"; assert_eq "$CODE" "0" "set $v"
  run "$PS" check B2; assert_eq "$OUT/$CODE" "SKIP/15" "$v checks SKIP"
  assert_eq "$("$PS" get B2 stub)" "" "no stub line after $v"
  assert_eq "$("$PS" get B2 status)" "$v" "status $v"
  assert_contains "$(cat plans/B2.plan.md)" "Blocked by unfinished PROJ-2" "reason kept"
  assert_contains "$(cat plans/B2.plan.md)" "# B2: stub (blocked)" "stub body kept"
  assert_eq "$(grep -c '^<!-- asdlc$' plans/B2.plan.md)" "1" "one header"
  rm -f plans/B2.plan.md
done

t "set status skip on a stub whose status: line was deleted still writes the status (the file reads SKIP)"
run "$PS" stub B3 needs-info "Missing: Goal"; grep -v '^status:' plans/B3.plan.md > "$SB/nost"; cp "$SB/nost" plans/B3.plan.md
run "$PS" set B3 status skip; assert_eq "$CODE" "0" "set skip"
assert_eq "$("$PS" get B3 status)" "skip" "status line written"
run "$PS" check B3; assert_eq "$OUT/$CODE" "SKIP/15" "checks SKIP"
assert_eq "$(grep -c '^status:' plans/B3.plan.md)" "1" "one status line"
assert_eq "$(grep -c '^<!-- asdlc$' plans/B3.plan.md)" "1" "one header"
rm -f plans/B3.plan.md

t "stub-kind: prints the kind for a real stub and nothing for any other shape (read-only, exit 0)"
sandbox; mkdir plans
run "$PS" stub K1 needs-info "x"; run "$PS" stub-kind K1; assert_eq "$OUT/$CODE" "needs-info/0" "needs-info stub"
run "$PS" stub K2 blocked "x"; run "$PS" stub-kind plans/K2.plan.md; assert_eq "$OUT/$CODE" "blocked/0" "blocked stub, by path"
cp plans/K2.plan.md "$SB/orig"; run "$PS" stub-kind K2; assert_same plans/K2.plan.md "$SB/orig" "read-only"
mk K3; run "$PS" stub-kind K3; assert_eq "$OUT/$CODE" "/0" "a pending plan"
human_status plans/K3.plan.md blocked; run "$PS" stub-kind K3; assert_eq "$OUT/$CODE" "/0" "a plan hand-set to blocked (no stub: line)"
run "$PS" check K3; assert_eq "$OUT/$CODE" "BLOCKED/19" "it still checks BLOCKED"; assert_contains "$ERR" "set by hand, not a stub" "and says it was set by hand"
run "$PS" check K2; assert_contains "$ERR" "a stub, not a plan" "a real stub says so"
run "$PS" stub-kind NOPE; assert_eq "$OUT/$CODE" "/0" "a missing plan"
awk '{print} /^status:/ {print "stub: blocked"}' plans/K3.plan.md > plans/K4.plan.md; assert_eq "$(grep -c '^stub:' plans/K4.plan.md)" "1" "K4 has a stub: line"; run "$PS" stub-kind K4; assert_eq "$OUT/$CODE" "/0" "a plan with a stub: line (EDITED, not a stub)"
stub_hdr K5 blocked | sed 's/^stub: blocked$/stub: blocked\nstub: blocked/' > plans/K5.plan.md; run "$PS" stub-kind K5; assert_eq "$OUT/$CODE" "/0" "two stub: lines"
stub_hdr K6 maybe > plans/K6.plan.md; run "$PS" stub-kind K6; assert_eq "$OUT/$CODE" "/0" "an unknown kind"
stub_hdr K7 blocked | sed 's/^stub: blocked$/stub: blocked\nplan_hash: sha256:00/' > plans/K7.plan.md; run "$PS" stub-kind K7; assert_eq "$OUT/$CODE" "/0" "a stub with a hash line"
stub_hdr K8 needs-info | grep -v '^status:' > plans/K8.plan.md; run "$PS" stub-kind K8; assert_eq "$OUT/$CODE" "needs-info/0" "a stub with no status: line is still a stub"
run "$PS" stub-kind; assert_eq "$CODE" "2" "no plan"
run "$PS" stub-kind K1 extra; assert_eq "$CODE" "2" "too many arguments"

t "stub and unstub are plan writers: exit 10 under another session's claim, nothing written (claim tests: test-claims.sh)"
sandbox; mkdir plans; run "$PS" stub C1 needs-info "x"; cp plans/C1.plan.md "$SB/orig"
run "$PS" unstub C1; assert_eq "$CODE" "0" "unclaimed unstub works"; run "$PS" stub C1 needs-info "x"
assert_contains "$(sed -n '1,/^set -euo/p' "$PS")" "replan, stub and unstub = 10 when" "the header names them as claim-guarded writers"

t "one hint rule: a line that is wholly <...>, or Key: <...>, is a hint; other lines with <...> are content"
. "$SHARED/plan-lib.sh"
for h in '<x>' '- <x>' '  * <x>' 'Topics: <x>' '- Example: <x>' 'Topics: <the topics, or "none">'; do
  if ishint "$h"; then ok; else nok "should be a hint: $h"; fi
done
for h in 'Topics: none' 'Note: see <x> below' '<x> and text' 'plain' 'Topics:' 'a_b: <x>' '- Topics: voucher <x>' '<a> and <b>' '<a>, <b>' 'Topics: <a> and <b>'; do
  if ishint "$h"; then nok "should not be a hint: $h"; else ok; fi
done
assert_eq "$(grep -rlE 'function (ishint|isph)\(' "$ROOT/plugins/asdlc/scripts" "$ROOT/plugins/asdlc/jira/scripts" | sed "s|^$ROOT/plugins/asdlc/||" | tr '\n' ' ')" "scripts/plan-lib.sh " "one hint definition"

t "validate: no filled Topics line in Risk warns and stays VALID; a filled line does not warn; an unfilled hint line counts as none"
sandbox; mkdir plans
vbody None | sed '/^Topics: none$/d' > plans/V.plan.md
run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "no Topics line: valid"
assert_contains "$ERR" 'warn: Risk has no "Topics:" line' "warns"
. "$SHARED/plan-lib.sh"
vbody None | sed "s/^Topics: none\$/Topics: $PLAN_TOPICS_HINT/" > plans/V.plan.md
run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "hint Topics line: valid"; assert_contains "$ERR" 'Risk has no "Topics:" line' "hint line warns"
vbody None | sed 's/^Topics: none$/- Topics: payment, access/' > plans/V.plan.md
run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "filled: valid"; assert_eq "$ERR" "" "filled: no warning"
vbody None | sed '/^Topics: none$/d' | sed "s/^- low\$/Topics: $PLAN_TOPICS_HINT/" > plans/V.plan.md
run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "Risk with only a hint: valid"; assert_contains "$ERR" 'Risk has no "Topics:" line' "only a hint warns"

t "validate and the shared Topics reader: a bracketed, bulleted or lower-case filled line counts as filled (no warning); only the template's own placeholder is unfilled"
sandbox; mkdir plans
for v in 'Topics: <payment, voucher>' 'Topics: <voucher>, <pii>' '- Topics: <voucher> and <pii>' 'topics: voucher' '- TOPICS: voucher'; do
  vbody None | sed "s/^Topics: none\$/$v/" > plans/V.plan.md
  run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "valid: $v"; assert_eq "$ERR" "" "no warning: $v"
  got="$(printf '## Risk\n%s\n' "$v" | plan_topics_value)"; if [ -n "$got" ]; then ok; else nok "reader found nothing: $v"; fi
done
assert_eq "$(printf '## Risk\nTopics: <payment, voucher>\n' | plan_topics_value)" "payment, voucher" "one outer <> stripped"
assert_eq "$(printf '## Risk\n<!--\nTopics: voucher\n-->\nTopics: none\n' | plan_topics_value)" "none" "comments skipped"
assert_eq "$(printf '## Risk\nTopics: %s\n' "$PLAN_TOPICS_HINT" | plan_topics_value)" "" "the template placeholder is unfilled"
assert_eq "$(printf '## Goal\nTopics: voucher\n' | plan_topics_value)" "" "only under Risk"
vbody None | sed "s/^Topics: none\$/Topics: $PLAN_TOPICS_HINT/" > plans/V.plan.md
run "$PS" validate V; assert_contains "$ERR" 'Risk has no "Topics:" line' "the template's own line warns"

t "a plan approved before the Topics line stays RUNNABLE and VALID (the warning changes no hash)"
sandbox; mkdir plans
vbody None | sed '/^Topics: none$/d' > plans/V.plan.md
"$PS" stamp plans/V.plan.md >/dev/null; approve plans/V.plan.md
run "$PS" check plans/V.plan.md; assert_eq "$OUT/$CODE" "RUNNABLE/0" "runnable"
run "$PS" validate V; assert_eq "$OUT/$CODE" "VALID/0" "valid"

finish
