# shellcheck shell=bash
# tests-arm.sh: the +tests arms of replay-run.sh (sourced, never run; functions only, no top-level side effects, no shell options set).
# A +tests case runs the review's own tests (review-tests.sh) in trees inside the blind clone. Everything that is only about that lives
# here, next to git-harden.sh: option checks, the --allow rules, the dependency copy and its scans, the clone preparation, the names
# printed for the owner's clean-up and the record built from the facts file. replay-run.sh keeps the call sites and build_settings.
#
# It uses these of replay-run.sh: the functions die, fail, g, gh_env_here, is_tests, in_work_tree, make_clone, and the variables REPO, REPO_ARG, OUT, CANDS, CASES, PLUGDIR, PLUGNAME, WORK, CLONE, DRY, N, C_ARM, C_FIX, DEPS, PATHS, ALLOWS, TESTENV_FILE,
# UNREAD_OK. It sets HAS_TESTS, DEP_NAME, DEP_SRC, TESTENV_VALUE, TEST_NAMES, TLIB (the plugin's scripts/test-env-lib.sh) and JLIB (its
# jira/scripts/lib.sh): both are sourced from --plugin-dir in a subshell, never copied. tests_record needs only jq and its arguments.

dep_name_ok() {  # <name>: the directories review-tests.sh links into its review trees. MIRRORS rt_link_ok in plugins/asdlc/scripts/review-tests.sh
  # (an executable script, so it cannot be sourced); tests/replay/test-replay-run.sh greps that function and fails when the names change.
  case "$1" in node_modules|venv|virtualenv|.virtualenv|.venv|.venv[-_.]*) return 0 ;; esac
  return 1
}
under_any() {  # <physical dir> <dir>...: 0 when the first is, or contains, one of the others
  local d="$1" p
  shift
  for p in "$@"; do
    [ -n "$p" ] || continue
    p="${p%/}"
    case "$d/" in "$p"/*) return 0 ;; esac
    case "$p/" in "$d"/*) return 0 ;; esac
  done
  return 1
}

# ---- paths: no '..', symbolic links resolved ------------------------------------------------------
tests_norm() {  # <absolute path>: no '.', '..' or empty segment, and the links of its longest existing directory part resolved
  local q="${1#/}" out="" seg d rest=""
  while [ -n "$q" ]; do
    seg="${q%%/*}"; if [ "$seg" = "$q" ]; then q=""; else q="${q#*/}"; fi
    case "$seg" in ''|.) ;; ..) out="${out%/*}" ;; *) out="$out/$seg" ;; esac
  done
  d="${out:-/}"
  while [ ! -d "$d" ] && [ "$d" != / ]; do rest="/${d##*/}$rest"; d="${d%/*}"; [ -n "$d" ] || d=/; done
  d="$(cd -P "$d" 2>/dev/null && pwd -P)" || d="${out:-/}"
  d="${d%/}"
  if [ -n "$d$rest" ]; then printf '%s' "$d$rest"; else printf '/'; fi
}
tests_real() {  # <absolute path>: tests_norm, and the links of the last component followed too (at most 40 hops)
  local p n=0 t
  p="$(tests_norm "$1")"
  while [ -L "$p" ] && [ "$n" -lt 40 ]; do
    t="$(readlink "$p")" || break
    case "$t" in /*) p="$(tests_norm "$t")" ;; *) p="$(tests_norm "${p%/*}/$t")" ;; esac
    n=$((n + 1))
  done
  printf '%s' "$p"
}

# ---- --allow rules --------------------------------------------------------------------------------
tests_parens_ok() {  # <rule>: exactly one Bash( ... ) rule: its inner parentheses balance and never close the rule early
  local r="$1" n i=5 c depth=1
  case "$r" in 'Bash('*')') ;; *) return 1 ;; esac
  n=${#r}
  while [ "$i" -lt "$n" ]; do
    c="${r:$i:1}"
    case "$c" in
      '(') depth=$((depth + 1)) ;;
      ')') depth=$((depth - 1)); if [ "$depth" -eq 0 ] && [ "$i" -lt $((n - 1)) ]; then return 1; fi ;;
    esac
    i=$((i + 1))
  done
  [ "$depth" -eq 0 ]
}
tests_denied_paths() {  # the paths this tool keeps from the run, one per line
  local p
  for p in "$REPO" "$REPO_ARG" "$OUT" "$CANDS" "$CASES" "${ASDLC_REPLAY_HOME-}" "${HOME:+${HOME%/}/.asdlc}" "${HOME:+${HOME%/}/.claude}" "$TESTENV_FILE"; do
    [ -z "$p" ] || printf '%s\n' "$p"
  done
}
tests_allow_check() {  # <rule>: status 1 and the reason on stdout when the rule is refused
  local r="$1" inner chk rem w word p np d dd
  tests_parens_ok "$r" || { echo "it is not one Bash(...) rule: a bare tool name, unbalanced or misplaced parentheses, or two rules in one"; return 1; }
  inner="${r#Bash(}"; inner="${inner%)}"
  chk="${inner// /}"
  case "$chk" in ''|'*'|':*'|'*:*') echo "a rule that allows every command is refused"; return 1 ;; esac
  case "$r" in *'**'*|*'*:*'*) echo "a rule with ** or *:* is refused"; return 1 ;; esac
  case "$r" in *'$'*|*'`'*) echo "a rule with a shell expansion (\$ or a backtick) is refused"; return 1 ;; esac
  case "$inner" in
    "git -C '<clone>/.worktrees/review-<id>' diff:*"|"git -C '<clone>/.worktrees/review-<id>' rev-parse:*"|"git -C '<clone>/.worktrees/review-<id>-base' diff:*"|"git -C '<clone>/.worktrees/review-<id>-base' rev-parse:*")
      rem="" ;;   # already allowed
    "cd '<clone>/.worktrees/review-<id>' && "*|"cd '<clone>/.worktrees/review-<id>-base' && "*) rem="${inner#*&& }" ;;
    *) echo "a rule must start Bash(cd '<clone>/.worktrees/review-<id>' && ...) (the test command runs in the review tree), or be one of the four git -C forms already allowed; a bare interpreter or shell (bash, sh, zsh, env, python, python3, node, npx, uv, pip, ruby, perl, make) is refused"; return 1 ;;
  esac
  if [ -n "$rem" ]; then
    word="${rem%% *}"; word="${word#(}"; word="${word%:\*}"; word="${word##*/}"
    case "$word" in bash|sh|zsh|dash|ksh|fish|env|eval|exec|xargs|sudo|su|nohup|command|builtin|source|.) echo "the command after the cd is a shell or a launcher ($word): it would run anything"; return 1 ;; esac
    case "$rem" in *' '*) ;; *':*') echo "a command word followed by :* alone allows any arguments; name the arguments (for example python -m pytest:*)"; return 1 ;; esac
  fi
  # every word: no '..' segment; an absolute or ~ path is normalised (links resolved) and must not be, hold or sit under a denied path
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    case "/$w/" in */../*) echo "a '..' segment in '$w'"; return 1 ;; esac
    case "$w" in *'<clone>'*|*'<id>'*) continue ;; esac
    case "$w" in "~"|"~/"*) w="${HOME%/}${w#\~}" ;; esac
    case "$w" in /*) ;; *) continue ;; esac
    np="$(tests_real "$w")"
    while IFS= read -r d; do
      dd="$(tests_real "$d")"
      case "$np/" in "$dd"/*) echo "it names a path this tool denies ($d)"; return 1 ;; esac
      case "$dd/" in "$np"/*) echo "it names a path that holds one this tool denies ($d)"; return 1 ;; esac
    done < <(tests_denied_paths)
  done < <(printf '%s\n' "$inner" | tr -s "'\"():;&|=\t" ' ' | tr ' ' '\n')
  while IFS= read -r p; do
    case "$r" in *"$p"*) echo "it names a path this tool denies ($p)"; return 1 ;; esac
  done < <(tests_denied_paths)
  return 0
}

# ---- every option of the +tests arms, checked before anything is spent ----------------------------
tests_check_options() {
  local i=0 d dn ds dfirst terr tl tn tr_pair tr_rest reason tp tname opts why
  HAS_TESTS=0
  while [ "$i" -lt "$N" ]; do if is_tests "${C_ARM[$i]}"; then HAS_TESTS=1; fi; i=$((i + 1)); done
  opts=$(( ${#DEPS[@]} + ${#PATHS[@]} + ${#ALLOWS[@]} + UNREAD_OK )); [ -z "$TESTENV_FILE" ] || opts=$((opts + 1))
  if [ "$HAS_TESTS" = 0 ] && [ "$opts" -gt 0 ] && [ -n "$CASES" ]; then
    die "--test-env, --tests-env-unread-ok, --dep, --path and --allow are for the +tests arms, and the cases file has none"
  fi
  [ "$HAS_TESTS" = 0 ] || [ -n "$TESTENV_FILE" ] || die "a +tests case needs --test-env <file> (its test settings: the tests would otherwise run against the project's own defaults)"
  DEP_NAME=(); DEP_SRC=(); TESTENV_VALUE=""; TEST_NAMES=""
  TLIB="$PLUGDIR/scripts/test-env-lib.sh"; JLIB="$PLUGDIR/jira/scripts/lib.sh"
  if [ "$opts" -gt 0 ] || [ "$HAS_TESTS" = 1 ]; then
    [ "$PLUGNAME" = asdlc ] || die "--test-env, --dep, --path and --allow are for the asdlc plugin"
    [ -f "$TLIB" ] && [ -f "$JLIB" ] || die "the plugin under --plugin-dir has no scripts/test-env-lib.sh and jira/scripts/lib.sh: it is too old for the +tests arms"
  fi
  if [ -n "$TESTENV_FILE" ]; then case "$TESTENV_FILE" in /*) ;; *) TESTENV_FILE="$(pwd -P)/$TESTENV_FILE" ;; esac; fi
  for d in ${DEPS[@]+"${DEPS[@]}"}; do
    case "$d" in *=*) ;; *) die "--dep takes <name>=<absolute directory>, not '$d'" ;; esac
    dn="${d%%=*}"; ds="${d#*=}"
    [[ $dn =~ ^[A-Za-z0-9._@+-]+$ ]] && dep_name_ok "$dn" || die "--dep name '$dn' is not a dependency directory review-tests.sh links (node_modules, venv, virtualenv, .virtualenv, .venv, .venv-*)"
    case " ${DEP_NAME[*]-} " in *" $dn "*) die "--dep $dn is given twice" ;; esac
    case "$ds" in /*) ;; *) die "--dep $dn: the source must be an absolute directory, not '$ds'" ;; esac
    [ -d "$ds" ] || die "--dep $dn: not a directory: $ds"
    ds="$(cd "$ds" && pwd -P)"   # a source that is itself a link is copied as its target
    in_work_tree "$ds" && die "--dep $dn: the source is inside a git work tree: $ds"
    under_any "$ds" "$REPO" "$OUT" "${ASDLC_REPLAY_HOME-}" "${HOME:+${HOME%/}/.claude}" "${HOME:+${HOME%/}/.asdlc}" "$WORK" && die "--dep $dn: the source is, or contains, the source repository, the out directory, the data directory, ~/.claude or ~/.asdlc: $ds"
    DEP_NAME+=("$dn"); DEP_SRC+=("$ds")
  done
  for d in ${PATHS[@]+"${PATHS[@]}"}; do
    [[ $d =~ ^[A-Za-z0-9._@+/-]+$ ]] || die "--path '$d': use only letters, digits and . _ @ + / -, relative to the clone"
    case "/$d/" in /..*|*/../*|*//*|*/./*) die "--path '$d': no '..', '.' or empty segment, and not absolute" ;; esac
    case "$d" in /*|-*) die "--path '$d': it must be relative to the clone" ;; esac
    dfirst="${d%%/*}"
    case " ${DEP_NAME[*]-} " in *" $dfirst "*) ;; *) die "--path '$d': its first segment must be a --dep name (${DEP_NAME[*]-none given})" ;; esac
  done
  for d in ${ALLOWS[@]+"${ALLOWS[@]}"}; do
    why="$(tests_allow_check "$d")" || die "--allow '$d': $why"
  done
  if [ -n "$TESTENV_FILE" ]; then
    [ -f "$TESTENV_FILE" ] && [ -r "$TESTENV_FILE" ] && [ ! -L "$TESTENV_FILE" ] || die "--test-env: cannot read a regular file: $TESTENV_FILE"
    in_work_tree "$(dirname "$TESTENV_FILE")" && die "--test-env: the file is inside a git work tree: $TESTENV_FILE (keep it outside the repositories)"
    tn=0
    while IFS= read -r tl || [ -n "$tl" ]; do
      tl="${tl%$'\r'}"; tl="${tl#"${tl%%[![:space:]]*}"}"; tl="${tl%"${tl##*[![:space:]]}"}"
      case "$tl" in ''|'#'*) continue ;; esac
      tn=$((tn + 1)); TESTENV_VALUE="$tl"
    done < "$TESTENV_FILE"
    [ "$tn" = 1 ] || die "--test-env: the file must hold exactly one line of NAME=template pairs (found $tn): $TESTENV_FILE"
    if ! terr="$( . "$TLIB"; asdlc_test_env_check "$TESTENV_VALUE" 2>&1 )"; then
      # the plugin's message quotes the bad pair, and a pair holds a value: only the name and the reason are shown
      reason="${terr##*"' is refused: "}"; tname="the line"
      case "$terr" in "TEST_ENV pair '"*) tp="${terr#"TEST_ENV pair '"}"; tp="${tp%"' is refused: "*}"; case "$tp" in *=*) tname="${tp%%=*}" ;; *) tname="a pair with no =" ;; esac ;; esac
      case "$terr" in *"' is refused: "*) ;; *) reason="refused" ;; esac
      die "--test-env $TESTENV_FILE: TEST_ENV $tname is refused: $reason (the value is not shown)"
    fi
    tr_rest="$TESTENV_VALUE"; TEST_NAMES=""
    while [ -n "$tr_rest" ]; do
      tr_pair="${tr_rest%% *}"; if [ "$tr_pair" = "$tr_rest" ]; then tr_rest=""; else tr_rest="${tr_rest#* }"; fi
      [ -z "$tr_pair" ] || TEST_NAMES="$TEST_NAMES${TEST_NAMES:+, }${tr_pair%%=*}"
    done
  fi
}

# ---- what is printed for the owner's clean-up -------------------------------------------------------
tests_suffix() { ( . "$TLIB"; te_suffix_of "review-$1" ); }   # <review id>: the database suffix review-tests.sh gives that review
tests_conf_path() { if [ "$DRY" = 1 ]; then printf '<work>/jira-%s.conf' "$1"; else printf '%s/jira-%s.conf' "$WORK" "$1"; fi; }   # <case index>
tests_names() {  # <review id>: the pairs that use {suffix}, one "NAME = name" line each; values that hold no {suffix} are not shown
  # {key} and {suffix} are filled as asdlc_test_env_lines (plugins/asdlc/scripts/test-env-lib.sh) does it (plain substitution; {port} is never shown).
  # Only a name built from the last path segment of a URL or path is printed; a value that carries a user, password or host in that
  # segment (an @, : or =), or has no path after the host, is never printed.
  local id="$1" sfx rest pair tpl v seg
  sfx="$(tests_suffix "$id")"; rest="$TESTENV_VALUE"
  while [ -n "$rest" ]; do
    pair="${rest%% *}"; if [ "$pair" = "$rest" ]; then rest=""; else rest="${rest#* }"; fi
    case "$pair" in *'{suffix}'*) ;; *) continue ;; esac
    tpl="${pair#*=}"; v="${tpl//\{suffix\}/$sfx}"; v="${v//\{key\}/review-$id}"
    seg=""
    case "$v" in
      *://*) case "${v#*://}" in */*) seg="${v##*/}" ;; esac ;;   # a URL: a name only when a path follows the host
      */*) seg="${v##*/}" ;;
    esac
    seg="${seg%%\?*}"
    case "$seg" in
      ''|*@*|*:*|*=*) printf '  %s = (name hidden: see your test env file), suffix %s\n' "${pair%%=*}" "$sfx" ;;
      *) printf '  %s = %s\n' "${pair%%=*}" "$seg" ;;
    esac
  done
}
tests_print() {  # <review id>: what the owner may have to clean up (nothing is dropped)
  local names; names="$(tests_names "$1")"
  echo "tests: review key review-$1, database suffix $(tests_suffix "$1")"
  if [ -n "$names" ]; then echo "tests: database names to drop by hand when no longer needed (nothing is dropped here):"; printf '%s\n' "$names"
  else echo "tests: no template uses {suffix}: no database name is derived"; fi
}

# ---- the clone of a +tests case ---------------------------------------------------------------------
exclude_lines() {  # the lines review-tests.sh (wt_dir_make, prepare) puts in the clone's .git/info/exclude
  local n
  printf '%s\n' "/.worktrees/" ".asdlc/test.env" ".asdlc/.test.env.tmp.*"
  for n in ${DEP_NAME[@]+"${DEP_NAME[@]}"}; do printf '/%s\n' "$n"; done
}
tests_dep_scan() {  # <case label> <dep name> <copy>: the copy must not lead the tests back to the source repository (blindness)
  local lbl="$1" n="$2" c="$3" cr l rl t p hits="" f
  cr="$(cd -P "$c" && pwd -P)"
  # 1. a link that resolves outside the copy (the run would read or import what it points at), except the venv's own interpreter link
  while IFS= read -r l; do
    rl="${l#"$c"/}"; t="$(tests_real "$l")"
    case "$t/" in "$cr"/*) continue ;; esac
    case "$rl" in
      bin/python*) if ! in_work_tree "$(dirname "$t")" && ! under_any "$(dirname "$t")" "$REPO" "$REPO_ARG"; then continue; fi ;;
    esac
    die "case $lbl: --dep $n: the link $n/$rl points outside the copy. Build a fresh dependency directory from the case's lockfile outside the repository (a new virtualenv, a new node_modules), never copy the repository's own"
  done < <(find "$c" -type l 2>/dev/null | LC_ALL=C sort)
  # 2. an editable install (the tests would import the source repository's current code)
  hits="$(find "$c" \( -name '*.egg-link' -o -name '__editable__*' \) 2>/dev/null | LC_ALL=C sort | head -n 5)" || true
  if [ -z "$hits" ]; then
    while IFS= read -r f; do
      if grep -Eq '"editable"[[:space:]]*:[[:space:]]*true' "$f" 2>/dev/null; then hits="$hits${hits:+$'\n'}$f"; fi
    done < <(find "$c" -name direct_url.json -type f 2>/dev/null | LC_ALL=C sort | head -n 5)
  fi
  [ -z "$hits" ] || die "case $lbl: --dep $n holds an editable install ($(printf '%s\n' "$hits" | sed "s|^$c/||" | head -n 5 | tr '\n' ' ')): the tests would import the source repository's code. Build a fresh dependency directory from the case's lockfile outside the repository, never copy the repository's own"
  # 3. any file that holds the source repository's path as bytes
  hits=""
  for p in "$REPO" "$REPO_ARG"; do
    hits="$hits$(LC_ALL=C grep -rlF -e "$p" "$c" 2>/dev/null || true)"$'\n'
  done
  hits="$(printf '%s' "$hits" | grep -v '^$' | LC_ALL=C sort -u | head -n 5)" || true
  [ -z "$hits" ] || die "case $lbl: --dep $n: a file in the copy holds the source repository's path ($(printf '%s\n' "$hits" | sed "s|^$c/||" | tr '\n' ' ')): the run would learn where the source is. Build a fresh dependency directory from the case's lockfile outside the repository (a new virtualenv), never copy the repository's own"
}
tests_prepare() {  # <index>: the clone in $CLONE made ready: the env is read by the project, the exclude lines, the dependencies, the config
  local i="$1" n l ex="$CLONE/.git/info/exclude" conf wl="" m lbl="${C_FIX[$1]:0:10}"
  conf="$(tests_conf_path "$i")"
  if [ "$UNREAD_OK" = 0 ] && ! ( gh_env_here; . "$TLIB"; asdlc_test_env_refs "$CLONE" ) >/dev/null 2>&1; then
    die "case $lbl: no settings file of the PR (at its head) reads the test env file, so the tests would use the project's own defaults, possibly a real database. Fix the project's settings, or pass --tests-env-unread-ok to run anyway"
  fi
  mkdir -p "$CLONE/.git/info"
  while IFS= read -r l; do
    if [ -f "$ex" ] && grep -qxF -- "$l" "$ex"; then continue; fi
    if [ -s "$ex" ] && [ -n "$(tail -c1 "$ex")" ]; then printf '\n' >> "$ex"; fi
    printf '%s\n' "$l" >> "$ex"
  done < <(exclude_lines)
  for n in ${DEP_NAME[@]+"${DEP_NAME[@]}"}; do
    { [ ! -e "$CLONE/$n" ] && [ ! -L "$CLONE/$n" ]; } || die "case $lbl: the PR head already has a path named $n; a --dep of that name would hide it"
  done
  m=0; for n in ${DEP_NAME[@]+"${DEP_NAME[@]}"}; do
    if [ "$(uname -s)" = Darwin ] && cp -cR "${DEP_SRC[$m]}" "$CLONE/$n" 2>/dev/null; then :
    else rm -rf "${CLONE:?}/$n"; cp -R "${DEP_SRC[$m]}" "$CLONE/$n" || fail "cannot copy the dependency directory ${DEP_SRC[$m]}"; fi
    tests_dep_scan "$lbl" "$n" "$CLONE/$n"
    wl="$wl${wl:+,}$n"; m=$((m + 1))
  done
  # the plugin's own check of WORKTREE_LINKS, on the clone (it is the main checkout of the review trees)
  ( gh_env_here; . "$JLIB"; WORKTREE_LINKS="$wl"; asdlc_worktree_links_check "$CLONE" >/dev/null ) || die "case $lbl: the plugin refuses WORKTREE_LINKS=$wl on the clone (above)"
  # the config: the head's own .asdlc/jira.conf if it tracks a regular file, then the two keys of this run (later keys win)
  : > "$conf"
  if [ "$(g "$CLONE" ls-tree refs/heads/pr -- .asdlc/jira.conf | cut -c1-3)" = 100 ]; then
    g "$CLONE" show "refs/heads/pr:.asdlc/jira.conf" > "$conf" || fail "cannot read the head's .asdlc/jira.conf"
    if [ -s "$conf" ] && [ -n "$(tail -c1 "$conf")" ]; then printf '\n' >> "$conf"; fi
  fi
  printf 'TEST_ENV=%s\nWORKTREE_LINKS=%s\n' "$TESTENV_VALUE" "$wl" >> "$conf"
}
tests_prepass() {  # every +tests case is made and checked before the first case spends: "nothing spent" holds for any refusal
  local i=0
  while [ "$i" -lt "$N" ]; do
    if is_tests "${C_ARM[$i]}"; then
      make_clone "$i"; tests_prepare "$i"
      rm -rf "$CLONE"; CLONE=""   # run_case makes it again (the checks repeat, cheaply, on the same inputs)
    fi
    i=$((i + 1))
  done
}

# ---- the record -------------------------------------------------------------------------------------
tests_record() {  # <copied facts file> <report or "">: the tests object of the result, from the facts file's fixed lines only
  local facts="$1" report="$2" finding=false fsetup=false
  if [ -n "$report" ] && grep -qF '[tests: ' "$report" 2>/dev/null; then finding=true; fi
  if [ -n "$report" ] && grep -qF '[tests-setup]' "$report" 2>/dev/null; then fsetup=true; fi
  if [ -f "$facts" ] && [ ! -L "$facts" ]; then
    head -c 1048576 "$facts" | jq -c -R -s --argjson finding "$finding" --argjson fsetup "$fsetup" '
      split("\n") as $L
      | def one($re): ([$L[] | select(test($re))] | .[0]);
      def num($re; $pre): (one($re) | if . == null then null else (sub($pre; "") | tonumber) end);
      [$L[] | select(test("^Command: command [0-9]{1,9} -> [0-9]{1,9}/[0-9]{1,9}/[0-9]{1,9}/[0-9]{1,9}$")) | capture("-> (?<p>[0-9]+)/(?<f>[0-9]+)/(?<s>[0-9]+)/(?<e>[0-9]+)$") | map_values(tonumber)] as $c
      | { consent: true, facts: true,
          result: (one("^Result: (ran|environment|none|not-run)$") | if . == null then null else sub("^Result: "; "") end),
          passed: ($c | map(.p) | add // 0), failed: ($c | map(.f) | add // 0), skipped: ($c | map(.s) | add // 0), errored: ($c | map(.e) | add // 0),
          new_failures: num("^New failures: [0-9]{1,9}$"; "^New failures: "),
          new_failing: [$L[] | select(test("^New failing: ([A-Za-z0-9_./:-]{1,120}|unnamed)$")) | sub("^New failing: "; "") | if contains("//") then "unnamed" else . end] | .[:50],
          pre_existing: num("^Pre-existing failures: [0-9]{1,9}$"; "^Pre-existing failures: "),
          environment: (one("^Environment: (dependencies changed|other)$") | if . == null then null else sub("^Environment: "; "") end),
          changed_setup: (one("^Changed test setup: (yes|no)$") | if . == null then null else . == "Changed test setup: yes" end),
          finding: $finding, finding_setup: $fsetup }'
  else
    jq -c -n --argjson finding "$finding" --argjson fsetup "$fsetup" '{consent: true, facts: false, result: null, passed: null, failed: null, skipped: null, errored: null, new_failures: null, new_failing: [], pre_existing: null, environment: null, changed_setup: null, finding: $finding, finding_setup: $fsetup}'
  fi
}
