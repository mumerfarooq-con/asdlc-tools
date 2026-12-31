# shellcheck shell=bash
# git-harden.sh: the one place the replay tools say how git is run on a repository they do not trust (sourced, never run; it sets no
# shell options and never exits). A repository's own config can name programs (textconv, external diff, gpg.program, fsmonitor,
# hooks); none of them may start. Used by escape-mine.sh (the source repository) and replay-run.sh (the source and the blind clone).
#
# The hardening is per command, never exported: replay-run.sh runs claude in a clean environment of its own, so nothing here reaches it.
#   gh_git <dir> <git args>   git in <dir> with no user or system config, no program the repository names, no locks, no prompts, no
#                             stdin; GIT_DIR and friends from the caller's environment are dropped for the call
#   gh_env_here               the same environment for the current shell (call it inside a subshell, for a library that runs git itself)
# The knobs live in GH_ENV and GH_FLAGS only. git 2.32 and newer honour GIT_CONFIG_GLOBAL and GIT_CONFIG_SYSTEM; GIT_CONFIG_NOSYSTEM is older.
GH_ENV=(LC_ALL=C GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
  GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=core.hooksPath GIT_CONFIG_VALUE_1=/dev/null)
GH_FLAGS=(-c core.quotePath=false -c diff.noprefix=false -c diff.mnemonicPrefix=false -c diff.external= -c log.showSignature=false
  -c core.fsmonitor=false -c core.hooksPath=/dev/null)
GH_UNSET=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE GIT_CONFIG GIT_CONFIG_PARAMETERS)
gh_git() {  # <dir> <git args>
  local d="$1" u a=()
  shift
  for u in "${GH_UNSET[@]}"; do a+=(-u "$u"); done
  env "${a[@]}" "${GH_ENV[@]}" git "${GH_FLAGS[@]}" -C "$d" "$@" </dev/null
}
gh_env_here() {
  local u
  for u in "${GH_UNSET[@]}"; do unset "$u"; done
  export "${GH_ENV[@]}"
}
