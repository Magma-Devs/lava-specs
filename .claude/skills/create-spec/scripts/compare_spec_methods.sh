#!/usr/bin/env bash
# spec-methods-diff: check which methods a Lava chain spec serves, following imports.
#
# Usage:
#   spec-methods-diff [--drift] <spec.json> <methods-file>
#   spec-methods-diff [--drift] <spec.json> -          # read methods from stdin
#
# --drift compares what the spec actually SERVES, the way update mode's drift
# checks need it (phase1b-update.md, "Drift checks"):
#   - a REST api is keyed by its collection's HTTP method and its path, with every
#     {placeholder} written as {} and no trailing slash: "POST /context/seed".
#     Write REST lines of the wanted list the same way ("GET /ledgers/{id}"); they
#     are normalized like the spec's. Other interfaces keep the bare name.
#   - an api with "enabled": false is not served. When an index and its parent
#     both list a key, the entry closest to the candidate decides, so a child
#     override that disables a parent's method counts as not served.
#   MISSING then also lists a wanted key the spec has but disables (with
#   "disabled-in:<index>"), and a fourth section lists the other disabled keys.
#
# All three sections carry the source index, so a caller can tell a method the
# candidate spec declares itself from one it merely inherits. Update mode relies
# on that: an EXTRA row sourced from a PARENT index is normal inheritance, while
# an EXTRA row sourced from the candidate's own index is a method the chain's
# docs no longer list — worth a look, never an automatic removal.
#
# Walks .imports[] transitively. This repo is flat: every spec is a *.json at
# the repo root. Parent specs are resolved by CONTENT, not filename — every
# *.json beside the candidate is scanned and imports are matched to whichever
# file declares that index (e.g. ETH1 lives in ethereum.json, not eth1.json).

set -euo pipefail
export LC_ALL=C

DRIFT=0
if [[ "${1:-}" == "--drift" ]]; then
  DRIFT=1
  shift
fi

if [[ $# -ne 2 ]]; then
  echo "usage: $0 [--drift] <spec.json> <methods-file|->" >&2
  exit 2
fi

SPEC=$(realpath -- "$1")
LIST=$2
[[ -r "$SPEC" ]] || { echo "cannot read spec: $SPEC" >&2; exit 1; }

# Resolve parent specs by CONTENT, not filename: a spec file may hold several
# indexes (e.g. ethereum.json holds ETH1, SEP1, HOL1) and is not named after any
# of them. Build an index -> file map by scanning every *.json beside the
# candidate (the flat repo root). First registration wins.
declare -A INDEX_FILE

register_dir() {  # index every *.json in a directory into INDEX_FILE
  local dir=$1 f idx
  [[ -d "$dir" ]] || return 0
  shopt -s nullglob
  for f in "$dir"/*.json; do
    while IFS= read -r idx; do
      [[ -z "$idx" || -n "${INDEX_FILE[$idx]:-}" ]] && continue
      INDEX_FILE[$idx]=$f
    done < <(jq -r '.proposal.specs[]?.index // empty' "$f" 2>/dev/null)
  done
  shopt -u nullglob
}

# Flat repo: all specs live beside the candidate. Scan that one directory.
register_dir "$(dirname "$SPEC")"

resolve_parent() {  # $1 = index -> prints source file path, or fails
  local f=${INDEX_FILE[$1]:-}
  [[ -n "$f" ]] && { printf '%s\n' "$f"; return 0; }
  return 1
}

# BFS over the import graph. SEEN[index] = source file path; DEPTH[index] =
# import hops from the candidate file (0 for its own indexes).
declare -A SEEN DEPTH
mapfile -t START < <(jq -r '.proposal.specs[].index' "$SPEC")
queue=()
for i in "${START[@]}"; do
  SEEN[$i]=$SPEC
  DEPTH[$i]=0
  queue+=("$i")
done

while ((${#queue[@]})); do
  cur=${queue[0]}; queue=("${queue[@]:1}")
  cur_file=${SEEN[$cur]}
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    [[ -n "${SEEN[$p]:-}" ]] && continue
    if pf=$(resolve_parent "$p"); then
      SEEN[$p]=$pf
      DEPTH[$p]=$(( ${DEPTH[$cur]} + 1 ))
      queue+=("$p")
    else
      echo "warn: parent spec '$p' not found in any spec file at the repo root" >&2
    fi
  done < <(jq -r --arg idx "$cur" '.proposal.specs[] | select(.index == $idx) | .imports[]?' "$cur_file")
done

# Emit (iface, method, source_index) for every loaded index. With --drift, a
# REST method is "<HTTP method> <normalized path>", and each row also carries
# the index's import depth and whether the api is enabled.
SPEC_TRIPLES=""
for idx in "${!SEEN[@]}"; do
  file=${SEEN[$idx]}
  rows=$(jq -r --arg idx "$idx" --argjson drift "$DRIFT" --arg depth "${DEPTH[$idx]}" '
    def norm: gsub("\\{[^}]*\\}"; "{}") | if (length > 1 and endswith("/")) then .[:-1] else . end;
    .proposal.specs[] | select(.index == $idx)
    | .api_collections[]?
    | .collection_data.api_interface as $iface
    | (.collection_data.type // "") as $type
    | .apis[]?
    | select(.name != null and .name != "")
    | if $drift == 1 then
        (if $iface == "rest" and $type != "" then "\($type) \(.name | norm)" else .name end) as $key
        | "\($iface)\t\($key)\t\($idx)\t\($depth)\t\(if .enabled == false then "false" else "true" end)"
      else
        "\($iface)\t\(.name)\t\($idx)"
      end
  ' "$file")
  [[ -n "$rows" ]] && SPEC_TRIPLES+="$rows"$'\n'
done

[[ -n "$SPEC_TRIPLES" ]] || {
  echo "error: no APIs extracted from $SPEC (or transitive imports)" >&2; exit 1; }

# The wanted list goes to a temp FILE, not an `awk -v` variable. BSD awk (macOS)
# rejects a literal newline inside a -v assignment ("awk: newline in string"), so
# passing the list that way broke every invocation with more than one method.
# awk reads the file in BEGIN instead, which is portable and keeps list order.
WANTED_FILE=$(mktemp "${TMPDIR:-/tmp}/spec_methods_wanted.XXXXXX")
trap 'rm -f "$WANTED_FILE"' EXIT

# --drift normalizes a REST line ("get /a/{x}/" -> "GET /a/{}") the way the
# spec side is keyed above.
{ [[ "$LIST" == "-" ]] && cat || cat -- "$LIST"; } \
  | tr -d '\r' \
  | sed -E 's/#.*$//; s/[[:space:]]+$//; s/^[[:space:]]+//' \
  | if (( DRIFT )); then
      awk '{
        if (match($0, /^[A-Za-z]+[ \t]+\//)) {
          verb = toupper($1); path = $0; sub(/^[A-Za-z]+[ \t]+/, "", path)
          gsub(/\{[^}]*\}/, "{}", path)
          if (length(path) > 1) sub(/\/$/, "", path)
          print verb " " path
        } else print
      }'
    else cat; fi \
  | awk 'NF && !seen[$0]++' > "$WANTED_FILE"

# Transparency: print the resolved chain before the diff.
{
  echo "Resolved spec chain (by index content):"
  for idx in "${!SEEN[@]}"; do
    echo "  $idx <- ${SEEN[$idx]}"
  done
} | sort
echo

if (( DRIFT )); then
  awk -F'\t' -v wantedfile="$WANTED_FILE" '
    BEGIN {
      while ((getline line < wantedfile) > 0)
        if (line != "") w[++n] = line
      close(wantedfile)
    }
    $2 == "" { next }
    {
      key = $2
      if (key in ifaces) {
        if (index(","ifaces[key]",", ","$1",") == 0) ifaces[key] = ifaces[key] "," $1
      } else ifaces[key] = $1
      if (key in sources) {
        if (index(","sources[key]",", ","$3",") == 0) sources[key] = sources[key] "," $3
      } else sources[key] = $3
      # the entry closest to the candidate decides; at a tie, any enabled entry serves it
      d = $4 + 0
      if (!(key in depth) || d < depth[key]) {
        depth[key] = d; served[key] = ($5 == "true"); off_in[key] = ($5 == "true") ? "" : $3
      } else if (d == depth[key] && $5 == "true") {
        served[key] = 1; off_in[key] = ""
      }
    }
    END {
      print "=== PRESENT (interface<TAB>method<TAB>source-index) ==="
      for (i = 1; i <= n; i++) {
        m = w[i]; wanted_set[m] = 1
        if ((m in served) && served[m]) print ifaces[m] "\t" m "\t" sources[m]
      }

      print ""
      print "=== MISSING (in your list, not served by spec or imports) ==="
      for (i = 1; i <= n; i++) {
        m = w[i]
        if (!(m in served)) print m
        else if (!served[m]) print m "\tdisabled-in:" off_in[m]
      }

      print ""
      print "=== EXTRA IN SPEC (interface<TAB>method<TAB>source-index) ==="
      for (m in served)
        if (served[m] && !(m in wanted_set)) print ifaces[m] "\t" m "\t" sources[m] | "sort -u"
      close("sort -u")

      print ""
      print "=== DISABLED IN SPEC (interface<TAB>method<TAB>disabling-index) ==="
      for (m in served)
        if (!served[m] && !(m in wanted_set)) print ifaces[m] "\t" m "\t" off_in[m] | "sort -u"
    }
  ' <<< "$SPEC_TRIPLES"
  exit 0
fi

awk -F'\t' -v wantedfile="$WANTED_FILE" '
  BEGIN {
    while ((getline line < wantedfile) > 0)
      if (line != "") w[++n] = line
    close(wantedfile)
  }
  $2 == "" { next }        # a trailing newline arrives as one empty record
  {
    key = $2
    if (key in ifaces) {
      if (index(","ifaces[key]",", ","$1",") == 0) ifaces[key] = ifaces[key] "," $1
    } else ifaces[key] = $1
    if (key in sources) {
      if (index(","sources[key]",", ","$3",") == 0) sources[key] = sources[key] "," $3
    } else sources[key] = $3
    spec_methods[key] = 1
  }
  END {
    print "=== PRESENT (interface<TAB>method<TAB>source-index) ==="
    for (i = 1; i <= n; i++) {
      m = w[i]
      if (m in spec_methods) print ifaces[m] "\t" m "\t" sources[m]
      wanted_set[m] = 1
    }

    print ""
    print "=== MISSING (in your list, not in spec or imports) ==="
    for (i = 1; i <= n; i++) {
      m = w[i]
      if (!(m in spec_methods)) print m
    }

    print ""
    print "=== EXTRA IN SPEC (interface<TAB>method<TAB>source-index) ==="
    for (m in spec_methods)
      if (!(m in wanted_set)) print ifaces[m] "\t" m "\t" sources[m] | "sort -u"
  }
' <<< "$SPEC_TRIPLES"

