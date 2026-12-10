---
name: review-spec
description: Review Lava blockchain spec. Use when working with spec JSON files, evaluating API coverage, checking block parsing, verifying network parameters
argument-hint: <path-to-spec.json> [path-to-api-docs] [path-to-credentials]
---

# Lava Spec Review & Creation

You are reviewing or creating a Lava blockchain specification. A spec is a structured JSON definition that describes the APIs a provider commits to serving for a specific blockchain on the Lava network.

## Reference material

Before starting, you MUST read the ENTIRE spec guide from START to FINISH for detailed rules, formulas, and examples:
- **Spec Guide**: [SPEC_GUIDE.md](./SPEC_GUIDE.md)

To guarantee you read the whole file (it may exceed the Read tool's default limit):
1. Run `wc -l .claude/skills/review-spec/SPEC_GUIDE.md` to get the total line count `N`.
2. Read the file in 500-line chunks using the `offset` parameter (1, 501, 1001, ...) until you have covered all `N` lines.
3. The final chunk MUST contain the line `END-OF-GUIDE-SENTINEL`. If you have not seen that line, you have not finished — continue reading from a higher offset.

Do NOT begin Phase 1 until you have observed the sentinel.

If the chain already has documentation or a previous review, check:
- **Chain docs**: `docs/<CHAIN_NAME>/`

For existing spec patterns, reference:
- **Existing specs**: the repo root, where all specs live flat as `<chain>.json`

## Arguments

- `$ARGUMENTS[0]` — Path to the spec JSON file (required)
- `$ARGUMENTS[1]` — Path to the API documentation (OpenAPI YAML/JSON, optional)
- `$ARGUMENTS[2]` — Path to credentials file for live testing (optional)
- `$ARGUMENTS[3]` — Path to write the gap report to (optional; defaults to
  `docs/<CHAIN_NAME>/SPEC_REVIEW_GAPS.md`). Pass an explicit path whenever more than
  one review runs at a time — concurrent reviewers sharing the default path overwrite
  each other's reports (see below).

## Workflow

### Phase 0: Removed-field guard (run first)

15 spec fields were removed from the smart-router model (Magma-Devs/smart-router#218) and must not reappear. Before reviewing content, run the shared guard against every spec file under review:

```bash
bash .claude/skills/create-spec/scripts/check_unused_fields.sh <spec.json> [more.json ...]
```

If any spec under review sets `internal_path`, run the internal-path guard in the same pass:

```bash
bash .claude/skills/create-spec/scripts/check_internal_paths.sh <spec.json> [more.json ...]
```

`NAME_CARRIES_PATH` (an api name repeating its collection path — nothing will match it, the router answers `Not Implemented`) and `LABEL_AS_PATH` (a non-`/` path on an ENABLED collection — it gets appended to a node-url) are HIGH-severity findings. `AMBIGUOUS_REST_NAME` is informational: report it, and check the PR says whether the author accepted it. `AMBIGUOUS_REST_SHAPE` — two names differing only inside their `{placeholders}`, which compile to one pattern — is informational too, but there is no trade to accept: the shadowed name should be dropped. Background: `create-spec/references/phase3.3-api-collections.md` → Step 3.3c.

It exits non-zero (strict mode) and prints `REMOVED_FIELD | <file> | <json.path>` for each occurrence. Report every hit as a **cleanup finding** at MEDIUM or higher severity — a spec carrying these fields is stale and will not load clean against the current model. The removed fields are: spec-level `min_stake_provider`, `providers_types`, `contributor`, `contributor_percentage`, `shares`, `identity`, `block_last_updated`, `reliability_threshold`, `data_reliability_enabled`; proposal-envelope `title` and `description`, plus top-level `deposit`; api-level `extra_compute_units`, `category.local`, `category.subscription`. The canonical spec shape is `{ "proposal": { "specs": [ ... ] } }` — nothing else at the envelope level.

### Phase 1: Identify the API provider

Read the spec file and determine which API provider is being used (e.g., Blockfrost for Cardano, native node RPC, etc.). Identify:
- The `api_interface` (rest, jsonrpc, grpc, tendermintrpc)
- Whether the spec imports from a parent spec
- The number of specs in the proposal (mainnet, testnet, etc.)

### Phase 2: Network parameters audit

Verify these values against the chain's actual characteristics. Read the spec guide section "Step 2.1: Block Timing Parameters" for formulas.

| Parameter | Formula / Rule |
|-----------|---------------|
| `average_block_time` | Measure on live network (milliseconds) |
| `block_distance_for_finalized_data` | **Operator-list chains:** the operator's finality list, `docs/operator-finality-list.csv`, is authoritative — look the index up there first; if its row has a `depth`, the value must equal it (a block depth, used as-is, whatever the row's `source`; only POLYGON-style re-derivation against a changed `average_block_time` is allowed). Do not flag an operator-list value as too short or too long; if a measurement disagrees, report it as a question for the operator, never as a fix. **Other chains** (no row in the file, or a row with an empty `depth`): per chain, `ceil(finality_window_s / block_time_s)`, window from this chain's own finality (measured `latest − finalized`, documented rule, or deepest observed reorg). No consensus-family defaults — do not flag a value for being outside a PoW/BFT range; flag it if it is shorter than the chain's own finality window, if it is `0`, or if it exceeds `ceil(3600 / block_time_s)` (beyond the finalized-cache TTL) without a stated reason. |
| `blocks_in_finalization_proof` | Finality-typed: `3` for probabilistic finality (PoW / slow PoS); `1` for fast/instant finality (BFT, Tendermint/Cosmos; OP-stack L2s such as base.json, optimism.json also use 1 — independent of their 1,000+-block `block_distance_for_finalized_data`); fallback ONLY when the finality model is unclear: `max(ceil(1000ms / average_block_time), 3)`. Do not flag a spec for using `1` when its finality model is fast/instant. |
| `allowed_block_lag_for_qos_sync` | `10000ms / average_block_time`, minimum 1 |

### Phase 3: API completeness audit

If API documentation was provided (`$ARGUMENTS[1]`):

1. Extract all API paths from the documentation
2. Extract all API paths from the spec
3. Diff the two lists to find:
   - **Missing from spec**: endpoints in docs but not in spec — classify each as intentional exclusion (deprecated, different server, platform-specific) or a gap
   - **Extra in spec**: endpoints in spec but not in docs — potential typos or outdated APIs. Report each as MINOR for a human to check, never as a reason to delete, move or rename it: a document that omits an endpoint is not evidence that the node lacks it, and a 200 for it through the router outranks any document. On lava-specs #173 a reviewer called TON's GET `/v2` `/shards` dead because toncenter's OpenAPI document lists only `/getShards`, while the node still served it

If no API docs provided, note this as a limitation and flag that API completeness cannot be verified.

### Phase 4: Method-by-method review

For each API method in the spec, verify:

#### 4a. Block parsing
Check `block_parsing` against the API's actual behavior:

| API behavior | Correct parser_func |
|-------------|-------------------|
| No block parameter, static/immutable data | `EMPTY` with `parser_arg: [""]` |
| Implicitly returns latest state | `DEFAULT` with `parser_arg: ["latest"]` |
| Block at specific argument position | `PARSE_BY_ARG` with position index |
| Block in nested object field | `PARSE_CANONICAL` with path |
| Block in dictionary or array | `PARSE_DICTIONARY_OR_ORDERED` |
| Pure computation, no chain state | `EMPTY` with `parser_arg: [""]` |

For REST APIs: most endpoints use DEFAULT. Use EMPTY only for truly static endpoints (genesis, utility/computation endpoints with zero chain state).

#### 4b. Category flags
- `deterministic: true` — only if same result at same block, every time
- `deterministic: false` — for mempool, pending, network stats, node-local data
- `stateful: 1` — transaction submission APIs that modify state
- `hanging_api: true` — APIs that wait for new blocks (often paired with stateful)

`category.local` and `category.subscription` were removed from the spec model — do not add them or flag their absence. WebSocket subscription coverage is determined by SUBSCRIBE/UNSUBSCRIBE parse directives (see Phase 5), not a category flag.

#### 4c. Compute units
Cross-reference with the CU table in the spec guide:

| Category | CU |
|----------|-----|
| Simple reads (no block param) | 10 |
| Block/transaction queries | 20 |
| Transaction submission (stateful) | 10 |
| Complex queries (getLogs, estimateGas) | 60-100 |
| Traces / debug | 100-200 |
| Subscriptions | 1000 |
| Heavy ops (full scan) | 500-5000 |

### Phase 5: Parse directives audit

Verify the collection has the required parse directives:

1. **GET_BLOCKNUM** (required) — must correctly extract the current block/height from the response
2. **GET_BLOCK_BY_NUM** (required) — must correctly extract the block hash from a block-by-number response
3. **GET_EARLIEST_BLOCK** — required if the spec has an `archive` extension
4. **SUBSCRIBE / UNSUBSCRIBE** — required if the chain supports WebSocket subscriptions. These directives (matched on `function_tag` + `api_name`) are the source of truth for subscription support — **including directives inherited from a parent spec**, so a child that imports ETH1 inherits its SUBSCRIBE/UNSUBSCRIBE and needs none of its own. There is no `category.subscription` flag; do not judge subscription coverage by category.

For each directive, verify:
- `function_template` matches the actual API call format
- `result_parsing` fields (`parser_arg`, `parser_func`) match the actual response schema
- `api_name` references an API that exists in the spec

### Phase 6: Verification audit

Check the `verifications` section:
- **chain-id**: `expected_value` must match the actual chain's ID/network magic
- **pruning**: Required if archive extension exists; must reference `GET_EARLIEST_BLOCK`

### Phase 7: Collection inheritance audit

For child specs (testnet specs that import mainnet):

1. Collections defined in the child override the parent's matching collection
2. If the child doesn't need to customize a collection, it should NOT define it (automatic inheritance)
3. Empty `headers: []`, `verifications: []`, `extensions: []` in a child collection OVERRIDES the parent's values — this is a common source of bugs
4. Check the decision matrix in the spec guide section "Step 3.1a"

### Phase 8: Headers audit

For REST APIs, verify:
- Authentication headers (e.g., `project_id`) are passed through with `pass_send`
- Content-type overrides match what each endpoint actually expects
- A blanket content-type override on a collection doesn't break endpoints with different content-type requirements

### Phase 9: Live testing (if credentials provided)

If `$ARGUMENTS[2]` was provided:
1. Test `GET_BLOCKNUM` parse directive against live endpoint
2. Test `GET_BLOCK_BY_NUM` parse directive
3. Test chain-id verification
4. Spot-check 2-3 representative APIs per category

### Phase 10: Error rows audit (the `errors` section)

**Run the router's validator on every review**, whether or not the spec under review has an `errors` section (MAG-5617: every changed spec). A spec with no section of its own still decides what the chains importing it serve, and their sections are checked against that: a parent that stops decoding, or stops serving an interface a child's rows name, fails the child's section. smart-router's `cmd/specvalidate` checks a section against the rules the router itself enforces: the strict schema, row and shape fields, ids, verdict names and their registered classes, the interfaces the spec serves, and imports. lava-specs has no copy of these rules, so build the validator from smart-router's main and record its commit in the report:

```bash
sv=$(mktemp -d)
git clone -q --depth 1 https://github.com/Magma-Devs/smart-router "$sv/sr"
git -C "$sv/sr" rev-parse --short HEAD    # the validator commit, for the report
(cd "$sv/sr" && go build -o "$sv/specvalidate" ./cmd/specvalidate)
"$sv/specvalidate" -json . <spec.json> [more.json ...]
```

- **Run it over the repo root, not one file.** A spec is checked together with its imports, and a spec whose imports weren't read fails `4.1/imports` (`dependency_invalid`). Running the validator on `celestia.json` alone fails that way, because COSMOSSDKFULL lives in another file. Pass `.` first, then each spec under review. For the same index, a path given later replaces an earlier one, so this also works for a candidate that isn't at the repo root.
- **Exit status:** 0 means clean and 1 means findings. 2 is never a pass, and has two causes. A path that doesn't exist stops the run before anything is validated: stderr names it, stdout is empty, so fix the path and run again. A spec file that doesn't decode is named on stderr while the other files are still validated, so their findings print beside it; a spec under review that doesn't decode is CRITICAL, because the router can't load it at all. A file under review that holds no spec the router reads (no `proposal.specs`) is skipped without a word, and the run can still exit 0: check that `jq -r '.proposal.specs[].index' <spec.json>` lists each index under review.
- **Each finding** is `{spec, item, rule, reason, detail}`. Keep the ones whose `spec` is an index in a file under review, or one that imports such an index, directly or through another import: a change to a parent can fail its children.
- **Every kept finding is CRITICAL.** At boot the router runs the same validation, and a chain whose section fails gets the router's own rules instead of its rows, and so do the chains that import it (PRD §5.6, `smartrouter_spec_errors_section_dropped_total`). Report each finding with its `spec`, `item`, `rule` and `detail`, and under **Impact** name the chains that import the failing spec, directly or not: they lose its rows too, including the ones with no section of their own, which the validator's output doesn't list. A `4.1/imports` finding for an import that doesn't exist is worse: the router can't expand those chains, so they don't boot at all.
- **Pre-existing findings:** smart-router's CI runs the same validator over lava-specs main (`lava-specs-chain-families.yml`, smart-router #871) on its own PRs, its main and nightly. It is not a required check and doesn't run when lava-specs merges, so main can carry a finding for up to a day. To check the base, extract it beside the clone, without touching the working tree (it may hold an uncommitted candidate), and run the validator over it. Use the PR's base branch in place of `origin/main` when it is another one:

  ```bash
  mkdir "$sv/base" && git archive origin/main | tar -x -C "$sv/base"
  "$sv/specvalidate" -json "$sv/base"
  ```

  A finding the base shows too is pre-existing, but it stays CRITICAL.
- **When it can't run** (no Go toolchain matching smart-router's `go.mod`, or no network for the clone), say so in the report, under its own heading, as a limitation. Never report the section as validated when the validator didn't run.

The row audit below runs only when the spec or its base carries an `errors` section (smart-router's per-chain error classification, PRD on Magma-Devs/smart-router#661). The base is the same file on the branch the change goes into: `git show origin/main:<file>`, or the PR's base branch when reviewing a PR. A file that isn't there is new, and every row and shape in it is added. Compare the two by `id`, per spec entry (`.proposal.specs[].errors`: `rows`, `shapes`, `write_rows`, `inherit`), and compare the order of `rows` and `shapes` separately: the first one that matches wins, so a reorder is a change.

The validator does not check items 1 to 4 below: whether a source is official and pinned to the node software, whether each matcher has a representative reply, product's approval, or production evidence. Those stay the reviewer's job.

For every row and shape the change adds or edits (a disabling entry, `disabled: true`, carries only `id`, `disabled` and an optional `note`, so items 1 and 2 don't apply to it):

1. **Source.** `source` links the official definition of the code, message or field: the node software's own repository, or the protocol specification it implements (PRD §4.4 allows node-software and protocol-spec origins), pinned to a tag or commit. A provider's or vendor's documentation, wording, code or field is never a source (rulebook R-0.2). A missing, unpinned or vendor source is CRITICAL. So is a matcher that holds a vendor's own code, wording or field, whatever its source (PRD invariant 8).
2. **A reply per matcher.** Every `code`, `contains` and `regex`, every alternative of a regex, every `status`-only row (gRPC, or a bare HTTP 409) and every answer row has a representative reply the node software sends, quoted from the source or from a test or fixture in that repository. A shape's reply shows its `code`, `space` and `message` pointers resolving, and its `when` holding where it has one. Each reply names the node software and the version it came from: the versions checked, which live in the review evidence, not in the row. A matcher, regex alternative or shape with no reply is CRITICAL (PRD §4.4: CI requires one for each).

For every change to the section, removals included:

3. **Write verdicts need product.** These change the chain's write verdicts and need product's approval (Q229, PRD §8.1): a row that adds, changes or drops `write`; deleting, disabling or reordering a row that has `write`; an `inherit` change that drops or restores a parent's rows with `write`; any change to the spec's `write_rows`, deleting the section included. Report each CRITICAL until the change names that approval.
4. **No production evidence in public.** A row's production example and its Lava-Guid belong in the change's private evidence. They never go in the spec, a commit or a PR description: lava-specs is public. Check the spec and, when reviewing a PR, its commits (`git log <base>..HEAD`) and description (`gh pr view <n> --json body`). A production reply or Lava-Guid in any of them is CRITICAL. The report names where it sits, never the value.

## Output

Produce a gap report in markdown with:
- **Severity levels**: CRITICAL, MEDIUM, MINOR for each gap
- **Evidence**: cite specific line numbers from the spec, API docs, and spec guide
- **Impact**: explain what breaks or degrades if the gap is not fixed
- **Cleanup findings**: every removed field reported by the Phase 0 guard, with the JSON path of each occurrence
- **Error-row findings**: every Phase 10 finding, by row or shape `id`, and the base the change was compared against. This includes each `cmd/specvalidate` finding and the smart-router commit the validator was built from, or a statement that the validator did not run.

Save the report to `$ARGUMENTS[3]` when it was given, otherwise to
`docs/<CHAIN_NAME>/SPEC_REVIEW_GAPS.md`. Create the parent directory if needed.

**Why the path is a parameter.** Several reviewers are routinely run in parallel over
one spec (create-spec Phase 9 dispatches three). When they all write the default path
and rename afterwards, the write — not the rename — is the race: the last writer wins
the shared file and the first reviewer's report is gone before any `mv` runs, so a
no-clobber `mv -n` cannot save it. It has already cost a lost report. Writing straight
to a distinct path per reviewer removes the shared resource instead of guarding it
(MAG-3639).

After the report, summarize:
- Total number of endpoints reviewed
- Number of gaps by severity
- Whether the spec is ready for deployment or needs fixes first