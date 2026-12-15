#!/usr/bin/env bash
# Tests for check_update_diff.sh — the declared-diff guard used by update mode.
# Asserts that every class of change is classified correctly: declared additions
# and declared drift fixes PASS; undeclared edits, deletions, identity changes
# and probe-only disables FAIL. Exits non-zero on failure.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_update_diff.sh"
F="$DIR/fixtures"

TDIR=$(mktemp -d "${TMPDIR:-/tmp}/check_update_diff_test.XXXXXX")
trap 'rm -rf "$TDIR"' EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }

# run <base> <cand> <plan> -> sets OUT and RC
run() {
  set +e
  OUT=$("$SCRIPT" "$1" "$2" "$3" 2>&1)
  RC=$?
  set -e
}

plan() { printf "$1" > "$TDIR/plan.tsv"; echo "$TDIR/plan.tsv"; }

API='S:DEMO|C:jsonrpc~~POST~|A:demo_blockNumber'
NEW='S:DEMO|C:jsonrpc~~POST~|A:demo_getProof'
EXT='S:DEMO|C:jsonrpc~~POST~|E:archive'

# 1. No change at all, empty plan -> PASS (the guard must not invent work).
: > "$TDIR/empty.tsv"
run "$F/update_base.json" "$F/update_base.json" "$TDIR/empty.tsv"
[ "$RC" -eq 0 ] || fail "noop: expected PASS, got rc=$RC"
echo "$OUT" | grep -q "RESULT: PASS" || fail "noop: no PASS line"
echo "noop: OK"

# 2. Additions declared in the plan -> PASS.
P=$(plan "ADD\t$NEW\t-\tnew method\thttps://docs/getProof\nADD\t$EXT\t-\tarchive\thttps://docs/archive\n")
run "$F/update_base.json" "$F/update_added.json" "$P"
[ "$RC" -eq 0 ] || fail "declared-add: expected PASS, got rc=$RC ($OUT)"
echo "$OUT" | grep -q "2 added" || fail "declared-add: count wrong"
echo "declared-add: OK"

# 3. The same additions with nothing declared -> FAIL, one row each.
run "$F/update_base.json" "$F/update_added.json" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] || fail "undeclared-add: expected FAIL"
[ "$(echo "$OUT" | grep -c '^undeclared-add|')" -eq 2 ] || fail "undeclared-add: expected 2 rows"
echo "undeclared-add: OK"

# 4. A declared drift fix with evidence -> PASS.
P=$(plan "MODIFY\t$API\tcompute_units\t10 -> 15\thttps://docs/cu-table\n")
run "$F/update_base.json" "$F/update_modified.json" "$P"
[ "$RC" -eq 0 ] || fail "declared-modify: expected PASS, got rc=$RC ($OUT)"
echo "$OUT" | grep -q "1 modified" || fail "declared-modify: count wrong"
echo "declared-modify: OK"

# 5. The same fix with an empty EVIDENCE column -> FAIL, and exactly once (a row
#    that was applied but rejected must not ALSO be reported as not-applied).
P=$(plan "MODIFY\t$API\tcompute_units\t10 -> 15\t\n")
run "$F/update_base.json" "$F/update_modified.json" "$P"
[ "$RC" -eq 1 ] || fail "no-evidence: expected FAIL"
echo "$OUT" | grep -q '^no-evidence|' || fail "no-evidence: missing row"
echo "$OUT" | grep -q "RESULT: FAIL (1 violation" || fail "no-evidence: expected exactly 1 violation"
echo "no-evidence: OK"

# 6. An undeclared drift fix -> FAIL. This is the PR #80 failure mode: a silent
#    value change that every other guard passes.
run "$F/update_base.json" "$F/update_modified.json" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] || fail "undeclared-modify: expected FAIL"
echo "$OUT" | grep -q '^undeclared-modify|' || fail "undeclared-modify: missing row"
echo "undeclared-modify: OK"

# 7. A deleted api -> FAIL, and no plan may authorize it.
P=$(plan "ADD\t$NEW\t-\t-\t-\n")
run "$F/update_base.json" "$F/update_removed.json" "$P"
[ "$RC" -eq 1 ] || fail "removed: expected FAIL"
echo "$OUT" | grep -q '^removed-target|' || fail "removed: missing removed-target row"
echo "removed: OK"

# 8. A renamed api is a delete + an add, and cannot be laundered as a MODIFY of
#    the name field.
P=$(plan "MODIFY\t$API\tname\trename\thttps://docs\n")
run "$F/update_base.json" "$F/update_renamed.json" "$P"
[ "$RC" -eq 1 ] || fail "rename: expected FAIL"
echo "$OUT" | grep -q '^removed-target|' || fail "rename: missing removed-target"
echo "$OUT" | grep -q '^undeclared-add|' || fail "rename: missing undeclared-add"
echo "rename: OK"

# 9. Identity/structure fields are refused even when declared with evidence.
P=$(plan "MODIFY\tS:DEMOT\timports[0]\tre-parent\thttps://docs\n")
run "$F/update_base.json" "$F/update_forbidden.json" "$P"
[ "$RC" -eq 1 ] || fail "forbidden: expected FAIL"
echo "$OUT" | grep -q '^forbidden-field|' || fail "forbidden: missing forbidden-field row"
echo "forbidden: OK"

# 10. Disabling on probe evidence alone is refused (free-tier rule); the same
#     disable with documentation evidence passes.
jq --indent 4 '(.proposal.specs[0].api_collections[0].apis[0].enabled) = false' \
  "$F/update_base.json" > "$TDIR/disabled.json"
P=$(plan "MODIFY\t$API\tenabled\tdisable\tprobe:-32601 on node1\n")
run "$F/update_base.json" "$TDIR/disabled.json" "$P"
[ "$RC" -eq 1 ] || fail "probe-disable: expected FAIL"
echo "$OUT" | grep -q '^probe-only-disable|' || fail "probe-disable: missing row"
P=$(plan "MODIFY\t$API\tenabled\tdisable\thttps://docs/removed-in-v2\n")
run "$F/update_base.json" "$TDIR/disabled.json" "$P"
[ "$RC" -eq 0 ] || fail "docs-disable: expected PASS, got rc=$RC ($OUT)"
echo "disable-evidence: OK"

# 11. A plan row that never landed in the file -> FAIL (the plan is a contract in
#     both directions).
P=$(plan "ADD\t$NEW\t-\t-\t-\n")
run "$F/update_base.json" "$F/update_base.json" "$P"
[ "$RC" -eq 1 ] || fail "not-applied: expected FAIL"
echo "$OUT" | grep -q '^not-applied|' || fail "not-applied: missing row"
echo "not-applied: OK"

# 12. Declaring the parent covers its children: one ADD row for a new collection
#     authorizes every api inside it.
jq --indent 4 '(.proposal.specs[0].api_collections) += [{
    "enabled": true,
    "collection_data": { "api_interface": "rest", "internal_path": "/v2", "type": "GET", "add_on": "" },
    "apis": [ { "name": "/status", "block_parsing": { "parser_arg": ["latest"], "parser_func": "DEFAULT" },
                "compute_units": 10, "enabled": true, "category": { "deterministic": true, "stateful": 0 } } ],
    "headers": [], "inheritance_apis": [], "parse_directives": [], "verifications": [], "extensions": []
  }]' "$F/update_base.json" > "$TDIR/newcoll.json"
P=$(plan "ADD\tS:DEMO|C:rest~/v2~GET~\t-\tnew REST surface\thttps://docs/v2\n")
run "$F/update_base.json" "$TDIR/newcoll.json" "$P"
[ "$RC" -eq 0 ] || fail "add-covers-children: expected PASS, got rc=$RC ($OUT)"
echo "add-covers-children: OK"

# 13. Malformed input fails closed rather than passing vacuously.
printf '{ not json' > "$TDIR/broken.json"
run "$F/update_base.json" "$TDIR/broken.json" "$TDIR/empty.tsv"
[ "$RC" -eq 2 ] || fail "broken-json: expected rc=2, got $RC"
echo "$OUT" | grep -q "RESULT: FAIL" || fail "broken-json: no FAIL line"
echo "broken-json: OK"

# 14. --emit seeds a plan that, once evidence is filled in, passes the guard.
"$SCRIPT" --emit "$F/update_base.json" "$F/update_added.json" \
  | grep -v '^#' | awk -F'\t' 'NF{print $1"\t"$2"\t"$3"\t"$4"\thttps://docs/evidence"}' > "$TDIR/emitted.tsv"
run "$F/update_base.json" "$F/update_added.json" "$TDIR/emitted.tsv"
[ "$RC" -eq 0 ] || fail "emit-roundtrip: expected PASS, got rc=$RC ($OUT)"
echo "emit-roundtrip: OK"

# 15. An empty candidate is refused before jq sees it: jq's exit code for zero
#     input is version-dependent (1.6 succeeds, 1.7 reports no output), so without
#     an explicit test a truncated-to-nothing spec reads as "everything removed".
: > "$TDIR/empty.json"
run "$F/update_base.json" "$TDIR/empty.json" "$TDIR/empty.tsv"
[ "$RC" -eq 2 ] || fail "empty-json: expected rc=2, got $RC"
echo "$OUT" | grep -q "RESULT: FAIL" || fail "empty-json: did not fail closed"
echo "empty-json: OK"

# The `errors` section (MAG-4898): rows and shapes are keyed by id. Update mode may refresh a
# row only as the plan declares it, with the node software's source pinned to a tag or commit;
# it may never drop a row, the section, a write verdict or write_rows.
ERR='{"schema_version":1,
  "shapes":[{"id":"demo.rest","interface":"rest","code":"/code","message":"/message","source":"https://github.com/example/node/blob/v1.0.0/rest.go"}],
  "rows":[
    {"id":"demo.one","interface":"jsonrpc","code":-32001,"error":"CHAIN_STATE_PRUNED","source":"https://github.com/example/node/blob/v1.0.0/errors.go"},
    {"id":"demo.two","interface":"jsonrpc","contains":"not found","error":"CHAIN_DEMO_NOT_FOUND","class":"C3","reason":"not_found","source":"https://github.com/example/node/blob/v1.0.0/errors.go"},
    {"id":"demo.three","interface":"jsonrpc","code":-32010,"error":"CHAIN_DEMO_LIMIT","class":"C2","source":"https://github.com/example/node/blob/v1.0.0/errors.go"}]}'
EB="$TDIR/errors_base.json"
jq --argjson e "$ERR" '.proposal.specs[0].errors = $e' "$F/update_base.json" > "$EB"
SRC="https://github.com/example/node/blob/v2.0.0/errors.go"
R1='S:DEMO|X:errors|R:demo.one'
R2='S:DEMO|X:errors|R:demo.two'
SX='S:DEMO|X:errors'
# mutate <name> <jq filter on the base> -> path of the candidate
mutate() { jq "$2" "$EB" > "$TDIR/errors_$1.json"; echo "$TDIR/errors_$1.json"; }
# expect <label> <rc> <cand> <plan text> [<row prefix that must appear>]
expect() {
  run "$EB" "$3" "$(plan "$4")"
  [ "$RC" -eq "$2" ] || fail "$1: exit=$RC want $2 ($OUT)"
  if [ -n "${5:-}" ]; then echo "$OUT" | grep -qF "$5" || fail "$1: missing '$5' ($OUT)"; fi
  echo "$1: OK"
}
E0=.proposal.specs[0].errors

expect "errors untouched" 0 "$EB" ''
C=$(mutate changed "$E0.rows[0].code = -32002")
expect "errors undeclared edit" 1 "$C" '' "undeclared-modify|$R1|'code'"
expect "errors declared edit" 0 "$C" "MODIFY\t$R1\tcode\trow fix\t$SRC\n"
expect "errors probe evidence" 1 "$C" "MODIFY\t$R1\tcode\trow fix\tprobe:-32002 on node1\n" "errors-evidence|$R1"
# A source names the code a reviewer checked: a branch moves, so a URL that names no tag or
# commit isn't one.
expect "errors unpinned evidence" 1 "$C" "MODIFY\t$R1\tcode\trow fix\thttps://github.com/example/node/blob/main/errors.go\n" "errors-evidence|$R1"
expect "errors evidence off the repository" 1 "$C" "MODIFY\t$R1\tcode\trow fix\thttps://docs.example.com/errors\n" "errors-evidence|$R1"
C=$(mutate bumped "$E0.rows[0].source = \"$SRC\"")
expect "errors source bumped" 0 "$C" "MODIFY\t$R1\tsource\tv1 -> v2\t$SRC\n"
C=$(mutate branch "$E0.rows[0].source = \"https://github.com/example/node/blob/master/errors.go\"")
expect "errors source moved to a branch" 1 "$C" "MODIFY\t$R1\tsource\tto master\t$SRC\n" "errors-source|$R1"
expect "errors section dropped" 1 "$(mutate dropped "del($E0)")" '' "removed-target|$SX"
expect "errors row removed" 1 "$(mutate rowgone "del($E0.rows[1])")" '' "removed-target|$R2"

# Inserting a row is the ADD's to declare, with its place in the section's own rows (the first
# matching row wins), and its own source as EVIDENCE. The rows already there keep their order,
# so no row_order change is reported.
NEWROW="{\"id\":\"demo.new\",\"interface\":\"jsonrpc\",\"code\":-32020,\"error\":\"CHAIN_DEMO_LIMIT\",\"class\":\"C2\",\"source\":\"$SRC\"}"
NR="$SX|R:demo.new"
C=$(mutate inserted "$E0.rows |= .[0:1] + [$NEWROW] + .[1:]")
expect "errors row inserted" 0 "$C" "ADD\t$NR\tafter:demo.one\tnew code\t$SRC\n"
expect "errors row inserted, the same place named twice" 0 "$C" "ADD\t$NR\tbefore:demo.two\tnew code\t$SRC\n"
expect "errors row inserted, no place" 1 "$C" "ADD\t$NR\t-\tnew code\t$SRC\n" "errors-placement|$NR|FIELD says '-', but it landed at after:demo.one"
expect "errors row inserted, wrong place" 1 "$C" "ADD\t$NR\tfirst\tnew code\t$SRC\n" "errors-placement|$NR"
expect "errors row inserted, no source" 1 "$C" "ADD\t$NR\tafter:demo.one\tnew code\t-\n" "errors-evidence|$NR"
expect "errors row inserted, another source" 1 "$C" "ADD\t$NR\tafter:demo.one\tnew code\thttps://github.com/example/node/blob/v3.0.0/errors.go\n" "errors-evidence|$NR|EVIDENCE"
C=$(mutate unpinned "$E0.rows += [$NEWROW | .source = \"https://github.com/example/node/blob/develop/errors.go\"]")
expect "errors row added with a branch source" 1 "$C" "ADD\t$NR\tlast\tnew code\thttps://github.com/example/node/blob/develop/errors.go\n" "errors-source|$NR"
C=$(mutate nosource "$E0.rows += [$NEWROW | del(.source)]")
expect "errors row added with no source" 1 "$C" "ADD\t$NR\tlast\tnew code\t$SRC\n" "errors-source|$NR"
# Place decides which replies a row reads: code -32010 with "too many" is the specific row and
# must run before demo.three, which matches -32010 alone. Appended after it, it never matches.
SPECIFIC="{\"id\":\"demo.too_many\",\"interface\":\"jsonrpc\",\"code\":-32010,\"contains\":\"too many\",\"error\":\"CHAIN_DEMO_LIMIT\",\"class\":\"C2\",\"source\":\"$SRC\"}"
NS="$SX|R:demo.too_many"
C=$(mutate specific_first "$E0.rows |= .[0:2] + [$SPECIFIC] + .[2:]")
expect "errors specific row before the general one" 0 "$C" "ADD\t$NS\tbefore:demo.three\tbefore the code-only row\t$SRC\n"
C=$(mutate specific_last "$E0.rows += [$SPECIFIC]")
expect "errors specific row after the general one" 1 "$C" "ADD\t$NS\tbefore:demo.three\tbefore the code-only row\t$SRC\n" "errors-placement|$NS|FIELD says 'before:demo.three', but it landed at after:demo.three"
# A place names the row right next to it once every added row is in, so only one row can be
# `last`: two rows appended at the end chain, after:<the section's last row>, then after:<the first>.
ROW_A="{\"id\":\"demo.a\",\"interface\":\"jsonrpc\",\"code\":-32030,\"error\":\"CHAIN_DEMO_LIMIT\",\"class\":\"C2\",\"source\":\"$SRC\"}"
ROW_B="{\"id\":\"demo.b\",\"interface\":\"jsonrpc\",\"code\":-32031,\"error\":\"CHAIN_DEMO_LIMIT\",\"class\":\"C2\",\"source\":\"$SRC\"}"
C=$(mutate two_appended "$E0.rows += [$ROW_A, $ROW_B]")
expect "errors two rows appended, chained" 0 "$C" "ADD\t$SX|R:demo.a\tafter:demo.three\tappended\t$SRC\nADD\t$SX|R:demo.b\tafter:demo.a\tappended\t$SRC\n"
expect "errors two rows appended, both last" 1 "$C" "ADD\t$SX|R:demo.a\tlast\tappended\t$SRC\nADD\t$SX|R:demo.b\tlast\tappended\t$SRC\n" "errors-placement|$SX|R:demo.a|FIELD says 'last', but it landed at after:demo.three"
# A shape has a place too: the first shape that applies wins. --emit seeds a shape's place.
SHAPE="{\"id\":\"demo.broadcast\",\"interface\":\"rest\",\"methods\":[\"POST /tx\"],\"when\":{\"at\":\"/code\",\"not\":0},\"code\":\"/code\",\"message\":\"/log\",\"source\":\"$SRC\"}"
NSH="$SX|SH:demo.broadcast"
C=$(mutate shape_first "$E0.shapes |= [$SHAPE] + .")
expect "errors shape inserted" 0 "$C" "ADD\t$NSH\tbefore:demo.rest\tthe broadcast path first\t$SRC\n"
expect "errors shape inserted, wrong place" 1 "$C" "ADD\t$NSH\tlast\tthe broadcast path first\t$SRC\n" "errors-placement|$NSH|FIELD says 'last', but it landed at first"
"$SCRIPT" --emit "$EB" "$C" | grep -qF "$(printf 'ADD\t%s\tfirst\t-\t%s' "$NSH" "$SRC")" || fail "errors shape emit: no place seeded"
echo "errors shape emit: OK"
expect "errors shape inserted, another source" 1 "$C" "ADD\t$NSH\tbefore:demo.rest\tthe broadcast path first\thttps://github.com/example/node/blob/v3.0.0/rest.go\n" "errors-evidence|$NSH|EVIDENCE"
C=$(mutate shape_branch "$E0.shapes += [$SHAPE | .source = \"https://github.com/example/node/blob/develop/rest.go\"]")
expect "errors shape added with a branch source" 1 "$C" "ADD\t$NSH\tlast\ta branch\t$SRC\n" "errors-source|$NSH"

# A section the plan adds whole keeps its rows in the order written; each row's source is pinned.
run "$F/update_base.json" "$EB" "$(plan "ADD\t$SX\t-\tthe section\t$SRC\n")"
[ "$RC" -eq 0 ] || fail "errors section added: exit=$RC ($OUT)"
echo "errors section added: OK"
jq "$E0.rows[2].source = \"https://github.com/example/node/blob/master/errors.go\"" "$EB" > "$TDIR/errors_section_branch.json"
run "$F/update_base.json" "$TDIR/errors_section_branch.json" "$(plan "ADD\t$SX\t-\tthe section\t$SRC\n")"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "errors-source|$SX|R:demo.three" || fail "errors section added, a branch source: exit=$RC ($OUT)"
echo "errors section added, a branch source: OK"
jq "del($E0.schema_version)" "$EB" > "$TDIR/errors_section_unversioned.json"
run "$F/update_base.json" "$TDIR/errors_section_unversioned.json" "$(plan "ADD\t$SX\t-\tthe section\t$SRC\n")"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "errors-schema-version|$SX|" || fail "errors section added, no schema_version: exit=$RC ($OUT)"
echo "errors section added, no schema_version: OK"
jq "$E0.schema_version = 2" "$EB" > "$TDIR/errors_section_v2.json"
run "$F/update_base.json" "$TDIR/errors_section_v2.json" "$(plan "ADD\t$SX\t-\tthe section\t$SRC\n")"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "errors-schema-version|$SX|an added section has \"schema_version\": 1, the version the router reads, not 2" || fail "errors section added, schema_version 2: exit=$RC ($OUT)"
echo "errors section added, schema_version 2: OK"

# --emit seeds an insertion's place and source, and no row_order MODIFY.
C=$(mutate inserted "$E0.rows |= .[0:1] + [$NEWROW] + .[1:]")
"$SCRIPT" --emit "$EB" "$C" > "$TDIR/errors_emitted.tsv"
grep -q 'row_order' "$TDIR/errors_emitted.tsv" && fail "errors emit: an insertion seeded a row_order MODIFY"
grep -qF "$(printf 'ADD\t%s\tafter:demo.one\t-\t%s' "$NR" "$SRC")" "$TDIR/errors_emitted.tsv" || fail "errors emit: no place or source seeded ($(cat "$TDIR/errors_emitted.tsv"))"
run "$EB" "$C" "$TDIR/errors_emitted.tsv"
[ "$RC" -eq 0 ] || fail "errors emit roundtrip: exit=$RC ($OUT)"
echo "errors emit: OK"

# --research: the rows update mode adds are the error-rows researcher's, as written.
printf '%s' "{\"rows\": [$NEWROW], \"shapes\": [], \"placement\": {\"demo.new\": \"after:demo.one\"}}" > "$TDIR/research_same.json"
jq '.rows[0].code = -32021' "$TDIR/research_same.json" > "$TDIR/research_other.json"
printf '%s' '{"rows": [], "shapes": []}' > "$TDIR/research_none.json"
P=$(plan "ADD\t$NR\tafter:demo.one\tnew code\t$SRC\n")
research() {  # research <label> <rc> <research file> [<row prefix>]
  set +e; OUT=$("$SCRIPT" --research "$3" "$EB" "$C" "$P" 2>&1); RC=$?; set -e
  [ "$RC" -eq "$2" ] || fail "$1: exit=$RC want $2 ($OUT)"
  if [ -n "${4:-}" ]; then echo "$OUT" | grep -qF "$4" || fail "$1: missing '$4' ($OUT)"; fi
  echo "$1: OK"
}
research "errors research copy" 0 "$TDIR/research_same.json" "researched|$NR"
research "errors research, the row edited" 1 "$TDIR/research_other.json" "errors-copy|$NR"
research "errors research, a row nobody researched" 1 "$TDIR/research_none.json" "errors-not-researched|$NR"
# The research's place is the row's FIELD, and a row it gives no place fails.
jq '.placement["demo.new"] = "before:demo.three"' "$TDIR/research_same.json" > "$TDIR/research_placed.json"
research "errors research, FIELD not the research's place" 1 "$TDIR/research_placed.json" "errors-placement|$NR|FIELD says 'after:demo.one', but the research places it at 'before:demo.three'"
jq 'del(.placement)' "$TDIR/research_same.json" > "$TDIR/research_unplaced.json"
research "errors research, no place" 1 "$TDIR/research_unplaced.json" "errors-placement|$NR|the research file gives it no placement"
# A shape is copied as researched too.
C=$(mutate shape_first "$E0.shapes |= [$SHAPE] + .")
P=$(plan "ADD\t$NSH\tbefore:demo.rest\tthe broadcast path first\t$SRC\n")
printf '%s' "{\"rows\": [], \"shapes\": [$SHAPE], \"placement\": {\"demo.broadcast\": \"before:demo.rest\"}}" > "$TDIR/research_shape.json"
research "errors research, a shape copy" 0 "$TDIR/research_shape.json" "researched|$NSH"
jq '.shapes[0].message = "/msg"' "$TDIR/research_shape.json" > "$TDIR/research_shape_other.json"
research "errors research, the shape edited" 1 "$TDIR/research_shape_other.json" "errors-copy|$NSH"
# A section the plan adds whole holds the research's rows and shapes in its order (the first
# matching row wins), leaving out any it doesn't add, and nothing but schema_version, rows and
# shapes.
jq '{rows: .proposal.specs[0].errors.rows, shapes: .proposal.specs[0].errors.shapes}' "$EB" > "$TDIR/research_section.json"
jq '.rows |= reverse' "$TDIR/research_section.json" > "$TDIR/research_section_reversed.json"
PS=$(plan "ADD\t$SX\t-\tthe section\t$SRC\n")
section() {  # section <label> <rc> <research file> <candidate> [<expected line>]
  set +e; OUT=$("$SCRIPT" --research "$3" "$F/update_base.json" "$4" "$PS" 2>&1); RC=$?; set -e
  [ "$RC" -eq "$2" ] || fail "$1: exit=$RC want $2 ($OUT)"
  if [ -n "${5:-}" ]; then echo "$OUT" | grep -qF "$5" || fail "$1: missing '$5' ($OUT)"; fi
  echo "$1: OK"
}
section "errors research section, in order" 0 "$TDIR/research_section.json" "$EB"
section "errors research section, another order" 1 "$TDIR/research_section_reversed.json" "$EB" "errors-order|$SX|its rows run demo.one,demo.two,demo.three, but the research orders them demo.three,demo.two,demo.one"
jq "del($E0.rows[1])" "$EB" > "$TDIR/errors_section_two.json"
section "errors research section, a candidate left out" 0 "$TDIR/research_section.json" "$TDIR/errors_section_two.json"
jq "$E0.plain_text = {\"methods\": [\"eth_call\"]}" "$EB" > "$TDIR/errors_section_plain.json"
section "errors research section, a key the research has none of" 1 "$TDIR/research_section.json" "$TDIR/errors_section_plain.json" "errors-copy|$SX|an added section carries schema_version, rows and shapes only; it also has plain_text"

# --pinned reads a URL the way the rules above do.
"$SCRIPT" --pinned \
  https://github.com/anza-xyz/agave/blob/v2.1.0/rpc-client-api/src/custom_error.rs \
  https://github.com/XRPLF/rippled/blob/3.4.1/src/libxrpl/protocol/TER.cpp \
  "https://github.com/near/nearcore/blob/2.3.0/chain/jsonrpc-primitives/src/types/blocks.rs#L12" \
  https://github.com/ton-blockchain/ton/blob/v2024.10/tonlib/tonlib/TonlibClient.cpp \
  https://github.com/example/node/blob/0123456789abcdef0123456789abcdef01234567/errors.go \
  https://github.com/example/node/blob/deadbeefcafe/errors.go \
  https://gitlab.com/example/group/node/-/blob/v1.2.3/errors.go \
  https://raw.githubusercontent.com/example/node/v1.2.3/errors.go > /dev/null \
  || fail "pinned: a pinned URL was refused"
for u in https://github.com/example/node/blob/main/errors.go \
         https://github.com/cosmos/cosmos-sdk/blob/v0.50.x/types/errors/errors.go \
         https://github.com/example/node/blob/v1.2.3 \
         http://github.com/example/node/blob/v1.2.3/errors.go \
         https://docs.example.com/errors; do
  "$SCRIPT" --pinned "$u" > /dev/null && fail "pinned: $u read as pinned"
done
echo "pinned: OK"

expect "errors duplicate id" 1 "$(mutate dup "$E0.rows[1].id = \"demo.one\"")" '' "duplicate-identity|$R1"
expect "errors missing id" 1 "$(mutate noid "del($E0.rows[1].id)")" '' "missing-identity|$SX|R:"

C=$(mutate reordered "$E0.rows |= reverse")
expect "errors undeclared reorder" 1 "$C" '' "undeclared-modify|$SX|'row_order'"
expect "errors declared reorder" 0 "$C" "MODIFY\t$SX\trow_order\tthe specific row first\t$SRC\n"

# A C3 row corrected to C5 drops its reason: declarable. Dropping any other field is not.
C=$(mutate c5 "$E0.rows[1].class = \"C5\" | del($E0.rows[1].reason)")
expect "errors reason dropped, declared" 0 "$C" "MODIFY\t$R2\tclass\tnode at fault\t$SRC\nMODIFY\t$R2\treason\tC5 has none\t$SRC\n"
expect "errors reason dropped, undeclared" 1 "$C" "MODIFY\t$R2\tclass\tnode at fault\t$SRC\n" "undeclared-modify|$R2|'reason'"
expect "errors source dropped" 1 "$(mutate nosrc "del($E0.rows[1].source)")" '' "removed-field|$R2|field 'source'"

# Never in update mode, declared or not: disabling a row, a write verdict, a change to a row
# that has one, inherit, and an ADD that carries any of them.
expect "errors disable" 1 "$(mutate disabled "$E0.rows[1].disabled = true")" \
  "MODIFY\t$R2\tdisabled\toff\t$SRC\n" "forbidden-field|$R2|'disabled'"
jq "$E0.rows[0].write = \"took_it\"" "$EB" > "$TDIR/write_base.json"
jq '.proposal.specs[0].errors.rows[0].code = -32002' "$TDIR/write_base.json" > "$TDIR/write_changed.json"
run "$TDIR/write_base.json" "$TDIR/write_changed.json" "$(plan "MODIFY\t$R1\tcode\trow fix\t$SRC\n")"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "write-row|$R1" || fail "errors write row: exit=$RC ($OUT)"
echo "errors write row: OK"
C=$(mutate addwrite "$E0.rows += [$NEWROW + {\"write\": \"refused_it\"}]")
expect "errors ADD with a write verdict" 1 "$C" "ADD\t$NR\tlast\tnew code\t$SRC\n" "forbidden-add|$NR|'write'"
C=$(mutate adddisabled "$E0.rows += [{\"id\": \"demo.parent_row\", \"disabled\": true}]")
expect "errors ADD of a disabled row" 1 "$C" "ADD\t$SX|R:demo.parent_row\tlast\tdrop it\t$SRC\n" "forbidden-add|$SX|R:demo.parent_row|'disabled'"
jq '(.proposal.specs[] | select(.index == "DEMOT")).errors = {"schema_version": 1, "inherit": false}' "$EB" > "$TDIR/errors_inherit.json"
expect "errors ADD of inherit" 1 "$TDIR/errors_inherit.json" "ADD\tS:DEMOT|X:errors\t-\tno rows\t$SRC\n" "forbidden-add|S:DEMOT|X:errors|'inherit'"
# A new spec gets its family's rows through its imports: an ADD of a spec that carries a copied
# section fails, as add-testnet's guard does.
C=$(mutate newspec '.proposal.specs += [{"index": "DEMONEW", "name": "demo new", "enabled": true, "imports": ["DEMO"], "errors": .proposal.specs[0].errors, "api_collections": []}]')
expect "errors copied into a new spec" 1 "$C" "ADD\tS:DEMONEW\t-\tnew spec\thttps://docs/new\n" "new-spec-errors|S:DEMONEW"

expect "errors shape edit" 0 "$(mutate shape "$E0.shapes[0].message = \"/error/message\"")" \
  "MODIFY\t$SX|SH:demo.rest\tmessage\tthe node moved it\t$SRC\n"
# interface and methods are sets: written as one name or as a list, in any order, they read alike.
expect "errors interface as a list" 0 "$(mutate iflist "$E0.rows[0].interface = [\"jsonrpc\"]")" ''

# Parse directives are keyed the way the router merges them (smart-router
# types/spec/combinable.go, ParseDirective.Differeniator): SUBSCRIBE and
# UNSUBSCRIBE by tag + "_" + api_name, every other tag by the tag alone. Keyed by
# the tag alone, a collection with two subscription methods read as one identity
# declared twice, and the guard refused all 27 specs on main that have one
# (FVM among them: PR #228).
PDS='(.proposal.specs[0].api_collections[0].parse_directives)'
PK='S:DEMO|C:jsonrpc~~POST~|P:'
pd() { jq --indent 4 "$PDS $2" "$3" > "$TDIR/pd_$1.json"; echo "$TDIR/pd_$1.json"; }
SUBS=$(pd subs '+= [{"function_tag": "SUBSCRIBE", "api_name": "demo_subscribe"},
                   {"function_tag": "UNSUBSCRIBE", "api_name": "demo_unsubscribe"},
                   {"function_tag": "SUBSCRIBE", "api_name": "demo_watch"}]' "$F/update_base.json")
run "$SUBS" "$SUBS" "$TDIR/empty.tsv"
[ "$RC" -eq 0 ] || fail "two subscriptions: expected PASS, got rc=$RC ($OUT)"
echo "two subscriptions: OK"
run "$SUBS" "$(pd nowatch '|= map(select(.api_name != "demo_watch"))' "$SUBS")" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "removed-target|${PK}SUBSCRIBE_demo_watch" \
  || fail "subscription removed: exit=$RC ($OUT)"
echo "subscription removed: OK"
run "$SUBS" "$(pd other '+= [{"function_tag": "SUBSCRIBE", "api_name": "demo_other"}]' "$SUBS")" \
  "$(plan "ADD\t${PK}SUBSCRIBE_demo_other\t-\tnew stream\thttps://docs/subscribe\n")"
[ "$RC" -eq 0 ] || fail "subscription added: expected PASS, got rc=$RC ($OUT)"
echo "subscription added: OK"
# The same method twice is still one identity declared twice.
run "$SUBS" "$(pd twice '+= [{"function_tag": "SUBSCRIBE", "api_name": "demo_watch"}]' "$SUBS")" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "duplicate-identity|${PK}SUBSCRIBE_demo_watch|" \
  || fail "subscription twice: exit=$RC ($OUT)"
echo "subscription twice: OK"
# UNSUBSCRIBE is keyed the same way: two unsubscribe methods are two identities,
# and the same one twice is still a duplicate.
UNSUBS=$(pd unsubs '+= [{"function_tag": "UNSUBSCRIBE", "api_name": "demo_unwatch"}]' "$SUBS")
run "$UNSUBS" "$UNSUBS" "$TDIR/empty.tsv"
[ "$RC" -eq 0 ] || fail "two unsubscriptions: expected PASS, got rc=$RC ($OUT)"
echo "two unsubscriptions: OK"
run "$UNSUBS" "$(pd untwice '+= [{"function_tag": "UNSUBSCRIBE", "api_name": "demo_unwatch"}]' "$UNSUBS")" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "duplicate-identity|${PK}UNSUBSCRIBE_demo_unwatch|" \
  || fail "unsubscription twice: exit=$RC ($OUT)"
echo "unsubscription twice: OK"
# A subscription directive's api_name is part of its identity, so correcting it is
# a removal of the old key, which update mode refuses whatever the plan declares
# (phase1b-update.md): that fix goes through a hand-written PR.
run "$SUBS" "$(pd subrename '|= map(if .api_name == "demo_watch" then .api_name = "demo_watch2" else . end)' "$SUBS")" \
  "$(plan "MODIFY\t${PK}SUBSCRIBE_demo_watch\tapi_name\tthe node renamed it\thttps://docs/watch\n")"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "removed-target|${PK}SUBSCRIBE_demo_watch" \
  || fail "subscription api_name change: exit=$RC ($OUT)"
echo "subscription api_name change: OK (refused as a removal)"
# UNSUBSCRIBE_ALL is keyed by its tag alone, as the router merges it
# (combinable.go: only SUBSCRIBE and UNSUBSCRIBE carry the api_name), so two of
# them in one collection are one identity declared twice, whatever their names.
run "$SUBS" "$(pd unsuball '+= [{"function_tag": "UNSUBSCRIBE_ALL", "api_name": "demo_unsubscribe_all"},
                               {"function_tag": "UNSUBSCRIBE_ALL", "api_name": "demo_unwatch_all"}]' "$SUBS")" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "duplicate-identity|${PK}UNSUBSCRIBE_ALL|" \
  || fail "UNSUBSCRIBE_ALL twice: exit=$RC ($OUT)"
echo "UNSUBSCRIBE_ALL twice: OK (keyed by tag)"
# Any other tag is keyed by the tag alone, as the router merges it: a second
# GET_BLOCKNUM is a duplicate whatever its api_name, and correcting the api_name
# of the one there is stays a declared MODIFY.
run "$F/update_base.json" "$(pd blocknum2 '+= [{"function_tag": "GET_BLOCKNUM", "api_name": "demo_height"}]' "$F/update_base.json")" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "duplicate-identity|${PK}GET_BLOCKNUM|" \
  || fail "GET_BLOCKNUM twice: exit=$RC ($OUT)"
echo "GET_BLOCKNUM twice: OK"
run "$F/update_base.json" "$(pd rename '[0].api_name = "demo_height"' "$F/update_base.json")" \
  "$(plan "MODIFY\t${PK}GET_BLOCKNUM\tapi_name\tthe node renamed it\thttps://docs/height\n")"
[ "$RC" -eq 0 ] || fail "GET_BLOCKNUM api_name fix: expected PASS, got rc=$RC ($OUT)"
echo "GET_BLOCKNUM api_name fix: OK"

# PR #228, on the catalogue's own filecoin.json. FVM's jsonrpc collection declares
# SUBSCRIBE for Filecoin.EthSubscribe and Filecoin.ChainNotify and UNSUBSCRIBE for
# Filecoin.EthUnsubscribe. The router reads a request's directive by its api_name
# (GetParseDirective), and its websocket manager serves ChainNotify as a
# subscription only because of that directive. FVMT declares none of its own and
# gets all three through its import of FVM.
ROOT="$(cd "$DIR/../../../.." && pwd)"
FC="$ROOT/filecoin.json"
[ -r "$FC" ] && [ -r "$ROOT/ethereum.json" ] || fail "filecoin: catalogue not found under $ROOT"
run "$FC" "$FC" "$TDIR/empty.tsv"
[ "$RC" -eq 0 ] || fail "filecoin as is: expected PASS, got rc=$RC ($OUT)"
echo "filecoin as is: OK"
jq --indent 4 '(.proposal.specs[] | select(.index == "FVM") | .api_collections[]
                 | select(.collection_data.api_interface == "jsonrpc") | .parse_directives)
               |= map(select(.api_name != "Filecoin.ChainNotify"))' "$FC" > "$TDIR/fvm_nochainnotify.json"
run "$FC" "$TDIR/fvm_nochainnotify.json" "$TDIR/empty.tsv"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF 'removed-target|S:FVM|C:jsonrpc~~POST~|P:SUBSCRIBE_Filecoin.ChainNotify' \
  || fail "filecoin ChainNotify directive dropped: exit=$RC ($OUT)"
echo "filecoin ChainNotify directive dropped: OK"

# A spec's jsonrpc directives in the order the router holds them after import
# expansion: its own first, then each import's whose merge key it lacks
# (CombineWithOthers, CombineUnique). Prints "<api_name> <tag>" per directive.
directives() {  # $1 = spec index
  jq -n -r --arg idx "$1" '
    def ckey: .collection_data
      | "\(.api_interface // "")~\(.internal_path // "")~\(.type // "")~\(.add_on // "")";
    def dkey: if .function_tag == "SUBSCRIBE" or .function_tag == "UNSUBSCRIBE"
              then "\(.function_tag)_\(.api_name // "")" else .function_tag end;
    def effective($by; $i; $ck):
      ($by[$i] // error("spec not loaded: \($i)")) as $s
      | reduce (($s.imports // [])[] as $imp | effective($by; $imp; $ck)[]) as $d
          ([ $s.api_collections[]? | select(.enabled == true and ckey == $ck) | .parse_directives[]? ];
           if any(.[]; dkey == ($d | dkey)) then . else . + [$d] end);
    ([inputs.proposal.specs[]] | map({(.index): .}) | add) as $by
    | effective($by; $idx; "jsonrpc~~POST~")[] | "\(.api_name // "-") \(.function_tag)"' \
    "$FC" "$ROOT/ethereum.json"
}
for s in FVM FVMT; do
  D=$(directives "$s") || fail "filecoin $s: could not expand its directives"
  # A request's directive: the first one with its api_name (GetParseDirective).
  for want in "Filecoin.ChainNotify SUBSCRIBE" "Filecoin.EthSubscribe SUBSCRIBE" "Filecoin.EthUnsubscribe UNSUBSCRIBE"; do
    got=$(echo "$D" | awk -v a="${want% *}" '$1 == a {print $1 " " $2; exit}')
    [ "$got" = "$want" ] || fail "filecoin $s: ${want% *} has '${got:-no directive}', want '$want'"
  done
  echo "filecoin $s subscription directives: OK"
done

# An api ADDED disabled is a disable (a child's override of a method its parent
# serves, or a stub that refuses one): its ADD needs a URL, like a true->false
# MODIFY. '-' and probe evidence fail; an api added enabled may still use '-'.
OFF='S:DEMO|C:jsonrpc~~POST~|A:demo_sendBundle'
jq --indent 4 '(.proposal.specs[0].api_collections[0].apis) += [(.proposal.specs[0].api_collections[0].apis[0] | .name = "demo_sendBundle" | .enabled = false)]' \
  "$F/update_base.json" > "$TDIR/added_disabled.json"
P=$(plan "ADD\t$OFF\t-\toverride\t-\n")
run "$F/update_base.json" "$TDIR/added_disabled.json" "$P"
[ "$RC" -eq 1 ] || fail "disabled-add '-': expected FAIL, got rc=$RC"
echo "$OUT" | grep -qF "disabled-add-evidence|$OFF|" || fail "disabled-add '-': missing disabled-add-evidence row ($OUT)"
P=$(plan "ADD\t$OFF\t-\toverride\tprobe:-32601 on node1\n")
run "$F/update_base.json" "$TDIR/added_disabled.json" "$P"
[ "$RC" -eq 1 ] || fail "disabled-add probe: expected FAIL, got rc=$RC"
echo "$OUT" | grep -qF "disabled-add-evidence|$OFF|" || fail "disabled-add probe: missing disabled-add-evidence row"
P=$(plan "ADD\t$OFF\t-\toverride\thttps://github.com/org/node/blob/v1.2.3/rpc/api.go#L10\n")
run "$F/update_base.json" "$TDIR/added_disabled.json" "$P"
[ "$RC" -eq 0 ] || fail "disabled-add URL: expected PASS, got rc=$RC ($OUT)"
jq --indent 4 '(.proposal.specs[0].api_collections[0].apis[-1].enabled) = true' "$TDIR/added_disabled.json" > "$TDIR/added_enabled.json"
P=$(plan "ADD\t$OFF\t-\tnew method\t-\n")
run "$F/update_base.json" "$TDIR/added_enabled.json" "$P"
[ "$RC" -eq 0 ] || fail "enabled-add '-': expected PASS, got rc=$RC ($OUT)"
# An api that leaves "enabled" out is disabled in the router (Api.Enabled is false
# when absent), so its ADD needs a URL too.
jq --indent 4 '(.proposal.specs[0].api_collections[0].apis[-1]) |= del(.enabled)' "$TDIR/added_disabled.json" > "$TDIR/added_noenabled.json"
P=$(plan "ADD\t$OFF\t-\toverride\t-\n")
run "$F/update_base.json" "$TDIR/added_noenabled.json" "$P"
[ "$RC" -eq 1 ] || fail "no-enabled add '-': expected FAIL, got rc=$RC"
echo "$OUT" | grep -qF "disabled-add-evidence|$OFF|" || fail "no-enabled add '-': missing disabled-add-evidence row ($OUT)"
echo "disabled-add-evidence: OK"

echo "ALL TESTS PASSED"
