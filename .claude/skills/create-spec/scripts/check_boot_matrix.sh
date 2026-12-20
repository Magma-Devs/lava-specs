#!/usr/bin/env bash
# check_boot_matrix.sh — the boot matrix (smart-router PRD for per-chain error classification, §8.2;
# MAG-5847): every chain a change reaches boots with the change's specs on a router release, and
# keeps its `errors` section unless a declaration says that release drops it.
#
#   check_boot_matrix.sh <bootmatrix> <router> <catalog-dir> [<chains-file>|- [<base-dir>]]
#
# bootmatrix is .github/ci/bootmatrix built inside the smart-router release named router, as
# spec_errors.yml builds it: the release's own bundle loader, expansion, boot check and chain parsers.
# chains-file lists the chains to boot, one per line ("-" or none: every spec in the catalog). Each
# chain boots on every interface its spec serves in an enabled collection, as an endpoint boots up to
# its first dial. For each endpoint:
#
#   boots, no_interface, absent   pass
#   fallback   the boot dropped the chain's errors section (smartrouter_spec_policy_fallback is 1,
#              and the chain runs on the router's own rules): DECLARED when a declaration names the
#              chain and the reason, and this router and the interface or none; otherwise WARN when
#              base-dir's chain drops it too on the same interface for the same reason and the base
#              doesn't declare it (main's, not this change's); otherwise FAIL, so removing a
#              declaration the chain still needs fails
#   fails      the endpoint doesn't boot (the spec doesn't expand, or the parser refuses it): WARN
#              when base-dir's doesn't either, otherwise FAIL. No declaration covers it
#
# The bundle itself not loading fails whatever the base: a router given the catalog as its bundle
# would not start. A declaration for this router that matches no drop is a warning, it can go: its chain booted
# here with its section kept, on its interface if it names one; the catalog has no such chain
# (reported absent, or missing from a run over every chain); or the chain serves no such interface.
# Left in place, it would cover the drop of a chain or interface that comes back.
#
# Declarations: $BOOT_MATRIX_DECLARED, by default <catalog-dir>/.github/ci/bootmatrix/declared.json,
# so a PR's own declarations count and its diff shows them; the base's are
# <base-dir>/.github/ci/bootmatrix/declared.json:
#
#   {"declared": [{"chain": "CANTO", "reason": "dependency_invalid", "routers": ["v1.8.0"],
#                  "interface": "rest", "why": "..."}]}
#
# chain, reason and why are required; routers (every release when absent) and interface (every
# interface when absent) narrow a declaration. A missing file declares nothing.
#
# Exit: 0 PASS · 1 FAIL · 2 usage, unreadable declarations, or bootmatrix could not run.
set -euo pipefail

usage() { echo "usage: $0 <bootmatrix> <router> <catalog-dir> [<chains-file>|- [<base-dir>]]" >&2; exit 2; }
[[ $# -ge 3 && $# -le 5 ]] || usage
BM="$1"
ROUTER="$2"
DIR="$3"
CHAINS="${4:--}"
BASEDIR="${5:-}"
[[ -x "$BM" ]] || { echo "not executable: $BM" >&2; exit 2; }
[[ -n "$ROUTER" ]] || usage
[[ -d "$DIR" ]] || { echo "not a directory: $DIR" >&2; exit 2; }
[[ "$CHAINS" == "-" || -r "$CHAINS" ]] || { echo "cannot read: $CHAINS" >&2; exit 2; }
[[ -z "$BASEDIR" || -d "$BASEDIR" ]] || { echo "not a directory: $BASEDIR" >&2; exit 2; }
DECLARED="${BOOT_MATRIX_DECLARED:-$DIR/.github/ci/bootmatrix/declared.json}"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/check_boot_matrix.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

declarations() { # file, copy: a missing file declares nothing
  if [[ ! -f "$1" ]]; then
    echo '{"declared": []}' > "$2"
    return
  fi
  jq -e '
    def text: type == "string" and length > 0;
    (.declared | type == "array")
    and all(.declared[];
      (.chain | text) and (.reason | text) and (.why | text)
      and (.routers == null or (.routers | type == "array" and length > 0 and all(.[]; text)))
      and (.interface == null or (.interface | text)))' "$1" >/dev/null 2>&1 \
    || { echo "RESULT: FAIL ($1 is not {\"declared\": [...]} with a chain, a reason and a why in every entry, and routers and interface, where given, set)" >&2; exit 2; }
  cp "$1" "$2"
}
declarations "$DECLARED" "$TMP/declared.json"
# The base's declarations say which of its drops were main's choice rather than main's breakage.
declarations "${BASEDIR:+$BASEDIR/.github/ci/bootmatrix/declared.json}" "$TMP/base-declared.json"

boot() { # dir, report: the boot's own lines go to a file, shown only when bootmatrix fails
  if ! "$BM" "$1" "$CHAINS" > "$2" 2> "$2.log" || ! jq -e 'type == "object"' "$2" >/dev/null 2>&1; then
    tail -20 "$2.log" >&2
    echo "RESULT: FAIL (bootmatrix could not boot $1 on smart-router $ROUTER)" >&2
    exit 2
  fi
}

boot "$DIR" "$TMP/head.json"
if bundle_error=$(jq -e -r '.error // empty | select(length > 0)' "$TMP/head.json"); then
  echo "FAIL|||bundle||$bundle_error"
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::error title=boot matrix, smart-router $ROUTER::the specs don't load as a bundle, so a router given them as one would not start: $bundle_error"
  echo "RESULT: FAIL (smart-router $ROUTER can't load the specs as its bundle)"
  exit 1
fi

echo '{"chains": []}' > "$TMP/base.json"
if [[ -n "$BASEDIR" ]]; then
  boot "$BASEDIR" "$TMP/base.json"
  if base_error=$(jq -e -r '.error // empty | select(length > 0)' "$TMP/base.json"); then
    echo "the base doesn't load as a bundle on smart-router $ROUTER either, so nothing here is main's: $base_error"
    echo '{"chains": []}' > "$TMP/base.json"
  fi
fi

every=false
[[ "$CHAINS" == "-" ]] && every=true
lines=$(jq -r --arg router "$ROUTER" --argjson every "$every" --slurpfile base "$TMP/base.json" --slurpfile decl "$TMP/declared.json" \
  --slurpfile basedecl "$TMP/base-declared.json" '
  def oneline: tostring | gsub("[\r\n]+"; " ");
  def findings:
    (.findings // []) as $f
    | ($f[:3] | map("\(.spec)\(if .item then " " + .item else "" end) [\(.rule)] \(.detail)") | join("; "))
      + (if ($f | length) > 3 then "; and \(($f | length) - 3) more" else "" end);
  def applies($e): .reason == $e.reason
    and (.routers == null or (.routers | index($router)) != null)
    and (.interface == null or .interface == $e.interface);
  ($base[0].chains // []) as $b
  | ($decl[0].declared) as $d
  | ($basedecl[0].declared) as $bd
  | (.chains // []) as $head
  | ($head[]
     | . as $e
     | if .outcome == "fallback" then
         ([$d[] | select(.chain == $e.chain and applies($e))] | first) as $hit
         | any($b[]; .chain == $e.chain and .interface == $e.interface and .outcome == "fallback" and .reason == $e.reason) as $onbase
         | any($bd[]; .chain == $e.chain and applies($e)) as $basedeclared
         | if $hit != null then "DECLARED|\(.chain)|\(.interface)|fallback|\(.reason)|\($hit.why | oneline)"
           elif $onbase and ($basedeclared | not)
             then "WARN|\(.chain)|\(.interface)|fallback|\(.reason)|\(findings | oneline)"
           elif $basedeclared
             then "FAIL|\(.chain)|\(.interface)|fallback|\(.reason)|the base declares this drop and the change removes the declaration: \(findings | oneline)"
           else "FAIL|\(.chain)|\(.interface)|fallback|\(.reason)|\(findings | oneline)" end
       elif .outcome == "fails" then
         if any($b[]; .chain == $e.chain and .interface == $e.interface and .outcome == "fails")
           then "WARN|\(.chain)|\(.interface)|fails||\(.error | oneline)"
           else "FAIL|\(.chain)|\(.interface)|fails||\(.error | oneline)" end
       else empty end),
    # A declaration for this router that matches no drop: its chain booted here, on its interface
    # if it names one, without the drop it declares; the catalog has no such chain; or the chain
    # serves no such interface. Nothing when this run did not boot the chain, or when the chain
    # does not expand, so its interfaces are not known.
    ($d[]
     | select(.routers == null or (.routers | index($router)) != null)
     | . as $decl
     | [$head[] | select(.chain == $decl.chain)] as $mine
     | [$mine[] | select(.outcome != "absent")] as $present
     | [$present[] | select($decl.interface == null or .interface == $decl.interface)] as $booted
     | (if ($mine | length) == 0 then (if $every then "gone" else empty end)
        elif ($present | length) == 0 then "gone"
        elif ($booted | length) == 0 then
          (if any($present[]; .outcome == "fails" and .interface == "") then empty else "unserved" end)
        elif any($booted[]; .outcome == "fallback" and .reason == $decl.reason) then empty
        else "kept" end) as $kind
     | ({kept: "boots with its errors section on smart-router \($router)",
         gone: "the catalog has no \(.chain)",
         unserved: "\(.chain) serves no \(.interface // "") interface"} | .[$kind]) as $what
     | "STALE|\(.chain)|\(.interface // "")|declared|\(.reason)|\($what): the declaration can go (\(.why | oneline))")' "$TMP/head.json")

fails=0
warns=0
declared=0
while IFS='|' read -r verdict chain iface outcome reason detail; do
  [[ -z "$verdict" ]] && continue
  where="$chain${iface:+ $iface}"
  case "$verdict" in
    FAIL)
      echo "FAIL|$chain|$iface|$outcome|$reason|$detail"
      fails=$((fails + 1))
      if [[ "$outcome" == fails ]]; then
        [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::error title=boot matrix, smart-router $ROUTER::$where doesn't boot: $detail"
      else
        [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::error title=boot matrix, smart-router $ROUTER [$reason]::$where boots without its errors section: $detail"
      fi
      ;;
    WARN)
      echo "WARN|$chain|$iface|$outcome|$reason|$detail"
      warns=$((warns + 1))
      [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning title=boot matrix, smart-router $ROUTER, not from this change::$where ${reason:+($reason) }$outcome on the base too: $detail"
      ;;
    DECLARED)
      echo "DECLARED|$chain|$iface|$outcome|$reason|$detail"
      declared=$((declared + 1))
      [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::notice title=boot matrix, smart-router $ROUTER, declared::$where boots without its errors section ($reason): $detail"
      ;;
    STALE)
      echo "WARN|$chain|$iface|declared|$reason|$detail"
      warns=$((warns + 1))
      [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning title=boot matrix, smart-router $ROUTER, stale declaration::$where is declared to drop its errors section ($reason): $detail"
      ;;
  esac
done <<<"$lines"

summary=$(jq -r '(.chains // []) as $c | "\($c | map(select(.outcome != "absent" and .outcome != "no_interface")) | length) endpoint(s) of \($c | map(.chain) | unique | length) chain(s)"' "$TMP/head.json")
if [[ $fails -gt 0 ]]; then
  echo "RESULT: FAIL ($summary on smart-router $ROUTER: $fails this change breaks, $declared declared, $warns warning(s))"
  exit 1
fi
echo "RESULT: PASS ($summary boot on smart-router $ROUTER: $declared declared drop(s), $warns warning(s))"
