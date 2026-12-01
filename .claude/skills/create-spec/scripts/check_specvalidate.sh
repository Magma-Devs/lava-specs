#!/usr/bin/env bash
# check_specvalidate.sh — runs smart-router's spec validator (cmd/specvalidate, PRD §4) over the
# catalog and fails on what it finds in the specs a change reaches (MAG-5846).
#
#   check_specvalidate.sh <specvalidate> <catalog-dir> [<affected-file>]
#
# The validator reads the whole catalog, because a section is checked against the interfaces its
# spec serves through its imports. A finding in a spec listed in affected-file (affected_specs.sh)
# fails; one elsewhere is main's, reported as a warning, so a new router rule never blocks a PR
# that didn't touch the spec it names. With no affected-file every finding fails: the push to main.
#
# Exit: 0 PASS · 1 FAIL · 2 usage, or the validator could not read the catalog.
set -euo pipefail

[[ $# -eq 2 || $# -eq 3 ]] || { echo "usage: $0 <specvalidate> <catalog-dir> [<affected-file>]" >&2; exit 2; }
SV="$1"
DIR="$2"
AFFECTED="${3:-}"
[[ -x "$SV" ]] || { echo "not executable: $SV" >&2; exit 2; }
[[ -z "$AFFECTED" || -r "$AFFECTED" ]] || { echo "cannot read: $AFFECTED" >&2; exit 2; }

set +e
findings=$("$SV" -json "$DIR" 2>"${TMPDIR:-/tmp}/specvalidate.err.$$")
rc=$?
set -e
if [[ $rc -ne 0 && $rc -ne 1 ]] || ! jq -e 'type == "array"' <<<"$findings" >/dev/null 2>&1; then
  cat "${TMPDIR:-/tmp}/specvalidate.err.$$" >&2
  rm -f "${TMPDIR:-/tmp}/specvalidate.err.$$"
  echo "RESULT: FAIL (the validator could not read $DIR, exit $rc)"
  exit 2
fi
rm -f "${TMPDIR:-/tmp}/specvalidate.err.$$"

if [[ -n "$AFFECTED" ]]; then
  scope=$(jq -R . "$AFFECTED" | jq -s -c 'map(select(length > 0))')
else
  scope=null
fi

lines=$(jq -r --argjson scope "$scope" '
  .[] | .spec as $spec
  | (if $scope == null or ($scope | index($spec)) != null then "FAIL" else "WARN" end) as $verdict
  | "\($verdict)|\(.spec)|\(.item // "")|\(.rule)|\(.reason)|\(.detail)"' <<<"$findings")

fails=0
warns=0
while IFS='|' read -r verdict spec item rule reason detail; do
  [[ -z "$verdict" ]] && continue
  echo "$verdict|$spec|$item|$rule|$reason|$detail"
  where="$spec${item:+ $item}"
  if [[ "$verdict" == FAIL ]]; then
    fails=$((fails + 1))
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::error title=specvalidate [$rule]::$where: $detail"
  else
    warns=$((warns + 1))
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning title=specvalidate [$rule], not in this change::$where: $detail"
  fi
done <<<"$lines"

if [[ $fails -gt 0 ]]; then
  echo "RESULT: FAIL ($fails finding(s) in the specs this change reaches, $warns elsewhere)"
  exit 1
fi
echo "RESULT: PASS ($warns finding(s) outside the specs this change reaches)"
