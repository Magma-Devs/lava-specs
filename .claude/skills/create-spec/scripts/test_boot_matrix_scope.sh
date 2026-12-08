#!/usr/bin/env bash
# Tests for boot_matrix_scope.sh, against a throwaway git repo whose base commit holds:
#
#   parent.json   PARENT
#   child.json    CHILD imports PARENT; CHILDT imports CHILD
#   other.json    OTHER
#
# and one commit on top for each case, compared with its parent as a pull request's merge commit is.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/boot_matrix_scope.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/boot_matrix_scope_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
# git as a CI checkout runs it, whatever the machine's own config says (diff.renames among it).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
R="$T/repo"
g() { git -C "$R" -c user.name=t -c user.email=t@t "$@"; }

spec() { # file, then index:import,import ...; enough apis that a renamed index keeps it a rename
  mkdir -p "$(dirname "$R/$1")"
  local file="$1"; shift
  printf '%s\n' "$@" | jq -R 'split(":") | {index: .[0], name: .[0], enabled: true,
      imports: ((.[1] // "") | split(",") | map(select(length > 0))),
      api_collections: [{enabled: true,
        collection_data: {api_interface: "jsonrpc", internal_path: "", type: "POST", add_on: ""},
        apis: [range(12) | {name: "method_\(.)", enabled: true, compute_units: 10}]}]}' \
    | jq -s --indent 4 '{proposal: {title: "test", specs: .}}' > "$R/$file"
}
declare_() { # file, chain...
  mkdir -p "$(dirname "$R/$1")"
  local file="$1"; shift
  jq -n '{declared: [$ARGS.positional[] | {chain: ., reason: "dependency_invalid", why: "test"}]}' --args "$@" > "$R/$file"
}
fresh() {
  rm -rf "$R"
  git init -q -b main "$R"
  spec parent.json PARENT:
  spec child.json CHILD:PARENT CHILDT:CHILD
  spec other.json OTHER:
  echo '{"schema_versions": {"1": {"min_router": "v1.8.0"}}}' > "$R/compatibility.json"
  declare_ .github/ci/bootmatrix/declared.json
  echo docs > "$R/README.md"
  g add -A && g commit -q -m base
}
commit() { g add -A && g commit -q -m change; }
got() { # the scope of the last commit against its parent, on one line; RC its exit
  rm -rf "$T/base" && mkdir -p "$T/base"
  git -C "$R" archive HEAD^1 | tar -x -C "$T/base"
  set +e
  bash "$SCRIPT" "$R" "$(git -C "$R" rev-parse HEAD^1)" "$T/base" > "$T/out" 2> "$T/err"
  RC=$?
  set -e
  OUT="$(paste -sd' ' - < "$T/out")"
}
renamed() { git -C "$R" diff -M --name-status HEAD^1 HEAD | grep -q '^R' || fail "$1: git doesn't read the change as a rename"; }
want() { # case, scope
  got
  [ "$RC" -eq 0 ] || fail "$1: exit=$RC ($(cat "$T/err"))"
  [ "$OUT" = "$2" ] || fail "$1: got '$OUT', want '$2'"
}

fresh
jq --indent 4 '.proposal.specs[0].apis_note = "edited"' "$R/parent.json" > "$T/p" && mv "$T/p" "$R/parent.json"
commit
want "parent edited" "CHILD CHILDT PARENT"
echo "a parent edited in place reaches its importers, transitively: OK"

fresh
g rm -q parent.json && commit
want "parent deleted" "CHILD CHILDT PARENT"
echo "a deleted parent reaches the specs that import it at base: OK"

fresh
mkdir -p "$R/archive" && g mv parent.json archive/parent.json && commit
renamed "moved into a subfolder"
want "moved into a subfolder" "CHILD CHILDT PARENT"
echo "a parent moved into a subfolder, out of the bundle, reaches its importers: OK"

fresh
g mv parent.json moved.json
jq --indent 4 '.proposal.specs[0] |= (.index = "MOVED" | .name = "MOVED")' "$R/moved.json" > "$T/p" && mv "$T/p" "$R/moved.json"
commit
renamed "renamed with its index"
want "renamed with its index" "CHILD CHILDT MOVED PARENT"
echo "a parent renamed with its index reaches the specs that import its old index: OK"

fresh
g mv parent.json moved.json && commit
renamed "renamed"
want "renamed" "CHILD CHILDT PARENT"
echo "a renamed file keeps its specs and their importers: OK"

fresh
echo more >> "$R/README.md" && commit
want "not a spec" ""
echo "a change to no spec reaches no chain: OK"

fresh
declare_ .github/ci/bootmatrix/declared.json BASE_DECLARED && commit
declare_ .github/ci/bootmatrix/declared.json HEAD_DECLARED && commit
want "declarations" "BASE_DECLARED HEAD_DECLARED"
echo "every chain either side's declarations name: OK"

# A change to what the boot matrix measures, and to no spec, reaches every chain.
for path in compatibility.json .github/ci/bootmatrix/main.go .github/workflows/spec_errors.yml \
            .claude/skills/create-spec/scripts/check_boot_matrix.sh .claude/skills/create-spec/scripts/boot_matrix_scope.sh \
            .claude/skills/create-spec/scripts/affected_specs.sh .claude/skills/create-spec/scripts/resolve_router_refs.sh; do
  fresh
  mkdir -p "$(dirname "$R/$path")" && echo "# changed" >> "$R/$path" && commit
  want "measures: $path" "CHILD CHILDT OTHER PARENT"
done
# Every chain on both sides: a spec the change deletes, and the declarations, still count.
fresh
echo '{"schema_versions": {"1": {"min_router": "v1.9.0"}}}' > "$R/compatibility.json"
g rm -q other.json && declare_ .github/ci/bootmatrix/declared.json HEAD_DECLARED && commit
want "measures, both sides" "CHILD CHILDT HEAD_DECLARED OTHER PARENT"
# A path that only resembles one: another tool's main.go, a compatibility.json below the root.
fresh
mkdir -p "$R/.github/ci/writelock" "$R/docs"
echo "// changed" > "$R/.github/ci/writelock/main.go" && echo '{}' > "$R/docs/compatibility.json" && commit
want "measures: lookalikes" ""
echo "a change to compatibility.json, the bootmatrix, its workflow or its scripts reaches every chain on both sides; a lookalike path reaches none: OK"

# A side with a file that doesn't parse can't give the import graph (affected_specs.sh fails there).
fresh
echo '{' > "$R/other.json" && commit
spec other.json OTHER: && spec parent.json PARENT: OTHERT:OTHER && commit
want "base broken" "CHILD CHILDT OTHER OTHERT PARENT"
fresh
echo '{' > "$R/other.json" && spec parent.json PARENT: OTHERT: && commit
want "head broken" "CHILD CHILDT OTHER PARENT"
fresh
declare_ .github/ci/bootmatrix/declared.json BASE_DECLARED && commit
echo '{' > "$R/.github/ci/bootmatrix/declared.json" && commit
want "head declarations broken" "BASE_DECLARED"
echo "a side whose files don't read adds nothing from that side, and the scope still comes out: OK"

set +e
bash "$SCRIPT" > /dev/null 2>&1; [ $? -eq 2 ] || fail "usage: no arguments"
bash "$SCRIPT" "$R" HEAD "$T/nope" > /dev/null 2>&1; [ $? -eq 2 ] || fail "usage: no base dir"
mkdir -p "$T/base"
bash "$SCRIPT" "$R" 0000000000000000000000000000000000000000 "$T/base" > /dev/null 2>&1; [ $? -eq 2 ] || fail "usage: an unknown base commit"
set -e
echo "usage errors, and a base git can't compare with, exit 2: OK"

echo "ALL TESTS PASSED"
