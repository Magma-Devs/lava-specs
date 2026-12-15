#!/usr/bin/env bash
# Tests for check_errors_schema.py, against a small Draft 2020-12 schema written here (CI fetches
# the real one from a smart-router release). Needs python3 with jsonschema; CI installs it.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_errors_schema.py"
T=$(mktemp -d "${TMPDIR:-/tmp}/check_errors_schema_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

mkdir -p "$T/schemas" "$T/catalog/fixtures"
cat > "$T/schemas/errors.v1.schema.json" <<'EOF'
{"$schema": "https://json-schema.org/draft/2020-12/schema", "type": "object", "additionalProperties": false,
 "required": ["schema_version"],
 "properties": {"schema_version": {"const": 1}, "rows": {"type": "array", "items": {"$ref": "#/$defs/row"}}},
 "$defs": {"row": {"type": "object", "required": ["id"], "properties": {"id": {"type": "string", "pattern": "^[a-z]+\\.[a-z_]+$"}}}}}
EOF
spec() { jq -n --arg i "$1" --argjson e "$2" '{proposal: {specs: [{index: $i, errors: $e}]}}'; }

run() {
  set +e
  OUT="$(python3 "$SCRIPT" "$T/schemas" "$T/catalog" 2>&1)"
  RC=$?
  set -e
}
reset() { rm -f "$T"/catalog/*.json; echo '{"schema_versions": {"1": {"min_router": "v1.8.0"}}}' > "$T/catalog/compatibility.json"; }

reset
spec GOOD '{"schema_version": 1, "rows": [{"id": "good.row"}]}' > "$T/catalog/good.json"
jq -n '{proposal: {specs: [{index: "NOSECTION"}]}}' > "$T/catalog/plain.json"
spec FAKE '{"schema_version": 1, "bogus": true}' > "$T/catalog/fixtures/fake.json"
run
[ "$RC" -eq 0 ] || fail "valid: exit=$RC ($OUT)"
echo "$OUT" | grep -q '^PASS|good.json|GOOD|v1' || fail "valid: no PASS line ($OUT)"
echo "a valid section, a spec without one, and fixtures below the root left alone: OK"

spec BAD '{"schema_version": 1, "rows": [{"id": "Bad.Row"}], "extra": 1}' > "$T/catalog/bad.json"
run
[ "$RC" -eq 1 ] || fail "invalid: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|bad.json|BAD|/rows/0/id|' || fail "invalid: no row finding ($OUT)"
echo "$OUT" | grep -q '^FAIL|bad.json|BAD|(the section)|Additional properties' || fail "invalid: no section finding ($OUT)"
echo "a section the schema rejects fails, each finding with its pointer: OK"

reset
spec NEXT '{"schema_version": 2}' > "$T/catalog/next.json"
run
[ "$RC" -eq 1 ] && echo "$OUT" | grep -q 'schema_version 2: the router release reads 1' || fail "unknown version: exit=$RC ($OUT)"
spec GOOD '{"schema_version": 1}' > "$T/catalog/good.json"
run
[ "$RC" -eq 1 ] && echo "$OUT" | grep -q 'the catalog mixes v1: GOOD; v2: NEXT' || fail "mixed: exit=$RC ($OUT)"
echo "a schema_version no schema covers, and a catalog that mixes two, fail: OK"

reset
spec STR '{"schema_version": "1"}' > "$T/catalog/str.json"
run
[ "$RC" -eq 1 ] && echo "$OUT" | grep -q 'an integer schema_version is required' || fail "string version: exit=$RC ($OUT)"
echo "a schema_version that isn't an integer fails: OK"

# With the base tree: a finding the base has too is a warning; one only the head has fails.
reset
mkdir -p "$T/base"; rm -f "$T"/base/*.json
spec OLD '{"schema_version": 1, "rows": [{"id": "Old.Row"}]}' > "$T/catalog/old.json"
cp "$T/catalog/old.json" "$T/catalog/compatibility.json" "$T/base/"
set +e; OUT="$(python3 "$SCRIPT" "$T/schemas" "$T/catalog" "$T/base" 2>&1)"; RC=$?; set -e
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q '^WARN|old.json|OLD|/rows/0/id|' || fail "on base too: exit=$RC ($OUT)"
spec NEW '{"schema_version": 1, "rows": [{"id": "New.Row"}]}' > "$T/catalog/new.json"
set +e; OUT="$(python3 "$SCRIPT" "$T/schemas" "$T/catalog" "$T/base" 2>&1)"; RC=$?; set -e
[ "$RC" -eq 1 ] && echo "$OUT" | grep -q '^FAIL|new.json|NEW|/rows/0/id|' && echo "$OUT" | grep -q '^WARN|old.json|' || fail "new beside old: exit=$RC ($OUT)"
set +e; OUT="$(python3 "$SCRIPT" "$T/schemas" "$T/catalog" 2>&1)"; RC=$?; set -e
[ "$RC" -eq 1 ] && echo "$OUT" | grep -q '^FAIL|old.json|' || fail "no base: exit=$RC ($OUT)"
echo "with the base, a finding it has too is a warning and a new one fails; without it, every one fails: OK"

# A row inserted above the base's finding moves its pointer, not the finding (MAG-6081).
rm -f "$T/catalog/new.json"
spec OLD '{"schema_version": 1, "rows": [{"id": "old.first"}, {"id": "Old.Row"}]}' > "$T/catalog/old.json"
set +e; OUT="$(python3 "$SCRIPT" "$T/schemas" "$T/catalog" "$T/base" 2>&1)"; RC=$?; set -e
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q '^WARN|old.json|OLD|/rows/1/id|' || fail "row inserted above: exit=$RC ($OUT)"
spec OLD '{"schema_version": 1, "rows": [{"id": "Bad.First"}, {"id": "Old.Row"}]}' > "$T/catalog/old.json"
set +e; OUT="$(python3 "$SCRIPT" "$T/schemas" "$T/catalog" "$T/base" 2>&1)"; RC=$?; set -e
[ "$RC" -eq 1 ] && echo "$OUT" | grep -q '^FAIL|old.json|OLD|/rows/0/id|' && echo "$OUT" | grep -q '^WARN|old.json|OLD|/rows/1/id|' \
  || fail "bad row inserted above: exit=$RC ($OUT)"
echo "a row's finding is matched by the row's id: one inserted above it leaves it a warning, and fails only itself: OK"

set +e; python3 "$SCRIPT" "$T/none" "$T/catalog" >/dev/null 2>&1; rc=$?; set -e
[ "$rc" -eq 2 ] || fail "usage: exit=$rc want 2"
echo "usage: OK"
