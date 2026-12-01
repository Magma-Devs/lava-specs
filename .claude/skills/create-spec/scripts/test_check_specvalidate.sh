#!/usr/bin/env bash
# Tests for check_specvalidate.sh, with a stand-in for smart-router's validator that prints what
# STUB_FINDINGS holds and exits STUB_RC.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_specvalidate.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/check_specvalidate_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

cat > "$T/specvalidate" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -json ] || { echo "want -json first, got $1" >&2; exit 2; }
printf '%s\n' "$STUB_FINDINGS"
exit "$STUB_RC"
EOF
chmod +x "$T/specvalidate"
printf 'SOLANA\nSOLANAT\n' > "$T/affected.txt"

run() { # findings, rc, then the script's optional affected file
  set +e
  OUT="$(STUB_FINDINGS="$1" STUB_RC="$2" GITHUB_ACTIONS='' "$SCRIPT" "$T/specvalidate" "$T" "${@:3}" 2>&1)"
  RC=$?
  set -e
}
ROW='{"spec":"SOLANA","item":"solana.bad","rule":"4.1/class","reason":"rule_violation","detail":"class C9 is not a class"}'
ELSEWHERE='{"spec":"BTC","item":"btc.old","rule":"4.3/status","reason":"rule_violation","detail":"status 429 is decided by the status"}'

run '[]' 0 "$T/affected.txt"
[ "$RC" -eq 0 ] || fail "clean: exit=$RC ($OUT)"
echo "clean catalog: OK"

run "[$ROW]" 1 "$T/affected.txt"
[ "$RC" -eq 1 ] || fail "affected: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANA|solana.bad|4.1/class|rule_violation|' || fail "affected: no FAIL line ($OUT)"
echo "a finding in a spec the change reaches fails: OK"

run "[$ELSEWHERE]" 1 "$T/affected.txt"
[ "$RC" -eq 0 ] || fail "elsewhere: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|BTC|btc.old|' || fail "elsewhere: no WARN line ($OUT)"
echo "a finding in a spec the change doesn't reach is a warning: OK"

run "[$ELSEWHERE]" 1
[ "$RC" -eq 1 ] || fail "no scope: exit=$RC want 1 ($OUT)"
echo "with no affected file (a push to main) every finding fails: OK"

run 'not json' 2 "$T/affected.txt"
[ "$RC" -eq 2 ] || fail "unreadable: exit=$RC want 2 ($OUT)"
run '[]' 3 "$T/affected.txt"
[ "$RC" -eq 2 ] || fail "validator crash: exit=$RC want 2 ($OUT)"
echo "a validator that could not read the catalog: OK"
