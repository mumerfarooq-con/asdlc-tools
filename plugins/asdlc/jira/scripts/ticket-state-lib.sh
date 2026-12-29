# shellcheck shell=bash
# The ticket check's state file, plans/<KEY>/ticket-check.json (M4b), and the questions comment built from it.
# Sourced by ticket-check.sh and jira-notify.sh; not meant to be run on its own. It sets no shell options, reads no
# config file (the questions body reads PIPELINE_COMMENT_MARKER from the environment) and only returns (no exit).
# It sources ticket-lib.sh (the section list) when that is not loaded yet. Offline; bash 3.2 and jq 1.6 to 1.8.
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
#     plus, once a needs-info stub was cleared, resume:"answered"|"cleared" (ticket-check.sh: a ticket whose plan was
#     never written is not asked again), cleared again by the next needs-info stub
#   tc_record_move <KEY> <todo|needs-info> [done]   sets move.done to true when the stored move wants that target
#                                         (no state or another target: nothing changes); returns 2 on a symlink.
#                                         The optional third word is the plan's spelling, "done"; it changes nothing
#   tc_record_comment <KEY> <tag> <id|unknown>   stores comment:{tag, id, posted_at}. tag is 8 lowercase hex; id is
#                                         digits or "unknown" (a post whose id was not kept: the tag scan still finds
#                                         it). Returns 2 for a bad tag or id, or a symlink
#
# The questions comment (strict mode). It lives here, not in ticket-lib.sh, because it is built from the
# state file's missing list and records into it; the parser library stays free of state.
#   tc_questions_tag <name>...            prints the first 8 hex of the sha256 of the names sorted (LC_ALL=C), one
#                                         per element, joined by ","; returns 2 with no names
#   tc_questions_adf <KEY>                prints the questions comment as compact ADF JSON, from the state's
#                                         `missing` and `template` only (no ticket text). Needs
#                                         PIPELINE_COMMENT_MARKER (one non-blank line). Returns 1: no readable
#                                         state, or no marker; 2: nothing missing, or a template that is not
#                                         bug|feature. Body: paragraph "<marker> This ticket is missing parts of
#                                         the team's <bug|feature> template. Please add them to the description,
#                                         or answer here:", a bullet list "<Section>: <fixed question>", and a
#                                         last paragraph "asdlc-check: <tag>". No mention, no watcher.
#   tc_find_tag <rawdir> <tag> [<id>]     prints the id of the first fetched comment (rawdir/comments-*.json) with a
#                                         line "asdlc-check: <tag>" (a string body, or an ADF body's paragraphs),
#                                         or nothing. Returns 0 whether or not found; 2 for a bad tag or unreadable
#                                         comment pages. The comment must either start with
#                                         PIPELINE_COMMENT_MARKER (its first non-blank line, as the questions comment does)
#                                         or have the recorded comment id <id> (digits). A blank marker matches no
#                                         comment by marker. ticket-check.sh passes the id of the state's comment only when that
#                                         comment's tag is not the wanted one, so there the id never matches (a lost
#                                         state plus a changed marker can still post the questions twice; the confirm
#                                         gate is what stops it). Remaining trust: a user
#                                         who copies the marker (it is not secret) and the tag line can still make
#                                         the scan find a forged comment, and so suppress the questions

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

tc_record_comment() {  # <KEY> <tag> <id|unknown>
  printf '%s' "$2" | grep -E '^[0-9a-f]{8}$' >/dev/null || { echo "ticket state: a comment tag is 8 hex characters" >&2; return 2; }
  printf '%s' "$3" | grep -E '^([0-9]+|unknown)$' >/dev/null || { echo "ticket state: a comment id is digits or unknown" >&2; return 2; }
  tc_state_write "$1" "$(jq -nc --arg t "$2" --arg i "$3" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{comment:{tag:$t, id:$i, posted_at:$at}}')"
}

# --- the questions comment --------------------------------------------------------

# The one reading of a comment, as jq definitions (no single quotes). Prepend it to a jq program that runs on one
# comment object ({id, body}); seen_ids (ticket-check.sh) and tc_find_tag both use it, so the pipeline's own
# comments and the human ones are told apart by one rule.
#   tc_lines    the lines of the comment body: a string body split on newlines, an ADF body as one line per
#               paragraph (its text nodes joined), anything else none
#   tc_norm     a line without carriage returns and surrounding whitespace
#   tc_tagline  true for a line that is an "asdlc-check:" line (the pipeline's own questions comment)
#   tc_marked($m)  true when the first non-blank line of the comment starts with the marker $m (PIPELINE_COMMENT_MARKER;
#               escaped brackets read as plain ones). A blank marker matches nothing. It is leads() of context-lib.sh,
#               the rule ispipe (jira-context.sh) uses too, so the two cannot disagree
TC_JQ_COMMENT='
def tc_lines: .body | if type == "string" then split("\n")
    elif type == "object" then [.. | objects | select(.type == "paragraph") | [.. | objects | select(.type == "text") | .text | strings] | join("")]
    else [] end;
def tc_norm: gsub("\r"; "") | sub("^\\s+"; "") | sub("\\s+$"; "");
def tc_tagline: tc_norm | startswith("asdlc-check:");
def tc_marked($m): (tc_lines | map(select(tc_norm != "")) | .[0] // "") | leads($m);
'

# The either-or sections' joined name, read from the one section list (TICKET_SECTIONS_FEATURE in ticket-lib.sh).
[ -n "${TICKET_SECTIONS_FEATURE-}" ] || . "$(dirname "${BASH_SOURCE[0]}")/ticket-lib.sh"
[ -n "${JQ_COMMON-}" ] || . "$(dirname "${BASH_SOURCE[0]}")/context-lib.sh"   # leads(), the marker rule
TC_EITHER=""
while IFS='|' read -r _tcn _tcf _tca; do
  if [ "$_tcf" = E ]; then TC_EITHER="${TC_EITHER:+$TC_EITHER / }$_tcn"; fi
done <<EOF2
$TICKET_SECTIONS_FEATURE
EOF2

# One fixed question per required section (and the either-or pair, under its joined name), "name|question". The
# either-or key comes from the section list; test-ticket-check-run.sh pins every key to TICKET_SECTIONS_* so a new
# required section cannot lack a question.
TC_QUESTIONS="What's wrong|what is going wrong, and where do you see it?
What should happen|what should the user see instead?
How to reproduce|which steps, as which user, in which environment?
Must still work|what works today and must not break? \"Not sure\" is a fine answer.
Goal|what problem are we solving, and why?
${TC_EITHER}|either a per-user-type table, or examples of done, including one that must NOT change."

tc_questions_tag() {  # <name>...
  [ "$#" -gt 0 ] || return 2
  printf '%s\n' "$@" | LC_ALL=C sort | awk '{ printf "%s%s", (n++ ? "," : ""), $0 }' \
    | { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; } | cut -c1-8
}

tc_questions_adf() {  # <KEY>
  local st marker="${PIPELINE_COMMENT_MARKER-}" kind
  st="$(tc_state_read "$1")" || return 1
  case "$marker" in ''|*$'\n'*) echo "ticket state: PIPELINE_COMMENT_MARKER must be one non-blank line" >&2; return 1 ;; esac
  [ -n "$(printf '%s' "$marker" | tr -d '[:space:]')" ] || { echo "ticket state: PIPELINE_COMMENT_MARKER must be one non-blank line" >&2; return 1; }
  kind="$(printf '%s' "$st" | jq -r '.template // ""')"
  case "$kind" in bug|feature) ;; *) return 2 ;; esac
  printf '%s' "$st" | jq -e '(.missing | type == "array") and (.missing | length > 0) and all(.missing[]; type == "string")' >/dev/null 2>&1 || return 2
  local names tag
  names=()
  while IFS= read -r n; do names+=("$n"); done < <(printf '%s' "$st" | jq -r '.missing[]')
  tag="$(tc_questions_tag "${names[@]}")" || return 2
  printf '%s' "$st" | jq -c --arg marker "$marker" --arg kind "$kind" --arg tag "$tag" --arg q "$TC_QUESTIONS" '
    ($q | split("\n") | map(index("|") as $i | {key: .[:$i], value: .[$i + 1:]}) | from_entries) as $qs
    | def p($t): {type: "paragraph", content: [{type: "text", text: $t}]};
    {version: 1, type: "doc", content: [
      p($marker + " This ticket is missing parts of the team\u0027s " + $kind + " template. Please add them to the description, or answer here:"),
      {type: "bulletList", content: [.missing[] | {type: "listItem", content: [p(. + ": " + ($qs[.] // "please add this section."))]}]},
      p("asdlc-check: " + $tag)]}'
}

tc_find_tag() {  # <rawdir> <tag> [<recorded comment id>]
  local files=("$1"/comments-*.json) rid=""
  case "${3-}" in ''|*[!0-9]*) ;; *) rid="$3" ;; esac
  printf '%s' "$2" | grep -E '^[0-9a-f]{8}$' >/dev/null || return 2
  [ -e "${files[0]}" ] || return 2
  jq -rs --arg want "asdlc-check: $2" --arg m "${PIPELINE_COMMENT_MARKER-}" --arg rid "$rid" "$JQ_COMMON$TC_JQ_COMMENT"'
    [.[] | (.comments | if type == "array" then .[] else empty end)
     | select((.id | tostring | test("\\A[0-9]+\\z")) and any(tc_lines | .[]; tc_norm == $want)
              and (tc_marked($m) or (.id | tostring) == $rid))
     | .id | tostring] | first // empty' "${files[@]}" 2>/dev/null || return 2
}
