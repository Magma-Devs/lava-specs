#!/usr/bin/env bash
# affected_specs.sh — the specs a change reaches: every spec in a changed root spec file, and every
# spec that imports one of them, directly or not. A parent's `errors` rows, shapes and apis all
# reach its importers, so a check scoped to "the specs this PR changes" covers them too (MAG-5846).
#
#   affected_specs.sh <catalog-dir> [<changed-path>...]    prints spec indexes, one per line, sorted
#
# Changed paths are repository-relative, as `git diff --name-only` prints them. Only root *.json
# files other than compatibility.json are specs; a path the catalog no longer holds (a deleted
# file) adds nothing. The import graph is the catalog's top-level files.
#
# Exit: 0 · 2 usage or unreadable input.
set -euo pipefail

[[ $# -ge 1 && -d "$1" ]] || { echo "usage: $0 <catalog-dir> [<changed-path>...]" >&2; exit 2; }
DIR="$1"
shift

seeds=()
for path in "$@"; do
  [[ "$path" =~ ^[^/]+\.json$ && "$path" != compatibility.json && -f "$DIR/$path" ]] || continue
  while IFS= read -r index; do
    [[ -n "$index" ]] && seeds+=("$index")
  done < <(jq -r '.proposal.specs[]?.index // empty' "$DIR/$path") \
    || { echo "cannot read $DIR/$path" >&2; exit 2; }
done
[[ ${#seeds[@]} -gt 0 ]] || exit 0

graph=$(find "$DIR" -maxdepth 1 -name '*.json' ! -name compatibility.json -print0 \
  | xargs -0 -r jq -c '.proposal.specs[]? | {index, imports: (.imports // [])}' | jq -s -c .)

printf '%s\n' "${seeds[@]}" | jq -R . | jq -s -r --argjson graph "$graph" '
  def grow:
    . as $have
    | ([$graph[] | select(any(.imports[]; . as $i | $have | index($i))) | .index] + $have | unique) as $next
    | if ($next | length) == ($have | length) then $next else ($next | grow) end;
  unique | grow | .[]'
