#!/usr/bin/env bash
# selftest_errors_ci.sh — proves, with one smart-router release's binaries, that the spec_errors.yml
# checks fail on known-bad changes and pass on none (MAG-5846). A check that cannot fail looks the
# same as one that passed, and the binaries change with every router release.
#
#   selftest_errors_ci.sh <bin-dir> <catalog-dir>
#
# bin-dir holds specvalidate and writelock as spec_errors.yml builds them. catalog-dir is
# fixtures/errors_ci, never the change's own specs: a change to the apis a case mutates would
# otherwise stop the self-test before the checks it guards run. The fixture holds three specs as
# lava-specs main had them on 2026-12-04: ETH1, cut down to six apis and one add-on collection;
# SEP1, which imports it; and NEAR, cut down to three apis, with its errors section. Over a
# temporary copy of catalog-dir's top-level specs:
#
#   - unchanged: check_specvalidate.sh and check_write_lock.sh pass;
#   - a row that names a chain's own verdict with no class, cloned into a spec with such rows:
#     check_specvalidate.sh fails with 4.1/class;
#   - every row source of that spec moved to a fork: check_specvalidate.sh fails on rule
#     4.4/source, and with --not-newest (a release older than the newest) only notes it. The case
#     pins the rule's id: a release that renames it fails here, and NEWEST_ONLY in
#     check_specvalidate.sh takes the new id;
#   - that spec's first row with a class, its class and reason taken away in place:
#     check_specvalidate.sh fails on rule 4.1/class, and with --not-newest only notes it; the
#     same row given a reason no class takes: it fails on rule 4.1/reason, and with --not-newest
#     only notes it. Both pin their rule's id as the source case does. In place, not cloned: a
#     second row naming the same verdict also breaks 4.1/two_classes, which every release judges;
#   - ETH1's eth_sendRawTransaction at stateful 0: check_write_lock.sh fails on ETH1 and on the
#     spec that imports it;
#   - ETH1's eth_sendRawTransaction deleted: check_write_lock.sh fails on ETH1;
#   - ETH1's eth_sendRawTransaction disabled: check_write_lock.sh only warns on ETH1 (the router
#     refuses a disabled api, smart-router #490);
#   - then, against that as the base, deleted: check_write_lock.sh fails on ETH1 (a change after
#     the one that disabled it, MAG-6081);
#   - ETH1's collection holding eth_sendRawTransaction copied onto a second internal path, and the
#     write dropped from the copy only: check_write_lock.sh fails on ETH1 on that path (MAG-6081);
#     the copy's path retired whole, or the write dropped from the root collection only: it passes
#     (a request on a path the spec doesn't serve, or on the root url, is looked up by the api name
#     alone, in every enabled collection);
#   - ETH1's collection holding it disabled: check_write_lock.sh only warns on ETH1 (no enabled
#     collection serves the path, so the router refuses the request), and fails on the spec that
#     imports it, whose collections no longer inherit it;
#   - eth_sendRawTransaction moved into an add-on collection of ETH1 on the same path, and that
#     collection disabled: check_write_lock.sh fails on ETH1 (the base collection still serves the
#     path, so a router release without smart-router #869 relays the request as Default-<api>, a
#     read, to one provider).
#
# Exit: 0 every case behaved · 1 a case did not · 2 usage, or the catalog lacks what a case needs.
set -euo pipefail

[[ $# -eq 2 && -d "$1" && -d "$2" ]] || { echo "usage: $0 <bin-dir> <catalog-dir>" >&2; exit 2; }
BIN="$1"
CATALOG="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
for b in specvalidate writelock; do [[ -x "$BIN/$b" ]] || { echo "not executable: $BIN/$b" >&2; exit 2; }; done
T=$(mktemp -d "${TMPDIR:-/tmp}/selftest_errors_ci.XXXXXX")
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/base"
find "$CATALOG" -maxdepth 1 -name '*.json' -exec cp {} "$T/base/" \;

# The spec and file each case mutates.
sectioned=""
for f in "$T"/base/*.json; do
  [[ "$(basename "$f")" == compatibility.json ]] && continue
  idx=$(jq -r '[.proposal.specs[]? | select(any(.errors.rows[]?; .class != null)) | .index] | first // empty' "$f")
  if [[ -n "$idx" ]]; then sectioned="$(basename "$f") $idx"; break; fi
done
[[ -n "$sectioned" ]] || { echo "no spec carries a row naming its own verdict (a row with a class): cannot test the validator" >&2; exit 2; }
read -r sfile sidx <<<"$sectioned"
efile=$(grep -l '"index": *"ETH1"' "$T"/base/*.json | head -1 || true)
[[ -n "$efile" ]] || { echo "no ETH1 spec: cannot test the write lock" >&2; exit 2; }
efile=$(basename "$efile")
jq -e '[.proposal.specs[] | select(.index == "ETH1") | .api_collections[]?.apis[]? | select(.name == "eth_sendRawTransaction" and .enabled)] | length > 0' "$T/base/$efile" >/dev/null \
  || { echo "ETH1 declares no enabled eth_sendRawTransaction: cannot test the write lock" >&2; exit 2; }
importer=$(find "$T/base" -maxdepth 1 -name '*.json' -print0 \
  | xargs -0 jq -c '[.proposal.specs[]? | select((.imports // []) | index("ETH1")) | .index]' \
  | jq -s -r 'add // [] | sort | first // empty')
[[ -n "$importer" ]] || { echo "no spec imports ETH1: cannot test the write lock on an importer" >&2; exit 2; }
echo "validator case: $sidx ($sfile); write-lock cases: ETH1 ($efile) and its importer $importer"

failed=0
expect() { # name, wanted exit, then the command
  local name="$1" want="$2" rc
  shift 2
  set +e
  "$@" > "$T/out" 2>&1
  rc=$?
  set -e
  if [[ $rc -ne $want ]]; then
    echo "SELFTEST FAIL: $name: exit $rc, want $want"
    tail -5 "$T/out"
    failed=1
    return 1
  fi
  echo "ok: $name (exit $rc)"
}
mutate() { # case dir, file, jq edit
  rm -rf "${T:?}/${1:?}"
  cp -R "$T/base" "$T/$1"
  jq --indent 4 "$3" "$T/base/$2" > "$T/$1/$2"
}
lock() { "$BIN/writelock" "$1" > "$2" 2> "$2.log" || { cat "$2.log"; return 2; }; }

printf '%s\n' "$sidx" > "$T/affected.txt"
lock "$T/base" "$T/base-lock.json"

expect "unchanged: the validator passes" 0 bash "$HERE/check_specvalidate.sh" "$BIN/specvalidate" "$T/base" "$T/affected.txt" "$T/base" || true
expect "unchanged: the write lock passes" 0 bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/base-lock.json" || true

mutate noclass "$sfile" "(.proposal.specs[] | select(.index == \"$sidx\") | .errors.rows) |=
  (. + [first(.[] | select(.class != null)) | del(.class, .reason) | .id = ((.id | split(\".\")[0]) + \".selftest_no_class\")])"
if expect "a row naming its own verdict with no class: the validator fails" 1 \
    bash "$HERE/check_specvalidate.sh" "$BIN/specvalidate" "$T/noclass" "$T/affected.txt" "$T/base"; then
  # The finding names the row the mutation added, whatever the rule's id in this release.
  grep -q "^FAIL|$sidx|[^|]*\.selftest_no_class|" "$T/out" || { echo "SELFTEST FAIL: no finding on the row without a class"; cat "$T/out"; failed=1; }
fi

mutate fork "$sfile" "(.proposal.specs[] | select(.index == \"$sidx\") | .errors.rows[] | select(.source != null) | .source) |=
  sub(\"^https://github.com/[^/]+/\"; \"https://github.com/selftest-fork/\")"
if expect "every row source on a fork: the validator fails on 4.4/source" 1 \
    bash "$HERE/check_specvalidate.sh" "$BIN/specvalidate" "$T/fork" "$T/affected.txt" "$T/base"; then
  grep -q "^FAIL|$sidx|[^|]*|4.4/source|" "$T/out" || { echo "SELFTEST FAIL: no 4.4/source finding on a source on a fork"; cat "$T/out"; failed=1; }
fi
if expect "the same, as a release older than the newest: the validator only notes it" 0 \
    bash "$HERE/check_specvalidate.sh" --not-newest "$BIN/specvalidate" "$T/fork" "$T/affected.txt" "$T/base"; then
  grep -q "^NOTE|$sidx|[^|]*|4.4/source|" "$T/out" || { echo "SELFTEST FAIL: no 4.4/source note"; cat "$T/out"; failed=1; }
fi

# A row's class and reason are judged against the release's registry, so only the newest release
# fails on them; an older one notes them, and the boot matrix declares the drop it would make.
FIRST_CLASSED="(.proposal.specs[] | select(.index == \"$sidx\") | .errors.rows) |= (([.[].class != null] | index(true)) as \$i | .[\$i]"
mutate classless "$sfile" "$FIRST_CLASSED |= del(.class, .reason))"
if expect "a row's class taken away: the validator fails on 4.1/class" 1 \
    bash "$HERE/check_specvalidate.sh" "$BIN/specvalidate" "$T/classless" "$T/affected.txt" "$T/base"; then
  grep -q "^FAIL|$sidx|[^|]*|4.1/class|" "$T/out" || { echo "SELFTEST FAIL: no 4.1/class finding on a row without its class"; cat "$T/out"; failed=1; }
fi
if expect "the same, as a release older than the newest: the validator only notes it" 0 \
    bash "$HERE/check_specvalidate.sh" --not-newest "$BIN/specvalidate" "$T/classless" "$T/affected.txt" "$T/base"; then
  grep -q "^NOTE|$sidx|[^|]*|4.1/class|" "$T/out" || { echo "SELFTEST FAIL: no 4.1/class note"; cat "$T/out"; failed=1; }
fi

mutate badreason "$sfile" "$FIRST_CLASSED.reason = \"selftest_not_a_reason\")"
if expect "a row given a reason no class takes: the validator fails on 4.1/reason" 1 \
    bash "$HERE/check_specvalidate.sh" "$BIN/specvalidate" "$T/badreason" "$T/affected.txt" "$T/base"; then
  grep -q "^FAIL|$sidx|[^|]*|4.1/reason|" "$T/out" || { echo "SELFTEST FAIL: no 4.1/reason finding on a row with a bad reason"; cat "$T/out"; failed=1; }
fi
if expect "the same, as a release older than the newest: the validator only notes it" 0 \
    bash "$HERE/check_specvalidate.sh" --not-newest "$BIN/specvalidate" "$T/badreason" "$T/affected.txt" "$T/base"; then
  grep -q "^NOTE|$sidx|[^|]*|4.1/reason|" "$T/out" || { echo "SELFTEST FAIL: no 4.1/reason note"; cat "$T/out"; failed=1; }
fi

mutate stateful0 "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections[]?.apis[]? | select(.name == "eth_sendRawTransaction") | .category.stateful) = 0'
lock "$T/stateful0" "$T/stateful0-lock.json"
if expect "ETH1 eth_sendRawTransaction at stateful 0: the write lock fails" 1 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/stateful0-lock.json"; then
  grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|' "$T/out" || { echo "SELFTEST FAIL: ETH1 not named"; cat "$T/out"; failed=1; }
  grep -q "^FAIL|$importer|jsonrpc eth_sendRawTransaction|" "$T/out" || { echo "SELFTEST FAIL: the importer $importer not named"; cat "$T/out"; failed=1; }
fi

mutate deleted "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections[]?.apis) |= map(select(.name != "eth_sendRawTransaction"))'
lock "$T/deleted" "$T/deleted-lock.json"
if expect "ETH1 eth_sendRawTransaction deleted: the write lock fails" 1 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/deleted-lock.json"; then
  grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|no longer declares' "$T/out" || { echo "SELFTEST FAIL: ETH1 not named"; cat "$T/out"; failed=1; }
fi

mutate offapi "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections[]?.apis[]? | select(.name == "eth_sendRawTransaction") | .enabled) = false'
lock "$T/offapi" "$T/offapi-lock.json"
if expect "ETH1 eth_sendRawTransaction disabled: the write lock only warns" 0 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/offapi-lock.json"; then
  grep -q '^WARN|ETH1|jsonrpc eth_sendRawTransaction|disables a listed write' "$T/out" || { echo "SELFTEST FAIL: no warning on ETH1"; cat "$T/out"; failed=1; }
fi

# The disabled write deleted by a later change: offapi is that change's base.
if expect "ETH1 eth_sendRawTransaction disabled, then deleted: the write lock fails" 1 \
    bash "$HERE/check_write_lock.sh" "$T/offapi-lock.json" "$T/deleted-lock.json"; then
  grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|deletes a listed write the base disables' "$T/out" || { echo "SELFTEST FAIL: ETH1 not named"; cat "$T/out"; failed=1; }
fi

# ETH1's collection holding the write, copied onto a second internal path (the base), then the write
# dropped from the copy only (the head).
SECOND_PATH='(.proposal.specs[] | select(.index == "ETH1") | .api_collections) |=
  (. + [map(select(any(.apis[]?; .name == "eth_sendRawTransaction"))) | first | .collection_data.internal_path = "/selftest"])'
mutate twopaths "$efile" "$SECOND_PATH"
mutate onepath "$efile" "$SECOND_PATH"' | (.proposal.specs[] | select(.index == "ETH1") | .api_collections[] | select(.collection_data.internal_path == "/selftest") | .apis) |= map(select(.name != "eth_sendRawTransaction"))'
lock "$T/twopaths" "$T/twopaths-lock.json"
lock "$T/onepath" "$T/onepath-lock.json"
expect "ETH1 eth_sendRawTransaction on two internal paths: the write lock passes" 0 \
  bash "$HERE/check_write_lock.sh" "$T/twopaths-lock.json" "$T/twopaths-lock.json" || true
if expect "ETH1 eth_sendRawTransaction dropped from one internal path of two: the write lock fails" 1 \
    bash "$HERE/check_write_lock.sh" "$T/twopaths-lock.json" "$T/onepath-lock.json"; then
  grep -q '^FAIL|ETH1|jsonrpc /selftest eth_sendRawTransaction|no longer declares a listed write' "$T/out" || { echo "SELFTEST FAIL: ETH1 not failed on the path it lost the write on"; cat "$T/out"; failed=1; }
  if grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|' "$T/out"; then
    echo "SELFTEST FAIL: ETH1 failed on the path that keeps the write"; cat "$T/out"; failed=1
  fi
fi
# The copy's path retired whole (the head is the base fixture), and the write dropped from the root
# collection only: the router looks a request on a path it doesn't serve, and one on the root url,
# up by the api name alone, in every enabled collection, and finds the write (MAG-6081).
expect "ETH1's second internal path retired, the root still declaring the write: the write lock passes" 0 \
  bash "$HERE/check_write_lock.sh" "$T/twopaths-lock.json" "$T/base-lock.json" || true
mutate rootdrop "$efile" "$SECOND_PATH"' | (.proposal.specs[] | select(.index == "ETH1") | .api_collections[] | select(.collection_data.internal_path == "" and .collection_data.add_on == "") | .apis) |= map(select(.name != "eth_sendRawTransaction"))'
lock "$T/rootdrop" "$T/rootdrop-lock.json"
expect "eth_sendRawTransaction dropped from ETH1's root collection, kept on the second path: the write lock passes" 0 \
  bash "$HERE/check_write_lock.sh" "$T/twopaths-lock.json" "$T/rootdrop-lock.json" || true

mutate offcoll "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections[]? | select(any(.apis[]?; .name == "eth_sendRawTransaction")) | .enabled) = false'
lock "$T/offcoll" "$T/offcoll-lock.json"
if expect "ETH1's collection holding eth_sendRawTransaction disabled: the write lock fails on the importer" 1 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/offcoll-lock.json"; then
  if grep -q '^FAIL|ETH1|' "$T/out" || ! grep -q '^WARN|ETH1|jsonrpc eth_sendRawTransaction|disables a listed write' "$T/out"; then
    echo "SELFTEST FAIL: ETH1 must only warn: the router refuses a request on a path no enabled collection serves"; grep -E '^(FAIL|WARN)\|ETH1\|' "$T/out"; failed=1
  fi
  grep -q "^FAIL|$importer|jsonrpc eth_sendRawTransaction|no longer declares a listed write" "$T/out" \
    || { echo "SELFTEST FAIL: the importer $importer not failed"; cat "$T/out"; failed=1; }
fi

# The write moves into ETH1's first add-on collection on its own path, and that collection is
# disabled: the base collection still serves the path.
# shellcheck disable=SC2016 # $base, $write and $addon are jq variables, not the shell's
mutate offaddon "$efile" '(.proposal.specs[] | select(.index == "ETH1") | .api_collections) |= (
    (map(select(any(.apis[]?; .name == "eth_sendRawTransaction"))) | first) as $base
    | ([.[] | .apis[]? | select(.name == "eth_sendRawTransaction")] | first) as $write
    | (map(.collection_data.add_on != "" and .collection_data.type == $base.collection_data.type
           and .collection_data.internal_path == $base.collection_data.internal_path) | index(true)) as $addon
    | if $addon == null then error("ETH1 has no add-on collection on the path of its eth_sendRawTransaction") else . end
    | to_entries
    | map(if .key == $addon then .value |= (.apis += [$write] | .enabled = false)
          elif any(.value.apis[]?; .name == "eth_sendRawTransaction") then .value.apis |= map(select(.name != "eth_sendRawTransaction"))
          else . end)
    | map(.value))' || { echo "cannot build the disabled add-on case" >&2; exit 2; }
lock "$T/offaddon" "$T/offaddon-lock.json"
if expect "eth_sendRawTransaction only in a disabled add-on collection of ETH1: the write lock fails" 1 \
    bash "$HERE/check_write_lock.sh" "$T/base-lock.json" "$T/offaddon-lock.json"; then
  grep -q '^FAIL|ETH1|jsonrpc eth_sendRawTransaction|only a disabled collection has this listed write, on a path the spec still serves' "$T/out" \
    || { echo "SELFTEST FAIL: ETH1 not failed for the write its disabled add-on collection holds"; cat "$T/out"; failed=1; }
fi

if [[ $failed -ne 0 ]]; then
  echo "RESULT: FAIL (a check did not behave: it cannot be trusted with this router release)"
  exit 1
fi
echo "RESULT: PASS (every check failed on its bad change and passed on none)"
