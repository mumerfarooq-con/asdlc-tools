# shellcheck shell=bash
# Linked-worktree detection, the worktree list and the plan-worktree redirect, sourced by jira/scripts/lib.sh,
# scripts/plan-state.sh and scripts/plan-approve.sh (never run).
# No dependencies and no shell options set; written for bash 3.2.
#
# asdlc_linked_worktree: returns 0 only when the current directory is in a linked git worktree
# whose main worktree is a non-bare checkout. It then sets ASDLC_WT_TOP (this worktree's top
# level) and ASDLC_MAIN_CHECKOUT (the main checkout; never empty), both with symlinks resolved.
# Returns 1 for everything else: the main checkout, a bare main (a bare clone with only
# worktrees keeps working as before), a submodule, a bare repo, inside .git, or outside git.
# When the main checkout's directory is gone, it returns 1, so callers treat the directory as not a worktree.
# It prints nothing and never fails a caller under set -e (call it as `if asdlc_linked_worktree`).
# Both git dirs are resolved with pwd -P before comparing, because git reports one of them
# relative in a subdirectory. Note: GIT_DIR / GIT_WORK_TREE in the environment change what git
# reports, so detection follows git's own view in those setups.
asdlc_linked_worktree() {
  ASDLC_WT_TOP=""; ASDLC_MAIN_CHECKOUT=""
  local top gd cg wl main
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ -n "$top" ] || return 1
  gd="$(git -C "$top" rev-parse --git-dir 2>/dev/null)" || return 1
  cg="$(git -C "$top" rev-parse --git-common-dir 2>/dev/null)" || return 1
  # git < 2.5 echoes an unknown option back: not a linked worktree as far as we can tell.
  case "$cg" in ''|--git-common-dir*) return 1 ;; esac
  [ -n "$gd" ] || return 1
  gd="$(cd "$top" && cd "$gd" 2>/dev/null && pwd -P)" || return 1
  cg="$(cd "$top" && cd "$cg" 2>/dev/null && pwd -P)" || return 1
  [ "$gd" != "$cg" ] || return 1
  wl="$(git -C "$top" worktree list --porcelain 2>/dev/null)" || return 1
  # The first stanza is the main worktree; a "bare" line in it means there is no main checkout.
  # awk reads to the end (no early exit), so a long list never fails the printf under pipefail.
  main="$(printf '%s\n' "$wl" | awk '
    /^worktree / && !seen {seen=1; sub(/^worktree /,""); p=$0; next}
    seen && /^$/ {done=1}
    seen && !done && /^bare/ {bare=1}
    END {if (seen && !bare) print p}')"
  [ -n "$main" ] || return 1
  main="$(cd "$main" 2>/dev/null && pwd -P)" || return 1
  [ -n "$main" ] || return 1
  ASDLC_WT_TOP="$(cd "$top" && pwd -P)"
  ASDLC_MAIN_CHECKOUT="$main"
  return 0
}

# asdlc_worktree_list <dir>: one line per worktree of the repository at <dir>, from git worktree list
# --porcelain: "<path><TAB><ref>", where <ref> is the full branch ref (refs/heads/<name>) checked out
# there, or "-" (detached HEAD, or the bare entry). The main worktree comes first. Paths are as git
# lists them (a worktree whose directory was removed by hand is still listed until git worktree prune).
# Returns git's failure. awk reads to the end, so a long list never fails git under pipefail.
asdlc_worktree_list() {
  local out
  out="$(git -C "$1" worktree list --porcelain 2>/dev/null)" || return 1
  printf '%s\n' "$out" | awk '
    /^worktree / {if (p != "") print p "\t" (b == "" ? "-" : b); p = substr($0, 10); b = ""; next}
    /^branch / {b = substr($0, 8); next}
    END {if (p != "") print p "\t" (b == "" ? "-" : b)}'
}

# asdlc_home_from_plan_tree: called first thing by every script that reads ./plans or the project
# config (plan-state.sh, plan-approve.sh, test-env.sh, review-brief.sh, review-report.sh, impact-scan.sh
# and every jira/scripts entry point but jira-setup.sh, which stays refused in any linked worktree). Claude Code keeps a session's working directory after `cd <WT> && <cmd>` when <WT> is
# inside the project, so a later relative `plans/...` call would otherwise resolve inside the plan
# worktree. When the current directory is in a linked worktree whose top level is
# <MAIN>/.worktrees/<id> (a plan worktree that run-state.sh start-branch made; <id> one segment), it
# does cd "<MAIN>", so relative paths (plans/, .asdlc/jira.conf, relative plan arguments) resolve from
# the main checkout's top level, as from a session that never left it. It then sets
# ASDLC_FROM_PLAN_TREE to that worktree's top level (else empty) and ASDLC_CALLER_PWD to the directory
# the call was made from. Anywhere else (the main checkout, any other linked worktree, outside git)
# it changes nothing: W-1 (asdlc_refuse_worktree in jira/scripts/lib.sh) still refuses a linked
# worktree that is not a plan worktree. The fast path is a text test on the physical working
# directory: a plan worktree's path always has a /.worktrees/ segment. Returns 1, with one line on
# stderr, only when the cd itself fails; callers run it as `asdlc_home_from_plan_tree || exit 2`.
asdlc_home_from_plan_tree() {
  ASDLC_FROM_PLAN_TREE=""; ASDLC_CALLER_PWD="$(pwd -P 2>/dev/null || pwd)"
  local id
  case "$ASDLC_CALLER_PWD" in */.worktrees/*) ;; *) return 0 ;; esac
  asdlc_linked_worktree || return 0
  case "$ASDLC_WT_TOP" in "$ASDLC_MAIN_CHECKOUT/.worktrees/"?*) ;; *) return 0 ;; esac
  id="${ASDLC_WT_TOP#"$ASDLC_MAIN_CHECKOUT/.worktrees/"}"
  case "$id" in */*) return 0 ;; esac
  if ! cd "$ASDLC_MAIN_CHECKOUT" 2>/dev/null; then
    echo "refusing: called from the plan worktree $ASDLC_WT_TOP, but cannot change to its main checkout $ASDLC_MAIN_CHECKOUT" >&2
    return 1
  fi
  ASDLC_FROM_PLAN_TREE="$ASDLC_WT_TOP"
  return 0
}

# asdlc_physical_path <absolute path>: the path with every symbolic link resolved, in its parents and in
# its last component, following a chain of links (40 at most), as realpath does (macOS has no realpath
# in bash 3.2's userland, and BSD readlink has no -f). The last component need not exist: a dangling
# link resolves to where it points. Prints the result; returns 1, printing nothing, when the path is
# not absolute, a parent directory cannot be entered, or the chain is longer than 40 links. Used by the
# WORKTREE_LINKS containment check in jira/scripts/lib.sh (1.16.0).
asdlc_physical_path() {
  local p="$1" d b t n=0
  while [ "$n" -lt 40 ]; do
    n=$((n + 1))
    case "$p" in /*) ;; *) return 1 ;; esac
    while [ "$p" != / ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
    if [ "$p" = / ]; then echo /; return 0; fi
    d="${p%/*}"; b="${p##*/}"; [ -n "$d" ] || d=/
    case "$b" in
      .|..) (CDPATH='' cd -P -- "$p" 2>/dev/null && pwd -P) || return 1; return 0 ;;
    esac
    d="$(CDPATH='' cd -P -- "$d" 2>/dev/null && pwd -P)" || return 1
    if [ -L "$d/$b" ]; then
      t="$(readlink "$d/$b")" || return 1
      case "$t" in /*) p="$t" ;; *) p="${d%/}/$t" ;; esac
      continue
    fi
    printf '%s\n' "${d%/}/$b"
    return 0
  done
  return 1
}
