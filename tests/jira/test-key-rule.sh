#!/usr/bin/env bash
# The one ticket-key rule (ASDLC_KEY_RE in scripts/key-lib.sh): one sample set, each copy against a FIXED expected
# verdict for its contract (no cap, or at most 64 bytes), so a change to the shared string fails here. The bash copies
# read the shared string; the jq, awk and edit-guard copies stay literal, and a grep pin says where the literal may be.
# Offline; synthetic hook input; no claims, no sleeps. Fixture keys are PROJ-<n> and invented letters.
. "$(dirname "$0")/helpers.sh"
P="$ROOT/plugins/asdlc"
. "$P/jira/scripts/lib.sh"                 # asdlc_is_key (and key-lib.sh)
. "$P/scripts/learn-lib.sh"                # LEARN_AWK (iskey)
. "$P/scripts/learn-draft-lib.sh"          # learn__key_ok, learn__causes_ok
unset ASDLC_SESSION_COMM CLAUDE_PROJECT_DIR CLAUDE_CODE_SESSION_ID

t "the shared string: set, and free of '(', '|' and a backslash (review-brief.sh wraps it in one group)"
assert_eq "$ASDLC_KEY_RE" '[A-Z][A-Z0-9_]*-[0-9]+' "the string"
case "$ASDLC_KEY_RE" in *'('*|*'|'*|*'\'*) nok "ASDLC_KEY_RE holds a group, an alternation or a backslash" ;; *) ok ;; esac
assert_eq "$(env ASDLC_KEY_RE=x bash -c '. "$1"; printf %s "$ASDLC_KEY_RE"' _ "$P/scripts/key-lib.sh")" '[A-Z][A-Z0-9_]*-[0-9]+' "the environment cannot change it"

t "where the literal may appear: only the listed, commented copies"
LIT='[A-Z][A-Z0-9_]*-[0-9]+'
assert_eq "$(grep -rlF "$LIT" "$P" | sed "s|^$P/||" | LC_ALL=C sort | tr '\n' ' ')" \
  "hooks/edit-guard.sh hooks/mcp-capture.sh jira/scripts/context-lib.sh jira/scripts/jira-context.sh scripts/key-lib.sh scripts/learn-draft-lib.sh scripts/learn-lib.sh " "files holding the literal"
for f in hooks/edit-guard.sh hooks/mcp-capture.sh jira/scripts/context-lib.sh jira/scripts/jira-context.sh scripts/learn-draft-lib.sh scripts/learn-lib.sh; do
  assert_contains "$(grep -F 'ASDLC_KEY_RE' "$P/$f" | head -n1)" "key-lib" "$f: a comment names ASDLC_KEY_RE and key-lib"
done
for f in jira/scripts/lib.sh scripts/key-lib.sh scripts/learn-draft-lib.sh scripts/plan-lib.sh scripts/review-brief.sh; do
  assert_contains "$(cat "$P/$f")" '${ASDLC_KEY_RE}' "$f builds its pattern from the shared string"
done

t "the byte rule: every bash-built copy is set to LC_ALL=C (a locale test is not portable, macOS bash does not show the difference)"
assert_contains "$(grep -F 'asdlc_is_key()' "$P/jira/scripts/lib.sh")" "local LC_ALL=C" "asdlc_is_key"
assert_contains "$(grep -F 'asdlc_is_key64()' "$P/scripts/key-lib.sh")" "local LC_ALL=C" "asdlc_is_key64"
assert_contains "$(sed -n '/^learn__causes_ok()/,/^}/p' "$P/scripts/learn-draft-lib.sh")" "local LC_ALL=C" "learn__causes_ok"
assert_contains "$(sed -n '/^brief_first_ok()/,/^}/p' "$P/scripts/review-brief.sh")" "local LC_ALL=C" "brief_first_ok"
assert_contains "$(grep -E '^re_ok\(\)' "$P/scripts/plan-lib.sh")" "LC_ALL=C" "re_ok (plan_ticket_examples matches through it)"
assert_contains "$(sed -n '/^plan_ticket_examples()/,/^}/p' "$P/scripts/plan-lib.sh")" 're_ok "$key" "^${ASDLC_KEY_RE}' "plan_ticket_examples matches through re_ok"

K64="$(printf 'A%.0s' $(seq 1 62))-1"; K65="$(printf 'A%.0s' $(seq 1 63))-1"
NL_END=$'PROJ-1\n'; NL_MID=$'x\nPROJ-1'
# sample|no-cap verdict|cap-64 verdict (1 = a key). Fixed, written down here, never computed from a copy.
SAMPLES=(PROJ-1 A_B-12 proj-1 PROJ- -1 PROJ1 P-01 PROJ-1x "PROJ-1 " "$K64" "$K65" "$NL_END" "$NL_MID" "Ä-1" "")
NOCAP=(1 1 0 0 0 0 1 0 0 1 1 0 0 0 0)
CAP64=(1 1 0 0 0 0 1 0 0 1 0 0 0 0 0)

verdict() { if "$@"; then printf 1; else printf 0; fi; }
JQ_DEF_KEY="$(grep -m1 '^def key:' "$P/jira/scripts/context-lib.sh")"
jq_test() {  # <regex literal as written in the file's jq text> <sample>
  jq -n --arg s "$2" "\$s | $1" 2>/dev/null || printf 'err'
}
jq_exprs() { grep -oE 'test\("\\\\A\[A-Z\]\[A-Z0-9_\]\*-\[0-9\]\+\\\\z"\)' "$1"; }
ISKEY_AWK="$(printf '%s\n' "$LEARN_AWK" | grep -E '^function iskey')"
BRIEF_FN="$(sed -n '/^brief_first_ok()/,/^}/p' "$P/scripts/review-brief.sh")"
eval "$BRIEF_FN"

t "each copy against the fixed verdicts"
sandbox; MAIN="$SB"; mkdir plans
for i in "${!SAMPLES[@]}"; do
  k="${SAMPLES[$i]}"; nc="${NOCAP[$i]}"; c="${CAP64[$i]}"; lbl="$(printf '%q' "$k")"
  assert_eq "$(verdict asdlc_is_key "$k")" "$nc" "asdlc_is_key (no cap) $lbl"
  assert_eq "$(verdict asdlc_is_key64 "$k")" "$c" "asdlc_is_key64 (cap) $lbl"
  assert_eq "$(verdict learn__key_ok "$k")" "$c" "learn__key_ok (cap) $lbl"
  assert_eq "$(verdict env LC_ALL=C S="$k" awk "$ISKEY_AWK BEGIN { exit !iskey(ENVIRON[\"S\"]) }")" "$c" "awk iskey (cap) $lbl"
  assert_eq "$(verdict learn__causes_ok "$k")" "$nc" "causes list, one key (no cap) $lbl"
  assert_eq "$(printf '%s' "$(jq -n --arg s "$k" "$JQ_DEF_KEY"' $s | try (key | true) catch false' 2>/dev/null)" | sed 's/true/1/;s/false/0/')" "$nc" "jq def key, context-lib.sh (no cap) $lbl"
  for f in jira/scripts/jira-context.sh hooks/mcp-capture.sh; do
    while IFS= read -r e; do
      assert_eq "$(jq_test "$e" "$k" | sed 's/true/1/;s/false/0/')" "$nc" "jq $f test (regex part, no cap) $lbl"
    done < <(jq_exprs "$P/$f")
  done
  # the first line of a brief: the key is group 1, the rule has no cap
  if brief_first_ok "[asdlc] Reviewer brief — $k at abc1234" 2>/dev/null; then bv=1; [ "${BASH_REMATCH[1]}" = "$k" ] || bv=x; else bv=0; fi
  assert_eq "$bv" "$nc" "review-brief.sh first line (no cap) $lbl"
done
assert_eq "$(jq_exprs "$P/hooks/mcp-capture.sh" | wc -l | tr -d ' ')" "3" "mcp-capture.sh: three literal jq copies"
assert_eq "$(jq_exprs "$P/jira/scripts/jira-context.sh" | wc -l | tr -d ' ')" "1" "jira-context.sh: one literal jq copy"
learn__causes_ok "PROJ-1,A_B-2"; assert_eq "$?" "0" "causes list: two keys"
learn__causes_ok "PROJ-1,proj-2"; assert_eq "$?" "1" "causes list: a bad second key"
learn__causes_ok unknown; assert_eq "$?" "0" "causes list: unknown"

t "the edit guard's drafter check: a gathered draft path per sample (a path cannot carry a newline sample, so those are left out)"
for i in "${!SAMPLES[@]}"; do
  k="${SAMPLES[$i]}"; c="${CAP64[$i]}"
  case "$k" in ""|*$'\n'*|*" ") continue ;; esac
  mkdir -p "plans/$k/trap"; : > "plans/$k/trap/record"
  in="$(jq -nc --arg p "$MAIN/plans/$k/trap/draft.md" --arg cwd "$MAIN" '{session_id:"s1",cwd:$cwd,hook_event_name:"PreToolUse",tool_name:"Write",tool_use_id:"toolu_x",agent_type:"trap-drafter",agent_id:"ag1",tool_input:{file_path:$p,content:"x"}}')"
  run env CLAUDE_PROJECT_DIR="$MAIN" "$BASH" -c 'printf "%s" "$1" | "$0"' "$P/hooks/edit-guard.sh" "$in"
  if [ "$CODE" = 0 ]; then hv=1; else hv=0; fi
  assert_eq "$hv" "$c" "edit-guard drafter (cap) $(printf '%q' "$k")"
done

t "the draft check's awk copies (heading key, causes key): a fixed verdict per draft"
TFX="$FIXTURES/trap"; mkdir -p docs; cp "$TFX/docs/known-traps.md" docs/
H="sha256:$(printf '%064d' 1)"
learn_record_write "$SB/rec" PROJ-7 T-005 2026-12-29 PROJ-3,A_B-2 docs/access-rules.md missing docs/known-traps.md "$H" "$H" && ok || nok "record"
draft_verdict() {  # <sed script over the good draft>: the check's status and output
  sed "$1" "$TFX/draft-good.md" > "$SB/d"
  DV_RC=0; DV_OUT="$(learn_draft_check "$SB/d" "$SB/rec" "$SB")" || DV_RC=$?
}
draft_verdict 's/x/x/';                          assert_eq "$DV_RC/$DV_OUT" "0/" "good keys: clean"
draft_verdict '2s/PROJ-3/A_B-2/';                assert_eq "$DV_RC/$DV_OUT" "0/" "good cause key A_B-2: clean"
draft_verdict '2s/PROJ-7 (/proj-7 (/';           assert_eq "$DV_RC" "1" "heading with a lowercase bug key: refused"
assert_contains "$DV_OUT" 'line 2 is not "## T-005' "the heading key copy says so"
draft_verdict '2s/caused by PROJ-3/caused by proj-3/'; assert_eq "$DV_RC" "1" "heading cause key in lowercase: refused"
assert_contains "$DV_OUT" "the heading cause is not a ticket key or unknown" "the causes key copy says so"
draft_verdict '2s/caused by PROJ-3/caused by PROJ-3x/'; assert_eq "$DV_RC" "1" "heading cause key with a trailing letter: refused"

t "the one review-id rule (ASDLC_REVIEW_ID_RE): the string, the check, both scripts, the literal's places, the guard"
RLIT='[A-Za-z0-9][A-Za-z0-9._-]{0,63}'
assert_eq "$ASDLC_REVIEW_ID_RE" "$RLIT" "the review id string"
case "$ASDLC_REVIEW_ID_RE" in *'('*|*'|'*|*'\'*) nok "ASDLC_REVIEW_ID_RE holds a group, an alternation or a backslash" ;; *) ok ;; esac
assert_eq "$(env ASDLC_REVIEW_ID_RE='.*' bash -c '. "$1"; printf %s "$ASDLC_REVIEW_ID_RE"; asdlc_is_review_id "a b" && printf Y' _ "$P/scripts/key-lib.sh")" "$RLIT" "the environment cannot change it"
assert_eq "$(grep -rlF "$RLIT" "$P" | sed "s|^$P/||" | LC_ALL=C sort | tr '\n' ' ')" "commands/review-pr.md scripts/key-lib.sh " "files holding the review id literal"
ID64="$(printf 'a%.0s' $(seq 1 64))"; ID65="${ID64}a"
# sample|verdict (1 = a review id). Fixed.
RSAMPLES=(42 feat-x PROJ-1 a.b_c-d "$ID64" "$ID65" .x -x _x "" $'42\n' $'x\n42' "Ä1" "a b" "a/b")
RWANT=(1 1 1 1 1 0 0 0 0 0 0 0 0 0 0)
sandbox; MAIN="$SB"; mkdir plans
RB="$P/scripts/review-brief.sh"; RT="$P/scripts/review-traps.sh"
for i in "${!RSAMPLES[@]}"; do
  k="${RSAMPLES[$i]}"; w="${RWANT[$i]}"; lbl="$(printf '%q' "$k")"
  assert_eq "$(verdict asdlc_is_review_id "$k")" "$w" "asdlc_is_review_id $lbl"
  run "$BASH" "$RT" "$k" HEAD HEAD; tv=1; if [ "$CODE" = 2 ]; then case "$OUT$ERR" in *"not a review id"*|*"no options are taken"*) tv=0 ;; esac; fi
  assert_eq "$tv" "$w" "review-traps.sh id check $lbl"
  run "$BASH" "$RB" check --id "$k"; bv=1; if [ "$CODE" = 2 ]; then case "$OUT$ERR" in *"not a review id"*) bv=0 ;; esac; fi
  assert_eq "$bv" "$w" "review-brief.sh check --id $lbl"
done
asdlc_is_review_id; assert_eq "$?" "1" "asdlc_is_review_id with no argument"
# brief_first_id_ok, through the first line of a brief
mkdir -p plans/feat-x; printf '[asdlc] Reviewer brief \xe2\x80\x94 feat-x at abc1234\nx\n' > plans/feat-x/review-brief.md
run "$BASH" "$RB" check --id feat-x
assert_not_contains "$OUT$ERR" "first line" "brief_first_id_ok accepts a good id in the first line"
mkdir -p plans/bad; printf '[asdlc] Reviewer brief \xe2\x80\x94 .bad at abc1234\nx\n' > plans/bad/review-brief.md
run "$BASH" "$RB" check --id bad
assert_contains "$OUT$ERR" "first line" "brief_first_id_ok refuses a bad id in the first line"

t "review-lib.sh: a second sourcing returns 0 and keeps what is defined (the guard keys on the last function)"
for fn in asdlc_need_key asdlc_plain_walk asdlc_need_dir asdlc_pr_id_ok asdlc_pr_id_from_url asdlc_valid_hunk asdlc_read_plans_file asdlc_secret_count; do
  declare -F "$fn" >/dev/null && ok || nok "lib.sh defines $fn"
done
asdlc_need_dir() { echo marker; }
. "$P/jira/scripts/review-lib.sh"; assert_eq "$?" "0" "second sourcing returns 0"
assert_eq "$(asdlc_need_dir)" "marker" "the second sourcing did not redefine asdlc_need_dir"
assert_eq "$(grep -E '^asdlc_[a-z_]+\(\)' "$P/jira/scripts/review-lib.sh" | tail -n1 | cut -d'(' -f1)" "asdlc_secret_count" "asdlc_secret_count is the last function"

finish
