#!/usr/bin/env bash
# Tests for check_boot_matrix.sh, with a stand-in for bootmatrix that prints STUB_HEAD for the head
# tree and STUB_BASE for the tree at STUB_BASE_DIR, and exits STUB_RC.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_boot_matrix.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/check_boot_matrix_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

cat > "$T/bootmatrix" <<'EOF'
#!/usr/bin/env bash
[ $# -eq 2 ] || { echo "want DIR and CHAINS-FILE, got $*" >&2; exit 2; }
[ "$2" = "${STUB_WANT_CHAINS:--}" ] || { echo "want chains ${STUB_WANT_CHAINS:--}, got $2" >&2; exit 2; }
if [ -n "${STUB_BASE_DIR:-}" ] && [ "$1" = "$STUB_BASE_DIR" ]; then
  printf '%s\n' "$STUB_BASE"
  exit 0
fi
echo "booting $1" >&2
printf '%s\n' "$STUB_HEAD"
exit "${STUB_RC:-0}"
EOF
chmod +x "$T/bootmatrix"
mkdir -p "$T/head/.github/ci/bootmatrix" "$T/base"

BOOTS='{"chain":"SOLANA","interface":"jsonrpc","outcome":"boots"}'
DROP='{"chain":"SOLANAT","interface":"jsonrpc","outcome":"fallback","reason":"dependency_invalid","findings":[{"spec":"SOLANA","item":"solana.bad","rule":"4.1/class","reason":"rule_violation","detail":"class C9 is not a class"}]}'
DROP_RULE='{"chain":"SOLANAT","interface":"jsonrpc","outcome":"fallback","reason":"rule_violation","findings":[]}'
FAILS='{"chain":"SEP1","interface":"","outcome":"fails","error":"spec expand failed: imported spec unknown: GONE\nsecond line"}'
ABSENT='{"chain":"OLD","interface":"","outcome":"absent"}'
chains() { printf '{"chains": [%s]}' "$(IFS=,; echo "$*")"; }

run() { # head report, then the script's arguments after the router
  local head="$1"
  shift
  set +e
  OUT="$(STUB_HEAD="$head" STUB_BASE="${BASE_REPORT:-}" STUB_BASE_DIR="$T/base" STUB_RC="${RC_STUB:-0}" \
    STUB_WANT_CHAINS="${WANT_CHAINS:--}" GITHUB_ACTIONS='' "$SCRIPT" "$T/bootmatrix" v1.8.0 "$T/head" "$@" 2>&1)"
  RC=$?
  set -e
}
declare_() { printf '{"declared": [%s]}' "$1" > "$T/head/.github/ci/bootmatrix/declared.json"; }
undeclare() { rm -f "$T/head/.github/ci/bootmatrix/declared.json"; }

run "$(chains "$BOOTS" "$ABSENT")"
[ "$RC" -eq 0 ] || fail "clean: exit=$RC ($OUT)"
echo "$OUT" | grep -q '^RESULT: PASS (1 endpoint(s) of 2 chain(s) boot on smart-router v1.8.0' || fail "clean: summary ($OUT)"
echo "every endpoint boots, and a deleted chain is not booted: OK"

run '{"chains": []}'
[ "$RC" -eq 0 ] || fail "no chain: exit=$RC ($OUT)"
run '{}'
[ "$RC" -eq 0 ] || fail "no chains key: exit=$RC ($OUT)"
echo "$OUT" | grep -q '^RESULT: PASS (0 endpoint(s) of 0 chain(s)' || fail "no chains key: summary ($OUT)"
echo "a change that reaches no chain passes: OK"

printf 'SOLANA\nSOLANAT\n' > "$T/chains.txt"
WANT_CHAINS="$T/chains.txt" run "$(chains "$BOOTS")" "$T/chains.txt"
[ "$RC" -eq 0 ] || fail "chains file: exit=$RC ($OUT)"
echo "the chains file reaches bootmatrix: OK"

run "$(chains "$BOOTS" "$DROP")"
[ "$RC" -eq 1 ] || fail "drop: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANAT|jsonrpc|fallback|dependency_invalid|SOLANA solana.bad \[4.1/class\] class C9 is not a class$' || fail "drop: no FAIL line ($OUT)"
echo "a dropped section fails, naming the findings: OK"

declare_ '{"chain":"SOLANAT","reason":"dependency_invalid","routers":["v1.8.0"],"why":"SOLANA row fixed in the next release"}'
run "$(chains "$BOOTS" "$DROP")"
[ "$RC" -eq 0 ] || fail "declared: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^DECLARED|SOLANAT|jsonrpc|fallback|dependency_invalid|SOLANA row fixed in the next release$' || fail "declared: no DECLARED line ($OUT)"
echo "a drop declared for this router passes: OK"

declare_ '{"chain":"SOLANAT","reason":"dependency_invalid","why":"every release"}'
run "$(chains "$DROP")"
[ "$RC" -eq 0 ] || fail "declared, no routers: exit=$RC want 0 ($OUT)"
echo "a declaration with no routers covers every release: OK"

declare_ '{"chain":"SOLANAT","reason":"dependency_invalid","routers":["v1.9.0"],"why":"another release"}'
run "$(chains "$DROP")"
[ "$RC" -eq 1 ] || fail "declared elsewhere: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q 'WARN|SOLANAT' && fail "declared elsewhere: stale warning for another router ($OUT)"
echo "a drop declared for another router only fails: OK"

declare_ '{"chain":"SOLANAT","reason":"rule_violation","why":"another reason"}'
run "$(chains "$DROP")"
[ "$RC" -eq 1 ] || fail "other reason: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^WARN|SOLANAT||declared|rule_violation|' || fail "other reason: no stale warning ($OUT)"
echo "a declaration for another reason fails the drop, and is itself stale: OK"

declare_ '{"chain":"SOLANAT","reason":"dependency_invalid","interface":"rest","why":"rest only"}'
run "$(chains "$DROP")"
[ "$RC" -eq 1 ] || fail "other interface: exit=$RC want 1 ($OUT)"
echo "a declaration for another interface fails the drop: OK"

declare_ '{"chain":"SOLANA","reason":"rule_violation","routers":["v1.8.0"],"why":"fixed since"}'
run "$(chains "$BOOTS")"
[ "$RC" -eq 0 ] || fail "stale: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|SOLANA||declared|rule_violation|boots with its errors section on smart-router v1.8.0: the declaration can go (fixed since)$' || fail "stale: no warning ($OUT)"
echo "a declaration for a chain that keeps its section is a warning: OK"

declare_ '{"chain":"SOLANAT","reason":"dependency_invalid","why":"not booted here"}'
printf 'SOLANA\n' > "$T/solana.txt"
WANT_CHAINS="$T/solana.txt" run "$(chains "$BOOTS")" "$T/solana.txt"
[ "$RC" -eq 0 ] || fail "unbooted: exit=$RC ($OUT)"
echo "$OUT" | grep -q 'WARN' && fail "unbooted: a declaration for a chain not booted warned ($OUT)"
echo "a declaration for a chain this run didn't boot says nothing: OK"

run "$(chains "$BOOTS")"
[ "$RC" -eq 0 ] || fail "gone, every chain: exit=$RC ($OUT)"
echo "$OUT" | grep -q '^WARN|SOLANAT||declared|dependency_invalid|the catalog has no SOLANAT: the declaration can go (not booted here)$' || fail "gone, every chain: no warning ($OUT)"
declare_ '{"chain":"OLD","reason":"dependency_invalid","why":"deleted"}'
printf 'OLD\nSOLANA\n' > "$T/old.txt"
WANT_CHAINS="$T/old.txt" run "$(chains "$BOOTS" "$ABSENT")" "$T/old.txt"
[ "$RC" -eq 0 ] || fail "gone, absent: exit=$RC ($OUT)"
echo "$OUT" | grep -q '^WARN|OLD||declared|dependency_invalid|the catalog has no OLD: the declaration can go (deleted)$' || fail "gone, absent: no warning ($OUT)"
echo "a declaration for a chain the catalog lacks is a warning: OK"

declare_ '{"chain":"SOLANA","reason":"dependency_invalid","interface":"rest","why":"rest only"}'
run "$(chains "$BOOTS")"
[ "$RC" -eq 0 ] || fail "unserved: exit=$RC ($OUT)"
echo "$OUT" | grep -q '^WARN|SOLANA|rest|declared|dependency_invalid|SOLANA serves no rest interface: the declaration can go (rest only)$' || fail "unserved: no warning ($OUT)"
declare_ '{"chain":"SEP1","reason":"dependency_invalid","interface":"jsonrpc","why":"interfaces unknown"}'
run "$(chains "$FAILS")"
echo "$OUT" | grep -q '^WARN|SEP1|jsonrpc|declared' && fail "unserved, chain doesn't expand: warned ($OUT)"
undeclare
echo "a declaration for an interface the chain doesn't serve is a warning, unless its interfaces aren't known: OK"

declare_ '{"chain":"SOLANAT","reason":"dependency_invalid"}'
run "$(chains "$DROP")"
[ "$RC" -eq 2 ] || fail "no why: exit=$RC want 2 ($OUT)"
echo '{"declared": {}}' > "$T/head/.github/ci/bootmatrix/declared.json"
run "$(chains "$DROP")"
[ "$RC" -eq 2 ] || fail "not a list: exit=$RC want 2 ($OUT)"
echo "{" > "$T/head/.github/ci/bootmatrix/declared.json"
run "$(chains "$DROP")"
[ "$RC" -eq 2 ] || fail "not JSON: exit=$RC want 2 ($OUT)"
echo "declarations without a why, not a list, or not JSON stop the check: OK"
undeclare

BOOT_MATRIX_DECLARED="$T/elsewhere.json"
printf '{"declared": [{"chain":"SOLANAT","reason":"dependency_invalid","why":"from the env"}]}' > "$BOOT_MATRIX_DECLARED"
export BOOT_MATRIX_DECLARED
run "$(chains "$DROP")"
[ "$RC" -eq 0 ] || fail "env declarations: exit=$RC want 0 ($OUT)"
unset BOOT_MATRIX_DECLARED
echo "BOOT_MATRIX_DECLARED names the declarations: OK"

BASE_REPORT="$(chains "$DROP")" run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 0 ] || fail "on base too: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|SOLANAT|jsonrpc|fallback|dependency_invalid|' || fail "on base too: no warning ($OUT)"
echo "a drop the base has too, same reason, is a warning: OK"

BASE_REPORT="$(chains "$DROP_RULE")" run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 1 ] || fail "base other reason: exit=$RC want 1 ($OUT)"
echo "a drop the base has for another reason fails: OK"

mkdir -p "$T/base/.github/ci/bootmatrix"
printf '{"declared": [{"chain":"SOLANAT","reason":"dependency_invalid","why":"base declares it"}]}' > "$T/base/.github/ci/bootmatrix/declared.json"
BASE_REPORT="$(chains "$DROP")" run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 1 ] || fail "declaration removed: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANAT|jsonrpc|fallback|dependency_invalid|the base declares this drop and the change removes the declaration: ' || fail "declaration removed: no FAIL line ($OUT)"
declare_ '{"chain":"SOLANAT","reason":"dependency_invalid","why":"kept"}'
BASE_REPORT="$(chains "$DROP")" run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 0 ] || fail "declaration kept: exit=$RC want 0 ($OUT)"
undeclare
echo '{' > "$T/base/.github/ci/bootmatrix/declared.json"
BASE_REPORT="$(chains "$BOOTS")" run "$(chains "$BOOTS")" - "$T/base"
[ "$RC" -eq 2 ] || fail "base declarations not JSON: exit=$RC want 2 ($OUT)"
rm -rf "$T/base/.github"
echo "removing a declaration the chain still needs fails, though the base drops it too: OK"

run "$(chains "$FAILS")"
[ "$RC" -eq 1 ] || fail "fails: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SEP1||fails||spec expand failed: imported spec unknown: GONE second line$' || fail "fails: no FAIL line on one line ($OUT)"
declare_ '{"chain":"SEP1","reason":"fails","why":"no declaration covers it"}'
run "$(chains "$FAILS")"
[ "$RC" -eq 1 ] || fail "fails declared: exit=$RC want 1 ($OUT)"
undeclare
echo "a chain that doesn't boot fails, and no declaration covers it: OK"

BASE_REPORT="$(chains "$FAILS")" run "$(chains "$FAILS")" - "$T/base"
[ "$RC" -eq 0 ] || fail "fails on base: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|SEP1||fails||' || fail "fails on base: no warning ($OUT)"
echo "a chain that doesn't boot on the base either is a warning: OK"

# Each declaration and base entry counts for its own chain and interface only.
OTHER_DROP='{"chain":"OTHER","interface":"jsonrpc","outcome":"fallback","reason":"dependency_invalid","findings":[]}'
DROP_REST='{"chain":"SOLANAT","interface":"rest","outcome":"fallback","reason":"dependency_invalid","findings":[]}'
OTHER_FAILS='{"chain":"OTHER","interface":"","outcome":"fails","error":"spec expand failed"}'
FAILS_REST='{"chain":"SEP1","interface":"rest","outcome":"fails","error":"parser refused"}'
FAILS_JSONRPC='{"chain":"SEP1","interface":"jsonrpc","outcome":"fails","error":"parser refused"}'

declare_ '{"chain":"OTHER","reason":"dependency_invalid","why":"another chain"}'
run "$(chains "$DROP")"
[ "$RC" -eq 1 ] || fail "declared for another chain: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANAT|jsonrpc|fallback|dependency_invalid|' || fail "declared for another chain: no FAIL line ($OUT)"
undeclare
echo "a declaration for another chain doesn't cover a drop: OK"

BASE_REPORT="$(chains "$OTHER_DROP")" run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 1 ] || fail "base drops another chain: exit=$RC want 1 ($OUT)"
BASE_REPORT="$(chains "$DROP_REST")" run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 1 ] || fail "base drops another interface: exit=$RC want 1 ($OUT)"
echo "a drop the base has on another chain, or on another interface, leaves this one failing: OK"

mkdir -p "$T/base/.github/ci/bootmatrix"
printf '{"declared": [{"chain":"OTHER","reason":"dependency_invalid","why":"base declares another chain"}]}' > "$T/base/.github/ci/bootmatrix/declared.json"
BASE_REPORT="$(chains "$DROP")" run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 0 ] || fail "base declares another chain: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|SOLANAT|jsonrpc|fallback|dependency_invalid|' || fail "base declares another chain: no warning ($OUT)"
rm -rf "$T/base/.github"
echo "the base declaring another chain leaves a drop the base has too a warning: OK"

BASE_REPORT="$(chains "$OTHER_FAILS")" run "$(chains "$FAILS")" - "$T/base"
[ "$RC" -eq 1 ] || fail "base fails another chain: exit=$RC want 1 ($OUT)"
BASE_REPORT="$(chains "$FAILS_REST")" run "$(chains "$FAILS_JSONRPC")" - "$T/base"
[ "$RC" -eq 1 ] || fail "base fails another interface: exit=$RC want 1 ($OUT)"
echo "a chain that doesn't boot fails, though another chain or another interface doesn't boot on the base: OK"

run '{"error": "bundled spec files failed to load {files:bad.json}"}'
[ "$RC" -eq 1 ] || fail "bundle: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|||bundle||bundled spec files failed to load' || fail "bundle: no FAIL line ($OUT)"
BASE_REPORT='{"error": "bundled spec files failed to load {files:bad.json}"}' run '{"error": "bundled spec files failed to load {files:bad.json}"}' - "$T/base"
[ "$RC" -eq 1 ] || fail "bundle on base too: exit=$RC want 1 ($OUT)"
echo "a bundle that doesn't load fails, on the base too: OK"

BASE_REPORT='{"error": "bundled spec files failed to load"}' run "$(chains "$DROP")" - "$T/base"
[ "$RC" -eq 1 ] || fail "base bundle broken: exit=$RC want 1 ($OUT)"
echo "a base that doesn't load excuses nothing at head: OK"

RC_STUB=2 run "$(chains "$BOOTS")"
[ "$RC" -eq 2 ] || fail "bootmatrix failed: exit=$RC want 2 ($OUT)"
echo "$OUT" | grep -q 'booting' || fail "bootmatrix failed: its log not shown ($OUT)"
run 'not json'
[ "$RC" -eq 2 ] || fail "not json: exit=$RC want 2 ($OUT)"
echo "bootmatrix failing or printing no report stops the check, with its log: OK"

set +e
"$SCRIPT" "$T/bootmatrix" v1.8.0 > /dev/null 2>&1; [ $? -eq 2 ] || fail "usage: missing catalog"
"$SCRIPT" "$T/nope" v1.8.0 "$T/head" > /dev/null 2>&1; [ $? -eq 2 ] || fail "usage: no binary"
"$SCRIPT" "$T/bootmatrix" v1.8.0 "$T/head" "$T/nope.txt" > /dev/null 2>&1; [ $? -eq 2 ] || fail "usage: no chains file"
"$SCRIPT" "$T/bootmatrix" v1.8.0 "$T/head" - "$T/nope" > /dev/null 2>&1; [ $? -eq 2 ] || fail "usage: no base dir"
set -e
echo "usage errors exit 2: OK"

echo "ALL TESTS PASSED"
