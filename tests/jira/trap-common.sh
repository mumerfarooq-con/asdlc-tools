# Sourced by the trap test files (test-known-traps-gather.sh, test-known-traps-prepare.sh and
# test-trap-write.sh) after helpers.sh; never run, and not a test file, so run.sh does not pick it up as one.
# Requires (set by the including file): $S, $SHARED, $FIXTURES, and the helpers sandbox, base_repo, run (which sets
# OUT/ERR/CODE). test-trap-write.sh keeps its own helpers under other names (tw_refused, tw_no_text).
# The shared setup: the trap fixtures, the badge incident's repo, and the checks (gathered, no_text, dv, refused,
# accepted) that both test-known-traps-*.sh files use: none is prepare-only, so none moves.
KT="$S/known-traps.sh"
PS="$SHARED/plan-state.sh"
LIB="$SHARED/learn-draft-lib.sh"   # the draft flow (it sources learn-lib.sh)
TFX="$FIXTURES/trap"
export ASDLC_TEST_FIXTURE_CHECK=1 ASDLC_TRAP_TODAY=2026-12-29
DRAFT=plans/PROJ-7/trap/draft.md
sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# The badge incident's repo: the docs, PROJ-3's change, PROJ-7's context saved, and PROJ-3's plan. An
# ignored .claude/settings.local.json and a CLAUDE.md, as a project has them. With TRAP_REPO_HISTORY=1
# PROJ-3's change is its own commit on main, on top of a base commit that holds the file before it, and
# a placeholder test exists; without it the one base commit already holds PROJ-3's change.
trap_base_repo() {  # [conf lines...]
  sandbox "SENSITIVE_TOPICS=badge" "$@"
  printf '.claude/settings.local.json\n' > .gitignore
  mkdir -p docs downloads header tests .claude
  cp "$TFX/docs/known-traps.md" "$TFX/docs/access-rules.md" docs/
  cp "$TFX/repo/permissions.py" downloads/permissions.py
  if [ "${TRAP_REPO_HISTORY:-}" = 1 ]; then
    cp "$TFX/repo/member_badge-before.py" header/member_badge.py
    printf 'def test_placeholder():\n    pass\n' > tests/test_downloads.py
  else
    cp "$TFX/repo/member_badge-cause.py" header/member_badge.py
  fi
  printf '# Project rules\n' > CLAUDE.md
  printf '{"permissions": {"allow": []}}\n' > .claude/settings.local.json
  git add -A && git commit -qm base
  if [ "${TRAP_REPO_HISTORY:-}" = 1 ]; then
    cp "$TFX/repo/member_badge-cause.py" header/member_badge.py
    git commit -qam "PROJ-3: the header shows the member level as a label"
  fi
  mkdir -p plans/PROJ-7
  cp -R "$TFX/raw-rest" plans/PROJ-7/raw
  cp "$TFX/context-PROJ-7.md" plans/PROJ-7/context.md
  cp "$TFX/plan-PROJ-3.md" plans/PROJ-3.plan.md
}

# For the two test-known-traps-*.sh files (they define base_repo as trap_base_repo with TRAP_REPO_HISTORY=1).
# test-trap-write.sh defines tw_no_text and tw_refused for itself.
gathered() {  # base_repo, gather, the good draft in place; REC = the record hash
  base_repo "$@"
  run "$KT" gather PROJ-7
  REC="${OUT##*record }"
  [ "$CODE" = 0 ] && [[ $REC =~ ^sha256:[0-9a-f]{64}$ ]] && ok || nok "gather failed: $CODE $OUT $ERR"
  cp "$TFX/draft-good.md" plans/PROJ-7/trap/draft.md
}
# No ticket, plan, diff or draft text reaches either stream.
no_text() {  # <what>
  local w
  for w in Gold gold member session badge_label can_download_hd 'caused by PROJ' summary 'not-a-real' pwned touch; do
    assert_not_contains "$OUT$ERR" "$w" "$1: no '$w'"
  done
  case "$OUT$ERR" in *$'\033'*) nok "$1: an escape byte reached a stream" ;; *) ok ;; esac
}
dv() {  # <awk program>: the good draft, edited by awk, as the draft
  LC_ALL=C awk "$1" "$TFX/draft-good.md" > "$DRAFT"
}
refused() {  # <what> <fragment of stderr>: prepare refuses, nothing on stdout
  run "$KT" prepare PROJ-7 "$REC"
  assert_eq "$CODE" "2" "$1: exit"
  assert_eq "$OUT" "" "$1: nothing on stdout"
  assert_contains "$ERR" "$2" "$1: the reason"
  no_text "$1"
}
accepted() {  # <what>
  run "$KT" prepare PROJ-7 "$REC"
  assert_eq "$CODE/$ERR" "0/" "$1: exit and stderr"
  assert_eq "$OUT" "DRAFT T-005 PROJ-7 sha256:$(sha "$DRAFT")" "$1: the draft line"
}
