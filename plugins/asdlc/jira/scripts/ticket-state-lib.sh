# shellcheck shell=bash
# The ticket check's state file, plans/<KEY>/ticket-check.json (M4b). Sourced by ticket-check.sh; not meant to
# be run on its own. It sets no shell options, reads no config and only returns (no exit). It was part of
# ticket-lib.sh (the template parser) until a later groundwork change split the two. Offline; bash 3.2 and jq 1.6 to 1.8.
#
# Functions:
#   tc_state_read <KEY>                   prints plans/<KEY>/ticket-check.json (compact) and returns 0; returns 1
#                                         when it is absent, a symlink, not JSON or not {v:1, key:<KEY>}
#   tc_state_write <KEY> <patch-json>     merges the patch object over the stored state (or the empty state),
#                                         stamps v, key and checked_at, writes atomically (temp file in the same
#                                         directory, then mv); first removes this key's leftover
#                                         .ticket-check.json.tmp.* files (the caller holds the key's claim, so none
#                                         is live, and gc never lists them). Returns 2 for a symlink or a patch
#                                         that is not an object. The state holds ids, keys and canonical section
#                                         names only, never ticket text:
#     {v:1, key, checked_at, mode, template, verdict, missing:[canonical names], not_sure, blockers:[keys],
#      seen_comment_ids:[ids], comment:{tag, id, posted_at}|null, move:{want:"needs-info"|"todo", done}|null}
#   tc_record_move <KEY> <todo|needs-info>   sets move.done to true when the stored move wants that target
#                                         (no state or another target: nothing changes); returns 2 on a symlink

# --- the state file: plans/<KEY>/ticket-check.json ------------------------------

tc_state_read() {  # <KEY>
  local f="plans/$1/ticket-check.json"
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  jq -ce --arg k "$1" 'select(type == "object" and .v == 1 and .key == $k)' "$f" 2>/dev/null
}

tc_state_write() {  # <KEY> <patch-json>
  local key="$1" patch="$2" dir="plans/$1" f old tmp
  f="$dir/ticket-check.json"
  [ ! -L "$dir" ] && [ ! -L "$f" ] || { echo "ticket state: refusing a symbolic link at $f" >&2; return 2; }
  printf '%s' "$patch" | jq -e 'type == "object"' >/dev/null 2>&1 || { echo "ticket state: the patch is not a JSON object" >&2; return 2; }
  mkdir -p "$dir" || return 1
  rm -f "$dir"/.ticket-check.json.tmp.*
  old="$(tc_state_read "$key")" || old='{}'
  tmp="$dir/.ticket-check.json.tmp.$$"
  if jq -n --argjson old "$old" --argjson patch "$patch" --arg key "$key" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
       '{v:1, key:$key, checked_at:$at, mode:null, template:null, verdict:null, missing:[], not_sure:false, blockers:[],
         seen_comment_ids:[], comment:null, move:null} + $old + $patch + {v:1, key:$key, checked_at:$at}' > "$tmp" 2>/dev/null &&
     mv "$tmp" "$f"; then return 0; fi
  rm -f "$tmp"; return 1
}

tc_record_move() {  # <KEY> <todo|needs-info>
  local old
  old="$(tc_state_read "$1")" || return 0
  printf '%s' "$old" | jq -e --arg t "$2" '.move | type == "object" and .want == $t' >/dev/null 2>&1 || return 0
  tc_state_write "$1" "$(printf '%s' "$old" | jq -c --arg t "$2" '{move:{want:$t, done:true}}')"
}
