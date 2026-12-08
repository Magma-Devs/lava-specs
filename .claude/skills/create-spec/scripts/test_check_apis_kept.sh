#!/usr/bin/env bash
# Tests for check_apis_kept.sh — the fix pass never deletes an API (MAG-5390). The fixture
# models lava-specs #173: TON's GET /v2 collection lists /shards beside /getShards, and the
# GET /v3 collection has its own /shards, so a key without internal_path would hide the
# deletion. Every case is built from it with jq and differs from it in one way.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_apis_kept.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/check_apis_kept_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

# run <args...> -> sets RC and OUT
run() {
  set +e
  OUT="$(bash "$SCRIPT" "$@" 2>&1)"
  RC=$?
  set -e
}

cat > "$T/base.json" <<'JSON'
{
  "proposal": {
    "specs": [
      {
        "index": "TON",
        "name": "ton mainnet",
        "enabled": true,
        "api_collections": [
          {
            "enabled": true,
            "collection_data": { "api_interface": "rest", "internal_path": "/v2", "type": "GET", "add_on": "" },
            "apis": [
              { "name": "/shards", "compute_units": "10", "enabled": true },
              { "name": "/getShards", "compute_units": "10", "enabled": true }
            ]
          },
          {
            "enabled": true,
            "collection_data": { "api_interface": "rest", "internal_path": "/v3", "type": "GET", "add_on": "" },
            "apis": [ { "name": "/shards", "compute_units": "10", "enabled": true } ]
          },
          {
            "enabled": true,
            "collection_data": { "api_interface": "jsonrpc", "internal_path": "", "type": "POST", "add_on": "archive" },
            "apis": [ { "name": "getBlock", "compute_units": "20", "enabled": true } ]
          }
        ]
      },
      {
        "index": "TONT",
        "name": "ton testnet",
        "enabled": true,
        "imports": [ "TON", "TONBASE" ],
        "api_collections": [
          {
            "enabled": true,
            "collection_data": { "api_interface": "rest", "internal_path": "/v2", "type": "GET", "add_on": "" },
            "apis": [],
            "inheritance_apis": [ { "api_interface": "rest", "internal_path": "/v2", "type": "GET", "add_on": "" } ]
          }
        ]
      }
    ]
  }
}
JSON
V2='.proposal.specs[0].api_collections[0]'

# 1) nothing changed: PASS, and every API is counted
run "$T/base.json" "$T/base.json"
[ "$RC" -eq 0 ] || fail "unchanged: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q "all 4 API(s) kept" || fail "unchanged: want 4 APIs counted ($OUT)"
echo "unchanged: OK"

# 2) lava-specs #173: the fix pass deletes GET /v2 /shards; /v3 keeps its own /shards: FAIL
jq "$V2.apis |= map(select(.name != \"/shards\"))" "$T/base.json" > "$T/deleted.json"
run "$T/base.json" "$T/deleted.json"
[ "$RC" -eq 1 ] || fail "deleted: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF 'api-removed|' || fail "deleted: no api-removed row ($OUT)"
echo "$OUT" | grep -qF '|TON|rest GET /v2 (add_on: none)|API "/shards" is missing' \
  || fail "deleted: the row must name the index, the collection and the API ($OUT)"
echo "$OUT" | grep -qF 'rest GET /v3' && fail "deleted: /v3 still has /shards and must not be reported ($OUT)"
echo "$OUT" | grep -qF 'the whole collection' && fail "deleted: the collection is still there ($OUT)"
echo "deleted: OK"

# 3) the fix pass edits an API's fields and disables another: not this guard's business, PASS
jq "$V2.apis[0].compute_units = \"20\" | $V2.apis[1].enabled = false" "$T/base.json" > "$T/edited.json"
run "$T/base.json" "$T/edited.json"
[ "$RC" -eq 0 ] || fail "edited: exit=$RC want 0 ($OUT)"
echo "edited: OK"

# 4) APIs and collections in another order: PASS
jq '.proposal.specs[0].api_collections |= (reverse | map(.apis |= reverse))' "$T/base.json" > "$T/reordered.json"
run "$T/base.json" "$T/reordered.json"
[ "$RC" -eq 0 ] || fail "reordered: exit=$RC want 0 ($OUT)"
echo "reordered: OK"

# 5) the fix pass changes the collection's internal_path: both its APIs leave /v2, FAIL
jq "$V2.collection_data.internal_path = \"/v2b\"" "$T/base.json" > "$T/rekeyed.json"
run "$T/base.json" "$T/rekeyed.json"
[ "$RC" -eq 1 ] || fail "rekeyed: exit=$RC want 1 ($OUT)"
[ "$(echo "$OUT" | grep -c '^api-removed|')" -eq 2 ] || fail "rekeyed: want 2 rows ($OUT)"
echo "$OUT" | grep -qF 'the whole collection is gone' || fail "rekeyed: want the collection hint ($OUT)"
echo "rekeyed: OK"

# 6) an add-on collection: the row names the add-on, FAIL
jq '.proposal.specs[0].api_collections[2].apis = []' "$T/base.json" > "$T/addon.json"
run "$T/base.json" "$T/addon.json"
[ "$RC" -eq 1 ] || fail "addon: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF '|TON|jsonrpc POST no internal_path (add_on: archive)|API "getBlock"' \
  || fail "addon: the row must name the add-on collection ($OUT)"
echo "addon: OK"

# 7) the fix pass drops the whole spec entry: every API of it, FAIL
jq '.proposal.specs |= map(select(.index != "TON"))' "$T/base.json" > "$T/noentry.json"
run "$T/base.json" "$T/noentry.json"
[ "$RC" -eq 1 ] || fail "noentry: exit=$RC want 1 ($OUT)"
[ "$(echo "$OUT" | grep -c '^api-removed|')" -eq 4 ] || fail "noentry: want 4 rows ($OUT)"
echo "$OUT" | grep -qF 'the whole spec entry is gone' || fail "noentry: want the entry hint ($OUT)"
echo "noentry: OK"

# 8a) a verb fix moves /shards from GET /v2 to a new POST /v2 collection: a move counts as a
# deletion, as in update mode, and the row says where the API went
jq "$V2.apis |= map(select(.name != \"/shards\")) | .proposal.specs[0].api_collections += [{\"enabled\": true, \"collection_data\": {\"api_interface\": \"rest\", \"internal_path\": \"/v2\", \"type\": \"POST\", \"add_on\": \"\"}, \"apis\": [{\"name\": \"/shards\", \"compute_units\": \"10\", \"enabled\": true}]}]" "$T/base.json" > "$T/moved.json"
run "$T/base.json" "$T/moved.json"
[ "$RC" -eq 1 ] || fail "moved: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF 'API "/shards" is missing after the fix pass; it now sits in rest POST /v2 (add_on: none), and a move counts as a deletion' \
  || fail "moved: the row must say where the API went ($OUT)"
echo "moved: OK"

# 8b) a rename: the old name is gone, FAIL
jq "$V2.apis[1].name = \"/getShardsV2\"" "$T/base.json" > "$T/renamed.json"
run "$T/base.json" "$T/renamed.json"
[ "$RC" -eq 1 ] || fail "renamed: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF 'API "/getShards" is missing' || fail "renamed: want the old name reported ($OUT)"
echo "renamed: OK"

# 8c) TONT drops an imports entry: every API it inherited from TON goes with it, FAIL
jq '.proposal.specs[1].imports = ["TONBASE"]' "$T/base.json" > "$T/noimport.json"
run "$T/base.json" "$T/noimport.json"
[ "$RC" -eq 1 ] || fail "noimport: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF 'import-removed|' || fail "noimport: no import-removed row ($OUT)"
echo "$OUT" | grep -qF 'the imports entry "TON" is missing' || fail "noimport: want the parent named ($OUT)"
echo "noimport: OK"

# 8d) the imports in another order: PASS
jq '.proposal.specs[1].imports |= reverse' "$T/base.json" > "$T/importorder.json"
run "$T/base.json" "$T/importorder.json"
[ "$RC" -eq 0 ] || fail "importorder: exit=$RC want 0 ($OUT)"
echo "importorder: OK"

# 8e) a collection drops its inheritance_apis entry: the APIs it inherited go with it, FAIL
jq '.proposal.specs[1].api_collections[0].inheritance_apis = []' "$T/base.json" > "$T/uninherit.json"
run "$T/base.json" "$T/uninherit.json"
[ "$RC" -eq 1 ] || fail "uninherit: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF 'inheritance-removed|' || fail "uninherit: no inheritance-removed row ($OUT)"
echo "$OUT" | grep -qF 'the inheritance_apis entry "rest GET /v2 (add_on: none)"' || fail "uninherit: want the entry named ($OUT)"
echo "uninherit: OK"

# 8) unparseable input and bad usage: exit 2
printf '{ not json' > "$T/broken.json"
run "$T/base.json" "$T/broken.json"
[ "$RC" -eq 2 ] || fail "broken: exit=$RC want 2 ($OUT)"
run
[ "$RC" -eq 2 ] || fail "usage: exit=$RC want 2 ($OUT)"
echo "broken input and usage: OK"

# --fix-pass: a repo whose HEAD is the PR's head and whose working tree holds the fix pass.
R="$T/repo"
mkdir -p "$R/docs"
cp "$T/base.json" "$R/ton.json"
echo '{"router":"v1.8.0"}' > "$R/compatibility.json"
echo '{"note":1}' > "$R/docs/notes.json"
g() { git -C "$R" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g init -q
g add -A
g commit -q -m base
# The PR's own commit removes /getShards: HEAD no longer has it.
jq "$V2.apis |= map(select(.name != \"/getShards\"))" "$T/base.json" > "$R/ton.json"
g commit -q -am "the PR deletes /getShards itself"
fixpass() { set +e; OUT="$(cd "$R" && bash "$SCRIPT" --fix-pass 2>&1)"; RC=$?; set -e; }

# 9) no fix-pass change at all: PASS
fixpass
[ "$RC" -eq 0 ] || fail "fixpass-none: exit=$RC want 0 ($OUT)"
echo "fixpass-none: OK"

# 10) the fix pass edits a field; the PR's own deletion is not this guard's concern: PASS
jq "$V2.apis[0].compute_units = \"20\"" "$R/ton.json" > "$T/x.json" && cp "$T/x.json" "$R/ton.json"
echo '{"note":2}' > "$R/docs/notes.json"
fixpass
[ "$RC" -eq 0 ] || fail "fixpass-edit: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -qF 'getShards' && fail "fixpass-edit: the PR's own deletion was reported ($OUT)"
echo "fixpass-edit: OK"
g checkout -q -- .

# 11) the fix pass deletes /shards from /v2: FAIL, with an annotation on the file under Actions
jq "$V2.apis |= map(select(.name != \"/shards\"))" "$R/ton.json" > "$T/x.json" && cp "$T/x.json" "$R/ton.json"
set +e; OUT="$(cd "$R" && GITHUB_ACTIONS=true bash "$SCRIPT" --fix-pass 2>&1)"; RC=$?; set -e
[ "$RC" -eq 1 ] || fail "fixpass-delete: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF 'api-removed|ton.json|TON|rest GET /v2 (add_on: none)|API "/shards"' \
  || fail "fixpass-delete: the row must name the file ($OUT)"
echo "$OUT" | grep -qF '::error file=ton.json::spec TON, rest GET /v2 (add_on: none): the fix pass deleted API "/shards"' \
  || fail "fixpass-delete: want an annotation on ton.json ($OUT)"
echo "fixpass-delete: OK"

# 11b) the same fix pass, checked from a subdirectory: the root spec is still found, FAIL
set +e; OUT="$(cd "$R/docs" && bash "$SCRIPT" --fix-pass 2>&1)"; RC=$?; set -e
[ "$RC" -eq 1 ] || fail "fixpass-subdir: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -qF 'api-removed|ton.json|TON|rest GET /v2 (add_on: none)|API "/shards"' \
  || fail "fixpass-subdir: the row must name the root file ($OUT)"
echo "fixpass-subdir: OK"
g checkout -q -- .

# 12) the fix pass deletes the spec file: every API in it, FAIL
rm "$R/ton.json"
fixpass
[ "$RC" -eq 1 ] || fail "fixpass-rmfile: exit=$RC want 1 ($OUT)"
[ "$(echo "$OUT" | grep -c '^api-removed|ton.json|')" -eq 3 ] || fail "fixpass-rmfile: want 3 rows ($OUT)"
echo "fixpass-rmfile: OK"
g checkout -q -- .

# 13) the fix pass creates a root JSON: nothing to lose, PASS
cp "$T/base.json" "$R/new.json"
fixpass
[ "$RC" -eq 0 ] || fail "fixpass-new: exit=$RC want 0 ($OUT)"
rm "$R/new.json"
echo "fixpass-new: OK"

echo "ALL check_apis_kept.sh TESTS PASSED"
