#!/usr/bin/env bash
# Self-test for check_spec_indexes.sh. Each case writes a spec and a body to a
# temp dir; the shapes are the ones lava-specs PR bodies actually use.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_spec_indexes.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; echo "$OUT" >&2; exit 1; }
run() { set +e; OUT=$("$SCRIPT" "$@" 2>&1); RC=$?; set -e; }
spec() { # spec <name> <INDEX>...   (-INDEX ships the entry `enabled: false`)
  local name="$1"; shift; local list="" i
  for i in "$@"; do
    case "$i" in
      -*) list="$list{\"index\":\"${i#-}\",\"enabled\":false,\"api_collections\":[]}," ;;
      *)  list="$list{\"index\":\"$i\",\"api_collections\":[]}," ;;
    esac
  done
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

# --- review fixes: each case below failed (or misread) before them ---------------
spec iota IOTA IOTAT
spec xrt XRT
spec placeholder BSX -BSXT
spec btc_disabled BTC BTCT -BTCT4

# The none words count only where they open the cell or follow its index:
# here "omitted" is about the archive extension, and IOTAT is the testnet.
body new_iota_note <<'EOF'
## New chain spec: Iota

| Mainnet index | IOTA |
| Testnet index | IOTAT (archive extension omitted on testnet) |
EOF
run "$T/iota.json" --body "$T/new_iota_note.md"
[ "$RC" -eq 0 ] || fail "'IOTAT (… omitted …)' names IOTAT: exit=$RC want 0"
echo "$OUT" | grep -q "UNCLAIMED" && fail "'IOTAT (… omitted …)': read as no testnet"
echo "none-words-later-in-the-cell-are-prose: OK"

body new_not_used <<'EOF'
## New chain spec: Robonomics

| Mainnet index | XRT |
| Testnet index | XRTT — not used, testnet entry omitted |
EOF
run "$T/xrt.json" --body "$T/new_not_used.md"
[ "$RC" -eq 0 ] || fail "'XRTT — not used …' names no testnet: exit=$RC want 0"
echo "none-words-right-after-the-index: OK"

# Every index a row names is checked, not only the first.
body add_two <<'EOF'
## Add testnet: BTCT4 on Bitcoin Testnet4

| Mainnet index | BTC |
| Testnet index | BTCT4, BTCS |
EOF
run "$T/btc.json" --body "$T/add_two.md"
[ "$RC" -eq 1 ] || fail "'BTCT4, BTCS' with no BTCS in the file: exit=$RC want 1"
echo "$OUT" | grep -q "MISSING | BTCS" || fail "'BTCT4, BTCS': expected the MISSING BTCS row"
body add_two_ok <<'EOF'
## Add testnet: BTCT4 on Bitcoin Testnet4

| Mainnet index | BTC |
| Testnet index | BTCT4 and BTCT (BTCS is a later PR) |
EOF
run "$T/btc.json" --body "$T/add_two_ok.md"
[ "$RC" -eq 0 ] || fail "'BTCT4 and BTCT (…prose…)': exit=$RC want 0"
body new_two_main <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX / BSX2 |
| Testnet index | none |
EOF
run "$T/main.json" --body "$T/new_two_main.md"
[ "$RC" -eq 1 ] || fail "'BSX / BSX2' with no BSX2 in the file: exit=$RC want 1"
echo "$OUT" | grep -q "MISSING | BSX2" || fail "'BSX / BSX2': expected the MISSING BSX2 row"
echo "every-index-in-a-row: OK"

# A disabled placeholder is the incident itself: body and file agree on the index.
run "$T/placeholder.json" --body "$T/new_stale.md"
[ "$RC" -eq 1 ] || fail "new chain shipping a disabled BSXT placeholder: exit=$RC want 1"
echo "$OUT" | grep -q "DISABLED_ENTRY | BSXT" || fail "placeholder: expected the DISABLED_ENTRY BSXT row"
run "$T/btc_disabled.json" --body "$T/add_testnet.md"
[ "$RC" -eq 1 ] || fail "add-testnet adding a disabled entry: exit=$RC want 1"
echo "$OUT" | grep -q "DISABLED_ENTRY | BTCT4" || fail "add-testnet: expected the DISABLED_ENTRY BTCT4 row"
run "$T/placeholder.json" --body "$T/update.md"
[ "$RC" -eq 0 ] || fail "a body with no index claim over a file with a disabled entry: exit=$RC want 0"
echo "disabled-placeholder-entry: OK"

# A capital that starts an English word is not an index.
body new_no_testnet <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | No testnet |
EOF
run "$T/main.json" --body "$T/new_no_testnet.md"
[ "$RC" -eq 0 ] || fail "'No testnet': exit=$RC want 0"
body new_not_applicable <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | Not applicable |
EOF
run "$T/main.json" --body "$T/new_not_applicable.md"
[ "$RC" -eq 2 ] || fail "'Not applicable' names neither an index nor none: exit=$RC want 2"
echo "$OUT" | grep -q "MISSING | N " && fail "'Not applicable': read N as an index"
body new_na <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | N/A |
EOF
run "$T/main.json" --body "$T/new_na.md"
[ "$RC" -eq 0 ] || fail "'N/A': exit=$RC want 0"
echo "index-is-a-whole-token: OK"

# Every strikethrough GitHub renders, and a tilde that only means "about".
for struck in '~BSXT~ none' '<del>BSXT</del> none' '<s>BSXT</s> none'; do
  printf '## New chain spec: Basilisk\n\n| Mainnet index | BSX |\n| Testnet index | %s |\n' "$struck" > "$T/struck.md"
  run "$T/main.json" --body "$T/struck.md"
  [ "$RC" -eq 0 ] || fail "struck-through '$struck': exit=$RC want 0"
done
body new_about <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | BSXT (~2s blocks, ~24h retention) |
EOF
run "$T/main_test.json" --body "$T/new_about.md"
[ "$RC" -eq 0 ] || fail "'~2s … ~24h' is not a strikethrough: exit=$RC want 0"
echo "every-strikethrough-form: OK"

# A label with markup or a note is still the row.
# shellcheck disable=SC2016  # the backticks are markdown, not a command
for label in '**Testnet index**' 'Testnet index (added)' '`Testnet index`'; do
  printf '## New chain spec: Basilisk\n\n| Mainnet index | BSX |\n| %s | BSXT |\n' "$label" > "$T/label.md"
  run "$T/main.json" --body "$T/label.md"
  [ "$RC" -eq 1 ] || fail "label '$label' naming BSXT over a mainnet-only file: exit=$RC want 1"
  echo "$OUT" | grep -q "MISSING | BSXT" || fail "label '$label': expected the MISSING BSXT row"
done
body new_indexer <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet indexer | https://indexer.example |
EOF
run "$T/main.json" --body "$T/new_indexer.md"
[ "$RC" -eq 0 ] || fail "'Testnet indexer' is not the Testnet index row: exit=$RC want 0"
echo "decorated-labels: OK"

# A Testnet row of none speaks for the whole file only on a new-chain body.
body collections_none <<'EOF'
## Add collections: Basilisk

| Mainnet index | BSX |
| Testnet index | none |
EOF
run "$T/main_test.json" --body "$T/collections_none.md"
[ "$RC" -eq 0 ] || fail "add-collections body with a none row: exit=$RC want 0"
echo "$OUT" | grep -q "not asserted" || fail "add-collections none row: expected the not-asserted note"
echo "none-row-scope: OK"

# The row create_spec.yml writes when a requested testnet ships no entry.
body new_blocking <<'EOF'
## New chain spec: Basilisk

| Mainnet index | BSX |
| Testnet index | none (BSXT requested; every testnet RPC tried timed out, see the BLOCKING auto-decision) |
EOF
run "$T/main.json" --body "$T/new_blocking.md"
[ "$RC" -eq 0 ] || fail "'none (BSXT requested; …)' over a mainnet-only file: exit=$RC want 0"
run "$T/main_test.json" --body "$T/new_blocking.md"
[ "$RC" -eq 1 ] || fail "'none (BSXT requested; …)' over a file that ships BSXT: exit=$RC want 1"
echo "requested-but-dropped-row: OK"

echo "test_check_spec_indexes: all passed"
