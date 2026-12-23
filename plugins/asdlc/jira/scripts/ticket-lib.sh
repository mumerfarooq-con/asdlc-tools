# shellcheck shell=bash
# Ticket templates and the section parser (M4b). Sourced by the ticket check; not meant to be run
# on its own. It sets no shell options and reads no config: the caller loads the config and
# TEMPLATE_BUG_TYPES (default "Bug") is read from the environment as the caller left it.
# Offline: no network call. Written for bash 3.2 and jq 1.6 to 1.8.
#
# Functions:
#   ticket_template_for <issue type>      prints "bug" when the type equals one of TEMPLATE_BUG_TYPES
#                                         (comma list, trimmed, case-insensitive), else "feature"
#   ticket_kind_of <issue.json>           prints bug|feature for the issue's type (ticket_template_for of
#                                         .fields.issuetype.name); returns 2 when the file is not JSON
#   ticket_template_file <bug|feature>    prints the template to use: .asdlc/ticket-templates/<t>.md
#                                         in the project when it is a regular file and not a symlink
#                                         (a symlink is ignored with a warning), else the shipped one
#   ticket_spec <bug|feature>             prints {canon, required, either} (JSON) from the one list of sections
#   ticket_template_ok <file> <bug|feature>   0 when every canonical heading of <t> is in <file>;
#                                         otherwise prints the first missing name on stderr, returns 2
#   ticket_template_validate <file> <bug|feature>
#                                         ticket_template_ok, with the reason printed on STDOUT instead of
#                                         stderr, control characters removed and cut to 200 characters
#                                         (one line a caller can put in its own message); returns 2 when bad
#   ticket_parse <issue.json> <template.md> <out.json> [wiki|md]
#                                         the 4th argument is the description's markup: wiki for a
#                                         REST read (Jira wiki markup), md for an MCP read (Markdown).
#                                         Omitted, it is detected: wiki when any line is "h1." to "h6.",
#                                         else md.
#                                         parses .fields.description by the template's headings and
#                                         writes (atomically):
#     {v:1, template, nonstring, sections:[{name, canonical|null, known, empty, body}],
#      missing:[canonical names, in template order], not_sure,
#      guesses:{reporters_guess:{written_by, confidence}|null, suggested_approach:{...}|null}}
#      (the first section of each kind; null when the ticket has none; values outside the fixed
#      vocabulary are "unknown" and never echoed)
#   Returns 0, 2 (unreadable input, or <out> is a symlink) or 1 (jq failed). Ticket text is only
#   in .sections[].body and in the name of an unknown section: the caller keeps the file under
#   plans/<KEY>/ or a temp dir and never prints it.
#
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
#
# The parsing contract:
#   - Lines: "\r" dropped. The text kept in .body is otherwise exactly as written. Heading, hint,
#     empty and Written-by/Confidence checks read a cleaned copy: Markdown backslash escapes undone,
#     wiki \[ \] and \- undone. In Markdown, "\# x" is text, not a heading.
#   - A heading depends on the markup. Wiki: only "h1." to "h6." lines ("#", "##", "*" and "-" are
#     list items there, so "1. step" typed in Jira comes back as "# step"). Markdown: "#" to "######"
#     then a space. In both, a line that is only bold text counts as a heading only when it names a
#     known section; set TICKET_BOLD_HEADINGS=0 to turn that off (it is on by default). A colon after
#     the closing markers is allowed ("**Goal**:", "*Goal*:"). An escaped bold line stays text.
#   - Code blocks hold text only: between Markdown ``` or ~~~ fences (a closing fence is the same
#     character and at least as long; an unclosed one runs to the end) and between wiki {code} or
#     {noformat} lines, no line is a heading.
#   - Heading match ignores case, punctuation, trailing "(...)" groups, the words required, optional
#     and "not binding", and a leading number ("1. Goal", "2) Goal"); "What's" equals "What is".
#   - A heading that is a leading part of a template heading up to its first comma matches it
#     ("What changes" for "What changes, per user type"); the section is reported under the full name.
#   - Text before the first heading is "Preamble"; an unknown heading starts a section of its own.
#   - A section is empty when every non-blank line is a hint of the template's same section, a
#     placeholder-only line, a table row with empty cells after the first, or n/a, tbd, none, -.
#   - "Not sure" as the only content of "Must still work" is an answer: filled, not_sure true.
#   - A null description is empty; a description that is neither string nor null (rich text)
#     sets nonstring and reads as empty.
#   - Required: bug = What's wrong, What should happen, How to reproduce, Must still work.
#     Feature = Goal, Must still work, and one of "What changes, per user type" or "Examples"
#     (reported as one name, "What changes, per user type / Examples"). Both rules are the R and E
#     flags of TICKET_SECTIONS_BUG and TICKET_SECTIONS_FEATURE below.

ASDLC_TICKET_TEMPLATES="$(cd "$(dirname "${BASH_SOURCE[0]}")/../templates/tickets" && pwd)"

# The one list of sections. One line per section, "name|flag", in template order:
#   R  required: it is reported missing when absent or empty
#   E  one of the E lines of the same kind is required (either-or); reported as one name joined by " / "
#   -  kept by an override template, not required
# The names are the shipped templates' headings. Everything else reads this list: the headings an
# override template must keep, the parser's missing list, the jq arguments (ticket_spec) and
# test-ticket-sections.sh, which pins the shipped templates to it. A heading is matched the way the
# parser reads it (case, punctuation and What's = What is are ignored), not by spelling.
TICKET_SECTIONS_BUG="What's wrong|R
What should happen|R
How to reproduce|R
Who is affected|-
Must still work|R
Reporter's guess|-
Visual reference|-"
TICKET_SECTIONS_FEATURE="Goal|R
Who depends on this|-
What changes, per user type|E
Examples|E
Must still work|R
Out of scope|-
Open questions|-
Suggested approach|-
Visual reference|-"

# jq definitions shared by the parser and the template check. No single quotes in here.
TICKET_JQ_DEFS='
def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
def isin($a): . as $x | any($a[]; . == $x);
def fix(f): . as $x | ($x | f) as $y | if $y == $x then $x else ($y | fix(f)) end;
def nn: ascii_downcase | gsub("[^a-z0-9]+"; " ") | trim;
def cname: fix(trim | sub("\\s*:\\s*$"; "") | sub("\\s*\\([^()]*\\)$"; ""));
def hn: trim | sub("^[0-9]+[.)]\\s+"; "") | cname | nn | (" " + . + " " | gsub(" what s "; " what is ") | trim)
        | fix(sub(" (required|optional|not binding)$"; ""));
def lines: (. // "") | gsub("\r"; "") | split("\n");
def unesc($s): if $s == "md" then gsub("\\\\(?<c>[!-/:-@\\[-`{-~])"; .c)
               else gsub("\\\\(?<c>[\\[\\]-])"; .c) end;
def blanklines: until(length == 0 or ((.[0] | trim) != ""); .[1:])
                | until(length == 0 or ((.[-1] | trim) != ""); .[:-1]);
def hline($known; $bold; $src):
  trim as $l
  | if $src == "md" and ($l | test("^#{1,6}\\s+\\S")) then
      ($l | sub("^#+\\s+"; "") | sub("\\s+#+$"; "") | trim | unesc($src))
    elif $src == "wiki" and ($l | test("^h[1-6]\\.\\s+\\S"; "i")) then ($l | sub("^h[1-6]\\.\\s+"; ""; "i") | trim | unesc($src))
    elif $bold and ($l | test("^(\\*\\*[^*]+\\*\\*|\\*[^*]+\\*)\\s*:?$")) then
      ($l | sub("^\\*+"; "") | sub("\\*+\\s*:?$"; "") | trim | unesc($src)) as $t
      | if ($t | hn | isin($known)) then $t else null end
    else null end;
# A code block (a Markdown ``` or ~~~ fence; wiki {code} or {noformat}) holds text only: a line in it is
# never a heading. fence_start gives the block a line opens (null if none); fence_ends says whether a
# line closes the open block. An unclosed block runs to the end of the text.
def fence_start($src):
  trim as $l
  | if $src == "md" then
      ([$l | capture("^(?<f>`{3,}|~{3,})(?<r>.*)$")][0]) as $c
      | if $c != null and (($c.f[0:1] == "~") or ($c.r | contains("`") | not)) then {k: "md", ch: $c.f[0:1], n: ($c.f | length)} else null end
    else
      ([$l | capture("^\\{(?<t>code|noformat)(:[^}]*)?\\}(?<r>.*)$"; "i")][0]) as $c
      | if $c != null and ($c.r | ascii_downcase | contains("{" + ($c.t | ascii_downcase) + "}") | not) then {k: "wiki", t: ($c.t | ascii_downcase)} else null end
    end;
def fence_ends($st):
  trim as $l
  | if $st.k == "md" then ($l | test("^" + $st.ch + "{" + ($st.n | tostring) + ",}\\s*$"))
    else ($l | ascii_downcase | contains("{" + $st.t + "}")) end;
def sections($known; $bold; $src):
  lines as $ls
  | (reduce $ls[] as $l ({s: [{h: null, lines: []}], f: null};
      .f as $f
      | if $f != null then
          .s[-1].lines += [$l] | (if ($l | fence_ends($f)) then .f = null else . end)
        else
          ($l | fence_start($src)) as $o
          | if $o != null then .s[-1].lines += [$l] | .f = $o
            else ($l | hline($known; $bold; $src)) as $h
              | if $h != null then .s += [{h: $h, lines: []}] else .s[-1].lines += [$l] end
            end
        end)) | .s;
def hnormline: sub("^\\s*([-*#]+|[0-9]+\\.)\\s+"; "") | gsub("<[^>]*>"; " ") | nn;
def trow: trim | if test("^\\|") and (test("^\\|\\|") | not) then
    (split("|")[1:] | if length > 0 and ((.[-1] | trim) == "") then .[:-1] else . end) as $c
    | ($c[1:] | all(.[]; (. | trim) == ""))
  else false end;
def ishint($hints): . as $l | ($l | hnormline) as $n
  | ($l | trow) or $n == "" or ($n | isin(["n a", "na", "tbd", "none"])) or ($n | isin($hints));

# The template read as a model: its headings (canonical name, normalised name, lines) and, by
# normalised heading name, the canonical name and the hint lines (the template text under it).
def tmpl_model($tmpl):
  ($tmpl | sections([]; false; "md") | map(select(.h != null))
    | map({canon: (.h | cname), n: (.h | hn), lines: (.lines | map(unesc("md")))})) as $ts
  | (reduce $ts[] as $t ({}; ($t.canon | sub(",.*$"; "") | hn) as $a
        | if ($t.canon | contains(",")) and $a != "" and ($ts | map(.n) | isin([$a]) | not) and (has($a) | not) then .[$a] = $t.n else . end)) as $alias
  | {ts: $ts,
     alias: $alias,
     known: (($ts | map(.n)) + ($alias | keys)),
     hints: (reduce $ts[] as $t ({}; .[$t.n] += [$t.lines[] | select((. | trim) != "") | hnormline | select(. != "")])),
     canon: (reduce $ts[] as $t ({}; if has($t.n) then . else .[$t.n] = $t.canon end))};

# The ticket description split into sections: [{h, n, name, canonical, known, empty, body, cbody, bl, hs}].
# body is the raw text; cbody and bl are the cleaned copy that detection reads.
def parse_sections($desc; $m; $bold; $src):
  $desc | sections($m.known; $bold; $src)
  | map(
      (.lines | blanklines) as $rl
      | ($rl | map(unesc($src))) as $bl
      | (if .h == null then null else (.h | hn) as $n0 | ($m.alias[$n0] // $n0) end) as $n
      | ($n != null and ($n | isin($m.known))) as $k
      | (if $n == null then [] else ($m.hints[$n] // []) end) as $hs
      | {name: (if .h == null then "Preamble" elif $k then $m.canon[$n] else (.h | sub("^[*_]+"; "") | sub("[*_]+$"; "") | trim) end),
         canonical: (if $k then $m.canon[$n] else null end),
         known: ($k or .h == null),
         n: $n,
         empty: ($bl | all(.[]; ((. | trim) == "") or ishint($hs))),
         body: ($rl | join("\n")),
         cbody: ($bl | join("\n")),
         bl: $bl, hs: $hs})
  | map(select(.n != null or .cbody != ""));

def sec_present($secs; $n): any($secs[]; .n == $n and (.empty | not));

# "Not sure" as the only content of "Must still work" is an answer.
def not_sure($secs):
  $secs | map(select(.n == "must still work")
    | .hs as $h | [.bl[] | select((. | trim) != "") | select(ishint($h) | not)]
    | length > 0 and all(.[]; hnormline == "not sure")) | any;

def gv($b; $k; $vals): ([$b | scan($k + "\\s*:\\s*([^|\\n]*)"; "i")][0][0] // "") | nn | if isin($vals) then . else "unknown" end;
# Written by / Confidence of the first section whose normalised name is $n, or null.
def parse_guess($secs; $n):
  ([$secs[] | select(.n == $n)] | .[0]) as $g
  | if $g == null then null else
      ($g.cbody | gsub("[*_]"; "")) as $b
      | {written_by: gv($b; "written by"; ["human", "ai"]), confidence: gv($b; "confidence"; ["low", "medium", "high"])}
    end;

# The required sections that are absent or empty: canonical names in template order; the either-or
# pair is reported once, as its names joined by " / ".
def compute_missing($secs; $m; $spec):
  ($spec.either | join(" / ")) as $combo
  | ($spec.either | map(hn)) as $either
  | ($spec.required | map(hn)) as $reqs
  | reduce $m.ts[] as $t ([];
      if ($t.n | isin($reqs)) then (if sec_present($secs; $t.n) then . else . + [$t.canon] end)
      elif ($t.n | isin($either)) then
        (if any($either[]; sec_present($secs; .)) or any(.[]; . == $combo) then . else . + [$combo] end)
      else . end);
'

# The parser proper. Input (--arg/--rawfile/--argjson): tmpl, kind, spec (ticket_spec), bold, src, desc, nonstring.
TICKET_JQ_PARSE='
tmpl_model($tmpl) as $m
| parse_sections($desc; $m; $bold; $src) as $secs
| {v: 1, template: $kind, nonstring: $nonstring,
   sections: ($secs | map({name, canonical, known, empty, body})),
   missing: compute_missing($secs; $m; $spec), not_sure: not_sure($secs),
   guesses: {reporters_guess: parse_guess($secs; "reporter s guess"), suggested_approach: parse_guess($secs; "suggested approach")}}
'

ticket_spec() {  # <bug|feature> -> {canon:[...], required:[...], either:[...]} from the one list
  local rows
  case "$1" in bug) rows="$TICKET_SECTIONS_BUG" ;; feature) rows="$TICKET_SECTIONS_FEATURE" ;; *) echo "ticket template: unknown template '$1'" >&2; return 2 ;; esac
  printf '%s\n' "$rows" | jq -Rn '[inputs | split("|") | {n: .[0], f: .[1]}]
    | {canon: map(.n), required: map(select(.f == "R") | .n), either: map(select(.f == "E") | .n)}'
}

ticket_template_for() {  # <issue type> -> bug | feature
  local want t list item
  want="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; want="${want#"${want%%[![:space:]]*}"}"; want="${want%"${want##*[![:space:]]}"}"
  list="${TEMPLATE_BUG_TYPES-Bug},"
  while [ -n "$list" ]; do
    item="${list%%,*}"; list="${list#*,}"
    item="$(printf '%s' "$item" | tr '[:upper:]' '[:lower:]')"
    item="${item#"${item%%[![:space:]]*}"}"; item="${item%"${item##*[![:space:]]}"}"
    if [ -n "$item" ] && [ "$item" = "$want" ]; then echo bug; return 0; fi
  done
  echo feature
}

ticket_kind_of() {  # <issue.json> -> bug | feature
  local type
  type="$(jq -r '.fields.issuetype.name // "" | if type == "string" then . else "" end' "$1" 2>/dev/null)" || return 2
  ticket_template_for "$type"
}

ticket_template_file() {  # <bug|feature>
  case "$1" in bug|feature) ;; *) echo "ticket template: unknown template '$1'" >&2; return 2 ;; esac
  local top ov
  top="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  ov="$top/.asdlc/ticket-templates/$1.md"
  if [ -L "$ov" ] || [ -L "$top/.asdlc/ticket-templates" ] || [ -L "$top/.asdlc" ]; then
    echo "warn: ignoring the symlinked ticket template $ov; using the shipped one" >&2
  elif [ -f "$ov" ]; then
    printf '%s\n' "$ov"; return 0
  fi
  printf '%s\n' "$ASDLC_TICKET_TEMPLATES/$1.md"
}

ticket_template_ok() {  # <file> <bug|feature>
  local spec miss
  spec="$(ticket_spec "$2")" || return 2
  [ -f "$1" ] && [ ! -L "$1" ] || { echo "ticket template: $1 is not a regular file" >&2; return 2; }
  miss="$(jq -rn --rawfile tmpl "$1" --argjson spec "$spec" \
    "$TICKET_JQ_DEFS"'
    ($tmpl | sections([]; false; "md") | map(select(.h != null) | .h | hn)) as $have
    | $spec.canon | map(select((. | hn | isin($have)) | not)) | .[0] // empty' 2>/dev/null)" || { echo "ticket template: cannot read $1" >&2; return 2; }
  if [ -n "$miss" ]; then echo "ticket template: $1 has no \"$miss\" heading" >&2; return 2; fi
  return 0
}

ticket_template_validate() {  # <file> <bug|feature>: the reason on stdout, on one line
  local err
  err="$(ticket_template_ok "$1" "$2" 2>&1)" && return 0
  printf '%s\n' "$err" | tr -d '\000-\037' | cut -c1-200
  return 2
}

ticket_parse() {  # <issue.json> <template.md> <out.json>
  local issue="$1" tmpl="$2" out="$3" src="${4:-}" kind spec bold tmp ns
  [ -f "$issue" ] && [ -f "$tmpl" ] || { echo "ticket_parse: unreadable input" >&2; return 2; }
  [ ! -L "$out" ] || { echo "ticket_parse: refusing a symbolic link at $out" >&2; return 2; }
  case "$src" in
    wiki|md) ;;
    "") if jq -e '.fields.description | type == "string" and test("(^|\n)\\s*h[1-6]\\.\\s"; "i")' "$issue" >/dev/null 2>&1; then src=wiki; else src=md; fi ;;
    *) echo "ticket_parse: unknown markup '$src' (wiki or md)" >&2; return 2 ;;
  esac
  kind="$(ticket_kind_of "$issue")" || { echo "ticket_parse: $issue is not valid JSON" >&2; return 2; }
  spec="$(ticket_spec "$kind")" || return 2
  bold=true; [ "${TICKET_BOLD_HEADINGS:-1}" != 0 ] || bold=false
  ns="$(jq -r '.fields.description | if . == null or type == "string" then "false" else "true" end' "$issue")" || return 2
  tmp="$(mktemp "$(dirname "$out")/.ticket-parse.XXXXXX")" || return 1
  if jq -n --rawfile tmpl "$tmpl" --arg kind "$kind" --argjson spec "$spec" --arg src "$src" --argjson bold "$bold" --argjson nonstring "$ns" \
        --slurpfile issue "$issue" \
        "$TICKET_JQ_DEFS"'($issue[0].fields.description | if type == "string" then . else "" end) as $desc | '"$TICKET_JQ_PARSE" > "$tmp" 2>/dev/null; then
    mv "$tmp" "$out" || { rm -f "$tmp"; return 1; }
  else
    rm -f "$tmp"; echo "ticket_parse: could not parse $issue" >&2; return 1
  fi
}

# --- the state file (D-2, D-B11): plans/<KEY>/ticket-check.json ------------------------------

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
