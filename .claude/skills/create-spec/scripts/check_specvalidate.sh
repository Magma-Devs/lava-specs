#!/usr/bin/env bash
# check_specvalidate.sh — runs smart-router's spec validator (cmd/specvalidate, PRD §4) over the
# catalog and fails on what a change introduces (MAG-5846).
#
#   check_specvalidate.sh [--not-newest] <specvalidate> <catalog-dir> [<affected-file>|- [<base-dir>]]
#
# The validator reads the whole catalog, because a section is checked against the interfaces its
# spec serves through its imports.
#
# With base-dir (the change's base tree), the validator runs there too, and a finding is keyed by
# spec, item, rule, reason and detail (a second breach of one rule on one row is a new finding). A finding the base has as well is main's: a warning, printed for the
# specs in affected-file (affected_specs.sh) and left out elsewhere, so a new router rule never
# blocks a change that didn't add the finding. A finding only the head has fails, wherever it is.
#
# Without base-dir, a finding in a spec listed in affected-file fails and one elsewhere is a
# warning; with no affected-file (or "-") every finding fails.
#
# --not-newest: the validator is a release older than the newest one the checks use. Rule
# 4.4/source (a row's or shape's source is on the router's allowlist of origins, pinned) is the
# newest release's alone to judge, against its own list. An older release never reads a section
# newer than its bundle: a router with a bundle keeps its bundled sections whatever spec source it
# loads (smart-router PRD §5.4). So its view of an origin it predates says nothing about the row.
# Its findings on that rule are notes (NOTE), never failures; the boot matrix declares the drop the
# release would make (.github/ci/bootmatrix/declared.json).
# Rules 4.1/class and 4.1/reason (a row gives the class, and a C3 the reason, its verdict is
# registered with) are the newest release's too: each release has its own registry, so a row can
# agree with one release only, and a verdict a newer release moves to another class or reason
# (smart-router #953) gives a finding on every older one. The older release's boot drops the
# section for it, and the boot matrix fails on that drop unless declared.json declares it, so the
# drop is still enforced there. A row that breaks the rule whatever the registry (a class that is
# not one, a C3 with no reason) fails on the newest release.
#
# Exit: 0 PASS · 1 FAIL · 2 usage, or the validator could not read the catalog.
set -euo pipefail

# The rules only the newest release judges (--not-newest).
NEWEST_ONLY='["4.4/source", "4.1/class", "4.1/reason"]'
OLDER=false
if [[ "${1:-}" == --not-newest ]]; then
  OLDER=true
  shift
fi
[[ "${1:-}" != --* ]] || { echo "unknown option: $1" >&2; exit 2; }
[[ $# -ge 2 && $# -le 4 ]] || { echo "usage: $0 [--not-newest] <specvalidate> <catalog-dir> [<affected-file>|- [<base-dir>]]" >&2; exit 2; }
SV="$1"
DIR="$2"
AFFECTED="${3:-}"
[[ "$AFFECTED" == "-" ]] && AFFECTED=""
BASEDIR="${4:-}"
[[ -x "$SV" ]] || { echo "not executable: $SV" >&2; exit 2; }
[[ -z "$AFFECTED" || -r "$AFFECTED" ]] || { echo "cannot read: $AFFECTED" >&2; exit 2; }
[[ -z "$BASEDIR" || -d "$BASEDIR" ]] || { echo "not a directory: $BASEDIR" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/specvalidate.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
ERR="$TMP/err"

# validate <dir>: the validator's findings as a JSON array; exits 2 when it could not read dir.
validate() {
  local out rc
  set +e
  out=$("$SV" -json "$1" 2>"$ERR")
  rc=$?
  set -e
  if [[ $rc -ne 0 && $rc -ne 1 ]] || ! jq -e 'type == "array"' <<<"$out" >/dev/null 2>&1; then
    cat "$ERR" >&2
    echo "RESULT: FAIL (the validator could not read $1, exit $rc)" >&2
    exit 2
  fi
  printf '%s' "$out"
}

findings=$(validate "$DIR")
# The base's findings go to jq as a file: an argument over 128 KiB (about 500 findings) fails exec.
echo null > "$TMP/base.json"
if [[ -n "$BASEDIR" ]]; then
  validate "$BASEDIR" > "$TMP/base.json"
fi

if [[ -n "$AFFECTED" ]]; then
  scope=$(jq -R . "$AFFECTED" | jq -s -c 'map(select(length > 0))')
else
  scope=null
fi

lines=$(jq -r --argjson scope "$scope" --slurpfile base "$TMP/base.json" \
  --argjson older "$OLDER" --argjson newestonly "$NEWEST_ONLY" '
  def key: "\(.spec)|\(.item // "")|\(.rule)|\(.reason)|\(.detail)";
  ($base[0] | if . == null then null else map(key) end) as $known
  | .[] | .spec as $spec | key as $key
  | ($scope == null or ($scope | index($spec)) != null) as $reached
  | (if $known == null then (if $reached then "FAIL" else "WARN" end)
     elif ($known | index($key)) != null then (if $reached then "WARN" else "SKIP" end)
     else "FAIL" end) as $found
  | .rule as $rule
  | (if $older and $found != "SKIP" and ($newestonly | index($rule)) != null then "NOTE" else $found end) as $verdict
  | select($verdict != "SKIP")
  | "\($verdict)|\(.spec)|\(.item // "")|\(.rule)|\(.reason)|\(.detail)"' <<<"$findings")

fails=0
warns=0
notes=0
while IFS='|' read -r verdict spec item rule reason detail; do
  [[ -z "$verdict" ]] && continue
  echo "$verdict|$spec|$item|$rule|$reason|$detail"
  where="$spec${item:+ $item}"
  if [[ "$verdict" == FAIL ]]; then
    fails=$((fails + 1))
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::error title=specvalidate [$rule]::$where: $detail"
  elif [[ "$verdict" == NOTE ]]; then
    notes=$((notes + 1))
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::notice title=specvalidate [$rule], the newest release's to judge::$where: $detail"
  else
    warns=$((warns + 1))
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning title=specvalidate [$rule], not from this change::$where: $detail"
  fi
done <<<"$lines"

noted=""
[[ $notes -gt 0 ]] && noted="; $notes on a rule only the newest release judges"
if [[ $fails -gt 0 ]]; then
  echo "RESULT: FAIL ($fails finding(s) this change introduces, $warns from before it or outside what it reaches$noted)"
  exit 1
fi
echo "RESULT: PASS ($warns finding(s) from before this change or outside what it reaches$noted)"
