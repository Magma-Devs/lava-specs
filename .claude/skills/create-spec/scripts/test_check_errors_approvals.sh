#!/usr/bin/env bash
# Tests for check_errors_approvals.sh: each kind of change names the roles it needs, and the check
# counts only a listed owner's approval of the current head.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check_errors_approvals.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/check_errors_approvals_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

mkdir -p "$T/base" "$T/head"
SRC='"source":"https://example.invalid/node/v1/errors.go"'
SECTION='{"schema_version":1,
  "shapes":[{"id":"demo.shape","interface":"rest","code":"/code",'"$SRC"'}],
  "rows":[
    {"id":"demo.pruned","interface":"jsonrpc","code":-32001,"error":"CHAIN_STATE_PRUNED",'"$SRC"'},
    {"id":"demo.read","interface":"jsonrpc","scope":"read","contains":"not found","error":"CHAIN_DEMO_NOT_FOUND","class":"C3","reason":"not_found",'"$SRC"'},
    {"id":"demo.bad_params","interface":"jsonrpc","code":-32602,"error":"CHAIN_DEMO_BAD_PARAMS","class":"C2",'"$SRC"'}]}'
specfile() { jq -n --argjson e "$1" '{proposal: {specs: [{index: "DEMO", errors: $e}]}}'; }
specfile "$SECTION" > "$T/base/demo.json"

# needs <jq edit of the section> -> NEEDS (the lines); an empty edit leaves the section as is.
needs() {
  jq --indent 2 ".proposal.specs[0].errors |= ($1)" "$T/base/demo.json" > "$T/head/demo.json"
  NEEDS="$("$SCRIPT" needs "$T/base" "$T/head" demo.json)"
}
has() { echo "$NEEDS" | grep -q "^$1|DEMO|$2|" || fail "$3: no $1 line for '$2' (got: $NEEDS)"; }
hasnt() { echo "$NEEDS" | grep -q "^$1|" && fail "$2: unexpected $1 line ($NEEDS)"; return 0; }

needs '.'
[ -z "$NEEDS" ] || fail "unchanged: $NEEDS"
echo "an unchanged section needs nothing: OK"

needs '.rows += [{"id":"demo.new","interface":"jsonrpc","code":-32099,"error":"CHAIN_DEMO_BRAND_NEW","class":"C5",'"$SRC"'}]'
has rnd demo.new "new verdict"; has write_safety demo.new "new verdict"; hasnt product "new verdict"
echo "a new verdict needs R&D, and write-safety for a row that can read a write: OK"

needs '(.rows[] | select(.id == "demo.bad_params") | .reason) = "over_limit"'
has rnd demo.bad_params "reason"
needs '(.rows[] | select(.id == "demo.bad_params") | .reason) = "invalid"'
hasnt rnd "C2's default reason written out"
echo "a reason change needs R&D; writing out C2's default reason does not: OK"

needs '.rows |= map(if .id == "demo.read" then .id = "demo.read_renamed" | .class = "C1" | del(.reason) else . end)'
has rnd demo.read_renamed "renamed row, class changed"
echo "$NEEDS" | grep -q '^rnd|DEMO|demo.read_renamed|renamed from demo.read, class or reason C3/not_found -> C1/none$' || fail "renamed row: wrong line ($NEEDS)"
needs '.rows |= map(if .id == "demo.read" then .id = "demo.read_renamed" else . end)'
[ -z "$NEEDS" ] || fail "renamed read row, same class: $NEEDS"
needs '.rows |= map(if .id == "demo.bad_params" then .id = "demo.params" | .reason = "over_limit" else . end)'
has rnd demo.params "renamed row, reason changed"
echo "a renamed row whose class or reason changes needs R&D (MAG-6081); a rename alone does not: OK"

needs '.shapes[0].code = "/error/code"'
has rnd "" "shape"; has write_safety "" "shape"
echo "a shape change needs R&D and write-safety: OK"

needs '(.rows[] | select(.id == "demo.pruned") | .write) = "took_it"'
has product demo.pruned "write"; has write_safety demo.pruned "write"; hasnt rnd "write"
needs '.write_rows = ["jsonrpc"]'
has product "" "write_rows"; hasnt write_safety "write_rows"
echo "a write verdict or write_rows needs product: OK"

needs '(.rows[] | select(.id == "demo.read") | .contains) = "no such block"'
[ -z "$NEEDS" ] || fail "read row matcher: $NEEDS"
echo "a read-only row's matcher change needs no approval here (spec owners review it): OK"

needs '(.rows[] | select(.id == "demo.pruned") | .contains) = "pruned"'
has write_safety demo.pruned "matcher"; hasnt rnd "matcher"
needs '.rows |= reverse'
has write_safety "" "reorder"
needs '.rows += [{"id":"demo.parent_row","disabled":true}]'
has write_safety demo.parent_row "disabling entry"
echo "a matcher, a reorder or a disabling entry on a row that can read a write needs write-safety: OK"

rm "$T/head/demo.json"
NEEDS="$("$SCRIPT" needs "$T/base" "$T/head" demo.json)"
has write_safety demo.pruned "dropped file"; hasnt product "dropped file"
NEEDS="$("$SCRIPT" needs "$T/base" "$T/head" README.md compatibility.json)"
[ -z "$NEEDS" ] || fail "not specs: $NEEDS"
echo "a spec file that goes away, and files that are not specs: OK"

needs '.rows += [{"id":"demo.parent_row","disabled":true}]'
has product demo.parent_row "disabling entry, product"
echo "a disabling entry also needs product (the parent row it removes may give a write): OK"

# What changes the rows a chain inherits: inherit, plain_text and imports, on their own catalog.
mkdir -p "$T/b2" "$T/h2"
cat2() { # dir, then index:imports(comma):errors-json triples as separate args
  local dir="$1"; shift
  printf '%s\n' "$@" | jq -R 'split("|") | {index: .[0], imports: ((.[1] // "") | split(",") | map(select(length > 0)))} + (if (.[2] // "") == "" then {} else {errors: (.[2] | fromjson)} end)' \
    | jq -s '{proposal: {specs: .}}' > "$dir/specs.json"
}
needs2() { NEEDS="$("$SCRIPT" needs "$T/b2" "$T/h2" specs.json)"; }
has2() { echo "$NEEDS" | grep -q "^$1|$2|" || fail "$3: no $1 line for $2 (got: $NEEDS)"; }
PARENT='PARENT||{"schema_version":1,"rows":[{"id":"parent.row","interface":"jsonrpc","code":-32000,"error":"CHAIN_STATE_PRUNED","source":"s"}]}'

cat2 "$T/b2" "$PARENT" 'CANTO|PARENT|{"schema_version":1,"inherit":false}'
cat2 "$T/h2" "$PARENT" 'CANTO|PARENT|{"schema_version":1}'
needs2
for role in rnd product write_safety; do has2 $role CANTO "inherit false removed"; done
echo "removing \"inherit\": false (the chain gains its parents' rows) needs every role: OK"

cat2 "$T/b2" "$PARENT" 'CANTO|PARENT|{"schema_version":1}'
cat2 "$T/h2" "$PARENT" 'CANTO|PARENT|{"schema_version":1,"plain_text":["GET /status"]}'
needs2
has2 rnd CANTO "plain_text"; has2 write_safety CANTO "plain_text"
echo "$NEEDS" | grep -q '^product|' && fail "plain_text: unexpected product ($NEEDS)"
echo "a plain_text change needs R&D and write-safety: OK"

# Declaring plain_text, [] included, opts the chain and its importers in (smart-router PRD revision
# 16), so presence counts as a change: absent and [] are not the same.
cat2 "$T/b2" "$PARENT"
cat2 "$T/h2" 'PARENT||{"schema_version":1,"plain_text":[],"rows":[{"id":"parent.row","interface":"jsonrpc","code":-32000,"error":"CHAIN_STATE_PRUNED","source":"s"}]}'
needs2
has2 rnd PARENT "plain_text [] declared"; has2 write_safety PARENT "plain_text [] declared"
echo "$NEEDS" | grep -q '^rnd|PARENT||plain_text \[\] is declared: ' || fail "plain_text [] declared: wrong line ($NEEDS)"
echo "$NEEDS" | grep -q '^product|' && fail "plain_text [] declared: unexpected product ($NEEDS)"
cat2 "$T/b2" 'CANTO||{"schema_version":1,"plain_text":["GET /status"]}'
cat2 "$T/h2" 'CANTO||{"schema_version":1}'
needs2
has2 rnd CANTO "plain_text removed"; has2 write_safety CANTO "plain_text removed"
echo "$NEEDS" | grep -q '^rnd|CANTO||plain_text \["GET /status"\] is removed: ' || fail "plain_text removed: wrong line ($NEEDS)"
cat2 "$T/b2" 'CANTO||{"schema_version":1,"plain_text":[]}'
cat2 "$T/h2" 'CANTO||{"schema_version":1,"plain_text":[]}'
needs2
[ -z "$NEEDS" ] || fail "plain_text [] kept: $NEEDS"
cat2 "$T/b2" 'CANTO||{"schema_version":1}'
cat2 "$T/h2" 'CANTO||{"schema_version":1,"rows":[]}'
needs2
[ -z "$NEEDS" ] || fail "plain_text absent on both sides: $NEEDS"
echo "declaring plain_text, [] included, or removing it needs R&D and write-safety; keeping it needs nothing: OK"

cat2 "$T/b2" "$PARENT" 'KID||'
cat2 "$T/h2" "$PARENT" 'KID|PARENT|'
needs2
for role in rnd product write_safety; do has2 $role KID "import of a sectioned parent"; done
cat2 "$T/b2" 'PLAIN||' 'KID||'
cat2 "$T/h2" 'PLAIN||' 'KID|PLAIN|'
needs2
[ -z "$NEEDS" ] || fail "import of a parent with no section: $NEEDS"
cat2 "$T/b2" "$PARENT" 'MID|PARENT|' 'KID|MID|'
cat2 "$T/h2" "$PARENT" 'MID|PARENT|' 'KID||'
needs2
for role in rnd product write_safety; do has2 $role KID "dropping an import whose closure has a section"; done
echo "an imports change asks every role when either closure carries a section, and nobody otherwise: OK"

# A new spec: it inherits its imports' rows and shapes, so it asks every role when they carry any.
jq -n '{proposal: {specs: [{index: "BARE"}]}}' > "$T/base/bare.json"
cp "$T/base/bare.json" "$T/head/bare.json"
specfile "$SECTION" > "$T/head/demo.json"
jq -n '{proposal: {specs: [{index: "NEWKID", imports: ["DEMO"]}]}}' > "$T/head/newkid.json"
NEEDS="$("$SCRIPT" needs "$T/base" "$T/head" newkid.json)"
echo "$NEEDS" | grep -q '^rnd|NEWKID||a new spec imports' && echo "$NEEDS" | grep -q '^product|NEWKID|' && echo "$NEEDS" | grep -q '^write_safety|NEWKID|' || fail "new spec under a section: $NEEDS"
jq -n '{proposal: {specs: [{index: "NEWBARE", imports: ["BARE"]}]}}' > "$T/head/newbare.json"
NEEDS="$("$SCRIPT" needs "$T/base" "$T/head" newbare.json)"
[ -z "$NEEDS" ] || fail "new spec under no section: $NEEDS"
rm -f "$T/head/newkid.json" "$T/head/newbare.json" "$T/base/bare.json" "$T/head/bare.json"
echo "a new spec that inherits rows asks every role; one that inherits none asks nothing: OK"

# check
printf 'product|DEMO|demo.pruned|write may_have_run -> took_it\n' > "$T/needs.txt"
echo '{"product": ["omer"], "rnd": []}' > "$T/owners.json"
review() { jq -n --arg u "$1" --arg s "$2" --arg c "$3" --arg t "$4" '{user: {login: $u}, state: $s, commit_id: $c, submitted_at: $t}'; }
checkrun() { # role, reviews as JSON objects
  local role="$1"; shift
  printf '%s\n' "$@" | jq -s . > "$T/reviews.json"
  set +e
  OUT="$(GITHUB_ACTIONS='' "$SCRIPT" check "$role" "$T/needs.txt" "$T/owners.json" "$T/reviews.json" HEAD1 2>&1)"
  RC=$?
  set -e
}
checkrun rnd
[ "$RC" -eq 0 ] || fail "not needed: exit=$RC ($OUT)"
printf 'rnd|DEMO|x|y\n' >> "$T/needs.txt"; checkrun rnd
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q advisory || fail "advisory: exit=$RC ($OUT)"
echo "not needed, or needed with nobody listed yet (advisory): PASS: OK"

checkrun product "$(review omer APPROVED HEAD1 2026-12-01T10:00:00Z)"
[ "$RC" -eq 0 ] || fail "approved: exit=$RC ($OUT)"
checkrun product "$(review omer APPROVED OLD 2026-12-01T10:00:00Z)"
[ "$RC" -eq 1 ] || fail "stale approval: exit=$RC want 1 ($OUT)"
checkrun product "$(review someone APPROVED HEAD1 2026-12-01T10:00:00Z)"
[ "$RC" -eq 1 ] || fail "unlisted approver: exit=$RC want 1 ($OUT)"
checkrun product "$(review omer APPROVED HEAD1 2026-12-01T10:00:00Z)" "$(review omer CHANGES_REQUESTED HEAD1 2026-12-01T11:00:00Z)"
[ "$RC" -eq 1 ] || fail "later changes requested: exit=$RC want 1 ($OUT)"
checkrun product "$(review omer APPROVED HEAD1 2026-12-01T10:00:00Z)" "$(review omer COMMENTED HEAD1 2026-12-01T11:00:00Z)"
[ "$RC" -eq 0 ] || fail "later comment: exit=$RC want 0 ($OUT)"
echo "only a listed owner's latest review, approving the current head, counts: OK"
