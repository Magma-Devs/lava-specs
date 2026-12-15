#!/usr/bin/env bash
# check_update_diff.sh — declared-diff guard for "update an existing spec" mode.
#
# Update mode both ADDS what research found missing and CORRECTS drift in
# entries that already exist, so the add-testnet guard ("nothing pre-existing
# may change", check_preservation.sh) cannot be used here. This guard enforces
# the next-strongest property instead:
#
#     every semantic difference between base and candidate must be DECLARED,
#     in advance, in the plan file — and every declared change must be applied.
#
# An undeclared edit fails the run even when it is individually harmless. That
# is what keeps a re-emit of the file from silently drifting values the way
# PR #80 did (average_block_time 200->35, a parse arg block_height->block_hash),
# while still allowing update mode to deliberately fix exactly those values.
#
# Deletion is never in scope: a removed spec, collection, api, extension,
# directive, verification or even a single removed FIELD fails unconditionally
# and cannot be declared.
#
# Usage:
#   check_update_diff.sh <base.json> <candidate.json> <plan.tsv>
#   check_update_diff.sh --emit <base.json> <candidate.json>   # seed a plan
#
#   base.json       the pre-edit file (`git show origin/main:<chain>.json`)
#   candidate.json  the file after update mode wrote to it
#   plan.tsv        the change plan (see FORMAT below)
#
# FORMAT — plan.tsv is tab-separated, 5 columns; blank lines and lines starting
# with '#' are ignored:
#
#   ACTION <TAB> TARGET <TAB> FIELD <TAB> NOTE <TAB> EVIDENCE
#
#   ACTION    ADD | MODIFY
#   TARGET    an identity key as printed by spec_leaves.jq, e.g.
#               S:ETH1
#               S:ETH1|C:jsonrpc~~POST~
#               S:ETH1|C:jsonrpc~~POST~|A:eth_getProof
#               S:ETH1|C:jsonrpc~~POST~|E:archive
#               S:ETH1|C:jsonrpc~~POST~|P:GET_BLOCKNUM
#               S:FVM|C:jsonrpc~~POST~|P:SUBSCRIBE_Filecoin.ChainNotify
#             A directive is keyed the way the router merges it: SUBSCRIBE and
#             UNSUBSCRIBE by tag + "_" + api_name, every other tag by the tag.
#   FIELD     ADD rows: '-', except an errors row or shape added to a section
#             that exists: its place (first, last, before:<id>, after:<id>).
#             MODIFY rows: the leaf path inside TARGET,
#             e.g. compute_units, block_parsing.parser_arg[0], category.deterministic
#   NOTE      free text for the PR table (may be '-')
#   EVIDENCE  required on MODIFY rows: a URL, or 'probe:<report-line>' for a
#             value proven wrong by the live probe. ADD rows may use '-', except
#             an api the ADD brings in disabled ("enabled": false, or no
#             "enabled", which the router reads as false): that is a
#             disable, so its ADD row needs a URL, docs or the node
#             software's source, like an enabled true -> false MODIFY.
#
# Declaring an ADD for a target covers everything inside it — you do not need a
# row per api of a newly added collection.
#
# A spec's `errors` section (smart-router's per-chain error rows, PRD on
# Magma-Devs/smart-router#661) is addressed by id, never by position:
#
#               S:ETH1|X:errors                       the section; FIELD row_order
#                                                     or shape_order for a reorder
#               S:ETH1|X:errors|R:<row id>            one row
#               S:ETH1|X:errors|SH:<shape id>         one shape
#
#   - EVIDENCE on every errors row, ADD or MODIFY, is the node software's source:
#     a URL pinned to a tag or commit (see pinned_url below). A probe is not a
#     source. An ADD of one row or shape gives that row's own `source`, and every
#     row and shape an ADD brings, and every new `source` a MODIFY writes, is
#     pinned too.
#   - The first matching row wins, so an ADD of a row or shape into a section
#     that already exists says in FIELD where it goes: first, last, before:<id>
#     or after:<id>, the row right before or after it once every added row is
#     in. It must land there. The rows of a section the plan adds whole keep the
#     order they're written in.
#   - A row's matchers, interfaces, methods, scope, verdict, class, reason,
#     source and note may be modified; a shape's fields the same way. class,
#     reason and note may also be dropped, as a MODIFY (a C3 row corrected to C5
#     loses its reason). Nothing else in the section may change or go.
#   - Never in update mode: a write verdict or write_rows (product approves
#     each), any change to a row that has one, inherit, a row that disables an
#     inherited one, a change to a section's schema_version, a removed row or
#     shape. An ADD may not carry them either. A section an ADD brings has
#     schema_version 1, the version the router reads: it drops any other whole.
#   - Inserting a row is the ADD's to declare. Changing the order of the rows
#     both sides hold is a MODIFY of row_order (the first matching row wins).
#   - Two rows or shapes with one id, or one without an id, fail.
#   - A spec the plan adds carries no errors section: a new spec gets its
#     family's rows through its imports, never as a copy.
#
# --research <error_rows.json> (create-spec runs only) adds a copy check: every row
# and shape the candidate gained is the one the error-rows researcher wrote, with
# the same id, so the PR's evidence describes the rows that ship. One added to a
# section that exists has the research's placement as its FIELD; a section added
# whole holds schema_version, rows and shapes only, in the research's order. It
# checks the copy, not the research, and no MODIFY; the file lives in /tmp for the
# length of the run.
#
#   check_update_diff.sh --research /tmp/<chain>_error_rows.json <base> <cand> <plan>
#   check_update_diff.sh --pinned <url>...    # PINNED / NOT_PINNED per URL
#
# Exit: 0 PASS · 1 FAIL (undeclared/forbidden/unapplied change) · 2 usage or
# unparseable input.
set -euo pipefail
export LC_ALL=C

DIR="$(cd "$(dirname "$0")" && pwd)"
JQPROG="$DIR/spec_leaves.jq"

# A source pinned to a tag or a commit (PRD §4.4): a file in the node software's repository,
# at github.com/<org>/<repo>/blob|tree/<ref>/…, gitlab.com/<group>/…/<repo>/-/blob|tree/<ref>/…
# or raw.githubusercontent.com/<org>/<repo>/<ref>/…. <ref> is a commit (7 to 40 hex digits) or
# reads as a tag: it has a digit and doesn't end in .x (a release branch such as v0.50.x). A
# branch moves, so a row pinned to one describes code nobody checked. This is a reading of the
# URL only, so a branch named like a version (agave's v2.1, whose tag is v2.1.0) reads as pinned:
# only resolving the ref tells them apart. Fetching the source at that ref is the lava-specs CI
# step smart-router's validator brings, with its allowlist of node-software origins.
PIN_GH='^https://github\.com/[^/]+/[^/]+/(blob|tree)/([^/]+)/.'
PIN_GL='^https://gitlab\.com/[^/]+(/[^/]+)+/-/(blob|tree)/([^/]+)/.'
PIN_RAW='^https://raw\.githubusercontent\.com/[^/]+/[^/]+/([^/]+)/.'
PIN_SHA='^[0-9a-f]{7,40}$'
PIN_RELEASE_BRANCH='(^|[-_.])[xX]$'
pinned_url() {  # $1 = url
  local u=${1%%#*} ref
  u=${u%%\?*}
  if [[ $u =~ $PIN_GH ]]; then ref=${BASH_REMATCH[2]}
  elif [[ $u =~ $PIN_GL ]]; then ref=${BASH_REMATCH[3]}
  elif [[ $u =~ $PIN_RAW ]]; then ref=${BASH_REMATCH[1]}
  else return 1
  fi
  [[ $ref =~ $PIN_SHA ]] && return 0
  [[ $ref == *[0-9]* ]] || return 1
  [[ $ref =~ $PIN_RELEASE_BRANCH ]] && return 1
  return 0
}

usage() {
  echo "usage: $0 [--research <error_rows.json>] <base.json> <candidate.json> <plan.tsv>" >&2
  echo "       $0 --emit <base.json> <candidate.json>" >&2
  echo "       $0 --pinned <url>..." >&2
  exit 2
}

if [[ "${1:-}" == "--pinned" ]]; then
  shift
  [[ $# -ge 1 ]] || usage
  rc=0
  for u in "$@"; do
    if pinned_url "$u"; then echo "PINNED $u"; else echo "NOT_PINNED $u"; rc=1; fi
  done
  exit $rc
fi

EMIT=0
RESEARCH=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --emit) EMIT=1; shift ;;
    --research) [[ $# -ge 2 ]] || usage; RESEARCH=$2; shift 2 ;;
    *) break ;;
  esac
done

if { [[ $EMIT -eq 1 ]] && [[ $# -ne 2 ]]; } || { [[ $EMIT -eq 0 ]] && [[ $# -ne 3 ]]; }; then
  usage
fi
BASE=$1
CAND=$2
PLAN=${3:-}

[[ -r "$JQPROG" ]] || { echo "missing leaf program: $JQPROG" >&2; exit 2; }
for f in "$BASE" "$CAND"; do
  [[ -r "$f" ]] || { echo "cannot read: $f" >&2; echo "RESULT: FAIL (unreadable: $f)"; exit 2; }
  # An empty file is checked before jq runs: jq's exit code for zero input is
  # version-dependent (1.6 reports success, 1.7 reports no-output), so only an
  # explicit test refuses a truncated-to-nothing spec on every runner.
  [[ -s "$f" ]] || { echo "INVALID_JSON | $f (empty)" >&2; echo "RESULT: FAIL (empty file: $f)"; exit 2; }
  # Fail closed on unparseable input — a malformed candidate must never pass.
  jq empty "$f" 2>/dev/null || { echo "INVALID_JSON | $f" >&2; echo "RESULT: FAIL (invalid JSON: $f)"; exit 2; }
done
if [[ $EMIT -eq 0 ]]; then
  [[ -r "$PLAN" ]] || { echo "cannot read plan: $PLAN" >&2; echo "RESULT: FAIL (unreadable plan)"; exit 2; }
fi
if [[ -n "$RESEARCH" ]]; then
  [[ -r "$RESEARCH" && -s "$RESEARCH" ]] && jq empty "$RESEARCH" 2>/dev/null \
    || { echo "cannot read research file: $RESEARCH" >&2; echo "RESULT: FAIL (unreadable research file)"; exit 2; }
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/check_update_diff.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

dump() { jq -rf "$JQPROG" "$1" | LC_ALL=C sort; }
dump "$BASE" > "$WORK/base.tsv"
dump "$CAND" > "$WORK/cand.tsv"

PASS=()
FAIL=()

# ---------------------------------------------------------------- identities
# Two apis with the same name in one collection collapse to one key, which would
# hide a change. That is a spec defect in its own right — fail loudly. Directives
# are keyed as the router merges them (see spec_leaves.jq), so two SUBSCRIBE
# directives for different methods are two identities, not a duplicate.
for side in base cand; do
  dupes=$(awk -F'\t' '$1 ~ /\|@$/ {print $1}' "$WORK/$side.tsv" | uniq -d || true)
  while IFS= read -r d; do
    [[ -z "$d" ]] && continue
    FAIL+=("duplicate-identity|${d%|@}|same identity appears twice in $side (a spec defect: rename or merge)")
  done <<< "$dupes"
  # An errors row or shape without an id has no identity to diff by.
  noid=$(awk -F'\t' '$1 ~ /\|(R|SH):\|@$/ {print $1}' "$WORK/$side.tsv" | sort -u || true)
  while IFS= read -r d; do
    [[ -z "$d" ]] && continue
    FAIL+=("missing-identity|${d%|@}|an errors row or shape without an id in $side (every row and shape needs one)")
  done <<< "$noid"
done

is_errors_target() { [[ "$1" == *"|X:errors" || "$1" == *"|X:errors|"* ]]; }

# leaf <dump> <key> -> the leaf's JSON value, or nothing when it is absent.
leaf() { awk -F'\t' -v k="$2" '$1==k{print $2; exit}' "$1"; }
# json_text <json> -> a string's text, anything else as compact JSON.
json_text() { jq -rn --argjson v "$1" 'if ($v | type) == "string" then $v else ($v | tojson) end'; }

# placed <order JSON array> <id> <place> -> true when id sits at place (first, last,
# before:<id>, after:<id>) in order.
placed() {
  jq -en --argjson o "$1" --arg id "$2" --arg p "$3" '
    ($o | index($id)) as $i
    | if $i == null then false
      elif $p == "first" then $i == 0
      elif $p == "last" then $i == ($o | length) - 1
      elif ($p | startswith("before:")) then ($o[$i + 1] // null) == ($p | ltrimstr("before:"))
      elif ($p | startswith("after:")) then $i > 0 and $o[$i - 1] == ($p | ltrimstr("after:"))
      else false end' > /dev/null
}
# landed <order JSON array> <id> -> where id sits, as a place: first, or after:<the id before it>.
landed() {
  jq -rn --argjson o "$1" --arg id "$2" '($o | index($id)) as $i
    | if $i == null then "(absent)" elif $i == 0 then "first" else "after:\($o[$i - 1])" end'
}

# Targets = every key ending in |@ , stripped of that suffix.
targets() { awk -F'\t' '$1 ~ /\|@$/ {sub(/\|@$/,"",$1); print $1}' "$1"; }
targets "$WORK/base.tsv" | sort -u > "$WORK/base.targets"
targets "$WORK/cand.tsv" | sort -u > "$WORK/cand.targets"
comm -23 "$WORK/base.targets" "$WORK/cand.targets" > "$WORK/removed.targets"
comm -13 "$WORK/base.targets" "$WORK/cand.targets" > "$WORK/added.targets"

# --------------------------------------------------------------------- plan
# Normalize the plan into "ACTION<TAB>TARGET<TAB>FIELD<TAB>EVIDENCE".
: > "$WORK/plan.norm"
if [[ $EMIT -eq 0 ]]; then
  lineno=0
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    lineno=$((lineno + 1))
    raw=${raw%$'\r'}
    [[ -z "${raw//[[:space:]]/}" ]] && continue
    [[ "${raw#\#}" != "$raw" ]] && continue
    IFS=$'\t' read -r action target field note evidence <<< "$raw"
    note=${note:-}
    if [[ -z "${target:-}" ]]; then
      FAIL+=("plan-malformed|line $lineno|expected 5 tab-separated columns: ACTION TARGET FIELD NOTE EVIDENCE")
      continue
    fi
    case "$action" in
      ADD|MODIFY) ;;
      *) FAIL+=("plan-bad-action|line $lineno|'$action' is not ADD or MODIFY"); continue ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$action" "$target" "${field:--}" "${evidence:-}" >> "$WORK/plan.norm"
  done < "$PLAN"
fi
sort -u "$WORK/plan.norm" > "$WORK/plan.sorted" 2>/dev/null || : > "$WORK/plan.sorted"
awk -F'\t' '$1=="ADD"{print $2}' "$WORK/plan.sorted" | sort -u > "$WORK/plan.adds"

# An ADD of a target covers every descendant, so a declared parent satisfies its
# children without a row each.
covered_by_add() {  # $1 = target key
  local t=$1 p
  p=$t
  while :; do
    grep -qxF "$p" "$WORK/plan.adds" && return 0
    [[ "$p" != *"|"* ]] && return 1
    p=${p%|*}
  done
}

# ------------------------------------------------------- removals (never ok)
while IFS= read -r t; do
  [[ -z "$t" ]] && continue
  FAIL+=("removed-target|$t|deletion is never in scope for update mode")
done < "$WORK/removed.targets"

# ------------------------------------------------------------ added targets
while IFS= read -r t; do
  [[ -z "$t" ]] && continue
  if [[ $EMIT -eq 1 ]]; then continue; fi
  if covered_by_add "$t"; then
    PASS+=("added|$t|declared")
  else
    FAIL+=("undeclared-add|$t|added to the spec but not declared in the plan")
  fi
done < "$WORK/added.targets"

if [[ $EMIT -eq 0 ]]; then
  # An ADD covers everything inside its target, so an added errors row, shape or section
  # must not carry what update mode can't decide: a write verdict or write_rows (product
  # approves each), inherit, or a row that disables an inherited one (a removal).
  smuggled=$(awk -F'\t' -v addfile="$WORK/added.targets" '
    BEGIN { while ((getline l < addfile) > 0) if (l != "") add[l] = 1; close(addfile) }
    $1 ~ /\|X:errors/ && $1 !~ /\|@$/ {
      f = $1; sub(/.*\|/, "", f)
      t = $1; sub(/\|[^|]*$/, "", t)
      a = t; covered = 0
      while (1) {
        if (a in add) { covered = 1; break }
        i = match(a, /\|[^|]*$/)
        if (i == 0) break
        a = substr(a, 1, i - 1)
      }
      if (covered && (f == "write" || f == "write_rows" || f == "inherit" || (f == "disabled" && $2 == "true")))
        print t "\t" f "\t" $2
    }' "$WORK/cand.tsv")
  while IFS=$'\t' read -r t f v; do
    [[ -z "$t" ]] && continue
    FAIL+=("forbidden-add|$t|'$f' ($v) can't arrive in update mode: a write verdict or write_rows needs product's approval, and inherit or a disabled row removes rows")
  done <<< "$smuggled"

  # A new spec gets its family's rows through its imports, never as a copied section (the
  # same rule check_preservation.sh applies to add-testnet).
  while IFS= read -r t; do
    [[ "$t" == *"|X:errors" ]] || continue
    if grep -qxF "${t%|X:errors}" "$WORK/added.targets"; then
      FAIL+=("new-spec-errors|${t%|X:errors}|a spec the plan adds carries an errors section; a new spec gets its family's rows through imports")
    fi
  done < "$WORK/added.targets"

  # An api added with "enabled": false is a disable wherever it lands: a child's override
  # of a method its parent serves (the router keeps the child's entry), or a stub that
  # makes the router refuse a method it would otherwise relay. It needs what a true ->
  # false MODIFY needs: docs or the node software's source showing the method is gone, as
  # a URL. A probe error is a free-tier artifact, and '-' is no evidence. An api no ADD
  # covers is already undeclared-add. An api that leaves "enabled" out is disabled too:
  # the router reads the missing field as false (Api.Enabled, omitempty).
  while IFS= read -r t; do
    [[ "${t##*|}" == A:* ]] || continue
    grep -qxF "$t|enabled"$'\t'"true" "$WORK/cand.tsv" && continue
    a=$t; ev=""; found=0
    while :; do
      if grep -qxF "$a" "$WORK/plan.adds"; then
        ev=$(awk -F'\t' -v t="$a" '$1=="ADD" && $2==t {print $4; exit}' "$WORK/plan.sorted")
        found=1
        break
      fi
      [[ "$a" != *"|"* ]] && break
      a=${a%|*}
    done
    (( found )) || continue
    case "$ev" in
      http://*|https://*) ;;
      *) FAIL+=("disabled-add-evidence|$t|added with enabled:false (or no enabled), which disables the method: the ADD needs docs or client-source evidence as a URL, not '${ev:--}'") ;;
    esac
  done < "$WORK/added.targets"

  # An added errors row, shape or section names its source: the node software's, as a URL
  # pinned to a tag or commit. An ADD of one row or shape names that row's own source.
  while IFS=$'\t' read -r action target field evidence; do
    [[ "$action" == "ADD" ]] && is_errors_target "$target" || continue
    if ! pinned_url "${evidence:-}"; then
      FAIL+=("errors-evidence|$target|an errors ADD needs the node software's source, a URL pinned to a tag or commit, as EVIDENCE, not '${evidence:--}'")
      continue
    fi
    case "$target" in
      *"|X:errors|R:"*|*"|X:errors|SH:"*)
        src=$(leaf "$WORK/cand.tsv" "$target|source")
        if [[ -n "$src" ]] && [[ "$(json_text "$src")" != "$evidence" ]]; then
          FAIL+=("errors-evidence|$target|EVIDENCE '$evidence' isn't the row's own source $src")
        fi ;;
    esac
  done < "$WORK/plan.sorted"

  # Every row and shape an ADD brings names its pinned source (a disabled row carries none,
  # and fails above as forbidden-add).
  while IFS= read -r t; do
    [[ "$t" == *"|X:errors|R:"* || "$t" == *"|X:errors|SH:"* ]] || continue
    src=$(leaf "$WORK/cand.tsv" "$t|source")
    if [[ -z "$src" ]]; then
      grep -qF "$t|disabled"$'\t' "$WORK/cand.tsv" \
        || FAIL+=("errors-source|$t|an added row or shape names no source")
    elif ! pinned_url "$(json_text "$src")"; then
      FAIL+=("errors-source|$t|source $src isn't pinned to a tag or commit")
    fi
  done < "$WORK/added.targets"

  # Where an added row lands decides which replies it reads: the first matching row wins. A
  # row or shape added to a section that already exists says where it goes, in its ADD row's
  # FIELD, and lands there. (A row with no ADD row of its own already fails above.)
  while IFS= read -r t; do
    case "$t" in
      *"|X:errors|R:"*) kind=row_order; id=${t##*|R:} ;;
      *"|X:errors|SH:"*) kind=shape_order; id=${t##*|SH:} ;;
      *) continue ;;
    esac
    sec=${t%|*}
    grep -qxF "$sec" "$WORK/base.targets" || continue
    awk -F'\t' -v t="$t" '$1=="ADD" && $2==t {found=1} END{exit !found}' "$WORK/plan.sorted" || continue
    place=$(awk -F'\t' -v t="$t" '$1=="ADD" && $2==t {print $3; exit}' "$WORK/plan.sorted")
    order=$(leaf "$WORK/cand.tsv" "$sec|$kind")
    if ! placed "${order:-[]}" "$id" "$place"; then
      FAIL+=("errors-placement|$t|FIELD says '$place', but it landed at $(landed "${order:-[]}" "$id"); give first, last, before:<id> or after:<id>, and put it there (the first matching row wins)")
    fi
  done < "$WORK/added.targets"

  # A section the plan adds is one the router reads: schema_version 1. The router drops a section
  # with no version, or another one, whole, rows and all.
  while IFS= read -r t; do
    [[ "$t" == *"|X:errors" ]] || continue
    idx=${t%%|*}; idx=${idx#S:}
    v=$(jq -c --arg i "$idx" '[.proposal.specs[]? | select(.index == $i) | .errors.schema_version] | first' "$CAND")
    [[ "$v" == "1" ]] \
      || FAIL+=("errors-schema-version|$t|an added section has \"schema_version\": 1, the version the router reads, not $v: the router drops it whole")
  done < "$WORK/added.targets"

  # The copy check: every row and shape the candidate gained is the researcher's, as written,
  # at the research's place and in its order, since the first matching row wins.
  if [[ -n "$RESEARCH" ]]; then
    while IFS= read -r t; do
      case "$t" in
        *"|X:errors|R:"*) kind=rows; id=${t##*|R:} ;;
        *"|X:errors|SH:"*) kind=shapes; id=${t##*|SH:} ;;
        *) continue ;;
      esac
      idx=${t%%|*}; idx=${idx#S:}
      verdict=$(jq -rn --slurpfile c "$CAND" --slurpfile r "$RESEARCH" --arg i "$idx" --arg id "$id" --arg k "$kind" '
        ([$c[0].proposal.specs[]? | select(.index == $i) | .errors[$k][]? | select(.id == $id)] | first) as $cr
        | ([$r[0][$k][]? | select(.id == $id)] | first) as $rr
        | if $rr == null then "missing" elif $cr == $rr then "same" else "differs" end')
      case "$verdict" in
        same) PASS+=("researched|$t|as the error-rows researcher wrote it") ;;
        missing) FAIL+=("errors-not-researched|$t|the research file has no entry in $kind with this id") ;;
        *) FAIL+=("errors-copy|$t|differs from the research file's entry with this id; copy it as written") ;;
      esac
      # Added to a section that exists: its FIELD is the research's placement.
      grep -qxF "${t%|*}" "$WORK/base.targets" || continue
      place=$(awk -F'\t' -v t="$t" '$1=="ADD" && $2==t {print $3; exit}' "$WORK/plan.sorted")
      rplace=$(jq -r --arg id "$id" '.placement[$id] // empty' "$RESEARCH")
      if [[ -z "$rplace" ]]; then
        FAIL+=("errors-placement|$t|the research file gives it no placement")
      elif [[ -n "$place" && "$place" != "$rplace" ]]; then
        FAIL+=("errors-placement|$t|FIELD says '$place', but the research places it at '$rplace'")
      fi
    done < "$WORK/added.targets"

    # A section added whole holds schema_version, rows and shapes only, its rows and shapes in the
    # research's order (one the plan leaves out is no break in it).
    while IFS= read -r t; do
      [[ "$t" == *"|X:errors" ]] || continue
      idx=${t%%|*}; idx=${idx#S:}
      jq -rn --slurpfile c "$CAND" --slurpfile r "$RESEARCH" --arg i "$idx" '
        ([$c[0].proposal.specs[]? | select(.index == $i) | .errors] | first) as $s
        | (($s | keys) - ["schema_version", "rows", "shapes"]) as $extra
        | (if ($extra | length) > 0 then "keys\t\($extra | join(","))\t-" else empty end),
          (["rows", "shapes"][] as $k
           | [$r[0][$k][]?.id] as $rid
           | [$s[$k][]?.id | select(. as $x | $rid | index($x))] as $got
           | [$rid[] | select(. as $x | $got | index($x))] as $want
           | if $got != $want then "\($k)\t\($got | join(","))\t\($want | join(","))" else empty end)' \
        > "$WORK/section_check"
      while IFS=$'\t' read -r what got want; do
        case "$what" in
          keys) FAIL+=("errors-copy|$t|an added section carries schema_version, rows and shapes only; it also has $got") ;;
          rows|shapes) FAIL+=("errors-order|$t|its $what run $got, but the research orders them $want (the first matching row wins)") ;;
        esac
      done < "$WORK/section_check"
    done < "$WORK/added.targets"
  fi
fi

# ------------------------------------------------- leaves of kept targets
# Ignore leaves under added targets (covered by the ADD) and under removed ones
# (already failed above). Everything else must match, leaf for leaf.
cat "$WORK/added.targets" "$WORK/removed.targets" | sort -u > "$WORK/skip.targets"

# The skip set is read in BEGIN, not via the NR==FNR idiom: when the skip file is
# empty (the common "nothing added, nothing removed" case) NR==FNR stays true for
# every line of stdin, which swallowed the entire dump and made the guard pass
# vacuously. Reading it in BEGIN is also what compare_spec_methods.sh does.
keep_filter() {  # stdin: "key<TAB>value" -> only rows whose target survives in both
  awk -F'\t' -v skipfile="$WORK/skip.targets" '
    BEGIN {
      while ((getline line < skipfile) > 0)
        if (line != "") skip[line] = 1
      close(skipfile)
    }
    {
      t=$1
      sub(/\|[^|]*$/, "", t)        # strip the field component -> target
      while (1) {
        if (t in skip) next
        i = match(t, /\|[^|]*$/)
        if (i == 0) break
        t = substr(t, 1, i-1)
      }
      print
    }
  '
}
{ keep_filter < "$WORK/base.tsv" | grep -v $'|@\t1$' || true; } | sort > "$WORK/base.keep"
{ keep_filter < "$WORK/cand.tsv" | grep -v $'|@\t1$' || true; } | sort > "$WORK/cand.keep"

: > "$WORK/changes"     # "<target>\t<field>\t<old>\t<new>"
join -t$'\t' -j1 -o 0,1.2,2.2 \
     <(cut -f1,2 "$WORK/base.keep") <(cut -f1,2 "$WORK/cand.keep") 2>/dev/null \
  | awk -F'\t' '$2 != $3 { print }' > "$WORK/common.diff" || true
# An errors section's row_order and shape_order change whenever a row or shape is added or
# removed, and those are the ADD's to declare (or a removal's to fail). Only a change in the
# order of the ids both sides hold is a change of its own: the first matching row wins.
same_relative_order() {  # $1 = old id list, $2 = new id list (JSON)
  jq -en --argjson o "$1" --argjson n "$2" \
    '($o | map(select(. as $i | $n | any(. == $i)))) == ($n | map(select(. as $i | $o | any(. == $i))))' > /dev/null
}
while IFS=$'\t' read -r key old new; do
  [[ -z "$key" ]] && continue
  field=${key##*|}
  if [[ "$field" == "row_order" || "$field" == "shape_order" ]] && is_errors_target "${key%|*}" \
     && same_relative_order "$old" "$new"; then
    continue
  fi
  printf '%s\t%s\t%s\t%s\n' "${key%|*}" "$field" "$old" "$new" >> "$WORK/changes"
done < "$WORK/common.diff"

# A field present in only one side: added field -> a MODIFY; removed field -> fail.
comm -13 <(cut -f1 "$WORK/base.keep") <(cut -f1 "$WORK/cand.keep") > "$WORK/leaf.added"
comm -23 <(cut -f1 "$WORK/base.keep") <(cut -f1 "$WORK/cand.keep") > "$WORK/leaf.removed"
while IFS= read -r key; do
  [[ -z "$key" ]] && continue
  new=$(awk -F'\t' -v k="$key" '$1==k{print $2; exit}' "$WORK/cand.keep")
  printf '%s\t%s\t%s\t%s\n' "${key%|*}" "${key##*|}" "(absent)" "$new" >> "$WORK/changes"
done < "$WORK/leaf.added"
# In an errors row, class, reason and note may go, declared like any other change: a C3 row
# corrected to C5 loses its reason, and one corrected to a verdict the router owns loses its
# class (PRD §2.2). In a shape, note may go. Every other removed field fails, declared or not.
removable_field() {  # $1 = target, $2 = field
  case "$1" in
    *"|X:errors|R:"*) case "$2" in class|reason|note) return 0 ;; esac ;;
    *"|X:errors|SH:"*) case "$2" in note) return 0 ;; esac ;;
  esac
  return 1
}
while IFS= read -r key; do
  [[ -z "$key" ]] && continue
  if removable_field "${key%|*}" "${key##*|}"; then
    old=$(awk -F'\t' -v k="$key" '$1==k{print $2; exit}' "$WORK/base.keep")
    printf '%s\t%s\t%s\t%s\n' "${key%|*}" "${key##*|}" "$old" "(absent)" >> "$WORK/changes"
    continue
  fi
  FAIL+=("removed-field|${key%|*}|field '${key##*|}' was deleted — removal is never in scope")
done < "$WORK/leaf.removed"

# ------------------------------------------------------------------- --emit
if [[ $EMIT -eq 1 ]]; then
  echo "# plan seeded by check_update_diff.sh --emit — fill in NOTE and EVIDENCE"
  printf '# ACTION\tTARGET\tFIELD\tNOTE\tEVIDENCE\n'
  while IFS= read -r t; do
    [[ -z "$t" ]] && continue
    # A row or shape added to a section that exists: seed where it landed, and its source.
    case "$t" in
      *"|X:errors|R:"*|*"|X:errors|SH:"*)
        if grep -qxF "${t%|*}" "$WORK/base.targets"; then
          kind=row_order; id=${t##*|R:}
          [[ "$t" == *"|X:errors|SH:"* ]] && { kind=shape_order; id=${t##*|SH:}; }
          order=$(leaf "$WORK/cand.tsv" "${t%|*}|$kind")
          src=$(leaf "$WORK/cand.tsv" "$t|source")
          printf 'ADD\t%s\t%s\t-\t%s\n' "$t" "$(landed "${order:-[]}" "$id")" "$( [[ -n "$src" ]] && json_text "$src" || echo -)"
          continue
        fi ;;
    esac
    printf 'ADD\t%s\t-\t-\t-\n' "$t"
  done < "$WORK/added.targets"
  sort -u "$WORK/changes" | while IFS=$'\t' read -r target field old new; do
    [[ -z "$target" ]] && continue
    printf 'MODIFY\t%s\t%s\t%s -> %s\t\n' "$target" "$field" "$old" "$new"
  done
  while IFS= read -r t; do
    [[ -z "$t" ]] && continue
    printf '# REMOVED (never allowed, fix the candidate): %s\n' "$t"
  done < "$WORK/removed.targets"
  exit 0
fi

# ------------------------------------------------ MODIFY: declared + allowed
# Fields that update mode may correct. Everything else is identity or structure:
# changing it is a delete+add in disguise, so it is refused even when declared.
# An errors row, shape or section has its own list; an api, collection or spec
# target keeps the one below it.
allowed_field() {  # $1 = target, $2 = field
  case "$1" in
    *"|X:errors|R:"*)
      case "$2" in
        code|contains|regex|status|field|path|at|present) return 0 ;;
        interface|methods|scope|error|class|reason|source|note) return 0 ;;
        *) return 1 ;;
      esac ;;
    *"|X:errors|SH:"*)
      case "$2" in
        interface|methods|code|space|message|when|source|note) return 0 ;;
        *) return 1 ;;
      esac ;;
    *"|X:errors")
      case "$2" in
        row_order|shape_order) return 0 ;;
        *) return 1 ;;
      esac ;;
  esac
  case "$2" in
    compute_units|enabled|timeout_ms|cu_multiplier|api_name|function_template) return 0 ;;
    average_block_time|block_distance_for_finalized_data) return 0 ;;
    blocks_in_finalization_proof|allowed_block_lag_for_qos_sync) return 0 ;;
    block_parsing.*|'parsers['*|category.*|rule.*|'values['*) return 0 ;;
    result_parsing.*|parse_directive.*) return 0 ;;
    *) return 1 ;;
  esac
}

: > "$WORK/matched.plan"
: > "$WORK/seen.changes"
while IFS=$'\t' read -r target field old new; do
  [[ -z "$target" ]] && continue
  row="MODIFY"$'\t'"$target"$'\t'"$field"
  # Every real change is recorded here before it is judged, so that a row which
  # IS applied but fails validation reports only its actual violation and is not
  # also reported as "not applied" by the pass below.
  printf '%s\n' "$row" >> "$WORK/seen.changes"
  # A row with a write verdict changes only with product's approval, outside update mode:
  # its matchers decide which replies get that verdict.
  if [[ "$target" == *"|X:errors|R:"* ]] \
     && { grep -qF "$target|write"$'\t' "$WORK/base.tsv" || grep -qF "$target|write"$'\t' "$WORK/cand.tsv"; }; then
    FAIL+=("write-row|$target|'$field' changed ($old -> $new) on a row with a write verdict; product approves those, outside update mode")
    continue
  fi
  if ! allowed_field "$target" "$field"; then
    FAIL+=("forbidden-field|$target|'$field' identifies or structures the entry ($old -> $new); it may not be modified in update mode")
    continue
  fi
  evidence=$(awk -F'\t' -v t="$target" -v f="$field" \
               '$1=="MODIFY" && $2==t && $3==f {print $4; exit}' "$WORK/plan.sorted")
  if [[ -z "$evidence" ]]; then
    if awk -F'\t' -v t="$target" -v f="$field" \
         '$1=="MODIFY" && $2==t && $3==f {found=1} END{exit !found}' "$WORK/plan.sorted"; then
      FAIL+=("no-evidence|$target|MODIFY $field ($old -> $new) is declared without evidence")
    else
      FAIL+=("undeclared-modify|$target|'$field' changed $old -> $new but no MODIFY row declares it")
    fi
    continue
  fi
  # An errors change names the node software's source, pinned to a tag or commit. A probe is
  # not one. A new `source` is pinned the same way.
  if is_errors_target "$target" && ! pinned_url "$evidence"; then
    FAIL+=("errors-evidence|$target|MODIFY $field ($old -> $new) needs the node software's source, a URL pinned to a tag or commit, as EVIDENCE, not '$evidence'")
    continue
  fi
  if is_errors_target "$target" && [[ "$field" == "source" ]] && ! pinned_url "$(json_text "$new")"; then
    FAIL+=("errors-source|$target|the new source $new isn't pinned to a tag or commit")
    continue
  fi
  # Disabling something needs positive evidence of absence. A probe error on a
  # public node is a free-tier artifact, never proof (Phase 5 disable rule).
  if [[ "$field" == "enabled" && "$old" == "true" && "$new" == "false" && "$evidence" == probe:* ]]; then
    FAIL+=("probe-only-disable|$target|enabled true->false justified only by '$evidence'; needs docs or client-source evidence")
    continue
  fi
  printf '%s\n' "$row" >> "$WORK/matched.plan"
  PASS+=("modified|$target|$field $old -> $new")
done < <(sort -u "$WORK/changes")

# --------------------------------------------- plan rows that never landed
while IFS=$'\t' read -r action target field evidence; do
  [[ -z "$action" ]] && continue
  if [[ "$action" == "ADD" ]]; then
    grep -qxF "$target" "$WORK/added.targets" && continue
    # An ADD row for something that already existed is a no-op the author
    # believed was a change — surface it rather than silently passing.
    if grep -qxF "$target" "$WORK/base.targets"; then
      FAIL+=("not-applied|$target|plan declares ADD but the target already existed in the base")
    else
      FAIL+=("not-applied|$target|plan declares ADD but the candidate does not contain it")
    fi
  else
    grep -qxF "MODIFY"$'\t'"$target"$'\t'"$field" "$WORK/seen.changes" 2>/dev/null && continue
    FAIL+=("not-applied|$target|plan declares MODIFY $field but the candidate is unchanged there")
  fi
done < "$WORK/plan.sorted"

# ---------------------------------------------------------------- envelope
tl_base=$(jq -S -c 'keys' "$BASE"); tl_cand=$(jq -S -c 'keys' "$CAND")
[[ "$tl_base" == "$tl_cand" ]] && PASS+=("top-level-keys|ok|unchanged") \
  || FAIL+=("top-level-keys|changed|base=$tl_base cand=$tl_cand")
pk_base=$(jq -S -c '.proposal | keys' "$BASE"); pk_cand=$(jq -S -c '.proposal | keys' "$CAND")
[[ "$pk_base" == "$pk_cand" ]] && PASS+=("proposal-keys|ok|unchanged") \
  || FAIL+=("proposal-keys|changed|base=$pk_base cand=$pk_cand")

# Spec entries must keep their order — a reorder is invisible to the identity
# keying above but changes the file for every other reader.
ord_base=$(jq -c '[.proposal.specs[].index]' "$BASE")
ord_cand=$(jq -c --argjson b "$ord_base" \
             '[.proposal.specs[].index] | map(select(. as $i | $b | index($i) != null))' "$CAND")
[[ "$ord_base" == "$ord_cand" ]] && PASS+=("spec-order|ok|pre-existing specs keep their order") \
  || FAIL+=("spec-order|changed|base=$ord_base candidate-order=$ord_cand")

echo "=== PASS ==="
printf '%s\n' ${PASS[@]+"${PASS[@]}"}
echo
echo "=== FAIL ==="
printf '%s\n' ${FAIL[@]+"${FAIL[@]}"}

added_n=$(grep -c . "$WORK/added.targets" || true)
mod_n=$(sort -u "$WORK/changes" | grep -c . || true)
if [[ ${#FAIL[@]} -eq 0 ]]; then
  echo
  echo "RESULT: PASS ($added_n added, $mod_n modified — all declared; nothing removed)"
  exit 0
fi
echo
echo "RESULT: FAIL (${#FAIL[@]} violation(s))"
exit 1
