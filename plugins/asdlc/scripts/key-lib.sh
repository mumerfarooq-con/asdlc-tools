# shellcheck shell=bash
# Four small checks shared by the learn libraries and the trap scripts: a ticket key, a review id, a plain file, a hash.
# Sourced, never run; it sets no shell option and no trap, prints nothing and has no side effect beyond
# defining the functions below. A second sourcing does nothing. bash 3.2 safe. It sources
# jira/scripts/review-lib.sh (asdlc_plain_walk) when that is not loaded yet. lib.sh and learn-lib.sh
# source it; it is its own file because both need these checks and neither may source the other.
# The key rule: ASDLC_KEY_RE below is the one string; the bash copies use it, the jq, awk and edit-guard
# copies stay literal (comment at each) because a jq program, an awk program or a hook that sources nothing
# cannot depend on it. tests/jira/test-key-rule.sh runs fixed samples over every copy and greps where the
# literal may appear. asdlc_is_key (lib.sh) has no 64-byte cap; asdlc_is_key64 has. Do not swap one for another.
# The review id rule: ASDLC_REVIEW_ID_RE below is the one string; asdlc_is_review_id is its check, and review-traps.sh and
# review-brief.sh use it. review-pr.md keeps the literal (a prompt sources nothing); the tests compare it with this string.
#
#   asdlc_is_key64 <s>      status 0 for a ticket key: [A-Z][A-Z0-9_]*-[0-9]+, at most 64 bytes, byte rules (LC_ALL=C)
#   asdlc_is_review_id <s>  status 0 for a review id: ASDLC_REVIEW_ID_RE, 1 to 64 bytes of [A-Za-z0-9._-], the first a letter or digit
#   asdlc_plain_file <path> status 0 for a regular file (not a link) with no symlink and no '', '.', '..' part on the way
#   asdlc_hex_of <h>        prints the 64 lower-case hex of <h> or sha256:<h>; status 1 otherwise
#   asdlc_key__die          the die function of asdlc_plain_file's walk: it exits the walk's subshell with 1
#
# Exit codes: the library never exits on its own. The one literal exit 1 is in asdlc_key__die, which only
# ever runs in the subshell of asdlc_plain_file's walk (it makes that subshell fail, so the walk fails
# closed). Statuses: the four checks return 0 or 1.
# The one key rule (ERE, no anchors, no group, no '|' and no backslash: review-brief.sh wraps it in its own
# group and reads BASH_REMATCH[1]). Assigned on every sourcing, never from the environment. The bash copies
# (asdlc_is_key, asdlc_is_key64, learn__causes_ok, plan-lib.sh, review-brief.sh) build their pattern from it.
# The jq, awk and edit-guard copies stay literal, each with a comment naming this file.
ASDLC_KEY_RE='[A-Z][A-Z0-9_]*-[0-9]+'
# The one review id rule (ERE, no anchors, no group). Assigned on every sourcing, never from the environment.
ASDLC_REVIEW_ID_RE='[A-Za-z0-9][A-Za-z0-9._-]{0,63}'
if declare -F asdlc_is_key64 >/dev/null 2>&1; then return 0; fi
if ! declare -F asdlc_plain_walk >/dev/null 2>&1; then
  _kl="${BASH_SOURCE[0]%/*}"; [ "$_kl" != "${BASH_SOURCE[0]}" ] || _kl=.
  . "$_kl/../jira/scripts/review-lib.sh"   # asdlc_plain_walk
  unset _kl
fi
asdlc_key__die() { exit 1; }   # only ever runs in the subshell of asdlc_plain_file's walk
asdlc_is_key64() { local LC_ALL=C re="^${ASDLC_KEY_RE}\$"; [[ ${1-} =~ $re ]] && [ ${#1} -le 64 ]; }
asdlc_is_review_id() { local LC_ALL=C re="^${ASDLC_REVIEW_ID_RE}\$"; [[ ${1-} =~ $re ]]; }
asdlc_plain_file() { ( asdlc_plain_walk "$1" asdlc_key__die ) >/dev/null 2>&1 && [ -f "$1" ] && [ ! -L "$1" ]; }
asdlc_hex_of() {
  local h="${1#sha256:}"
  [[ $h =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$h"
}
