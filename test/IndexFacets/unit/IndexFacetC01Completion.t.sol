// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import { SwapStep } from "../../../src/garden/facets/indexFacets/IIndex.sol";
import { SwapInstruction } from "src/interfaces/ISwapInstruction.sol";
import { IndexStorage } from "../../../src/garden/facets/indexFacets/IndexStorage.sol";
import { IndexFacet_DuplicatePool } from "../../../src/garden/facets/indexFacets/IndexBase.sol";
import { IndexFacetTestBase, IndexFacetHarness, MockERC20 } from "./IndexFacetTest.t.sol";

// New errors from the C01 completion brief (DECISIONS A23); declared locally so the tests
// compile before the implementation lands. Selectors depend only on name + types.
error IndexFacet_TooManySteps(uint256 steps, uint256 maxSteps);
error IndexFacet_StepBelowFairValue(uint256 index, uint256 valueSpentUsd8, uint256 valueReceivedUsd8);

/// @dev Harness with a scripted swap: each call burns `spend` of tokens[0] and mints `out` of
///      the last token, taken in order from a queue the test fills. Etched over the base harness
///      so every existing wrapper and storage slot is kept (only new slots are appended).
contract C01Harness is IndexFacetHarness {
    uint256[] public spends;
    uint256[] public outs;
    uint256 public legIdx;

    function pushLeg(uint256 spend, uint256 out) external {
        spends.push(spend);
        outs.push(out);
    }

    function swapScripted(SwapInstruction calldata ins) external {
        address tin = ins.tokens[0];
        address tout = ins.tokens[ins.tokens.length - 1];
        uint256 i = legIdx++;
        MockERC20(tin).setBalance(address(this), MockERC20(tin).balanceOf(address(this)) - spends[i]);
        MockERC20(tout).setBalance(address(this), MockERC20(tout).balanceOf(address(this)) + outs[i]);
    }
}

/// @notice C01 completion: public rebalance gets C1 (pool once per rebalance), C2 (step limit)
///         and C3 (per-step fair value, 55 bps). unwindAndDisconnect stays exactly as before.
///         Expected numbers come from the brief, hand-computed with the base prices
///         (WETH 3000e8, WBTC 60000e8, USDC 1e8).
contract IndexFacetC01CompletionTest is IndexFacetTestBase {
    C01Harness internal c;

    bytes32 internal constant NOOP_DEX = keccak256("TEST_DEX");
    bytes32 internal constant SCRIPT_DEX = keccak256("C01_SCRIPT_DEX");

    // 833_333 sat WBTC = $499.9998 -> 49_999_980_000 in USD 8 decimals, 499_999_800 raw USDC
    uint256 internal constant DRIFT_SATS = 833_333;
    uint256 internal constant DRIFT_VALUE_USD8 = 49_999_980_000;
    uint256 internal constant FAIR_USDC_OUT = 499_999_800;
    uint256 internal constant HALF_PCT_BELOW_OUT = 497_499_801; // FAIR * 0.995
    uint256 internal constant ONE_PCT_BELOW_OUT = 494_999_802; // FAIR * 0.99
    uint256 internal constant ONE_PCT_BELOW_USD8 = 49_499_980_200;

    // 55 bps of $100 = $0.55, so the minimum acceptable is $99.45 = 33_150_000_000_000_000 wei WETH
    uint256 internal constant HUNDRED_USDC = 100e6;
    uint256 internal constant HUNDRED_USD8 = 10_000_000_000;
    uint256 internal constant WETH_MIN_FOR_100 = 33_150_000_000_000_000;

    function setUp() public override {
        super.setUp();
        vm.etch(address(h), address(new C01Harness()).code);
        c = C01Harness(address(h));
        poolRegistry.setSwapSelector(SCRIPT_DEX, C01Harness.swapScripted.selector);
        facetRegistry.setModuleId(C01Harness.swapScripted.selector, keccak256("DEX"));
    }

    // ── helpers
    // ───────────────────────────────────────────────────────────

    function _pool(uint256 i) internal pure returns (address) {
        return address(uint160(0xC0100000 + i));
    }

    function _mk(
        bytes32 dexId,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOut,
        bool exactOutput,
        address pool
    )
        internal
        pure
        returns (SwapStep memory s)
    {
        s.dexId = dexId;
        s.instruction.amountIn = amountIn;
        s.instruction.amountOut = amountOut;
        s.instruction.exactOutput = exactOutput;
        s.instruction.tokens = new address[](2);
        s.instruction.tokens[0] = tokenIn;
        s.instruction.tokens[1] = tokenOut;
        s.instruction.pools = new address[](1);
        s.instruction.pools[0] = pool;
    }

    function _atTargetWithIntent() internal {
        h.setTokenBalance(address(weth), 2e18);
        h.setTokenBalance(address(wbtc), 6_666_667);
        h.setTokenBalance(address(usdc), 0);
        _connect();
        _createIntent();
    }

    /// @dev at-target intent, then WBTC drifts +$500 (the gap the turnover cap is sized from)
    function _wbtcDrift() internal {
        _atTargetWithIntent();
        h.setTokenBalance(address(wbtc), 6_666_667 + DRIFT_SATS);
    }

    /// @dev at-target intent, then WETH is short by the $99.45 and the garden holds $100 USDC
    function _wethShortWithUsdc() internal {
        _atTargetWithIntent();
        h.setTokenBalance(address(weth), 2e18 - WETH_MIN_FOR_100);
        h.setTokenBalance(address(usdc), HUNDRED_USDC);
    }

    function _noopStep(address tokenIn, address tokenOut, uint256 i) internal pure returns (SwapStep memory) {
        return _mk(NOOP_DEX, tokenIn, tokenOut, 0, 0, false, _pool(i));
    }

    function _sellDrift(uint256 out, address pool) internal returns (SwapStep memory) {
        c.pushLeg(DRIFT_SATS, out);
        return _mk(SCRIPT_DEX, address(wbtc), IndexStorage.USDC_ADDRESS, DRIFT_SATS, 0, false, pool);
    }

    // ── C1: each pool at most once per rebalance
    // ──────────────────────────

    // SPEC: C1
    function test_C1_reusedPoolAcrossSteps_reverts() public {
        _atTargetWithIntent();
        SwapStep[] memory steps = new SwapStep[](2);
        steps[0] = _noopStep(address(wbtc), IndexStorage.USDC_ADDRESS, 1);
        steps[1] = _noopStep(IndexStorage.USDC_ADDRESS, address(wbtc), 1);
        vm.expectRevert(abi.encodeWithSelector(IndexFacet_DuplicatePool.selector, _pool(1)));
        h.rebalance(steps);
    }

    // SPEC: C1
    function test_C1_distinctPoolsAcrossSteps_ok() public {
        _atTargetWithIntent();
        SwapStep[] memory steps = new SwapStep[](2);
        steps[0] = _noopStep(address(wbtc), IndexStorage.USDC_ADDRESS, 1);
        steps[1] = _noopStep(IndexStorage.USDC_ADDRESS, address(wbtc), 2);
        h.rebalance(steps);
        assertFalse(h.hasPendingIntent());
    }

    // SPEC: C1
    function test_C1_unwind_sharedPoolAcrossSteps_stillSucceeds() public {
        h.connectToIndexWithOnboarderExt(address(index), address(0));
        // honest unwind: both sells use the same hub pool, fair price
        c.pushLeg(1e18, 3000e6);
        c.pushLeg(1e7, 6000e6);
        SwapStep[] memory steps = new SwapStep[](2);
        steps[0] = _mk(SCRIPT_DEX, address(weth), IndexStorage.USDC_ADDRESS, 1e18, 0, false, _pool(9));
        steps[1] = _mk(SCRIPT_DEX, address(wbtc), IndexStorage.USDC_ADDRESS, 1e7, 0, false, _pool(9));
        h.unwindAndDisconnectExt(steps);
        assertFalse(h.isConnectedToIndexExt());
    }

    // SPEC: C1
    function test_C1_reusedPoolInLaterHopOfLaterStep_reverts() public {
        _atTargetWithIntent();
        SwapStep[] memory steps = new SwapStep[](3);
        steps[0] = _noopStep(address(wbtc), IndexStorage.USDC_ADDRESS, 1);
        steps[1] = _noopStep(IndexStorage.USDC_ADDRESS, address(wbtc), 2);
        // 2-hop step whose SECOND pool is step 0's pool: kills previous-step-only, first-pool-only
        // and hop-0-only checks
        steps[2] = _mk(NOOP_DEX, address(wbtc), IndexStorage.USDC_ADDRESS, 0, 0, false, _pool(3));
        steps[2].instruction.tokens = new address[](3);
        steps[2].instruction.tokens[0] = address(wbtc);
        steps[2].instruction.tokens[1] = address(weth);
        steps[2].instruction.tokens[2] = IndexStorage.USDC_ADDRESS;
        steps[2].instruction.pools = new address[](2);
        steps[2].instruction.pools[0] = _pool(3);
        steps[2].instruction.pools[1] = _pool(1);
        vm.expectRevert(abi.encodeWithSelector(IndexFacet_DuplicatePool.selector, _pool(1)));
        h.rebalance(steps);
    }

    /// @dev WETH excess of 1e15 + 1 wei (worth 300_000_000.0000003 in USD8) sold for `out` raw USDC
    function _sellWethExcess(uint256 out) internal returns (SwapStep[] memory steps) {
        _atTargetWithIntent();
        h.setTokenBalance(address(weth), 2e18 + 1e15 + 1);
        c.pushLeg(1e15 + 1, out);
        steps = new SwapStep[](1);
        steps[0] = _mk(SCRIPT_DEX, address(weth), IndexStorage.USDC_ADDRESS, 1e15 + 1, 0, false, _pool(1));
    }

    // SPEC: C3
    function test_C3_valueSpentRoundsUp() public {
        // spend 300_000_000.0000003 rounds UP to 300_000_001 (a Floor mutant reports 300_000_000)
        SwapStep[] memory steps = _sellWethExcess(2_970_000); // $2.97 = 297_000_000
        vm.expectRevert(abi.encodeWithSelector(IndexFacet_StepBelowFairValue.selector, 0, 300_000_001, 297_000_000));
        h.rebalance(steps);
    }

    // SPEC: C3
    function test_C3_requiredMinimumRoundsUp() public {
        // 300_000_001 * 9945 / 10_000 = 298_350_000.9945: minimum rounds UP to 298_350_001, so a
        // received value of exactly the floored 298_350_000 (2_983_500 raw USDC) must revert
        SwapStep[] memory steps = _sellWethExcess(2_983_500);
        vm.expectRevert(abi.encodeWithSelector(IndexFacet_StepBelowFairValue.selector, 0, 300_000_001, 298_350_000));
        h.rebalance(steps);
    }

    // SPEC: C3
    function test_C3_requiredMinimumRoundedUp_exactlyAtMinimumPasses() public {
        // 2_983_501 raw USDC = 298_350_100 >= 298_350_001: passes (non-USDC input leg, 55 bps)
        SwapStep[] memory steps = _sellWethExcess(2_983_501);
        h.rebalance(steps);
        assertFalse(h.hasPendingIntent());
    }

    // ── C2: steps <= MAX_STEPS_PER_TOKEN (2) x intent symbols ─────────────

    // SPEC: C2
    function test_C2_exactlyTwoPerToken_ok() public {
        _atTargetWithIntent();
        (,, bytes32[] memory syms,) = h.getPendingIntent();
        assertEq(syms.length, 2); // WETH + WBTC -> max 4
        SwapStep[] memory steps = new SwapStep[](4);
        for (uint256 i = 0; i < 4; i++) {
            steps[i] = i % 2 == 0
                ? _noopStep(address(wbtc), IndexStorage.USDC_ADDRESS, i)
                : _noopStep(IndexStorage.USDC_ADDRESS, address(wbtc), i);
        }
        h.rebalance(steps);
        assertFalse(h.hasPendingIntent());
    }

    // SPEC: C2
    function test_C2_oneMoreThanLimit_reverts() public {
        _atTargetWithIntent();
        SwapStep[] memory steps = new SwapStep[](5);
        for (uint256 i = 0; i < 5; i++) {
            steps[i] = i % 2 == 0
                ? _noopStep(address(wbtc), IndexStorage.USDC_ADDRESS, i)
                : _noopStep(IndexStorage.USDC_ADDRESS, address(wbtc), i);
        }
        vm.expectRevert(abi.encodeWithSelector(IndexFacet_TooManySteps.selector, 5, 4));
        h.rebalance(steps);
    }

    // ── C3: per-step fair value, 55 bps
    // ───────────────────────────────────

    // SPEC: C3
    function test_C3_halfPercentBelowFair_passes() public {
        _wbtcDrift();
        SwapStep[] memory steps = new SwapStep[](1);
        steps[0] = _sellDrift(HALF_PCT_BELOW_OUT, _pool(1));
        h.rebalance(steps);
        assertFalse(h.hasPendingIntent());
        assertEq(wbtc.balanceOf(address(h)), 6_666_667);
    }

    // SPEC: C3
    function test_C3_onePercentBelowFair_reverts() public {
        _wbtcDrift();
        SwapStep[] memory steps = new SwapStep[](1);
        steps[0] = _sellDrift(ONE_PCT_BELOW_OUT, _pool(1));
        vm.expectRevert(
            abi.encodeWithSelector(IndexFacet_StepBelowFairValue.selector, 0, DRIFT_VALUE_USD8, ONE_PCT_BELOW_USD8)
        );
        h.rebalance(steps);
    }

    // SPEC: C3
    function test_C3_badStepOneThenGenerousStepTwo_revertsAtStepOne() public {
        _wbtcDrift();
        SwapStep[] memory steps = new SwapStep[](2);
        steps[0] = _sellDrift(ONE_PCT_BELOW_OUT, _pool(1));
        // generous: 1 USDC buys 3000 sat (fair is ~1666), would net-offset step 1 if only totals were checked
        c.pushLeg(1e6, 3000);
        steps[1] = _mk(SCRIPT_DEX, IndexStorage.USDC_ADDRESS, address(wbtc), 1e6, 0, false, _pool(2));
        vm.expectRevert(
            abi.encodeWithSelector(IndexFacet_StepBelowFairValue.selector, 0, DRIFT_VALUE_USD8, ONE_PCT_BELOW_USD8)
        );
        h.rebalance(steps);
    }

    // SPEC: C3
    function test_C3_exactOutputOverspend_measuredByRealSpend() public {
        _wbtcDrift();
        // max spend 833_333 sat ($499.9998) is fully used for an exact $480: 4% below fair
        c.pushLeg(DRIFT_SATS, 480_000_000);
        SwapStep[] memory steps = new SwapStep[](1);
        steps[0] = _mk(SCRIPT_DEX, address(wbtc), IndexStorage.USDC_ADDRESS, DRIFT_SATS, 480_000_000, true, _pool(1));
        vm.expectRevert(
            abi.encodeWithSelector(IndexFacet_StepBelowFairValue.selector, 0, DRIFT_VALUE_USD8, 48_000_000_000)
        );
        h.rebalance(steps);
    }

    // SPEC: C3
    function test_C3_exactOutputUnderspend_measuredByRealSpendNotDeclaredMax() public {
        _wbtcDrift();
        // declared max 500_000 sat ($300) but only 416_667 sat ($250.0002) is really spent for a
        // fair $250.0002: passes. Judging by the declared max would see ~17% below fair.
        c.pushLeg(416_667, 250_000_200);
        SwapStep[] memory steps = new SwapStep[](2);
        steps[0] = _mk(SCRIPT_DEX, address(wbtc), IndexStorage.USDC_ADDRESS, 500_000, 250_000_200, true, _pool(1));
        // second half of the drift, fair: 416_666 sat -> 249_999_600
        c.pushLeg(416_666, 249_999_600);
        steps[1] = _mk(SCRIPT_DEX, address(wbtc), IndexStorage.USDC_ADDRESS, 416_666, 0, false, _pool(2));
        h.rebalance(steps);
        assertEq(wbtc.balanceOf(address(h)), 6_666_667);
    }

    // SPEC: C3
    function test_C3_usdcLeg_belowMinimumByOneUnit_reverts() public {
        _wethShortWithUsdc();
        // USDC priced 1e8, 6 decimals: $100 spent = 10_000_000_000. One wei under the
        // $99.45 minimum (rounded against the caller) -> received 9_944_999_999
        c.pushLeg(HUNDRED_USDC, WETH_MIN_FOR_100 - 1);
        SwapStep[] memory steps = new SwapStep[](1);
        steps[0] = _mk(SCRIPT_DEX, IndexStorage.USDC_ADDRESS, address(weth), HUNDRED_USDC, 0, false, _pool(1));
        vm.expectRevert(abi.encodeWithSelector(IndexFacet_StepBelowFairValue.selector, 0, HUNDRED_USD8, 9_944_999_999));
        h.rebalance(steps);
    }

    // SPEC: C3
    function test_C3_usdcLeg_exactlyAtMinimum_passes() public {
        _wethShortWithUsdc();
        c.pushLeg(HUNDRED_USDC, WETH_MIN_FOR_100);
        SwapStep[] memory steps = new SwapStep[](1);
        steps[0] = _mk(SCRIPT_DEX, IndexStorage.USDC_ADDRESS, address(weth), HUNDRED_USDC, 0, false, _pool(1));
        h.rebalance(steps);
        assertFalse(h.hasPendingIntent());
    }

    // SPEC: C3
    function test_C3_unwind_belowFairStep_unchanged() public {
        h.connectToIndexWithOnboarderExt(address(index), address(0));
        // WETH sold 1% below fair ($30 of the $10_000 NAV = 0.3%): inside the unwind's own
        // 0.5% guard, so it must still succeed (the per-step check is rebalance-only)
        c.pushLeg(1e18, 2970e6);
        c.pushLeg(1e7, 6000e6);
        SwapStep[] memory steps = new SwapStep[](2);
        steps[0] = _mk(SCRIPT_DEX, address(weth), IndexStorage.USDC_ADDRESS, 1e18, 0, false, _pool(1));
        steps[1] = _mk(SCRIPT_DEX, address(wbtc), IndexStorage.USDC_ADDRESS, 1e7, 0, false, _pool(2));
        h.unwindAndDisconnectExt(steps);
        assertFalse(h.isConnectedToIndexExt());
        assertEq(h.getTokenBalance(IndexStorage.USDC_ADDRESS), 1000e6 + 2970e6 + 6000e6);
    }
}
