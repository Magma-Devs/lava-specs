#!/usr/bin/env bash
# Tests for check_write_lock.sh, over hand-written writelock reports.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_write_lock.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/check_write_lock_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

run() { # base report, head report, then the optional affected list (space-separated)
  echo "$1" > "$T/base.json"
  echo "$2" > "$T/head.json"
  local args=("$T/base.json" "$T/head.json")
  if [ $# -ge 3 ]; then printf '%s\n' $3 > "$T/affected.txt"; args+=("$T/affected.txt"); fi
  set +e
  OUT="$(GITHUB_ACTIONS='' "$SCRIPT" "${args[@]}" 2>&1)"
  RC=$?
  set -e
}
CLEAN='{"ETH1": {}, "BASE": {}, "SOLANA": {}}'
CLEARED='{"ETH1": {"forced": {"jsonrpc": ["eth_sendRawTransaction"]}}, "BASE": {"forced": {"jsonrpc": ["eth_sendRawTransaction"]}}, "SOLANA": {}}'

run "$CLEAN" "$CLEAN" "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "clean: exit=$RC ($OUT)"
echo "nothing forced on either side: OK"

run "$CLEAN" "$CLEARED" "ETH1 BASE"
[ "$RC" -eq 1 ] || fail "cleared: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|' || fail "cleared: ETH1 not failed ($OUT)"
echo "$OUT" | grep -q '^FAIL|BASE|jsonrpc eth_sendRawTransaction|' || fail "cleared: importer not failed ($OUT)"
echo "a listed write cleared in a parent fails on the parent and its importer: OK"

run "$CLEAN" "$CLEARED" "SOLANA"
[ "$RC" -eq 1 ] || fail "cleared outside scope: exit=$RC want 1 ($OUT)"
echo "a newly forced write fails whatever the affected list says: OK"

run "$CLEARED" "$CLEARED" "ETH1"
[ "$RC" -eq 0 ] || fail "pre-existing: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|ETH1|' || fail "pre-existing: no warning for the reached spec ($OUT)"
echo "$OUT" | grep -q '^WARN|BASE|' && fail "pre-existing: warned for a spec the change doesn't reach ($OUT)"
echo "forced at base already is main's: a warning, for reached specs only: OK"

run "$CLEARED" "$CLEAN" "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "fixed: exit=$RC ($OUT)"
echo "a change that restores stateful passes: OK"

run '{}' '{"NEWCHAIN": {"forced": {"rest": ["/tx/send"]}}}' "NEWCHAIN"
[ "$RC" -eq 1 ] || fail "new spec: exit=$RC want 1 ($OUT)"
echo "a new spec that leaves a listed write non-stateful fails: OK"

run "$CLEAN" '{"ETH1": {"error": "imported spec unknown: X"}, "BASE": {}, "SOLANA": {}}' ""
[ "$RC" -eq 1 ] || fail "broken: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|ETH1||the spec expanded at base and no longer does' || fail "broken: no FAIL line ($OUT)"
run '{"ETH1": {"error": "x"}}' '{"ETH1": {"error": "x"}}' ""
[ "$RC" -eq 0 ] || fail "broken at base: exit=$RC want 0 ($OUT)"
run '{}' '{"NEW": {"error": "imported spec unknown: X"}}' ""
[ "$RC" -eq 1 ] || fail "new broken: exit=$RC want 1 ($OUT)"
echo "a spec the change breaks fails; one broken at base already doesn't: OK"

DECLARED='{"ETH1": {"declared": {"jsonrpc": ["eth_sendRawTransaction"]}, "present": {"jsonrpc": ["eth_sendRawTransaction"]}}, "BASE": {"declared": {"jsonrpc": ["eth_sendRawTransaction"]}, "present": {"jsonrpc": ["eth_sendRawTransaction"]}}}'
run "$DECLARED" "$DECLARED" "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "declared both sides: exit=$RC ($OUT)"
run "$DECLARED" '{"ETH1": {}, "BASE": {}}' "ETH1 BASE"
[ "$RC" -eq 1 ] || fail "removed: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|no longer declares a listed write' || fail "removed: ETH1 not failed ($OUT)"
echo "$OUT" | grep -q '^FAIL|BASE|jsonrpc eth_sendRawTransaction|no longer declares a listed write' || fail "removed: importer not failed ($OUT)"
echo "a listed write the head no longer declares at all fails, on the spec and its importer: OK"

run "$DECLARED" '{"ETH1": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}}, "BASE": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}}}' "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "disabled: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|ETH1|jsonrpc eth_sendRawTransaction|disables a listed write' || fail "disabled: no warning ($OUT)"
echo "a listed write the head disables is a warning (the router refuses a disabled api): OK"

run "$DECLARED" '{"ETH1": {"disabled_collections": {"jsonrpc": ["eth_blockNumber", "eth_sendRawTransaction"]}}, "BASE": {}}' "ETH1 BASE"
[ "$RC" -eq 1 ] || fail "disabled collection: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|only a disabled collection has this listed write' || fail "disabled collection: ETH1 not failed ($OUT)"
echo "$OUT" | grep -q '^FAIL|BASE|jsonrpc eth_sendRawTransaction|no longer declares a listed write' || fail "disabled collection: importer not failed ($OUT)"
echo "a listed write left only in a disabled collection fails (routers without smart-router #869 relay it as a read): OK"

run "$DECLARED" '{"ETH1": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}, "disabled_collections": {"jsonrpc": ["eth_sendRawTransaction"]}}, "BASE": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}}}' "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "disabled api beside a disabled collection: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|ETH1|jsonrpc eth_sendRawTransaction|disables a listed write' || fail "disabled api beside a disabled collection: no warning ($OUT)"
echo "a listed write disabled in an enabled collection is a warning, whatever a disabled collection holds: OK"

run "$DECLARED" '{"ETH1": {"declared": {"jsonrpc": ["eth_sendRawTransaction"]}, "present": {"jsonrpc": ["eth_sendRawTransaction"]}}}' "ETH1"
[ "$RC" -eq 0 ] || fail "spec deleted: exit=$RC want 0 ($OUT)"
run '{"ETH1": {"error": "x"}}' '{"ETH1": {}}' "ETH1"
[ "$RC" -eq 0 ] || fail "broken at base: exit=$RC want 0 ($OUT)"
echo "a spec the head deleted, and one that did not expand at base, are not compared: OK"

set +e; "$SCRIPT" "$T/nope.json" "$T/head.json" >/dev/null 2>&1; rc=$?; set -e
[ "$rc" -eq 2 ] || fail "unreadable: exit=$rc want 2"
echo "usage: OK"
