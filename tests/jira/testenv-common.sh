# shellcheck shell=bash
# Shared setup for the test-test-env-*.sh files (scripts/test-env.sh, plan-state.sh claims). Sourced
# after helpers.sh. Synthetic sessions only, as in test-claims.sh: every call sets its own CLAUDE_PID
# and CLAUDE_CODE_SESSION_ID. Session A is the test shell ($$); session B is a "holder" process (a cat
# blocked on a FIFO, killed by the trap); a dead PID is one the kernel never hands out. The port
# probe is a stub (ASDLC_PORT_PROBE) that reads the busy ports from a file: no listener, no network.
# Both seams need the test opt-in ASDLC_TEST_FIXTURE_CHECK=1 since 1.16.0 (the probe gate, and D6:
# CLAUDE_PID is trusted only as an ancestor or a claude process, and B's holder is neither), so it is
# exported for every file; the cases that test the gates unset it. Every path is under a mktemp dir
# of the file's own, so the files run side by side.
TE="$SHARED/test-env.sh"; PS="$SHARED/plan-state.sh"; SETUP="$S/jira-setup.sh"
# Run the scripts under the bash running this test, so a /bin/bash (3.2) run covers them too.
te_() { "$BASH" "$TE" "$@"; }
ps_() { "$BASH" "$PS" "$@"; }

HOLDERS=()
te_test_cleanup() {
  local p
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done
  for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do wait "$p" 2>/dev/null; done
  cleanup
}
trap te_test_cleanup EXIT

SID_A="aaaa1111-test-session-a"; SID_B="bbbb2222-test-session-b"
export CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A"
unset ASDLC_SESSION_COMM ASDLC_PORT_PROBE

# Outside every sandbox repo: the probe stub, its busy list and its call log, FIFO, link targets.
TOOLS="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$TOOLS")
mkfifo "$TOOLS/hold"
new_holder() { cat "$TOOLS/hold" >/dev/null 2>&1 & HOLDERS+=($!); HOLDER=$!; }
new_holder; PID_B="$HOLDER"
DEAD="$(dead_pid)"   # helpers.sh: a PID the kernel never hands out
cat > "$TOOLS/probe" <<'EOF'
#!/bin/sh
# A port is in use when it is listed in busy. Every call is logged. The port race (1.15.0): when
# the file race holds "<owner file> <port>" and this call asks about <port>, the port is appended
# to that owner record (another build recording it at the same moment), once.
d="$(dirname "$0")"
echo "$1" >> "$d/probe.log"
if [ -f "$d/race" ]; then
  read -r f p < "$d/race"
  if [ "$p" = "$1" ]; then rm -f "$d/race"; printf 'port: %s\n' "$p" >> "$f"; fi
fi
grep -qx "$1" "$d/busy" 2>/dev/null
EOF
chmod +x "$TOOLS/probe"; : > "$TOOLS/busy"
export ASDLC_PORT_PROBE="$TOOLS/probe" ASDLC_TEST_FIXTURE_CHECK=1

as_a() { CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID="$SID_A" "$@"; }
as_b() { CLAUDE_PID="$PID_B" CLAUDE_CODE_SESSION_ID="$SID_B" "$@"; }

body() { printf '# %s: plan\n\n## Changes\n### Task 1\n1. do it\n' "$1"; }
mk() { body "$1" > "plans/$1.plan.md"; ps_ stamp "plans/$1.plan.md" >/dev/null; }
rec() { awk -v k="$2:" '$1 == k {sub(/^[^:]*: /, ""); print; exit}' "plans/$1/.run.lock/owner"; }
rec_set() {  # <ID> <key> <value>
  K="$2:" V="$3" awk '$1 == ENVIRON["K"] {print ENVIRON["K"] " " ENVIRON["V"]; next} {print}' \
    "plans/$1/.run.lock/owner" > "$TOOLS/rec.tmp" && mv "$TOOLS/rec.tmp" "plans/$1/.run.lock/owner"
}
rec_add() { printf '%s\n' "$2" >> "plans/$1/.run.lock/owner"; }   # <ID> <line>
rec_del() {  # <ID> <key>: drop a key, e.g. key and tree, to get a 1.14 record
  K="$2:" awk '$1 != ENVIRON["K"]' "plans/$1/.run.lock/owner" > "$TOOLS/rec.tmp" && mv "$TOOLS/rec.tmp" "plans/$1/.run.lock/owner"
}
rec_drop_ports() { grep -v 'port' "plans/$1/.run.lock/owner" > "$TOOLS/rec.tmp"; mv "$TOOLS/rec.tmp" "plans/$1/.run.lock/owner"; }
hport() { echo $((8100 + $(printf '%s' "$1" | cksum | awk '{print $1}') % 800)); }   # the start port
nextp() { echo $((8100 + ($1 - 8100 + 1) % 800)); }
rec_save() { cp "plans/$1/.run.lock/owner" "$TOOLS/$1.owner.saved"; }      # <ID>
rec_restore() { cp "$TOOLS/$1.owner.saved" "plans/$1/.run.lock/owner"; }  # <ID>
# Another machine: both the machine id and the host name differ (D5 judges by machine id when both
# sides have one of the same kind, else by host name), so the claim is other-host on any reader. A
# record with no machine_h line gains one (1.16.0: the hashed id; the raw machine is no longer written).
rec_other_host() {  # <ID>
  rec_set "$1" host other-host.example
  if grep -q '^machine_h: ' "plans/$1/.run.lock/owner"; then rec_set "$1" machine_h 0123456789abcdef0123456789abcdef
  else rec_add "$1" "machine_h: 0123456789abcdef0123456789abcdef"; fi
}
ENVF=".asdlc/test.env"
excl_count() { grep -cx '.asdlc/test.env' "$1" 2>/dev/null || true; }
excl_count_tmp() { grep -cxF '.asdlc/.test.env.tmp.*' "$1" 2>/dev/null || true; }
mode_of() { ls -l "$1" | cut -c1-10; }
chk() { ( . "$S/lib.sh"; asdlc_test_env_check "$1" ); }
