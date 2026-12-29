#!/usr/bin/env bash
# Ovo is public, read-only and runs only when its own commands start it. shared/ is scanned here
# too: grep -r does not follow symlinks, so the files linked into the plugins are read at source.
. "$(dirname "$0")/helpers.sh"
O="$OVO"; SH="$SHARED_DIR"
RROOT="$(cd "$ROOT" && pwd -P)"

t "no project-specific values, real Jira sites or secrets in Ovo or shared/"
# Same rule as asdlc: branch names are never hard-coded. Add your own project's words locally
# (never commit them): ASDLC_HYGIENE_WORDS="NAME,KEY" tests/ovo/run.sh
words="develop"
[ -n "${ASDLC_HYGIENE_WORDS:-}" ] && words="$words|$(printf '%s' "$ASDLC_HYGIENE_WORDS" | tr ',' '|')"
assert_eq "$(grep -rnIiwE "$words" "$O" "$SH" || true)" "" "project-specific words"
assert_eq "$(grep -rnIE '[a-z0-9-]+\.atlassian\.net' "$O" "$SH" | grep -vE 'your-team|example' || true)" "" "real Jira site URLs"
assert_eq "$(grep -rnIE '(TOKEN|SECRET|PASSWORD)=[A-Za-z0-9_-]{8,}' "$O" "$SH" || true)" "" "hardcoded secrets"

t "nothing asks to be used proactively (D-O8)"
assert_eq "$(grep -rn 'PROACTIVELY' "$O" "$SH" || true)" "" "PROACTIVELY"

t "agents: invoked only by an Ovo command, an explicit read-only tools line, at most 6 (D-O8, critic 8)"
BASH_AGENTS=""   # agents allowed a Bash tool; empty: none needs one
n=0
for f in "$O"/agents/*.md; do
  [ -f "$f" ] || continue
  n=$((n + 1)); b="$(basename "$f" .md)"
  d="$(agent_desc "$f")"
  case "$d" in "Invoked only by /ovo:"*) ok ;; *) nok "$b: the description does not start with 'Invoked only by /ovo:': $d" ;; esac
  tl="$(fm "$f" | sed -n 's/^tools:[[:space:]]*//p')"
  [ -n "$tl" ] && ok || nok "$b has no tools line"
  for tool in $(printf '%s' "$tl" | tr ',' ' '); do
    case "$tool" in
      Read|Glob|Grep|Write) ok ;;
      Bash) case " $BASH_AGENTS " in *" $b "*) ok ;; *) nok "$b has Bash, which no Ovo agent needs" ;; esac ;;
      *) nok "$b has tool '$tool' (allowed: Read, Glob, Grep, Write)" ;;
    esac
  done
  assert_not_contains "$tl" '(' "$b tools line has a scope"
  if printf '%s' "$tl" | grep -E 'Glob|Grep' >/dev/null; then
    assert_contains "$(cat "$f")" 'If Glob or Grep is missing, use Read on known paths.' "$b has the fallback note"
  fi
done
[ "$n" -le 6 ] && ok || nok "$n agents; Ovo ships at most 6"

t "no jq in Ovo or shared/ (D-O5)"
assert_eq "$(grep -rnIw 'jq' "$O" "$SH" || true)" "" "jq"

t "no provider writes and no MCP (D-O3, D-O7)"
pat='gh +pr +(comment|review|merge|close|create|edit|ready)|gh +api[^|]*(-X|--method) *(POST|PUT|PATCH|DELETE)|curl[^|]*(-X|--request) *(POST|PUT|PATCH|DELETE)|curl[^|]*(--data|--form|--upload-file|-d |-F |-T )|mcp__'
assert_eq "$(grep -rnIE "$pat" "$O" "$SH" || true)" "" "a provider write or an MCP tool"

t "Ovo never names the asdlc plans directory (D-O6)"
assert_eq "$(grep -rnI 'plans/' "$O" "$SH" || true)" "" "a plans/ path"

t "every symlink in the plugins resolves inside shared/, relative, not dangling (D-O9, critic 12)"
nl=0
while IFS= read -r l; do
  [ -n "$l" ] || continue
  nl=$((nl + 1)); tg="$(readlink "$l")"; rel="${l#"$ROOT"/}"
  case "$tg" in /*) nok "$rel is an absolute link: $tg"; continue ;; esac
  if ! dir="$(cd "$(dirname "$l")" 2>/dev/null && cd "$(dirname "$tg")" 2>/dev/null && pwd -P)"; then
    nok "$rel dangles: $tg"; continue
  fi
  real="$dir/$(basename "$tg")"
  if [ ! -e "$real" ] || [ -L "$real" ]; then nok "$rel dangles or points at another link: $tg"; continue; fi
  case "$real" in "$RROOT/shared/"*) ok ;; *) nok "$rel points outside shared/: $tg" ;; esac
done <<EOF
$(find "$ROOT/plugins/ovo" "$ROOT/plugins/asdlc" -type l | LC_ALL=C sort)
EOF
assert_eq "$(find "$SH" -type l)" "" "shared/ holds no links"
assert_eq "$(grep -rnI '\.\./shared' "$ROOT/plugins" || true)" "" "a plugin file names ../shared at runtime"
assert_contains "$(cat "$SH/README.md")" "Never reference this directory at runtime" "shared/README.md says so"

t "scripts: executable, bash, strict mode, valid syntax, no bash 4 features (Ground rules)"
for f in "$O"/scripts/*.sh "$SH"/scripts/*.sh; do
  [ -f "$f" ] || continue
  b="$(basename "$f")"
  [ -x "$f" ] && ok || nok "$b not executable"
  [ "$(head -n1 "$f")" = "#!/usr/bin/env bash" ] && ok || nok "$b shebang"
  grep -q '^set -euo pipefail' "$f" && ok || nok "$b lacks set -euo pipefail"
  bash -n "$f" && ok || nok "$b syntax"
  assert_eq "$(grep -nE 'declare -A|mapfile|readarray|\$\{[A-Za-z_]+(,,|\^\^)|&>>|\|&' "$f" || true)" "" "$b uses a bash 4 feature"
  if grep -qE '(^|[^a-z_-])(sort|grep|rg)([^a-z_-]|$)' "$f"; then
    grep -q 'LC_ALL=C' "$f" && ok || nok "$b sorts or searches without LC_ALL=C"
  fi
done

t "commands only reference scripts that exist in the plugin"
for ref in $(cat "$O"/commands/*.md 2>/dev/null | grep -ohE '\$\{CLAUDE_PLUGIN_ROOT\}/scripts/[a-z-]+\.sh' | sort -u); do
  [ -f "$O/${ref#\$\{CLAUDE_PLUGIN_ROOT\}/}" ] && ok || nok "missing $ref"
done

t "commands pre-approve only Ovo's own scripts and Read: no git, curl, gh, rg, find, Glob, Grep, Write or Edit (critic 9)"
for f in "$O"/commands/*.md; do
  [ -f "$f" ] || continue
  b="$(basename "$f" .md)"
  at="$(fm "$f" | sed -n 's/^allowed-tools:[[:space:]]*//p')"
  [ -n "$at" ] && ok || nok "$b has no allowed-tools line"
  while IFS= read -r rule; do
    rule="$(trim_rule "$rule")"; [ -n "$rule" ] || continue
    case "$rule" in
      Read) ok ;;
      'Bash(${CLAUDE_PLUGIN_ROOT}/scripts/'*'.sh:*)')
        s="${rule#Bash(\$\{CLAUDE_PLUGIN_ROOT\}/scripts/}"; s="${s%:\*)}"
        if [[ $s =~ ^[a-z-]+\.sh$ ]] && [ -f "$O/scripts/$s" ]; then ok; else nok "$b pre-approves a script that is not Ovo's: $rule"; fi ;;
      *) nok "$b pre-approves '$rule' (allowed: Read and Ovo's own scripts)" ;;
    esac
  done <<EOF
$(printf '%s' "$at" | tr ',' '\n')
EOF
  for w in Glob Grep; do assert_not_contains "$(cat "$f")" "$w" "$b mentions $w"; done
done
assert_eq "$(grep -rnIE 'Bash\((rg|find|git|curl|gh)[ :)]' "$O" || true)" "" "a pre-approved rg, find, git, curl or gh"
for f in "$O"/commands/*.md; do
  [ -f "$f" ] || continue
  assert_contains "$(cat "$f")" 'as its own Bash call, exactly as shown: never chain it' "$(basename "$f") says one bare script call per Bash call (impact smoke: a chained echo was denied)"
done

t "/ovo:impact: model-invocable, the terms wording from asdlc's planner, the 25-line reply and Not searched (D-O12, Task 5)"
IMP="$O/commands/impact.md"
assert_not_contains "$(fm "$IMP")" "disable-model-invocation" "impact is model-invocable"
for s in 'ovo-dir.sh impact --new' 'base.sh --write impact/<id>' 'impact.sh <id>' 'At most 25 lines' 'Not searched' \
         'RESCAN' 'A second `RESCAN` is not allowed' 'patch-lines` is 400 or less' 'no default branch' '/ovo:impact --base <branch>'; do
  assert_contains "$(cat "$IMP")" "$s" "impact.md says: $s"
done
planner_terms='plus related names (for a serializer field, the model field or property it reads and any helper that computes it)'
assert_contains "$(cat "$ROOT/plugins/asdlc/agents/prd-planner.md")" "$planner_terms" "the planner's wording (the source)"
assert_contains "$(cat "$IMP")" "$planner_terms" "impact.md reuses it"
assert_contains "$(cat "$IMP")" "env or config key, permission class and FE-facing field name" "plus env, config and FE names"

t "impact-analyst: Read, Glob, Grep and Write only; writes its report, the Not searched rules, the FE hint (critic 7); fine means checked, rows sit where the fix goes (G0 misses)"
IA="$O/agents/impact-analyst.md"
assert_eq "$(fm "$IA" | sed -n 's/^tools:[[:space:]]*//p')" "Read, Glob, Grep, Write" "tools"
for s in '.ovo/impact/<id>/impact.md' '## What else uses this' '## Must still work' '## Not searched' 'FE not checked: re-run with `--also ../<fe-repo>`' \
         'reply `RESCAN`' 'says `Pass: 1`' 'needs change' 'unsure' 'At most 22 lines' \
         'not just that the name still resolves' 'If several records can share it' 'Put each row where the fix goes' 'with no default (or makes required) gets its own row' \
         'cited at the line that builds it, not at the other app' 'whether the link points at an API path'; do
  assert_contains "$(cat "$IA")" "$s" "impact-analyst says: $s"
done

t "0.1.0 ships /ovo:impact only: one command, one agent, no review files (G0)"
assert_eq "$(cd "$O" && ls commands)" "impact.md" "commands"
assert_eq "$(cd "$O" && ls agents)" "impact-analyst.md" "agents"
assert_eq "$(cd "$O" && ls scripts | grep -i review || true)" "" "a review script"

t "line numbers come from diff.numbered: every agent has the same citing rule, the command passes it (G0: a report cited diff.patch positions)"
rule='Cite each line as `path:N` (a hunk as `path:start-end`) with N from the left column of `diff.numbered`, or from the file itself when you read it on disk and the head is the working tree; never cite a line number of `diff.patch`.'
for a in impact-analyst; do
  A="$(cat "$O/agents/$a.md")"
  assert_contains "$A" ".ovo/" "$a read"
  assert_contains "$A" "diff.numbered" "$a names diff.numbered"
  assert_contains "$A" "$rule" "$a has the citing rule, verbatim"
done
assert_eq "$(grep -lF "$rule" "$O"/agents/*.md | wc -l | tr -d ' ')" "$(ls "$O"/agents/*.md | wc -l | tr -d ' ')" "every agent has the rule"
assert_contains "$(cat "$O/commands/impact.md")" ".ovo/impact/<id>/diff.numbered" "impact.md passes diff.numbered"

t "every .ovo/ file an agent or command names is one a subagent may write: not report*, summary*, findings* or analysis*, not named from <id>"
# Claude Code 2.1.294 refuses a subagent Write whose basename matches ^(REPORT|SUMMARY|FINDINGS|ANALYSIS).*\.md$, any case.
paths="$(cd "$O" && grep -oHE '\.ovo/[A-Za-z0-9._<>/-]*\.md' agents/*.md commands/*.md | LC_ALL=C sort -u)"
assert_contains "$paths" "agents/impact-analyst.md:.ovo/impact/<id>/impact.md" "the .ovo/ paths were read"
assert_eq "$(printf '%s\n' "$paths" | grep -iE '/((report|summary|findings|analysis)[^/]*|<id>[^/]*)\.md$' || true)" "" "a path the CLI refuses a subagent, or one named from <id> (it starts with the branch)"

t "docs and release: the READMEs, the changelog's top version is the plugin's, the release steps (Task 8, critic 19 and 20)"
pv="$(sed -n 's/^  "version": "\([0-9][0-9.]*\)",$/\1/p' "$O/.claude-plugin/plugin.json")"
top="$(sed -n 's/^## \[\([0-9][0-9.]*\)\].*/\1/p' "$O/CHANGELOG.md" | head -n1)"
assert_eq "$top" "$pv" "Ovo CHANGELOG top version equals plugin.json"
OR="$(cat "$O/README.md")"; RR="$(cat "$ROOT/README.md")"
assert_contains "$OR" "/ovo:impact" "Ovo README lists /ovo:impact"
assert_contains "$RR" "/ovo:impact" "root README lists /ovo:impact"
assert_contains "$(cat "$O/CHANGELOG.md")" "/ovo:impact" "Ovo CHANGELOG names /ovo:impact"
for f in "$O/README.md" "$O/CHANGELOG.md" "$O/.claude-plugin/plugin.json" "$ROOT/README.md" "$ROOT/CHANGELOG.md" "$ROOT/CONTRIBUTING.md" "$ROOT/.claude-plugin/marketplace.json"; do
  assert_not_contains "$(cat "$f")" "/ovo:review" "${f#"$ROOT"/} names /ovo:review, which 0.1.0 does not ship"
done
assert_contains "$OR" 'Use both.' "Ovo README pairs impact with the built-in /code-review"
for s in "Don't count your PRs before they hatch." '/plugin install ovo@asdlc-tools' '## What Ovo never does' \
         'How is this different from the built-in `/code-review`?' 'Customize → Plugins' "desktop app's Code tab"; do
  assert_contains "$OR" "$s" "Ovo README has: $s"
done
assert_contains "$RR" '## Two plugins' "root README opens with Two plugins"
assert_contains "$RR" '/plugin install ovo@asdlc-tools' "root README installs Ovo"
assert_contains "$RR" '/plugin install asdlc@asdlc-tools' "root README installs ASDLC"
assert_eq "$(grep -c '^All [0-9][0-9]* subagents' "$ROOT/README.md")" "1" "one 'All <n> subagents' line, asdlc's"
assert_not_contains "$RR" '|\/\/\/\/\|' "the mascot is only in Ovo's README"
CB="$(cat "$ROOT/CONTRIBUTING.md")"
for s in 'bash tests/ovo/run.sh' 'claude plugin validate --strict plugins/ovo' 'claude plugin tag --push -m "ovo %s" plugins/ovo' \
         'claude plugin tag --push -m "asdlc %s" plugins/asdlc' 'A change in `shared/` changes both plugins: bump both' 'core.symlinks=true'; do
  assert_contains "$CB" "$s" "CONTRIBUTING has: $s"
done

t "frontmatter: no unquoted value starts a YAML flow sequence or map (CI's validator drops the whole frontmatter: allowed-tools, disable-model-invocation)"
for f in "$ROOT"/plugins/*/commands/*.md "$ROOT"/plugins/*/agents/*.md; do
  [ -f "$f" ] || continue
  assert_eq "$(fm "$f" | grep -nE '^[A-Za-z-]+:[[:space:]]+[[{]' || true)" "" "${f#"$ROOT"/} has an unquoted [ or { value"
done

# The identifier-part word pass: every text file under the given dirs goes through the one topic
# matcher, so user_<word>, <Word>Service and plurals are caught as well as the whole word.
ident_hits() {  # <csv of words> <dir>...  -> "file:line" per hit
  local words="$1" f w ok="" m; shift
  for w in $(printf '%s' "$words" | tr ',' ' '); do
    case "$w" in *[!A-Za-z]*|?) ;; *) [ "${#w}" -le 40 ] && ok="$ok${ok:+,}$w" ;; esac
  done
  [ -n "$ok" ] || return 0
  m="$ROOT/shared/scripts/impact-core.sh"
  while IFS= read -r f; do
    grep -Iq . "$f" 2>/dev/null || continue
    "$m" --topic-hits "$ok" "$f" | while IFS="$(printf '\t')" read -r n _; do printf '%s:%s\n' "${f#"$ROOT"/}" "$n"; done
  done < <(find "$@" -type f 2>/dev/null)
}

t "the word check also catches a word inside a name (user_<word>, <Word>Service, plurals), over both plugins and shared/ (one matcher)"
IDENT_DIRS="$ROOT/plugins/asdlc $ROOT/plugins/ovo $ROOT/shared"
assert_contains "$IDENT_DIRS" "$ROOT/shared" "shared/ is in the pass"
assert_contains "$IDENT_DIRS" "$ROOT/plugins/ovo" "Ovo is in the pass"
assert_contains "$IDENT_DIRS" "$ROOT/plugins/asdlc" "asdlc is in the pass"
IT="$(mktemp -d)"; SANDBOXES+=("$IT")
printf 'let user_voucher = 1\n' > "$IT/a.txt"; printf 'new VoucherService()\n' > "$IT/b.txt"; printf 'prevoucher voucherx\n' > "$IT/c.txt"; printf 'vouchers\n' > "$IT/d.txt"
mkdir -p "$IT/shared"; printf 'x_voucher_y\n' > "$IT/shared/f.txt"
printf 'user_voucher\n' > "$IT/e.bin"; printf '\0\0\0' >> "$IT/e.bin"
IR="$(ROOT="$ROOT" ident_hits voucher "$IT" | LC_ALL=C sort | tr '\n' ' ')"
assert_contains "$IR" "a.txt:1" "user_voucher"; assert_contains "$IR" "b.txt:1" "VoucherService"; assert_contains "$IR" "d.txt:1" "a plural"
assert_contains "$IR" "shared/f.txt:1" "a file under a shared/ directory is read"
assert_not_contains "$IR" "c.txt" "a longer word is no hit"; assert_not_contains "$IR" "e.bin" "a binary file is skipped"
assert_eq "$(ident_hits "v0ucher,x,two words" "$IT")" "" "a word the matcher cannot take is left to the whole-word check"
if [ -n "${ASDLC_HYGIENE_WORDS:-}" ]; then
  assert_eq "$(ident_hits "$ASDLC_HYGIENE_WORDS" $IDENT_DIRS)" "" "project-specific words inside names"
fi

t "the part-splitting awk lives in impact-core.sh only (asdlc's suite checks the list)"
assert_eq "$(grep -rlE 'function (isup|parts|hit)\(' "$ROOT/plugins" "$ROOT/shared" | sed "s|^$ROOT/||")" "shared/scripts/impact-core.sh" "one matcher"

finish
