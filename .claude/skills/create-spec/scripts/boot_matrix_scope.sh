#!/usr/bin/env bash
# boot_matrix_scope.sh — the chains a pull request's boot matrix boots (MAG-5847): the specs in the
# files the change touches and every spec that imports one, at head and at base (a spec whose parent
# the change deletes, moves or renames imports it only at base), and every chain either side's
# declarations name.
#
#   boot_matrix_scope.sh <repo-dir> <base-commit> <base-dir>    prints chain indexes, one per line, sorted
#
# repo-dir is the change's checkout, a git work tree at its head; base-dir is base-commit's tree,
# extracted. The changed paths are git's with rename detection off, so a moved or renamed file counts
# by its old path too. With it on, git lists only the new path: a parent moved into a subfolder (no
# longer in the bundle), or renamed with its index, would reach none of the chains that import it.
#
# A changed file or a declarations file that doesn't parse on one side adds nothing from that side:
# check_boot_matrix.sh fails a head whose bundle doesn't load or whose declarations don't read, and a
# base that is broken must not stop the change that fixes it.
#
# Exit: 0 · 2 usage, or git can't compare the commits.
set -euo pipefail

usage() { echo "usage: $0 <repo-dir> <base-commit> <base-dir>" >&2; exit 2; }
[[ $# -eq 3 && -d "$1" && -n "$2" && -d "$3" ]] || usage
REPO="$1"
BASE="$2"
BASEDIR="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"

diff=$(git -C "$REPO" diff --name-only --no-renames "$BASE" HEAD) || { echo "cannot compare $BASE with HEAD in $REPO" >&2; exit 2; }
changed=()
[[ -n "$diff" ]] && mapfile -t changed <<<"$diff"

{
  if [[ ${#changed[@]} -gt 0 ]]; then
    for side in "$REPO" "$BASEDIR"; do
      bash "$HERE/affected_specs.sh" "$side" "${changed[@]}" \
        || echo "boot_matrix_scope.sh: the change doesn't read in $side: nothing from that side" >&2
    done
  fi
  for declared in "$REPO/.github/ci/bootmatrix/declared.json" "$BASEDIR/.github/ci/bootmatrix/declared.json"; do
    if [[ -f "$declared" ]]; then
      jq -r '.declared[]? | .chain? | select(type == "string" and length > 0)' "$declared" 2>/dev/null \
        || echo "boot_matrix_scope.sh: $declared doesn't read: no chain from it" >&2
    fi
  done
} | sort -u
