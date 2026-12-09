#!/usr/bin/env bash
# boot_matrix_scope.sh — the chains a pull request's boot matrix boots (MAG-5847): the specs in the
# files the change touches and every spec that imports one, at head and at base (a spec whose parent
# the change deletes, moves or renames imports it only at base), and every chain either side's
# declarations name. A change to what the boot matrix measures (see MEASURES below) reaches every
# chain: every spec in either side's root files, the chains bootmatrix boots with "-".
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

# What the boot matrix measures, besides the specs: which router releases it boots on
# (compatibility.json's min_router, resolve_router_refs.sh), the boot itself (bootmatrix's main.go,
# check_boot_matrix.sh, and the workflow that builds and runs them) and the scope (this script and
# affected_specs.sh). A change to one can break a chain whose spec it doesn't touch, so it boots them
# all. Without this, such a change reached no spec, booted no chain and passed.
MEASURES=(
  compatibility.json
  .github/ci/bootmatrix/main.go
  .github/workflows/spec_errors.yml
  .claude/skills/create-spec/scripts/check_boot_matrix.sh
  .claude/skills/create-spec/scripts/boot_matrix_scope.sh
  .claude/skills/create-spec/scripts/affected_specs.sh
  .claude/skills/create-spec/scripts/resolve_router_refs.sh
)

every_chain() { # dir: every spec index in its root files, as bootmatrix reads the catalog
  local file
  for file in "$1"/*.json; do
    [[ -f "$file" && "${file##*/}" != compatibility.json ]] || continue
    jq -r '.proposal.specs[]?.index // empty' "$file" 2>/dev/null \
      || echo "boot_matrix_scope.sh: $file doesn't read: no chain from it" >&2
  done
}

diff=$(git -C "$REPO" diff --name-only --no-renames "$BASE" HEAD) || { echo "cannot compare $BASE with HEAD in $REPO" >&2; exit 2; }
changed=()
[[ -n "$diff" ]] && mapfile -t changed <<<"$diff"

measured=()
for path in "${changed[@]}"; do
  for m in "${MEASURES[@]}"; do
    [[ "$path" == "$m" ]] && measured+=("$path")
  done
done

{
  if [[ ${#measured[@]} -gt 0 ]]; then
    echo "boot_matrix_scope.sh: the change touches what the boot matrix measures (${measured[*]}): every chain" >&2
    for side in "$REPO" "$BASEDIR"; do
      every_chain "$side"
    done
  elif [[ ${#changed[@]} -gt 0 ]]; then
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
