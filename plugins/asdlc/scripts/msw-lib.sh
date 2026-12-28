# shellcheck shell=bash
# The must-still-work table and its check (sourced, never run): shared by must-still-work.sh (init, check,
# files) and by run-state.sh stage, which refuses to stage without a passing check, so there is one copy of
# every rule. The sourcing script sources plan-lib.sh and claim-lib.sh first and sets the global "plan" (the
# plan file path, from the main checkout). It sets no shell options.
# Exit codes: a sourced library with no literal exit code; each function returns a status, described at it.
#
# The table, plans/<ID>/must-still-work.md (<ID> = the plan's file name without .plan.md), written by init:
#   <!-- asdlc must-still-work v1 | plan <ID> | slice <k>/<n> | items sha256:<hex> -->
#   | # | Item | Test | Result |
#   |---|---|---|---|
#   | MSW-1 | <item, byte-exact> | <test MSW-1> | <result MSW-1> |
#   | EX-1 | <example, byte-exact> | <test EX-1> | <result EX-1> |
# One row per item (msw_items in plan-lib.sh): MSW-<n> for each "Must still work" item of the approved part, and
# EX-<n> for each "Example:" bullet of "## Tests", but only when this is the plan's last slice (or the plan has
# no slices), or when init was given --all-slices (the header then reads "slice all/<n>"). The hex is the sha256
# of the item lines ("<id><TAB><text>" and a newline each). The Item cell is the plan's text with "|" written
# as "\|" (nothing else changes: a carriage return is dropped, and NUL, \001 and \034 become a space). The
# tester replaces the two hint cells of a row and nothing else.
#
# What the check decides (msw_check), per row:
#   Test cell    "manual: <steps>" (at least 10 bytes of steps), or one or more "<path>::<name>" joined by "; ".
#                <path>: relative, [A-Za-z0-9._/@+-], no ".." or "." segment, no leading "-" or "/", a regular file that
#                is not a symbolic link (nor reached through one) inside the build tree: the tree the plan's
#                build claim records (test-env.sh's "tree"), else the repository root. <name>, after the last
#                "::": 3 to 200 bytes, no control character or backtick, the identifier that a definition line of that file
#                defines: after "def ", "func " (and a Go receiver), "fn ", "function ", "void " or "sub ", the name
#                as a whole identifier; or after test, it, specify, scenario or describe, then "(" or a space and a
#                quote, the quoted text is exactly the name. The line's first non-blank characters are not a comment
#                marker (#, //, /*, *, --, ;), and the keyword is not inside a string literal. A name in a comment,
#                a string or a parameter list does not count. The path also is not one "run-state.sh stage" refuses
#                (no "." segment; not under plans/, prds/, .asdlc/, .git/, .worktrees/; no .env* name, any case).
#   Result cell  pass or fail (needs at least one reference, all valid) or manual (needs a manual: cell).
#                An empty cell, the row's own hint, or "none" is unfilled.
#   no test      the Test cell is empty, a hint, "none", an invalid reference, a manual: cell that is too short,
#                or does not agree with the Result (a reference with manual, a manual: cell with pass or fail);
#                an unfilled Result is no test too.
#   failing      valid references and Result fail.
#   bad row      the row is missing, repeated, has not four cells, has an Item cell that is not the plan's text
#                (byte for byte), or an unknown Result word; also the literal ids "header" (the header comment or
#                the two header lines are not what init would write now for this plan and slice) and "extra" (a
#                line that is not a row of the table).
#   examples     on the last slice (or with all): the plan has fewer "Example:" lines than the ticket lists
#                examples (plan_ticket_examples).
# Everything printed is an id, a count or a fixed word, never a cell or a plan line.

MSW_MAX_ITEMS=50

msw_refuse() { echo "must-still-work: $*" >&2; }

# msw_prepare <all: 0|1>: reads the plan and sets MSW_ID, MSW_TABLE (plans/<ID>/must-still-work.md), MSW_SL
# ("<k>/<n>", or "all/<n>"), MSW_ITEMS (the items the table holds, one "<id><TAB><text>" line each),
# MSW_NM, MSW_NE (their counts of MSW and EX), MSW_EXALL (EX items in the plan, whatever the slice), MSW_LAST
# (1 when examples are part of the table) and MSW_H1 (the header comment). Returns 0, or 2 with a line on
# stderr: not a regular, non-symlink *.plan.md with a header block, a slice it cannot place, no Must still work
# items (MSW_ZERO=1 then), or more than MSW_MAX_ITEMS items.
msw_prepare() {
  local all="$1" all_items hex
  MSW_ZERO=0
  has_eol "$plan" && { msw_refuse "the plan path holds a newline"; return 2; }
  case "$plan" in *.plan.md) ;; *) msw_refuse "a plan path ends .plan.md"; return 2 ;; esac
  [ -f "$plan" ] && [ ! -L "$plan" ] || { msw_refuse "no such plan, or it is a symbolic link: $plan"; return 2; }
  has_block "$plan" || { msw_refuse "no header block in $plan"; return 2; }
  MSW_ID="$(basename "$plan" .plan.md)"
  re_ok "$MSW_ID" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || { msw_refuse "the plan id must match [A-Za-z0-9][A-Za-z0-9._-]*"; return 2; }
  MSW_TABLE="${plan%.plan.md}/must-still-work.md"
  slice_info || { msw_refuse "cannot tell which slice this is (see above)"; return 2; }
  MSW_LAST=0
  if [ "$all" = 1 ]; then MSW_LAST=1; MSW_SL="all/$SL_N"
  else
    MSW_SL="$SL_CUR/$SL_N"
    if [ "$SL_CUR" -eq "$SL_N" ]; then MSW_LAST=1; fi
  fi
  all_items="$(export LC_ALL=C; body_of "$plan" | approved_part | msw_items)"
  MSW_EXALL="$(printf '%s\n' "$all_items" | grep -c '^EX-' || true)"
  if [ "$MSW_LAST" -eq 1 ]; then MSW_ITEMS="$all_items"
  else MSW_ITEMS="$(printf '%s\n' "$all_items" | grep -v '^EX-' || true)"; fi
  MSW_NM="$(printf '%s\n' "$MSW_ITEMS" | grep -c '^MSW-' || true)"
  MSW_NE="$(printf '%s\n' "$MSW_ITEMS" | grep -c '^EX-' || true)"
  if [ "$MSW_NM" -eq 0 ]; then MSW_ZERO=1; msw_refuse "no Must still work items in $plan"; return 2; fi
  if [ $((MSW_NM + MSW_NE)) -gt "$MSW_MAX_ITEMS" ]; then
    msw_refuse "$((MSW_NM + MSW_NE)) items in $plan: at most $MSW_MAX_ITEMS (split the plan)"; return 2
  fi
  hex="$(printf '%s\n' "$MSW_ITEMS" | sha)"
  MSW_H1="<!-- asdlc must-still-work v1 | plan $MSW_ID | slice $MSW_SL | items sha256:$hex -->"
  return 0
}

# msw_tree: sets MSW_TREE, the tree the plan's build claim records (this session's own claim only, as
# test-env.sh reads it), else the repository root. Returns 2 when the recorded tree is gone.
msw_tree() {
  MSW_TREE=""
  if claim_paths; then
    HAVE_ME=0; if claim_me; then HAVE_ME=1; fi
    claim_state
    case "$CL_STATE" in mine|resumable) MSW_TREE="$CL_TREE" ;; esac
  fi
  if [ -n "$MSW_TREE" ]; then
    [ -d "$MSW_TREE" ] || { msw_refuse "the tree the build claim records does not exist: $MSW_TREE"; return 2; }
  else
    MSW_TREE="$(git rev-parse --show-toplevel 2>/dev/null)" || MSW_TREE="$(pwd -P)"
  fi
  return 0
}

# msw_defined <file> <name>: 0 when a definition line of the file defines the name (see the header).
msw_defined() {
  tr '\000' ' ' < "$1" | NAME="$2" LC_ALL=C awk '
    function idc(c) { return (c ~ /^[A-Za-z0-9_]$/) }
    function blank(c) { return (c == " " || c == "\t") }
    function skipb(s) { sub(/^[ \t]+/, "", s); return s }
    # in_str(s, pos): 1 when position pos of s is inside a string literal (quotes opened before it)
    function in_str(s, pos,    i, c, q) {
      q = ""
      for (i = 1; i < pos; i++) {
        c = substr(s, i, 1)
        if (q != "") { if (c == "\\") i++; else if (c == q) q = "" }
        else if (c == "\"" || c == "\047" || c == "`") q = c
      }
      return (q != "")
    }
    # starts_name(r): r begins with the name as a whole identifier
    function starts_name(r) {
      if (substr(r, 1, ln) != nm) return 0
      if (idc(lc_) && idc(substr(r, ln + 1, 1))) return 0
      return 1
    }
    function try_def(k,    p, q, r, c) {
      p = 1
      while ((q = index(substr($0, p), k)) > 0) {
        q += p - 1
        c = (q > 1) ? substr($0, q - 1, 1) : ""
        if (!idc(c) && blank(substr($0, q + length(k), 1)) && !in_str($0, q)) {
          r = skipb(substr($0, q + length(k)))
          if (k == "func" && substr(r, 1, 1) == "(") { sub(/^\([^)]*\)/, "", r); r = skipb(r) }
          if (starts_name(r)) return 1
        }
        p = q + 1
      }
      return 0
    }
    function try_q(k,    p, q, r, c, qc) {
      p = 1
      while ((q = index(substr($0, p), k)) > 0) {
        q += p - 1
        c = (q > 1) ? substr($0, q - 1, 1) : ""
        c2 = substr($0, q + length(k), 1)
        if (!idc(c) && (c2 == "(" || blank(c2)) && !in_str($0, q)) {
          r = skipb(substr($0, q + length(k)))
          if (substr(r, 1, 1) == "(") r = skipb(substr(r, 2))
          qc = substr(r, 1, 1)
          if (qc == "\"" || qc == "\047" || qc == "`") {
            r = substr(r, 2)
            if (substr(r, 1, ln) == nm && substr(r, ln + 1, 1) == qc) return 1
          }
        }
        p = q + 1
      }
      return 0
    }
    BEGIN {
      nm = ENVIRON["NAME"]; ln = length(nm); lc_ = substr(nm, ln, 1)
      nd = split("def func fn function void sub", D, " "); nq = split("test it specify scenario describe", Q, " ")
    }
    found { next }
    {
      t = skipb($0)
      if (t ~ /^(#|\/\/|\/\*|\*|--|;)/) next
      for (i = 1; i <= nd; i++) if (try_def(D[i])) { found = 1; next }
      for (i = 1; i <= nq; i++) if (try_q(Q[i])) { found = 1; next }
    }
    END { exit (found ? 0 : 1) }'
}

# msw_ref_ok <ref>: 0 when "<path>::<name>" is a valid reference in MSW_TREE (see the header); sets MSW_RP to
# the path.
msw_ref_ok() {
  local ref="$1" p n cur rest seg
  has_eol "$ref" && return 1
  case "$ref" in *::*) ;; *) return 1 ;; esac
  p="${ref%%::*}"; n="${ref##*::}"
  re_ok "$p" '^[A-Za-z0-9._/@+-]+$' || return 1
  case "$p" in -*|/*|*/) return 1 ;; esac
  case "/$p/" in */../*|*/./*|*//*) return 1 ;; esac
  # the paths "run-state.sh stage" refuses (stage_path_ok): check and stage must agree
  case "$(printf '%s' "${p%%/*}" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in plans|prds|.asdlc|.git|.worktrees) return 1 ;; esac
  case "$(printf '%s' "${p##*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in .env*) return 1 ;; esac
  re_ok "$n" '^[^[:cntrl:]`]{3,200}$' || return 1
  cur="$MSW_TREE"; rest="$p"
  while [ -n "$rest" ]; do
    seg="${rest%%/*}"
    if [ "$seg" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
    cur="$cur/$seg"
    [ ! -L "$cur" ] || return 1
  done
  [ -f "$cur" ] || return 1
  msw_defined "$cur" "$n" || return 1
  MSW_RP="$p"
  return 0
}

# msw_class <id> <test cell> <result cell>: sets MSW_CLS to tested, manual, notest, failing or bad.
msw_class() {
  local id="$1" t="$2" r="$3" steps ref rest sl
  MSW_CLS=notest
  case "$r" in
    pass|fail|manual) ;;
    ""|"<result $id>"|none) return 0 ;;
    *) MSW_CLS=bad; return 0 ;;
  esac
  case "$t" in ""|"<test $id>"|none) return 0 ;; esac
  case "$t" in
    "manual:"*)
      [ "$r" = manual ] || return 0
      steps="${t#manual:}"; steps="${steps#"${steps%%[![:space:]]*}"}"
      sl="$(printf '%s' "$steps" | LC_ALL=C wc -c | tr -d ' ')"
      [ "$sl" -ge 10 ] || return 0
      MSW_CLS=manual; return 0 ;;
  esac
  [ "$r" != manual ] || return 0
  rest="$t"
  while :; do
    case "$rest" in *"; "*) ref="${rest%%; *}"; rest="${rest#*; }" ;; *) ref="$rest"; rest="" ;; esac
    msw_ref_ok "$ref" || return 0
    [ -n "$rest" ] || break
  done
  if [ "$r" = pass ]; then MSW_CLS=tested; else MSW_CLS=failing; fi
  return 0
}

# msw_rows: the table on stdin against MSW_ITEMS (a file, $1); prints "H<FS>ok|bad", then one
# "R<FS>id<FS>ok|bad<FS>test<FS>result" per expected item in order, then "X<FS>extra" when the table has a line that is not a row of an
# expected item. <FS> is \034. Cells are trimmed; an Item cell must be the plan's text with "|" as "\|", with
# one space on each side.
msw_rows() {
  MSW_H1="$MSW_H1" LC_ALL=C awk '
    function trim(s) { gsub(/^[ \t]+/, "", s); gsub(/[ \t]+$/, "", s); return s }
    function rep(s, from, to,   out, p) {
      out = ""
      while ((p = index(s, from)) > 0) { out = out substr(s, 1, p - 1) to; s = substr(s, p + length(from)) }
      return out s
    }
    FNR == NR { p = index($0, "\t"); id = substr($0, 1, p - 1); ENC[id] = rep(substr($0, p + 1), "|", "\\|"); ORD[++n] = id; next }
    {
      tl++
      if (tl == 1) { H = ($0 == ENVIRON["MSW_H1"]); next }
      if (tl == 2) { if ($0 != "| # | Item | Test | Result |") H = 0; next }
      if (tl == 3) { if ($0 != "|---|---|---|---|") H = 0; next }
      if (trim($0) == "") next
      if ($0 !~ /^\|/) { extra = 1; next }
      s = $0; gsub(/\\\|/, "\001", s); sub(/\|[ \t]*$/, "", s)
      nf = split(s, C, "|")
      id = trim(C[2])
      if (!(id in ENC)) { extra = 1; next }
      seen[id]++
      if (nf != 5) { badrow[id] = 1; next }
      if (rep(C[3], "\001", "\\|") != " " ENC[id] " ") { badrow[id] = 1; next }
      T[id] = rep(trim(C[4]), "\001", "|"); R[id] = trim(C[5])
    }
    END {
      print "H\034" ((tl >= 3 && H) ? "ok" : "bad")
      for (i = 1; i <= n; i++) {
        id = ORD[i]
        print "R\034" id "\034" ((seen[id] == 1 && !badrow[id]) ? "ok" : "bad") "\034" T[id] "\034" R[id]
      }
      if (extra) print "X\034extra"
    }' "$1" -
}

# msw_idlist <ids, space separated>: "a,b,c", at most 20 ids, then ",+<n>".
msw_idlist() {
  printf '%s\n' "$1" | awk '{ for (i = 1; i <= NF; i++) { if (i <= 20) o = o (i > 1 ? "," : "") $i } if (NF > 20) o = o ",+" (NF - 20); print o }'
}

# msw_table_read <all>: runs msw_rows on the table into MSW_ROWS (empty when the table is absent). Returns 2 for a
# symbolic link or a table that is not a regular file.
msw_table_read() {
  local itf
  MSW_ROWS=""
  [ ! -L "$MSW_TABLE" ] && { [ ! -e "$MSW_TABLE" ] || [ -f "$MSW_TABLE" ]; } || { msw_refuse "$MSW_TABLE is a symbolic link or not a regular file"; return 2; }
  [ -e "$MSW_TABLE" ] || return 0
  [ ! -L "$(dirname "$MSW_TABLE")" ] || { msw_refuse "$(dirname "$MSW_TABLE") is a symbolic link"; return 2; }
  itf="$(mktemp "${TMPDIR:-/tmp}/msw-items.XXXXXX")" || { msw_refuse "cannot make a temporary file"; return 2; }
  printf '%s\n' "$MSW_ITEMS" > "$itf"
  MSW_ROWS="$(tr '\000\001\034' '   ' < "$MSW_TABLE" | tr -d '\r' | msw_rows "$itf")" || { rm -f "$itf"; msw_refuse "cannot read $MSW_TABLE"; return 2; }
  rm -f "$itf"
  return 0
}

# The table's slice mode: 1 when its header comment says "slice all/".
msw_table_all() {
  local first
  [ -f "$MSW_TABLE" ] && [ ! -L "$MSW_TABLE" ] || return 1
  first="$(head -n1 "$MSW_TABLE" | tr -d '\000\r')"
  case "$first" in *" | slice all/"*) return 0 ;; esac
  return 1
}

# msw_check: reads the plan in $plan and its table, prints ONE line on stdout and returns 0 for
#   MSW PASS <n> items: <t> tested, <m> manual
# or 1 for
#   MSW FAIL <k> of <n>: no test <ids>; failing <ids>; bad row <ids>; examples <m> of <x>
# (empty groups left out; at most 20 ids a group, then ",+<n>"; "no table" when plans/<ID>/must-still-work.md is
# absent; "too many items" never happens, msw_prepare refuses it). Returns 2 with a line on stderr, nothing on
# stdout, when it cannot judge: msw_prepare's refusals, a symbolic-link table, a recorded tree that is gone.
msw_check() {
  local all=0 line kind a b c d nt="" fl="" br="" k=0 tested=0 manual=0 n g ex_x="" ex_rc=0 groups=""
  msw_prepare 0 || return 2
  if msw_table_all; then all=1; msw_prepare 1 || return 2; fi
  n=$((MSW_NM + MSW_NE))
  msw_table_read || return 2
  if [ -z "$MSW_ROWS" ]; then
    k=$n; groups="no table"
  else
    msw_tree || return 2
    while IFS=$'\034' read -r kind a b c d; do
      case "$kind" in
        H) if [ "$a" != ok ]; then br="$br header"; k=$((k + 1)); fi ;;
        X) br="$br extra"; k=$((k + 1)) ;;
        R)
          if [ "$b" != ok ]; then br="$br $a"; k=$((k + 1)); continue; fi
          msw_class "$a" "$c" "$d"
          case "$MSW_CLS" in
            tested) tested=$((tested + 1)) ;;
            manual) manual=$((manual + 1)) ;;
            notest) nt="$nt $a"; k=$((k + 1)) ;;
            failing) fl="$fl $a"; k=$((k + 1)) ;;
            bad) br="$br $a"; k=$((k + 1)) ;;
          esac ;;
      esac
    done <<EOF
$MSW_ROWS
EOF
    [ -z "$nt" ] || groups="no test $(msw_idlist "$nt")"
    [ -z "$fl" ] || groups="${groups:+$groups; }failing $(msw_idlist "$fl")"
    [ -z "$br" ] || groups="${groups:+$groups; }bad row $(msw_idlist "$br")"
  fi
  if [ "$MSW_LAST" -eq 1 ]; then
    ex_x="$(plan_ticket_examples)" || ex_rc=$?
    case "$ex_rc" in
      0) if [ "$MSW_EXALL" -lt "$ex_x" ]; then groups="${groups:+$groups; }examples $MSW_EXALL of $ex_x"; fi ;;
      3) ;;
      *) groups="${groups:+$groups; }examples $MSW_EXALL of ?" ;;
    esac
  fi
  if [ -n "$groups" ]; then
    echo "MSW FAIL $k of $n: $groups"
    return 1
  fi
  echo "MSW PASS $n items: $tested tested, $manual manual"
  return 0
}

# msw_files: prints the test paths the table references, each valid as msw_check judges it, one per line,
# sorted, without duplicates, relative to the build tree. Nothing when there is no table. Returns 0, or 2 as
# msw_check does.
msw_files() {
  local kind a b c d rest ref out=""
  msw_prepare 0 || return 2
  if msw_table_all; then msw_prepare 1 || return 2; fi
  msw_table_read || return 2
  [ -n "$MSW_ROWS" ] || return 0
  msw_tree || return 2
  while IFS=$'\034' read -r kind a b c d; do
    [ "$kind" = R ] && [ "$b" = ok ] || continue
    case "$c" in ""|"manual:"*|"<test "*) continue ;; esac
    rest="$c"
    while :; do
      case "$rest" in *"; "*) ref="${rest%%; *}"; rest="${rest#*; }" ;; *) ref="$rest"; rest="" ;; esac
      if msw_ref_ok "$ref"; then out="$out$MSW_RP"$'\n'; fi
      [ -n "$rest" ] || break
    done
  done <<EOF
$MSW_ROWS
EOF
  if [ -n "$out" ]; then printf '%s' "$out" | LC_ALL=C sort -u; fi
  return 0
}
