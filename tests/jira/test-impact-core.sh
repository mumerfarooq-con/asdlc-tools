#!/usr/bin/env bash
# impact-scan.sh over the shared core (asdlc 1.7.2): the core is a link into shared/, .ovo is
# skipped at the root like plans/, and every secret glob in the core keeps its file out.
. "$(dirname "$0")/helpers.sh"
SCAN="$SHARED/impact-scan.sh"
export ASDLC_IMPACT_NOW="2000-01-01T00:00:00Z"
RGDIR=""; if [ -n "$(type -P rg 2>/dev/null)" ]; then RGDIR=found; fi

t "the core is a link into shared/, and prints its one glob list"
L="$ROOT/plugins/asdlc/scripts/impact-core.sh"
[ -L "$L" ] && ok || nok "plugins/asdlc/scripts/impact-core.sh is not a link"
assert_eq "$(readlink "$L")" "../../../shared/scripts/impact-core.sh" "link target"
G="$("$L" --secret-globs)"
assert_contains "$G" ".env*" "globs"; assert_eq "$(printf '%s\n' "$G" | wc -l | tr -d ' ')" "17" "17 globs"
run "$L"; assert_eq "$CODE" "2" "the core without its flags"; assert_contains "$ERR" "usage: impact-core.sh" "usage"

for mode in grep rg; do
  if [ "$mode" = rg ] && [ -z "$RGDIR" ]; then echo "  note: no rg binary on PATH; rg checks skipped"; continue; fi
  scan() { if [ "$mode" = grep ]; then ASDLC_IMPACT_NO_RG=1 run "$SCAN" "$@"; else run "$SCAN" "$@"; fi; }

  t "$mode: .ovo is skipped at the root, like plans/ (a named 1.7.2 change); a nested .ovo is searched"
  sandbox; mkdir -p plans/PROJ-1 .ovo/impact/x src/.ovo
  printf 'access\n' > plans/PROJ-1/terms.txt
  printf 'access in an ovo report\n' > .ovo/impact/x/hits.md
  printf 'access nested\n' > src/.ovo/n.py
  printf 'access real\n' > src/a.py
  scan PROJ-1
  assert_eq "$CODE" "0" "exit"
  M="$(cat plans/PROJ-1/impact.md)"
  assert_not_contains "$M" "- .ovo/" "root .ovo skipped"
  assert_contains "$M" "- src/.ovo/n.py:1: access nested" "nested .ovo found"
  assert_contains "$M" "- src/a.py:1: access real" "real code found"

  t "$mode: every secret glob keeps its file out"
  sandbox; mkdir -p plans/PROJ-1 deploy/keys .envs/prod
  printf 'API_SECRET\n' > plans/PROJ-1/terms.txt
  for f in .env .env.local deploy/a.pem deploy/a.key a.p12 a.pfx a.jks a.keystore deploy/keys/id_rsa id_dsa \
           id_ecdsa id_ed25519.pub .netrc .npmrc .pypirc .git-credentials .pgpass prod.tfvars .envs/prod/x; do
    printf 'API_SECRET=abc\n' > "$f"
  done
  printf 'use API_SECRET here\n' > src.py
  scan PROJ-1
  assert_eq "$CODE" "0" "exit"
  M="$(cat plans/PROJ-1/impact.md)"
  assert_contains "$M" "(1 hits)" "only the normal file"
  assert_not_contains "$M" "API_SECRET=abc" "no secret value quoted"
done

# --topic-hits: the one topic matcher (identifier parts, case-insensitive). Prints "<line>\t<word>"
# and nothing else; read-only.
th() { run "$L" --topic-hits "$@"; }
t "topic-hits: whole words, identifier parts, plurals and case all match"
sandbox
printf '%s\n' 'let user_voucher = 1' 'VoucherService()' 'vouchers' 'voucher-id' 'VOUCHER' 'x.voucher.y' > hits.txt
th voucher hits.txt
assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "$(printf '1\tvoucher\n2\tvoucher\n3\tvoucher\n4\tvoucher\n5\tvoucher\n6\tvoucher')" "every shape hits, one line each"
assert_eq "$ERR" "" "stderr"
t "topic-hits: a topic inside a longer word is no hit"
printf '%s\n' 'prevoucher' 'voucherx' 'vouche' 'a voucher_ b' > miss.txt
th voucher miss.txt
assert_eq "$OUT" "$(printf '4\tvoucher')" "only the last line (a word with a separator) hits"
t "topic-hits: acronyms, digits and multi-part words"
printf '%s\n' 'getPII(x)' 'OAuthClient' 'oauth_client' 'OAuth2' 'HTTPAuth' 'a_b' > parts.txt
th pii,oauth parts.txt; assert_eq "$OUT" "$(printf '1\tpii\n2\toauth\n3\toauth\n4\toauth')" "getPII hits pii; OAuthClient and oauth_client hit oauth; OAuth2 hits oauth"
th auth parts.txt; assert_eq "$OUT" "$(printf '2\tauth\n4\tauth\n5\tauth')" "OAuthClient, OAuth2 and HTTPAuth hit auth (a capital run splits before its last capital); oauth_client does not"
t "topic-hits: the first word in list order, topics given with spaces and in any case"
printf 'payment and voucher\n' > two.txt
th "Voucher, payment" two.txt; assert_eq "$OUT" "$(printf '1\tVoucher')" "first in list order, as given"
t "topic-hits: NUL, non-UTF-8, CRLF and an empty file"
printf 'a\0voucher\nb\377 user_voucher\r\nplain\n' > odd.txt
th voucher odd.txt; assert_eq "$CODE" "0" "exit"; assert_eq "$OUT" "$(printf '1\tvoucher\n2\tvoucher')" "NUL and CRLF lines"
: > empty.txt; th voucher empty.txt; assert_eq "$CODE" "0" "empty: exit"; assert_eq "$OUT" "" "empty: no output"
t "topic-hits: a line's text is never printed"
printf 'user_voucher FAKE-TOKEN-0000-not-real\n' > secret.txt
th voucher secret.txt; assert_not_contains "$OUT$ERR" "FAKE-TOKEN" "no line text"
t "topic-hits: bad usage, a bad word, a missing or symlinked file are exit 2 with nothing on stdout"
ln -s hits.txt link.txt
for args in "voucher" "voucher hits.txt extra" "v0ucher hits.txt" "two\ words hits.txt" "a hits.txt" "voucher missing.txt" "voucher link.txt" "voucher ." ",, hits.txt" "x_y hits.txt"; do
  eval "th $args"; assert_eq "$CODE" "2" "exit for: $args"; assert_eq "$OUT" "" "stdout for: $args"
done
th "" hits.txt; assert_eq "$CODE" "2" "an empty list"


# --topic-hits-all: the same matcher, one "<line>\t<word>" for every word a line names, in list
# order. --topic-hits above stays first-word-only (its "first word in list order" check pins it).
tha() { run "$L" --topic-hits-all "$@"; }
t "topic-hits-all: every word a line names, in list order"
tha "Voucher, payment" two.txt; assert_eq "$CODE" "0" "exit"
assert_eq "$OUT" "$(printf '1\tVoucher\n1\tpayment')" "two lines, list order, the word as given"
assert_eq "$ERR" "" "stderr"
tha "payment,voucher" two.txt; assert_eq "$OUT" "$(printf '1\tpayment\n1\tvoucher')" "the list order, not the text order"
printf '%s\n' 'none here' 'payment_voucher' 'voucher only' > three.txt
tha "payment,voucher,refund" three.txt; assert_eq "$OUT" "$(printf '2\tpayment\n2\tvoucher\n3\tvoucher')" "line order, then list order; a line with no word prints nothing"
t "topic-hits-all: same shapes as topic-hits"
tha voucher hits.txt; assert_eq "$OUT" "$(printf '1\tvoucher\n2\tvoucher\n3\tvoucher\n4\tvoucher\n5\tvoucher\n6\tvoucher')" "every shape hits"
tha voucher miss.txt; assert_eq "$OUT" "$(printf '4\tvoucher')" "a topic inside a longer word is no hit"
tha pii,oauth parts.txt; assert_eq "$OUT" "$(printf '1\tpii\n2\toauth\n3\toauth\n4\toauth')" "acronyms, digits and multi-part words"
tha auth parts.txt; assert_eq "$OUT" "$(printf '2\tauth\n4\tauth\n5\tauth')" "a capital run splits before its last capital"
tha voucher odd.txt; assert_eq "$OUT" "$(printf '1\tvoucher\n2\tvoucher')" "NUL and CRLF lines"
tha voucher empty.txt; assert_eq "$CODE" "0" "empty: exit"; assert_eq "$OUT" "" "empty: no output"
t "topic-hits-all: a line's text is never printed"
printf 'user_voucher payment FAKE-TOKEN-0000-not-real\n' > secret2.txt
tha voucher,payment secret2.txt; assert_eq "$OUT" "$(printf '1\tvoucher\n1\tpayment')" "the words only"
assert_not_contains "$OUT$ERR" "FAKE-TOKEN" "no line text"
t "topic-hits-all: bad usage, a bad word, a missing or symlinked file are exit 2, nothing on stdout"
for args in "voucher" "voucher hits.txt extra" "v0ucher hits.txt" "two\ words hits.txt" "a hits.txt" "voucher missing.txt" "voucher link.txt" "voucher ." ",, hits.txt" "x_y hits.txt" "voucher,b4d hits.txt"; do
  eval "tha $args"; assert_eq "$CODE" "2" "exit for: $args"; assert_eq "$OUT" "" "stdout for: $args"
done
tha "" hits.txt; assert_eq "$CODE" "2" "an empty list"
tha voucher link.txt; assert_contains "$ERR" "--topic-hits-all: link.txt is not a regular file" "the message names the flag"
th voucher link.txt; assert_contains "$ERR" "--topic-hits: link.txt is not a regular file" "--topic-hits keeps its message"

finish
