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
#   | Testnet index | Y |    names must be in the file. A row names the indexes
#                            that open its cell, joined by `,` `/` `+` `&` or
#                            "and" (`BTCT4, BTCS`); the prose after them names
#                            nothing. A Testnet row that opens with none, n/a,
#                            no (public) testnet, not created, not used,
#                            omitted or dropped, directly or right after its
#                            index (`SDNT — not created`), or that is empty or
#                            a dash, names no testnet. The same words later in
#                            the cell (`IOTAT (archive omitted on testnet)`)
#                            are prose. The label may carry markup or a
#                            trailing note (`| **Testnet index** (if any) |`).
#   ## Add testnet: Y on …   the add-testnet heading: the file must ship Y,
#                            enabled.
#   ## New chain spec: …     a new-chain body also claims the file holds
#                            nothing else: with no testnet named, any index
#                            besides X fails; with one named, an extra index
#                            (a devnet beside the testnet) is only reported.
#                            And no entry it ships may be `enabled: false`:
#                            that is the placeholder #123 and #124 shipped.
#
# A body with none of these (update, add-collection, a hand-written PR) makes
# no index claim, and the guard reports without asserting. A Testnet row of
# none is asserted against the file only on a new-chain body. Struck-through
# text (`~~…~~`, `~…~`, `<del>…</del>`, `<s>…</s>`) is ignored, so a row
# corrected in place reads as its new value.
#
# Backtested on the 98 lava-specs PR bodies in these shapes. Beyond #123/#124
# it flags #80 (body APTOS, file APT1) and two closed PRs whose files never
# matched their bodies (#82, #86); every other body passes. #123 and #124 fail
# twice over: their first bodies against the files after the deletion
# (MISSING), and against the files before it, which shipped the placeholder
# (DISABLED_ENTRY).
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
DISABLED=$(jq -r '.proposal.specs[] | select(.enabled == false) | .index' "$SPEC" | sort -u)
echo "=== INDEXES IN FILE ==="
if [[ -n "$ACTUAL" ]]; then
  for idx in $ACTUAL; do
    if printf '%s\n' "$DISABLED" | grep -qx "$idx"; then echo "  $idx (enabled: false)"; else echo "  $idx"; fi
  done
else
  echo "  (none)"
fi
echo

clean_cell() { printf '%s' "$1" | tr -d '`*' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
# split_cell <cell>: IDXS gets the indexes that open the cell, one per line, and
# REST what follows them. An index is uppercase letters and digits with at least
# one letter (ETH1, BTCT4, 0G), standing as its own token: the `N` of "No
# testnet" is not one. Indexes are joined by `,` `/` `+` `&` or "and"; the list
# ends at the first word that is not an index, so "BSXT (Basilisk Testnet, EVM)"
# names BSXT alone.
IDXS=""; REST=""
split_cell() {
  local v re sep
  v=$(clean_cell "$1"); IDXS=""
  re='^([A-Z0-9]*[A-Z][A-Z0-9]*)([^A-Za-z0-9_].*)?$'
  sep='^[[:space:]]*(,|/|\+|&|and[[:space:]])[[:space:]]*(.*)$'
  while [[ $v =~ $re ]]; do
    IDXS="$IDXS${BASH_REMATCH[1]}"$'\n'
    v=${BASH_REMATCH[2]}
    if [[ $v =~ $sep ]]; then v=${BASH_REMATCH[2]}; else break; fi
  done
  REST=$v
}
cell_indexes() { split_cell "$1"; printf '%s' "$IDXS"; }
# A testnet row that says the testnet was left out, in the wording the bodies on
# main use for it: "none (no public testnet)", "XRTT — not used, testnet entry
# omitted", "SDNT — not created", or an empty cell or a dash. The words must open
# the cell or follow its index directly: in "IOTAT (archive extension omitted on
# testnet)" the testnet is IOTAT, and "omitted" is about something else.
NONE_RE='^(-|—|–|:|,|;|\(|[[:space:]])*(none|n/a|no( public)? testnet|not (used|created|emitted|shipped)|omitted|dropped)([^A-Za-z0-9]|$)'
names_no_testnet() {
  local v; v=$(clean_cell "$1")
  [[ -z "$v" ]] && return 0
  printf '%s' "$v" | grep -qE '^(-|—|–)([^A-Za-z0-9]|$)' && return 0
  # Checked on the whole cell first: "N/A" would otherwise split into N and A.
  printf '%s' "$v" | grep -qiE "$NONE_RE" && return 0
  split_cell "$v"
  printf '%s' "$REST" | grep -qiE "$NONE_RE"
}
row_value() { printf '%s\n' "$1" | awk -F'|' '{print $3}'; }
# A row whose label cell reads "<label>", in any case, with markup around it or a
# note after it: `| Testnet index |`, `| **Testnet index** |`, `| Testnet index (if any) |`.
label_rows() {
  printf '%s\n' "$SANITIZED" | grep -iE "^[[:space:]]*\|[[:space:]]*[*_\`]*[[:space:]]*$1([^A-Za-z0-9|][^|]*)?\|" || true
}

NAMED=""; MAIN_IDX=""; TEST_IDX=""; TEST_NONE=0; KIND=""; SOURCE=""
if [[ $EXPECT_SET -eq 1 ]]; then
  NAMED=$(printf '%s' "$EXPECT" | tr ', ' '\n\n' | grep -v '^$' | sort -u || true)
  [[ -n "$NAMED" ]] || { echo "--expect needs at least one index (got: '$EXPECT')" >&2; exit 2; }
  KIND="exact"; SOURCE="--expect"
elif [[ -n "$BODY" ]]; then
  [[ -r "$BODY" ]] || { echo "cannot read body: $BODY" >&2; exit 2; }
  # GitHub strikes through `~~x~~`, `~x~` (a tilde run that opens and closes on
  # a non-space, so "~2s … ~24h" stays), `<del>` and `<s>`.
  SANITIZED=$(sed -E 's/~~[^~]*~~//g
    s/~[^~[:space:]]([^~]*[^~[:space:]])?~//g
    s#<([dD][eE][lL]|[sS])>[^<]*</([dD][eE][lL]|[sS])>##g' "$BODY")

  MAIN_ROWS=$(label_rows 'mainnet index')
  TEST_ROWS=$(label_rows 'testnet index')
  ADD_HEADS=$(printf '%s\n' "$SANITIZED" | grep -iE '^[[:space:]]*#+[[:space:]]*add testnet:' || true)
  NEW_HEADS=$(printf '%s\n' "$SANITIZED" | grep -iE '^[[:space:]]*#+[[:space:]]*new chain spec:' || true)

  n_main=0; [[ -n "$MAIN_ROWS" ]] && n_main=$(printf '%s\n' "$MAIN_ROWS" | wc -l | tr -d ' ')
  n_test=0; [[ -n "$TEST_ROWS" ]] && n_test=$(printf '%s\n' "$TEST_ROWS" | wc -l | tr -d ' ')
  if [[ $n_main -gt 1 || $n_test -gt 1 ]]; then
    echo "AMBIGUOUS | the body has $n_main 'Mainnet index' and $n_test 'Testnet index' rows; one of each at most"
    echo "RESULT: FAIL (unverifiable)"; exit 2
  fi
  if [[ $n_main -eq 1 ]]; then
    MAIN_IDX=$(cell_indexes "$(row_value "$MAIN_ROWS")")
    [[ -n "$MAIN_IDX" ]] || { echo "UNPARSEABLE | 'Mainnet index' row names no index: $MAIN_ROWS"; echo "RESULT: FAIL (unverifiable)"; exit 2; }
  fi
  if [[ $n_test -eq 1 ]]; then
    TEST_VAL=$(row_value "$TEST_ROWS")
    if names_no_testnet "$TEST_VAL"; then
      TEST_NONE=1
    else
      TEST_IDX=$(cell_indexes "$TEST_VAL")
      [[ -n "$TEST_IDX" ]] || { echo "UNPARSEABLE | 'Testnet index' row names neither an index nor none: $TEST_ROWS"; echo "RESULT: FAIL (unverifiable)"; exit 2; }
    fi
  fi
  ADD_IDX=""
  if [[ -n "$ADD_HEADS" ]]; then
    ADD_IDX=$(cell_indexes "$(printf '%s\n' "$ADD_HEADS" | tail -1 | sed -E 's/^[[:space:]]*#+[[:space:]]*[Aa][Dd][Dd] [Tt][Ee][Ss][Tt][Nn][Ee][Tt]:[[:space:]]*//')")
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
if [[ $TEST_NONE -eq 1 ]]; then
  if [[ "$KIND" == "new-chain" ]]; then
    echo "claim: no testnet entry (the Testnet index row names none)"
  else
    echo "INFO: the Testnet index row names none; only a new-chain body claims that for the whole file, so it is not asserted"
  fi
fi
echo
rc=0
for idx in $NAMED; do
  if ! printf '%s\n' "$ACTUAL" | grep -qx "$idx"; then
    echo "MISSING | $idx | the body names it, the file does not ship it"; rc=1
  fi
done
# A new chain ships no disabled spec entry, and an added testnet ships enabled:
# a disabled entry under a body that names it is the placeholder #123 and #124
# shipped before the entry was deleted by hand (MAG-3343).
PLACEHOLDER_SCOPE=""
[[ "$KIND" == "new-chain" ]] && PLACEHOLDER_SCOPE=$ACTUAL
[[ "$KIND" == "add-testnet" ]] && PLACEHOLDER_SCOPE=$ADD_IDX
for idx in $PLACEHOLDER_SCOPE; do
  if printf '%s\n' "$DISABLED" | grep -qx "$idx"; then
    echo "DISABLED_ENTRY | $idx | ships \`enabled: false\` at spec level; a chain with no public testnet ships its mainnet entry alone, never a placeholder"; rc=1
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
