#!/usr/bin/env bash
# check_spec_indexes.sh — the spec indexes a PR body names must be the ones the
# file ships.
#
# Two new-chain PRs shipped a body about an index their file did not contain:
#
#   PR #123 (basilisk.json)  body: "| Testnet index | BSXT |", file: BSX only
#   PR #124 (bifrost.json)   body: "| Testnet index | BNCT |", file: BNC only
#
# Both chains have no public testnet. create-spec emitted a disabled placeholder
# testnet entry anyway, the entry was deleted by hand after the PR opened, and
# nothing compared the body with the file again: spec_pipeline.yml runs on
# `opened` only, so the reviewed, approved description kept documenting an
# index the merged file does not have (MAG-3343).
#
# Deliberately OFFLINE, like check_disabled_count.sh: jq + bash, no endpoint.
# It checks the claims a body makes in a fixed, generated shape, not every
# sentence that mentions an index:
#
#   | Mainnet index | X |    create_spec.yml's index rows. Every index a row
#   | Testnet index | Y |    names must be in the file. A Testnet row that says
#                            none, not created, not used, omitted or dropped
#                            (or is empty or a dash) names no testnet.
#   ## Add testnet: Y on …   the add-testnet heading: the file must ship Y.
#   ## New chain spec: …     a new-chain body also claims the file holds
#                            nothing else: with no testnet named, any index
#                            besides X fails; with one named, an extra index
#                            (a devnet beside the testnet) is only reported.
#
# A body with none of these (update, add-collection, a hand-written PR) makes
# no index claim, and the guard reports without asserting. Struck-through text
# (~~…~~) is ignored, so a row corrected in place reads as its new value.
#
# Backtested on the 98 lava-specs PR bodies in these shapes. Beyond #123/#124
# it flags #80 (body APTOS, file APT1) and two closed PRs whose files never
# matched their bodies (#82, #86); every other body passes.
#
# Usage:
#   check_spec_indexes.sh <spec.json> --body <pr_body.md>
#   check_spec_indexes.sh <spec.json> --expect <IDX[,IDX…]>   # exact set
#   check_spec_indexes.sh <spec.json>                         # report only
#
# Exit: 0 PASS/report · 1 the body and the file disagree · 2 usage, unparseable
#       input, or a body whose claim is ambiguous.
set -euo pipefail
export LC_ALL=C

SPEC=""; BODY=""; EXPECT=""; EXPECT_SET=0
need_value() { [[ $# -ge 2 ]] || { echo "flag $1 requires a value" >&2; exit 2; }; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --body)   need_value "$@"; BODY="$2"; shift 2 ;;
    --expect) need_value "$@"; EXPECT="$2"; EXPECT_SET=1; shift 2 ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *)  SPEC="$1"; shift ;;
  esac
done
[[ -n "$SPEC" ]] || { echo "usage: $0 <spec.json> [--body <pr_body.md> | --expect <IDX,…>]" >&2; exit 2; }
[[ -r "$SPEC" ]] || { echo "cannot read spec: $SPEC" >&2; exit 2; }
jq empty "$SPEC" 2>/dev/null || { echo "INVALID_JSON | $SPEC" >&2; echo "RESULT: FAIL (invalid JSON)"; exit 2; }
jq -e '.proposal.specs | type == "array"' "$SPEC" >/dev/null 2>&1 || {
  echo "UNEXPECTED_SHAPE | $SPEC has no .proposal.specs array" >&2
  echo "RESULT: FAIL (unexpected spec shape)"; exit 2; }

ACTUAL=$(jq -r '.proposal.specs[].index' "$SPEC" | sort -u)
echo "=== INDEXES IN FILE ==="
if [[ -n "$ACTUAL" ]]; then printf '%s\n' "$ACTUAL" | sed 's/^/  /'; else echo "  (none)"; fi
echo

# An index is uppercase letters and digits with at least one letter (ETH1, BTCT4,
# 0G). Anything else at the start of a row's value names no index.
first_index() {
  printf '%s' "$1" | tr -d '`*' | sed 's/^[[:space:]]*//' | grep -oE '^[A-Z0-9]*[A-Z][A-Z0-9]*' | head -1 || true
}
# A testnet row that says the testnet was left out, in the wording the bodies on
# main use for it: "none (no public testnet)", "XRTT — not used, testnet entry
# omitted", "SDNT — not created", or an empty cell or a dash.
names_no_testnet() {
  local v; v=$(printf '%s' "$1" | tr -d '`*' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [[ -z "$v" ]] && return 0
  printf '%s' "$v" | grep -qiE '^(none|n/a|-|—|–)([^A-Za-z0-9]|$)|not (used|created|emitted|shipped)|omitted|dropped|no public testnet'
}
row_value() { printf '%s\n' "$1" | awk -F'|' '{print $3}'; }

NAMED=""; MAIN_IDX=""; TEST_IDX=""; TEST_NONE=0; KIND=""; SOURCE=""
if [[ $EXPECT_SET -eq 1 ]]; then
  NAMED=$(printf '%s' "$EXPECT" | tr ', ' '\n\n' | grep -v '^$' | sort -u || true)
  [[ -n "$NAMED" ]] || { echo "--expect needs at least one index (got: '$EXPECT')" >&2; exit 2; }
  KIND="exact"; SOURCE="--expect"
elif [[ -n "$BODY" ]]; then
  [[ -r "$BODY" ]] || { echo "cannot read body: $BODY" >&2; exit 2; }
  SANITIZED=$(sed 's/~~[^~]*~~//g' "$BODY")

  MAIN_ROWS=$(printf '%s\n' "$SANITIZED" | grep -iE '^[[:space:]]*\|[[:space:]]*mainnet index[[:space:]]*\|' || true)
  TEST_ROWS=$(printf '%s\n' "$SANITIZED" | grep -iE '^[[:space:]]*\|[[:space:]]*testnet index[[:space:]]*\|' || true)
  ADD_HEADS=$(printf '%s\n' "$SANITIZED" | grep -iE '^[[:space:]]*#+[[:space:]]*add testnet:' || true)
  NEW_HEADS=$(printf '%s\n' "$SANITIZED" | grep -iE '^[[:space:]]*#+[[:space:]]*new chain spec:' || true)

  n_main=0; [[ -n "$MAIN_ROWS" ]] && n_main=$(printf '%s\n' "$MAIN_ROWS" | wc -l | tr -d ' ')
  n_test=0; [[ -n "$TEST_ROWS" ]] && n_test=$(printf '%s\n' "$TEST_ROWS" | wc -l | tr -d ' ')
  if [[ $n_main -gt 1 || $n_test -gt 1 ]]; then
    echo "AMBIGUOUS | the body has $n_main 'Mainnet index' and $n_test 'Testnet index' rows; one of each at most"
    echo "RESULT: FAIL (unverifiable)"; exit 2
  fi
  if [[ $n_main -eq 1 ]]; then
    MAIN_IDX=$(first_index "$(row_value "$MAIN_ROWS")")
    [[ -n "$MAIN_IDX" ]] || { echo "UNPARSEABLE | 'Mainnet index' row names no index: $MAIN_ROWS"; echo "RESULT: FAIL (unverifiable)"; exit 2; }
  fi
  if [[ $n_test -eq 1 ]]; then
    TEST_VAL=$(row_value "$TEST_ROWS")
    if names_no_testnet "$TEST_VAL"; then
      TEST_NONE=1
    else
      TEST_IDX=$(first_index "$TEST_VAL")
      [[ -n "$TEST_IDX" ]] || { echo "UNPARSEABLE | 'Testnet index' row names neither an index nor none: $TEST_ROWS"; echo "RESULT: FAIL (unverifiable)"; exit 2; }
    fi
  fi
  ADD_IDX=""
  if [[ -n "$ADD_HEADS" ]]; then
    ADD_IDX=$(first_index "$(printf '%s\n' "$ADD_HEADS" | tail -1 | sed -E 's/^[[:space:]]*#+[[:space:]]*[Aa][Dd][Dd] [Tt][Ee][Ss][Tt][Nn][Ee][Tt]:[[:space:]]*//')")
    [[ -n "$ADD_IDX" ]] || { echo "UNPARSEABLE | 'Add testnet' heading names no index"; echo "RESULT: FAIL (unverifiable)"; exit 2; }
  fi
  NAMED=$(printf '%s\n%s\n%s\n' "$MAIN_IDX" "$TEST_IDX" "$ADD_IDX" | grep -v '^$' | sort -u || true)
  if [[ -n "$ADD_IDX" ]]; then KIND="add-testnet"
  elif [[ -n "$NEW_HEADS" && -n "$MAIN_IDX" ]]; then KIND="new-chain"
  else KIND="rows"; fi
  SOURCE="$BODY ($KIND)"
fi

if [[ -z "$NAMED" ]]; then
  if [[ -n "$BODY" ]]; then
    echo "INFO: the body makes no index claim (no index rows, no add-testnet heading) — nothing to assert"
  else
    echo "INFO: no claim supplied — reporting only, not asserting"
  fi
  echo "RESULT: PASS (report only)"
  exit 0
fi

echo "claim: $(printf '%s' "$NAMED" | tr '\n' ' ')(from $SOURCE)"
[[ $TEST_NONE -eq 1 ]] && echo "claim: no testnet entry (the Testnet index row names none)"
echo
rc=0
for idx in $NAMED; do
  if ! printf '%s\n' "$ACTUAL" | grep -qx "$idx"; then
    echo "MISSING | $idx | the body names it, the file does not ship it"; rc=1
  fi
done
# Only an exact claim and a new-chain body speak for the whole file.
if [[ "$KIND" == "exact" || "$KIND" == "new-chain" ]]; then
  for idx in $ACTUAL; do
    printf '%s\n' "$NAMED" | grep -qx "$idx" && continue
    if [[ "$KIND" == "exact" || -z "$TEST_IDX" ]]; then
      echo "UNCLAIMED | $idx | the file ships it, the body says the file holds only $(printf '%s' "$NAMED" | tr '\n' ' ')"; rc=1
    else
      echo "NOTE | $idx | the file also ships it; the index rows name $(printf '%s' "$NAMED" | tr '\n' ' ')"
    fi
  done
fi
if [[ $rc -eq 0 ]]; then
  echo "RESULT: PASS (every index the body names is in the file)"
  exit 0
fi
echo "RESULT: FAIL (correct the body's index rows, and the prose about them, or the file)"
exit 1
