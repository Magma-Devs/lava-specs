#!/usr/bin/env bash
# check_write_lock.sh — fails a change that clears or omits `stateful` on an api smart-router's
# write-method table lists (smart-router PRD for per-chain error classification, §4.5; MAG-5846).
#
#   check_write_lock.sh <base-lock.json> <head-lock.json> [<affected-file>]
#
# Both reports are writelock's (.github/ci/writelock, built inside a smart-router release), run over
# the change's base and head. Per spec, after its imports expand, each list names an api where a
# request for it arrives (the interface, and the internal path or, on REST, the verb and route):
# `forced`, the listed writes the spec leaves non-stateful, which the router loads stateful anyway;
# `declared`, the listed writes it declares enabled; `present`, the ones it declares at all in an
# enabled collection, enabled or not; `refused`, every api of a disabled collection the router
# refuses a request for; `relayed_as_default`, every api of a disabled collection on a path the spec
# still serves. On JSON-RPC, a request on the root url, or on a path the spec doesn't serve, is
# looked up by the api's name alone, in every enabled collection: `declared` and `present` name an
# api of a collection on a path at the bare interface too, and `paths` lists the internal paths
# the spec serves. So an api the base had on a path the head no longer serves is looked up at the
# head's bare interface, where a request on that path now lands (MAG-6081); a head report without
# `paths` serves every path. What the change introduces fails:
#
#   - an api forced at head and not at base, in any spec: the change cleared it, cleared it in a
#     parent the spec imports, or added a listed write without it;
#   - a listed write the base has (enabled or disabled) that the head no longer has at all where a
#     request for it lands, in a spec the head still has: a request for it there is relayed as a
#     read, to one provider, where the router handled it as a write or refused it. So is a write
#     dropped from one internal path of several that the head still serves, and a disabled write
#     deleted, even by a change after the one that disabled it (MAG-6081);
#   - a listed write the base has that the head has only in a disabled collection on a path an
#     enabled collection without an add-on still serves (a disabled add-on collection beside its
#     base one): a router release without smart-router #869 relays it as Default-<api>, the same way;
#   - a spec that expanded at base and does not at head, or a new spec that does not expand.
#
# A listed write the head disables is a warning: the router refuses a request for a disabled api
# (smart-router #490), and for a method of a disabled collection on a path the spec no longer serves
# (api not supported). Once min_router carries #869, relayed_as_default can be a warning too. What
# was forced or broken at base already is main's; it is reported as a warning for the specs in
# affected-file (affected_specs.sh), and left out elsewhere. A spec the head deleted is other
# guards' business, and so is a listed write in a disabled collection at base: the lock skips such
# a collection, so the report can't tell its writes from its reads. At the bare interface, a listed
# write no enabled collection holds any more fails even when no root collection without an add-on
# is left to relay it, where the router refuses it: the reports don't carry that.
#
# Exit: 0 PASS · 1 FAIL · 2 usage or unreadable input.
set -euo pipefail

[[ $# -eq 2 || $# -eq 3 ]] || { echo "usage: $0 <base-lock.json> <head-lock.json> [<affected-file>]" >&2; exit 2; }
BASE="$1"
HEAD="$2"
AFFECTED="${3:-}"
for f in "$BASE" "$HEAD"; do
  jq -e 'type == "object"' "$f" >/dev/null 2>&1 || { echo "cannot read a lock report: $f" >&2; exit 2; }
done
if [[ -n "$AFFECTED" ]]; then
  [[ -r "$AFFECTED" ]] || { echo "cannot read: $AFFECTED" >&2; exit 2; }
  scope=$(jq -R . "$AFFECTED" | jq -s -c 'map(select(length > 0))')
else
  scope='[]'
fi

lines=$(jq -n -r --slurpfile base "$BASE" --slurpfile head "$HEAD" --argjson scope "$scope" '
  ($base[0]) as $b | ($head[0]) as $h
  | def list($r; $k): [($r[$k] // {}) | to_entries[] | .key as $w | .value[] | [$w, .]];
    def has($r; $k; $p): any(list($r; $k)[]; . == $p);
    # Where report $r has a request for an api named at $where land: on a JSON-RPC path $r does not
    # serve, at the bare interface, where the router looks the api up by name.
    def at($r; $where):
      if ($where | startswith("jsonrpc ")) and $r.paths != null
         and (any(($r.paths.jsonrpc // [])[]; . == ($where | ltrimstr("jsonrpc "))) | not)
      then "jsonrpc" else $where end;
    $h | keys[] as $spec
    | ($h[$spec]) as $now | ($b[$spec]) as $was
    | ($scope | index($spec) != null) as $reached
    | if $now.error then
        if $was == null then "FAIL|\($spec)||the new spec does not expand: \($now.error)"
        elif ($was.error | not) then "FAIL|\($spec)||the spec expanded at base and no longer does: \($now.error)"
        elif $reached then "WARN|\($spec)||the spec does not expand, at base either: \($now.error)"
        else empty end
      else
        (list($now; "forced")[] as [$where, $api]
          | if has($was; "forced"; [$where, $api]) then
              if $reached then "WARN|\($spec)|\($where) \($api)|non-stateful at base already: the router loads it stateful" else empty end
            else "FAIL|\($spec)|\($where) \($api)|the router lists it as a write, and this change leaves it non-stateful (the router loads it stateful anyway)"
            end),
        (if $was == null or $was.error then empty else
          list($was; "present")[] as [$where, $api]
          | has($was; "declared"; [$where, $api]) as $was_declared
          | [at($now; $where), $api] as $p
          | (if $p[0] != $where then " (the spec no longer serves this path: a request on it is looked up by the api name alone, in every enabled collection)" else "" end) as $moved
          | if has($now; "present"; $p) or has($now; "refused"; $p) then
              if $was_declared and (has($now; "declared"; $p) | not) then
                "WARN|\($spec)|\($where) \($api)|disables a listed write: the router refuses a request for it\($moved)"
              else empty end
            elif has($now; "relayed_as_default"; $p) then
              "FAIL|\($spec)|\($where) \($api)|only a disabled collection has this listed write, on a path the spec still serves: a router release without smart-router #869 relays it as a read to one provider (disable the api itself instead)\($moved)"
            elif $was_declared then
              "FAIL|\($spec)|\($where) \($api)|no longer declares a listed write: the router no longer handles a request for it as a write\($moved)"
            else
              "FAIL|\($spec)|\($where) \($api)|deletes a listed write the base disables: the router relays a request for it as a read to one provider instead of refusing it (keep the api, disabled)\($moved)"
            end
        end)
      end')

fails=0
warns=0
while IFS='|' read -r verdict spec api detail; do
  [[ -z "$verdict" ]] && continue
  echo "$verdict|$spec|$api|$detail"
  where="$spec${api:+ $api}"
  if [[ "$verdict" == FAIL ]]; then
    fails=$((fails + 1))
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::error title=write-method lock::$where: $detail"
  else
    warns=$((warns + 1))
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning title=write-method lock::$where: $detail"
  fi
done <<<"$lines"

if [[ $fails -gt 0 ]]; then
  echo "RESULT: FAIL ($fails listed write(s) this change leaves non-stateful, removes or leaves relayed as a read, or spec(s) it breaks)"
  exit 1
fi
echo "RESULT: PASS ($warns warning(s): from before this change, or a listed write it disables)"
