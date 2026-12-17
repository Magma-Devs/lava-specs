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
if [ -n "${STUB_BASE_DIR:-}" ] && [ "$2" = "$STUB_BASE_DIR" ]; then
  printf '%s\n' "$STUB_BASE_FINDINGS"
  exit 0
fi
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

run "[$ELSEWHERE]" 1 -
[ "$RC" -eq 1 ] || fail "dash: exit=$RC want 1 ($OUT)"
echo "\"-\" for no affected file: OK"

# With the base tree: a finding the base has too is main's, a new one fails wherever it is.
mkdir -p "$T/base"
runb() { # head findings, base findings, then the script's affected argument
  set +e
  OUT="$(STUB_FINDINGS="$1" STUB_RC=1 STUB_BASE_DIR="$T/base" STUB_BASE_FINDINGS="$2" GITHUB_ACTIONS='' "$SCRIPT" "$T/specvalidate" "$T" "$3" "$T/base" 2>&1)"
  RC=$?
  set -e
}
runb "[$ROW]" "[$ROW]" "$T/affected.txt"
[ "$RC" -eq 0 ] || fail "on base too: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^WARN|SOLANA|solana.bad|' || fail "on base too: no warning for a reached spec ($OUT)"
echo "a finding the base has too, in a reached spec, is a warning: OK"

runb "[$ELSEWHERE]" "[$ELSEWHERE]" "$T/affected.txt"
[ "$RC" -eq 0 ] || fail "on base, unreached: exit=$RC ($OUT)"
echo "$OUT" | grep -q 'BTC' && fail "on base, unreached: printed ($OUT)"
echo "a finding the base has too, outside what the change reaches, is left out: OK"

runb "[$ROW,$ELSEWHERE]" "[$ELSEWHERE]" -
[ "$RC" -eq 1 ] || fail "new: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANA|solana.bad|' || fail "new: no FAIL ($OUT)"
echo "$OUT" | grep -q '^WARN|BTC|' || fail "new: base finding not warned with no scope ($OUT)"
echo "a finding only the head has fails; on a push (no scope) the base's are warnings: OK"

runb "[$ROW]" '[]' "$T/affected.txt"
[ "$RC" -eq 1 ] || fail "new in reached: exit=$RC want 1 ($OUT)"
SECOND='{"spec":"SOLANA","item":"solana.bad","rule":"4.1/class","reason":"rule_violation","detail":"class C7 is not a class"}'
runb "[$ROW,$SECOND]" "[$ROW]" "$T/affected.txt"
[ "$RC" -eq 1 ] || fail "second breach: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q 'C7' && echo "$OUT" | grep -q '^FAIL|SOLANA|solana.bad|4.1/class|' || fail "second breach: not failed ($OUT)"
echo "a second breach of one rule on one row is a new finding: OK"

# --not-newest: rules 4.4/source, 4.1/class and 4.1/reason are the newest release's to judge; an
# older release only notes them.
SOURCE='{"spec":"SOLANA","item":"solana.new","rule":"4.4/source","reason":"rule_violation","detail":"https://github.com/a/b/blob/v1.0/x: github.com/a/b is not on the allowlist"}'
runo() { # findings, rc, then the script's optional affected file; as a release older than the newest
  set +e
  OUT="$(STUB_FINDINGS="$1" STUB_RC="$2" GITHUB_ACTIONS='' "$SCRIPT" --not-newest "$T/specvalidate" "$T" "${@:3}" 2>&1)"
  RC=$?
  set -e
}
run "[$SOURCE]" 1 "$T/affected.txt"
[ "$RC" -eq 1 ] || fail "source, newest: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANA|solana.new|4.4/source|' || fail "source, newest: no FAIL line ($OUT)"
echo "the newest release fails on a source: OK"

runo "[$SOURCE]" 1 "$T/affected.txt"
[ "$RC" -eq 0 ] || fail "source, older: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^NOTE|SOLANA|solana.new|4.4/source|' || fail "source, older: no NOTE line ($OUT)"
echo "$OUT" | grep -q 'only the newest release judges' || fail "source, older: RESULT doesn't count the note ($OUT)"
echo "an older release only notes a source: OK"

runo "[$SOURCE]" 1
[ "$RC" -eq 0 ] || fail "source, older, no scope: exit=$RC want 0 ($OUT)"
echo "an older release only notes a source on main too: OK"

# Rules 4.1/class and 4.1/reason, a row's class and reason against the release's registry, are the
# newest release's too.
REASON='{"spec":"SOLANA","item":"solana.moved","rule":"4.1/reason","reason":"rule_violation","detail":"CHAIN_X is registered as C3 not_found: the row gives reason \"pruned\""}'
run "[$ROW,$REASON]" 1 "$T/affected.txt"
[ "$RC" -eq 1 ] || fail "class and reason, newest: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANA|solana.bad|4.1/class|' || fail "class, newest: no FAIL line ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANA|solana.moved|4.1/reason|' || fail "reason, newest: no FAIL line ($OUT)"
echo "the newest release fails on a class and a reason: OK"

runo "[$ROW,$REASON]" 1 "$T/affected.txt"
[ "$RC" -eq 0 ] || fail "class and reason, older: exit=$RC want 0 ($OUT)"
echo "$OUT" | grep -q '^NOTE|SOLANA|solana.bad|4.1/class|' || fail "class, older: no NOTE line ($OUT)"
echo "$OUT" | grep -q '^NOTE|SOLANA|solana.moved|4.1/reason|' || fail "reason, older: no NOTE line ($OUT)"
echo "$OUT" | grep -q '2 on a rule only the newest release judges' || fail "class and reason, older: RESULT doesn't count the notes ($OUT)"
echo "an older release only notes a class and a reason: OK"

# A rule of the same section stays every release's: the list is matched by rule id, not prefix.
TWO='{"spec":"SOLANA","item":"CHAIN_X","rule":"4.1/two_classes","reason":"rule_violation","detail":"CHAIN_X has two classes in the chain'"'"'s rows (C3/not_found and C3/pruned)"}'
runo "[$SOURCE,$ROW,$TWO]" 1 "$T/affected.txt"
[ "$RC" -eq 1 ] || fail "older, another rule: exit=$RC want 1 ($OUT)"
echo "$OUT" | grep -q '^FAIL|SOLANA|CHAIN_X|4.1/two_classes|' || fail "older, another rule: no FAIL line ($OUT)"
echo "$OUT" | grep -q '^NOTE|SOLANA|solana.new|4.4/source|' || fail "older, another rule: no NOTE line for the source ($OUT)"
echo "$OUT" | grep -q '^NOTE|SOLANA|solana.bad|4.1/class|' || fail "older, another rule: no NOTE line for the class ($OUT)"
runo "[$ELSEWHERE]" 1
[ "$RC" -eq 1 ] || fail "older, 4.3/status on main: exit=$RC want 1 ($OUT)"
echo "an older release still fails on every other rule: OK"

set +e
OUT="$("$SCRIPT" --newest "$T/specvalidate" "$T" 2>&1)"
RC=$?
set -e
[ "$RC" -eq 2 ] || fail "unknown option: exit=$RC want 2 ($OUT)"
echo "an unknown option: OK"

run 'not json' 2 "$T/affected.txt"
[ "$RC" -eq 2 ] || fail "unreadable: exit=$RC want 2 ($OUT)"
run '[]' 3 "$T/affected.txt"
[ "$RC" -eq 2 ] || fail "validator crash: exit=$RC want 2 ($OUT)"
echo "a validator that could not read the catalog: OK"
