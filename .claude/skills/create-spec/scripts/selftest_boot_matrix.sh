#!/usr/bin/env bash
# selftest_boot_matrix.sh — proves, with one smart-router release's bootmatrix, that the boot matrix
# (check_boot_matrix.sh) fails on known-bad changes and passes on none (MAG-5847). A check that
# cannot fail looks the same as one that passed, and the binary changes with every router release.
#
#   selftest_boot_matrix.sh <bin-dir> <catalog-dir> <router>
#
# bin-dir holds bootmatrix as spec_errors.yml builds it from the release named router. catalog-dir is
# fixtures/errors_ci (ETH1, SEP1, which imports it, and NEAR, with its errors section), never the
# change's own specs. Over a temporary copy of its top-level specs:
#
#   - unchanged: every chain boots with its section, and the check passes;
#   - a row that names a chain's own verdict with no class, cloned into a spec with such rows: the
#     check fails on that spec with rule_violation;
#   - that spec's first row with a class given a reason no class takes: the check fails on that
#     spec with rule_violation. With the case above, this is what lets check_specvalidate.sh only
#     note rules 4.1/class and 4.1/reason on a release older than the newest: the release's boot
#     drops the section for them, and that drop fails here unless it is declared;
#   - an errors section of a schema_version no release reads, on ETH1: the check fails on ETH1 with
#     schema_unknown and on SEP1 with dependency_invalid;
#   - the same, declared for this router: the check passes, and says what it declared;
#   - the same, declared for another router only: the check fails;
#   - the same at base and head: the check passes with warnings (main's, not the change's);
#   - SEP1 importing a spec the catalog lacks: the check fails, SEP1 not booting;
#   - a file the loader can't decode beside the specs: the check fails, the bundle not loading.
#
# Exit: 0 every case behaved · 1 a case did not · 2 usage, or the catalog lacks what a case needs.
set -euo pipefail

[[ $# -eq 3 && -d "$1" && -d "$2" && -n "$3" ]] || { echo "usage: $0 <bin-dir> <catalog-dir> <router>" >&2; exit 2; }
BIN="$1"
CATALOG="$2"
ROUTER="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"
[[ -x "$BIN/bootmatrix" ]] || { echo "not executable: $BIN/bootmatrix" >&2; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/selftest_boot_matrix.XXXXXX")
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/base"
find "$CATALOG" -maxdepth 1 -name '*.json' -exec cp {} "$T/base/" \;

sectioned=""
for f in "$T"/base/*.json; do
  [[ "$(basename "$f")" == compatibility.json ]] && continue
  idx=$(jq -r '[.proposal.specs[]? | select(any(.errors.rows[]?; .class != null)) | .index] | first // empty' "$f")
  if [[ -n "$idx" ]]; then sectioned="$(basename "$f") $idx"; break; fi
done
[[ -n "$sectioned" ]] || { echo "no spec carries a row naming its own verdict (a row with a class): cannot test a rule violation" >&2; exit 2; }
read -r sfile sidx <<<"$sectioned"
efile=$(grep -l '"index": *"ETH1"' "$T"/base/*.json | head -1 || true)
[[ -n "$efile" ]] || { echo "no ETH1 spec: cannot test a dropped section and its importer" >&2; exit 2; }
efile=$(basename "$efile")
jq -e '[.proposal.specs[] | select(.index == "SEP1") | .imports // [] | index("ETH1")] | first != null' "$T/base/$efile" >/dev/null \
  || { echo "SEP1 doesn't import ETH1 in $efile: cannot test a dependant" >&2; exit 2; }
echo "rule violation case: $sidx ($sfile); schema and dependant cases: ETH1 and SEP1 ($efile)"

failed=0
expect() { # name, wanted exit, then the command
  local name="$1" want="$2" rc
  shift 2
  set +e
  "$@" > "$T/out" 2>&1
  rc=$?
  set -e
  if [[ $rc -ne $want ]]; then
    echo "SELFTEST FAIL: $name: exit $rc, want $want"
    tail -5 "$T/out"
    failed=1
    return 1
  fi
  echo "ok: $name (exit $rc)"
}
has() { # pattern, what it proves
  grep -q -- "$1" "$T/out" || { echo "SELFTEST FAIL: $2"; cat "$T/out"; failed=1; }
}
mutate() { # case dir, file, jq edit
  rm -rf "${T:?}/${1:?}"
  cp -R "$T/base" "$T/$1"
  jq --indent 4 "$3" "$T/base/$2" > "$T/$1/$2"
}
check() { # declarations file, then check_boot_matrix.sh's arguments after the router
  local declared="$1"
  shift
  BOOT_MATRIX_DECLARED="$declared" bash "$HERE/check_boot_matrix.sh" "$BIN/bootmatrix" "$ROUTER" "$@"
}
echo '{"declared": []}' > "$T/none.json"

if expect "unchanged: every chain boots with its section" 0 check "$T/none.json" "$T/base"; then
  has "^RESULT: PASS" "the unchanged fixture did not pass"
fi

mutate noclass "$sfile" "(.proposal.specs[] | select(.index == \"$sidx\") | .errors.rows) |=
  (. + [first(.[] | select(.class != null)) | del(.class, .reason) | .id = ((.id | split(\".\")[0]) + \".selftest_no_class\")])"
if expect "a row naming its own verdict with no class: the check fails" 1 check "$T/none.json" "$T/noclass"; then
  has "^FAIL|$sidx|[^|]*|fallback|rule_violation|" "$sidx not failed with rule_violation"
fi

mutate badreason "$sfile" "(.proposal.specs[] | select(.index == \"$sidx\") | .errors.rows) |=
  (([.[].class != null] | index(true)) as \$i | .[\$i].reason = \"selftest_not_a_reason\")"
if expect "a row given a reason no class takes: the check fails" 1 check "$T/none.json" "$T/badreason"; then
  has "^FAIL|$sidx|[^|]*|fallback|rule_violation|" "$sidx not failed with rule_violation"
fi

mutate schema "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .errors) = {"schema_version": 999, "rows": []}'
if expect "ETH1's section of an unknown schema_version: the check fails on ETH1 and SEP1" 1 check "$T/none.json" "$T/schema"; then
  has '^FAIL|ETH1|[^|]*|fallback|schema_unknown|' "ETH1 not failed with schema_unknown"
  has '^FAIL|SEP1|[^|]*|fallback|dependency_invalid|' "SEP1, which imports ETH1, not failed with dependency_invalid"
fi

jq -n --arg r "$ROUTER" '{declared: [
  {chain: "ETH1", reason: "schema_unknown", routers: [$r], why: "selftest"},
  {chain: "SEP1", reason: "dependency_invalid", routers: [$r], why: "selftest"}]}' > "$T/declared.json"
if expect "the same, declared for this router: the check passes" 0 check "$T/declared.json" "$T/schema"; then
  has '^DECLARED|ETH1|[^|]*|fallback|schema_unknown|selftest' "ETH1's declared drop not reported"
  has '^DECLARED|SEP1|[^|]*|fallback|dependency_invalid|selftest' "SEP1's declared drop not reported"
fi

jq '.declared[].routers = ["v0.0.0-selftest"]' "$T/declared.json" > "$T/elsewhere.json"
expect "the same, declared for another router only: the check fails" 1 check "$T/elsewhere.json" "$T/schema" || true

if expect "the same at base and head: the check passes with warnings" 0 check "$T/none.json" "$T/schema" - "$T/schema"; then
  has '^WARN|ETH1|[^|]*|fallback|schema_unknown|' "ETH1's drop on the base too not warned"
fi

mutate missing "$efile" '(.proposal.specs[] | select(.index == "SEP1") | .imports) += ["SELFTEST_MISSING"]'
if expect "SEP1 importing a spec the catalog lacks: the check fails" 1 check "$T/none.json" "$T/missing"; then
  has '^FAIL|SEP1|[^|]*|fails|' "SEP1 not failed for not booting"
fi

rm -rf "$T/undecodable"
cp -R "$T/base" "$T/undecodable"
echo '{"proposal": {"specs": "selftest"}}' > "$T/undecodable/selftest_undecodable.json"
if expect "a file the loader can't decode: the check fails" 1 check "$T/none.json" "$T/undecodable"; then
  has '^FAIL|||bundle||' "the bundle not loading not failed"
fi

if [[ $failed -ne 0 ]]; then
  echo "RESULT: FAIL (the boot matrix did not behave: it cannot be trusted with this router release)"
  exit 1
fi
echo "RESULT: PASS (the boot matrix failed on every bad change and passed on none)"
