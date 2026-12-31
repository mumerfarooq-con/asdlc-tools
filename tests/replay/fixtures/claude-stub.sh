#!/usr/bin/env bash
# A stand-in for the `claude` CLI, used by tests/replay/test-replay-run.sh. It never calls a model or the network.
# It records its arguments, environment, directory and stdin under $STUB_DIR, writes the report layouts the real commands write
# (a review's plans/pr-review-<id>.md with lens files, or .ovo/impact/<x>/impact.md) from the file $STUB_REPORT, and prints the
# JSON that `claude -p --output-format json` prints. $STUB_MODE picks a behaviour: ok (default), nojson, noreport, nocost,
# hang, hangkid (a child process that outlives a plain kill), hangterm (ignores TERM), dirty (stray files of several kinds), config
# (plants a program in the clone's git config), plant (plants what git reads under .git), symlinkplans, crash (no JSON, exit 3),
# iserr (an error result with no turn, exit 1).
# The tool gives claude a clean environment, so the test passes STUB_DIR, STUB_MODE and STUB_REPORT in a file beside the stub.
[ ! -f "$(dirname "$0")/stub.env" ] || . "$(dirname "$0")/stub.env"
D="${STUB_DIR:?STUB_DIR is not set}"
mkdir -p "$D"
n=$(($(find "$D" -name 'argv.*' | wc -l) + 1))
echo "stub claude invoked" >> "$D/marker"
printf '%s\n' "$@" > "$D/argv.$n"; env > "$D/env.$n"; pwd -P > "$D/cwd.$n"; printf 'stdin bytes: %s\n' "$(cat | wc -c | tr -d ' ')" > "$D/stdin.$n"
prompt="$2"; mode="${STUB_MODE:-ok}"
[ "$mode" != hang ] || exec sleep 30
if [ "$mode" = hangkid ]; then sleep 30 & echo $! > "$D/kid.pid"; wait; fi
if [ "$mode" = hangterm ]; then trap '' TERM; sleep 30 & echo $! > "$D/kid.pid"; wait; sleep 30; fi
[ "$mode" != crash ] || { echo "stub: login required" >&2; exit 3; }
[ "$mode" != iserr ] || { echo '{"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":0,"total_cost_usd":0}'; exit 1; }
id="$(printf '%s' "$prompt" | sed -n 's/.*--id \(rr-[0-9a-f]*\).*/\1/p')"
body() { if [ -n "${STUB_REPORT-}" ]; then cat "$STUB_REPORT"; else echo "- MAJOR: src/x.txt:4 off by one"; fi; }
if [ "$mode" != noreport ]; then
  case "$prompt" in
    /ovo:impact*) mkdir -p .ovo/impact/20260101-x1; body > .ovo/impact/20260101-x1/impact.md ;;
    *) mkdir -p "plans/$id"; body > "plans/pr-review-$id.md"; echo "- MINOR: lens" > "plans/pr-review-$id-lens1.md"; echo lens > "plans/$id/lens-a.md" ;;
  esac
fi
if [ "$mode" = dirty ]; then
  echo stray > stray.txt; mkdir -p plans; echo x > "plans/pr-review-$id.bak"; echo x > plans/other.md
  echo hidden.log > .gitignore; echo x > hidden.log; echo hidden2.log >> .git/info/exclude 2>/dev/null || { mkdir -p .git/info; echo hidden2.log >> .git/info/exclude; }; echo x > hidden2.log
fi
if [ "$mode" = symlinkplans ]; then rm -rf plans; mkdir -p "$D/elsewhere"; body > "$D/elsewhere/pr-review-$id.md"; ln -s "$D/elsewhere" plans; fi
if [ "$mode" = plant ]; then
  mkdir -p .git/hooks .git/info .git/objects/info; printf '#!/bin/sh\n: > "%s/hook-ran"\n' "$D" > .git/hooks/post-checkout; chmod +x .git/hooks/post-checkout
  echo "/nonexistent/objects" > .git/objects/info/alternates; echo "* diff=evil" > .git/info/attributes; printf '[core]\n\tfsmonitor = true\n' > .git/config.worktree
  printf '[diff "evil"]\n\ttextconv = touch %s/textconv-ran\n' "$D" >> .git/config
fi
if [ "$mode" = config ]; then printf '[core]\n\tfsmonitor = touch %s/planted-ran\n' "$D" >> .git/config; fi
case "$mode" in
  nojson) echo "this is not json" ;;
  nocost) echo '{"type":"result","subtype":"success","is_error":false,"num_turns":3,"modelUsage":{"stub-model":{}}}' ;;
  *) echo '{"type":"result","subtype":"success","is_error":false,"num_turns":4,"total_cost_usd":0.42,"modelUsage":{"stub-model":{},"stub-helper":{}}}' ;;
esac
