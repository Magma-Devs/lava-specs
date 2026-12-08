#!/usr/bin/env bash
# check_errors_approvals.sh — which approvals a change to the `errors` sections needs, and whether
# the current head has them (smart-router PRD for per-chain error classification, §4.4 and §8.1;
# MAG-5846). CODEOWNERS can't target a JSON section, so this computes it from the sections
# themselves.
#
#   check_errors_approvals.sh needs <base-dir> <head-dir> [<changed-path>...]
#       Prints one line per reason a role must approve: role|spec|item|reason. For every spec in a
#       changed root spec file, base against head:
#         rnd           a verdict name no section on base uses; a row's class or reason changed,
#                       a renamed row's included (an id only the head has, paired with one only
#                       the base has that reads the same replies: every key but id, error,
#                       class, reason, write, source and note equal); any change to the shapes
#                       (added, removed, changed or reordered);
#         product       a row's `write` changed (a new row giving one, a removed row that gave
#                       one); the section's `write_rows` changed;
#         write_safety  any change to a row that can read a stateful api (scope `both` or
#                       `write`, or a disabling entry); a reorder of the rows (the first match
#                       wins); any change to the shapes. A parent's row reaches every importer's
#                       stateful apis, so it counts in the parent's file.
#       And what changes the rows a chain inherits rather than its own:
#         an `inherit` change (absent is true): rnd, product and write_safety;
#         a `plain_text` change: rnd and write_safety. Declaring it or removing it counts, an empty
#         list included: a declared list, `[]` too, opts the chain and every importer into reading
#         a non-JSON 2xx as a provider fault, and an absent one leaves the rule off (smart-router
#         PRD revision 16). The router has no switch for it, so this approval is the guard;
#         an `imports` change on a spec whose import closure, before or after, carries any
#         `errors` section, or a new spec whose imports carry one: rnd, product and write_safety;
#         any change to a disabling entry: product too (the parent row it removes may give a
#         `write`).
#       PRD §8.1 asks for a diff of each affected chain's effective policy. Until the spec reader
#       resolves inheritance (MAG-5606), these per-file rules plus the inherited-row ones above
#       stand in for it, erring towards asking: an `imports` change asks every role whether or not
#       the rows it brings differ.
#
#   check_errors_approvals.sh check <role> <needs-file> <owners.json> <reviews.json> <head-sha>
#       PASS when nothing in needs-file names the role, or when someone owners.json lists for it
#       approved head-sha (their latest review, on that commit). With nobody listed for the role
#       it passes as advisory: R&D names the owners teams before these checks become required.
#       reviews.json is the GitHub API's list of the PR's reviews.
#
# Exit: 0 PASS · 1 FAIL · 2 usage or unreadable input.
set -euo pipefail

usage() {
  echo "usage: $0 needs <base-dir> <head-dir> [<changed-path>...]" >&2
  echo "       $0 check <role> <needs-file> <owners.json> <reviews.json> <head-sha>" >&2
  exit 2
}

# Every `error` name a section in dir's top-level spec files uses, as a JSON array.
verdict_names() {
  find "$1" -maxdepth 1 -name '*.json' ! -name compatibility.json -print0 \
    | xargs -0 -r jq -c '[.proposal.specs[]? | .errors.rows[]? | .error // empty]' \
    | jq -s -c 'add // [] | unique'
}

# The spec's section in file, or null: the file is absent, holds no such spec, or no section.
section() {
  [[ -f "$1" ]] || { echo null; return; }
  jq -c --arg i "$2" '[.proposal.specs[]? | select(.index == $i) | .errors] | first // null' "$1"
}

# The spec's imports in file, or null when the file holds no such spec.
imports() {
  [[ -f "$1" ]] || { echo null; return; }
  jq -c --arg i "$2" '[.proposal.specs[]? | select(.index == $i) | (.imports // [])] | first // null' "$1"
}

# dir's import graph: {INDEX: {imports, has}} over its top-level spec files, has = carries a section.
graph() {
  find "$1" -maxdepth 1 -name '*.json' ! -name compatibility.json -print0 \
    | xargs -0 -r jq -c '.proposal.specs[]? | {index, imports: (.imports // []), has: (.errors != null)}' \
    | jq -s -c 'map({(.index): {imports, has}}) | add // {}'
}

needs() {
  [[ $# -ge 2 && -d "$1" && -d "$2" ]] || usage
  local base="$1" head="$2"
  shift 2
  local names base_graph head_graph
  names=$(verdict_names "$base")
  base_graph=$(graph "$base")
  head_graph=$(graph "$head")
  local path idx
  for path in "$@"; do
    [[ "$path" =~ ^[^/]+\.json$ && "$path" != compatibility.json ]] || continue
    while IFS= read -r idx; do
      [[ -z "$idx" ]] && continue
      jq -n -r --arg spec "$idx" --argjson names "$names" \
        --argjson b "$(section "$base/$path" "$idx")" --argjson h "$(section "$head/$path" "$idx")" \
        --argjson bimports "$(imports "$base/$path" "$idx")" --argjson himports "$(imports "$head/$path" "$idx")" \
        --argjson bgraph "$base_graph" --argjson hgraph "$head_graph" '
        def canon: walk(if type == "object" then to_entries | sort_by(.key) | from_entries else . end) | tojson;
        def rows($s): ($s.rows // []);
        def shapes($s): ($s.shapes // []);
        def byid($a): reduce $a[] as $r ({}; .[$r.id] = $r);
        def scope($r): ($r.scope // "both");
        def reason($r): if ($r.class // null) == "C2" then ($r.reason // "invalid") else ($r.reason // null) end;
        def write($r): if $r == null or ($r.disabled // false) or scope($r) == "read" then "may_have_run" else ($r.write // "may_have_run") end;
        def stateful($r): $r != null and (($r.disabled // false) or scope($r) != "read");
        # What a row reads: a renamed row keeps it (MAG-6081).
        def reads($r): $r | del(.id, .error, .class, .reason, .write, .source, .note) | canon;
        def verdict($r): "\($r.class // "none")/\(reason($r) // "none")";
        # `//` treats false like null, so an explicit "inherit": false needs its own test.
        def inherits($s): ($s.inherit | if . == false then false else true end);
        # A section declares plain_text when the key holds a list, an empty one included.
        def declares_plain($s): ($s.plain_text != null);
        def sectioned($g; $roots):
          def walk($seen; $todo):
            if ($todo | length) == 0 then false
            else $todo[0] as $i
              | if ($seen | index($i)) != null then walk($seen; $todo[1:])
                else ($g[$i] // {imports: [], has: false}) as $n
                  | if $n.has then true else walk($seen + [$i]; $todo[1:] + $n.imports) end
                end
            end;
          walk([]; $roots);
        def all_roles($why): "rnd|\($spec)||\($why)", "product|\($spec)||\($why)", "write_safety|\($spec)||\($why)";
        byid(rows($b)) as $was | byid(rows($h)) as $now
        | ([$was, $now] | map(keys) | add | unique) as $ids
        | ([$ids[] | select($was[.] != null and $now[.] == null and (($was[.].disabled // false) | not))]) as $gone
        | ([$ids[] | select($now[.] != null and $was[.] == null and (($now[.].disabled // false) | not))]) as $added
        | ([rows($b)[].id | select($now[.] != null)]) as $order_was
        | ([rows($h)[].id | select($was[.] != null)]) as $order_now
        | ((shapes($b) | canon) != (shapes($h) | canon)) as $shapes_changed
        | (
            (rows($h)[] | select(.error != null and ((.error as $e | $names | index($e)) == null))
              | "rnd|\($spec)|\(.id)|names a verdict no section on base uses: \(.error)"),
            ($ids[] as $id | select($was[$id] != null and $now[$id] != null)
              | select(($was[$id].class // null) != ($now[$id].class // null) or reason($was[$id]) != reason($now[$id]))
              | "rnd|\($spec)|\($id)|class or reason \($was[$id].class // "none")/\(reason($was[$id]) // "none") -> \($now[$id].class // "none")/\(reason($now[$id]) // "none")"),
            ($added[] as $to | $gone[] as $from
              | select(reads($was[$from]) == reads($now[$to]) and verdict($was[$from]) != verdict($now[$to]))
              | "rnd|\($spec)|\($to)|renamed from \($from), class or reason \(verdict($was[$from])) -> \(verdict($now[$to]))"),
            (if $shapes_changed then "rnd|\($spec)||the shapes change" else empty end),
            (if ((($b.write_rows // []) | sort) != (($h.write_rows // []) | sort))
               then "product|\($spec)||write_rows \($b.write_rows // [] | tojson) -> \($h.write_rows // [] | tojson)" else empty end),
            ($ids[] as $id | select(write($was[$id]) != write($now[$id]))
              | "product|\($spec)|\($id)|write \(write($was[$id])) -> \(write($now[$id]))"),
            ($ids[] as $id | select((($was[$id] // null) | canon) != (($now[$id] // null) | canon))
              | select(stateful($was[$id]) or stateful($now[$id]))
              | "write_safety|\($spec)|\($id)|\(if $was[$id] == null then "added" elif $now[$id] == null then "removed" else "changed" end) a row that can read a stateful api"),
            (if $order_was != $order_now then "write_safety|\($spec)||the rows are reordered" else empty end),
            (if $shapes_changed then "write_safety|\($spec)||the shapes change" else empty end),
            ($ids[] as $id | select((($was[$id] // null) | canon) != (($now[$id] // null) | canon))
              | select(($was[$id].disabled // false) or ($now[$id].disabled // false))
              | "product|\($spec)|\($id)|a disabling entry changes: the parent row it removes may give a write"),
            (if inherits($b) != inherits($h)
               then all_roles("inherit \(inherits($b)) -> \(inherits($h)): which inherited rows apply changes") else empty end),
            # A declared list, [] included, opts the chain in, so presence counts, not only content.
            (if declares_plain($b) != declares_plain($h)
               then (if declares_plain($h)
                       then "plain_text \($h.plain_text | tojson) is declared: the chain and its importers read a non-JSON 2xx as a provider fault"
                       else "plain_text \($b.plain_text | tojson) is removed: the chain and its importers stop reading a non-JSON 2xx as a provider fault" end) as $why
                 | "rnd|\($spec)||\($why)", "write_safety|\($spec)||\($why)"
             elif ((($b.plain_text // []) | sort) != (($h.plain_text // []) | sort))
               then "rnd|\($spec)||plain_text changes which 2xx bodies are an answer", "write_safety|\($spec)||plain_text changes which 2xx bodies are an answer" else empty end),
            (if $bimports == null and $himports != null and sectioned($hgraph; $himports)
               then all_roles("a new spec imports \($himports | tojson), which carry rows or shapes it inherits") else empty end),
            (if $bimports != null and $himports != null and (($bimports | sort) != ($himports | sort))
                and (sectioned($bgraph; $bimports) or sectioned($hgraph; $himports))
               then all_roles("imports \($bimports | tojson) -> \($himports | tojson): which inherited rows and shapes apply changes") else empty end)
          )'
    done < <( { [[ -f "$base/$path" ]] && jq -r '.proposal.specs[]?.index // empty' "$base/$path";
               [[ -f "$head/$path" ]] && jq -r '.proposal.specs[]?.index // empty' "$head/$path"; } | sort -u)
  done
}

check() {
  [[ $# -eq 5 ]] || usage
  local role="$1" needs_file="$2" owners="$3" reviews="$4" head_sha="$5"
  [[ "$role" =~ ^(rnd|product|write_safety)$ ]] || { echo "unknown role: $role (rnd, product, write_safety)" >&2; exit 2; }
  [[ -r "$needs_file" ]] || { echo "cannot read: $needs_file" >&2; exit 2; }
  jq -e 'type == "object"' "$owners" >/dev/null 2>&1 || { echo "cannot read owners: $owners" >&2; exit 2; }
  jq -e 'type == "array"' "$reviews" >/dev/null 2>&1 || { echo "cannot read reviews: $reviews" >&2; exit 2; }

  local needed
  needed=$(grep -E "^$role\|" "$needs_file" || true)
  if [[ -z "$needed" ]]; then
    echo "RESULT: PASS (nothing in this change needs $role approval)"
    exit 0
  fi
  echo "=== NEEDS $role ==="
  echo "$needed"

  local listed
  listed=$(jq -r --arg r "$role" '.[$r] // [] | .[]' "$owners")
  if [[ -z "$listed" ]]; then
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::notice title=approval ($role)::This change needs $role approval; nobody is listed for $role in .github/spec-owners.json yet, so the check is advisory."
    echo "RESULT: PASS (advisory: needs $role approval, and .github/spec-owners.json lists nobody for $role yet)"
    exit 0
  fi

  # Each reviewer's latest review that is not a comment decides; it counts on the current head only.
  local approvers
  approvers=$(jq -r --arg sha "$head_sha" --argjson listed "$(jq -c --arg r "$role" '.[$r]' "$owners")" '
    [.[] | select(.state != "COMMENTED" and .state != "PENDING")]
    | group_by(.user.login) | map(max_by(.submitted_at))
    | map(select(.state == "APPROVED" and .commit_id == $sha and (.user.login as $u | $listed | index($u)) != null) | .user.login)
    | .[]' "$reviews")
  if [[ -n "$approvers" ]]; then
    echo "RESULT: PASS (approved on $head_sha by $(echo "$approvers" | paste -sd, -))"
    exit 0
  fi
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::error title=approval ($role)::This change needs an approval on its current head from one of: $(echo "$listed" | paste -sd, -)"
  echo "RESULT: FAIL (needs $role approval on $head_sha from one of: $(echo "$listed" | paste -sd, -))"
  exit 1
}

[[ $# -ge 1 ]] || usage
mode="$1"
shift
case "$mode" in
  needs) needs "$@" ;;
  check) check "$@" ;;
  *) usage ;;
esac
