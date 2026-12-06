#!/usr/bin/env bash
# Self-test for check_spec_indexes.sh. Each case writes a spec and a body to a
# temp dir; the shapes are the ones lava-specs PR bodies actually use.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_spec_indexes.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; echo "$OUT" >&2; exit 1; }
run() { set +e; OUT=$("$SCRIPT" "$@" 2>&1); RC=$?; set -e; }
spec() { # spec <name> <INDEX>...
  local name="$1"; shift; local list="" i
  for i in "$@"; do list="$list{\"index\":\"$i\",\"api_collections\":[]},"; done
  printf '{"proposal":{"specs":[%s]}}\n' "${list%,}" > "$T/$name.json"
}
body() { cat > "$T/$1.md"; }

spec main BSX
spec main_test BSX BSXT
spec btc BTC BTCT BTCT4
spec sui SUI SUIT SUID
spec zerog 0G 0GT

body new_stale <<'EOF'
## New chain spec: Basilisk

| Field | Value |
|-------|-------|
| Chain name | Basilisk |
| Mainnet index | BSX |
| Testnet index | BSXT |
| Spec file | bsx.json |
EOF
body new_none <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | none (no public testnet answered; the spec ships mainnet only) |
EOF
body new_struck <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | ~~BSXT~~ none — ships mainnet-only (see auto-decision 6) |
EOF
body new_not_created <<'EOF'
## New chain spec: Shiden

| Mainnet index | SDN |
| Testnet index | SDNT — **not created, see auto-decision #1** |
EOF
body new_marked_up <<'EOF'
## New chain spec: Basilisk

| Mainnet index | `BSX` |
| Testnet index | **BSXT** |
EOF
body new_sui <<'EOF'
## New chain spec: Sui

| Mainnet index | SUI |
| Testnet index | SUIT |
EOF
body new_digit <<'EOF'
## New chain spec: 0G

| Mainnet index | 0G |
| Testnet index | 0GT |
EOF
body add_testnet <<'EOF'
## Add testnet: BTCT4 on Bitcoin Testnet4

| Mainnet index | BTC |
| Testnet index | BTCT4 |
EOF
body add_testnet_bad <<'EOF'
## Add testnet: BTCS on Bitcoin Signet

| Mainnet index | BTC |
| Testnet index | BTCS |
EOF
body update <<'EOF'
## Update: Bitcoin

Adds the methods the spec was missing.
EOF
body dup_rows <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Mainnet index | BSX2 |
EOF
body bad_testnet_row <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | see below |
EOF

# --- the incident: a deleted placeholder under a body that still names it --------
run "$T/main.json" --body "$T/new_stale.md"
[ "$RC" -eq 1 ] || fail "stale body vs mainnet-only file: exit=$RC want 1"
echo "$OUT" | grep -q "MISSING | BSXT" || fail "stale body: expected the MISSING BSXT row"
echo "stale-body-vs-deleted-placeholder: OK"

run "$T/main_test.json" --body "$T/new_stale.md"
[ "$RC" -eq 0 ] || fail "stale body vs file that still ships BSXT: exit=$RC want 0"
echo "body-and-file-both-name-the-testnet: OK"

# --- a body that says mainnet only ---------------------------------------------
run "$T/main.json" --body "$T/new_none.md"
[ "$RC" -eq 0 ] || fail "none body vs mainnet-only file: exit=$RC want 0"
echo "$OUT" | grep -q "claim: no testnet entry" || fail "none body: expected the no-testnet claim"
echo "none-body-vs-mainnet-only: OK"

# A fixer that puts a testnet entry back under a mainnet-only body is caught too.
run "$T/main_test.json" --body "$T/new_none.md"
[ "$RC" -eq 1 ] || fail "none body vs file with a testnet: exit=$RC want 1"
echo "$OUT" | grep -q "UNCLAIMED | BSXT" || fail "none body: expected the UNCLAIMED BSXT row"
echo "none-body-vs-readded-testnet: OK"

run "$T/main.json" --body "$T/new_struck.md"
[ "$RC" -eq 0 ] || fail "struck-through correction: exit=$RC want 0"
echo "struck-through-correction: OK"

spec sdn SDN
run "$T/sdn.json" --body "$T/new_not_created.md"
[ "$RC" -eq 0 ] || fail "'SDNT — not created' row: exit=$RC want 0 (it names no testnet)"
echo "not-created-wording: OK"

# --- formatting and index shapes ------------------------------------------------
run "$T/main_test.json" --body "$T/new_marked_up.md"
[ "$RC" -eq 0 ] || fail "backticks and bold around values: exit=$RC want 0"
echo "marked-up-values: OK"

run "$T/zerog.json" --body "$T/new_digit.md"
[ "$RC" -eq 0 ] || fail "index starting with a digit (0G): exit=$RC want 0"
echo "digit-led-index: OK"

# A new chain that ships a devnet beside the named testnet is reported, not failed.
run "$T/sui.json" --body "$T/new_sui.md"
[ "$RC" -eq 0 ] || fail "extra devnet beside a named testnet: exit=$RC want 0"
echo "$OUT" | grep -q "NOTE | SUID" || fail "extra devnet: expected a NOTE row for SUID"
echo "extra-devnet-is-a-note: OK"

# --- add-testnet: the file holds other specs too; only the named ones must be in it
run "$T/btc.json" --body "$T/add_testnet.md"
[ "$RC" -eq 0 ] || fail "add-testnet body vs multi-spec file: exit=$RC want 0"
echo "add-testnet-subset: OK"

run "$T/btc.json" --body "$T/add_testnet_bad.md"
[ "$RC" -eq 1 ] || fail "add-testnet naming an index the file lacks: exit=$RC want 1"
echo "$OUT" | grep -q "MISSING | BTCS" || fail "add-testnet: expected the MISSING BTCS row"
echo "add-testnet-missing: OK"

# --- no claim, ambiguous claims, bad input --------------------------------------
run "$T/btc.json" --body "$T/update.md"
[ "$RC" -eq 0 ] || fail "body with no index claim: exit=$RC want 0"
echo "$OUT" | grep -q "RESULT: PASS (report only)" || fail "no claim: expected report-only PASS"
echo "no-claim-reports-only: OK"

run "$T/main.json" --body "$T/dup_rows.md"
[ "$RC" -eq 2 ] || fail "two Mainnet index rows: exit=$RC want 2"
echo "duplicate-rows-unverifiable: OK"

run "$T/main.json" --body "$T/bad_testnet_row.md"
[ "$RC" -eq 2 ] || fail "testnet row naming neither an index nor none: exit=$RC want 2"
echo "unparseable-testnet-row: OK"

run "$T/main_test.json" --expect "BSX,BSXT"
[ "$RC" -eq 0 ] || fail "--expect exact match: exit=$RC want 0"
run "$T/main_test.json" --expect "BSX"
[ "$RC" -eq 1 ] || fail "--expect missing an index the file ships: exit=$RC want 1"
echo "expect-exact: OK"

printf 'not json' > "$T/broken.json"
run "$T/broken.json" --body "$T/new_none.md"
[ "$RC" -eq 2 ] || fail "invalid JSON: exit=$RC want 2"
printf '{"proposal":{}}' > "$T/shape.json"
run "$T/shape.json" --body "$T/new_none.md"
[ "$RC" -eq 2 ] || fail "no .proposal.specs: exit=$RC want 2"
echo "bad-input-fails-closed: OK"

echo "test_check_spec_indexes: all passed"
