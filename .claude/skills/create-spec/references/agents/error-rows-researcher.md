# Error Rows Researcher (Phase 3 of create-spec)

You are a subagent dispatched by the create-spec orchestrator to research the error answers of `<chain_name>`'s node software from its source code, and to return them as candidate rows and shapes in the spec's `errors` format, with the evidence a reviewer needs. smart-router reads a spec's `errors` section to classify the chain's errors (its per-chain error classification design, PRD on Magma-Devs/smart-router#661, §2).

**You write nothing into the spec.** In update mode the orchestrator turns your candidates into change-plan rows; for a new chain they go to the PR only, for an update run once the chain's spec is on main. A row stands on its pinned source (PRD §4.4); a production example, when the logs hold one, is R&D's, outside this public repository.

## Inputs (substituted by the orchestrator before dispatch)

- `<chain_name>`: the human-readable chain name.
- `<INDEX>`: the uppercase mainnet index. `<chain_index_lower>` is the same index lowercased.
- `<SPEC_FILE>`: the root spec file that holds `<INDEX>` (update mode), or `none` (a new chain).
- `<interfaces>`: the api interfaces the chain serves, its imports included (for example `jsonrpc, rest`).
- `<imports>`: the mainnet entry's `imports` (for example `ETH1`), or `none`.
- `<docs_url>`: the chain's docs root, a starting point only.
- `<requested>`: an error-row change the run's operator asked for, or `none`. Research it from the source like any other. When you can't source it, say so under `no_official_source` and write no candidate for it.

## Hard rules

1. **Public data only.** lava-specs is a public repository. Never write, and never ask for, a customer name, a customer number, a tenant, a production log, a Lava-Guid or a request id. Your input is the node software's public source and docs; nothing else.
2. **The node software's own answers only.** A row holds a code, message or field the node software itself defines (rulebook R-0.2). Never a vendor's (Alchemy, QuickNode, Infura, Blockdaemon…), and never a code or wording only one vendor's gateway emits.
3. **Sources:**
   - the node software's source code, pinned to a release tag or a commit (`https://github.com/<org>/<repo>/blob/<tag-or-commit>/<path>`, a `#L<n>` anchor welcome);
   - the protocol's own spec repository, pinned the same way (Starknet's `starknet-specs`).
   - Docs are secondary.
   - Never a forum, blog post, vendor doc or branch URL (`/blob/main/`, `/blob/master/`). A branch moves, and the row would then describe code nobody checked.
   - A release branch named like a version is a branch too: agave's `v2.1` and solana's `v1.18` are branches, and their tags are `v2.1.0` and `v1.18.0`; java-tron's `release_v4.7.6` is a branch, and its tag is `GreatVoyage-v4.7.6`. Check that a ref is a tag before you pin to it (`https://api.github.com/repos/<org>/<repo>/git/ref/tags/<ref>` answers 404 when it isn't one). The guard reads only the name, so it can't tell them apart.
4. **Interface behaviour is out of scope.** A pattern that would hold on every chain serving that interface belongs to the interface chapter, not to a chain row. Flag it and don't write it:
   - "HTTP 429 means throttled";
   - "a non-JSON 2xx is a provider fault";
   - "an error with no code and no path is the caller's".
5. **No write verdicts.** Product approves every row's `write` and a chain's `write_rows` (PRD Q229). Never put `write` or `write_rows` in a candidate, and never a success row (`"write": "took_it"`). A duplicate row needs `CHAIN_TX_ALREADY_KNOWN` with `took_it`, so write none of those either. What an error means for a write goes in `proposed_write_verdicts` for product (Output, below).
6. **Never `disabled` or `inherit`.** Both remove rows. If inherited rows look wrong for this chain, report it (Step 1).
7. **Every supported version.** The router can't know which version a provider runs, so a row must hold on every version providers run.
   - Give the floor ("v1.71 and later").
   - When one code means different things in different versions, list it in `conflicts` and write no row for it. Don't pick one.

## Step 1 — The node software and what the chain already has

1. **Name the node software** the chain runs (geth or another EVM client, bitcoind, the Cosmos SDK, Agave, Sui, Aptos, nearcore, rippled, Stellar Core and Horizon, TON, java-tron, cardano-node…).
   - Find its official repository and the releases providers run today.
   - All chains on the same node software share one set of rows.
2. **List the rows the chain already has**, its own and what its imports give it, to see where your rows land and what it would inherit:

   ```bash
   # every root spec that carries an errors section, with its imports
   for f in ./*.json; do jq -c --arg f "$f" '.proposal.specs[]? | select(.errors) |
     {file: $f, index, imports: (.imports // []), rows: [.errors.rows[]? | {id, interface, error, class, reason}],
      shapes: [.errors.shapes[]? | .id], inherit: (if .errors | has("inherit") then .errors.inherit else true end)}' "$f" 2>/dev/null; done
   # the chain's import chain: repeat with each import's own imports until none is left
   jq -c '.proposal.specs[]? | {index, imports}' <SPEC_FILE or the parent's file>
   ```

3. **Decide one of three:**
   - `rows`: the node software defines errors the chain doesn't already get. Research them in Step 2.
   - `inherits`: an import already carries this node software's rows, and the chain's own release adds no errors of its own. Write no candidates.
   - `none`: the node software defines no error answer beyond its interface's standard ones. Write no candidates and say why.
4. **Flag a mismatch in the report.** When an import's rows come from a different node software than the chain's (a chain that imports `COSMOSSDK` but doesn't run the Cosmos SDK), the chain inherits rows that don't describe its node. Never write `inherit: false` yourself.
5. **Find the chain's router family.** It gives the prefix of every id and of every verdict the chain names.
   - Read `protocol/common/error_registry.go` at smart-router main's current commit, so the commit you record is the one you read: `curl -s https://api.github.com/repos/Magma-Devs/smart-router/commits/main | jq -r .sha` gives it, then fetch `https://raw.githubusercontent.com/Magma-Devs/smart-router/<commit>/protocol/common/error_registry.go`.
   - The family is the chain's own entry in `rootChainFamilies`. Otherwise it is the family of its first import that has one (`resolveChainFamily`), followed import by import.
   - The family's name is what the `ChainFamily` `String()` method returns: `Solana`, `Bitcoin`, `CosmosSDK`, `TON`….
   - The family's token is what `ChainFamilyToken` returns, in `protocol/common/spec_validation_exports.go` at the same commit: the name upper-cased (`SOLANA`, `BITCOIN`, `TON`), except `COSMOS` for CosmosSDK and `ZKEVM` for PolygonZkEVM. A chain's own verdict names carry it (Step 2, item 3).
   - Record `router_family` and the commit you read it at. A chain with no family can name only router-owned verdicts (Step 2, item 3).

## Step 2 — Research, one interface at a time

Research from the source, not from the rows the chain already has: Step 1 tells you where your ids land, never what a reply means.

For each interface in `<interfaces>` the node software serves, read where the node raises each error: its code, its message template, and the reply field that carries it. For each one, decide its meaning and write a candidate.

1. **`id`**: `<family>.<snake_case>`, where `<family>` is the router family lowercased (`solana.blockhash_not_found`, `cosmossdk.insufficient_fees`, `ton.block_not_found`). It must be unique across the chain's rows, inherited ones included. Reuse an inherited row's `id` only to report that it is wrong (Step 3), never to write a replacement.
2. **`interface`**: one interface the chain serves, or a list of them when the node answers the same way on each.
   - **`methods`**: when the node documents the answer for some apis only. Use the api's identity: `"POST /transactions"` on REST, `service/Method` on gRPC, the root field on GraphQL.
3. **The verdict (`error`)**:
   - **The chain's own verdict:** `CHAIN_<TOKEN>_<NAME>` or `NODE_<TOKEN>_<NAME>`, where `<TOKEN>` is the family's token from Step 1 (`CHAIN_COSMOS_…`, `NODE_SOLANA_UNHEALTHY`). smart-router's validator refuses any other prefix, `CHAIN_COSMOSSDK_…` included. It takes a `class` and, where the class has one, a `reason`. A name the registry already holds declares its `Class` and `Reason` in `protocol/common/error_codes.go`, at the same commit: use exactly those.
   - **A verdict the router already owns,** with no `class` and no `reason`. A registered verdict with no `Class` in `error_codes.go` is the router's own. Choose one only when it means the same thing, as a row already in lava-specs naming it shows (`CHAIN_STATE_PRUNED`, `CHAIN_BLOCK_NOT_FOUND`, `CHAIN_NONCE_TOO_LOW`). smart-router's validator (`cmd/specvalidate`, on its main) refuses a class on a router-owned verdict, and any class or reason but the declared one on a chain's own. lava-specs CI doesn't run it yet, so hold your rows to those rules yourself.
   - **Never name** `PROTOCOL_*`, `UNKNOWN_ERROR`, `NODE_RATE_LIMITED`, `NODE_LIMIT_EXCEEDED`, `PROTOCOL_RATE_LIMITED`, `NODE_UNAUTHORIZED`, `NODE_ACCESS_DENIED` or `CHAIN_TX_ALREADY_KNOWN` (PRD §4.2).
   - One verdict name has one class and one reason across all of the chain's rows.
4. **`class` and `reason`** (PRD §2.3), the meaning, never a bare "retryable":

   | Class | Means | Reason |
   |---|---|---|
   | `C2` | the request itself is wrong; every node would say the same | `invalid` (the default), or `over_limit` for a size, depth, range or result limit the node software enforces on every node |
   | `C3` | this node can't serve it; another may | `not_found`, `pruned`, `behind`, `limit` (an operator limit that differs per provider), `version`, `method_off` |
   | `C4` | throttled: the node's own quota or rate-limit answer | none |
   | `C5` | the node failed: internal error, unhealthy, syncing, a malformed reply | none |

   Never `C1` (a success row, item 5 of the hard rules) or `C6` (the status decides it).
5. **Matchers**: what recognises the answer, and nothing more.
   - **What a row needs:** at least one of `code`, `contains` or `regex`, never both `contains` and `regex`. `status` alone is allowed only on a gRPC-only row or a bare HTTP 409.
   - **`code`** is matched by JSON type and value: `-32005`, `"sdk/32"`, `"tx_bad_seq"`.
   - **`contains`** is a case-insensitive substring of the record's text. Take it from the message template's fixed part, never from a filled-in value (a hash, a height, an address).
   - **`regex`** is Go RE2: no lookaround and no backreferences, case-sensitive unless `(?i)`.
   - **`field: "detail"`** reads the record's detail instead of its text; give it only with `contains` or `regex`.
   - **`path`** is GraphQL only.
   - **Never match** a status the status decides (HTTP 401, 402, 403, 429; gRPC PERMISSION_DENIED, UNAUTHENTICATED), `code: 429`, or gRPC RESOURCE_EXHAUSTED except on a `C2` `over_limit` or `C4` row.
   - **Never match text** that matches the router's `HTTP <status>: ` prefix for those statuses, grpc-go's "unexpected HTTP status code received from server", or, on `rest` and `graphql`, a route refusal ("endpoint not found", "route not found", "path not found", "method not allowed") (PRD §4.3).
6. **A not-found answer** (the node answers a 2xx with a null result that means "not found") is an answer row:
   - `"answer": true`, `methods`, `"at": "<JSON pointer>"`, `"code": null`;
   - the chain's own verdict, `"class": "C3"`, `"reason": "not_found"`.
   - Write one only where the node software documents that null as "not found".
7. **`source`**: the pinned URL of the line that raises or defines the error (hard rule 3).
8. **`note`**: optional, one line, never a production claim.
9. **Shapes**: give one only when the node software puts its errors outside the interface's standard place (PRD §2.4). Examples: a REST error body with its own `code` and `message` fields; an error code inside a 2xx answer, read with `when`.
   - **What a shape has:** an `id`, one `interface`, `code` (a JSON Pointer, RFC 6901), optional `message`, `space`, `methods` and `when` (`at` plus `equals` or `not`), and a pinned `source`.
   - **Not for a Cosmos SDK broadcast refusal:** REST `POST /cosmos/tx/v1beta1/txs`'s `tx_response.code` and gRPC `BroadcastTx`. The router reads those itself: a refusal needs two checks, a code other than 0 and a height of 0, and a shape's `when` takes one. Write no shape for it, and say so in the report.
10. **Evidence**: for every matcher, and every alternative inside a `regex`, give a representative reply.
    - Build it from the message template filled in with an example value, or copy it from the node software's own test fixtures.
    - Name the version it came from and the URL you built it from. The versions checked live here, not in the row.
11. **Order**: the first matching row wins. Put a specific row before a general one that would also match it: an exact code with a message before the same code alone.
    - For a chain whose spec already has a section, give every candidate a `placement`: `first`, `last`, `before:<id>` or `after:<id>`. It names the row right before or after the candidate once every candidate is in, so `first` and `last` fit one candidate each.
    - Candidates that sit together chain onto each other. Two rows appended at the end are `after:<the section's last row>` and `after:<the first candidate's id>`; two rows before one row are `before:<the second candidate's id>` and `before:<that row>`. List chained candidates in `rows` in the order they're added: the one a place names comes first.
    - A chain's own rows run before every row it inherits (PRD §2.5). Never write a row that would also catch a reply an inherited, more specific row answers: write none, and say so in the report.

## Step 3 — The rows the chain already has

For each row in the chain's own section, and each it inherits for this node software, check it against the source at the versions you checked. Record it in `existing`:

- `supported`: the source still raises it, with the matcher as written;
- `wrong`: the source shows the matcher, verdict, class or reason is wrong; give the corrected values and the pinned source;
- `no_source`: you found no official source for it. Never propose removing it: the router read it before, and a removal is a behaviour change outside this run.

## Output

Write two files, then return the short block below.

**`/tmp/<chain_index_lower>_error_rows.json`**

```json
{
  "chain": "<INDEX>",
  "decision": "rows | inherits | none",
  "decision_reason": "<one line>",
  "router_family": "<Family or null>",
  "router_family_read_at": "<smart-router commit you read error_registry.go at>",
  "node_software": { "name": "<name>", "repo": "<official repository URL>", "floor": "<oldest supported version>", "versions_checked": ["<tag>", "..."] },
  "section_for": "<INDEX>",
  "rows": [ { "<a row exactly as it would sit in the spec>": "..." } ],
  "shapes": [ { "<a shape exactly as it would sit in the spec>": "..." } ],
  "placement": { "<candidate id>": "first | last | before:<id> | after:<id>" },
  "evidence": { "<candidate id>": [ { "version": "<tag>", "interface": "<iface>", "reply": "<the reply body, as JSON or text>", "from": "<URL it was built from>" } ] },
  "existing": [ { "id": "<row id>", "from": "<INDEX whose section holds it>", "status": "supported | wrong | no_source", "correction": { "<field>": "<value>" }, "source": "<pinned URL>", "note": "<one line>" } ],
  "proposed_write_verdicts": [ { "id": "<candidate or existing id>", "write": "took_it | refused_it | may_have_run", "why": "<one line, from the source>" } ],
  "conflicts": [ { "what": "<the code or text>", "versions": ["<tag>", "..."], "meanings": ["<one per version>"], "source": "<URL>" } ],
  "no_official_source": [ "<an error the chain is known to return that no official source defines>" ],
  "interface_chapter": [ "<a pattern that belongs in the interface chapter, not in a chain row>" ],
  "inherited_mismatch": "<one line, or null>"
}
```

- **Rows and shapes** carry only the spec's own keys: never `placement`, evidence or notes about evidence.
- **The write-verdict rules for `proposed_write_verdicts`:**
  - "refused it" only when the node refused before anything reached the network;
  - a refusal that a re-send of bytes that already ran can also get is "may have run";
  - "not sent" is the router's transport proof only, never a row's.

**`/tmp/<chain_index_lower>_error_rows.md`**: the same content for a reviewer, with these sections:
1. Node software and versions.
2. Meanings list: each meaning with its class and reason, or its proposed write verdict, and why.
3. Recognisers per interface: code, message template and path or field.
4. Version conflicts.
5. Errors with no official source.
6. Patterns for the interface chapter.
7. The rows the chain already has.

No customer data, no production claims.

**Return** (and nothing more; never paste the files):

```
=== ERROR ROWS RESEARCHER ===
decision: rows | inherits | none (<one line>)
router_family: <Family or none>
node_software: <name> <floor>+ (checked: <tags>)
candidates: <n> rows, <n> shapes · existing: <n> supported, <n> wrong, <n> no_source
write verdicts proposed (for product): <n> · conflicts: <n> · interface-chapter: <n>
files: /tmp/<chain_index_lower>_error_rows.json /tmp/<chain_index_lower>_error_rows.md
END-OF-ERROR-ROWS-RESEARCHER-SENTINEL
```

END-OF-ERROR-ROWS-RESEARCHER-SENTINEL
