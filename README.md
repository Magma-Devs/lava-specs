# Lava Specs

Chain specifications for the [Lava Network](https://www.lavanet.xyz/). Each `<chain>.json` at the repo root defines the APIs a provider commits to serving for one blockchain (its mainnet entry, plus a testnet entry when the chain has a public testnet), used to onboard that chain to Lava.

## Spec shape (field contract)

Every `<chain>.json` is exactly one canonical proposal envelope — nothing else at the top level:

```json
{ "proposal": { "specs": [ /* mainnet entry, then a testnet entry if the chain has a public testnet */ ] } }
```

No `proposal.title`, no `proposal.description`, no top-level `deposit`. smart-router [#218](https://github.com/Magma-Devs/smart-router/pull/218) removed 15 spec fields the router never read; specs must not carry any of them:

- **Spec-level (governance):** `min_stake_provider`, `providers_types`, `contributor`, `contributor_percentage`, `shares`, `identity`, `block_last_updated`, `reliability_threshold`, `data_reliability_enabled`
- **Proposal envelope:** `proposal.title`, `proposal.description`, top-level `deposit`
- **API-level:** `extra_compute_units`, `category.local`, `category.subscription`

Two consequences for authoring:

- **`compute_units` is the only CU input** — `extra_compute_units` is gone.
- **A method is a subscription iff it carries a `FUNCTION_TAG_SUBSCRIBE` parse directive** — never via `category.subscription`.

A reintroduction guard enforces the contract. Run it on any spec:

```
bash .claude/skills/create-spec/scripts/check_unused_fields.sh <chain>.json
```

Strict mode (the default) exits non-zero and prints the JSON path of every removed field it finds; pass `--warn` only when deliberately exercising a legacy fixture. Both CI workflows run this guard as a hard gate, so a generated or committed spec that carries any removed field fails the run (and, where branch protection requires the check, is blocked from merging).

## `compatibility.json`

The one root JSON that is not a spec. For each `schema_version` of a spec's `errors` section, it names the first smart-router release that reads it:

```json
{ "schema_versions": { "1": { "min_router": "v1.8.0" } } }
```

A `schema_version` changes only when an older router can't read the format. `min_router` moves only when no router in service runs the older release, or with a new `schema_version`. A row that cites an origin only a newer release allows doesn't move it: the newest release judges rule 4.4/source, and the boot matrix's drop on an older release is declared in `.github/ci/bootmatrix/declared.json`. Nor does a row that gives a class or reason only a newer release registers for its verdict: the newest release judges rules 4.1/class and 4.1/reason, and the older release's drop is declared the same way. The spec guards leave this file out, the spec pipeline doesn't start for it and its fix pass can't change it, and the spec loaders read it as a proposal with no specs.

## Skill-assisted workflow

The repo ships Claude Code skills (slash commands) to build, audit, tune, and test these specs.

Four skills build and maintain chain specs. Each is a slash command in Claude Code.

| Command | Does | Output |
|---|---|---|
| `/create-spec` | Onboards a new chain: research → synthesize → validate → boot/probe → review. 12-phase pipeline. Also **updates** a chain already in the catalog — adds the methods/addons/directives its spec is missing and corrects drifted values. | `<chain>.json` at repo root |
| `/review-spec` | Audits an existing spec: params, API coverage, block parsing, parse directives. | review report (no edits) |
| `/testing-chain-specs-locally` | Boots a spec PR through the local smart-router binary against real endpoints; reports PASS/FAIL per interface. | run verdict + optional PR comment |
| `/eval-spec` | Tunes `/create-spec` itself: generates a batch, scores vs ground truth, edits the skill, loops. | tuned `create-spec/` + scores |

## Normal workflow

```
/create-spec        # build the spec
/review-spec <chain>.json [api-docs] [credentials]   # audit it
# apply fixes, re-run /review-spec until clean
```

`/create-spec` already runs `/review-spec` internally (phases 9 & 11), so a separate review is only needed for spot-checks or after manual edits.

## /create-spec

- Trigger: "add support for <chain>", "create a Lava spec for <chain>", or positional args:
  ```
  /create-spec Iota   IOTA      IOTAT
  #            name   mainnet   testnet  [+ free-text: docs/RPC URLs, inheritance hints]
  ```
- Asks you for: chain name and mainnet index (required); the testnet index only when the chain has a public testnet (without one the spec ships its mainnet entry alone, so don't invent an index); docs URL, RPC URLs, inheritance hint (optional — it researches these if omitted).
- If a spec for that mainnet index already exists it asks which mode to run — it finds the file by the index it CONTAINS, so a legacy name (`ETH1` lives in `ethereum.json`) resolves correctly:

  | Mode | Touches | Use when |
  |---|---|---|
  | add-testnet | appends ONE testnet entry | "add chain X's testnet Y" |
  | **update** | **adds what is missing, corrects what drifted** | **"X is missing methods", "refresh X"** |
  | base / adapt | regenerates everything | the spec is structurally wrong |
  | scratch | overwrites | starting over |

### Update mode

Re-researches the chain blind to the current spec (an agent shown the existing
method list confirms it instead of enumerating the chain), diffs the findings
with `scripts/compare_spec_methods.sh`, then adds every missing method,
collection, addon, directive and verification, and corrects values research
proves wrong.

Every intended change is written to a plan first, and
`scripts/check_update_diff.sh` fails the run unless the file matches the plan
exactly — an undeclared value change, the drift that PR #80 shipped, cannot
reach a PR. **Deletion is never in scope**: a removed api, field or spec entry
fails the guard unconditionally and cannot be declared. Methods the docs no
longer list are reported, never removed.

Run it unattended from the Actions tab — **Create Spec → mode: `update`** — and
the workflow commits, opens the PR, and `spec_pipeline.yml` boots the router and
reviews it automatically.

**Rerun / resume:**
- Full rerun: just `/create-spec` again (overwrite only on your confirmation).
- Partial: it supports CI entry points "Start at Phase N" (N ∈ 8,9,10,11) — boot/probe, review, fix, final review — reusing the committed `<chain>.json`. Use when only the late stages failed.
- Single tier override: tell it a `model:` to run everything cheap, or bump `spec-builder` to opus for hard chains.

## /review-spec

```
/review-spec <path-to-spec.json> [path-to-api-docs] [path-to-credentials]
```

- Only the spec path is required. Pass API docs (OpenAPI YAML/JSON) to enable the coverage diff; pass credentials for live testing.
- Read-only — produces findings, does not edit the spec. Re-run after applying fixes.

## /eval-spec

- Trigger: "eval/tune create-spec", "run the autoresearch loop on create-spec".
- Needs a local clone of `Magma-Devs/lava-specs` (ground truth). Set `LAVA_SPECS_REPO=<path>` if not auto-found.
- Backs up `create-spec/` before editing; loops 8–30 iterations (or 2h), converges at 3 consecutive batch averages > 85.
- Fast tier = deterministic (`scripts/compare_spec.sh`); deep tier adds LLM judgment + live RPC probes.
> ⚠️ Token-heavy: each iteration generates ~7 specs and runs evaluator/tuner agents — expect large token spend over a full run. Use sparingly.

**Rerun:** just re-invoke. To revert a bad tuning run, restore from the `create-spec.backup-<timestamp>` dir it created.

## /testing-chain-specs-locally

- Trigger: "test/run/boot spec PR <n> locally", "verify the `<chain>` spec with the smart-router".
- Boots the committed `<chain>.json` through a local smart-router binary (`${SMARTROUTER_BIN:-../smart-router/build/smartrouter}`) against real mainnet + testnet endpoints and reports PASS/FAIL per interface/leg (http/ws/grpc, archive, subscription).
- Iron rule: all traffic goes **through** the router — never curl/websocat a node directly. The router's boot verifications and relay logs are the evidence.
- Read-only w.r.t. the spec: it runs the spec, it does not edit it. Can post a manual-run results comment on the spec PR.

## Running in CI (GitHub Actions)

Two workflows automate the same pipeline headless:

- **Create Spec** (`create_spec.yml`) — Actions tab → "Create Spec" → Run workflow. Inputs: `chain_name`, `chain_mainnet_index`, `chain_testnet_index` (leave it empty for a chain with no public testnet; `add_testnet` requires it), `additional_data` (docs/node URLs, hints). Runs phases 1–7 and opens a PR.
- **Spec Pipeline** (`spec_pipeline.yml`) — fires automatically when that PR opens (boot/probe → review → fix → final, phases 8–11).

Both workflows run the removed-field guard (`check_unused_fields.sh`, strict) as a hard gate: **Create Spec** checks the freshly written spec before it commits/opens the PR, and **Spec Pipeline** checks the PR's spec after the Phase-10 fix pass before it commits — either fails the run if any of the 15 removed fields is present. **Spec Pipeline** also refuses a fix pass that deletes, moves or renames an API, or drops an `imports` or `inheritance_apis` entry (`check_apis_kept.sh`): the fix pass may edit an API's fields, never remove it from its collection, and a real removal is a human edit in the PR.

### Errors sections and write methods (`spec_errors.yml`, `spec_errors_approvals.yml`)

Every PR, every push to `main` and a daily run over `main` check the specs' `errors` sections and write methods with smart-router's own code at the router releases that read them: the first and the newest release from the catalog's `schema_version`'s `min_router` up (`compatibility.json`), or, until `min_router` is released, the newest release that ships the validator (`resolve_router_refs.sh`). Nothing here keeps a copy of the router's rules.

| Check | Fails when |
|---|---|
| **errors JSON Schema** | a section breaks its `schema_version`'s schema (Draft 2020-12, the release's `errors.v<N>.schema.json`), or the catalog mixes two `schema_version`s. On a PR, a finding the base has too is a warning (a finding in a row or shape is matched by that item's `id`, so a row inserted above it doesn't make it new); on `main` (a push, the daily run) every finding fails |
| **errors validator and write lock** | per release, after a self-test (`selftest_errors_ci.sh`) that proves with that release's binaries, over a fixture catalog (`fixtures/errors_ci`), that each check fails on a known-bad change: the validator (`cmd/specvalidate`) reports a finding the change adds (on a PR, one the base has too, same row, rule and detail, is a warning, so a new router rule never blocks a change that didn't add the finding; on `main`, a push or the daily run, every finding fails, since the router drops the errors section of a chain that has one; rule 4.4/source, a source on the router's allowlist of origins and pinned, is judged by the newest release alone: an older release never reads a section newer than its bundle, so it only notes that rule's findings, and the boot matrix declares the drop it would make; so are rules 4.1/class and 4.1/reason, a row's class and reason against the release's own registry, since a verdict a newer release moves to another class or reason gives a finding on every older one: the older release only notes them, and its boot matrix fails on the drop unless it is declared); an api the router's write-method table lists is non-stateful at head and wasn't at base; or a listed write the base declares, enabled or disabled, is gone from the head where the base had it (the router would relay it as a read, to one provider, instead of handling it as a write or refusing it): an api counts per internal path (on REST, per verb and route), so dropping a write from one path of several fails, and so does deleting a write an earlier change disabled (a JSON-RPC request on the root url, or on a path the spec no longer serves, is looked up by the api name in every enabled collection, as the router does, so retiring a whole path, or dropping a write from the root collection while a path keeps it, is no change); or left only in a disabled collection on a path the spec still serves, such as a disabled add-on collection beside its base one (a router release without smart-router #869 relays that the same way). Disabling the api, or a collection on a path no enabled collection then serves, is a warning, since the router refuses a request for it. `.github/ci/writelock` runs the router's own lock, built inside the release, so a parent's change counts on every importer |
| **boot matrix** | per release, after a self-test (`selftest_boot_matrix.sh`, over `fixtures/errors_ci`) that the check fails on a known-bad change: a chain the change reaches (`boot_matrix_scope.sh`: the specs in changed files, a moved or renamed file's old path included, and every spec that imports one, at head and at base; on `main`, every chain) doesn't boot, or boots without its errors section. `.github/ci/bootmatrix`, built inside the release, loads the root specs as the release loads a bundle folder (a file it can't decode fails the check: a router given them as its bundle would not start), then boots each chain on every interface it serves in an enabled collection, as the router boots an endpoint up to its first dial: the chain parser, the expansion with the write-method lock, and the boot check of the chain's section and of every section it imports. A dropped section (the chain runs on the router's own rules, and `smartrouter_spec_policy_fallback` fires) fails unless `.github/ci/bootmatrix/declared.json` declares it: `{"declared": [{"chain", "reason", "why", "routers"?, "interface"?}]}`, where `reason` is the gauge's (`schema_unknown`, `rule_violation`, `dependency_invalid`) and `routers` (every release when absent) and `interface` narrow it. On a PR, a drop the base has too, for the same reason and undeclared there, is a warning; removing a declaration a chain still needs fails. A declaration that matches no drop (its chain keeps its section, or the catalog has no such chain, or the chain no such interface) is a warning. A chain that doesn't boot fails, and no declaration covers it |
| **approval (rnd)**, **approval (product)**, **approval (write_safety)** (`spec_errors_approvals.yml`) | the PR changes what the role approves and no one `.github/spec-owners.json` lists for it, on the PR's base, approved the current head. rnd: a new verdict, a class, reason or shape (a renamed row, an `id` the base lacks that reads the same replies as one the head lacks, counts as the same row); product: a `write`, `write_rows` or a disabling entry; write_safety: a row or shape that can read a stateful api; all three: an `inherit` change, an `imports` change that changes which sections are inherited, or a new spec whose imports carry a section; rnd and write_safety: a `plain_text` change, declaring or removing it included (a declared list, `[]` too, opts the chain and its importers in). Idan (`idanhen1`), Nimrod (`nimrod-teich`) and Avi (`avitenzer`) are listed for all three roles (MAG-6124); a role whose list is empty passes with a notice. A workflow of their own, because a review re-runs them and must never produce a skipped run of the code checks |

Run the pieces locally: `affected_specs.sh`, `check_specvalidate.sh`, `check_write_lock.sh`, `check_boot_matrix.sh`, `boot_matrix_scope.sh`, `check_errors_schema.py`, `check_errors_approvals.sh`, `check_required_checks.py`, `selftest_errors_ci.sh` and `selftest_boot_matrix.sh` under `.claude/skills/create-spec/scripts/`, each but the self-tests with its `test_*.sh`. To build `bootmatrix` (or `writelock`), copy its `main.go` into a smart-router checkout at a release, under `cmd/lavaspecs-bootmatrix/`, and `go build` it there.

On a PR the boot matrix boots every chain, not only the ones the change reaches, when the change touches what the boot matrix measures: `compatibility.json`, `.github/ci/bootmatrix/main.go`, `spec_errors.yml`, `check_boot_matrix.sh`, `boot_matrix_scope.sh`, `affected_specs.sh` or `resolve_router_refs.sh` (`MEASURES` in `boot_matrix_scope.sh`). Such a change can break a chain whose spec it doesn't touch.

#### Required on `main`

`.github/rulesets/main.json` is the ruleset that makes these checks required on `main`. It requires every check above and `guard script self-tests` (`spec_guards.yml`), each pinned to GitHub Actions so that a commit status of the same name can't pass it. The guard self-tests run every guard script's test, `check_required_checks.py`'s among them (below). So a PR that breaks a guard, or lets another required check be skipped, can't merge. The one check they can't hold is their own: a PR that skips the `guard script self-tests` job (an `if:` that is false, say) reports it skipped, which GitHub counts as passed. That change is to a workflow under `.github/`, so the R&D code-owner review is the gate there. For the validator and the boot matrix it names the aggregates, `errors validator and write lock` and `boot matrix`, never a per-release `…, router v<N>` entry, whose name changes with each release. It also requires one approval, from a code owner (`CODEOWNERS`). GitHub enforces the ruleset a lava-specs admin applies, not this file:

```bash
# the first time
gh api --method POST repos/Magma-Devs/lava-specs/rulesets --input .github/rulesets/main.json
# after a change to the file: find the ruleset's id, then replace it
gh api repos/Magma-Devs/lava-specs/rulesets --jq '.[] | "\(.id) \(.name)"'
gh api --method PUT repos/Magma-Devs/lava-specs/rulesets/<id> --input .github/rulesets/main.json
```

A repository admin can merge a pull request the ruleset blocks (`bypass_actors`: the repository admin role, `bypass_mode: pull_request`, so a direct push to `main` stays blocked). Use it when a router release breaks the build, not a spec. `.github/ci/bootmatrix/main.go` and `.github/ci/writelock/main.go` call the router's internal Go APIs. A release that changes one of those APIs fails `boot matrix` or `errors validator and write lock` on every PR. No PR can pass until one `main.go` builds in both the first and the newest release the checks use. The bypass skips every rule in the ruleset, the code-owner approval included, so use it only for that case, and say on the PR which release broke which build.

`check_required_checks.py` keeps the file in step with the workflows; its test runs in the guard self-tests. Each check the file requires must be reported by exactly one job, in a workflow that runs on every pull request to `main` (no `paths` filter, and `synchronize` among its types), and the job must not be skippable: GitHub counts a skipped required check as passed, so a job with `needs` runs on `if: always()` or `if: !cancelled()`.

The three approval checks need an approval of the PR's current head from someone `.github/spec-owners.json` lists for the role: Idan, Nimrod or Avi. `CODEOWNERS` names Idan and Nimrod beside `@Magma-Devs/r-d`, which neither is in, so either one's approval also meets the code-owner review. Avi is in `@Magma-Devs/r-d`, so his approval meets it too. Once the ruleset is applied, a PR waits for each required check to report on its current head. A PR whose head predates these checks needs a new push, or a close and reopen.

**Create Spec** example:
<kbd>
  <img width="1300" height="917" alt="image" src="https://github.com/user-attachments/assets/c98cc2ae-5ed5-47b9-8984-e88979b76ddd" />
</kbd>

**Rerun phases via PR comment** (on the spec PR):
```
/rerun-probe    # Phase 8  (optional: mainnet=URL testnet=URL, or mainnet=use=PAID_RPC_1)
/rerun-review   # Phase 9
/rerun-fix      # Phase 10
/rerun-final    # Phase 11
/rerun-from 8   # re-run from phase N onward (8|9|10|11)
```

A command runs only when its author has write access to this repository and the PR's branch is in it, not in a fork. The agent reads only the comments the pipeline posted (`.github/scripts/pipeline_comments.sh`), so put a correction in the command itself, as free text after it.

> ⚠️ A URL passed inline to `/rerun-probe` (e.g. `mainnet=https://node/?key=...`) lands in the PUBLIC PR comment and run log. If it embeds a token/API key, treat it as leaked and rotate it after the run — or reference a stored secret instead (`mainnet=use=PAID_RPC_1`).

### Required GitHub secrets

| Secret | Required | Used for |
|---|---|---|
| `CLAUDE_CODE_OAUTH_TOKEN` | yes | Claude auth — generate with `claude setup-token` (expires, rotate periodically). Swap to `ANTHROPIC_API_KEY` if subscription quotas throttle. |
| `BOT_PAT` | yes | The bot account's fine-grained PAT, for this repository alone, with Contents and Pull requests: read and write. Opens the PR (so `pull_request` events fire), comments on it and pushes the fix pass. The agent does not get it. |
| `PAID_RPC_1` / `PAID_RPC_2` / `PAID_RPC_3` | no | Paid RPC node URLs for boot/probe (Phase 8). |
| `PAID_WS_1` | no | Paid WebSocket URL for subscription probing. |

One-time repo setup: Settings → Actions → General → Workflow permissions → enable **"Allow GitHub Actions to create and approve pull requests"**, and ensure the `create-spec` skill is present on `main`.
