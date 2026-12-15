# spec_leaves.jq — identity-keyed leaf dump of a Lava spec file.
#
# Emits one "<key>\t<json-value>" line per leaf. Keys are built from IDENTITY
# (spec index, collection_data tuple, api/extension/verification name, …), never
# from array position, so appending a method does not renumber every key that
# follows it. That is what lets check_update_diff.sh tell an ADDED api apart
# from a MODIFIED one.
#
# Every target additionally emits a "<target>|@" presence leaf so a target with
# no fields of its own is still visible to the add/remove comparison.
#
# A spec's `errors` section (smart-router's per-chain error rows and shapes, PRD
# on Magma-Devs/smart-router#661) is keyed the same way: the section is
# S:<index>|X:errors, each row S:<index>|X:errors|R:<id> and each shape
# S:<index>|X:errors|SH:<id>. Inserting a row then renumbers nothing, and two
# rows with one id collapse to one key, which check_update_diff.sh reports as a
# duplicate identity. A row's or shape's fields are one leaf each, its whole
# JSON value, so a change to a list or an object (interface, methods, when)
# never makes a field disappear. interface and methods are sets: sorted, and
# interface is a list even where the file writes one name. The first row that
# matches wins, so order is meaning: row_order and shape_order list the ids in
# file order.

def flat($p):
  . as $v
  | if ($v | type) == "object" then
      ( if ($v | length) == 0 then [{k: $p, v: "{}"}]
        else [ $v | to_entries[]
               | .key as $k
               | (.value | flat(if $p == "" then $k else "\($p).\($k)" end)) ] | add
        end )
    elif ($v | type) == "array" then
      ( if ($v | length) == 0 then [{k: $p, v: "[]"}]
        else [ range(0; $v | length) as $i
               | ($v[$i] | flat("\($p)[\($i)]")) ] | add
        end )
    else [{k: $p, v: ($v | tojson)}]
    end;

# A collection's identity is its full collection_data tuple: two collections on
# the same interface but different internal_path/add_on are different targets.
def ckey:
  .collection_data
  | "\(.api_interface // "")~\(.internal_path // "")~\(.type // "")~\(.add_on // "")";

def emit($prefix): flat("") | .[] | "\($prefix)|\(.k)\t\(.v)";

# An errors row's or shape's leaves: one per field, its whole JSON value.
def entry_leaves($t):
  to_entries[]
  | (if .key == "interface" or .key == "methods"
       then (.value | if type == "array" then sort elif type == "string" then [.] else . end)
       else .value end) as $v
  | "\($t)|\(.key)\t\($v | tojson)";

.proposal.specs[]?
| .index as $si
| ("S:\($si)") as $sp
| ( "\($sp)|@\t1",

    # spec-level fields (everything but the collections and the errors section)
    ( del(.api_collections, .errors) | emit($sp) ),

    # the errors section: its own fields, the row and shape order, then each row
    # and shape by id
    ( .errors // empty
      | "\($sp)|X:errors" as $xp
      | ( "\($xp)|@\t1",
          ( del(.rows, .shapes) | to_entries[]
            | (if (.value | type) == "array" then (.value | sort) else .value end) as $v
            | "\($xp)|\(.key)\t\($v | tojson)" ),
          "\($xp)|row_order\t\([.rows[]?.id] | tojson)",
          "\($xp)|shape_order\t\([.shapes[]?.id] | tojson)",
          ( .rows[]? | "\($xp)|R:\(.id // "")" as $t
            | ("\($t)|@\t1", (del(.id) | entry_leaves($t))) ),
          ( .shapes[]? | "\($xp)|SH:\(.id // "")" as $t
            | ("\($t)|@\t1", (del(.id) | entry_leaves($t))) )
        )
    ),

    ( .api_collections[]?
      | ckey as $ck
      | "\($sp)|C:\($ck)" as $cp
      | ( "\($cp)|@\t1",

          # collection-level fields + its identity tuple
          ( del(.apis, .headers, .inheritance_apis, .parse_directives,
                .verifications, .extensions) | emit($cp) ),

          ( .apis[]? | .name as $n | "\($cp)|A:\($n)" as $t
            | ("\($t)|@\t1", (del(.name) | emit($t))) ),

          ( .extensions[]? | .name as $n | "\($cp)|E:\($n)" as $t
            | ("\($t)|@\t1", (del(.name) | emit($t))) ),

          # A directive's identity is the router's merge key for it,
          # ParseDirective.Differeniator() in smart-router types/spec/combinable.go:
          # SUBSCRIBE and UNSUBSCRIBE are keyed by tag + "_" + api_name, every other
          # tag by the tag alone. One collection may declare several subscription
          # methods (FVM's Filecoin.EthSubscribe and Filecoin.ChainNotify), and the
          # router keeps each one: it reads a request's directive by its api_name
          # (GetParseDirective), which is how its websocket manager tells a
          # subscription from an ordinary relay. Keyed by tag alone, those read as
          # one identity declared twice. The api_name leaf stays: many subscription
          # directives carry nothing else, and an object emptied by the del would
          # read as a removed field once a later edit gave it one.
          ( .parse_directives[]?
            | (if .function_tag == "SUBSCRIBE" or .function_tag == "UNSUBSCRIBE"
               then "\(.function_tag)_\(.api_name // "")" else .function_tag end) as $n
            | "\($cp)|P:\($n)" as $t
            | ("\($t)|@\t1", (del(.function_tag) | emit($t))) ),

          ( .verifications[]? | .name as $n | "\($cp)|V:\($n)" as $t
            | ("\($t)|@\t1", (del(.name) | emit($t))) ),

          ( .headers[]? | (.name // .header_name // "?") as $n | "\($cp)|H:\($n)" as $t
            | ("\($t)|@\t1", (del(.name) | emit($t))) ),

          ( .inheritance_apis[]?
            | "\($cp)|I:\(.api_interface // "")~\(.internal_path // "")~\(.type // "")~\(.add_on // "")" as $t
            | "\($t)|@\t1" )
        )
    )
  )
