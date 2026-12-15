# served_apis.jq — what each spec SERVES once its imports are expanded: every api of
# every collection, with whether the router would relay it. Driven by
# compare_spec_methods.sh --drift.
#
#   jq -n -r --argjson start '["IDX",...]' --argjson seen '{"IDX":"<file>",...}' \
#     -f served_apis.jq <file>...
#
# $seen maps each index to the file it is read from; a spec in any other file is
# ignored, so the candidate wins over a same-index spec at the repo root. $start
# lists the indexes to report. Output: one tab-separated row per api and collection,
#
#   <START index> <interface> <key> <source index> <served true|false> <off index>
#
# where <key> is the method name, or for REST "<HTTP method> <path>" with every
# {placeholder} written as {} and no trailing slash. <source index> declared the
# entry the router keeps. When served is false, <off index> is what turns it off:
# the spec that disabled the collection, else the one whose api entry is disabled,
# else the START spec when that spec is itself disabled.
#
# Why it re-implements import expansion: whether a method is served depends on
# the EXPANDED spec. A child's empty collection with "enabled": false switches
# off every api a parent serves in it (DOGE and BTC's REST), and inheritance_apis
# copies a disabled template collection's apis into enabled ones (SOLANA,
# STRK, AVAX). The rules mirror smart-router types/spec — DoExpandSpec and
# inheritDisabledCollections (expand.go), CombineCollections (spec.go), Expand,
# Inherit, CombineWithOthers and appendInheritedDisabledApis (api_collection.go),
# CombineFields and CombineUnique (combinable.go) — for apis only, as
# chain_identity.jq does for verifications. A collection is served when it and
# its spec are enabled; the router's parser stores the apis of a disabled one as
# disabled entries (base_chain_parser.go).

def cdkey: "\(.api_interface // "")|\(.internal_path // "")|\(.type // "")|\(.add_on // "")";
def ckey: .collection_data | cdkey;
# Go's CollectionData.String(): the sort key CombineCollections orders by.
def cdstring: .collection_data
  | "{apiInterface:\(.api_interface // "") internalPath:\(.internal_path // "") type:\(.type // "") addOn:\(.add_on // "")}";
def on: .enabled == true;

# CombineWithOthers, api part. The collection's own names are taken first and
# always win (CombineUnique). From the others, enabled apis are merged
# (CombineFields skips a disabled one); then a disabled api no entry names yet
# is appended, so the method stays refused (appendInheritedDisabledApis).
def combine($others; $with_disabled):
  ((.apis // []) | map(.name)) as $own
  | [ $others[] | select(on or $with_disabled) ] as $os
  | .apis = ((.apis // []) + [ $os[] | (.apis // [])[] | select(on) | select(.name as $n | ($own | index($n)) == null) ])
  | reduce ($os[] | (.apis // [])[] | select(on | not)) as $a (.;
      if ([.apis[].name] | index($a.name)) == null then .apis += [$a] else . end);

# Expand: resolve the inheritance_apis of the collection at $pos, depth first,
# against the spec's OWN collections, disabled ones included. It changes the
# collections it reads the way the router does, so a collection that inherits
# from one already expanded sees what that one gained.
def expand_internal($pos; $deps):
  (.[$pos] | ckey) as $self
  | (.[$pos].inheritance_apis // []) as $inh
  | .[$pos].inheritance_apis = []
  | reduce $inh[] as $k ({cols: ., rel: []};
      ($k | cdkey) as $kk
      | if (($deps + [$self]) | index($kk)) != null then error("circular inheritance_apis: \($kk)") else . end
      | ([.cols[] | ckey] | indices($kk) | last) as $xi
      | if $xi == null then error("inheritance_apis names a collection the spec does not declare: \($kk)") else . end
      | .cols = (.cols | expand_internal($xi; $deps + [$self]))
      | .rel += [.cols[$xi]])
  | .rel as $rel
  | .cols
  | .[$pos] = (.[$pos] | combine($rel; true));

# inheritDisabledCollections: an import's disabled collection reaches the spec
# still disabled, holding only its apis. The spec's collection of the same key
# decides: an enabled one takes nothing, a disabled one takes the apis it does
# not name, and an absent one is added.
def inherit_disabled($dis):
  reduce $dis[] as $p (.;
    ($p | ckey) as $k
    | ([.[] | ckey] | index($k)) as $i
    | if $i == null then
        . + [{collection_data: $p.collection_data, enabled: false, _src: $p._src,
              apis: ($p.apis // [])}]
      elif (.[$i] | on) then .
      else
        .[$i].apis as $have
        | .[$i].apis = ($have + [ ($p.apis // [])[] | select(.name as $n | ([$have[].name] | index($n)) == null) ])
      end);

# One spec, imports resolved recursively (DoExpandSpec).
def expand_spec($map; $idx):
  ($map[$idx] // error("imported spec unknown: \($idx)")) as $s
  | [ ($s.imports // [])[] as $imp | expand_spec($map; $imp) ] as $parents
  | [ $parents[] | (.api_collections // [])[] | select(on) ] as $pcols
  | [ $parents[] | (.api_collections // [])[] | select(on | not) ] as $pdis
  | ($s.api_collections // []) as $own
  | (reduce range(0; $own | length) as $i ($own;
        expand_internal($i; [])
        | (.[$i] | ckey) as $k
        | .[$i] = (.[$i] | combine([ $pcols[] | select(ckey == $k) ]; false)))) as $cols
  | ($cols | map(ckey)) as $ownkeys
  | [ $pcols[] | select(ckey as $k | ($ownkeys | index($k)) == null) ]
  | group_by(cdstring)
  | map(. as $g | $g[0] | combine($g[1:]; false)) as $inherited
  | $s | .api_collections = (($cols + $inherited) | inherit_disabled($pdis));

def norm: gsub("\\{[^}]*\\}"; "{}") | if (length > 1 and endswith("/")) then .[:-1] else . end;

# Every collection and api carries the index that declared it, so a row can name
# its source after the entries are merged.
[ inputs | input_filename as $f | .proposal.specs[]?
  | select($seen[.index] == $f)
  | .index as $i
  | .api_collections = [ (.api_collections // [])[] | ._src = $i | .apis = [ (.apis // [])[] | ._src = $i ] ] ] as $all
| (reduce $all[] as $s ({}; .[$s.index] = $s)) as $map
| $start[] as $idx
| expand_spec($map; $idx)
| . as $s
| (.api_collections // [])[] as $c
| ($c.collection_data.api_interface // "") as $iface
| ($c.collection_data.type // "") as $type
| (reduce ($c.apis // [])[] as $a ({}; if has($a.name) then . else .[$a.name] = $a end)) | .[]
| select(.name != null and .name != "")
| (($s | on) and ($c | on) and on) as $served
| [ $idx, $iface,
    (if $iface == "rest" and $type != "" then "\($type) \(.name | norm)" else .name end),
    ._src,
    (if $served then "true" else "false" end),
    (if $served then "" elif ($c | on | not) then $c._src elif (on | not) then ._src else $idx end)
  ] | @tsv
