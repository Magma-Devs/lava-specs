#!/usr/bin/env bash
# selftest_errors_ci.sh — proves, with one smart-router release's binaries, that the spec_errors.yml
# checks fail on known-bad changes and pass on none (MAG-5846). A check that cannot fail looks the
# same as one that passed, and the binaries change with every router release.
#
#   selftest_errors_ci.sh <bin-dir> <catalog-dir>
#
# bin-dir holds specvalidate and writelock as spec_errors.yml builds them. Over a temporary copy of
# catalog-dir's top-level specs:
#
#   - unchanged: check_specvalidate.sh and check_write_lock.sh pass;
#   - a row that names a chain's own verdict with no class, cloned into a spec with such rows:
#     check_specvalidate.sh fails with 4.1/class;
#   - ETH1's eth_sendRawTransaction at stateful 0: check_write_lock.sh fails on ETH1;
#   - ETH1's eth_sendRawTransaction deleted: check_write_lock.sh fails on ETH1;
#   - ETH1's collection holding it disabled: check_write_lock.sh only warns on ETH1 (the router
#     rejects a request for a disabled collection's method), and fails on its importers, whose own
#     collections no longer inherit it.
#
# Exit: 0 every case behaved · 1 a case did not · 2 usage, or the catalog lacks what a case needs.
set -euo pipefail

[[ $# -eq 2 && -d "$1" && -d "$2" ]] || { echo "usage: $0 <bin-dir> <catalog-dir>" >&2; exit 2; }
BIN="$1"
CATALOG="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
for b in specvalidate writelock; do [[ -x "$BIN/$b" ]] || { echo "not executable: $BIN/$b" >&2; exit 2; }; done
T=$(mktemp -d "${TMPDIR:-/tmp}/selftest_errors_ci.XXXXXX")
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/base"
find "$CATALOG" -maxdepth 1 -name '*.json' -exec cp {} "$T/base/" \;

# The spec and file each case mutates.
sectioned=""
for f in "$T"/base/*.json; do
  [[ "$(basename "$f")" == compatibility.json ]] && continue
  idx=$(jq -r '[.proposal.specs[]? | select(any(.errors.rows[]?; .class != null)) | .index] | first // empty' "$f")
  if [[ -n "$idx" ]]; then sectioned="$(basename "$f") $idx"; break; fi
done
[[ -n "$sectioned" ]] || { echo "no spec carries a row naming its own verdict (a row with a class): cannot test the validator" >&2; exit 2; }
read -r sfile sidx <<<"$sectioned"
efile=$(grep -l '"index": *"ETH1"' "$T"/base/*.json | head -1 || true)
[[ -n "$efile" ]] || { echo "no ETH1 spec: cannot test the write lock" >&2; exit 2; }
efile=$(basename "$efile")
jq -e '[.proposal.specs[] | select(.index == "ETH1") | .api_collections[]?.apis[]? | select(.name == "eth_sendRawTransaction" and .enabled)] | length > 0' "$T/base/$efile" >/dev/null \
  || { echo "ETH1 declares no enabled eth_sendRawTransaction: cannot test the write lock" >&2; exit 2; }
echo "validator case: $sidx ($sfile); write-lock cases: ETH1 ($efile)"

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
mutate() { # case dir, file, jq edit
  rm -rf "$T/$1"
  cp -R "$T/base" "$T/$1"
  jq --indent 4 "$3" "$T/base/$2" > "$T/$1/$2"
}
lock() { "$BIN/writelock" "$1" > "$2" 2> "$2.log" || { cat "$2.log"; return 2; }; }

printf '%s\n' "$sidx" > "$T/affected.txt"
lock "$T/base" "$T/base-lock.json"

expect "unchanged: the validator passes" 0 bash "$HERE/check_specvalidate.sh" "$BIN/specvalidate" "$T/base" "$T/affected.txt" "$T/base" || true
expect "unchanged: the write lock passes" 0 bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/base-lock.json" || true

mutate noclass "$sfile" "(.proposal.specs[] | select(.index == \"$sidx\") | .errors.rows) |=
  (. + [first(.[] | select(.class != null)) | del(.class, .reason) | .id = ((.id | split(\".\")[0]) + \".selftest_no_class\")])"
if expect "a row naming its own verdict with no class: the validator fails" 1 \
    bash "$HERE/check_specvalidate.sh" "$BIN/specvalidate" "$T/noclass" "$T/affected.txt" "$T/base"; then
  # The finding names the row the mutation added, whatever the rule's id in this release.
  grep -q "^FAIL|$sidx|[^|]*\.selftest_no_class|" "$T/out" || { echo "SELFTEST FAIL: no finding on the row without a class"; cat "$T/out"; failed=1; }
fi

mutate stateful0 "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections[]?.apis[]? | select(.name == "eth_sendRawTransaction") | .category.stateful) = 0'
lock "$T/stateful0" "$T/stateful0-lock.json"
if expect "ETH1 eth_sendRawTransaction at stateful 0: the write lock fails" 1 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/stateful0-lock.json"; then
  grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|' "$T/out" || { echo "SELFTEST FAIL: ETH1 not named"; cat "$T/out"; failed=1; }
fi

mutate deleted "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections[]?.apis) |= map(select(.name != "eth_sendRawTransaction"))'
lock "$T/deleted" "$T/deleted-lock.json"
if expect "ETH1 eth_sendRawTransaction deleted: the write lock fails" 1 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/deleted-lock.json"; then
  grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|no longer declares' "$T/out" || { echo "SELFTEST FAIL: ETH1 not named"; cat "$T/out"; failed=1; }
fi

mutate offcoll "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections[]? | select(any(.apis[]?; .name == "eth_sendRawTransaction")) | .enabled) = false'
lock "$T/offcoll" "$T/offcoll-lock.json"
expect "ETH1's collection holding eth_sendRawTransaction disabled: the write lock reports it" 1 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/offcoll-lock.json" || true
if grep -q '^FAIL|ETH1|' "$T/out" || ! grep -q '^WARN|ETH1|jsonrpc eth_sendRawTransaction|disables' "$T/out"; then
  echo "SELFTEST FAIL: a disabled collection on ETH1 itself must warn, not fail"; grep -E '^(FAIL|WARN)\|ETH1\|' "$T/out"; failed=1
fi

if [[ $failed -ne 0 ]]; then
  echo "RESULT: FAIL (a check did not behave: it cannot be trusted with this router release)"
  exit 1
fi
echo "RESULT: PASS (every check failed on its bad change and passed on none)"
