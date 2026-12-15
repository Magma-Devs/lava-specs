#!/usr/bin/env bash
# Tests for resolve_router_refs.sh, with a stand-in gh that answers the releases list from
# STUB_RELEASES (the API's JSON) and says cmd/specvalidate exists at the tags in STUB_HAS_VALIDATOR.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/resolve_router_refs.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/resolve_router_refs_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

mkdir -p "$T/bin" "$T/catalog"
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
path="" jqexpr=""
while [ $# -gt 0 ]; do
  case "$1" in
    api|--paginate|--silent) shift ;;
    --jq) jqexpr="$2"; shift 2 ;;
    *) path="$1"; shift ;;
  esac
done
case "$path" in
  */releases*) printf '%s' "$STUB_RELEASES" | jq -r "$jqexpr" ;;
  */contents/cmd/specvalidate/main.go\?ref=*)
    tag="${path##*ref=}"
    case " $STUB_HAS_VALIDATOR " in *" $tag "*) exit 0 ;; *) exit 1 ;; esac ;;
  *) echo "unexpected gh call: $path" >&2; exit 3 ;;
esac
EOF
chmod +x "$T/bin/gh"
echo '{"schema_versions": {"1": {"min_router": "v1.8.0"}, "2": {"min_router": "v1.9.0"}}}' > "$T/catalog/compatibility.json"
jq -n '{proposal: {specs: [{index: "A", errors: {schema_version: 1}}, {index: "B"}]}}' > "$T/catalog/a.json"

rel() { # tag, then draft/prerelease flags
  jq -n -c --arg t "$1" --argjson d "${2:-false}" --argjson p "${3:-false}" '{tag_name: $t, draft: $d, prerelease: $p}'
}
run() { # releases (JSON objects, one per line), then the tags that ship the validator
  set +e
  OUT="$(PATH="$T/bin:$PATH" STUB_RELEASES="$(printf '%s\n' $1 | jq -s -c .)" STUB_HAS_VALIDATOR="${2:-}" "$SCRIPT" "$T/catalog" 2>"$T/err")"
  RC=$?
  set -e
}

run "$(rel v1.7.3) $(rel v1.8.0) $(rel v1.8.2) $(rel v1.10.0) $(rel v1.10.1 false true) $(rel v1.11.0 true) $(rel nightly)"
[ "$RC" -eq 0 ] && [ "$OUT" = '["v1.8.0","v1.10.1"]' ] || fail "range: exit=$RC out=$OUT"
echo "the first release at min_router and the newest, by version not by text, prereleases in and drafts out: OK"

run "$(rel v1.7.3) $(rel v1.8.1)"
[ "$RC" -eq 0 ] && [ "$OUT" = '["v1.8.1"]' ] || fail "one in range: exit=$RC out=$OUT"
echo "one release in range: OK"

run "$(rel v1.7.1) $(rel v1.7.2) $(rel v1.7.3)" "v1.7.2 v1.7.3"
[ "$RC" -eq 0 ] && [ "$OUT" = '["v1.7.3"]' ] && grep -q 'min_router v1.8.0' "$T/err" || fail "stand-in: exit=$RC out=$OUT"
run "$(rel v1.7.1) $(rel v1.7.2) $(rel v1.7.3)" "v1.7.2"
[ "$OUT" = '["v1.7.2"]' ] || fail "stand-in skips a release without the validator: out=$OUT"
echo "before min_router is out, the newest release that ships the validator, with a notice: OK"

run "$(rel v1.7.1)" ""
[ "$RC" -eq 1 ] || fail "nothing: exit=$RC want 1 (out=$OUT)"
echo "no release can check the catalog: OK"

jq '.proposal.specs[0].errors.schema_version = 2' "$T/catalog/a.json" > "$T/x" && mv "$T/x" "$T/catalog/a.json"
run "$(rel v1.8.0) $(rel v1.9.0) $(rel v1.9.4)"
[ "$OUT" = '["v1.9.0","v1.9.4"]' ] || fail "version 2: out=$OUT"
echo "the catalog's highest schema_version picks min_router: OK"

rm "$T/catalog/a.json"
run "$(rel v1.9.0)"
[ "$OUT" = '["v1.9.0"]' ] || fail "no sections: out=$OUT"
echo "with no section, compatibility.json's highest version: OK"
