# shellcheck shell=bash
# Linked-worktree detection and the worktree list, sourced by jira/scripts/lib.sh and scripts/plan-state.sh
# (never run).
# No dependencies and no shell options set; written for bash 3.2.
#
# asdlc_linked_worktree: returns 0 only when the current directory is in a linked git worktree
# whose main worktree is a non-bare checkout. It then sets ASDLC_WT_TOP (this worktree's top
# level) and ASDLC_MAIN_CHECKOUT (the main checkout; never empty), both with symlinks resolved.
# Returns 1 for everything else: the main checkout, a bare main (a bare clone with only
# worktrees keeps working as before), a submodule, a bare repo, inside .git, or outside git.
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
