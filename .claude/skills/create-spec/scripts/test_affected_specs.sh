#!/usr/bin/env bash
# Tests for affected_specs.sh: a change reaches the specs in its root spec files and every spec that
# imports one of them, directly or not.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/affected_specs.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/affected_specs_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

spec() { # file, then index:import,import ...
  local file="$1"; shift
  printf '%s\n' "$@" | jq -R 'split(":") | {index: .[0], imports: ((.[1] // "") | split(",") | map(select(length > 0)))}' \
    | jq -s '{proposal: {specs: .}}' > "$T/$file"
}
spec root.json ROOT:
spec child.json CHILD:ROOT CHILDT:CHILD
spec grandchild.json GRAND:CHILDT
spec other.json OTHER: OTHERT:OTHER
echo '{"schema_versions": {"1": {"min_router": "v1.8.0"}}}' > "$T/compatibility.json"
mkdir -p "$T/fixtures" && spec fixtures/fake.json FAKE:ROOT

got() { "$SCRIPT" "$T" "$@" | paste -sd' ' -; }

[ "$(got root.json)" = "CHILD CHILDT GRAND ROOT" ] || fail "parent: $(got root.json)"
echo "a parent reaches its importers, transitively, and not the fixtures below the root: OK"

[ "$(got child.json)" = "CHILD CHILDT GRAND" ] || fail "file with two specs: $(got child.json)"
echo "every spec in a changed file: OK"

[ "$(got other.json grandchild.json)" = "GRAND OTHER OTHERT" ] || fail "two files: $(got other.json grandchild.json)"
echo "two changed files: OK"

[ -z "$(got compatibility.json README.md .github/workflows/x.yml fixtures/fake.json gone.json)" ] || fail "not specs: $(got compatibility.json README.md)"
echo "compatibility.json, nested files, non-JSON and deleted files reach nothing: OK"

[ -z "$(got)" ] || fail "no change"
echo "no change: OK"

set +e; "$SCRIPT" "$T/nope" >/dev/null 2>&1; rc=$?; set -e
[ "$rc" -eq 2 ] || fail "bad dir: exit=$rc want 2"
echo "usage: OK"
