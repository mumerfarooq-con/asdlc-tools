# shellcheck shell=bash
# Plan worktrees (parallel builds, D-P1, D-P2, D-P12): the tree of a plan, the worktree steps of
# run-state.sh start-branch, tree-path and tree-status, stage's path rules and git add, the drift
# check's fingerprint (main-status), the worktree half of run-state.sh gc, and the links cleanup-plan
# removes. Sourced by jira/scripts/run-state.sh, never run. It moved out of run-state.sh in 1.16.0
# (architecture SF1): the verbs, their output and their exit codes are unchanged, and run-state.sh's
# header stays their specification ("Plan worktrees", tree-path, main-status, stage, gc, cleanup-plan).
# The sourcing script owns the shell options and has already sourced jira/scripts/lib.sh (the config:
# TARGET_BRANCH, ACCESS_RULES_PATH, WORKTREE_LINKS; worktree-lib.sh's asdlc_linked_worktree and
# asdlc_worktree_list) and plan-lib.sh (die, re_ok, has_eol, sha), and set PS to plan-state.sh. This
# file refuses to load without them. Written for bash 3.2. Plans are read from ${PLANS:-./plans}.
#
# The tree of a plan (architecture SF2). tree_of_plan is the single source of "the tree a plan builds
# in": git's own view, the worktree where the plan's recorded branch is checked out, which must be
# the plan's worktree <WT> = <MAIN>/.worktrees/<report id> (wt_paths: where start-branch puts it), or
# <MAIN> itself for a legacy-mode plan. tree-path, tree-status and stage use it, and start-branch's
# stdout line 2 is the same tree at the moment it is made. The claim record's optional key `tree`
# (claim-lib.sh) is something else: the tree the build's TEST ENV FILE is in, written by
# test-env.sh write --tree, which test-env.sh clear and show default to (the env-file tree). jira-run
# passes start-branch's WORKTREE line to write --tree, so the two agree for every build it starts.
# They can differ (a worktree moved by hand, or a write that was refused and so recorded no tree):
# then tree-path, tree-status and stage still follow tree_of_plan, and test-env.sh follows the
# record, because the file is where it was written. Nothing here reads the claim's tree, and gc finds
# plan worktrees from git's worktree list, never from a record.
#
# Functions (each documented where it is defined):
#   arguments and branches  plan_arg, check_branch_name, recorded_branch_ok, plan_slice, slugify
#   worktree steps          wt_main, wt_paths, wt_where, wt_registered, wt_prune, wt_dir_ok,
#                           wt_exclude_add, wt_dir_make, wt_link_one, wt_links_make, wt_context_warn,
#                           wt_move_out_ok, wt_print, wt_done
#   the verbs               tree_of_plan, tree_start_branch, tree_path_print, tree_status_print,
#                           tree_main_status, stage_paths_ok, tree_stage
#   stage's path rules      stage_path_ok, stage_path_in
#   gc                      tree_wt_each, tree_wt_judge, tree_branch_map, tree_merged
#   cleanup-plan            tree_links_judge, tree_links_remove
#
# LEGACY(1.13/1.14): the migration in tree_start_branch (a plan whose branch is checked out in the main
# checkout), legacy mode (tree_of_plan's tp_legacy, wt_print's third line, tree-path's LEGACY line,
# stage's suffix) and wt_move_out_ok exist only for plans started under asdlc 1.13 or 1.14. Remove
# them in 2.0, or once no 1.13 or 1.14 plan can still be in flight.
if ! declare -F die >/dev/null 2>&1 || ! declare -F re_ok >/dev/null 2>&1 || ! declare -F has_eol >/dev/null 2>&1 \
   || ! declare -F sha >/dev/null 2>&1 || ! declare -F asdlc_worktree_list >/dev/null 2>&1 || [ -z "${PS:-}" ]; then
  echo "tree-lib.sh: source jira/scripts/lib.sh and plan-lib.sh first, and set PS to plan-state.sh" >&2
  return 2 2>/dev/null || exit 2
fi

# ---- arguments and branches -------------------------------------------------------------------------
# The plan argument: a path, or a bare id meaning ./plans/<id>.plan.md. Sets plan.
plan_arg() {
  case "$1" in
    */*|*.md) plan="$1" ;;
    *) [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 2 "refusing: a bare plan id must match [A-Za-z0-9][A-Za-z0-9._-]* (or pass a path)"
       plan="./plans/$1.plan.md" ;;
  esac
}

# A branch name from config or a plan header: no leading '-' (git would read an option),
# and valid branch syntax.
check_branch_name() {  # <what> <name>
  case "$2" in ''|-*) die 2 "$1 '$(printf '%s' "$2" | tr -cd '[:print:]')' is not a usable branch name" ;; esac
  git check-ref-format --branch "$2" >/dev/null 2>&1 \
    || die 2 "$1 '$(printf '%s' "$2" | tr -cd '[:print:]')' is not a valid branch name"
}

# The plan file is editable, so a recorded branch is never trusted blindly (start-branch's resume, and
# tree_of_plan for tree-path, tree-status and stage): valid branch syntax, this ticket's own
# feature/<KEY>-* branch, never the target branch, and the slice suffix -s<k> from slice 2 on. Dies 2.
recorded_branch_ok() {  # <branch> <key> <slice suffix, empty on slice 1> <slice>
  check_branch_name "recorded branch" "$1"
  case "$1" in "feature/$2-"*) ;; *) die 2 "refusing: recorded branch '$1' is not a feature/$2-* branch" ;; esac
  [ "$1" != "$TARGET_BRANCH" ] || die 2 "refusing: recorded branch '$1' is the target branch"
  case "$1" in *"$3") ;; *) die 2 "refusing: recorded branch '$1' is not a slice $4 branch (it should end $3)" ;; esac
}
# The plan's slice (default 1) into slice, and its branch suffix into sfx (-s<k> from slice 2 on). Dies 2.
plan_slice() {
  slice="$("$PS" get "$plan" slice 2>/dev/null)" || die 2 "refusing: cannot read the slice of $plan (plan-state.sh get)"
  slice="${slice:-1}"
  [[ $slice =~ ^[1-9][0-9]{0,2}$ ]] || die 2 "refusing: the plan's slice '$(printf '%s' "$slice" | tr -cd '[:print:]')' is not a whole number"
  sfx=""; if [ "$slice" -gt 1 ]; then sfx="-s$slice"; fi
}

# The summary comes from the ticket: keep [a-z0-9-] only, so it can't add options or paths.
slugify() {
  local s
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-40)"
  s="${s%-}"
  printf '%s' "${s:-work}"
}

# ---- worktree steps (start-branch, tree-path, tree-status; see "Plan worktrees" in run-state.sh) ----
# MAIN: the main checkout's top level, symlinks resolved. From a linked worktree (tree-path and
# tree-status only; start-branch refuses there) it is that worktree's main checkout.
wt_main() {
  local top
  if asdlc_linked_worktree; then MAIN="$ASDLC_MAIN_CHECKOUT"; return 0; fi
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "refusing: the current directory is not in a git checkout"
  MAIN="$(cd "$top" && pwd -P)" || die 2 "refusing: cannot resolve $top"
}
# WT_ID and WT: the plan's report id (<KEY>, or <KEY>-s<k> on slice k > 1) and its worktree path.
wt_paths() {
  WT_ID="$("$PS" report-id "$plan" 2>&1)" || die 2 "refusing: plan-state.sh report-id failed: $(printf '%s' "$WT_ID" | head -n1 | tr -cd '[:print:]')"
  [[ $WT_ID =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 2 "refusing: the plan's report id '$(printf '%s' "$WT_ID" | tr -cd '[:print:]')' is not usable as a directory name"
  WT="$MAIN/.worktrees/$WT_ID"
}
# Where git has refs/heads/<branch> checked out: WT_AT is that worktree's path (symlinks resolved when
# its directory exists), empty when no worktree has it; WT_AT_GONE=1 when its directory is gone.
wt_where() {  # <branch>
  local list p r
  WT_AT=""; WT_AT_GONE=0
  list="$(asdlc_worktree_list "$MAIN")" || die 1 "could not list the worktrees of $MAIN (git worktree list)"
  while IFS=$'\t' read -r p r; do
    [ "$r" = "refs/heads/$1" ] || continue
    if [ -d "$p" ]; then WT_AT="$(cd "$p" && pwd -P)"; else WT_AT="$p"; WT_AT_GONE=1; fi
    return 0
  done <<EOF
$list
EOF
  return 0
}
# Whether git lists $WT as a worktree: WT_REG=1, with WT_REG_REF (its branch ref, or -) and WT_REG_GONE=1
# when its directory is gone.
wt_registered() {
  local list p r q
  WT_REG=0; WT_REG_REF=""; WT_REG_GONE=0
  list="$(asdlc_worktree_list "$MAIN")" || die 1 "could not list the worktrees of $MAIN (git worktree list)"
  while IFS=$'\t' read -r p r; do
    [ -n "$p" ] || continue
    if [ -d "$p" ]; then q="$(cd "$p" && pwd -P)"; else q="$p"; fi
    [ "$q" = "$WT" ] || continue
    WT_REG=1; WT_REG_REF="$r"; [ -d "$p" ] || WT_REG_GONE=1
    return 0
  done <<EOF
$list
EOF
  return 0
}
# git worktree prune forgets only worktrees whose directory is gone (a human removed it by hand).
wt_prune() { git -C "$MAIN" worktree prune || die 1 "could not prune the removed worktrees (git worktree prune)"; }
# Read-only checks on <MAIN>/.worktrees and <WT>, before any write.
wt_dir_ok() {
  local d="$MAIN/.worktrees"
  [ ! -L "$d" ] || die 2 "refusing: $d is a symbolic link"
  [ ! -e "$d" ] || [ -d "$d" ] || die 2 "refusing: $d is not a directory"
  [ -z "$(git -C "$MAIN" ls-files -- ':(literal).worktrees' 2>/dev/null)" ] \
    || die 2 "refusing: .worktrees holds files tracked by git; plan worktrees need that directory for themselves"
  [ ! -L "$WT" ] || die 2 "refusing: $WT is a symbolic link"
}
# One line in <git-common-dir>/info/exclude, once (one exclude file serves every worktree).
wt_exclude_add() {  # <line>
  local c info ex
  c="$(git -C "$MAIN" rev-parse --git-common-dir 2>/dev/null)" || die 2 "refusing: cannot find the git directory of $MAIN"
  case "$c" in /*) ;; *) c="$MAIN/$c" ;; esac
  info="$c/info"; ex="$info/exclude"
  [ ! -L "$info" ] || die 2 "refusing: $info is a symbolic link"
  [ -d "$info" ] || mkdir "$info" || die 2 "could not create $info"
  [ ! -L "$ex" ] || die 2 "refusing: $ex is a symbolic link"
  [ ! -e "$ex" ] || [ -f "$ex" ] || die 2 "refusing: $ex is not a regular file"
  if [ -f "$ex" ] && grep -qxF -- "$1" "$ex"; then return 0; fi
  if [ -s "$ex" ] && [ -n "$(tail -c1 "$ex")" ]; then printf '\n' >> "$ex"; fi
  printf '%s\n' "$1" >> "$ex"
}
# <MAIN>/.worktrees exists and /.worktrees/ is git-excluded: written before any worktree is added.
wt_dir_make() {
  wt_exclude_add "/.worktrees/"
  [ -d "$MAIN/.worktrees" ] || mkdir "$MAIN/.worktrees" 2>/dev/null || [ -d "$MAIN/.worktrees" ] \
    || die 2 "could not create $MAIN/.worktrees"
}
# One WORKTREE_LINKS path into <WT>: an absolute symbolic link to <MAIN>/<path>. A link to that target
# already there is kept; anything else at the path, or a symbolic link or file among its parents in
# <WT> (a tracked link could lead outside the worktree), is left alone with a warning.
wt_link_one() {  # <path>
  local rel="$1" dst="$WT/$1" cur="$WT" rest seg
  rest=""; case "$rel" in */*) rest="${rel%/*}" ;; esac
  while [ -n "$rest" ]; do
    seg="${rest%%/*}"
    if [ "$seg" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
    cur="$cur/$seg"
    if [ -L "$cur" ] || { [ -e "$cur" ] && [ ! -d "$cur" ]; }; then
      echo "warn: WORKTREE_LINKS: $rel not linked into $WT: $cur is a symbolic link or a file" >&2; return 0
    fi
  done
  if [ -L "$dst" ]; then
    [ "$(readlink "$dst")" = "$MAIN/$rel" ] || echo "warn: WORKTREE_LINKS: $dst is a link to something else; left alone" >&2
    return 0
  fi
  if [ -e "$dst" ]; then echo "warn: WORKTREE_LINKS: $rel already exists in $WT; not linked" >&2; return 0; fi
  if mkdir -p "${dst%/*}" && ln -s "$MAIN/$rel" "$dst"; then return 0; fi
  echo "warn: WORKTREE_LINKS: could not link $rel into $WT" >&2
}
# Every WORKTREE_LINKS path (checked into WT_LINKS before any git step): git-excluded as /<path> (a
# symbolic link never matches a dir/ pattern of .gitignore, and git add must not commit it), then linked.
wt_links_make() {
  local rel
  [ -n "$WT_LINKS" ] || return 0
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    wt_exclude_add "/$rel"
    wt_link_one "$rel"
  done <<EOF
$WT_LINKS
EOF
}
# Root CLAUDE.md and ACCESS_RULES_PATH: in the main checkout but not in <WT> (untracked, or not on the
# branch) means agents working in <WT> don't see them. A warning only.
wt_context_warn() {
  local f
  for f in CLAUDE.md "$ACCESS_RULES_PATH"; do
    case "$f" in ''|/*|*..*) continue ;; esac
    if { [ -e "$MAIN/$f" ] || [ -L "$MAIN/$f" ]; } && [ ! -e "$WT/$f" ] && [ ! -L "$WT/$f" ]; then
      echo "warn: $f is in the main checkout but not in the plan worktree $WT (untracked, or not on its branch): agents working there will not see it. Commit and push it, or add it to WORKTREE_LINKS" >&2
    fi
  done
}
# LEGACY(1.13/1.14): before the move-out's `git checkout <TARGET_BRANCH>` in the main checkout (security
# MINOR, 1.16.0). git refuses to overwrite an untracked file, but an IGNORED file at a path the target
# branch tracks (and the recorded branch does not) would be replaced without a word. So: every path the
# target branch adds relative to HEAD, and each of its parent directories, must be absent from <MAIN>
# (a parent may be a directory). Dies 2 naming the first one in the way; nothing is changed.
wt_move_out_ok() {  # <recorded branch>
  local ref p cur rest seg list hit
  if git -C "$MAIN" show-ref --verify --quiet "refs/heads/$TARGET_BRANCH"; then ref="refs/heads/$TARGET_BRANCH"
  elif git -C "$MAIN" show-ref --verify --quiet "refs/remotes/origin/$TARGET_BRANCH"; then ref="refs/remotes/origin/$TARGET_BRANCH"
  else return 0                                   # git checkout fails on its own (exit 1 below)
  fi
  list="$(git -C "$MAIN" diff --name-only --no-renames --diff-filter=A -z HEAD "$ref" -- | tr '\0' '\n')" \
    || die 1 "could not compare '$1' with $TARGET_BRANCH (git diff)"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    cur="$MAIN"; rest="$p"; hit=""
    while [ -n "$rest" ]; do
      seg="${rest%%/*}"
      if [ "$seg" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
      cur="$cur/$seg"
      if [ -n "$rest" ]; then                     # a parent: a real directory, or absent
        if [ -L "$cur" ] || { [ -e "$cur" ] && [ ! -d "$cur" ]; }; then hit="$cur"; break; fi
        [ -d "$cur" ] || break                    # absent: nothing below it can be in the way
      elif [ -e "$cur" ] || [ -L "$cur" ]; then
        hit="$cur"
      fi
    done
    if [ -n "$hit" ]; then
      die 2 "refusing: moving '$1' out of the main checkout would check out $TARGET_BRANCH there, and $TARGET_BRANCH tracks ${p}, but ${hit#"$MAIN"/} is already in the main checkout (an ignored or untracked file git would overwrite); move it away and run again. Nothing was changed"
    fi
  done <<EOF
$list
EOF
  return 0
}
# The output of start-branch (see "Plan worktrees" in run-state.sh).
wt_print() {  # <branch> <tree> [legacy]
  printf '%s\nWORKTREE %s\n' "$1" "$2"
  if [ -n "${3:-}" ]; then echo "LEGACY"; fi   # LEGACY(1.13/1.14): line 3
}
# After the worktree exists: links, the context warning, then the output.
wt_done() {  # <branch> <message>
  wt_links_make; wt_context_warn
  echo "$2" >&2
  wt_print "$1" "$WT"
  exit 0
}

# ---- the tree of a plan, and the verbs that use it ------------------------------------------------
# The tree the plan in $plan builds in, for tree-path, tree-status and stage: tp_tree is <WT>, or
# <MAIN> with tp_legacy=1 for a legacy-mode plan. Read-only (no prune, no add). Dies 1 when the plan
# records no branch, no worktree has it, its worktree was removed, or it is checked out elsewhere;
# 2 when the plan is missing or unreadable, or its recorded branch fails start-branch's rules
# (recorded_branch_ok), checked before any worktree is looked up. The single source of a plan's tree
# (the header above says how it relates to the claim's recorded tree).
tree_of_plan() {
  local key
  [ -f "$plan" ] || die 2 "no such plan: $plan"
  wt_main; wt_paths
  tp_branch="$("$PS" get "$plan" branch 2>/dev/null)" || die 2 "refusing: cannot read the branch of $plan (plan-state.sh get)"
  [ -n "$tp_branch" ] || die 1 "$plan records no branch, so it has no worktree yet (run-state.sh start-branch makes one)"
  key="$("$PS" get "$plan" ticket 2>/dev/null)" || die 2 "refusing: cannot read the ticket of $plan (plan-state.sh get)"
  plan_slice
  recorded_branch_ok "$tp_branch" "$key" "$sfx" "$slice"
  wt_where "$tp_branch"
  tp_legacy=""
  if [ -z "$WT_AT" ]; then
    die 1 "'$tp_branch' is not checked out in any worktree; run-state.sh start-branch re-adds $WT"
  elif [ "$WT_AT_GONE" = 1 ]; then
    die 1 "the worktree of '$tp_branch' ($WT_AT) was removed; run-state.sh start-branch re-adds it"
  elif [ "$WT_AT" = "$WT" ]; then tp_tree="$WT"
  elif [ "$WT_AT" = "$MAIN" ]; then tp_tree="$MAIN"; tp_legacy=1   # LEGACY(1.13/1.14): legacy mode
  else die 1 "'$tp_branch' is checked out in $WT_AT, not in the plan's worktree $WT"
  fi
}

# start-branch for the plan in $plan, after run-state.sh checked that it is RUNNABLE and not claimed live
# by another session (claim_guard). Creates or resumes its branch in its worktree and prints the output
# (wt_print); exits 0 on success, dies with start-branch's exit codes otherwise.
tree_start_branch() {  # <summary>
  local summary="$1" key recorded branch logged sb_try other current
  key="$("$PS" get "$plan" ticket)"
  recorded="$("$PS" get "$plan" branch)"
  plan_slice
  wt_main; wt_paths; wt_dir_ok
  WT_LINKS="$(asdlc_worktree_links_check "$MAIN")" \
    || die 2 "refusing: fix WORKTREE_LINKS in ${ASDLC_CONF_FILE:-.asdlc/jira.conf} (above); nothing was changed"

  if [ -n "$recorded" ]; then
    # Resume: an earlier run of this plan created the branch, then crashed.
    recorded_branch_ok "$recorded" "$key" "$sfx" "$slice"
    git show-ref --verify --quiet "refs/heads/$recorded" \
      || die 14 "$plan recorded branch '$recorded', but it no longer exists — re-stamp and re-approve the plan to start fresh"
    wt_where "$recorded"
    if [ "$WT_AT_GONE" = 1 ]; then wt_prune; wt_where "$recorded"; fi
    if [ -n "$WT_AT" ] && [ "$WT_AT" = "$WT" ]; then
      wt_dir_make
      wt_done "$recorded" "resuming $recorded in $WT (left by an earlier run of this plan)"
    fi
    if [ -n "$WT_AT" ] && [ "$WT_AT" = "$MAIN" ]; then
      # LEGACY(1.13/1.14): the migration. Started under 1.13 or 1.14, in the main checkout. With uncommitted
      # work there it resumes in place (legacy mode); clean, the branch moves into the plan's worktree.
      if [ -n "$(git -C "$MAIN" status --porcelain --untracked-files=no -- . ':(exclude)plans' ':(exclude)prds' ':(exclude).worktrees')" ]; then
        echo "legacy mode: resuming $recorded in the main checkout, where an earlier asdlc version started it and left uncommitted work; this build runs there, so let it finish before starting other builds in this checkout" >&2
        wt_print "$recorded" "$MAIN" legacy
        exit 0
      fi
      wt_registered
      [ "$WT_REG" = 0 ] && [ ! -e "$WT" ] \
        || die 20 "$WT already exists, so '$recorded' cannot move out of the main checkout into it; remove it (git worktree remove, after checking it holds nothing you need) and run again. start-branch never removes a worktree"
      check_branch_name "TARGET_BRANCH" "$TARGET_BRANCH"
      wt_move_out_ok "$recorded"
      wt_dir_make
      if ! git -C "$MAIN" checkout --quiet "$TARGET_BRANCH"; then
        # git refuses when another worktree has the branch: say which one. awk reads to the end (no
        # early exit): under pipefail a long list would otherwise fail git and drop the answer.
        other="$(asdlc_worktree_list "$MAIN" | awk -F '\t' -v ref="refs/heads/$TARGET_BRANCH" 'NR>1 && !found && $2==ref {print $1; found=1}')" || other=""
        if [ -n "$other" ]; then
          die 1 "could not check out $TARGET_BRANCH in the main checkout to move '$recorded' into its worktree: $TARGET_BRANCH is checked out in the worktree $other; switch that worktree to another branch or remove it"
        fi
        die 1 "could not check out $TARGET_BRANCH in the main checkout to move '$recorded' into its worktree"
      fi
      if ! git -C "$MAIN" worktree add --quiet "$WT" "$recorded"; then
        git -C "$MAIN" checkout --quiet "$recorded" || true
        die 1 "could not add the worktree $WT for '$recorded'; the main checkout is back on '$recorded'"
      fi
      wt_done "$recorded" "resuming $recorded: moved it out of the main checkout into the plan worktree $WT; the main checkout is now on $TARGET_BRANCH"
    fi
    [ -z "$WT_AT" ] || die 20 "'$recorded' is checked out in another worktree, $WT_AT, not in the plan's worktree $WT; remove that worktree (or switch it to another branch) and run again. start-branch never removes a worktree"
    # Checked out nowhere: the plan's worktree holds another branch, or was removed.
    wt_registered
    if [ "$WT_REG_GONE" = 1 ]; then wt_prune; wt_registered; fi
    if [ "$WT_REG" = 1 ]; then
      current="${WT_REG_REF#refs/heads/}"; [ "$current" != "-" ] || current="detached HEAD"
      [ -z "$(git -C "$WT" status --porcelain --untracked-files=no)" ] \
        || die 12 "uncommitted changes on '$current' in $WT — commit or stash them before resuming '$recorded'"
      git -C "$WT" checkout --quiet "$recorded" || die 1 "could not check out '$recorded' in $WT"
      wt_dir_make
      wt_done "$recorded" "resuming $recorded in $WT (left by an earlier run of this plan)"
    fi
    [ ! -e "$WT" ] || die 20 "$WT exists but is not a git worktree of this repository; move it away and run again"
    wt_dir_make
    git -C "$MAIN" worktree add --quiet "$WT" "$recorded" || die 1 "could not add the worktree $WT for '$recorded'"
    wt_done "$recorded" "resuming $recorded: re-added its worktree $WT (it had been removed)"
  fi

  # A plan with no branch but a non-empty log ran on a branch that is gone or was cleared.
  # Starting a fresh branch would let the old log claim work that isn't on it.
  # An earlier slice's log, up to its "- slice <k>: <pr> merged" line, belongs to a merged branch.
  logged="$(awk '
    f==0 && /^[ \t]*<!--[ \t]*asdlc:progress[ \t]*-->[ \t\r]*$/ {f=1; next}
    f==1 && /^- slice [0-9]+: .* merged[ \t\r]*$/ {n=0; next}
    f==1 && $0 !~ /^[ \t\r]*$/ && $0 !~ /^## Progress[ \t\r]*$/ {n++}
    END {print n+0}' "$plan")"
  [ "$logged" -eq 0 ] || die 15 "$plan logged progress on a branch that is gone or was cleared — re-stamp and re-approve it"
  check_branch_name "TARGET_BRANCH" "$TARGET_BRANCH"
  branch="feature/$key-$(slugify "$summary")$sfx"
  check_branch_name "branch" "$branch"
  if git show-ref --verify --quiet "refs/heads/$branch"; then
    die 13 "branch '$branch' already exists but $plan didn't record it — delete or rename that branch, or set the plan's branch: field to it to resume there"
  fi
  wt_registered
  if [ "$WT_REG_GONE" = 1 ]; then wt_prune; wt_registered; fi
  [ "$WT_REG" = 0 ] && [ ! -e "$WT" ] \
    || die 20 "$WT already exists but $plan records no branch (left by an earlier run?); remove it (git worktree remove, after checking it holds nothing you need) and run again. start-branch never removes a worktree"
  # The new branch starts from the target branch as origin has it now (D-P12); the main checkout's
  # own branches and working tree are never touched. Another session fetching at the same moment
  # holds the ref lock briefly, so up to three attempts (no wait between them).
  sb_try=0
  until git -C "$MAIN" fetch --quiet origin "+refs/heads/$TARGET_BRANCH:refs/remotes/origin/$TARGET_BRANCH"; do
    sb_try=$((sb_try + 1))
    [ "$sb_try" -lt 3 ] || die 1 "could not fetch $TARGET_BRANCH from origin"
  done
  git -C "$MAIN" rev-parse --verify --quiet "refs/remotes/origin/$TARGET_BRANCH^{commit}" >/dev/null \
    || die 1 "origin/$TARGET_BRANCH is not a commit after the fetch"
  wt_dir_make
  # Record first: a crash between the two steps leaves a recorded-but-missing branch (exit 14,
  # re-stamp), never an unrecorded one that blocks forever (exit 13).
  "$PS" set "$plan" branch "$branch" >/dev/null
  if ! git -C "$MAIN" worktree add --quiet --no-track -b "$branch" "$WT" "refs/remotes/origin/$TARGET_BRANCH"; then
    "$PS" set "$plan" branch "" >/dev/null || true
    die 1 "could not create branch '$branch' in the worktree $WT"
  fi
  wt_done "$branch" "created $branch from origin/$TARGET_BRANCH in $WT"
}

# tree-path <plan>: the plan's tree, plus LEGACY on a second line for a legacy-mode plan. Read-only.
tree_path_print() {
  tree_of_plan
  echo "$tp_tree"
  if [ -n "$tp_legacy" ]; then echo "LEGACY"; fi   # LEGACY(1.13/1.14)
}
# tree-status <plan>: the porcelain status of the plan's tree (tracked files, outside plans/ and prds/).
tree_status_print() {
  tree_of_plan
  git -C "$tp_tree" status --porcelain --untracked-files=no -- . ':(exclude)plans' ':(exclude)prds' \
    || die 1 "git status failed in $tp_tree"
}
# main-status: the drift check's fingerprint of the main checkout (see "main-status" in run-state.sh).
tree_main_status() {
  local ms_spec ms_base ms_d ms_u
  wt_main
  ms_spec=(. ':(exclude)plans' ':(exclude)prds' ':(exclude).worktrees')
  git --no-optional-locks -C "$MAIN" status --porcelain --untracked-files=all -- "${ms_spec[@]}" \
    || die 1 "git status failed in $MAIN"
  ms_base=HEAD
  git -C "$MAIN" rev-parse --verify --quiet HEAD >/dev/null || ms_base="$(git -C "$MAIN" hash-object -t tree /dev/null)"
  ms_d="$(git --no-optional-locks -C "$MAIN" diff --no-ext-diff --no-textconv --binary "$ms_base" -- "${ms_spec[@]}" | sha)" \
    || die 1 "git diff failed in $MAIN"
  ms_u="$(git -C "$MAIN" ls-files -z --others --exclude-standard -- "${ms_spec[@]}" | while IFS= read -r -d '' f; do
      printf '%s\0' "$f"
      if [ -L "$MAIN/$f" ]; then printf 'L%s' "$(readlink "$MAIN/$f")"
      elif [ -f "$MAIN/$f" ]; then printf 'F%s\0' "$(wc -c < "$MAIN/$f" | tr -d ' ')"; cat "$MAIN/$f"
      else printf 'O'; fi
      printf '\0'
    done | sha)" || die 1 "git ls-files failed in $MAIN"
  printf 'diff sha256:%s\nuntracked sha256:%s\n' "$ms_d" "$ms_u"
}

# ---- stage ------------------------------------------------------------------------------------------
# One path for stage, checked as text first (stage_path_ok), then against the tree (stage_path_in):
# repo-relative, clean (no empty, . or .. segment, so no trailing / either), no leading '-', no
# control character, not under plans, prds, .asdlc, .git or .worktrees, and no .env* file. Both deny
# rules ignore case (Plans/x or .ENV.local on a case-insensitive file system is the same file).
stage_path_ok() {  # <path>; prints why it is refused, returns 1
  local p="$1" rest seg first=1 base
  case "$p" in
    '') echo "an empty path"; return 1 ;;
    /*) echo "an absolute path"; return 1 ;;
    -*) echo "a path starting with '-'"; return 1 ;;
  esac
  if has_eol "$p" || ! re_ok "$p" '^[^[:cntrl:]]+$'; then echo "a control character"; return 1; fi
  rest="$p/"
  while [ -n "$rest" ]; do
    seg="${rest%%/*}"; rest="${rest#*/}"
    case "$seg" in
      ''|.|..) echo "an empty, '.' or '..' segment"; return 1 ;;
    esac
    if [ "$first" = 1 ]; then
      case "$(printf '%s' "$seg" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in
        plans|prds|.asdlc|.git|.worktrees) echo "a path under $seg/ (never staged)"; return 1 ;;
      esac
      first=0
    fi
  done
  base="$(printf '%s' "${p##*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  case "$base" in .env*) echo "a .env file (never staged: it may hold credentials)"; return 1 ;; esac
  return 0
}
stage_path_in() {  # <tree> <path>: it exists there (a file or a symbolic link, not a directory) or is a tracked deletion
  local t="$1" p="$2"
  if [ -L "$t/$p" ]; then return 0; fi
  if [ -d "$t/$p" ]; then echo "a directory (name its files)"; return 1; fi
  if [ -e "$t/$p" ]; then return 0; fi
  if GIT_LITERAL_PATHSPECS=1 git -C "$t" ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then return 0; fi
  echo "not in $t, and not a tracked file deleted there"; return 1
}
# Every path, as text (stage_path_ok), before anything else: dies 2 on the first bad one.
stage_paths_ok() {  # <path>...
  local sp why
  for sp in "$@"; do
    why="$(stage_path_ok "$sp")" || die 2 "refusing: '$(printf '%s' "$sp" | tr -cd '[:print:]')' is $why; nothing staged"
  done
}
# git add of the named paths in the plan's tree (tree_of_plan), each checked there first (stage_path_in).
tree_stage() {  # <path>...
  local sp why
  tree_of_plan
  for sp in "$@"; do
    why="$(stage_path_in "$tp_tree" "$sp")" || die 2 "refusing: '$sp' is $why; nothing staged"
  done
  GIT_LITERAL_PATHSPECS=1 git -C "$tp_tree" add -- "$@" || die 1 "git add failed in $tp_tree; see above"
  echo "staged $# path(s) in $tp_tree${tp_legacy:+ (legacy: the main checkout)}"   # LEGACY(1.13/1.14): the suffix
}

# ---- gc: the plan worktrees (run-state.sh gc) --------------------------------------------------------
# tree_wt_each <fn>: calls "<fn> <path> <ref>" (stdin from /dev/null) for every plan worktree: a worktree
# git lists for this repository whose directory exists and whose path, symlinks resolved, is
# <MAIN>/.worktrees/<one segment>. <ref> is its branch ref (refs/heads/<name>) or - (detached). wt_main
# first. A worktree anywhere else (the main checkout, a worktree a human made elsewhere) is never
# passed, and a symbolic link at <MAIN>/.worktrees passes none. A non-zero status from <fn> stops the
# walk and is returned. Dies 1 when git cannot list the worktrees.
tree_wt_each() {
  local fn="$1" list p r q id rc
  [ ! -L "$MAIN/.worktrees" ] && [ -d "$MAIN/.worktrees" ] || return 0
  list="$(asdlc_worktree_list "$MAIN")" || die 1 "could not list the worktrees of $MAIN (git worktree list)"
  while IFS=$'\t' read -r p r; do
    [ -n "$p" ] && [ -d "$p" ] || continue
    q="$(cd "$p" 2>/dev/null && pwd -P)" || continue
    case "$q" in "$MAIN/.worktrees/"?*) ;; *) continue ;; esac
    id="${q#"$MAIN/.worktrees/"}"
    case "$id" in */*) continue ;; esac
    if has_eol "$q" || ! re_ok "$q" '^[^[:cntrl:]]+$'; then continue; fi
    rc=0; "$fn" "$q" "$r" </dev/null || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  done <<EOF
$list
EOF
  return 0
}
# Every plan's recorded branch, once per process: TREE_BMAP, one "<branch><TAB><plan path>" line each.
tree_branch_map() {
  local f b
  [ "${TREE_BMAP_SET:-0}" = 1 ] && return 0
  TREE_BMAP=""
  for f in "${PLANS:-./plans}"/*.plan.md; do
    [ -f "$f" ] || continue
    b="$("$PS" get "$f" branch 2>/dev/null </dev/null || true)"
    [ -n "$b" ] || continue
    TREE_BMAP="$TREE_BMAP$b"$'\t'"$f"$'\n'
  done
  TREE_BMAP_SET=1
}
# Whether refs/heads/<branch> is contained in origin/<TARGET_BRANCH> as this checkout last fetched it (no
# fetch: gc is read-only). A squash merge is not seen as merged; /asdlc:merged cleans those plans up.
tree_merged() {  # <branch>
  case "${TARGET_BRANCH:-}" in ''|-*) return 1 ;; esac
  git check-ref-format --branch "$TARGET_BRANCH" >/dev/null 2>&1 || return 1
  git -C "$MAIN" rev-parse --verify --quiet "refs/remotes/origin/$TARGET_BRANCH^{commit}" >/dev/null 2>&1 || return 1
  git -C "$MAIN" merge-base --is-ancestor "refs/heads/$1" "refs/remotes/origin/$TARGET_BRANCH" 2>/dev/null
}
# One plan worktree, judged for gc. Sets TJ_BRANCH (empty when detached), TJ_PLAN (the plan that records
# that branch, or empty), TJ_ORPHAN=1 when no plan records its branch, or its plan is done and the
# branch is merged into origin/<TARGET_BRANCH> (TJ_WHY says which), and TJ_DIRTY=1 when git status in
# it lists anything (modified, staged or untracked files; ignored ones do not count), or fails.
# Read-only: git status runs with --no-optional-locks.
tree_wt_judge() {  # <path> <ref>
  local p="$1" r="$2" st
  TJ_BRANCH=""; TJ_PLAN=""; TJ_ORPHAN=0; TJ_DIRTY=0; TJ_WHY=""
  case "$r" in refs/heads/?*) TJ_BRANCH="${r#refs/heads/}" ;; esac
  if [ -n "$TJ_BRANCH" ]; then
    tree_branch_map
    TJ_PLAN="$(printf '%s' "$TREE_BMAP" | awk -F '\t' -v b="$TJ_BRANCH" '!found && $1 == b {print $2; found=1}')"
  fi
  if [ -z "$TJ_PLAN" ]; then
    TJ_ORPHAN=1; TJ_WHY="no plan records its branch"
  elif [ "$("$PS" get "$TJ_PLAN" status 2>/dev/null </dev/null || true)" = done ] && tree_merged "$TJ_BRANCH"; then
    TJ_ORPHAN=1; TJ_WHY="its plan is done and its branch is merged into origin/$TARGET_BRANCH"
  fi
  if ! st="$(git --no-optional-locks -C "$p" status --porcelain --untracked-files=normal 2>/dev/null)" || [ -n "$st" ]; then
    TJ_DIRTY=1
  fi
  return 0
}

# ---- cleanup-plan: a plan worktree's links (run-state.sh cleanup-plan) -------------------------------
# tree_links_judge <wt>: what is at each WORKTREE_LINKS path in the plan worktree <wt>. wt_main first.
#   TREE_LINKS       the paths that are exactly the link start-branch made (wt_link_one): a symbolic link
#                    whose text is <MAIN>/<path>, not tracked by git in <wt>, with no symbolic link or file
#                    among its parents in <wt>. One repo-relative path per line. Only these are ever removed.
#   TREE_LINK_FILES  the paths where <wt> holds a real file or directory instead (not a symbolic link, not
#                    tracked): something a human put there, which may have no other copy. One per line.
# A symbolic link to anything else is in neither list (it is left alone; git worktree remove removes the
# link, never what it points at). The paths come from the config's text (WORKTREE_LINKS split at commas
# and spaces, one trailing / dropped), not from asdlc_worktree_links_check, so a path since removed from
# the main checkout is still found. A path outside [A-Za-z0-9._@+/-], absolute, starting with '-', or with
# an empty, '.' or '..' segment is skipped. Read-only.
tree_links_judge() {  # <wt>
  local wt="$1" rel cur rest seg bad
  TREE_LINKS=""; TREE_LINK_FILES=""
  while IFS= read -r rel; do
    rel="${rel%/}"
    [ -n "$rel" ] || continue
    re_ok "$rel" '^[A-Za-z0-9._@+/-]+$' || continue
    case "$rel" in -*) continue ;; esac
    case "/$rel/" in *//*|*/./*|*/../*) continue ;; esac
    case $'\n'"$TREE_LINKS$TREE_LINK_FILES" in *$'\n'"$rel"$'\n'*) continue ;; esac
    cur="$wt"; rest=""; bad=0
    case "$rel" in */*) rest="${rel%/*}" ;; esac
    while [ -n "$rest" ]; do
      seg="${rest%%/*}"
      if [ "$seg" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
      cur="$cur/$seg"
      if [ -L "$cur" ] || { [ -e "$cur" ] && [ ! -d "$cur" ]; }; then bad=1; break; fi
    done
    [ "$bad" = 0 ] || continue
    [ -e "$wt/$rel" ] || [ -L "$wt/$rel" ] || continue
    [ -z "$(git -C "$wt" ls-files -- ":(literal)$rel" 2>/dev/null)" ] || continue
    if [ -L "$wt/$rel" ]; then
      if [ "$(readlink "$wt/$rel")" = "$MAIN/$rel" ]; then TREE_LINKS="$TREE_LINKS$rel"$'\n'; fi
    else
      TREE_LINK_FILES="$TREE_LINK_FILES$rel"$'\n'
    fi
  done < <(printf '%s\n' "${WORKTREE_LINKS:-}" | LC_ALL=C tr ', \t' '\n\n\n')
  return 0
}
# tree_links_remove <wt>: removes each path tree_links_judge put in TREE_LINKS, checked again first (still
# a symbolic link to <MAIN>/<path>): rm of the link itself, never of what it points at. Prints
# "removed link <wt>/<path>" for each.
tree_links_remove() {  # <wt>
  local wt="$1" rel
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    [ -L "$wt/$rel" ] && [ "$(readlink "$wt/$rel")" = "$MAIN/$rel" ] || continue
    rm -f -- "$wt/$rel"
    echo "removed link $wt/$rel"
  done <<EOT
$TREE_LINKS
EOT
  return 0
}
