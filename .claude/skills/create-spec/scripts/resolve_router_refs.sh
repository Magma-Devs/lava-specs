#!/usr/bin/env bash
# resolve_router_refs.sh — the smart-router releases spec CI checks the catalog's `errors` sections
# and write methods against (smart-router PRD for per-chain error classification, §6 and §8.1;
# MAG-5846).
#
# Every router release from a schema_version's min_router up reads that version's sections
# (compatibility.json). Which of those releases are in service is not public, so CI takes the two
# ends of the range: the first release at or after min_router, and the newest. Until a release
# reads the catalog's schema_version (min_router not yet released), the newest release that ships
# the validator (cmd/specvalidate) stands in, and a notice says so.
#
#   resolve_router_refs.sh <catalog-dir>     prints a JSON array of release tags, oldest first
#
# The schema_version is the highest one a section in the catalog uses, or compatibility.json's
# highest when no spec carries a section. Needs gh (GH_TOKEN) and jq; ROUTER_REPO overrides
# Magma-Devs/smart-router.
#
# Exit: 0 · 1 no release can check the catalog · 2 usage or unreadable input.
set -euo pipefail

REPO="${ROUTER_REPO:-Magma-Devs/smart-router}"
[[ $# -eq 1 && -d "$1" ]] || { echo "usage: $0 <catalog-dir>" >&2; exit 2; }
DIR="$1"
COMPAT="$DIR/compatibility.json"
jq -e '.schema_versions | type == "object"' "$COMPAT" >/dev/null 2>&1 \
  || { echo "cannot read schema_versions from $COMPAT" >&2; exit 2; }

# Specs live flat at the repository root; what sits below (skill fixtures) is not the catalog.
version=$(find "$DIR" -maxdepth 1 -name '*.json' ! -name compatibility.json -print0 \
  | xargs -0 -r jq -r '.proposal.specs[]? | .errors.schema_version? // empty | select(type == "number")' 2>/dev/null \
  | sort -n | tail -1)
if [[ -z "$version" ]]; then
  version=$(jq -r '.schema_versions | keys | map(tonumber) | max // empty' "$COMPAT")
fi
[[ -n "$version" ]] || { echo "no schema_version in the catalog or in $COMPAT" >&2; exit 2; }
min=$(jq -r --arg v "$version" '.schema_versions[$v].min_router // empty' "$COMPAT")
[[ -n "$min" ]] || { echo "schema_version $version has no min_router in $COMPAT" >&2; exit 2; }

# Published releases with a plain vX.Y.Z tag, oldest first. Prereleases count: smart-router marks
# most patch releases prerelease, and routers run them.
mapfile -t tags < <(gh api --paginate "repos/$REPO/releases?per_page=100" \
  --jq '.[] | select(.draft | not) | .tag_name' \
  | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V -u)
[[ ${#tags[@]} -gt 0 ]] || { echo "no releases found in $REPO" >&2; exit 1; }

at_or_after() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]; }

in_range=()
for tag in "${tags[@]}"; do
  if at_or_after "$tag" "$min"; then in_range+=("$tag"); fi
done

if [[ ${#in_range[@]} -gt 0 ]]; then
  printf '%s\n' "${in_range[0]}" "${in_range[-1]}" | jq -R . | jq -s -c 'unique_by(.) | sort_by(ltrimstr("v") | split(".") | map(tonumber))'
  exit 0
fi

for ((i = ${#tags[@]} - 1; i >= 0; i--)); do
  tag="${tags[$i]}"
  if gh api "repos/$REPO/contents/cmd/specvalidate/main.go?ref=$tag" --silent >/dev/null 2>&1; then
    echo "::notice::No $REPO release reads schema_version $version yet (min_router $min); checking with $tag, the newest release that ships the validator." >&2
    jq -n -c --arg t "$tag" '[$t]'
    exit 0
  fi
done
echo "no $REPO release at or after $min, and none ships cmd/specvalidate" >&2
exit 1
