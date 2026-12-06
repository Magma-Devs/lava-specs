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
echo "a listed write the head disables is a warning (the router refuses a request for it): OK"

run "$DECLARED" '{"ETH1": {"relayed_as_default": {"jsonrpc": ["eth_blockNumber", "eth_sendRawTransaction"]}}, "BASE": {}}' "ETH1 BASE"
[ "$RC" -eq 1 ] || fail "relayed as default: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|only a disabled collection has this listed write, on a path the spec still serves' || fail "relayed as default: ETH1 not failed ($OUT)"
echo "$OUT" | grep -q '^FAIL|BASE|jsonrpc eth_sendRawTransaction|no longer declares a listed write' || fail "relayed as default: importer not failed ($OUT)"
echo "a listed write left only in a disabled collection on a served path fails (routers without smart-router #869 relay it as a read): OK"

run "$DECLARED" '{"ETH1": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}, "relayed_as_default": {"jsonrpc": ["eth_sendRawTransaction"]}}, "BASE": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}}}' "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "refused beside relayed: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|ETH1|jsonrpc eth_sendRawTransaction|disables a listed write' || fail "refused beside relayed: no warning ($OUT)"
echo "a listed write the router refuses is a warning, whatever else holds it: OK"

run "$DECLARED" '{"ETH1": {"refused": {"jsonrpc": ["eth_blockNumber", "eth_sendRawTransaction"]}}, "BASE": {"refused": {"jsonrpc": ["eth_sendRawTransaction"]}}}' "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "collection disabled: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|ETH1|jsonrpc eth_sendRawTransaction|disables a listed write' || fail "collection disabled: no warning ($OUT)"
echo "a listed write whose collection the head disables, on a path nothing else serves, is a warning: OK"

# A write the base disables: the router refuses it until a change deletes it (MAG-6081).
DISABLED='{"ETH1": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}}, "BASE": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}}}'
run "$DISABLED" "$DISABLED" "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "disabled both sides: exit=$RC ($OUT)"
echo "$OUT" | grep -q '^WARN|' && fail "disabled both sides: warned for a write the base disables already ($OUT)"
run "$DISABLED" "$DECLARED" "ETH1 BASE"
[ "$RC" -eq 0 ] || fail "re-enabled: exit=$RC ($OUT)"
run "$DISABLED" '{"ETH1": {}, "BASE": {}}' "ETH1 BASE"
[ "$RC" -eq 1 ] || fail "disabled then deleted: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|deletes a listed write the base disables' || fail "disabled then deleted: ETH1 not failed ($OUT)"
echo "$OUT" | grep -q '^FAIL|BASE|jsonrpc eth_sendRawTransaction|deletes a listed write the base disables' || fail "disabled then deleted: importer not failed ($OUT)"
run "$DISABLED" '{"ETH1": {"relayed_as_default": {"jsonrpc": ["eth_sendRawTransaction"]}}, "BASE": {"present": {"jsonrpc": ["eth_sendRawTransaction"]}}}' "ETH1 BASE"
[ "$RC" -eq 1 ] || fail "disabled then relayed: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|only a disabled collection has this listed write' || fail "disabled then relayed: ETH1 not failed ($OUT)"
echo "a write the base disables passes while disabled or enabled, and fails once deleted or left only in a disabled collection on a served path: OK"

run '{"ETH1": {"refused": {"jsonrpc": ["eth_blockNumber"]}}}' '{"ETH1": {}}' "ETH1"
[ "$RC" -eq 0 ] || fail "refused read dropped: exit=$RC want 0 ($OUT)"
echo "an api of a disabled collection at base is not followed (the report can't tell a write from a read there): OK"

# A write on several internal paths is one entry per path (MAG-6081).
PATHS='{"STRK": {"declared": {"jsonrpc /rpc/v0_9": ["starknet_addInvokeTransaction"], "jsonrpc /rpc/v0_10": ["starknet_addInvokeTransaction"]}, "present": {"jsonrpc /rpc/v0_9": ["starknet_addInvokeTransaction"], "jsonrpc /rpc/v0_10": ["starknet_addInvokeTransaction"]}}}'
ONE_PATH='{"STRK": {"declared": {"jsonrpc /rpc/v0_9": ["starknet_addInvokeTransaction"]}, "present": {"jsonrpc /rpc/v0_9": ["starknet_addInvokeTransaction"]}}}'
run "$PATHS" "$PATHS" "STRK"
[ "$RC" -eq 0 ] || fail "both paths: exit=$RC ($OUT)"
run "$PATHS" "$ONE_PATH" "STRK"
[ "$RC" -eq 1 ] || fail "one path dropped: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|STRK|jsonrpc /rpc/v0_10 starknet_addInvokeTransaction|no longer declares a listed write' || fail "one path dropped: not failed on its path ($OUT)"
echo "$OUT" | grep -q '/rpc/v0_9' && fail "one path dropped: failed the path that keeps it ($OUT)"
run "$ONE_PATH" '{"STRK": {"forced": {"jsonrpc /rpc/v0_10": ["starknet_addInvokeTransaction"]}}}' "STRK"
[ "$RC" -eq 1 ] || fail "forced on another path: exit=$RC want 1 ($OUT)"
run '{"STRK": {"forced": {"jsonrpc /rpc/v0_9": ["starknet_addInvokeTransaction"]}}}' '{"STRK": {"forced": {"jsonrpc /rpc/v0_9": ["starknet_addInvokeTransaction"], "jsonrpc /rpc/v0_10": ["starknet_addInvokeTransaction"]}}}' "STRK"
[ "$RC" -eq 1 ] || fail "forced on a second path: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|STRK|jsonrpc /rpc/v0_10 starknet_addInvokeTransaction|' || fail "forced on a second path: not failed ($OUT)"
echo "a write dropped from, or left non-stateful on, one internal path of several fails on that path: OK"

# On JSON-RPC a request on a path the spec doesn't serve is looked up by the api name alone, in
# every enabled collection: the bare interface (MAG-6081).
W=starknet_addInvokeTransaction
SERVED='{"STRK": {"declared": {"jsonrpc": ["'$W'"], "jsonrpc /rpc/v0_8": ["'$W'"]}, "present": {"jsonrpc": ["'$W'"], "jsonrpc /rpc/v0_8": ["'$W'"]}, "paths": {"jsonrpc": ["", "/rpc/v0_8"]}}}'
run "$SERVED" '{"STRK": {"declared": {"jsonrpc": ["'$W'"]}, "present": {"jsonrpc": ["'$W'"]}, "paths": {"jsonrpc": [""]}}}' "STRK"
[ "$RC" -eq 0 ] || fail "path retired, the bare interface keeps it: exit=$RC want 0 ($OUT)"
run "$SERVED" '{"STRK": {"paths": {"jsonrpc": [""]}}}' "STRK"
[ "$RC" -eq 1 ] || fail "path retired, nothing keeps it: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q "^FAIL|STRK|jsonrpc /rpc/v0_8 $W|no longer declares a listed write.*no longer serves this path" || fail "path retired, nothing keeps it: the path not failed ($OUT)"
echo "$OUT" | grep -q "^FAIL|STRK|jsonrpc $W|no longer declares a listed write" || fail "path retired, nothing keeps it: the bare interface not failed ($OUT)"
run "$SERVED" '{"STRK": {"declared": {"jsonrpc": ["'$W'"]}, "present": {"jsonrpc": ["'$W'"]}, "paths": {"jsonrpc": ["", "/rpc/v0_8"]}}}' "STRK"
[ "$RC" -eq 1 ] || fail "a served path drops it: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q "^FAIL|STRK|jsonrpc /rpc/v0_8 $W|no longer declares a listed write" || fail "a served path drops it: not failed ($OUT)"
echo "$OUT" | grep -q "no longer serves this path" && fail "a served path drops it: looked up at the bare interface ($OUT)"
run "$SERVED" '{"STRK": {"declared": {"jsonrpc": ["'$W'"]}, "present": {"jsonrpc": ["'$W'"]}}}' "STRK"
[ "$RC" -eq 1 ] || fail "a head report without paths: exit=$RC want 1 ($OUT)"
run "$SERVED" '{"STRK": {"present": {"jsonrpc": ["'$W'"]}, "paths": {"jsonrpc": [""]}}}' "STRK"
[ "$RC" -eq 0 ] || fail "path retired, the bare interface has it disabled: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q "^WARN|STRK|jsonrpc /rpc/v0_8 $W|disables a listed write" || fail "path retired, the bare interface has it disabled: no warning ($OUT)"
run '{"HUB": {"declared": {"tendermintrpc /x": ["broadcast_tx_sync"]}, "present": {"tendermintrpc /x": ["broadcast_tx_sync"]}}}' \
  '{"HUB": {"declared": {"tendermintrpc": ["broadcast_tx_sync"]}, "present": {"tendermintrpc": ["broadcast_tx_sync"]}, "paths": {"jsonrpc": [""]}}}' "HUB"
[ "$RC" -eq 1 ] || fail "a path on another interface: exit=$RC want 1 ($OUT)"
echo "on JSON-RPC a path the head no longer serves is looked up at the bare interface; a served path, a report without paths and other interfaces are not: OK"

run "$DECLARED" '{"ETH1": {"declared": {"jsonrpc": ["eth_sendRawTransaction"]}, "present": {"jsonrpc": ["eth_sendRawTransaction"]}}}' "ETH1"
[ "$RC" -eq 0 ] || fail "spec deleted: exit=$RC want 0 ($OUT)"
run '{"ETH1": {"error": "x"}}' '{"ETH1": {}}' "ETH1"
[ "$RC" -eq 0 ] || fail "broken at base: exit=$RC want 0 ($OUT)"
echo "a spec the head deleted, and one that did not expand at base, are not compared: OK"

set +e; "$SCRIPT" "$T/nope.json" "$T/head.json" >/dev/null 2>&1; rc=$?; set -e
[ "$rc" -eq 2 ] || fail "unreadable: exit=$rc want 2"
echo "usage: OK"
