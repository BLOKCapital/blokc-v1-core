// SPDX-License-Identifier: MIT
pragma solidity 0.8.31;

import { SwapStep } from "../../../src/garden/facets/indexFacets/IIndex.sol";
import { IndexStorage } from "../../../src/garden/facets/indexFacets/IndexStorage.sol";
import { IndexFacetTestBase } from "./IndexFacetTest.t.sol";
import { C01Harness } from "./IndexFacetC01Completion.t.sol";

/// @notice R2 (M05, auditor's second option): a rebalance that starts with every intent token
///         inside its 2% band succeeds but does NOT start the 24h cooldown; any token outside the
///         band keeps today's behaviour. Fixture values: WETH 3000e8, WBTC 60000e8, USDC 1e8, 60/40.
contract IndexFacetR2CooldownTest is IndexFacetTestBase {
    C01Harness internal c;
    bytes32 internal constant SCRIPT_DEX = keccak256("R2_SCRIPT_DEX");

    function setUp() public override {
        super.setUp();
        vm.etch(address(h), address(new C01Harness()).code);
        c = C01Harness(address(h));
        poolRegistry.setSwapSelector(SCRIPT_DEX, C01Harness.swapScripted.selector);
        facetRegistry.setModuleId(C01Harness.swapScripted.selector, keccak256("DEX"));
    }

    function _atTarget() internal {
        h.setTokenBalance(address(weth), 2e18);
        h.setTokenBalance(address(wbtc), 6_666_667);
        h.setTokenBalance(address(usdc), 0);
    }

    // SPEC: R2
    function test_R2_inBandGarden_rebalanceSucceeds_cooldownNotStarted() public {
        _atTarget();
        _connect();
        _createIntent();
        h.rebalance(_buildNoOpSwapSteps());
        assertFalse(h.hasPendingIntent());
        assertEq(h.getLastRebalanceTimestamp(), 0);
        assertFalse(h.isRebalancing());
    }

    // SPEC: R2
    function test_R2_inBandGarden_newIntentAllowedAfterIntentInterval() public {
        _atTarget();
        _connect();
        _createIntent();
        h.rebalance(_buildNoOpSwapSteps());
        vm.warp(block.timestamp + IndexStorage.INTENT_INTERVAL + 1);
        h.rebalanceIntent(); // no 24h wait: the rebalance cooldown was never started
        assertTrue(h.hasPendingIntent());
    }

    // SPEC: R2
    function test_R2_outOfBandGarden_cooldownStartsAsToday() public {
        _atTarget();
        _connect();
        _createIntent();
        h.setTokenBalance(address(wbtc), 6_666_667 + 833_333); // WBTC +$500 (7.5% over its target)
        c.pushLeg(833_333, 499_999_800); // fair sale of the excess for USDC
        SwapStep[] memory steps = new SwapStep[](1);
        steps[0].dexId = SCRIPT_DEX;
        steps[0].instruction.amountIn = 833_333;
        steps[0].instruction.tokens = new address[](2);
        steps[0].instruction.tokens[0] = address(wbtc);
        steps[0].instruction.tokens[1] = IndexStorage.USDC_ADDRESS;
        steps[0].instruction.pools = new address[](1);
        steps[0].instruction.pools[0] = address(0xA2A2);
        h.rebalance(steps);
        assertFalse(h.hasPendingIntent());
        assertEq(h.getLastRebalanceTimestamp(), block.timestamp);
    }
}
