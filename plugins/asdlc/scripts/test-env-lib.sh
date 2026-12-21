# shellcheck shell=bash
# The TEST_ENV grammar and the test-settings scan (parallel builds, D-P9), sourced (never run) by
# jira/scripts/lib.sh, so by every script that sources it: scripts/test-env.sh (write) and
# jira/scripts/jira-setup.sh (check). Moved here from lib.sh in 1.16.0. The TEST_ENV key itself (the
# allowlist and its empty default) stays in lib.sh with the other config keys. No dependencies and no
# shell options set; written for bash 3.2.

# TEST_ENV (parallel builds, D-P9): extra test settings that scripts/test-env.sh writes into a
# build's <tree>/.asdlc/test.env. One line of space-separated NAME=template pairs, for example
#   TEST_ENV=DB_TEST_NAME=app_test{suffix} DEV_PORT={port}
# A name matches ^[A-Z][A-Z0-9_]*$, appears once, and is none of PATH, LD_*, DYLD_*, BASH_ENV, ENV,
# NODE_OPTIONS, PYTHON*, GIT_*, HOME, SHELL, IFS, or ASDLC_* (reserved for the file's own lines).
# A template is literal text plus the placeholders {key} (the run id), {suffix} (the test DB suffix)
# and {port} (the run's port), nothing else in braces. It may not hold $, a backtick, a quote, a
# backslash, or a newline, tab or other control character. Values are data: they are never
# sourced, evaluated or expanded by a shell, only substituted by asdlc_test_env_lines.
# asdlc_test_env_check <value>: 0 when every pair is good (an empty value is good); else 1, with one
# line on stderr naming TEST_ENV and the bad pair. It never exits: jira-setup.sh check reports it.
asdlc_test_env_check() {
  local v="$1" rest pair name tpl seen=" " shown
  if ( LC_ALL=C; [[ $v == *[[:cntrl:]]* ]] ); then
    shown="$(printf '%s' "$v" | LC_ALL=C tr -c '[:print:]' '?')"
    echo "TEST_ENV '$shown' is refused: it holds a tab, newline or other control character (pairs are separated by single spaces)" >&2
    return 1
  fi
  rest="$v"
  while [ -n "$rest" ]; do
    pair="${rest%% *}"
    if [ "$pair" = "$rest" ]; then rest=""; else rest="${rest#* }"; fi
    [ -n "$pair" ] || continue
    case "$pair" in
      *=*) ;;
      *) echo "TEST_ENV pair '$pair' is refused: it is not NAME=template" >&2; return 1 ;;
    esac
    name="${pair%%=*}"; tpl="${pair#*=}"
    if ! ( LC_ALL=C; [[ $name =~ ^[A-Z][A-Z0-9_]*$ ]] ); then
      echo "TEST_ENV pair '$pair' is refused: the name must match ^[A-Z][A-Z0-9_]*\$" >&2; return 1
    fi
    case "$name" in
      PATH|BASH_ENV|ENV|NODE_OPTIONS|HOME|SHELL|IFS|LD_*|DYLD_*|PYTHON*|GIT_*|ASDLC_*)
        echo "TEST_ENV pair '$pair' is refused: $name is a denied name (PATH, LD_*, DYLD_*, BASH_ENV, ENV, NODE_OPTIONS, PYTHON*, GIT_*, HOME, SHELL, IFS and the reserved ASDLC_*)" >&2
        return 1 ;;
    esac
    case "$seen" in *" $name "*) echo "TEST_ENV pair '$pair' is refused: $name is set twice" >&2; return 1 ;; esac
    seen="$seen$name "
    case "$tpl" in
      *'$'*|*'`'*|*'"'*|*"'"*|*'\'*)
        echo "TEST_ENV pair '$pair' is refused: a template may not hold \$, a backtick, a quote or a backslash (values are data, never expanded)" >&2
        return 1 ;;
    esac
    tpl="${tpl//\{key\}/}"; tpl="${tpl//\{suffix\}/}"; tpl="${tpl//\{port\}/}"
    case "$tpl" in
      *'{'*|*'}'*) echo "TEST_ENV pair '$pair' is refused: the only placeholders are {key}, {suffix} and {port}" >&2; return 1 ;;
    esac
  done
  return 0
}

# asdlc_test_env_lines <value> <key> <suffix> <port>: one NAME=value line per pair of a value that
# asdlc_test_env_check accepted, with the placeholders replaced by plain string substitution.
asdlc_test_env_lines() {
  local rest="$1" key="$2" suffix="$3" port="$4" pair tpl
  while [ -n "$rest" ]; do
    pair="${rest%% *}"
    if [ "$pair" = "$rest" ]; then rest=""; else rest="${rest#* }"; fi
    [ -n "$pair" ] || continue
    tpl="${pair#*=}"
    tpl="${tpl//\{key\}/$key}"; tpl="${tpl//\{suffix\}/$suffix}"; tpl="${tpl//\{port\}/$port}"
    printf '%s=%s\n' "${pair%%=*}" "$tpl"
  done
}

# asdlc_test_env_refs <tree>: the project's test settings that read a build's test env file. It
# looks at the settings, conftest, .env* and test-config files of <tree> (git ls-files: tracked, or
# untracked and not ignored; plus the .env* files at the top, which are usually ignored) and prints,
# one per line relative to <tree>, each one that holds one of the literal strings .asdlc/test.env,
# ASDLC_TEST_DB_SUFFIX or ASDLC_TEST_PORT. It also looks at every other text file under the top-level
# tests/, test/ and spec/ directories (a test helper such as tests/asdlc_env.py that loads the file,
# 1.15.0), for the literal .asdlc/test.env only. Returns 1 when none does. Read-only: git ls-files and
# grep -F, nothing else. Used by scripts/test-env.sh write (its warning) and jira-setup.sh check.
# Since 1.16.0 it skips a symbolic link and a file under a linked directory (either may point
# outside <tree>; git lists a link as a file and grep would follow it), and every path with a
# node_modules segment (installed packages, not the project's settings).
asdlc_test_env_refs() {
  local tree="$1" f d seen=" " found=1 test_dir
  while IFS= read -r -d '' f; do
    case "/$f/" in */node_modules/*) continue ;; esac
    case "$seen" in *" $f "*) continue ;; esac
    seen="$seen$f "
    test_dir=0
    case "${f##*/}" in
      conftest.py|*settings*.py|.env|.env.*|pytest.ini|tox.ini|setup.cfg|pyproject.toml|package.json) ;;
      jest.config.*|jest.setup.*|vitest.config.*|vitest.setup.*|playwright.config.*|cypress.config.*) ;;
      .mocharc*|karma.conf.*|setupTests.*|setup-tests.*|test-setup.*|test_setup.*|phpunit.xml*) ;;
      spec_helper.rb|rails_helper.rb) ;;
      *) case "$f" in
           */settings/*.py) ;;
           tests/*|test/*|spec/*) test_dir=1 ;;
           *) continue ;;
         esac ;;
    esac
    [ -f "$tree/$f" ] && [ ! -L "$tree/$f" ] || continue
    d="$f"   # nor a file reached through a linked directory (one swapped in after git listed it)
    while [ "${d%/*}" != "$d" ]; do d="${d%/*}"; [ ! -L "$tree/$d" ] || continue 2; done
    if [ "$test_dir" = 1 ]; then
      grep -qIF -e '.asdlc/test.env' -- "$tree/$f" 2>/dev/null || continue
    elif ! grep -qF -e '.asdlc/test.env' -e 'ASDLC_TEST_DB_SUFFIX' -e 'ASDLC_TEST_PORT' -- "$tree/$f" 2>/dev/null; then
      continue
    fi
    printf '%s\n' "$f"; found=0
  done < <(git -C "$tree" ls-files -z -co --exclude-standard 2>/dev/null
           for f in "$tree"/.env "$tree"/.env.*; do if [ -f "$f" ]; then printf '%s\0' "${f##*/}"; fi; done)
  return "$found"
}
