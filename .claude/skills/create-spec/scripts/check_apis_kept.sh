#!/usr/bin/env bash
# check_apis_kept.sh — the fix pass never deletes an API (MAG-5390).
#
# The spec pipeline's Phase-10 fix pass edits a spec from review findings, and a finding can
# argue an API away on weak evidence. On lava-specs #173 the fix pass deleted TON's GET
# /v2 /shards because toncenter's OpenAPI document lists only /getShards; the node still
# served /shards, and the deletion was reverted by hand before merge. A real removal is a
# human edit in the PR, so the fix pass may edit an API but never delete one, in any mode.
# This guard makes that checkable.
#
#   check_apis_kept.sh <before.json> <after.json>
#       Every API in before is still in after, with the same spec index, the same
#       collection and the same name. A collection is its whole collection_data tuple
#       (api_interface, internal_path, type, add_on), the identity spec_leaves.jq gives it
#       and check_update_diff.sh compares by. An API's fields may change: disabling one is
#       the positive-evidence rule's business, not this guard's. A move and a rename count
#       as deletions, as they do in update mode: a changed verb, add_on or internal_path
#       takes the API out of its collection (the row says where it went), and so does a
#       changed collection_data for every API of that collection. The APIs a spec gets
#       without declaring them count too: each `imports` entry of a spec and each
#       `inheritance_apis` entry of a collection must still be there.
#
#   check_apis_kept.sh --fix-pass
#       Run in a checkout whose working tree holds an uncommitted fix pass over HEAD (the
#       PR's head), from its top or any directory below it. Every root *.json the working
#       tree modified or deleted is
#       checked against its HEAD copy, and a deleted file counts as one that declares no
#       API. A root JSON the fix pass created had nothing to lose. An API the PR's own
#       commits removed is already gone at HEAD, so it is not this guard's concern. Under
#       GitHub Actions each finding is also printed as an ::error annotation on its file.
#
# Exit: 0 PASS · 1 FAIL · 2 usage, a git failure or unparseable input.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LEAVES="$HERE/spec_leaves.jq"

usage() {
  echo "usage: $0 <before.json> <after.json> | $0 --fix-pass" >&2
  exit 2
}

[[ -r "$LEAVES" ]] || { echo "spec_leaves.jq not found beside $0" >&2; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/check_apis_kept.XXXXXX")
trap 'rm -rf "$T"' EXIT

PASS=()
FAIL=()
ANNOT=()

readable() {
  local f="$1"
  [[ -r "$f" ]] || { echo "cannot read: $f" >&2; echo "RESULT: FAIL (unreadable: $f)"; exit 2; }
  [[ -s "$f" ]] || { echo "INVALID_JSON | $f (empty)" >&2; echo "RESULT: FAIL (empty file: $f)"; exit 2; }
  jq empty "$f" 2>/dev/null || { echo "INVALID_JSON | $f" >&2; echo "RESULT: FAIL (invalid JSON: $f)"; exit 2; }
}

# targets <file> — every identity key spec_leaves.jq gives the file, without the |@ suffix.
targets() {
  jq -r -f "$LEAVES" "$1" | awk -F'\t' '$1 ~ /\|@$/ {sub(/\|@$/, "", $1); print $1}' | LC_ALL=C sort -u
}

# describe <collection key> — "rest GET /v2 (add_on: none)" from "rest~/v2~GET~".
describe() {
  local iface path verb addon
  IFS='~' read -r iface path verb addon <<< "$1"
  printf '%s %s %s (add_on: %s)' "${iface:-?}" "${verb:-?}" "${path:-no internal_path}" "${addon:-none}"
}

# keys <file> — the identity keys of <file>: spec_leaves.jq's, plus one S:<index>|M:<parent>
# per `imports` entry (spec_leaves.jq keys those by position, which a reorder would change).
keys() {
  { targets "$1"; jq -r '.proposal.specs[]? | .index as $i | .imports[]? | "S:\($i)|M:\(.)"' "$1"; } | LC_ALL=C sort -u
}

# compare <before> <after> <label> — adds a FAIL row per API, inheritance_apis entry or
# imports entry in before that after lacks.
compare() {
  local before="$1" after="$2" label="$3" key idx rest ck name n why other what
  keys "$before" > "$T/before.keys"
  keys "$after" > "$T/after.keys"
  # S:<index>|C:<collection>|A:<name> is an API, S:<index>|C:<collection>|I:<tuple> an
  # inheritance_apis entry, S:<index>|M:<parent> an imports entry. Field keys never end in |@.
  grep -E '^S:[^|]*\|(C:[^|]*\|[AI]:[^|]*|M:[^|]*)$' "$T/before.keys" > "$T/before.apis" || true
  n=$(grep -c '|A:' "$T/before.apis" || true)
  LC_ALL=C comm -23 "$T/before.apis" "$T/after.keys" > "$T/gone.apis"
  # Keys only after has: where a moved API went (an API another collection already had is no move).
  LC_ALL=C comm -13 "$T/before.keys" "$T/after.keys" > "$T/added.keys"
  if [[ ! -s "$T/gone.apis" ]]; then
    PASS+=("kept|$label|all $n API(s) kept, and every imports and inheritance_apis entry")
    return 0
  fi
  while IFS= read -r key; do
    idx="${key%%|*}"; idx="${idx#S:}"
    why=""
    if [[ "$key" == *"|M:"* ]]; then
      name="${key#*|M:}"
      if ! grep -qxF -- "S:$idx" "$T/after.keys"; then why="; the whole spec entry is gone"; fi
      FAIL+=("import-removed|$label|$idx|imports|the imports entry \"$name\" is missing after the fix pass, and every API inherited from it with it$why")
      ANNOT+=("$label|spec $idx: the fix pass removed the imports entry \"$name\", and every API inherited from it$why")
      continue
    fi
    rest="${key#*|C:}"; ck="${rest%%|*}"
    if ! grep -qxF -- "S:$idx" "$T/after.keys"; then
      why="; the whole spec entry is gone"
    elif ! grep -qxF -- "S:$idx|C:$ck" "$T/after.keys"; then
      why="; the whole collection is gone (removed, or its collection_data changed)"
    fi
    if [[ "$key" == *"|I:"* ]]; then
      what="the inheritance_apis entry \"$(describe "${key#*|I:}")\""
      FAIL+=("inheritance-removed|$label|$idx|$(describe "$ck")|$what is missing after the fix pass, and the APIs it inherited with it$why")
      ANNOT+=("$label|spec $idx, $(describe "$ck"): the fix pass removed $what, and the APIs it inherited$why")
      continue
    fi
    name="${key#*|A:}"
    if [[ -z "$why" ]]; then
      other=$(grep -E "^S:[^|]*\|C:[^|]*\|A:[^|]*$" "$T/added.keys" | grep -F -- "S:$idx|C:" | grep -F -- "|A:$name" \
        | awk -F'|' -v n="A:$name" '$3 == n {sub(/^C:/, "", $2); print $2; exit}' || true)
      [[ -n "$other" ]] && why="; it now sits in $(describe "$other"), and a move counts as a deletion"
    fi
    FAIL+=("api-removed|$label|$idx|$(describe "$ck")|API \"$name\" is missing after the fix pass$why")
    ANNOT+=("$label|spec $idx, $(describe "$ck"): the fix pass deleted API \"$name\"$why")
  done < "$T/gone.apis"
}

report() {
  echo "=== PASS ==="
  printf '%s\n' ${PASS[@]+"${PASS[@]}"}
  echo "=== FAIL ==="
  printf '%s\n' ${FAIL[@]+"${FAIL[@]}"}
  if [[ ${#FAIL[@]} -eq 0 ]]; then
    echo "RESULT: PASS"
    exit 0
  fi
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    local a
    for a in ${ANNOT[@]+"${ANNOT[@]}"}; do
      echo "::error file=${a%%|*}::${a#*|}. A real removal is a human edit in the PR. Refusing to commit."
    done
  fi
  echo "RESULT: FAIL (${#FAIL[@]} finding(s))"
  exit 1
}

[[ $# -ge 1 ]] || usage

if [[ "$1" == "--fix-pass" ]]; then
  [[ $# -eq 1 ]] || usage
  git rev-parse --verify --quiet HEAD >/dev/null || { echo "not a git checkout with a HEAD" >&2; exit 2; }
  # The pathspec below is relative to the current directory, and git prints the paths it finds
  # relative to the top. Run from a subdirectory, it would list no root spec and pass a fix pass
  # that deleted an API, so every git call here runs from the top of the checkout.
  top=$(git rev-parse --show-toplevel) || { echo "cannot find the top of the checkout" >&2; exit 2; }
  cd "$top" || { echo "cannot enter $top" >&2; exit 2; }
  echo '{"proposal":{"specs":[]}}' > "$T/empty.json"
  changed=$(git diff --name-only HEAD -- ':(glob)*.json') || { echo "git diff failed" >&2; exit 2; }
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    git show "HEAD:$f" > "$T/head.json" 2>/dev/null || { echo "cannot read HEAD:$f" >&2; exit 2; }
    readable "$T/head.json"
    if [[ -f "$f" ]]; then
      readable "$f"
      compare "$T/head.json" "$f" "$f"
    else
      compare "$T/head.json" "$T/empty.json" "$f"
    fi
  done <<< "$changed"
  [[ ${#PASS[@]} -gt 0 || ${#FAIL[@]} -gt 0 ]] || PASS+=("none|-|the fix pass changed no root spec JSON")
  report
fi

[[ $# -eq 2 ]] || usage
readable "$1"
readable "$2"
compare "$1" "$2" "$2"
report
