# Audit Remediation Status — Vinay OnChain Audits (200c711)

| Item | Value |
|---|---|
| Source review | Vinay OnChain Audits, v1 Core Security Assessment, draft v0.1 (16 Oct 2026) |
| Audited commit | `200c711` |
| Baseline before this remediation | `4af5d77` |
| Branch | First round merged to `main` via PR #78 (`3253c26`); C01/I04 completion on `audit/c01-complete` |
| Remediation date | 26 October 2026; C01 and I04 completed 13 December 2026 |
| Scope | All 18 findings in the report, including the open/partial findings called out in the review's prioritised action list |

This document records how each of the 18 findings in the report was remediated, with the
fix commits and the tests that prove each fix. It supplements, and does not replace, the
report itself. The review's own status table (referenced below) is a point-in-time snapshot
of `4af5d77`.

---

## 1. Status summary

| ID | Status in report (`200c711`) | Review status at `4af5d77` | Status after remediation | Commit |
|---|---|---|---|---|
| C01 | Open | Partial | **Addressed** — per-step hop cap, path-shape checks, circular-swap rejection; on public rebalance: each pool once per rebalance, step cap (2 × intent tokens), per-step oracle fair-value floor | `17a31bb`, `2cf0af4`, `e3b297f`, `8bb88cf` |
| C02 | Open | Addressed for new gardens | **Addressed (hardened)** — tracked approvals, `revokeTokens`, transfer-time clearing, layout-version validation | `3879c0d`, `7cc51fe` |
| H01 | Open | Addressed | **Addressed** — Pre-session allowances let the owner bypass all fees: fixed as recommended | `ad03c66` |
| H02 | Open | Addressed | **Addressed** — Owner-chosen index registries let the owner settle zero fees: fixed as recommended | `ad03c66` |
| H03 | Open | Addressed | **Addressed** — All-empty batch wedges `cumulativeRebalance` forever: fixed as recommended | `ad03c66` |
| H04 | Open | Addressed | **Addressed** — Anyone can move 0.5%/day into a non-index token: fixed as recommended | `ad03c66` |
| M01 | Open | Addressed | **Addressed** — Failed Rebalancer payouts redistributed to next batch and captured: fixed as recommended | `ad03c66` |
| M02 | Open | Addressed | **Addressed** — Owner parks value in a non-index token to settle zero fees: fixed as recommended | `ad03c66` |
| M03 | Open | Addressed | **Addressed** — Cursor reset skips the 24h cooldown: fixed as recommended | `ad03c66` |
| M04 | Open | Open | **Addressed** — `INACTIVE` halts `cumulativeRebalance` | `64aa35d` |
| M05 | Open | Open | **Addressed** — empty step sets revert before any state change; a rebalance of a Garden whose components were all already inside the 2% band no longer starts the 24h cooldown (auditor's second option) | `17a31bb`, `f563173` |
| L02 | Open | Open | **Addressed** — selectors moved to another module are not removed | `cd1cb69` |
| L03 | Open | Open | **Addressed** — live owner getters + ownership-indexed views | `bc5a6bf` |
| I02 | Open | Open | **Addressed** — registration rejects non-8-decimal feeds | `bc5a6bf` |
| I01 | Open | Addressed | **Addressed** — PT approved to the router before the sale and reset to 0 after; regression test added | `ad03c66`, `8ed96f1` |
| I03 | Open | Open | **Addressed** — Camelot exact-output ABI/path and Algebra fee/TWAP reads corrected; router allowance reset to 0 after every exact-output swap; single-hop fork-validated | `b45afa5`, `705338c`, `83b6260` |
| I04 | Open | Open | **Addressed and fork-validated** — Uniswap V3 exact-output path reversed; single- and multi-hop exact-output swaps pass against the live Uniswap V3 router on an Arbitrum fork; router allowance reset to 0 after every exact-output swap | `b45afa5`, `f9cb561`, `83b6260` |
| L01 | Open | Addressed, liveness trade-off | **Addressed** — strict reads revert on stale or deviation-rejected prices, as recommended; the resulting pause of disconnects during a feed outage is an accepted, documented policy | `ad03c66` + `docs/OPERATIONAL_RUNBOOK.md` |

At the baseline the review counted 10 addressed, 1 partial, and 7 open. After this
remediation, all 18 findings are addressed. Recommendations from the report that were deliberately not
adopted are listed with their reasons in section 5. No finding is silently marked closed.
Findings already addressed at `4af5d77` (H01, H02, H03, H04, M01, M02, M03, I01)
were not changed except where a shared code path required it.

---

## 2. Per-finding remediation

### C01 — Rebalance churn through a single pool

**Change.** `IndexBase._executeSwapSteps` now validates every swap step before
execution:

- `tokens.length == pools.length + 1` (one pool per hop; rejects empty paths);
- `MAX_HOPS_PER_STEP = 4`;
- no pool may appear twice within the same step;
- the step's first and last tokens may not be identical.

The existing cumulative turnover cap (1.5× the weight gap) remains the notional
bound. Together, these checks bound the number of fee-paying hops per unit of
declared notional and block the direct `A → B → A` round trip.

**Tests.** `test/IndexFacets/unit/IndexFacetTest.t.sol` covers the hop cap, duplicate
pools within a step, circular endpoints, malformed path lengths, and the turnover-cap
cases.

**Completion (13 December 2026, `2cf0af4`, comments `e3b297f`, `8bb88cf`).** The
residual accepted on 26 October is closed. The public `rebalance(steps)` path now also
enforces:

- **Each pool at most once per rebalance**, across all hops of all steps
  (`IndexFacet_DuplicatePool`).
- **At most 2 × the intent's token count of steps** (`IndexFacet_TooManySteps`).
- **Per-step fair value.** Each step must return at least 99.45% (55 bps = 0.3% fee +
  0.25% slippage allowance) of the value it actually spent, both sides measured by
  balance change and priced at the rebalance's cached oracle prices, rounded against
  the caller (`IndexFacet_StepBelowFairValue`). The caller's own `amountOut` can only
  tighten this. A caller can no longer route through bad pools or sandwich their own
  rebalance step by step; the final 0.5% value-loss guard remains as the outer bound.

The owner-only `unwindAndDisconnect` is deliberately unchanged: honest sell-to-USDC
routes share hub pools, and no third party can call it. Empty unwind step arrays are
still permitted; `unwindAndDisconnect` then relies on its residue check, which reverts
if any non-USDC component remains.

**Completion tests.** `test/IndexFacets/unit/IndexFacetC01Completion.t.sol` (pool reuse
across steps including a later hop, step-cap boundary, fair-value boundaries, exact-output
real spend, USDC legs, rounding direction, unwind unchanged) and
`test_rebalance_turnoverCap_countsBothSidesOfGap` (the turnover cap is about 3× the
one-way trade between two components and about 1.5× for a trade against USDC).

### C02 — Former owner allowance survives ownership transfer

**Change.**

- New `ApproveStorage` diamond storage tracks every `(token, spender)` pair
  granted through `ApproveFacet.approveTokens`.
- `ApproveFacet.revokeTokens(tokens, spender)` zeroes allowances and clears the
  tracked entries. It accepts any non-zero spender, so it can revoke a retired
  Rebalancer or a legacy arbitrary spender.
- `OwnershipBase._transferOwnership` clears every tracked approval before writing
  the new owner. Clearing is fail-closed: a token that rejects the zero approval
  blocks the transfer until the old owner cleans up.
- `storage-registry.json` registers the new `ApproveStorage` layout, and
  `UpgradeBase` validates its layout version during upgrades (`7cc51fe`). The
  version is initialised on the first `approveTokens` call.

**Tests.** `test/garden/utilityFacets/ApproveFacet.t.sol` covers grant/revoke,
re-approval, zero-address rejection, transfer-time clearing, and the former owner
being unable to pull after transfer.
`test/garden/facets/baseFacets/upgrade/unit/Upgrade.t.sol` corrupts
the stored `ApproveStorage` layout version and asserts the upgrade reverts with
`UpgradeFacet_StorageLayoutMismatch`. Storage collision and registry scripts pass.

**Migration note.** Allowances granted by a facet that predates `ApproveStorage`
are not enumerable on-chain. Before upgrading a garden that was deployed under the
old facet, the owner must sweep known spenders with
`revokeTokens(tokens, oldSpender)`. Treat any garden with an unknown pre-upgrade
allowance as at risk. After an ownership transfer the new owner must re-approve the
canonical Rebalancer; the transfer intentionally clears that allowance too.

### M04 — INACTIVE does not stop `cumulativeRebalance`

**Change.** `Rebalancer` stores an immutable `IProtocolStatus PROTOCOL_STATUS`
(final constructor argument, zero address rejected). `cumulativeRebalance` reverts
with `Rebalancer_ProtocolInactive` when the status is `INACTIVE`. `UPGRADES_DISABLED`
is treated as an active protocol and does not block rebalances.

**Tests.** `test/rebalancer/unit/RebalancerTest.t.sol` covers an inactive first
call, a pause between batches (cursor does not advance; the round resumes after
reactivation), `UPGRADES_DISABLED`, and the zero-address constructor guard.

**Residual.** The check runs at the start of each `cumulativeRebalance` call. A
batch already executing is not interrupted mid-call; the next batch call is
blocked. The cursor/round state is not advanced while paused.

### M05 — Empty rebalance burns the cooldown

**Change.** `_rebalance` reverts with `IndexFacet_EmptyRebalance` when
`steps.length == 0`. The check is placed after the existing intent, block-delay,
interval, and expiry guards, before any swap or state-clearing work, so the pending
intent and `lastRebalanceTimestamp` are untouched.

**Tests.** `test/IndexFacets/unit/IndexFacetTest.t.sol` asserts the revert and that
the intent/cooldown state is unchanged.

**Accepted residual.** A structurally valid but economically negligible step (for
example a 1-wei exact-input swap with `amountOut = 0`) still passes the empty-step
check and can clear the intent and start the 24-hour cooldown when the garden is
already within the 2% `BALANCE_THRESHOLD_BPS`. If the garden is outside that band,
the dust step fails `_verifyBalancesMatchTargets` and the transaction reverts
without changing state. This is the same griefing shape as the original M05, but
its effect is limited to gardens that are already within tolerance. A minimum
turnover rule would change the semantics for legitimate small rebalances and was
not added; revisit it if the 2% balance threshold is widened.

### L02 — Selector moved between modules bricks `upgrade()`

**Change.** `UpgradeBase._collectRemovedSelectors` now consults `FacetRegistry`
before emitting a diamond `Remove`. If a selector is still registered to any module
(including `BASE_MODULE`), it is skipped; only selectors fully unregistered from
the registry are removed from the diamond.

**Tests.** `test/garden/facets/baseFacets/upgrade/unit/Upgrade.t.sol` adds a
registry-move regression. A negative control against the old code reproduces the
permanent revert.

**Residual.** This is a pre-deployment fix. A garden that already entered the
broken state under the old facet cannot be repaired by calling the reverting
`upgrade()` path; deployment/migration must ensure no garden is in that state.

### L03 — Factory owner getters return the creator forever

**Change.**

- `getGardenOwner` and `getGardenInfo` read `IERC173(garden).owner()` live, falling
  back to the creator record only if the garden no longer exposes `owner()`.
- New `getGardensOwnedBy(user)` and `getGardensOwnedByCount(user)` enumerate
  gardens by current owner.
- `getUserGardens`, `getUserGardenCount`, `getUserGardensByType`, and
  `getUserGardensByTypeCount` remain creator-indexed; their interface
  documentation now says so explicitly.

**Tests.** `test/factory/unit/GardenTypeViews.t.sol` covers transfer visibility,
live owner enumeration, and the creation-time index semantics.

### I02 — Non-8-decimal feed inflates component value

**Change.** `IndexComponentRegistry.registerComponents` rejects any feed whose
`decimals()` is not exactly 8 with
`IndexComponentRegistry__InvalidPriceFeedDecimals`. The registry stores the
validated value.

**Tests.** `test/indices/unit/IndexComponentRegistry.t.sol` covers the rejection;
mock feeds and valuation fixtures were normalised to 8 decimals.

**Deployment gate.** Existing registry entries are not revalidated by the
registration gate. A migration/upgrade must verify every already-registered
component reports 8 decimals (or re-register it) before enabling valuation.

### I03 — Camelot V3 exact-output ABI

**Change.** The Camelot exact-output-single call now uses the router's 8-field ABI
with `uint24 fee`. The fee is read from the Algebra pool's `globalState()` third
field, not Uniswap V3's `fee()`, which the deployed Camelot pools do not implement.
The multi-hop exact-output path is encoded in reverse (`tokenOut … tokenIn`) for
the router. Quotes now also read the dynamic fee from `globalState()` and the TWAP
from `getTimepoints()` (the Algebra equivalent of `observe()`), so the quote path
no longer reverts on the deployed pools.

**Tests.** `test/garden/utilityFacets/arbitrumOne/camelotV3/CamelotV3PathEncoding.t.sol`
asserts the selector, struct field order, reversed path encoding, and the
`globalState()`/`getTimepoints()` reads.
`test/garden/utilityFacets/arbitrumOne/fork/DexFacetFork.t.sol` executes a real
exact-output single-hop WETH→USDC swap and a quoted exact-input swap against the
canonical Camelot V3 pool on an Arbitrum One fork; both pass.

### I04 — Uniswap V3 exact-output path order

**Change.** Both Arbitrum One and Ethereum `UniswapV3Base` encode exact-output
paths in reverse (`tokenN, feeN-1, …, token0`). Exact-input encoding is unchanged.

**Tests.** `test/garden/utilityFacets/arbitrumOne/uniswapV3/UniswapV3PathEncoding.t.sol`
and the Ethereum equivalent assert the reversed encoding.

**Fork validation (13 December 2026, `f9cb561`).**
`test/garden/utilityFacets/arbitrumOne/fork/DexFacetFork.t.sol` now runs real Uniswap V3
exact-output swaps on an Arbitrum One fork: single-hop and multi-hop (USDC → WETH → ARB),
each receiving exactly the requested output within the maximum input, plus too-low-maximum
reverts for both. Pools come from the Uniswap factory and expected values from live quotes.

### L01 — Stale-feed liveness policy

**Decision.** Accept the exit freeze. Strict reads must not price a connection,
deposit, fee settlement, or exit from a stale or deviation-rejected record. During
a feed outage the affected operations revert until a fresh round lands or the DAO
force-resyncs. This is documented, with monitoring and recovery steps, in
[`docs/OPERATIONAL_RUNBOOK.md`](./OPERATIONAL_RUNBOOK.md).

No code change was made for L01 in this remediation; the strict-read behaviour was
already present at `4af5d77`. The policy choice is the remediation.

---

## 3. Verification

Targeted suites run on the merged branch:

| Suite | Result |
|---|---|
| Full non-fork suite (`--no-match-path 'test/{e2e,rebalancer/fork}/**'`) | 919 passed, 0 failed, 4 skipped |
| `test/IndexFacets/**` | 121 passed |
| `test/rebalancer/unit/**` | 80 passed |
| `test/rebalancer/fuzz/**` | 19 passed |
| `test/rebalancer/invariant/**` | 10 passed |
| `test/factory/**` | 113 passed |
| `test/indices/**` | 78 passed, 1 skipped |
| `test/garden/utilityFacets/**` | 25 passed, 3 skipped |
| `test/garden/utilityFacets/ApproveFacet.t.sol` | 15 passed |
| `test/garden/utilityFacets/arbitrumOne/camelotV3/CamelotV3PathEncoding.t.sol` | 6 passed |
| `test/garden/facets/baseFacets/upgrade/**` | 51 passed |
| `test/fizz/**` | 6 passed |
| Camelot V3 live fork (`testFork_CamelotV3_ExactOutputSingle`, `testFork_CamelotV3_SwapWithDeadlineZero`) | 2 passed |
| `test/check_storage_slot_collisions.sh src/` | pass |
| `test/check_storage_registry.sh` | pass |
| `forge fmt --check` on changed Solidity files | pass |

Fork tests (`test/rebalancer/fork/**`) and the E2E simulation were not run here
because they require an RPC endpoint / the `e2e` profile. They compile as part of
`forge build`. The two Camelot V3 fork tests listed above were run explicitly with
`RPC_URL_ARBITRUM=https://arb1.arbitrum.io/rpc`; the remaining fork tests skip
without that variable.

The full non-fork suite was run before the final three additive tests (the
`ApproveFacet` layout-version test and the two Camelot pool-state tests). Those
suites pass separately as listed above; the full-suite row is otherwise
representative of the final tree.

Reproduce with:

```bash
forge build
forge test --match-path 'test/IndexFacets/**'
forge test --match-path 'test/rebalancer/unit/**'
forge test --match-path 'test/rebalancer/fuzz/**'
forge test --match-path 'test/rebalancer/invariant/**'
forge test --match-path 'test/factory/**'
forge test --match-path 'test/indices/**'
forge test --match-path 'test/garden/utilityFacets/**'
forge test --match-path 'test/garden/utilityFacets/arbitrumOne/camelotV3/*.t.sol'
forge test --match-path 'test/garden/facets/baseFacets/upgrade/**'
forge test --match-path 'test/fizz/**'
RPC_URL_ARBITRUM=https://arb1.arbitrum.io/rpc forge test \
  --match-path 'test/garden/utilityFacets/arbitrumOne/fork/DexFacetFork.t.sol' \
  --match-test 'testFork_CamelotV3_(SwapWithDeadlineZero|ExactOutputSingle)'
bash test/check_storage_slot_collisions.sh src/
bash test/check_storage_registry.sh
```

---

## 4. Deployment checklist

1. Deploy `Rebalancer` with the new final `protocolStatus` argument.
2. Deploy the new `ApproveFacet` and register `ApproveStorage` (already in
   `storage-registry.json`).
3. For any garden upgraded from an older facet, enumerate known `Approval` logs
   and call `revokeTokens(tokens, oldSpender)` for every non-canonical spender.
4. Verify every registered price feed reports 8 decimals before enabling
   valuation; the registration gate does not retroactively validate entries.
5. Run the Uniswap V3 exact-output fork route before enabling it. The Camelot V3
   exact-output single-hop and quote paths were validated on a live Arbitrum fork.
6. Confirm `ProtocolStatus` ownership and pause runbook with the DAO; `INACTIVE`
   blocks all garden calls, not only rebalances.

---

## 5. Remaining risk register

| Risk | Status | Owner / trigger |
|---|---|---|
| C02 legacy allowances not enumerable | Not applicable | No Gardens exist; V1 launches as a fresh deployment |
| L01 exit freeze during stale feeds | Accepted policy | Operations runbook |
| I03/I04 fork validation | Both fork-validated | — |
| L02 already-bricked gardens cannot be repaired on-chain | Not applicable | No Gardens exist; V1 launches as a fresh deployment |
| DAO key / timelock centralisation (review §4.4) | Out of scope of this remediation | Governance deployment |

**Recommendations not adopted, with reasons.**

| Finding | Recommendation | Decision and reason |
|---|---|---|
| H03 | Skip a batch instead of reverting on excessive value loss | Not adopted: a revert cannot move funds wrongly, while a skip would let a loss-making batch continue. |
| H03 | Minimum Garden value to connect | Deferred: the threshold will be set from the minimum-Garden-size simulation (gas, fees, rebalance frequency) rather than guessed. |
| L01 | Optional sequencer-uptime check | Scheduled with the price-safety work on single-Garden rebalance. |
| I03 | Multi-hop Camelot exact-output fork test | Planned; single-hop is fork-validated and the multi-hop encoding is unit-tested. |

---

---

## 6. Review action-list closure

| Priority | Action | Status |
|---|---|---|
| P0 | Re-test C01 with nonzero gap and long multi-hop path; add per-hop accounting or hop/pool cap | **Closed** — hop cap, circular rejection, pool once per rebalance, step cap, per-step fair value; tests added |
| P0 | Fix M04 and M05 | **Closed** |
| P0 | Fix L02 before deployment | **Closed** |
| P1 | Add `revokeTokens` and clear allowances on `transferOwnership` | **Closed** |
| P1 | Fix L03 and I02 | **Closed** |
| P2 | Decide the L01 liveness policy and document it | **Closed** — option (a) accepted and documented |
| P2 | Fix I03/I04 before enabling exact-output | **Closed** — I03 and I04 both fork-validated |
| P2 | Request a retest addendum and a PoC repository link | External action; not a code change |
