#!/usr/bin/env bash
# Run every replay-tool test (tools/replay). Offline: needs bash, git and jq only.
# Usage: tests/replay/run.sh [-j N] [--changed] [name-substring]
# The runner is tests/jira/run.sh's (its header says what each option does), pointed at this directory.
here="$(cd "$(dirname "$0")" && pwd -P)" || exit 1
exec bash "$here/../jira/run.sh" --suite "$here" "$@"
