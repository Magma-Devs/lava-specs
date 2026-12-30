---
name: create-spec
description: "Use when the user asks to add support for a new blockchain, create or build a Lava chain spec, or onboard a chain to Lava. Also use to UPDATE a chain already in the catalog — add the methods/addons/directives its spec is missing and correct values that drifted — and to open the PR that amends it."
---

# Create Spec — Lava Chain Specification

This skill produces a single JSON file at `<chain>.json` that holds the mainnet spec entry and, when the chain has a public testnet, a testnet entry, under one `proposal.specs[]` array (matching the format of `iota.json`). The testnet entry imports the mainnet entry and overrides only the `chain-id` verification value. A chain with no public testnet ships its mainnet entry alone — 18 chains on `main` do (`canto.json`, `fuel.json`, `moralis.json`, …) — and never a disabled placeholder testnet entry (MAG-3343).

The skill orchestrates a 12-phase pipeline. It does NOT generate documentation, governance proposals, or execute git operations. If the user asks for any of those, stop and confirm scope before continuing.

`build-spec` and `create-lava-spec` are NOT replaced by this skill — they remain on disk untouched.

## Model assignment (per-role)

This skill is cost-optimized as a **hybrid**: the orchestrator (you) is now a thin conductor — it gathers inputs, dispatches subagents, and routes their verdicts, but does NOT synthesize or hold the spec body — so it can run on a cheap tier. The correctness-critical work lives in the `spec-builder` subagent. Every `Agent(...)` template below already includes the `model:` value to copy. Rationale and override paths:

| Role | Phase | `model:` | Why |
|---|---|---|---|
| Orchestrator (routing, gate judgment) | all | *(inherits session)* | Thin conductor — holds pointers + verdicts, not artifacts. Can run on **sonnet** (or **haiku** for cheap runs); the expensive correctness work is isolated in spec-builder |
| **Spec-builder (synthesis + inheritance + write)** | 4–5 | `opus` | The one correctness-critical role — derives params, applies the method-union/CU/parse rules, writes the spec. Run it at the top tier; bump to **opus** even when the session is cheaper |
| **Spec-updater (surgical edits in update mode)** | 1B | `opus` | Same correctness weight as spec-builder — it edits a spec already in production. Top tier |
| Research agents | 3 | `sonnet` | Web search + extraction; token-heavy, so the cheaper tier matters most here |
| Node-source researcher (update mode, drift checks) | 1B | `sonnet` | Reads the release's own registration code; **bump to `opus`** if its method list misses what the probes find |
| Static validators | 6 | `haiku` | Deterministic-leaning, several jq-backed. **Bump `cu-semantic` / `parse-directive` / `methods-coverage` to `sonnet`** if they emit false PASSes on complex chains |
| Reviewers (`/review-spec`) | 9, 11 | `sonnet` | Judgment-heavy safety net; **bump to `opus`** if reviews miss issues on hard chains |
| Fixers | 6, 10 | `sonnet` | Apply a given edit list — needs care but not deep reasoning |
| Smart-router boot + probe | 8, 10b | `sonnet` | Mostly docker/curl execution |

To run the whole skill on one tier, ignore the per-role values and set every dispatch's `model:` the same (or drop it to inherit). The `run_stats` report at Phase 12 prints which model(s) actually ran.

## Context discipline (orchestrator) — read first, applies to every phase

Your (the orchestrator's) context is the single most expensive resource in this skill: it persists across all 12 phases and is re-sent every turn, so anything you pull into it is paid for dozens of times over. A subagent's context, by contrast, dies when it returns. So **keep large/transient artifacts OUT of your context — push the work into subagents and hold only pointers + short verdicts.** Rules:

- **Return contract.** Every subagent you dispatch returns at most a short verdict block + a file path — never pasted file contents or long logs. When you need detail, read the file from disk on demand with a *targeted* read (`jq`, `sed -n 'A,Bp'`, `grep`), never a whole-file slurp. Tell each subagent this explicitly if its prompt doesn't already.
- **A returned subagent is finished. Never wait for one.** Every Agent call in this skill is **foreground**: when control comes back to you, that subagent has already exited and will never write another byte. So if a file it was supposed to produce is not on disk at that moment, **it is not coming** — waiting for it is an infinite wait dressed up as patience. Do NOT arm a `Monitor`, poll with `test -f`, `sleep`, run filler `Bash` calls (`echo waiting`), or emit a "standing by" line for **any** artifact of a subagent that has returned. A missing artifact is a **failure to report**, not a race to wait out. (This has already cost two runs — see the Phase 8 incident, MAG-3810.)
- **Never end your turn while an agent you started is still running.** In CI the end of your turn ends the job, and every agent still running ends with it: the run posts nothing more and reports "truncated". So never set `run_in_background` on an Agent call. The calls of one message still run concurrently, and your turn stays open until all of them return. (On 2026-12-16 two pipeline runs started Phase 9's three reviewers in the background and ended the turn at once: #334 and #336 posted nothing after Phase 8.)
- **The spec body stays on disk.** After Phase 7 writes `<chain>.json`, hold its **path**, not its body. Do NOT `cat`/`Read` the whole file or print line-numbered dumps of it into your context. Inspect specific fields with `jq`; route any step that needs to read/edit the full spec (validation, probe, fix) through a subagent that reads from disk and returns a short result.
- **Never read smart-router source.** Debugging a boot/probe failure by reading the router's routing/parser/validation code is a permanent context leak. That troubleshooting belongs entirely inside the Phase 8 subagent (which reads that source in its disposable context and returns a one-line diagnosis). If a boot fails and you need more, re-dispatch a subagent — do not read router source yourself.
- **Subagents read their own reference guides.** Where a subagent needs a `references/*.md` guide, pass it the guide **path** and let it read it, rather than full-reading the guide into your context to brief it. In particular the `spec-builder` subagent reads all the synthesis guides (`phase2`, `phase3.1–3.4`, `appendix`, `pitfalls`) itself — you no longer read them. Read into your own context only what your own routing decisions genuinely need.
- **Terse, not silent.** Emit one concise status line per phase plus every decision/auto-decision (those feed the PR body and are the user's audit surface) — but skip prose recaps, re-explanations, and "Now I'll… / Let me check…" narration. The full transcript remains for audit; you're cutting output tokens, not transparency.

## Output target

- **Path:** `<chain>.json` (lowercase filename matching the mainnet `index` lowercased — e.g. `iota.json`, `polygon.json`)
- **Structure:** single file, canonical shape `{ "proposal": { "specs": [ … ] } }` — `proposal.specs[]` holds the mainnet entry, plus a testnet entry when the chain has a public testnet; NO `title`, `description`, or `deposit` (all removed from the model)
- **Reference:** `iota.json` is the canonical example

## Full-read enforcement (mandatory)

Each reference file under `references/` ends with a sentinel line of the form `END-OF-<NAME>-SENTINEL`. Before each phase transition you must have observed the sentinel of the file required by that phase.

To read a reference file fully:

1. Run `wc -l <path>` to get the total line count `N`.
2. Read the file in 500-line chunks using the Read tool's `offset` parameter (1, 501, 1001, ...) until you have covered all `N` lines.
3. The final chunk MUST contain the sentinel. If you have not seen it, you have not finished — continue reading from a higher offset.
4. Do NOT begin the next phase until you have observed the sentinel.

## Resumable entry points (CI pipeline only)

When invoked by `spec_pipeline.yml`, the orchestrator prompt may say **"Start at
Phase N"** (N ∈ {8,9,10,11}) with a `PR_NUMBER` and pre-resolved endpoint lists. In
that mode you SKIP Phases 1-7 and reconstruct context from the committed
`<chain>.json` + prior PR comments. Read the full contract before doing anything else:

- `.claude/skills/create-spec/references/phase-entrypoints.md` (observe `END-OF-PHASE-ENTRYPOINTS-SENTINEL`)

The full-read sentinel enforcement below applies only to the reference files for the
phases you will actually run (Phase N..end); you need not observe sentinels for the
skipped earlier phases. A normal interactive run (no "Start at Phase N") is unaffected
and runs Phases 1-12 linearly as documented.

## Phase 1 — Pre-flight

**First action of the run — record the start time** so Phase 12 can report wall-clock elapsed and scope the token tally to this run only:

```bash
date +%s > /tmp/create_spec_run_start.epoch
cat /tmp/create_spec_run_start.epoch
```

Then check whether a spec for the requested **mainnet index** already exists. The file is usually `<index-lowercased>.json`, but ~26% of the catalog uses legacy names (e.g. `ETH1` lives in `ethereum.json`, `APT1` in `aptos.json`, `AVAX` in `avalanche.json`), so locate it by the index it CONTAINS — never assume `<index>.json`:

```bash
# the root spec file (if any) that already defines this mainnet index — call it <SPEC_FILE>:
for f in ./*.json; do jq -e --arg i "<MAINNET_INDEX>" 'any((.proposal.specs // [])[]?; .index==$i)' "$f" >/dev/null 2>&1 && echo "$f"; done
```

- If a file is found (`<SPEC_FILE>`), that chain already exists — ask the user which mode they want, operating on `<SPEC_FILE>`; do not overwrite or edit existing entries without explicit confirmation:
  - **add-testnet** — append ONE new testnet entry that imports the existing mainnet, changing NO existing spec. This is the right choice for the common "add chain X's testnet Y" task (e.g. the MAG-2430 rows). It runs the short **Phase 1A — Add-testnet mode** below and SKIPS Phases 2–7 entirely. Choose this unless the user explicitly wants to regenerate the mainnet — regenerating an existing spec is what silently drifted the mainnet on PR #80.
  - **update** — re-research the chain, ADD everything the spec is missing (methods, collections, addons, directives, verifications) and CORRECT values research proves wrong, changing nothing else. This is the right choice for "X is missing methods" / "bring X up to date" / "refresh X". It runs **Phase 1B — Update mode** below and SKIPS Phases 2 and 4–5 (Phase 3's research fan-out and Phase 6's static gates both still run). Choose this over base/adapt whenever the spec is structurally sound and merely incomplete — regenerating a sound spec to add a method is what drifted the mainnet on PR #80. With **drift checks** on (`drift: true` in CI), it also pins the release each network runs and diffs the spec against that release's own source: methods added or dropped, GET versus POST, inherited methods the chain's node does not serve, and the cost of the router's own block-number calls (phase1b-update.md, "Drift checks").
  - **add-collection** — add one or more `api_collections` (typically a new `api_interface`, e.g. REST alongside an existing jsonrpc) to specs that already exist, changing no spec-level field and no pre-existing collection. This is the right choice for "serve chain X over interface Y too". It runs **Phase 1C — Add-collection mode** below and SKIPS Phases 2–7. Neither of the other existing-file modes can do this: add-testnet's guard rejects it (no index is added, and a pre-existing spec IS modified), and regenerating drops sibling entries — on `btc.json`, whose four entries include BTCT4 and BTCS, a regeneration to the canonical 2-entry shape would delete two live testnets.
  - **base / adapt** — use the existing file as a starting point and regenerate (runs the full Phases 2–7 pipeline). Reach for this only when the spec is structurally wrong — a wrong parent, the wrong interface, a collection layout that cannot be amended.
  - **scratch** — overwrite and regenerate from nothing.
  - **A spec's `errors` section changes only where update mode's plan declares it.** It holds the chain's error rows, shapes and write rows, which smart-router reads (its per-chain error classification design, PRD on Magma-Devs/smart-router#661). Each row carries evidence and approvals no research pass can reproduce: a pinned node-software source, a reply per matcher, product's approval of every write verdict. add-testnet and add-collection keep the section by construction, and their guards fail any change to it. update keeps it too, apart from the rows its change plan declares, each with the node software's pinned source (Phase 1B, B4): it never removes a row, never touches a write verdict, `write_rows` or `inherit`, and never disables a row. base / adapt and scratch re-derive the file, so they must carry each spec's `errors` section over verbatim, keep every spec that carries one, and give a spec they add none. Phase 6's errors-section guard checks it. Phase 3's `error-rows-researcher` proposes rows from the node software's source (MAG-4898 Part 3). Update mode adds them only as declared plan rows, each copied as researched and pinned to a tag or commit. A new chain's spec gets none: its researched rows go to the PR instead, for an update run once the chain's spec is on main.
- If no file matches, this is a new chain — proceed to Phase 2 (the new file will be named `<index-lowercased>.json`).

## Phase 1A — Add-testnet mode (append a testnet to an existing spec)

Run this ONLY when the Phase 1 gate selected **add-testnet**. It appends exactly one testnet entry and is *structurally incapable* of altering the mainnet or any other existing spec. **Do NOT dispatch `spec-builder` and do NOT run Phases 2–7** — those re-synthesise and re-emit the whole file, which WILL drift the existing mainnet (the exact failure of PR #80, whose regeneration silently changed `average_block_time` 200→35 and a parse arg `block_height`→`block_hash`). When A4 passes, jump straight to **Phase 7.5 → 8**, scoped to the new testnet only.

### A1 — Inputs (ask only what's needed)
- **Target spec file** `<SPEC_FILE>` — the file resolved in Phase 1 by the mainnet index it contains (a legacy name like `ethereum.json` is normal; do NOT assume `<index>.json`). Every A3/A4 command below operates on `<SPEC_FILE>`.
- **Existing mainnet index** — MUST already be a spec in `<SPEC_FILE>`. Verify: `jq -r '.proposal.specs[].index' <SPEC_FILE>`. This is the index the testnet will `imports`. If it is NOT present, this is not an add-testnet case — STOP and route to the normal pipeline.
- **New testnet index** (uppercase) + human-readable **testnet name**.
- **Testnet RPC endpoint(s)**. If the user doesn't supply them, dispatch the `endpoint-discovery` agent scoped to the testnet only.

### A2 — Research the testnet params ONLY (no mainnet re-research)
Resolve, for the testnet, in ONE scoped step (do NOT fan out the 5-agent Phase-3 swarm):
- **chain-id** — live-fetch from a testnet endpoint (EVM `eth_chainId`; Cosmos `/status`; Aptos `/` field `chain_id`; etc.). This is the one value the testnet overrides and it MUST be live-confirmed.
- **average_block_time** — empirical, measured on the testnet (sample blocks over a fixed window). Derive `blocks_in_finalization_proof`, `allowed_block_lag_for_qos_sync`, and `block_distance_for_finalized_data` from it using the Phase-4 formulas in `references/phase2-network-params.md`.

### A3 — Build the lean testnet block, then append it surgically
The testnet entry is thin: it imports the mainnet and defines NO apis of its own. Use the canonical lean shape (identical key set to `FLARET`/`SEP1` on `main` — NONE of the 15 removed fields):

```json
{
  "index": "<TESTNET_INDEX>",
  "name": "<Testnet Name>",
  "enabled": true,
  "imports": ["<MAINNET_INDEX>"],
  "block_distance_for_finalized_data": <derived>,
  "blocks_in_finalization_proof": <derived>,
  "average_block_time": <empirical ms>,
  "allowed_block_lag_for_qos_sync": <derived>,
  "api_collections": [
    {
      "enabled": true,
      "collection_data": { "api_interface": "<same as mainnet's main collection>", "internal_path": "", "type": "<POST|GET>", "add_on": "" },
      "apis": [], "headers": [], "inheritance_apis": [], "parse_directives": [],
      "verifications": [ { "name": "chain-id", "values": [ { "expected_value": "<live testnet chain-id>" } ] } ],
      "extensions": []
    }
  ]
}
```

Write that block to `/tmp/<chain>_testnet_block.json`, then append it with a **single surgical jq write** — never re-emit the file body:

```bash
IND=$(sed -n 2p <SPEC_FILE> | awk '{ match($0, /^ */); print RLENGTH }')   # the file's own indent: 2 or 4
# the ending keeps the file's last byte, a newline or none, and runs only when jq wrote the new file
jq --indent "$IND" --slurpfile t /tmp/<chain>_testnet_block.json \
   '.proposal.specs += $t' <SPEC_FILE> > <SPEC_FILE>.new \
  && if [ -z "$(tail -c1 <SPEC_FILE>)" ]; then mv <SPEC_FILE>.new <SPEC_FILE>; \
     else printf '%s' "$(cat <SPEC_FILE>.new)" > <SPEC_FILE> && rm -f <SPEC_FILE>.new; fi
```

### A4 — Gate: BOTH guards must pass before you continue
```bash
jq empty <SPEC_FILE>                                                          # valid JSON
bash .claude/skills/create-spec/scripts/check_unused_fields.sh <SPEC_FILE>    # lean-format (field-name level)
# base = the file as it exists on main (fallback to committed HEAD locally):
git show origin/main:<SPEC_FILE> > /tmp/base_spec.json 2>/dev/null || git show HEAD:<SPEC_FILE> > /tmp/base_spec.json
bash .claude/skills/create-spec/scripts/check_preservation.sh /tmp/base_spec.json <SPEC_FILE> <TESTNET_INDEX>
```
`check_preservation.sh` is what makes mainnet drift impossible: it FAILS unless the ONLY change is the added `<TESTNET_INDEX>` and every pre-existing spec is canonical-identical to the base (`check_unused_fields.sh` only sees removed field *names* — it is blind to a mainnet whose values drifted). If EITHER guard fails, STOP and fix the testnet block; do NOT proceed with a modified file.

### A5 — Test the testnet only, then hand off
Proceed to **Phase 7.5 → 8** with **testnet endpoints only** (leave the mainnet endpoint list blank) so the smart-router boot/probe (Phase 8) and the Phase 9/11 reviews exercise ONLY the new testnet — the mainnet is byte-for-byte unchanged and needs no re-probe. In the PR body's machine-readable `<!-- ENDPOINTS -->` block, fill `testnet:` and leave `mainnet:` blank. Record the `TESTNET_VERIFY:` verdict as usual (a wrong testnet chain-id is a CRITICAL defect). Skip Phase 10's mainnet-oriented fixes unless a testnet defect is found.

## Phase 1B — Update mode (amend an existing spec)

Run this ONLY when the Phase 1 gate selected **update**. It re-researches the chain, diffs the findings against the committed spec, adds what is missing, and corrects what research proves wrong — while a mechanical guard makes every other change impossible.

**Read the contract fully before doing anything else** (full-read, observe `END-OF-PHASE1B-UPDATE-SENTINEL`):

- `.claude/skills/create-spec/references/phase1b-update.md`

The shape of the mode, in brief — the reference file is authoritative:

- **B1** Resolve `<SPEC_FILE>` (already done in Phase 1) and snapshot the committed file to `/tmp/<chain>_base.json`. Refuse to continue if the working tree already has uncommitted edits to it.
- **B1c** Check that the chain still produces blocks. Read the newest mainnet block's time on two endpoints. If both are older than the larger of 1 hour and 20 × `average_block_time`, STOP: write `/tmp/chain_halted.txt`, and do no research and no edit. A human decides the spec's fate.
- **B2** Run **Phase 3 exactly as written** — the same six research agents. Do NOT tell them what the spec already contains: a researcher shown the current method list confirms it instead of enumerating the chain. The diff is mechanical and comes afterwards. The two exceptions are in the reference: the scout gets the spec's imports, and the error-rows researcher gets the spec file, to check the rows it already has.
- **Drift checks** (`drift: true` only): D1 adds `node-source-researcher` to B2's batch, D2 diffs its release-pinned method list with `compare_spec_methods.sh --drift` at B3, D3 measures the router's own block-number calls, and D4 adds two PR sections. The reference's "Drift checks" section is authoritative.
- **B3** Diff: `scripts/compare_spec_methods.sh <SPEC_FILE> /tmp/<chain>_methods.txt` for methods (MISSING = the additions; own-index EXTRA = report-only), plus the structural jq scans in the reference for collections, addons, the archive/pruning/GET_EARLIEST_BLOCK triplet and hanging-api timeouts.
- **B4** Triage every intended change into `/tmp/update_plan.tsv` — `ACTION<TAB>TARGET<TAB>FIELD<TAB>NOTE<TAB>EVIDENCE`. Additions are open-ended; **corrections are limited to the field table in the reference**, and each needs a source. Removals and renames are not expressible.
- **B5** Dispatch ONE `spec-updater` subagent (`general-purpose`, `model: "opus"`, no isolation) after reading `references/agents/spec-updater.md` fully (observe `END-OF-SPEC-UPDATER-SENTINEL`). It performs surgical `jq` writes only and returns a per-row ledger. Hold the path, never the spec body.
- **B6** Run **Phase 6's nine static gates** against the updated file exactly as written — they are what catches a badly-shaped new method (CU out of band, a missing parse directive, a broken schema). Their fixer edits pre-existing entries like any other change, so **append every fix it makes to the plan, with its evidence**, before the guard runs. Findings the gates raise against entries this run did not touch are pre-existing: fix them under a plan row, or report them — either is fine, silently leaving them is also fine, but do not let them fail the run.
- **B6b** Then gate on all of: `jq empty`, `check_unused_fields.sh`, **`check_update_diff.sh <base> <SPEC_FILE> <plan>`**, and `check_internal_paths.sh` when the spec sets `internal_path`. The third is the one that matters — it fails unless every difference between base and candidate is declared in the plan AND every declared change landed. Deletion fails unconditionally and cannot be declared.
- **B7** Hand off to **Phase 7.5 → 8 → 9 → 10 → 10b → 11 → 12**, probing added/modified methods first, and **re-running the B6b guard after Phase 10** — any fix that pass applies is itself a change to a pre-existing entry and must be appended to the plan with its evidence.

Update mode's PR amends a file others depend on. Write `pr_body.md` from the template in the reference — it leads with the added/corrected/reported tables, not prose. In CI (`create_spec.yml` with `mode: update`) stop there; the workflow commits and opens the PR. Interactively, print the git commands for the user (the skill still runs no git itself) and tell them the PR will start the billed spec pipeline.
## Phase 1C — Add-collection mode (add api_collections to existing specs)

Run this ONLY when the Phase 1 gate selected **add-collection**. It adds collections and is *structurally incapable* of altering any spec-level field or any pre-existing collection. **Do NOT dispatch `spec-builder` and do NOT run Phases 2–7** — those re-synthesise and re-emit the whole file, which is how PR #80 silently drifted `average_block_time` 200→35 and a parse arg `block_height`→`block_hash`. When C4 passes, jump straight to **Phase 7.5 → 8**.

### C1 — Inputs
- **Target spec file** `<SPEC_FILE>` — resolved in Phase 1 by the index it CONTAINS, never assumed to be `<index>.json` (~26% of the catalog uses a legacy name).
- **Target indexes** — which spec entries gain collections. Usually the mainnet plus whichever testnets need their own identity override; the rest inherit.
- **New interface** and its endpoint(s). If the upstream needs a credential, it belongs in the provider's node-url config (`auth-config.auth-headers`), never in the spec.

### C2 — Research the new surface only
Resolve the api list, parse directives and verifications for the new collections ONLY. Do not re-research anything the file already has. Read `references/phase3.3-api-collections.md` (collection shape, REST pattern rules) and `references/phase3.4-parse-directives-and-extensions.md`.

Two rules that only bite on a second interface:
- **Parse directives live in the collection whose upstream can answer them**, and the tracker polls that collection's node-url. A new interface needs its OWN `GET_BLOCKNUM` / `GET_BLOCK_BY_NUM` — it does not inherit the other interface's.
- **`add_on` is part of the collection key.** Putting the new collection behind an add-on means a provider that does not declare it serves the interface with no height tracking at all. Use `add_on: ""` unless the surface really is opt-in.

### C3 — Append surgically, never re-emit
Write each new collection to its own file, then append with a single `jq` write per target index:

```bash
IND=$(sed -n 2p <SPEC_FILE> | awk '{ match($0, /^ */); print RLENGTH }')   # the file's own indent: 2 or 4
# the ending keeps the file's last byte, a newline or none, and runs only when jq wrote the new file
jq --indent "$IND" --slurpfile c /tmp/<chain>_new_collections.json \
   '.proposal.specs |= map(if .index == "<INDEX>" then .api_collections += $c[0] else . end)' \
   <SPEC_FILE> > <SPEC_FILE>.new \
  && if [ -z "$(tail -c1 <SPEC_FILE>)" ]; then mv <SPEC_FILE>.new <SPEC_FILE>; \
     else printf '%s' "$(cat <SPEC_FILE>.new)" > <SPEC_FILE> && rm -f <SPEC_FILE>.new; fi
```

Do NOT round-trip the file through a formatter. A whole-file rewrite re-indents lines you did not touch, which turns a purely additive diff into one a reviewer has to audit.

### C4 — Guards (both must pass before you finish)

```bash
git show HEAD:<SPEC_FILE> > /tmp/base_spec.json
bash .claude/skills/create-spec/scripts/check_collection_addition.sh \
     /tmp/base_spec.json <SPEC_FILE> "<INDEX>[,<INDEX>...]"
bash .claude/skills/create-spec/scripts/check_unused_fields.sh <SPEC_FILE>
bash .claude/skills/create-spec/scripts/check_internal_paths.sh <SPEC_FILE>   # REST especially
```

`check_collection_addition.sh` is what makes drift impossible here, and it is a different shape from `check_preservation.sh` — neither substitutes for the other. It FAILS unless the only change is added collections: no spec entry added or removed, every spec-level field canonical-identical, every pre-existing collection canonical-identical, envelope unchanged. It also fails a no-op, because "nothing was added" means the mode was invoked by mistake. If any guard fails, STOP and fix the block; do NOT proceed with a modified file.

### C5 — Test the new interface, then hand off
Proceed to **Phase 7.5 → 8** with endpoints for the NEW interface. Pass it as `<INTERFACE>` and the chain's pre-existing interfaces as `<EXTRA_INTERFACES>` so the boot exercises both — a spec that now serves two interfaces and is probed on one is exactly the blind spot MAG-3639 describes. The pre-existing collections are byte-for-byte unchanged, so a regression there would be a router finding, not a spec change.

## Phase 2 — Gather inputs

Ask the user only for what they alone can decide. Do not guess defaults:

- **Chain name** (e.g., "Iota")
- **Mainnet spec index** (uppercase, 3–10 chars, e.g., `IOTA`)
- **Testnet spec index** (uppercase, e.g., `IOTAT` or `IOTAS`) — only when the chain has a public testnet. None means the spec ships its mainnet entry alone.
- **Docs URL** (optional — Phase 3 will pick one and report if missing)
- **Public RPC URLs** (optional — Phase 3 will pick 2-3 each for mainnet and testnet if missing)
- **Inheritance hint** (optional — e.g., "EVM-compatible, imports ETH1")

If the user is vague ("add Polygon"), ask. Don't proceed until you have at minimum the chain name and the mainnet index, and know whether the chain has a public testnet (and its index, if it does).

**No public testnet → mainnet only.** Emit the testnet entry only when a testnet index was given AND a public testnet RPC answers the live chain-id probe. That probe is Phase 4's **testnet decision**, which runs before spec-builder writes the file: once it is written, no later phase adds or removes an entry. If no testnet index was given, or no public testnet answers, the file holds the mainnet entry alone: do not emit a disabled placeholder (`enabled: false`) testnet entry "because the envelope needs one" — it doesn't. A placeholder has to be deleted by hand after the PR opens, and the body that described it is then wrong (#123, #124). Say so in the PR body: the `Testnet index` row reads `none (<why>)`, which `check_spec_indexes.sh` checks against the file. A testnet index that was given and ships no entry is never a quiet `none`: the testnet decision makes it a decision for a human.

## Phase 3 — Parallel research (6 foreground Agent calls)

Before dispatching, read `references/phase1-research.md` end-to-end (full-read, observe `END-OF-PHASE1-SENTINEL`). It contains the blockchain-analysis framework, third-party-API decision tree, index-naming conventions, and API-discovery patterns that inform how to brief the research agents. Subagents will not read this file themselves — you (the orchestrator) extract the relevant context from it and weave it into each agent prompt's `{chain_name}`, `{docs_url}`, etc. substitutions.

Dispatch six research agents in parallel via a SINGLE message with six Agent tool calls. Each uses `subagent_type: general-purpose`. Dispatch them in the **foreground** (do NOT set `run_in_background`) — the six calls still run concurrently, but the tool-use keeps your turn open until all six return.

**CI foreground rule (mandatory).** In the unattended CI runner there is no interactive event loop: ending a turn with background agents still pending terminates the job and can report success with no spec produced. **Never set `run_in_background`, never call `ScheduleWakeup`, and never end your turn while subagents are still running.** When you have nothing to do but wait, you are waiting, not done.

**Red flag:** "Background agents plus `ScheduleWakeup` saves budget" is wrong for this skill. It loses the unattended run. Use foreground Agent calls and wait for their returns.

Read the six agent prompt files first (full-read with sentinel verification, where applicable):

- `.claude/skills/create-spec/references/agents/api-docs-researcher.md`
- `.claude/skills/create-spec/references/agents/chain-metadata-researcher.md` (observe `END-OF-AGENT-CHAIN-METADATA-SENTINEL`)
- `.claude/skills/create-spec/references/agents/upstream-spec-scout.md`
- `.claude/skills/create-spec/references/agents/plugin-researcher.md`
- `.claude/skills/create-spec/references/agents/archive-researcher.md` (observe `END-OF-ARCHIVE-RESEARCHER-SENTINEL`)
- `.claude/skills/create-spec/references/agents/error-rows-researcher.md` (observe `END-OF-ERROR-ROWS-RESEARCHER-SENTINEL`)

Substitute placeholders (`{chain_name}`, `{chain_index_lower}`, `{docs_url}`, `{mainnet_indices_or_known_parents}`, `{public_repo_path}`) with the values gathered in Phase 2 plus any heuristics. `{chain_index_lower}` is the mainnet index lowercased (e.g., `iota` for `IOTA`); it is passed to BOTH `api-docs-researcher` (which names `/tmp/<chain_index_lower>_methods.txt`) AND `upstream-spec-scout` (which names `/tmp/<chain_index_lower>_directives.txt` when a template is found). `{public_repo_path}` is empty unless the user has resolved a lava-specs clone. `{mainnet_rpc_url}` and `{testnet_rpc_url}` are the primary live RPC URLs gathered in Phase 2; pass them to `archive-researcher` for its Layer 2 live probe (empty string if a network has no public RPC). `{chain_family}` and `{api_interface}` are also gathered in Phase 2; pass them to `archive-researcher` so it picks the correct per-family probe recipe.

Dispatch all six in a single message:

```
Agent(description: "Research api-docs for {chain}", subagent_type: "general-purpose", model: "sonnet", prompt: <api-docs-researcher.md with placeholders substituted>)
Agent(description: "Research chain metadata for {chain}", subagent_type: "general-purpose", model: "sonnet", prompt: <chain-metadata-researcher.md with placeholders substituted>)
Agent(description: "Find upstream parent spec for {chain}", subagent_type: "general-purpose", model: "sonnet", prompt: <upstream-spec-scout.md with placeholders substituted>)
Agent(description: "Detect plugins/extensions for {chain}", subagent_type: "general-purpose", model: "sonnet", prompt: <plugin-researcher.md with placeholders substituted>)
Agent(description: "Research archive/prune for {chain}", subagent_type: "general-purpose", model: "sonnet", prompt: <archive-researcher.md with placeholders substituted>)
Agent(description: "Research error rows for {chain}", subagent_type: "general-purpose", model: "sonnet", prompt: <error-rows-researcher.md with placeholders substituted>)
```

The error-rows researcher's placeholders:
- `<SPEC_FILE>` is the root spec file that holds the mainnet index, or `none` for a new chain.
- `<interfaces>` is the api interfaces the chain serves, its imports' included. For a new chain, take them from Phase 2's `{api_interface}` and the interfaces of `{mainnet_indices_or_known_parents}`: the scout runs alongside, so its parent isn't known yet.
- `<imports>` is the mainnet entry's `imports` (or the inheritance hint), or `none`.
- `<requested>` is an error-row change the run's input names, or `none`.

It returns a short block between `=== ERROR ROWS RESEARCHER ===` and `END-OF-ERROR-ROWS-RESEARCHER-SENTINEL`, and writes `/tmp/<chain_index_lower>_error_rows.json` and `.md`. Hold the paths, not the files.
- **A new chain, or a regeneration (base / adapt / scratch):** spec-builder never reads them. The rows go to the PR (Phase 7).
- **Update mode:** B3 and B4 turn them into plan rows (`references/phase1b-update.md`).
- **A missing return block or file:** re-dispatch the researcher once. If it fails again, the run continues without error rows, and the PR says so.

When all six agents return (the foreground dispatch blocks your turn until they do), collect their reports and **write a consolidated research brief to `/tmp/<chain_index_lower>_research_brief.md`** — this is the file the Phase 4 `spec-builder` subagent reads, so it must be self-contained. From the four reports synthesis uses (every one but the archive and error-rows researchers'), distill what synthesis needs: the method union with per-method source tags (researcher / scout / both), network params (including the resolved `average_block_time`), inheritance/template hints, and the plugin/addon list. Do NOT retain all six full reports in your own context — the brief on disk plus the `/tmp/<chain_index_lower>_methods.txt` and `_directives.txt` files are the handoff. (The archive report is the one exception — it must still be printed verbatim per the requirement immediately below, and its resolved decisions are passed to spec-builder as explicit inputs.)

**Before proceeding to Phase 4, print the archive-researcher's full report to the user verbatim — copy the entire block between `=== ARCHIVE RESEARCHER ===` and `END-OF-ARCHIVE-RESEARCHER-SENTINEL` into your response. Do NOT paraphrase, summarize, or condense any section.**

**If the archive-researcher's report is missing the `=== ARCHIVE RESEARCHER ===` start marker, missing the `END-OF-ARCHIVE-RESEARCHER-SENTINEL` end marker, or has no `SUMMARY: status:` line**, re-dispatch the archive-researcher with explicit instructions to emit the full output template (Sources, Doc-mined defaults, Live probe results, Recommendation, Conflicts, and SUMMARY) before returning. Do not proceed to Phase 4 with a malformed report.

**On `status: NEEDS_HUMAN_DECISION`**: STOP. Quote the `## Conflicts` section and any Recommendation rows marked `chain-discretion` from the report you just printed, and ask the user to make a call on each — specifically: (a) include or omit the `archive` extension on mainnet, (b) include or omit on testnet, (c) the `rule.block` value if mainnet uses archive, (d) the `pruning` verification `expected_value` (a base-10 integer such as `"1"`, or omit it with `latest_distance` set; never `*`). Record their decisions and use them as Phase-3 inputs when proceeding to Phase 4.

**On `status: OK`**: keep the `## Recommendation` block in working memory and consult it when constructing the spec in Phase 4 — specifically, it determines (a) whether the spec's mainnet entry includes an `archive` extension on the primary api_collection, (b) whether the testnet entry does, (c) the `rule.block` integer value on any archive extension, and (d) the `pruning` verification's archive-tier `expected_value` — the value on the `extension: "archive"` entry (e.g. `values[1]`, NOT `values[0]`, which holds `latest_distance`); a base-10 integer for non-EVM (commonly `"1"`, archive from block 1; never `"*"` — the router parses it as an integer and would exclude the archive provider at boot), or `"0x0"` for the EVM gold (see ETH1); alternatively omit `expected_value` and rely on `latest_distance`.

Then proceed to Phase 4.

If the upstream-spec-scout agent reports that no lava-specs clone was resolved, treat its output as empty (no parent-spec hints) and continue.

**Verify the scout's method-list file exists.** The api-docs-researcher is required to write `/tmp/<chain_index_lower>_methods.txt` (one method per line, no commentary) — this file is what downstream `/review-spec` reviewers diff against the spec via `compare_spec_methods.sh`. Confirm it before proceeding:

```bash
wc -l /tmp/<chain_index_lower>_methods.txt
```

The line count must match the unique-method count in the researcher's structured report. If the file is missing, partial, or has only a few lines despite the report claiming dozens of methods, re-dispatch the api-docs-researcher with explicit instructions to write the file before returning.

## Phase 4 — Synthesis (delegated to spec-builder subagent)

Synthesis — deriving network params, applying the method-union + CU + `block_parsing` rules, the refuse-to-write gate, the inheritance audit, and writing `<chain>.json` — is delegated to the `spec-builder` subagent so the reference guides and the spec body never enter your context. You do four things: resolve the block-time tie-breaker, make the testnet decision, dispatch spec-builder, and surface what it returns.

**Block-time tie-breaker (resolve BEFORE dispatch).** Determine `average_block_time` by this priority and pass the single resolved value to spec-builder:

1. **Single canonical docs value** → USE IT unless empirical disagrees by >20% (drift ≤20% is RPC jitter; e.g. empirical 3800ms vs docs 4000ms → lock 4000).
2. **Docs range** → lower bound OR empirical, whichever is lower. Never round up — it cascades into `blocks_in_finalization_proof` and `allowed_block_lag_for_qos_sync`.
3. **Docs silent** → empirical median.
4. **>20% disagreement** → ask the user which to trust; in unattended/CI runs, default to the docs value and record the conflict.

**Testnet decision (resolve BEFORE dispatch).** spec-builder writes a testnet entry exactly when you pass it a `<TESTNET_INDEX>`, and after it writes the file no phase adds or removes an entry (the Phase 10 fixer may not). So the live chain-id probe that decides the entry runs here, before the file exists:

1. **No testnet index was given** → pass none. The file ships the mainnet entry alone, and the body's `Testnet index` row reads `none (no testnet index given)`.
2. **A testnet index was given** → probe the testnet's chain-id (the Phase 6 command, pointed at the testnet) on every testnet RPC URL you have: the Phase 2 inputs (in CI, the run's additional data) first, then any Phase 3 research found. A 429, a 5xx, a timeout or a connection error is not an answer: retry that URL twice more, a few seconds apart, before moving on.
   - **A URL answers** → pass `<TESTNET_INDEX>` and the value it returned as `<testnet_chain_id>`, with that URL as the testnet RPC URL. The file ships the testnet entry.
   - **None answers** → do not pass `<TESTNET_INDEX>`: the file ships the mainnet entry alone, never a placeholder. But a probe error is never evidence that a chain has no public testnet (the same rule as the Phase 5 disable rule), and the index was asked for. So the drop goes to a human. In an interactive run, STOP and ask for a working testnet RPC URL or for confirmation to ship mainnet only. In an unattended run, ship mainnet only and record it as the **first** auto-decision, prefixed `BLOCKING —`. It names the requested index and each URL tried with what it returned. It also says which case this is: the chain's docs say it has no public testnet (cite the URL), or the testnet was only unreachable. The body's `Testnet index` row reads `none (<index> requested; <why>)`. A reviewer settles it before merge: accept mainnet only, or add the testnet later in add-testnet mode with a URL that answers.

**Read the subagent prompt fully** before dispatch:
- `.claude/skills/create-spec/references/agents/spec-builder.md` (observe `END-OF-SPEC-BUILDER-SENTINEL`)

**Dispatch ONE Agent subagent** with `subagent_type: general-purpose`, `model: "opus"` (the one correctness-critical role), no `isolation`. Pass: chain name + mainnet index; the testnet index and `<testnet_chain_id>` only when the testnet decision above found a testnet that answered; the research-brief path (`/tmp/<chain_index_lower>_research_brief.md` from Phase 3); the `/tmp/<chain_index_lower>_methods.txt` + `_directives.txt` paths; the resolved `average_block_time` ms value; the archive decisions resolved in Phase 3 (include/omit mainnet, include/omit testnet, `rule.block`, pruning `expected_value`); the mainnet/testnet RPC URLs; and `chain_family` + `api_interface`.

```
Agent(description: "Synthesize + write spec for <chain>",
      subagent_type: "general-purpose",
      model: "opus",
      prompt: <spec-builder.md with placeholders substituted>)
```

When it returns, it gives a compact summary: the calc table, the pre-write counts, the omission ledger, the watch-list, the inheritance-disable ledger, the path, and `jq: valid`. **Print the calc table and the pre-write summary + omission ledger to the user** (audit surface). Read `<chain>.json` only with targeted `jq` if you need to verify a specific field — never slurp the whole file. If it returns `SPEC: BLOCKED`, surface the reason and STOP.

## Phase 5 — Inheritance audit (folded into spec-builder)

The inheritance audit — parent-vs-chain ghost diff, the positive-evidence disable rule, the justification ledger, and chain-specific additions — is performed by the `spec-builder` subagent as Step 5 of Phase 4. There is nothing to run here separately: confirm the returned `inheritance:` line (`no imports` / `disabled: …` / `all retained`) is consistent with the chain's `imports` array, and carry any watch-list methods into Phase 8 and the Phase 10 fix list.

**Disabled-API Justifications ledger (durable audit trail — a PR comment, not a file).** `spec-builder` returns its inheritance-disable rows to you (the orchestrator) — one positive-evidence row per `enabled: false` entry: `| name | evidence-type (docs-explicit / client-source) | source URL | one-line quote |`. Record these as a **PR comment titled "Disabled-API Justifications"** (create it, or update it if one already exists this run). Do **NOT** write them to a file under `docs/`: `docs/` is gitignored ("transient run outputs, never committed"), so a file there never persists to the branch and a later fresh-runner review would spuriously re-flag every disable as a missing justification — recording the ledger as a PR comment is what makes it durable. In an interactive run (no PR yet), print the ledger to the user instead — it is an audit surface that feeds the PR body when the PR is opened. The Phase-10 fixer appends any new disables to the same ledger, and Phase 11 verifies every `enabled: false` API against it.

## Phase 6 — Static validation gates (parallel dispatch + single-pass fixer)

This phase runs 9 deterministic static-check gates in parallel and, on any failure, dispatches a single fixer subagent to apply edits before proceeding to Phase 7. Phase 9's parallel reviewers + Phase 11's final reviewer catch any residual issues from the fixer.

### Pre-flight checklist (informational; the gates below are authoritative)

Walk this checklist to confirm the orchestrator's working state. All six now surface as gate failures below; walk them anyway to confirm the orchestrator agrees with what the gates will say:

- `index` is uppercase, unique, matches the chain
- `name`, `enabled` present at top level of each spec entry (no `min_stake_provider`/`shares` — the governance fields were removed from the model)
- `chain-id` `expected_value` obtained from a **live curl** against the mainnet RPC (not converted from a docs decimal)
- Testnet entry's `chain-id` `expected_value` obtained from a live curl against the testnet RPC (when a testnet entry ships; with no public testnet there is no testnet entry to check)
- Every API with `category.hanging_api: true` has an explicit `timeout_ms`, that `timeout_ms` is at least `max(1s, compute_units × 100ms)`, and no `SUBSCRIBE`-tagged API sets `hanging_api` at all (all three are now enforced by `check_hanging_api.sh` inside the `method-schema` gate — see TESTING.md §9 for why the router makes each one a defect)
- `category.stateful` is set only on broadcast / state-modifying methods, and every method that *does* broadcast has it (`check_stateful.sh` inside the `method-schema` gate enforces both directions against a curated list, and reports cross-spec disagreement as advisory INFO — read those INFO rows, they are not failures but they are usually right)

For the chain-id curl step, run this for mainnet, and for the testnet when one ships (the Phase 4 testnet decision already probed it; the testnet entry's value must be the one that probe returned):

```bash
curl -s -X POST -H "Content-Type: application/json" \
  --data '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}' \
  <mainnet_rpc_url>
# For non-EVM chains, use the chain's equivalent (e.g., iota_getChainIdentifier).
```

Capture the returned hex value VERBATIM into the spec's `verifications[].values[0].expected_value`. Show the response to the user.

### Archive ↔ pruning ↔ GET_EARLIEST_BLOCK triplet (inline pre-flight)

For each spec entry: `archive` extension, `pruning` verification, and `GET_EARLIEST_BLOCK` parse_directive are an indivisible triplet — all present or all absent. The canonical structure of each lives in `references/phase3.4-parse-directives-and-extensions.md`.

```bash
CAND=<chain>.json
jq '.proposal.specs[] | {
  index,
  archive_ext:        ([.api_collections[].extensions[]?.name] | contains(["archive"])),
  pruning_ver:        ([.api_collections[].verifications[]?.name] | contains(["pruning"])),
  earliest_directive: ([.api_collections[].parse_directives[]?.function_tag] | contains(["GET_EARLIEST_BLOCK"]))
}' "$CAND"
```

For each entry, the three booleans must be all `true` or all `false`. Any mixed row → STOP, fix by reading `references/phase3.4-...md` and adding the missing element(s).

### Parallel static gates dispatch

Read each validator agent prompt fully (full-read with sentinel verification) before dispatch:

- `.claude/skills/create-spec/references/agents/methods-coverage-validator.md` (observe `END-OF-METHODS-COVERAGE-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/parse-directive-validator.md` (observe `END-OF-PARSE-DIRECTIVE-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/chain-metadata-validator.md` (observe `END-OF-CHAIN-METADATA-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/verifications-validator.md` (observe `END-OF-VERIFICATIONS-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/extensions-validator.md` (observe `END-OF-EXTENSIONS-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/cu-semantic-validator.md` (observe `END-OF-CU-SEMANTIC-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/pruning-validator.md` (observe `END-OF-PRUNING-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/enabled-validator.md` (observe `END-OF-ENABLED-VALIDATOR-SENTINEL`)
- `.claude/skills/create-spec/references/agents/method-schema-validator.md` (observe `END-OF-METHOD-SCHEMA-VALIDATOR-SENTINEL`)

Gather inputs:
- `<spec_path>` — `<chain>.json`
- `<base_spec_path>` — in update, add-testnet and add-collection mode, the same file as it is on main: `git show origin/main:<chain>.json > /tmp/spec_<chain>_base.json` (fallback `git show HEAD:<chain>.json` locally), and pass that path. For a new chain, leave it empty. `check_hanging_api.sh` and `check_stateful.sh` use it to report rows the established spec already fails as pre-existing INFO, so an update is never failed, or sent to the fixer, over methods it did not touch.
- `<chain>` — lowercased chain name (filename stem)
- `<INDEX>` — spec index UPPERCASE
- `<api_interface>` — from the spec's primary `api_collections[].collection_data.api_interface`
- `<chain_family>` — from `upstream-spec-scout`'s ecosystem classification (`evm`, `solana`, `cosmos`, or other)
- `<mainnet_rpc_url>` — public mainnet RPC URL (empty if none; parse-directive Layer 3 will skip)
- `<has_archive>` — `true` if any collection has an `archive` extension, else `false`
- `<has_websocket>` — `true` if the chain has SUBSCRIBE/UNSUBSCRIBE directives, else `false`
- `<methods_file>` — `/tmp/<chain_index_lower>_methods.txt`
- `<retention_blocks>` — integer block count from archive-researcher's `retention_blocks` output, or the literal `unknown`. Passed to `pruning-validator`.
- `<research_unsupported>` — distilled list of methods research explicitly flagged unsupported/deprecated/`-32601` (from api-docs-researcher / plugin-researcher reports). May be empty. Passed to `enabled-validator`.

**Dispatch all 9 in a single message, each with `subagent_type: general-purpose`, in the foreground (do NOT set `run_in_background`), NO `isolation`.** Validators run on `haiku` by default (deterministic-leaning, several jq-backed); the three semantic gates — `cu-semantic`, `parse-directive`, `methods-coverage` — are marked `sonnet` because they involve judgment. Downgrade those three to `haiku` for max savings, or upgrade the rest to `sonnet` if Phase 6 lets defects through:

```
Agent(description: "Gate: methods coverage", subagent_type: "general-purpose", model: "sonnet", prompt: <methods-coverage-validator.md with placeholders substituted>)
Agent(description: "Gate: parse directives", subagent_type: "general-purpose", model: "sonnet", prompt: <parse-directive-validator.md with placeholders substituted>)
Agent(description: "Gate: chain metadata", subagent_type: "general-purpose", model: "haiku", prompt: <chain-metadata-validator.md with placeholders substituted>)
Agent(description: "Gate: verifications", subagent_type: "general-purpose", model: "haiku", prompt: <verifications-validator.md with placeholders substituted>)
Agent(description: "Gate: extensions", subagent_type: "general-purpose", model: "haiku", prompt: <extensions-validator.md with placeholders substituted>)
Agent(description: "Gate: cu semantic", subagent_type: "general-purpose", model: "sonnet", prompt: <cu-semantic-validator.md with placeholders substituted>)
Agent(description: "Gate: pruning", subagent_type: "general-purpose", model: "haiku", prompt: <pruning-validator.md with placeholders substituted>)
Agent(description: "Gate: enabled", subagent_type: "general-purpose", model: "haiku", prompt: <enabled-validator.md with placeholders substituted>)
Agent(description: "Gate: method schema", subagent_type: "general-purpose", model: "haiku", prompt: <method-schema-validator.md with placeholders substituted>)
```

### Aggregate + single-pass fixer

Wait for all 9 subagents to return. Parse each one's last `RESULT: PASS | FAIL` line.

**Severity routing.** Four of the nine gates emit ADVISORY findings in addition to their `RESULT` line:
- `cu-semantic` — its Layer-1 ADVISORY rows (out-of-band CU). These DO feed the fixer as suggested CU adjustments.
- `enabled` — its WATCH-LIST rows. These do NOT feed the fixer (never auto-disable — free-tier caveat). Print them to the user and carry them into Phase 8 as a probe watch-list.
- `pruning` — when it prints `INFO: retention unknown`, treat as PASS (no fix); print the INFO to the user.
- `method-schema` — its ADVISORY block (`check_stateful.sh` consensus rows, and `[pre-existing …]` rows the base already fails). These do NOT feed the fixer: print them to the user. Only its FAIL rows route to the fixer.

A gate's `RESULT: FAIL` (cu-semantic Layer-0 subscription-CU violation, pruning >3× off, or any existing hard gate) routes to the fixer as a must-fix. The `enabled` gate's `RESULT` is always PASS.

**If all 9 RESULTS are PASS**: print a single-line summary to the user (`Phase 6: all 9 gates PASS`) and proceed to Phase 7 (still printing any advisory cu-semantic / enabled-watch-list rows).

**If any RESULT is FAIL**:

1. Print to the user the aggregated report — one section per failed gate, with the `=== GATE: <name> ===` block from that subagent's response.
2. Dispatch one `general-purpose` fixer subagent (`model: "sonnet"`) with the deduplicated FAIL list. Prompt:

   > You are fixing a Lava blockchain spec. Read `<chain>.json` and the deduplicated FAIL list below from Phase 6's parallel-gate run. Apply EVERY listed fix in one pass. Do not touch any field not mentioned in the FAIL list. Do not refactor, reformat, or improve adjacent fields.
   >
   > [paste deduplicated FAIL list with the per-gate sections from the parallel-gate reports]
   >
   > In addition to the FAIL list, the following are ADVISORY CU suggestions from the cu-semantic gate — apply them ONLY if they are clearly correct (a method's CU obviously outside its semantic band); skip any you are unsure about:
   > [paste cu-semantic Layer-1 ADVISORY rows, or "none"]
   >
   > Return a markdown summary of every change in the format:
   > `- <gate>:<row> — <one-sentence description of fix>`

3. After the fixer returns, validate JSON again:

   ```bash
   jq . <chain>.json > /dev/null
   echo "jq exit: $?"
   ```

   If exit non-zero, present the snapshot path, the `jq` error, and the fixer's diff to the user. STOP.

4. Do NOT re-run the validators — Phase 9's parallel reviewers and Phase 11's final reviewer catch any residual issues. Proceed to Phase 7.

## Phase 7 — Final jq + removed-field gate

`<chain>.json` was written and jq-validated by the `spec-builder` subagent (Phase 4), and re-validated by the Phase 6 fixer after any edits. This phase is a final gate before the probe — confirm the file on disk is still valid jq **without reading its body into your context**:

```bash
jq . <chain>.json > /dev/null
echo "jq exit: $?"
```

If exit is non-zero (a fixer edit broke it), capture the excerpt and dispatch the Phase 6 fixer subagent again with the `jq` error to repair it — do NOT open and edit the spec body yourself:

```bash
jq . <chain>.json 2>&1 | head -n 20
```

Then run the removed-field guard as a **hard static gate** — reject the spec if it carries any of the 15 fields removed from the model (`title`/`description`/`deposit`, the nine governance fields, `extra_compute_units`, `category.local`, `category.subscription`):

```bash
bash .claude/skills/create-spec/scripts/check_unused_fields.sh <chain>.json
```

It exits 0 with `RESULT: PASS (no removed fields)` on a clean spec. On a non-zero exit it prints one `REMOVED_FIELD | <file> | <json-path>` line per offender — dispatch the Phase 6 fixer subagent to delete every reported field (do NOT open and edit the spec body yourself), then re-run both this guard and the `jq` check.

Then run the **errors-section guard**, a hard static gate like the one above. A new chain carries no `errors` section. Its researched rows go to the PR, never into the file, for an update run once the chain's spec is on main. Its family's rows reach it through `imports`, never as a copy. A regenerated file (base / adapt / scratch over a file on main) keeps every spec on main that carries a section, with that section exactly as on main, and a spec it adds carries none:

```bash
# a new chain (no file on main)
bash .claude/skills/create-spec/scripts/check_errors_section.sh none <chain>.json
# base / adapt / scratch over a file on main
git show origin/main:<chain>.json > /tmp/spec_<chain>_main.json
bash .claude/skills/create-spec/scripts/check_errors_section.sh preserve /tmp/spec_<chain>_main.json <chain>.json
```

A FAIL is fixed through the Phase 6 fixer by removing the section (a new chain), or, for a regeneration, by copying each spec's `errors` section from main verbatim and restoring any spec on main that carries one. Never fix it by editing a row.

**Researched rows outside update mode go to the PR.** In a new chain's run, or a regeneration's, when the Phase 3 error-rows researcher's decision is `rows`, write `error_rows_comment.md` at the repo root:
- **Heading:** `## Error rows (researched, not in this spec)`.
- **First line:** these rows aren't in the spec. A new chain gets no `errors` section, and a regeneration carries each spec's section over from main unchanged. An update run adds them, for a new chain once its spec is on main.
- **Then:** `/tmp/<chain_index_lower>_error_rows.md` as written, followed by the JSON file's `rows` and `shapes` in one fenced `json` block.

In CI, `create_spec.yml` posts the file as a PR comment once the PR opens. In an interactive run, print it for the user. In both, add one line to the PR body: `Error rows: <n> researched; see the "Error rows" comment.`, or `Error rows: none (<the decision line>)`.

Update mode doesn't run this gate: its change plan may declare changes to error rows, so B6b's `check_update_diff.sh` checks every change to the section against the plan instead.

**If the spec sets `internal_path` anywhere**, run the internal-path guard too — a chain serving several API surfaces at different URL sub-paths (TON's `/v2` + `/v3`, AVAX's `/P` + `/X`) has three failure modes that are invisible in review and fatal in production:

```bash
bash .claude/skills/create-spec/scripts/check_internal_paths.sh <chain>.json
```

`NAME_CARRIES_PATH` and `LABEL_AS_PATH` are errors — fix them the same way, via the Phase 6 fixer. `AMBIGUOUS_REST_NAME` is a warning that never blocks: a REST name declared under two paths is reachable under only one, which is sometimes the correct trade (TON accepts it for `/estimateFee` and `/runGetMethod`) — decide deliberately and say so in the PR. `AMBIGUOUS_REST_SHAPE` is the other warning: two names that differ only inside their `{placeholders}` compile to one pattern, so the later one replaces the earlier at load — drop the shadowed name rather than accepting this one. See `references/phase3.3-api-collections.md` → Step 3.3c.

Do not proceed to Phase 7.5 until BOTH `jq` exits 0 AND the guard passes. The canonical file structure (matching `iota.json` — exactly `{ "proposal": { "specs": [ … ] } }` with the mainnet entry, the testnet entry when the chain has one, and NO `title`/`description`/`deposit`) is produced and enforced inside spec-builder, not here.

## Phase 7.5 — Endpoint discovery (delegated subagent)

Now that the spec is resolved, discover and validate an upstream endpoint for **every** interface, subscription, and addon it declares — including ones inherited from imports (gRPC, ws subscriptions, addons) that were invisible at Phase 2/3. This is why discovery runs here, not in the Phase 3 research fan-out.

**Dispatch ONE Agent subagent** with `subagent_type: general-purpose`, no `isolation`. Pass: `<spec_path>`, `<chain_name>`, `<chain_family>`, `<mainnet_index>`, `<testnet_index>`. `<testnet_index>` is the testnet entry `<chain>.json` ships, or empty when it ships the mainnet entry alone; never the index Phase 2 asked for if Phase 4 shipped none. Before dispatching, read `.claude/skills/create-spec/references/agents/endpoint-discovery.md` end-to-end (observe `END-OF-AGENT-ENDPOINT-DISCOVERY-SENTINEL`) and pass the agent its file path.

When it returns, collect (a) the **keyed candidate list** — `{network, interface, kind, addon_name, url, transport, source_url, validation}` — which becomes the Phase 8 input, and (b) the **coverage matrix**. Write the coverage matrix into the PR body and the Phase 12 checklist. Carry every `NOT_TESTABLE` row forward verbatim (with its searched-sources evidence) — a requirement with no endpoint is a transparent gap, not a spec defect and not a STOP.

## Phase 8 — Smart-router boot + multi-node method probe (delegated subagent)

This phase boots the candidate spec inside a dockerized **smart-router** (`ghcr.io/magma-devs/smart-router:main`) and probes every method through it. There is NO local lava node, NO gov proposal, and NO provider/consumer `screen` sessions — the smart-router loads the spec graph statically (`--use-static-spec`) and relays to the chain's public RPC upstreams, so a boot is seconds-to-a-minute. It is delegated to a single `general-purpose` subagent so the orchestrator's context stays free of boot/probe output. You (the orchestrator) do NOT run docker, write the router config, or run probes yourself — you only dispatch and collect the result.

**Inputs to gather before dispatch** (from earlier phases — do NOT re-research). The per-interface endpoints come from the **Phase 7.5 keyed candidate list** (validated-OK entries), NOT from a flat URL list:
- `<chain>` — lowercased chain name (filename stem, e.g., `iota`)
- `<INDEX>` — spec index UPPERCASE (e.g., `IOTA`) — must match the spec's `proposal.specs[].index`
- `<INTERFACE>` — the spec's PRIMARY api_interface, and `<EXTRA_INTERFACES>` — every other one it declares. Derive both mechanically from the resolved spec rather than by eye; a spec whose second interface is never named here is a spec whose second interface never gets probed:

  ```bash
  # every distinct api_interface in the chain's own collections, primary first
  jq -r --arg i "<INDEX>" '[.proposal.specs[] | select(.index==$i)
      | .api_collections[] | select(.enabled != false)
      | .collection_data.api_interface] | unique | .[]' <chain>.json
  ```

  Collections reached through `imports` count too — resolve the closure when the chain's own list looks short (a testnet importing its mainnet usually declares none of its own). `<INTERFACE>` is the first row, `<EXTRA_INTERFACES>` is the rest, each paired with its own validated urls and transport. **Both must be passed to the subagent.** If the jq above returns more than one row and you dispatch with an empty `<EXTRA_INTERFACES>`, Phase 8 will probe one interface, report green, and say nothing whatsoever about the others — which is how ~30 multi-interface specs in the catalog went unprobed on their second and third interfaces (MAG-3639). A disabled collection (`enabled: false`) is excluded above on purpose: it is not served, so there is nothing to probe.
- The validated endpoints for each interface from Phase 7.5, **with their transport** preserved (e.g. gRPC `grpcs://` vs `grpc://`+insecure). At least one usable upstream is required to boot.
- The validated **subscription (ws)** endpoint for any interface whose Phase-7.5 row is a subscription requirement. The smart-router excludes any provider that lacks a ws upstream for a subscription-enabled chain, and refuses to boot once all providers are excluded (`all static providers failed verification — cannot serve endpoint`).
- For multi-interface chains (Cosmos), pass one `(INTERFACE, validated-urls, transport)` block per interface from the candidate list.
- Any requirement Phase 7.5 marked `NOT_TESTABLE` is expected to come back `NOT_TESTABLE` from the probe too — carry its evidence into the report rather than treating the absence as a defect.
- `<TESTNET_INDEX>` + `<TESTNET_NODE_URL_1..2>` + `<TESTNET_WS_URL>` — testnet spec index and node URLs from Phase 2/3 research. Pass them only when `<chain>.json` ships a testnet entry, and take `<TESTNET_INDEX>` from the file (`jq -r '.proposal.specs[].index' <chain>.json`), never from the index Phase 2 asked for: booting `chain-id: <TESTNET_INDEX>` against a file without that entry fails every time, and the Phase 10 fixer may not add the entry back. When the file ships one, pass them whenever ANY testnet RPC URL is known, so the subagent runs its Step 7 testnet verification pass (boot + verifications against the TESTNET variant — the only place the testnet chain-id `expected_value` is ever live-executed) and its Step 8 testnet block-time measurement. If no testnet URL is known, the testnet pass comes back SKIPPED — note that in the PR body and Phase 12 checklist. A mainnet-only file gets no testnet inputs, and its `TESTNET_VERIFY: SKIPPED (no testnet inputs)` is the expected result, not a gap.

**Boot is mandatory whenever at least one node URL is available.** Boot and probe with however many URLs you have (1, 2, or 3) — the router's startup spec resolution + upstream verification catches spec-level defects (e.g. a result_parsing bug or a wrong chain-id `expected_value` that blocks startup) that the static gates cannot see, so a single URL is worth booting. The orchestrator must not invent URLs.

If ZERO node URLs are available, do NOT silently skip: **STOP and ask the user to supply at least one node URL** before proceeding. Only skip Phase 8 with explicit user consent; if the user consents to skipping, note it in the Phase 12 checklist.

**Docker + GHCR access:** the image is private. In CI, a `docker/login-action` step (`${{ github.actor }}` + `${{ secrets.GITHUB_TOKEN }}`) logs in before this phase. Locally, the runner must already be logged in to `ghcr.io` with a token carrying the `read:packages` scope (`gh auth token | docker login ghcr.io -u "$(gh api user -q .login)" --password-stdin`). The subagent auto-detects `docker` vs `sudo docker`. If the image pull fails on auth, the subagent returns `SMOKE: BOOT_FAILED` — surface it and STOP.

**Read the subagent prompt fully** before dispatch:
- `.claude/skills/create-spec/references/agents/smart-router-tester.md` (observe `END-OF-SMART-ROUTER-TESTER-SENTINEL`)

**Dispatch ONE Agent subagent** with `subagent_type: general-purpose` (no `isolation` parameter — the subagent operates on the live working tree, since the candidate spec is uncommitted). Pass the prompt with all placeholders substituted. Dispatch it in the **foreground** (do NOT set `run_in_background`): you wait for its single return.

```
Agent(description: "Boot smart-router + probe methods for <chain>",
      subagent_type: "general-purpose",
      model: "sonnet",
      prompt: <smart-router-tester.md with placeholders substituted>)
```

When the subagent returns, it reports a short summary (`PARSE:` and `VERIFY:` verdicts from the Step 3.5 runtime check, counts including `LOG_WARN`, FAIL/TIMEOUT method names, any methods downgraded to WARN by the probe-window log scan, teardown status) and the path to `docs/<chain>/METHOD_PROBE_REPORT.md`. Read the report from disk if you need detail — do not ask the subagent to echo it back. Carry the log-scan WARNs into the Phase 9 reviewers and the Phase 10 fix list, the same as FAIL methods.

**On `SMOKE: BOOT_FAILED` or an ambiguous probe failure, do NOT debug it yourself by reading smart-router routing/parser/validation source**. The subagent owns that troubleshooting in its disposable context. If its diagnosis is insufficient, re-dispatch the smart-router-tester subagent with the specific failing config/symptom and ask it to localize the cause and return a one-line diagnosis + the relevant log path — then act on that. Reading router source into your own context is a permanent leak and is the single most expensive mistake in this phase.

**Record the `PARSE:` and `VERIFY:` verdicts** — they go into the PR body (CI) and the Phase 12 checklist. A `PARSE: FAIL` or `VERIFY: FAIL` is a spec defect: carry the failing directive/verification (with the agent's diagnosis excerpt) into the Phase 9 reviewers and the Phase 10 fix list as a CRITICAL item — Phase 10b re-runs the same check and reports the post-fix verdict. `PARTIAL` verdicts are upstream-capability findings: record which upstream was excluded, but do not treat them as spec defects.

**Record the `ADDONS:` coverage summary and table** — every addon/extension the spec declares comes back classified `TESTED_OK`, `TESTED_FAIL`, or `NOT_TESTABLE` (no provided node supports it). `TESTED_FAIL` is a spec/routing defect: carry it into the Phase 9 reviewers and Phase 10 fix list like a FAIL method. `NOT_TESTABLE` is not a defect — surface it in the PR body and Phase 12 checklist with the per-upstream evidence so a reviewer can decide whether to re-test with a more capable node.

**Record the `TESTNET_VERIFY:` verdict and the `BLOCK_TIME:` measurements.** `TESTNET_VERIFY: FAIL` (e.g. a wrong testnet chain-id `expected_value`) is a spec defect — carry it into the Phase 9 reviewers and the Phase 10 fix list as CRITICAL, exactly like a mainnet `VERIFY: FAIL`. `TESTNET_VERIFY: SKIPPED` on a file that ships a testnet entry means that entry shipped without any live verification — surface that prominently in the PR body and Phase 12 checklist. On a mainnet-only file it is the expected result. A `BLOCK_TIME_MISMATCH (testnet)` (>20% deviation between the testnet's empirical block time and its effective spec value) → add a Phase 10 fix item: set an explicit `average_block_time` override in the testnet spec entry and recompute its derived params (`allowed_block_lag_for_qos_sync`, finalization fields) per the Phase 4 formulas. A `BLOCK_TIME_MISMATCH (mainnet)` should not happen (Phase 4 already locked the value against empirical data) — if it appears, treat it as MEDIUM and re-check the Phase 4 inputs.

**Record the `TIP:` line.** `STALE (mainnet)` means the chain has stopped producing blocks, or nothing public serves it anymore: every URL's newest block is older than the larger of 1 hour and 20 × `average_block_time`. Put it at the top of the Phase 8 comment and the PR body, and carry it into Phases 9 and 11 as CRITICAL. The finding is not a spec defect. It is a question only a human can answer: keep the spec, disable it, or remove it. Phase 10 does not try to fix it. `STALE (testnet)` means the testnet entry points at a stopped network. That is MEDIUM: the entry needs a live testnet or a human decision to drop it.

### The three outcomes — there is no fourth, and no waiting

When the Agent call returns, the subagent has **already exited**. Classify what came back into exactly one of these and act:

| what came back | action |
|---|---|
| clean teardown + `docs/<chain>/METHOD_PROBE_REPORT.md` exists and is non-empty | proceed to Phase 9 |
| `SMOKE: BOOT_FAILED`, or any signal the router could not boot | present the error to the user and **STOP**. Do not proceed to Phase 9. |
| **anything else — including a return with no report file** | **STOP and report the failure.** See below. |

**The third row is the one that used to be missing**, and its absence is what broke two consecutive runs of PR #152. Verify the artifact rather than assuming it:

```bash
test -s "docs/<chain>/METHOD_PROBE_REPORT.md" && echo REPORT_OK || echo REPORT_MISSING
```

Run it **once**, immediately after the Agent call returns. Not in a loop, not under `until`, not inside a `Monitor`. One check, then branch.

On `REPORT_MISSING`, in this order:

**(a) Decide whether to re-dispatch — once, and only with a cause.** If the return summary named something diagnosable (a rate limit, a specific upstream, a teardown error), re-dispatch the tester **one** time with that symptom stated in the prompt, then run the `test -s` check again. If the return was uninformative, skip straight to (b): two runs of PR #152 produced the identical outcome, so a bare retry of an identical dispatch buys nothing.

**(b) If the report is still missing, report the failure and STOP.** Phase 9 cannot run — the reviewers read that report.

```
PHASE 8 FAILED — the smart-router-tester subagent returned without writing
docs/<chain>/METHOD_PROBE_REPORT.md. Its return summary was: <paste the summary>.
<one line: re-dispatched once and it recurred | return carried no diagnosable cause>
Phase 9 cannot run: the reviewers read that report.
```

**In CI, post it — do not just print it.** `references/phase-entrypoints.md` requires a comment naming the failure and the exact retry command:

```bash
gh pr comment "$PR_NUMBER" --body "**Phase 8 — FAILED** … Retry with \`/rerun-from 8\`."
```

**In an interactive session** there is no PR and `/rerun-*` means nothing: present the failure to the user and stop. Do not invent a retry mechanism.

> ⛔ **Do not "wait for Phase 8 to finish."** Phase 8 finished — that is what the
> return means. This is the failure that cost two runs of PR #152: the tester
> returned normally (`subagent_stats: spawned 2, completed 2, failed 0`), never
> wrote its report, and the orchestrator armed two Monitors on the missing file,
> cycled `echo waiting` / `echo idle` / `echo standby`, and ended its turn with
> *"Standing by for Phase 8 to complete."* The run exited `subtype: success`
> with no Phase 11 report — a failure indistinguishable from success except to
> the truncation guard. Arming a `Monitor`, polling under `until`, running
> filler `Bash`, or closing with a standby message all reach that same end
> (MAG-3810).

## Phase 9 — Parallel reviewers (3 fresh subagents, immediate-rename for collision)

**Do NOT use `isolation: "worktree"`.** Worktrees are created via `git worktree add`, which checks out HEAD — the last committed state. Since this skill never commits, the new candidate spec written by Phase 7 is uncommitted and would NOT be visible inside a worktree. A reviewer in a worktree would review the previously-committed (stale) spec, not the candidate. This produces phantom CRITICAL findings with line references outside the real file. Anchoring isolation is achieved by fresh-subagent-context alone, not by filesystem separation.

**Before dispatching:** clear any prior parallel-review report files so the reviewers start clean:

```bash
mkdir -p docs/<chain>
rm -f docs/<chain>/SPEC_REVIEW_GAPS.md
rm -f docs/<chain>/SPEC_REVIEW_GAPS_parallel_*.md
```

Dispatch THREE Agent subagents in parallel via a SINGLE message, each with `subagent_type: general-purpose`, `model: "sonnet"` (bump to `opus` if reviews miss issues on hard chains), and NO `isolation` parameter. Dispatch them in the **foreground** (do NOT set `run_in_background`): the three calls still run concurrently, and your turn stays open until all three return. Each subagent receives an `N` value (1, 2, or 3) so it knows which numbered output file to write. The prompt for reviewer N:

> You are reviewing a Lava blockchain spec. Your reviewer index is **N** (used in the output filename below).
>
> Run the `/review-spec` skill on `<chain>.json`. Pass through `$ARGUMENTS[1]` (API docs path, may be empty) and `$ARGUMENTS[2]` (credentials path, may be empty), and pass `docs/<chain>/SPEC_REVIEW_GAPS_parallel_N.md` as `$ARGUMENTS[3]` — your own output path. Write there directly; do NOT write the shared `SPEC_REVIEW_GAPS.md` and rename afterwards.
>
> Before running `/review-spec`, read `docs/<chain>/METHOD_PROBE_REPORT.md` if it exists and incorporate the probe findings into your review (especially any FAIL or WARN classifications).
>
> The following are settled, skill-mandated decisions — do NOT report them as findings: (a) the canonical spec shape is `{ "proposal": { "specs": [ … ] } }` — the absence of `title`/`description`/`deposit` and of the nine governance fields (`min_stake_provider`, `shares`, `contributor`, …) is CORRECT (they were removed from the model); do NOT flag any of them as missing; (b) `blocks_in_finalization_proof` is finality-typed — `3` probabilistic (PoW/slow PoS), `1` fast/instant finality (BFT, Tendermint/Cosmos, instant-settlement L2s), fallback `max(ceil(1000 / average_block_time), 3)` only when the finality model is unclear; (c) a method/addon/collection must NOT be flagged for disabling because a probe returned `-32601`/errors on the provided nodes — free-tier limitation; disabling requires positive evidence (docs explicitly state unsupported/removed, or the chain's node-client implementation lacks it, with URL). (d) the spec's entries are settled before review: a chain with no public testnet ships its mainnet entry alone, which is CORRECT — do NOT report a missing testnet entry, and never suggest adding, removing or renaming a spec entry.
>
> Confirm your report landed at your own path, and that you did not write the shared one:
>
> ```bash
> test -f docs/<chain>/SPEC_REVIEW_GAPS_parallel_N.md && echo "WROTE_OK" || echo "WROTE_FAIL"
> ```
>
> On `WROTE_FAIL`, re-run `/review-spec` once with the same `$ARGUMENTS[3]`.
>
> **Do not reintroduce a write-then-rename step here.** It was the previous shape and it loses reports: every reviewer wrote `SPEC_REVIEW_GAPS.md` and renamed afterwards, so the last writer won the shared file and an earlier reviewer's report was already gone by the time any `mv` ran. `mv -n` guards the rename, not the write, so it cannot detect that. On the MAG-3586 run this silently replaced reviewer 2's report with reviewer 3's content under reviewer 2's filename; it was caught only because reviewer 3 recognised its own self-label in the file. Passing a distinct `$ARGUMENTS[3]` per reviewer removes the shared resource rather than guarding it (MAG-3639).
>
> Two kinds of finding need Phase 8's evidence, not the spec text. (1) A verification that "never ran" must cite the verification counts in `METHOD_PROBE_REPORT.md`, which come from the router's `[+] verified successfully` lines and are kept per check (verification, interface, internal path and add-on/extension key): that check has no count. The router sends a verification's `function_template`, so its `api_name` alone does not show what ran. (2) An API that a vendor's OpenAPI document or method list omits is not evidence that the node lacks it, and a 200 for it through the router in Phase 8 outranks any document, so never suggest deleting an API on that ground. Report an API that really needs deleting, moving (a wrong verb or add-on) or renaming as a human edit: the fix pass does none of these.
>
> Return ONLY (do NOT paste the report body — it is on disk at the path below, and pasting it into your response defeats the Phase 10 consolidation by loading all three reports into the orchestrator's context):
> 1. The single line `REPORT: docs/<chain>/SPEC_REVIEW_GAPS_parallel_N.md`.
> 2. On the LAST line of your response, print exactly: `TALLY: CRITICAL=<X> MEDIUM=<Y> MINOR=<Z>` with integer counts.
>
> Do not paste findings, do not summarize them, and do not print anything after the TALLY line. The Phase 10 consolidation subagent reads the file from disk.

After all three subagents return, in the primary working tree:

1. Parse each subagent's TALLY line. If any TALLY is missing or unparseable, abort and report which reviewer.
2. Verify all three files exist:
   ```bash
   ls -la docs/<chain>/SPEC_REVIEW_GAPS_parallel_{1,2,3}.md
   ```
   Each reviewer writes its own path, so a missing file means that reviewer failed outright rather than that it lost a race. Re-dispatch JUST the missing index and wait for it.

   Also check the files are not duplicates of each other — three genuinely independent reviews should not agree verbatim. `md5 docs/<chain>/SPEC_REVIEW_GAPS_parallel_*.md` (or `md5sum`) catching two identical digests means a reviewer wrote a path that was not its own, which would be the old shared-path failure returning in a new form.
3. The reports are now on disk at their numbered paths; no further extraction needed.

**Sanity check after collection:** if any reviewer reports CRITICAL findings whose `evidence_line_number` exceeds the actual line count of `<chain>.json`, that reviewer reviewed stale state — likely because the candidate file was modified after the reviewer started. Note the discrepancy to the user and either re-dispatch that one reviewer, or treat its findings as advisory rather than authoritative. Verify with:

```bash
wc -l <chain>.json
```

## Phase 10 — Synthesize gaps + single fix pass

**Consolidate the reviews in a subagent — do not read the three full reports into your own context.** Dispatch one `general-purpose` subagent (`model: "sonnet"`) with the three numbered review-report paths + the Phase 8 probe-report path. Its job: read all of them from disk, build a **deduplicated** list of CRITICAL + MEDIUM gaps keyed by `(gap_title, evidence_line_number)`, drop MINOR gaps, apply the filters below, and **write the result to `docs/<chain>/FIX_LIST.md`** — returning only a one-line count (`N critical, M medium; K disable-suggestions and R removal-suggestions stripped`) + that path. You then read `FIX_LIST.md` (a short file), never the three raw reports. This keeps the probe→review→fix loop state small even across re-runs.

The consolidation subagent applies these rules when building the list:

**Entry-set filter (enforced).** STRIP every suggestion to add, remove or rename a spec entry (an `index` in `proposal.specs`). The entries were settled before review, and a chain with no public testnet ships its mainnet entry alone; a review that wants a testnet entry back goes in the PR body as a note, never into the fix list.

**Disable-suggestion filter (enforced).** Before dispatching the fixer, STRIP from the gap list every suggestion to set `enabled: false` on (or remove) a method, addon, or collection whose only justification is probe results (JSON-RPC `-32601`/`-32600`, HTTP `501`/`404`/`405`/`429`/`5xx`, connection errors, or timeouts on the provided nodes) — these are free-tier/gateway artifacts, never sufficient evidence (Phase 5 disable rule). An HTTP `501` from a public upstream is NOT proof the node lacks the method. Keep such a suggestion ONLY if it cites positive evidence of absence (official docs explicitly say unsupported/removed, or the chain's node client does not implement it — with a URL); when keeping one, the fixer must also **return** the evidence row so you (the orchestrator) can add it to the **Disabled-API Justifications** PR comment (the durable ledger defined in Phase 5) — never a `docs/` file. Stripped suggestions go to the PR-body watch-list instead, with a note that they need a paid/dedicated node to re-test.

**API-removal filter (enforced).** STRIP every suggestion to delete, move or rename an API, in any mode. A changed verb, `add_on` or `internal_path` moves an API out of its collection, and a new name leaves the old one gone, so a move and a rename each count as a deletion: update mode refuses all three (`check_update_diff.sh`), Phase 10a checks the fixer for them, and `spec_pipeline.yml` refuses to commit a fix pass that does any of them (`check_apis_kept.sh`). A real deletion, move or rename is a human edit in the PR. A suggestion to disable the API instead stays under the disable rule above, where an API that a vendor's OpenAPI document or method list omits is not evidence of absence: only an explicit unsupported/removed statement or the node client's source is, and a 200 for the API through the router in Phase 8 or 10b outranks any document. On #173 the fix pass deleted TON's GET `/v2` `/shards` because toncenter's OpenAPI document lists only `/getShards`, while the node still served it. List each stripped suggestion, with the source it cited, in the Phase 10 report, so a human can make the change.

Snapshot the spec before fixing:

```bash
cp <chain>.json /tmp/spec_<chain>_pre_fix.json
```

Dispatch one `general-purpose` Agent subagent (`model: "sonnet"`, no worktree needed — main filesystem), in the **foreground** (do NOT set `run_in_background`), with this prompt. When the run's own prompt carries an `ADD-COLLECTION PR` rule (`spec_pipeline.yml` adds one when its add-collection guard enforces), substitute that rule verbatim for `[ADD-COLLECTION RULE]`; otherwise drop that paragraph. The fixer is the one that edits, so a rule only you have read does not bound the fix, and the guard refuses the whole commit when the fix crosses it.

> You are fixing a Lava blockchain spec. Read `<chain>.json` and the deduplicated gap list at `docs/<chain>/FIX_LIST.md`. Apply EVERY listed CRITICAL and MEDIUM fix in one pass. Do not touch any field not mentioned in the gap list. Do not refactor, reformat, or improve adjacent fields.
>
> You MUST NOT add, remove or rename a spec entry (an `index` in `proposal.specs`), whatever the gap list says.
>
> You MUST NOT set `enabled: false` on any method, addon, or collection unless the gap entry cites positive documentation/client-source evidence with a URL — probe errors alone (`-32601`, HTTP `501`/`4xx`/`5xx`, timeouts) never justify disabling. When you do disable one, include its positive-evidence row — `| name | evidence-type | source URL | one-line quote |` — in your returned summary under a `DISABLED-API JUSTIFICATIONS:` heading so the orchestrator can post it to the PR's Disabled-API Justifications comment; do NOT write a file under `docs/` (it is gitignored and never persists).
>
> You MUST NOT delete, move or rename an API, whatever the gap list says: edit an API's fields, never its name or its collection. A changed verb, `add_on` or `internal_path` moves the API out of its collection, which counts as deleting it. An API that a vendor's OpenAPI document or method list omits is not evidence that the node lacks it. A gap that asks for any of these is not fixed; list it under a `NOT FIXED (a human edit: delete, move or rename):` heading instead.
>
> [ADD-COLLECTION RULE] This rule overrides "Apply EVERY listed fix": a gap it puts out of bounds is not fixed. List each such gap under a `NOT FIXED (add-collection scope):` heading instead.
>
> Return a markdown summary of every change in the format:
> `- <file>:<line> — <one-sentence description> (gap: <severity>, "<gap title>")`

After the fixer returns, validate JSON again:

```bash
jq . <chain>.json > /dev/null
echo "jq exit: $?"
```

If exit non-zero: outcome = `BROKEN_AFTER_FIX`. Present the snapshot path (`/tmp/spec_<chain>_pre_fix.json`), the `jq` error, and the fixer's diff to the user. STOP. Do not proceed to Phase 10b.

### Phase 10a — re-run the offline static gates

Valid JSON is not the same as a valid spec. The Phase 6 gates ran **before** the fixer, so any defect the fixer itself introduces is unguarded — and the fixer is exactly the step most likely to introduce these, because it applies field-level instructions without the surrounding context:

- *"`hanging_api: true` needs a `timeout_ms`"* → a reflexive `timeout_ms: 30000` on a CU-1000 API **shortens** the relay window, because `timeout_ms` replaces the CU term rather than adding to it. This exact mistake was made by hand while writing MAG-3389.
- *"disable the methods that failed the probe"* → a disabled count that no longer matches the PR body's claim.
- A `stateful` flipped on the wrong side of a fix.

These four scripts are offline, take under a second each, and need no network:

```bash
S=.claude/skills/create-spec/scripts
for check in check_method_schema check_unused_fields; do
  bash $S/$check.sh <chain>.json || echo "POST-FIX GATE FAILED: $check"
done
# The same base as Phase 6: the file as it is on main, or none for a new chain.
# Never the pre-fix snapshot: it is taken after the Phase-6 fixer, so it already
# holds any Phase-6 defect that survived, and would excuse it as pre-existing.
BASE_ARGS=()
git show origin/main:<chain>.json > /tmp/spec_<chain>_base.json 2>/dev/null \
  && BASE_ARGS=(--base /tmp/spec_<chain>_base.json)
for check in check_hanging_api check_stateful; do
  bash $S/$check.sh "${BASE_ARGS[@]}" <chain>.json || echo "POST-FIX GATE FAILED: $check"
done
```

Any FAIL row here blocks: it is not on main, so this PR put it there, either the fixer just now or an earlier phase it should have caught (a Phase-6 FAIL the fixer left in place is exactly the case this re-run exists for). `--base` has already moved every row main fails identically under `=== INFO ===`, so an update is never blocked over methods it did not touch. Feed each FAIL back as a CRITICAL item and re-run the fixer on that item alone — do not carry it into Phase 10b. `=== INFO ===` rows (pre-existing rows, and `check_stateful.sh`'s consensus rows) are advisory and never block.

Then check that the fixer kept every API, against the snapshot taken just before it ran:

```bash
bash $S/check_apis_kept.sh /tmp/spec_<chain>_pre_fix.json <chain>.json || echo "POST-FIX GATE FAILED: check_apis_kept"
```

A FAIL names each API the fixer deleted, moved or renamed, by spec index, collection and name. Do not re-run the fixer for it, and do not let it reach Phase 10b: revert just that change. Put each named API back as the snapshot has it, and where the fixer added it to another collection or under a new name, take that copy out again. List the gap under the fixer summary's `NOT FIXED` heading, then re-run the check until it passes. The rest of the fix pass stands. In CI, `spec_pipeline.yml` runs the same check against the PR's head before it commits, and a fix pass that still drops an API is not committed at all.

Then re-count what the fixer actually disabled. This pass is where the disabled
set changes, and it runs *after* the PR body was written — the #130 mechanism,
where the body declared zero and this pass then introduced 13:

```bash
bash .claude/skills/create-spec/scripts/check_disabled_count.sh <chain>.json
```

The report-only form prints the set; it cannot assert here, because the body it
would be checked against is not final until the PR is (the `spec_guards.yml`
gate on `pull_request: edited` is the point that sees both halves settled). Use
its distinct-method count as the value the PR body's `<!-- disabled-count: N -->`
marker must carry, and confirm
every listed method has a positive-evidence row in the Disabled-API
Justifications ledger. If the count moved and the body is already posted, update
the marker and the ledger comment before Phase 11.

## Phase 10b — Smoke regression test (delegated subagent)

Same delegation pattern as Phase 8 — a single `general-purpose` subagent re-boots the dockerized smart-router against the FIXED spec on disk and re-probes a deterministic minimal set to detect regressions. The orchestrator does NOT run docker or compare classifications inline.

Skip this phase entirely only if Phase 8 was skipped (i.e. the user explicitly consented to skipping when zero node URLs were available).

**Read the subagent prompt fully** before dispatch:
- `.claude/skills/create-spec/references/agents/smart-router-smoke-tester.md` (observe `END-OF-SMART-ROUTER-SMOKE-TESTER-SENTINEL`)

**Dispatch ONE Agent subagent** with `subagent_type: general-purpose` and no `isolation`, in the **foreground** (do NOT set `run_in_background`). Substitute the same `<chain>` / `<INDEX>` / `<INTERFACE>` / node URLs used in Phase 8, and pass the Phase 8 report path (`docs/<chain>/METHOD_PROBE_REPORT.md`) plus the deduplicated Phase 10 fix list (so the smoke tester can suggest a plausible culprit on regression). If any Phase 10 fix touched the TESTNET spec entry (e.g. a chain-id `expected_value` or an `average_block_time` override), also pass the testnet inputs and append to the prompt: "After the mainnet smoke pass, repeat the Step 7 testnet verification pass from smart-router-tester.md against the fixed spec and report its `TESTNET_VERIFY:` verdict."

```
Agent(description: "Smoke re-test fixed spec for <chain>",
      subagent_type: "general-purpose",
      model: "sonnet",
      prompt: <smart-router-smoke-tester.md with placeholders substituted>)
```

When the subagent returns, expect one of:
- `SMOKE: OK` → record the post-fix `PARSE:`/`VERIFY:`/`ADDONS:` verdicts from its summary (for the PR body and Phase 12 checklist), then proceed to Phase 11.
- `SMOKE: REGRESSION` → present the 7-row probe table and the suspected-culprit note to the user. STOP. Do NOT proceed to Phase 11.
- `SMOKE: BOOT_FAILED` → present the log excerpt. STOP. Do NOT proceed to Phase 11.

## Phase 11 — Final reviewer (clean context)

**Do NOT use `isolation: "worktree"`** — same reason as Phase 9. The candidate spec is uncommitted, so a worktree reviewer would see stale HEAD state. Fresh-subagent-context alone provides the anchoring isolation we need.

Before invoking the final reviewer, archive prior reports so the reviewer's `/review-spec` skill (Phase 1 of which scans `docs/<CHAIN_NAME>/`) does not pick them up as anchoring. Also remove any stale `SPEC_REVIEW_GAPS.md` (without the `_parallel_N` suffix) that might be lingering:

```bash
mkdir -p docs/<chain>/_archive
mv docs/<chain>/SPEC_REVIEW_GAPS_parallel_*.md docs/<chain>/_archive/ 2>/dev/null || true
mv docs/<chain>/SPEC_REVIEW_FIXES_*.md docs/<chain>/_archive/ 2>/dev/null || true
rm -f docs/<chain>/SPEC_REVIEW_GAPS.md
```

**Keep the body's `Mainnet index` and `Testnet index` rows true.** `check_spec_indexes.sh` (spec_guards.yml) fails the PR when a row names an index the file does not ship, or, on a new-chain body (`## New chain spec:`), when the file ships any entry `enabled: false`, or the Testnet row says `none` and the file ships more than the mainnet entry. Other bodies' `none` rows are reported, not asserted. If an entry was dropped or added after the body was written, correct the row and the prose about that entry (strike the old text through).

**Keep the body's `<!-- disabled-count: N -->` marker true.** It is the value
`check_disabled_count.sh` compares against the file, so it is the claim under
test — the surrounding prose is explanation. Recompute `N` from the file on disk
(distinct method names with `enabled: false`, which the guard's report-only form
prints) rather than from the ledger or from an earlier phase's summary, and
correct the marker if Phase 10 moved it. When a body is revised in place, strike
the old prose through (`~~…~~`) — the guard ignores struck spans — and update the
marker to the new value rather than adding a second one.

**Assemble the Disabled-API Justifications ledger** to hand the reviewer: in a CI run, read it from the PR's `Disabled-API Justifications` comment (read with `pipeline_comments.sh`, as `references/phase-entrypoints.md` says, never with `gh pr view --json comments`), falling back to the disabled-API ledger carried in the PR body if that comment has not been posted yet (the original create_spec run emits the ledger into the PR body before any PR comment exists); in an interactive run, use the rows `spec-builder` (Phase 5) and the Phase-10 fixer produced this run. Substitute it for `[LEDGER]` in the prompt below (use `(none — no disabled APIs)` if nothing is disabled).

Dispatch ONE Agent subagent with `subagent_type: general-purpose`, `model: "sonnet"` (bump to `opus` if the final pass misses issues), and no `isolation` parameter, in the **foreground** (do NOT set `run_in_background`). The prompt:

> You are reviewing a Lava blockchain spec — final pass after fixes were applied.
>
> Run the `/review-spec` skill on `<chain>.json`. Pass through `$ARGUMENTS[1]` and `$ARGUMENTS[2]`.
>
> Before running `/review-spec`, read `docs/<chain>/METHOD_PROBE_REPORT.md` if it exists.
>
> Two kinds of finding need the router's evidence, not the spec text. (1) A verification that "never ran" must cite the verification counts in `METHOD_PROBE_REPORT.md`, which come from the router's `[+] verified successfully` lines and are kept per check (verification, interface, internal path and add-on/extension key): that check has no count. The router sends a verification's `function_template`, so its `api_name` alone does not show what ran. (2) An API that a vendor's OpenAPI document or method list omits is not evidence that the node lacks it, and a 200 for it through the router in Phase 8 or 10b outranks any document, so never report that an API should be deleted on that ground. An API that really needs deleting, moving (a wrong verb or add-on) or renaming is a human edit in the PR, not something the fix pass does.
>
> The following are settled, skill-mandated decisions — do NOT report them as findings: (a) the canonical spec shape is `{ "proposal": { "specs": [ … ] } }` — the absence of `title`/`description`/`deposit` and of the nine governance fields is CORRECT (removed from the model); do NOT flag any of them as missing; (b) `blocks_in_finalization_proof` is finality-typed — `3` probabilistic, `1` fast/instant finality, fallback `max(ceil(1000 / average_block_time), 3)` only when the finality model is unclear; (c) probe errors on the provided nodes never justify disabling a method/addon/collection; (d) the spec's entries are settled before review: a chain with no public testnet ships its mainnet entry alone, which is CORRECT — do NOT report a missing testnet entry, and never suggest adding, removing or renaming a spec entry. A requested testnet that ships no entry is already a `BLOCKING` auto-decision in the PR body, for a human to settle.
>
> Additionally verify disable justifications: list every `enabled: false` api/collection in `<chain>.json` (`jq`) and check each has a positive-evidence row (docs-explicit or client-source, with URL) in the **Disabled-API Justifications ledger** reproduced below. Any disabled entry without one is a CRITICAL finding.
>
> Disabled-API Justifications ledger:
>
> [LEDGER]
>
> Pass `docs/<chain>/SPEC_REVIEW_GAPS_final.md` as `$ARGUMENTS[3]` so the report is written straight to its final path. No rename step — see the Phase 9 note on why write-then-rename loses reports.
>
> Return:
> 1. The FULL contents of `docs/<chain>/SPEC_REVIEW_GAPS_final.md` as the body of your response.
> 2. On the LAST line of your response, print exactly: `TALLY: CRITICAL=<X> MEDIUM=<Y> MINOR=<Z>` with integer counts.

**Sanity check (same as Phase 9):** if the reviewer reports CRITICAL findings whose `evidence_line_number` exceeds the actual line count of `<chain>.json`, the reviewer reviewed stale state. Re-dispatch once.

Outcomes:
- TALLY shows `CRITICAL=0 MEDIUM=0` → **APPROVED**. Proceed to Phase 12.
- TALLY shows remaining CRITICAL or MEDIUM gaps → **CHANGES REQUESTED**. Present the report to the user. STOP — do not loop. (Avoids the `/review-and-fix-spec` "max-loops-exit-without-converging" failure mode.) Skip Phase 12.

## Phase 12 — Final summary checklist (printed to user; no auto-action)

Print the checklist below to the user verbatim, with each item annotated:

- `✓` — verified by this run; cite the phase that produced the evidence
- `~` — partially verified; one-line note on what's not covered
- `☐` — user to handle manually (out of skill scope; surfaced as a reminder)

If a phase was skipped (e.g., Phase 8 skipped because user didn't supply node URLs), downgrade the corresponding items from `✓`/`~` to `☐` with a "(phase N skipped)" note.

```text
#### File Validation
- ✓ JSON syntax valid                                    (Phase 7 ran `jq` autonomously)
- ✓ All required fields present                          (Phase 6 completeness checklist)
- ✓ No duplicate API names within any collection         (Phase 6)
- ✓ Proper indentation/formatting                        (jq-formatted output)

#### Configuration Verification
- ✓ Network parameters calculated per formulas           (Phase 4 calculations table)
- ~ All APIs tested and working                          (Phase 8 probe — see docs/<chain>/METHOD_PROBE_REPORT.md; stateful methods skipped)
- ~ Block parsing validated for each API                 (Phase 8 existence-tested; full per-API parse validation requires production traffic)
- ✓ Parse directives executed by live router             (Phase 8 Step 3.5: PARSE=<verdict>, VERIFY=<verdict>; Phase 10b re-check: <verdict or n/a>)
- ~ Addons & extensions tested                            (Phase 8 Step 1c: <n> tested-ok / <n> failed / <n> not-testable — not-testable items need a supporting node to verify)
- ✓ Verifications pass on live nodes                     (Phase 6 chain-id curl + Phase 8 boot-window verification scan + multi-node probe)
- ☐ Compute units benchmarked under expected load        (user to measure)

#### Documentation (out of skill scope — manual reminder)
- ☐ SPEC_IMPLEMENTATION.md created
- ☐ API_REFERENCE.md created
- ☐ TESTING_GUIDE.md created
- ☐ QUICK_START.md created

#### Testnet vs Mainnet
- ✓ Mainnet spec complete                                (Phase 7 wrote it to the single file)
- ✓ Testnet spec inherits correctly, or none shipped      (single-file pattern; Phase 11 reviewer confirmed; `none` when the chain has no public testnet)
- ✓ Chain IDs verified for mainnet (and testnet, if any)  (Phase 4 testnet decision + Phase 6 curl + Phase 8 probe)
- ~ Each shipped net tested on its own network           (Phase 8 probed all node URLs provided per variant)

#### Error rows
- ✓ Node software researched from source                 (Phase 3 error-rows researcher: <decision>, <n> rows, <n> shapes, checked at <tags>)
- ✓ Rows reach the spec only as declared                 (new chain: none, Phase 7's errors-section guard; update mode: B6b's declared rows, pinned and copied as researched)
- ☐ Production examples where the logs hold one          (optional, PRD §4.4: R&D adds them in the ticket; never in this repo)
- ☐ Write verdicts proposed: <n>                          (product approves each, outside this run)

#### Governance Prep (out of skill scope — manual reminder)
- ☐ Proposal JSON formatted correctly                    (the file produced has the `{ "proposal": { "specs": [ … ] } }` wrapper — no title/description/deposit)
- ☐ Community feedback gathered (if applicable)
```

After printing the checklist, emit the **run-stats report** so the user sees wall-clock time and real token consumption for this run. Read the run-start epoch captured in Phase 1 and pass it to `scripts/run_stats.sh`, which parses the actual `usage` blocks from this session's transcript plus every subagent transcript (NOT an estimate) and scopes the tally to entries at/after the start epoch:

```bash
START=$(cat /tmp/create_spec_run_start.epoch)
.claude/skills/create-spec/scripts/run_stats.sh "$START"
```

Print the script's output verbatim to the user. Elapsed is computed from the first→last transcript timestamp in the run window (one server clock), so it does not depend on the machine's wall-clock at run end. If the start-epoch file is missing (e.g. Phase 1 marker was lost), run `scripts/run_stats.sh 0` instead — a `0` threshold covers the whole session transcript, so the token totals stay correct but elapsed will span the entire conversation rather than just this run; note that caveat to the user.

After printing, terminate the skill. The user takes it from here (manual git operations, governance flow if applicable).

## Out of scope

- Writing anywhere other than the single `<chain>.json` at the repo root — do not create subdirectories for specs
- Creating `docs/<chain>/` documentation files beyond the probe and review reports the skill emits during its own run — in particular, disabled-API justifications go to the **Disabled-API Justifications** PR comment (Phase 5), never a `docs/` file (which is gitignored and never committed)
- Creating governance proposal JSONs or `PROPOSAL_DESCRIPTION.md`
- Any git operations: `git add`, `git commit`, `git push`, `git checkout`, `glab mr create`. User handles all git manually. This holds in update mode too: it writes `pr_body.md` and prints the branch/commit/PR commands, but the commands are the user's to run (in CI, `create_spec.yml` runs them).

If the user asks for any of these, surface the limitation and confirm scope before continuing.
