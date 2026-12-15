#!/usr/bin/env bash
# Smoke tests for compare_spec_methods.sh. Feeds wanted-method lists via stdin
# and asserts the script's section counts. Exits non-zero on failure.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/compare_spec_methods.sh"
SPEC="$DIR/fixtures/methods_sample.json"   # serves eth_blockNumber, eth_getBalance

fail() { echo "FAIL: $1" >&2; exit 1; }

sec() {  # $1=OUT  $2=section regex -> count of non-empty rows
  echo "$1" | awk -v h="$2" 'index($0,h)==1{f=1;next} /^=== /{f=0} f && NF' | wc -l
}

# Case 1: exact match — PRESENT=2, MISSING=0, EXTRA=0
OUT=$(printf 'eth_blockNumber\neth_getBalance\n' | "$SCRIPT" "$SPEC" -)
echo "$OUT" | grep -q "^=== PRESENT" || fail "good: no PRESENT section"
[ "$(sec "$OUT" '=== PRESENT')" -eq 2 ]        || fail "good: PRESENT != 2"
[ "$(sec "$OUT" '=== MISSING')" -eq 0 ]        || fail "good: MISSING != 0"
[ "$(sec "$OUT" '=== EXTRA IN SPEC')" -eq 0 ]  || fail "good: EXTRA != 0"
echo "good: OK"

# Case 2: list has an unknown method + omits one spec method
#   wanted = {eth_blockNumber, eth_notARealMethod}
#   -> PRESENT=1, MISSING=1 (eth_notARealMethod), EXTRA=1 (eth_getBalance)
OUT=$(printf 'eth_blockNumber\neth_notARealMethod\n' | "$SCRIPT" "$SPEC" -)
[ "$(sec "$OUT" '=== PRESENT')" -eq 1 ]        || fail "diff: PRESENT != 1"
[ "$(sec "$OUT" '=== MISSING')" -eq 1 ]        || fail "diff: MISSING != 1"
[ "$(sec "$OUT" '=== EXTRA IN SPEC')" -eq 1 ]  || fail "diff: EXTRA != 1"
echo "$OUT" | awk 'index($0,"=== EXTRA IN SPEC")==1{f=1;next} /^=== /{f=0} f && NF' \
  | grep -q $'^jsonrpc\teth_getBalance\tTESTMETHODS$' || fail "diff: EXTRA row lacks interface/source columns"
echo "diff: OK"

# Case 3: comments and blank lines in the wanted list are ignored
OUT=$(printf '# header comment\n\neth_blockNumber  # inline\neth_getBalance\n' | "$SCRIPT" "$SPEC" -)
[ "$(sec "$OUT" '=== PRESENT')" -eq 2 ]        || fail "comments: PRESENT != 2"
[ "$(sec "$OUT" '=== MISSING')" -eq 0 ]        || fail "comments: MISSING != 0"
echo "comments: OK"

# Case 4: wanted list as a file argument, and the EXIT trap cleans the script's
# temp file. A private TMPDIR makes the leak check hermetic.
TDIR=$(mktemp -d "${TMPDIR:-/tmp}/cmp_methods_test.XXXXXX")
printf 'eth_blockNumber\neth_getBalance\n' > "$TDIR/wanted.txt"
OUT=$(TMPDIR="$TDIR" "$SCRIPT" "$SPEC" "$TDIR/wanted.txt")
[ "$(sec "$OUT" '=== PRESENT')" -eq 2 ]        || fail "file-arg: PRESENT != 2"
[ "$(sec "$OUT" '=== MISSING')" -eq 0 ]        || fail "file-arg: MISSING != 0"
[ "$(find "$TDIR" -name 'spec_methods_wanted.*' | wc -l)" -eq 0 ] \
                                               || fail "file-arg: temp file leaked"
rm -rf "$TDIR"
echo "file-arg: OK"

# --drift: what the spec SERVES, REST keyed by HTTP method + normalized path.
# DRIFTCHILD imports DRIFTPARENT, disables the parent's m_send, and serves
# /seed as POST with its GET entry disabled.
CHILD="$DIR/fixtures/methods_drift_child.json"
row() {  # $1=OUT  $2=section  -> that section's non-empty rows
  echo "$1" | awk -v h="$2" 'index($0,h)==1{f=1;next} /^=== /{f=0} f && NF'
}

# Case 5: verbs and placeholders normalize; disabled entries are not served
OUT=$(printf 'm_read\nget /items/{id}\nPOST /seed\nGET /new/{x}/\n' | "$SCRIPT" --drift "$CHILD" -)
[ "$(sec "$OUT" '=== PRESENT')" -eq 3 ]          || fail "drift: PRESENT != 3"
row "$OUT" '=== PRESENT' | grep -q $'^rest\tGET /items/{}\tDRIFTPARENT$' || fail "drift: parent REST path not PRESENT"
row "$OUT" '=== PRESENT' | grep -q $'^rest\tPOST /seed\tDRIFTCHILD$'    || fail "drift: POST /seed not PRESENT"
[ "$(row "$OUT" '=== MISSING')" = "GET /new/{}" ] || fail "drift: MISSING is not exactly 'GET /new/{}'"
[ "$(row "$OUT" '=== EXTRA IN SPEC')" = $'rest\tGET /old\tDRIFTCHILD' ] || fail "drift: EXTRA is not exactly GET /old"
[ "$(sec "$OUT" '=== DISABLED IN SPEC')" -eq 2 ] || fail "drift: DISABLED != 2"
row "$OUT" '=== DISABLED IN SPEC' | grep -q $'^jsonrpc\tm_send\tDRIFTCHILD$' || fail "drift: the child's override of m_send is not DISABLED"
row "$OUT" '=== DISABLED IN SPEC' | grep -q $'^rest\tGET /seed\tDRIFTCHILD$'  || fail "drift: GET /seed is not DISABLED"
echo "drift: OK"

# Case 6: a wanted method the spec disables is MISSING, and says where it is disabled
OUT=$(printf 'm_send\n' | "$SCRIPT" --drift "$CHILD" -)
[ "$(row "$OUT" '=== MISSING')" = $'m_send\tdisabled-in:DRIFTCHILD' ] || fail "drift-disabled: MISSING lacks disabled-in"
[ "$(sec "$OUT" '=== PRESENT')" -eq 0 ]          || fail "drift-disabled: PRESENT != 0"
echo "drift-disabled: OK"

# Case 7: without --drift the name-only diff is unchanged: it ignores enabled
# and the HTTP method, so the overridden m_send still counts as PRESENT
OUT=$(printf 'm_send\n/seed\n' | "$SCRIPT" "$CHILD" -)
[ "$(sec "$OUT" '=== PRESENT')" -eq 2 ]          || fail "default: PRESENT != 2"
[ "$(sec "$OUT" '=== DISABLED IN SPEC')" -eq 0 ] || fail "default: has a DISABLED section"
echo "default-unchanged: OK"

# --drift reads the EXPANDED spec. Every fixture below expands the same way in
# smart-router's staticspec.ExpandedSpec, which served_apis.jq mirrors.
FX="$DIR/fixtures"

# Case 8: a child's empty collection with "enabled": false switches off what a
# parent serves in it (DOGE over BTC's REST), and an importer of that child gets
# the collection still off (MAG-5931). The parent's jsonrpc stays served.
for f in methods_drift_collection_off methods_drift_collection_off_child; do
  OUT=$(printf 'GET /items/{id}\nm_read\n' | "$SCRIPT" --drift "$FX/$f.json" -)
  [ "$(row "$OUT" '=== MISSING')" = $'GET /items/{}\tdisabled-in:DRIFTCOLLOFF' ] \
    || fail "collection-off ($f): MISSING is not exactly the switched-off REST path"
  [ "$(row "$OUT" '=== PRESENT')" = $'jsonrpc\tm_read\tDRIFTPARENT' ] \
    || fail "collection-off ($f): the parent's jsonrpc is not PRESENT"
done
echo "collection-off: OK"

# Case 9: inheritance_apis copies a disabled template collection's apis into an
# enabled collection (SOLANA, STRK, AVAX): t_read is served, t_off stays off, and
# t_bare, which leaves "enabled" out, is off as in the router.
OUT=$(printf 't_read\n' | "$SCRIPT" --drift "$FX/methods_drift_template.json" -)
[ "$(row "$OUT" '=== PRESENT')" = $'jsonrpc\tt_read\tDRIFTTEMPLATE' ] || fail "inheritance: t_read is not PRESENT"
[ "$(row "$OUT" '=== DISABLED IN SPEC')" = $'jsonrpc\tt_bare\tDRIFTTEMPLATE\njsonrpc\tt_off\tDRIFTTEMPLATE' ] \
  || fail "inheritance: DISABLED is not exactly t_bare and t_off"
echo "inheritance-apis: OK"

# Case 10: two parents disagree. An enabled parent entry wins over a disabled
# one whatever the import order (DRIFTALT, which disables m_read, comes first).
OUT=$(printf 'm_read\n' | "$SCRIPT" --drift "$FX/methods_drift_diamond.json" -)
[ "$(row "$OUT" '=== PRESENT')" = $'jsonrpc\tm_read\tDRIFTPARENT' ] || fail "diamond: m_read is not PRESENT from DRIFTPARENT"
[ "$(sec "$OUT" '=== MISSING')" -eq 0 ]          || fail "diamond: MISSING != 0"
echo "diamond: OK"

echo "ALL TESTS PASSED"
