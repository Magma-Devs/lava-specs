#!/usr/bin/env bash
# Tests for check_required_checks.py: the repository's own ruleset against its own workflows, then
# small workflows written here, one per way a required check never reports or passes by being
# skipped. Needs python3 with PyYAML; CI installs it.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../../.." && pwd)"
SCRIPT="$DIR/check_required_checks.py"
T=$(mktemp -d "${TMPDIR:-/tmp}/check_required_checks_test.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

run() { # ruleset workflows-dir
  set +e
  OUT="$(python3 "$SCRIPT" "$1" "$2" 2>&1)"
  RC=$?
  set -e
}

# The repository's ruleset names checks its workflows report on every PR, each from the job meant to
# report it: a job elsewhere taking a required name, after the real one is renamed, must fail here.
run "$ROOT/.github/rulesets/main.json" "$ROOT/.github/workflows"
[ "$RC" -eq 0 ] || fail "the repository's ruleset: exit=$RC ($OUT)"
for want in "errors JSON Schema|spec_errors.yml:schema" \
            "errors validator and write lock|spec_errors.yml:validate-all" \
            "boot matrix|spec_errors.yml:boot-all" \
            "guard script self-tests|spec_guards.yml:guard-scripts-tests" \
            "approval (rnd)|spec_errors_approvals.yml:approvals" \
            "approval (product)|spec_errors_approvals.yml:approvals" \
            "approval (write_safety)|spec_errors_approvals.yml:approvals"; do
  echo "$OUT" | grep -qxF "PASS|$want" || fail "the repository's ruleset: no PASS|$want ($OUT)"
done
echo "the repository's ruleset requires the six errors checks and the guard self-tests, and its workflows report each on every PR from the job meant to: OK"

ruleset() { # context...
  jq -n --arg n 15368 '{rules: [{type: "required_status_checks", parameters: {required_status_checks:
    [$ARGS.positional[] | {context: ., integration_id: ($n | tonumber)}]}}]}' --args "$@" > "$T/ruleset.json"
}
mkdir -p "$T/wf"
reset() {
  rm -f "$T"/wf/*
  cat > "$T/wf/checks.yml" <<'EOF'
on:
  pull_request:
    types: [opened, synchronize, reopened]
  push:
    branches: [main]
jobs:
  routers:
    runs-on: ubuntu-latest
    outputs:
      refs: ${{ steps.r.outputs.refs }}
    steps: [{run: "true"}]
  per-release:
    name: validator, router ${{ matrix.router }}
    needs: routers
    strategy:
      matrix:
        router: ${{ fromJSON(needs.routers.outputs.refs) }}
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  all:
    name: validator
    needs: [routers, per-release]
    if: ${{ always() }}
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  schema:
    name: schema
    needs: routers
    if: ${{ !cancelled() }}
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
EOF
  cat > "$T/wf/approvals.yml" <<'EOF'
on:
  pull_request:
  pull_request_review:
    types: [submitted]
jobs:
  approvals:
    name: approval (${{ matrix.role }})
    strategy:
      matrix:
        role: [rnd, product]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  unnamed:
    strategy:
      matrix:
        os: [linux]
        go: ["1.26"]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  lint:
    name: lint
    strategy:
      matrix:
        python: ["3.12", "3.13"]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
EOF
  cat > "$T/wf/main_only.yml" <<'EOF'
on:
  push:
    branches: [main]
jobs:
  daily:
    name: daily
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
EOF
}

reset
ruleset validator schema "approval (rnd)" "approval (product)" "unnamed (linux, 1.26)"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 0 ] || fail "valid: exit=$RC ($OUT)"
echo "$OUT" | grep -qF 'PASS|validator|checks.yml:all' || fail "valid: aggregate ($OUT)"
echo "$OUT" | grep -qF 'PASS|approval (product)|approvals.yml:approvals' || fail "valid: matrix name ($OUT)"
echo "$OUT" | grep -qF 'PASS|unnamed (linux, 1.26)|approvals.yml:unnamed' || fail "valid: unnamed matrix job ($OUT)"
echo "an aggregate job, a !cancelled() job, a literal matrix's names and an unnamed matrix job's: OK"

ruleset "lint (3.12)" "lint (3.13)"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 0 ] && echo "$OUT" | grep -qF 'PASS|lint (3.12)|approvals.yml:lint' || fail "named matrix job: exit=$RC ($OUT)"
ruleset lint
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF 'FAIL|lint|no job in a workflow that runs on pull_request reports it' || fail "named matrix job, bare name: exit=$RC ($OUT)"
echo "a named matrix job with no matrix value in its name reports its name with the values added, never the bare name: OK"

ruleset "validator, router v1.7.6"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "FAIL|validator, router v1.7.6|only checks.yml:per-release could report it, and its name comes from a matrix this guard can't list" \
  || fail "computed matrix: exit=$RC ($OUT)"
echo "a per-release name from a computed matrix fails: OK"

ruleset "approval (write_safety)" daily "errors JSON Schema"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] || fail "no reporter: exit=$RC ($OUT)"
for c in "approval (write_safety)" daily "errors JSON Schema"; do
  echo "$OUT" | grep -qF "FAIL|$c|no job in a workflow that runs on pull_request reports it" || fail "no reporter: $c ($OUT)"
done
echo "a matrix value the matrix lacks, a job only a push runs and a name no job has fail: OK"

ruleset validator
jq '.rules[0].parameters.required_status_checks[0] |= del(.integration_id)' "$T/ruleset.json" > "$T/r2.json"
run "$T/r2.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF 'FAIL|validator|it doesn'"'"'t name GitHub Actions (integration_id 15368)' || fail "no integration id: exit=$RC ($OUT)"
echo '{"rules": [{"type": "pull_request"}]}' > "$T/r3.json"
run "$T/r3.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF 'FAIL|(ruleset)|' || fail "no checks: exit=$RC ($OUT)"
echo "a check any commit status could pass, and a ruleset requiring none, fail: OK"

# A matrix of include entries alone: one job per entry, named from the entry's values.
reset
cat > "$T/wf/approvals.yml" <<'EOF'
on:
  pull_request:
jobs:
  approvals:
    name: approval (${{ matrix.role }})
    strategy:
      matrix:
        include: [{role: rnd}, {role: product}, {role: write_safety}]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  unnamed:
    strategy:
      matrix:
        include: [{os: linux, go: "1.26"}]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  mixed:
    name: mixed (${{ matrix.os }})
    strategy:
      matrix:
        os: [linux]
        include: [{os: darwin}]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  flags:
    strategy:
      matrix:
        include: [{os: linux, race: true}, {os: darwin, race: yes}]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  py:
    strategy:
      matrix:
        version: [3.0]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  keyed:
    name: test
    strategy:
      matrix:
        include: [{build: beta, rust: beta}, {build: musl, rust: stable, target: x86_64-unknown-linux-musl}]
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
EOF
ruleset "approval (rnd)" "approval (product)" "approval (write_safety)" "unnamed (linux, 1.26)"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 0 ] && echo "$OUT" | grep -qF 'PASS|approval (write_safety)|approvals.yml:approvals' && echo "$OUT" | grep -qF 'PASS|unnamed (linux, 1.26)|approvals.yml:unnamed' \
  || fail "include entries alone: exit=$RC ($OUT)"
ruleset "mixed (linux)"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "FAIL|mixed (linux)|only approvals.yml:mixed could report it, and its name comes from a matrix this guard can't list" \
  || fail "include beside lists: exit=$RC ($OUT)"
# A value is named as GitHub's parser reads and writes it: true in lower case, yes a string (YAML 1.2's
# core schema, where PyYAML's YAML 1.1 reads a boolean), and 3.0 as 3.
ruleset "flags (linux, true)" "flags (darwin, yes)" "py (3)"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 0 ] && echo "$OUT" | grep -qF 'PASS|flags (linux, true)|approvals.yml:flags' && echo "$OUT" | grep -qF 'PASS|flags (darwin, yes)|approvals.yml:flags' \
  && echo "$OUT" | grep -qF 'PASS|py (3)|approvals.yml:py' || fail "matrix values as GitHub writes them: exit=$RC ($OUT)"
ruleset "flags (linux, True)" "flags (darwin, true)"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF 'FAIL|flags (linux, True)|no job in a workflow that runs on pull_request reports it' \
  && echo "$OUT" | grep -qF 'FAIL|flags (darwin, true)|no job in a workflow that runs on pull_request reports it' || fail "names GitHub never writes: exit=$RC ($OUT)"
# GitHub names each include entry from its own values ("test (beta, beta)" beside
# "test (musl, stable, x86_64-unknown-linux-musl)"); the guard lists none of them when the keys differ.
ruleset "test (beta, beta)"
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "FAIL|test (beta, beta)|only approvals.yml:keyed could report it" && echo "$OUT" | grep -qF "include entries whose keys differ" \
  || fail "include entries whose keys differ: exit=$RC ($OUT)"
echo "a matrix of include entries alone names one check per entry, its values written as GitHub writes them (true, yes, 3); include beside lists, or entries whose keys differ, fail with the reason: OK"

# Skippable: needs without always()/!cancelled(), and any other if.
reset
sed -i.bak '/if: \${{ always() }}/d' "$T/wf/checks.yml"
sed -i.bak 's/if: \${{ !cancelled() }}/if: github.event_name == '"'"'pull_request'"'"'/' "$T/wf/checks.yml"
rm -f "$T"/wf/*.bak
ruleset validator schema
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] || fail "skippable: exit=$RC ($OUT)"
echo "$OUT" | grep -qF 'FAIL|validator|checks.yml:all: it has needs and no `if: always()`' || fail "skippable: needs ($OUT)"
echo "$OUT" | grep -qF "FAIL|schema|checks.yml:schema: its \`if: github.event_name == 'pull_request'\` skips it when false" || fail "skippable: if ($OUT)"
echo "a job a failed need skips, and one with any other if, fail: OK"

# Triggers that miss some PRs to main.
for case in "paths: ['*.json']|a paths filter" "paths-ignore: ['docs/**']|a paths-ignore filter" \
            "branches: [release]|branches filter leaves out main" "branches-ignore: ['ma*']|branches-ignore filter leaves out main" \
            "branches: ['**', '!main']|branches filter leaves out main"; do
  reset
  edit="${case%%|*}"; want="${case#*|}"
  sed -i.bak "s#    types: \[opened, synchronize, reopened\]#    types: [opened, synchronize, reopened]\\
    $edit#" "$T/wf/checks.yml"
  rm -f "$T"/wf/*.bak
  ruleset validator
  run "$T/ruleset.json" "$T/wf"
  [ "$RC" -eq 1 ] && echo "$OUT" | grep -qF "FAIL|validator|checks.yml:all: its pull_request trigger" && echo "$OUT" | grep -qF "$want" \
    || fail "trigger ($edit): exit=$RC ($OUT)"
done
reset
sed -i.bak 's/types: \[opened, synchronize, reopened\]/types: [opened, reopened]/' "$T/wf/checks.yml"
rm -f "$T"/wf/*.bak
ruleset validator
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF 'FAIL|validator|checks.yml:all: its pull_request trigger leaves out synchronize' || fail "types: exit=$RC ($OUT)"
reset
sed -i.bak 's/    types: \[opened, synchronize, reopened\]/    branches: [main]/' "$T/wf/checks.yml"
rm -f "$T"/wf/*.bak
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 0 ] || fail "branches main, default types: exit=$RC ($OUT)"
reset
sed -i.bak "s#    types: \[opened, synchronize, reopened\]#    types: [opened, synchronize, reopened]\\
    branches: ['**', '!release/**', '!mai*', 'main']#" "$T/wf/checks.yml"
rm -f "$T"/wf/*.bak
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 0 ] || fail "branches, last pattern main: exit=$RC ($OUT)"
echo "a paths, paths-ignore or branches filter that leaves PRs to main out (a later !main included), and types without synchronize, fail; branches [main], or a list whose last match is main, passes: OK"

# Two jobs reporting one name.
reset
sed 's/name: schema$/name: validator/' "$T/wf/checks.yml" > "$T/wf/dup.yml"
ruleset validator
run "$T/ruleset.json" "$T/wf"
[ "$RC" -eq 1 ] && echo "$OUT" | grep -qF 'FAIL|validator|more than one job reports it' || fail "duplicate: exit=$RC ($OUT)"
echo "two jobs reporting the required name fail: OK"

# Unreadable input.
run "$T/missing.json" "$T/wf"
[ "$RC" -eq 2 ] || fail "missing ruleset: exit=$RC ($OUT)"
mkdir -p "$T/empty"
run "$T/ruleset.json" "$T/empty"
[ "$RC" -eq 2 ] || fail "no workflows: exit=$RC ($OUT)"
echo "an unreadable ruleset, and a directory with no workflows, exit 2: OK"

echo "all check_required_checks tests passed"
