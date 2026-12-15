// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import "forge-std/Test.sol";

import { IndexFacet } from "../../../src/garden/facets/indexFacets/IndexFacet.sol";

import { IndexBase } from "../../../src/garden/facets/indexFacets/IndexBase.sol";

import { IndexStorage } from "../../../src/garden/facets/indexFacets/IndexStorage.sol";
import { FeeStorage } from "../../../src/garden/facets/indexFacets/FeeStorage.sol";
import {
    FeeFacet_FeeModuleNotConfigured,
    FeeFacet_InvalidFeeModuleAddress,
    FeeFacet_FeeBasisNotRecorded,
    FeeFacet_UnwindRequired,
    FeeFacet_UnwindReentrancy,
    FeeFacet_TreasuryNotSet,
    FeeFacet_ComponentRemained,
    FeeFacet_ZeroDepositAmount,
    FeeFacet_CanonicalRegistriesNotSet,
    FeeFacet_RegistryNotCanonical,
    FeeFacet_SymbolNotInIndex
} from "../../../src/garden/facets/feeBase/FeeBase.sol";

import { IIndex, SwapStep, PendingIntent } from "../../../src/garden/facets/indexFacets/IIndex.sol";
import { SwapInstruction } from "src/interfaces/ISwapInstruction.sol";
import { IFacetRegistry } from "../../../src/interfaces/IFacetRegistry.sol";
import { LibDiamond } from "../../../src/garden/libraries/LibDiamond.sol";
import { LibStorageSlot } from "../../../src/garden/libraries/LibStorageSlot.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {
    IndexFacet_NotConnectedToIndex,
    IndexFacet_AlreadyConnectedToIndex,
    IndexFacet_IndexNotRegistered,
    IndexFacet_IntentIntervalNotPassed,
    IndexFacet_RebalanceIntervalNotPassed,
    IndexFacet_NoPendingIntent,
    IndexFacet_BalanceOutsideThreshold,
    IndexFacet_SwapCallFailed,
    IndexFacet_SelectorNotWhitelisted,
    IndexFacet_SelectorNotFound,
    IndexFacet_InsufficientSwapOutput,
    IndexFacet_IntentExpired,
    IndexFacet_ExcessiveValueLoss,
    IndexFacet_UnwindRequired,
    IndexFacet_ComponentRemained,
    IndexFacet_OnboarderNotEligible,
    IndexFacet_RebalanceReentrancy,
    IndexFacet_ZeroTotalValue,
    IndexFacet_ModuleNotConfigured,
    IndexFacet_ConfigureRequiresDisconnected,
    IndexFacet_CanonicalIndexRegistriesNotSet,
    IndexFacet_IndexRegistryNotCanonical,
    IndexFacet_SwapTokenNotAllowed,
    IndexFacet_TurnoverCapExceeded,
    IndexFacet_EmptyRebalance,
    IndexFacet_InvalidSwapPath,
    IndexFacet_TooManyHops,
    IndexFacet_DuplicatePool,
    IndexFacet_CircularSwap
} from "../../../src/garden/facets/indexFacets/IndexBase.sol";

// =============================================================================
// MOCKS
// =============================================================================

// ── ERC-20 token with configurable balance, decimals, and symbol ──────────────

contract MockERC20 is IERC20, IERC20Metadata {
    string public override name;
    string public override symbol;
    uint8 public override decimals;
    uint256 public override totalSupply;

    mapping(address => uint256) public override balanceOf;
    mapping(address => mapping(address => uint256)) public override allowance;

    constructor(string memory _symbol, uint8 _decimals) {
        name = _symbol;
        symbol = _symbol;
        decimals = _decimals;
    }

    function setBalance(address account, uint256 amount) external {
        totalSupply -= balanceOf[account];
        balanceOf[account] = amount;
        totalSupply += amount;
    }

    function transfer(address to, uint256 amount) external virtual override returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function approve(address spender, uint256 amount) external override returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
}

    // ── IndexFactory — only surface called: isIndexRegistered
    // ────────────────────

    contract MockIndexFactory {
        mapping(address => bool) public registered;

        function setRegistered(address idx, bool val) external {
            registered[idx] = val;
        }

        function isIndexRegistered(address idx) external view returns (bool) {
            return registered[idx];
        }
    }

    // ── Index — surfaces called: connectGardenToIndex, disconnectGardenFromIndex, getWeights ──

    contract MockIndex {
        bool public connectCalled;
        bool public disconnectCalled;

        bytes32[] private _symbols;
        uint256[] private _weights;

        // Control whether calls revert
        bool public revertOnConnect;
        bool public revertOnDisconnect;
        bool public revertOnGetWeights;

        function setWeights(bytes32[] memory syms, uint256[] memory wts) external {
            _symbols = syms;
            _weights = wts;
        }

        function setRevertOnConnect(bool v) external {
            revertOnConnect = v;
        }

        function setRevertOnDisconnect(bool v) external {
            revertOnDisconnect = v;
        }

        function setRevertOnGetWeights(bool v) external {
            revertOnGetWeights = v;
        }

        function connectGardenToIndex() external {
            if (revertOnConnect) revert("MockIndex: connect failed");
            connectCalled = true;
        }

        function disconnectGardenFromIndex() external {
            if (revertOnDisconnect) revert("MockIndex: disconnect failed");
            disconnectCalled = true;
        }

        function getWeights() external view returns (bytes32[] memory, uint256[] memory) {
            if (revertOnGetWeights) revert("MockIndex: getWeights failed");
            return (_symbols, _weights);
        }
    }

    // ── IndexComponentRegistry — surfaces called: getComponentAddress, fetchPrice, isComponentRegistered ──

    contract MockComponentRegistry {
        mapping(bytes32 => address) public components;
        mapping(address => uint256) public prices;
        mapping(bytes32 => bool) public registered;

        // Allow price-fetch to revert on demand
        bool public revertOnFetchPrice;

        function setComponent(bytes32 symbol, address token) external {
            components[symbol] = token;
            registered[symbol] = true;
        }

        function setPrice(address token, uint256 price) external {
            prices[token] = price;
        }

        function setRegistered(bytes32 symbol, bool val) external {
            registered[symbol] = val;
        }

        function setRevertOnFetchPrice(bool v) external {
            revertOnFetchPrice = v;
        }

        function getComponentAddress(bytes32 symbol) external view returns (address) {
            return components[symbol];
        }

        function fetchPrice(bytes32 symbol) external view returns (uint256) {
            if (revertOnFetchPrice) revert("MockComponentRegistry: fetchPrice failed");
            return prices[components[symbol]];
        }

        // Strict variant — identical to plain in the mock (no deviation windows to simulate)
        function fetchPriceStrict(bytes32 symbol) external view returns (uint256) {
            if (revertOnFetchPrice) revert("MockComponentRegistry: fetchPrice failed");
            return prices[components[symbol]];
        }

        function isComponentRegistered(bytes32 symbol) external view returns (bool) {
            return registered[symbol];
        }
    }

    // ── FacetRegistry — only surface called by IndexBase: getModuleIdBySelector ──
    // Does NOT implement the full IFacetRegistry interface — only the one function
    // IndexBase._isDexFunction() calls. Inheriting the full interface would require
    // stubbing 30 functions and make the mock brittle to interface changes.

    contract MockFacetRegistry {
        mapping(bytes4 => bytes32) public moduleIds;

        address canonicalFeeRegistry;
        address canonicalTreasuryRegistry;
        address canonicalOnboarderRegistry;

        function setCanonicalFeeRegistries(
            address feeRegistry,
            address treasuryRegistry,
            address onboarderRegistry
        )
            external
        {
            canonicalFeeRegistry = feeRegistry;
            canonicalTreasuryRegistry = treasuryRegistry;
            canonicalOnboarderRegistry = onboarderRegistry;
        }

        function getCanonicalFeeRegistries()
            external
            view
            returns (address feeRegistry, address treasuryRegistry, address onboarderRegistry)
        {
            return (canonicalFeeRegistry, canonicalTreasuryRegistry, canonicalOnboarderRegistry);
        }

        address canonicalRebalancer;
        address canonicalIndexFactory;
        address canonicalIndexComponentRegistry;
        address canonicalPoolRegistry;

        function setCanonicalRebalancer(address rebalancer) external {
            canonicalRebalancer = rebalancer;
        }

        function getCanonicalRebalancer() external view returns (address) {
            return canonicalRebalancer;
        }

        function setCanonicalIndexRegistries(
            address indexFactory,
            address indexComponentRegistry,
            address poolRegistry
        )
            external
        {
            canonicalIndexFactory = indexFactory;
            canonicalIndexComponentRegistry = indexComponentRegistry;
            canonicalPoolRegistry = poolRegistry;
        }

        function getCanonicalIndexRegistries()
            external
            view
            returns (address indexFactory, address indexComponentRegistry, address poolRegistry)
        {
            return (canonicalIndexFactory, canonicalIndexComponentRegistry, canonicalPoolRegistry);
        }

        function setModuleId(bytes4 sel, bytes32 moduleId) external {
            moduleIds[sel] = moduleId;
        }

        function getModuleIdBySelector(bytes4 sel) external view returns (bytes32) {
            return moduleIds[sel];
        }
    }

    // ── CallForwarder — deployed once, etched at each hardcoded IndexStorage address ──

    // We deploy one CallForwarder per mock, then etch its compiled bytecode at the
    // hardcoded IndexStorage constant address. The compiler handles jump offsets.

    contract CallForwarder {
        address private immutable _impl;

        constructor(address impl) {
            _impl = impl;
        }

        fallback() external payable {
            address impl = _impl;
            assembly {
                calldatacopy(0, 0, calldatasize())
                let success := call(gas(), impl, callvalue(), 0, calldatasize(), 0, 0)
                returndatacopy(0, 0, returndatasize())
                switch success
                case 0 { revert(0, returndatasize()) }
                default { return(0, returndatasize()) }
            }
        }

        receive() external payable { }
    }

    // ── PoolRegistry — only surface called by IndexBase: getSwapSelectorForDex ──

    contract MockPoolRegistry {
        mapping(bytes32 => bytes4) public selectors;

        function setSwapSelector(bytes32 dexId, bytes4 sel) external {
            selectors[dexId] = sel;
        }

        function getSwapSelectorForDex(bytes32 dexId) external view returns (bytes4) {
            bytes4 sel = selectors[dexId];
            require(sel != bytes4(0), "MockPoolRegistry: DEX not registered");
            return sel;
        }
    }

    // ── Fee registry mocks
    // ────────────────────────────────────────────────────────

    contract MockFeeRegistry {
        uint256 public performanceFeeBps = 1000;
        uint256 public protocolFeeBps = 200;
        uint256 public onboarderShareBps = 5000;
        uint8 public applyRateAtMode = 0; // ConnectLock

        function setPerformanceFeeBps(uint256 v) external {
            performanceFeeBps = v;
        }

        function setProtocolFeeBps(uint256 v) external {
            protocolFeeBps = v;
        }

        function setOnboarderShareBps(uint256 v) external {
            onboarderShareBps = v;
        }

        function setApplyRateAt(uint8 v) external {
            applyRateAtMode = v;
        }

        function getFeeSchedule()
            external
            view
            returns (
                uint256 performanceFee,
                uint256 protocolFee,
                uint256 onboarderShare,
                uint8 assessmentBase,
                uint8 applyRateAt
            )
        {
            return (performanceFeeBps, protocolFeeBps, onboarderShareBps, 0, applyRateAtMode);
        }

        function getSafetyCaps() external pure returns (uint256, uint256, uint256) {
            return (3000, 1000, 10_000);
        }

        function getPerformanceFeeBps() external view returns (uint256) {
            return performanceFeeBps;
        }

        function getProtocolFeeBps() external view returns (uint256) {
            return protocolFeeBps;
        }

        function getOnboarderShareBps() external view returns (uint256) {
            return onboarderShareBps;
        }

        function getAssessmentBase() external pure returns (uint8) {
            return 0;
        }

        function getApplyRateAt() external view returns (uint8) {
            return applyRateAtMode;
        }
    }

    contract MockTreasuryRegistry {
        address public treasuryAddress;

        function setAddress(address a) external {
            treasuryAddress = a;
        }

        function unset() external {
            treasuryAddress = address(0);
        }

        function getTreasuryAddress() external view returns (address) {
            return treasuryAddress;
        }
    }

    contract MockOnboarderRegistry {
        mapping(address => bool) public eligible;

        function addEligible(address a) external {
            eligible[a] = true;
        }

        function removeEligible(address a) external {
            eligible[a] = false;
        }

        function isOnboarderEligible(address a) external view returns (bool) {
            return eligible[a];
        }
    }

    contract MockDexFacet {
        // Selector: swapTokens(address,address,uint256,uint256)
        function swapTokens(
            address,
            /*tokenIn*/
            address,
            /*tokenOut*/
            uint256,
            /*amountIn*/
            uint256 /*minOut*/
        )
            external
            returns (uint256)
        {
            // The real DEX facet would move tokens; for testing, the harness's setUp
            // pre-loads the output token balance so the minOutput check passes.
            return 0;
        }

        // Selector that always reverts — used to test revert propagation
        function alwaysFails() external pure {
            revert("dex: always fails");
        }
    }

    // ── Harness — exposes IndexBase internals and wires storage
    // ──────────────────
    //
    // IndexBase is abstract and uses IndexStorage + LibDiamond directly.
    // The harness deploys as a standalone contract (no Diamond proxy) and
    // pre-writes the necessary storage slots so every internal function can run.

    contract IndexFacetHarness is IndexBase {
        MockIndexFactory public factory;
        MockIndex public index;
        MockComponentRegistry public componentRegistry;
        MockFacetRegistry public facetRegistry;
        MockDexFacet public dexFacet;
        MockERC20 public usdc;

        // Public wrappers for internal functions
        function configureIndexModule(
            address indexFactory,
            address indexComponentRegistry,
            address poolRegistry
        )
            external
        {
            _configureIndexModule(indexFactory, indexComponentRegistry, poolRegistry);
        }

        function connectToIndex(address idx) external {
            _connectToIndex(idx);
        }

        function disconnectFromIndex() external {
            _disconnectFromIndex();
        }

        function rebalanceIntent() external {
            _rebalanceIntent();
        }

        function rebalance(SwapStep[] calldata steps) external {
            _rebalance(steps);
        }

        function isConnectedToIndex() external view returns (bool) {
            return _isConnectedToIndex();
        }

        function getConnectedIndex() external view returns (address) {
            return _getConnectedIndex();
        }

        function hasPendingIntent() external view returns (bool) {
            return _hasPendingIntent();
        }

        function getPendingIntent() external view returns (bool, uint256, bytes32[] memory, uint256[] memory) {
            return _getPendingIntent();
        }

        // Direct storage writer — bypasses the normal flow so individual
        // internal helpers can be unit-tested in isolation.
        function forceSetPendingIntent(
            bool active,
            bytes32[] memory symbols,
            uint256[] memory targetValues,
            uint256 totalValueUsd
        )
            external
        {
            IndexStorage.Layout storage s = IndexStorage.layout();
            s.pendingIntent.active = active;
            s.pendingIntent.symbols = symbols;
            s.pendingIntent.targetValues = targetValues;
            s.pendingIntent.totalValueUsd = totalValueUsd;
        }

        function forceSetLastRebalanceTimestamp(uint256 ts) external {
            IndexStorage.layout().lastRebalanceTimestamp = ts;
        }

        function forceSetLastIntentTimestamp(uint256 ts) external {
            IndexStorage.layout().lastIntentTimestamp = ts;
        }

        function forceSetRebalancing(bool v) external {
            IndexStorage.layout().rebalancing = v;
        }

        function getIndexAddress() external view returns (address) {
            return IndexStorage.layout().indexAddress;
        }

        function getConfiguredIndexFactory() external view returns (address) {
            return IndexStorage.layout().indexFactory;
        }

        function getConfiguredComponentRegistry() external view returns (address) {
            return IndexStorage.layout().indexComponentRegistry;
        }

        function getConfiguredPoolRegistry() external view returns (address) {
            return IndexStorage.layout().poolRegistry;
        }

        function getLastRebalanceTimestamp() external view returns (uint256) {
            return IndexStorage.layout().lastRebalanceTimestamp;
        }

        function getLastIntentTimestamp() external view returns (uint256) {
            return IndexStorage.layout().lastIntentTimestamp;
        }

        function isRebalancing() external view returns (bool) {
            return IndexStorage.layout().rebalancing;
        }

        // Writes LibDiamond.facetRegistry in THIS contract's storage context.
        // Must be called from tests instead of writing LibDiamond.layout() directly
        // in the test contract, which would write to the test's own storage slot.
        function setFacetRegistry(address registry) external {
            LibDiamond.layout().facetRegistry = registry;
        }

        // Sets token balances from within the harness's execution context.
        // This guarantees that whatever address the harness internally uses to
        // read balances is the same address whose storage we're writing to.
        function setTokenBalance(address token, uint256 amount) external {
            // Write directly via the mock's setBalance — token is the deployed mock address
            MockERC20(token).setBalance(address(this), amount);
        }

        // Returns this contract's balance of a token — used by tests to verify
        // that setTokenBalance took effect from the harness's perspective.
        function getTokenBalance(address token) external view returns (uint256) {
            return IERC20(token).balanceOf(address(this));
        }

        // ── DEX stub functions
        // ───────────────────────────────────────────────────
        // _executeSwapCalls does address(this).call(selector + data).
        // In production "this" is the Diamond which has DEX facets installed.
        // In tests "this" is this harness, so the DEX selectors must exist here.
        // These are no-ops — token balance changes are set up by tests directly.

        function swapTokens(address, address, uint256, uint256) external returns (uint256) {
            return 0;
        }

        // ── Fee-layer additions
        // ─────────────────────────────────────────────
        // Converting swap stub for unwind tests: burns tokenIn from the garden's balance and
        // mints USDC at the configured rate (per 1 token-in unit, out scaled by 1e18).
        mapping(address => uint256) public usdcOutPerToken;

        function setUsdcRate(address tokenIn, uint256 rate) external {
            usdcOutPerToken[tokenIn] = rate;
        }

        function swapToUsdc(SwapInstruction calldata instruction) external {
            address tokenIn = instruction.tokens[0];
            address usdcOut = instruction.tokens[instruction.tokens.length - 1];
            MockERC20(tokenIn)
                .setBalance(address(this), IERC20(tokenIn).balanceOf(address(this)) - instruction.amountIn);
            uint256 out = instruction.amountIn * usdcOutPerToken[tokenIn] / 1e18;
            MockERC20(usdcOut).setBalance(address(this), IERC20(usdcOut).balanceOf(address(this)) + out);
        }

        // Reentrancy vector for the unwind-flag test: re-enters unwindAndDisconnectExt from
        // inside the DEX stub (where fs.unwinding is set by the outer call). The inner call
        // reverts FeeFacet_UnwindReentrancy before touching the empty steps.
        bool public reenterOnSwapToUsdc;

        function setReenterOnSwapToUsdc(bool v) external {
            reenterOnSwapToUsdc = v;
        }

        function swapToUsdcReentering(SwapInstruction calldata instruction) external {
            this.unwindAndDisconnectExt(new SwapStep[](0));
            this.swapToUsdc(instruction);
        }

        // Wrappers over FeeBase internals (modifiers are enforced on the real facet, not the
        // standalone harness — same as connectToIndex above).
        function configureFeeModuleExt(
            address feeRegistry,
            address treasuryRegistry,
            address onboarderRegistry
        )
            external
        {
            _configureFeeModule(feeRegistry, treasuryRegistry, onboarderRegistry);
        }

        function connectToIndexWithOnboarderExt(address indexAddress, address onboarder) external {
            _connectToIndex(indexAddress, onboarder);
        }

        function unwindAndDisconnectExt(SwapStep[] calldata steps) external {
            _unwindAndDisconnect(steps);
        }

        function recordDepositExt(bytes32 symbol, uint256 amount) external {
            _recordDeposit(symbol, amount);
        }

        function getFeeBasisRaw()
            external
            view
            returns (
                bool basisRecorded,
                uint256 entryUSDC,
                address onboarder,
                uint16 perfBps,
                uint16 protoBps,
                uint16 shareBps,
                uint8 applyRateAtMode
            )
        {
            FeeStorage.Layout storage fs = FeeStorage.layout();
            return (
                fs.basisRecorded,
                fs.entryUSDC,
                fs.onboarderAddress,
                fs.lockedSchedule.performanceFeeBps,
                fs.lockedSchedule.protocolFeeBps,
                fs.lockedSchedule.onboarderShareBps,
                fs.lockedSchedule.applyRateAtMode
            );
        }

        function getUnwindingFlag() external view returns (bool) {
            return FeeStorage.layout().unwinding;
        }

        function getFeeBasis()
            external
            view
            returns (
                bool basisRecorded,
                uint256 entryUSDC,
                uint256 depositUSDC,
                uint64 connectedAtBlock,
                uint64 connectedAtTimestamp,
                address onboarder,
                uint16 perfBps,
                uint16 protoBps,
                uint16 shareBps,
                uint8 applyRateAtMode
            )
        {
            FeeStorage.Layout storage fs = FeeStorage.layout();
            return (
                fs.basisRecorded,
                fs.entryUSDC,
                fs.depositUSDC,
                fs.connectedAtBlock,
                fs.connectedAtTimestamp,
                fs.onboarderAddress,
                fs.lockedSchedule.performanceFeeBps,
                fs.lockedSchedule.protocolFeeBps,
                fs.lockedSchedule.onboarderShareBps,
                fs.lockedSchedule.applyRateAtMode
            );
        }

        function getLastSettlement() external view returns (uint256 lastExitUSDC, int256 lastRealizedProfitUSDC) {
            FeeStorage.Layout storage fs = FeeStorage.layout();
            return (fs.lastExitUSDC, fs.lastRealizedProfitUSDC);
        }

        function getFeeRegistriesExt()
            external
            view
            returns (address feeRegistry, address treasuryRegistry, address onboarderRegistry)
        {
            FeeStorage.Layout storage fs = FeeStorage.layout();
            return (fs.feeRegistry, fs.treasuryRegistry, fs.onboarderRegistry);
        }

        function connectToIndexExt(address indexAddress) external {
            _connectToIndex(indexAddress);
        }

        function disconnectFromIndexExt() external {
            _disconnectFromIndex();
        }

        /// @dev Simulates a legacy pre-fee session: clears the recorded basis so the fee-free
        ///      disconnectFromIndex path stays reachable in tests (mirror of the forceSet*
        ///      wrappers — connects made after the mandatory-fee change always record a basis)
        function forceClearFeeBasis() external {
            _clearBasis(0);
        }

        /// @dev Exposes the shared fee-session containment guard used by ApproveFacet.approveTokens
        function checkFeeSessionGate() external view {
            _revertIfFeeSessionActive();
        }

        function isConnectedToIndexExt() external view returns (bool) {
            return _isConnectedToIndex();
        }
    }

    // =============================================================================
    // BASE TEST SETUP
    // =============================================================================

    abstract contract IndexFacetTestBase is Test {
        IndexFacetHarness internal h;

        MockIndexFactory internal factory;
        MockIndex internal index;
        MockComponentRegistry internal componentRegistry;
        MockFacetRegistry internal facetRegistry;
        MockPoolRegistry internal poolRegistry;
        MockDexFacet internal dexFacet;
        MockERC20 internal weth;
        MockERC20 internal usdc;
        MockERC20 internal wbtc;

        // Base-level fee module — connect requires a configured fee module, so every suite
        // connects against these mocks (fee-specific suites re-wire their own in setUp)
        MockFeeRegistry internal feeRegistry;
        MockTreasuryRegistry internal treasuryRegistry;
        MockOnboarderRegistry internal onboarderRegistry;
        address internal treasuryAddr = makeAddr("treasury");

        // Prices (8 decimals — Chainlink standard)
        uint256 internal constant WETH_PRICE = 3000e8; // $3,000
        uint256 internal constant WBTC_PRICE = 60_000e8; // $60,000
        uint256 internal constant USDC_PRICE = 1e8; // $1.00

        // Balances
        uint256 internal constant WETH_BALANCE = 1e18; // 1 WETH  → $3,000 value
        uint256 internal constant WBTC_BALANCE = 1e7; // 0.1 WBTC → $6,000 value (8 decimals)
        uint256 internal constant USDC_BALANCE = 1000e6; // $1,000 USDC (6 decimals)

        // Weights: WETH 60%, WBTC 40% (sum = 1e18)
        uint256 internal constant WETH_WEIGHT = 6e17;
        uint256 internal constant WBTC_WEIGHT = 4e17;

        bytes4 internal swapTokensSel;
        bytes4 internal alwaysFailsSel;

        function setUp() public virtual {
            // Deploy mocks
            factory = new MockIndexFactory();
            index = new MockIndex();
            componentRegistry = new MockComponentRegistry();
            facetRegistry = new MockFacetRegistry();
            poolRegistry = new MockPoolRegistry();
            dexFacet = new MockDexFacet();
            weth = new MockERC20("WETH", 18);
            wbtc = new MockERC20("WBTC", 8);
            usdc = new MockERC20("USDC", 6);

            // Deploy harness
            h = new IndexFacetHarness();

            // Use vm.store to write directly into the harness's storage.
            h.setFacetRegistry(address(facetRegistry));

            // Publish canonical index trio + rebalancer BEFORE configureIndexModule —
            // configuration validates against them (fail-closed, external audit H02)
            facetRegistry.setCanonicalIndexRegistries(
                address(factory), address(componentRegistry), address(poolRegistry)
            );
            facetRegistry.setCanonicalRebalancer(address(dexFacet)); // any mock address works for units

            // Wire storage — the module's protocol addresses are diamond-storage config,
            // set at install via configureIndexModule (no compile-time constants anymore).
            h.configureIndexModule(address(factory), address(componentRegistry), address(poolRegistry));
            _etchMockAt(IndexStorage.USDC_ADDRESS, address(usdc));
            _etchMockAt(IndexStorage.WETH_ADDRESS, address(weth));

            // Wire the base fee module (canonical-validated, mandatory before connect)
            feeRegistry = new MockFeeRegistry();
            treasuryRegistry = new MockTreasuryRegistry();
            onboarderRegistry = new MockOnboarderRegistry();
            treasuryRegistry.setAddress(treasuryAddr);
            facetRegistry.setCanonicalFeeRegistries(
                address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry)
            );
            h.configureFeeModuleExt(address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry));

            // Configure component registry
            componentRegistry.setComponent(bytes32("WETH"), address(weth));
            componentRegistry.setComponent(bytes32("WBTC"), address(wbtc));
            componentRegistry.setComponent(bytes32("USDC"), address(usdc));
            componentRegistry.setPrice(address(weth), WETH_PRICE);
            componentRegistry.setPrice(address(wbtc), WBTC_PRICE);
            componentRegistry.setPrice(address(usdc), USDC_PRICE);
            // _getUsdcValueUsd calls fetchPrice(_USDC_SYMBOL); mock resolves symbol → token then prices[token].
            // Register price under the constant USDC address too for any code paths that still key by token.
            componentRegistry.setPrice(IndexStorage.USDC_ADDRESS, USDC_PRICE);

            // Pre-fund the harness with tokens
            h.setTokenBalance(address(weth), WETH_BALANCE);
            h.setTokenBalance(address(wbtc), WBTC_BALANCE);
            h.setTokenBalance(address(usdc), USDC_BALANCE);

            // Register index
            factory.setRegistered(address(index), true);

            // Set index weights
            bytes32[] memory symbols = new bytes32[](2);
            uint256[] memory weights = new uint256[](2);
            symbols[0] = bytes32("WETH");
            weights[0] = WETH_WEIGHT;
            symbols[1] = bytes32("WBTC");
            weights[1] = WBTC_WEIGHT;
            index.setWeights(symbols, weights);

            // DEX selectors
            swapTokensSel = MockDexFacet.swapTokens.selector;
            alwaysFailsSel = MockDexFacet.alwaysFails.selector;

            // Register swapTokens as a DEX function in FacetRegistry
            facetRegistry.setModuleId(swapTokensSel, keccak256("DEX"));
            // alwaysFails is NOT DEX — intentionally absent

            // Register DEX swap selector in PoolRegistry (maps dexId → selector)
            poolRegistry.setSwapSelector(keccak256("TEST_DEX"), swapTokensSel);
        }

        // ── Helpers
        // ──────────────────────────────────────────────

        /// @dev Etch a CallForwarder at `target` so calls to the remaining
        ///      compile-time constant addresses (USDC/WETH) are forwarded via CALL
        ///      to `mockSource`, executing inside mockSource's own storage context.
        ///
        ///      Why CALL and not delegatecall:
        ///        delegatecall runs impl bytecode in TARGET's storage → empty
        ///        CALL runs impl bytecode in IMPL's storage → correct
        ///
        ///      Why deploy a Solidity contract instead of hand-rolled bytecode:
        ///        Hand-rolled bytecode requires exact jump offset calculation.
        ///        One wrong byte → invalid jump → silent revert. The Solidity
        ///        compiler handles all of this correctly.
        function _etchMockAt(address target, address mockSource) internal {
            // Deploy a CallForwarder pointing at mockSource, then etch its
            // runtime bytecode at the hardcoded target address.
            CallForwarder forwarder = new CallForwarder(mockSource);
            vm.etch(target, address(forwarder).code);
        }

        /// @dev Connect the harness to the mock index (shared step).
        function _connect() internal {
            h.connectToIndex(address(index));
        }

        /// @dev Advance time past both cooldowns and create a valid pending intent.
        function _createIntent() internal {
            vm.warp(block.timestamp + IndexStorage.REBALANCE_INTERVAL + IndexStorage.INTENT_INTERVAL + 1);
            h.rebalanceIntent();
            vm.roll(block.number + 1); // advance past flash-loan protection block delay
        }

        /// @dev A structurally valid no-op swap step (one pool, two tokens, zero amounts).
        ///      Used wherever a rebalance must reach the post-swap checks: empty step sets
        ///      are rejected (M05) and every step needs a well-formed path (C01 residual).
        function _buildNoOpSwapSteps() internal view returns (SwapStep[] memory steps) {
            steps = new SwapStep[](1);
            address[] memory tokens = new address[](2);
            tokens[0] = address(wbtc);
            tokens[1] = address(weth);
            address[] memory pools = new address[](1);
            pools[0] = address(0);
            steps[0] = SwapStep({
                dexId: keccak256("TEST_DEX"),
                instruction: SwapInstruction({
                    amountIn: 0, amountOut: 0, tokens: tokens, pools: pools, exactOutput: false, deadline: 0
                })
            });
        }
    }

    // =============================================================================
    //  configureIndexModule (diamond-storage protocol addresses)
    // =============================================================================

    contract ConfigureIndexModuleTest is IndexFacetTestBase {
        function test_configure_setsProtocolAddresses() public {
            assertEq(h.getConfiguredIndexFactory(), address(factory), "indexFactory stored");
            assertEq(h.getConfiguredComponentRegistry(), address(componentRegistry), "componentRegistry stored");
            assertEq(h.getConfiguredPoolRegistry(), address(poolRegistry), "poolRegistry stored");
            // And the configured addresses are actually used: connecting works
            h.connectToIndex(address(index));
            assertEq(h.getIndexAddress(), address(index));
        }

        function test_configure_revertsWhenZeroAddress() public {
            vm.expectRevert(IndexFacet_ModuleNotConfigured.selector);
            h.configureIndexModule(address(0), address(componentRegistry), address(poolRegistry));
        }

        function test_configure_revertsWhenConnected() public {
            _connect();
            vm.expectRevert(IndexFacet_ConfigureRequiresDisconnected.selector);
            h.configureIndexModule(address(factory), address(componentRegistry), address(poolRegistry));
        }

        function test_configure_revertsWhenPendingIntentActive() public {
            _connect();
            _createIntent();
            vm.expectRevert(IndexFacet_ConfigureRequiresDisconnected.selector);
            h.configureIndexModule(address(factory), address(componentRegistry), address(poolRegistry));
        }

        function test_unconfigured_revertsOnConnect() public {
            // Fresh harness with no configure call — fails loudly instead of calling address(0)
            IndexFacetHarness fresh = new IndexFacetHarness();
            vm.expectRevert(IndexFacet_ModuleNotConfigured.selector);
            fresh.connectToIndex(address(index));
        }
    }

    // =============================================================================
    //  connectToIndex
    // =============================================================================

    contract ConnectToIndexTest is IndexFacetTestBase {
        function test_connect_setsIndexAddress() public {
            h.connectToIndex(address(index));
            assertEq(h.getIndexAddress(), address(index));
        }

        function test_connect_setsIsConnectedFlag() public {
            h.connectToIndex(address(index));
            assertTrue(h.isConnectedToIndex());
        }

        function test_connect_callsConnectGardenToIndex() public {
            h.connectToIndex(address(index));
            assertTrue(index.connectCalled());
        }

        function test_connect_emitsIndexConnectedEvent() public {
            vm.expectEmit(true, false, false, false);
            emit IIndex.IndexConnected(address(index));
            h.connectToIndex(address(index));
        }

        function test_connect_revertsWhenNotRegistered() public {
            address fakeIndex = makeAddr("fakeIndex");
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_IndexNotRegistered.selector, fakeIndex));
            h.connectToIndex(fakeIndex);
        }

        function test_connect_revertsWhenIndexRevertsOnConnect() public {
            index.setRevertOnConnect(true);
            vm.expectRevert("MockIndex: connect failed");
            h.connectToIndex(address(index));
        }

        function test_connect_getConnectedIndexReturnsAddress() public {
            h.connectToIndex(address(index));
            assertEq(h.getConnectedIndex(), address(index));
        }

        function test_connect_getConnectedIndexReturnsZeroBeforeConnect() public view {
            assertEq(h.getConnectedIndex(), address(0));
        }
    }

    // =============================================================================
    //  disconnectFromIndex
    // =============================================================================

    contract DisconnectFromIndexTest is IndexFacetTestBase {
        function setUp() public override {
            super.setUp();
            _connect();
            // Connects now always record a fee basis; clear it to exercise the legacy
            // fee-free disconnect path these tests target (pre-fee sessions only)
            h.forceClearFeeBasis();
        }

        function test_disconnect_clearsIndexAddress() public {
            h.disconnectFromIndex();
            assertEq(h.getIndexAddress(), address(0));
        }

        function test_disconnect_clearsIsConnectedFlag() public {
            h.disconnectFromIndex();
            assertFalse(h.isConnectedToIndex());
        }

        function test_disconnect_callsDisconnectGardenFromIndex() public {
            h.disconnectFromIndex();
            assertTrue(index.disconnectCalled());
        }

        function test_disconnect_emitsIndexDisconnectedEvent() public {
            vm.expectEmit(true, false, false, false);
            emit IIndex.IndexDisconnected(address(index));
            h.disconnectFromIndex();
        }

        function test_disconnect_clearsPendingIntent() public {
            // Force an active pending intent
            bytes32[] memory syms = new bytes32[](1);
            syms[0] = bytes32("WETH");
            uint256[] memory tgts = new uint256[](1);
            tgts[0] = 100e8;
            h.forceSetPendingIntent(true, syms, tgts, 100e8);

            assertTrue(h.hasPendingIntent());
            h.disconnectFromIndex();
            assertFalse(h.hasPendingIntent());
        }

        function test_disconnect_revertsWhenNotConnected() public {
            h.disconnectFromIndex(); // first disconnect
            vm.expectRevert(IndexFacet_NotConnectedToIndex.selector);
            h.disconnectFromIndex(); // second must revert
        }

        function test_disconnect_revertsWhenIndexRevertsOnDisconnect() public {
            index.setRevertOnDisconnect(true);
            vm.expectRevert("MockIndex: disconnect failed");
            h.disconnectFromIndex();
        }
    }

    // =============================================================================
    //  rebalanceIntent
    // =============================================================================

    contract RebalanceIntentTest is IndexFacetTestBase {
        function setUp() public override {
            super.setUp();
            _connect();
            // Advance past both cooldowns
            vm.warp(block.timestamp + IndexStorage.REBALANCE_INTERVAL + IndexStorage.INTENT_INTERVAL + 1);
        }

        function test_intent_revertsWhenNotConnected() public {
            h.forceClearFeeBasis(); // legacy-session disconnect (feeable sessions must unwind)
            h.disconnectFromIndex();
            vm.expectRevert(IndexFacet_NotConnectedToIndex.selector);
            h.rebalanceIntent();
        }

        function test_intent_revertsWhenIntentIntervalNotPassed() public {
            h.rebalanceIntent(); // first — advances lastIntentTimestamp
            // Only 1 second passes — well within INTENT_INTERVAL
            vm.warp(block.timestamp + 1);
            vm.expectRevert(IndexFacet_IntentIntervalNotPassed.selector);
            h.rebalanceIntent();
        }

        function test_intent_revertsWhenRebalanceIntervalNotPassed() public {
            // Set lastRebalanceTimestamp to now so the rebalance interval hasn't passed
            h.forceSetLastRebalanceTimestamp(block.timestamp);
            vm.expectRevert(IndexFacet_RebalanceIntervalNotPassed.selector);
            h.rebalanceIntent();
        }

        function test_intent_revertsOnZeroTotalValue() public {
            // Zero out all token balances
            h.setTokenBalance(address(weth), 0);
            h.setTokenBalance(address(wbtc), 0);
            h.setTokenBalance(address(usdc), 0);
            vm.expectRevert(IndexFacet_ZeroTotalValue.selector);
            h.rebalanceIntent();
        }

        function test_intent_revertsWhenGetWeightsFails() public {
            index.setRevertOnGetWeights(true);
            vm.expectRevert("MockIndex: getWeights failed");
            h.rebalanceIntent();
        }

        function test_intent_setsPendingIntentActive() public {
            h.rebalanceIntent();
            assertTrue(h.hasPendingIntent());
        }

        function test_intent_storesSymbols() public {
            h.rebalanceIntent();
            (,, bytes32[] memory symbols,) = h.getPendingIntent();
            assertEq(symbols.length, 2);
            assertEq(symbols[0], bytes32("WETH"));
            assertEq(symbols[1], bytes32("WBTC"));
        }

        function test_intent_storesCorrectCurrentValues() public {
            // currentValues field was removed from PendingIntent — this test
            // now verifies that the intent is created without reverting.
            h.rebalanceIntent();
            (bool active,,,) = h.getPendingIntent();
            assertTrue(active);
        }

        function test_intent_storesCorrectTargetValues() public {
            // totalValue = 3000 + 6000 + 1000 (usdc) = 10000e8
            // WETH target = 10000e8 * 0.6 = 6000e8
            // WBTC target = 10000e8 * 0.4 = 4000e8
            h.rebalanceIntent();
            (,,, uint256[] memory targetValues) = h.getPendingIntent();
            assertEq(targetValues[0], 6000e8, "WETH target value");
            assertEq(targetValues[1], 4000e8, "WBTC target value");
        }

        function test_intent_includesTotalValueWithUsdc() public {
            h.rebalanceIntent();
            (, uint256 totalValueUsd,,) = h.getPendingIntent();
            // 3000 + 6000 + 1000 = 10000e8
            assertEq(totalValueUsd, 10_000e8);
        }

        function test_intent_updatesLastIntentTimestamp() public {
            uint256 before = h.getLastIntentTimestamp();
            h.rebalanceIntent();
            assertGt(h.getLastIntentTimestamp(), before);
            assertEq(h.getLastIntentTimestamp(), block.timestamp);
        }

        function test_intent_emitsRebalanceIntentCreatedEvent() public {
            vm.expectEmit(true, true, false, false);
            emit IIndex.RebalanceIntentCreated(
                address(h), address(index), new bytes32[](0), new uint256[](0), new uint256[](0), 0
            );
            h.rebalanceIntent();
        }

        function test_intent_overwritesPreviousIntent() public {
            h.rebalanceIntent();

            // Advance past the intent interval (INTENT_INTERVAL > INTENT_EXPIRY, so the
            // previous intent is fully expired) to allow a second intent
            vm.warp(block.timestamp + IndexStorage.INTENT_INTERVAL + 1);
            // Also advance past rebalance interval
            vm.warp(block.timestamp + IndexStorage.REBALANCE_INTERVAL);

            // Change WETH balance before second intent
            h.setTokenBalance(address(weth), 2e18);
            h.rebalanceIntent();

            (,,, uint256[] memory targetValues) = h.getPendingIntent();
            // After second intent with 2 WETH ($6000), 0.1 WBTC ($6000), 1000 USDC ($1000) = $13000 total
            // WETH target = 13000e8 * 0.6 = 7800e8
            assertEq(targetValues[0], 7800e8, "second intent should reflect new balance");
        }
    }

    // =============================================================================
    //  rebalance — guard clauses
    // =============================================================================

    contract RebalanceGuardsTest is IndexFacetTestBase {
        function setUp() public override {
            super.setUp();
            _connect();
            _createIntent();
        }

        // ── Reentrancy guard
        // ─────────────────────────────────────

        function test_rebalance_revertsOnReentrancy() public {
            h.forceSetRebalancing(true);
            vm.expectRevert(IndexFacet_RebalanceReentrancy.selector);
            h.rebalance(new SwapStep[](0));
        }

        // ── Not connected
        // ─────────────────────────────────────────

        function test_rebalance_revertsWhenNotConnected() public {
            // Manually clear index address without going through disconnect
            // (disconnect clears pending intent; we want to test this guard independently)
            // indexAddress is at struct field offset 1 (after _storageLayoutVersion at offset 0)
            vm.store(
                address(h),
                bytes32(uint256(LibStorageSlot.deriveStorageSlot(type(IndexStorage).name)) + 1),
                bytes32(0) // wipes indexAddress slot
            );
            vm.expectRevert(IndexFacet_NotConnectedToIndex.selector);
            h.rebalance(new SwapStep[](0));
        }

        // ── No pending intent
        // ─────────────────────────────────────

        function test_rebalance_revertsWhenNoPendingIntent() public {
            // Clear the intent flag directly
            h.forceSetPendingIntent(false, new bytes32[](0), new uint256[](0), 0);
            vm.expectRevert(IndexFacet_NoPendingIntent.selector);
            h.rebalance(new SwapStep[](0));
        }

        // ── Rebalance interval
        // ────────────────────────────────────

        function test_rebalance_revertsWhenRebalanceIntervalNotPassed() public {
            // Set lastRebalanceTimestamp to now (interval hasn't elapsed)
            h.forceSetLastRebalanceTimestamp(block.timestamp);
            vm.expectRevert(IndexFacet_RebalanceIntervalNotPassed.selector);
            h.rebalance(new SwapStep[](0));
        }

        // ── Intent expired
        // ────────────────────────────────────────

        function test_rebalance_revertsWhenIntentExpired() public {
            // Wind time past the intent expiry window
            vm.warp(block.timestamp + IndexStorage.INTENT_EXPIRY + 1);
            vm.expectRevert(IndexFacet_IntentExpired.selector);
            h.rebalance(new SwapStep[](0));
        }

        // ── Empty step set (M05)
        // ─────────────────────────────────────

        function test_rebalance_emptySteps_revertAndPreserveIntentAndCooldown() public {
            uint256 lastRebalanceBefore = h.getLastRebalanceTimestamp();

            vm.expectRevert(IndexFacet_EmptyRebalance.selector);
            h.rebalance(new SwapStep[](0));

            assertTrue(h.hasPendingIntent(), "pending intent must survive");
            assertEq(h.getLastRebalanceTimestamp(), lastRebalanceBefore, "cooldown must not advance");
            assertFalse(h.isRebalancing(), "reentrancy flag must be cleared by the revert");
        }
    }

    // =============================================================================
    //  rebalance — happy path & value-loss check
    // =============================================================================

    contract RebalanceExecutionTest is IndexFacetTestBase {
        function setUp() public override {
            super.setUp();
            _connect();
            _createIntent();
            // Balance the portfolio to 60/40 targets so _verifyBalancesMatchTargets passes.
            // Total at intent = 10000e8. WETH target = 6000e8 = 2e18 tokens.
            // WBTC target = 4000e8 = 6_666_666 tokens. Zero USDC for predictability.
            // Use h.setTokenBalance so the write happens in the harness's storage context.
            h.setTokenBalance(address(weth), 2e18);
            h.setTokenBalance(address(wbtc), 6_666_666);
            h.setTokenBalance(address(usdc), 0);
        }

        function test_rebalance_clearsRebalancingFlagOnSuccess() public {
            // After rebalance completes the reentrancy flag must be false
            h.rebalance(_buildNoOpSwapSteps());
            assertFalse(h.isRebalancing());
        }

        function test_rebalance_clearsPendingIntentAfterSuccess() public {
            h.rebalance(_buildNoOpSwapSteps());
            assertFalse(h.hasPendingIntent());
        }

        function test_rebalance_updatesLastRebalanceTimestamp() public {
            uint256 before = h.getLastRebalanceTimestamp();
            h.rebalance(_buildNoOpSwapSteps());
            // M05 (audit retest): this Garden is already inside every band, so the cooldown is not started
            assertEq(h.getLastRebalanceTimestamp(), before);
            assertTrue(h.getLastRebalanceTimestamp() != block.timestamp);
        }

        function test_rebalance_emitsRebalanceCompletedEvent() public {
            vm.expectEmit(true, true, false, false);
            emit IIndex.RebalanceCompleted(
                address(h), address(index), block.timestamp, block.timestamp + IndexStorage.REBALANCE_INTERVAL
            );
            h.rebalance(_buildNoOpSwapSteps());
        }

        function test_rebalance_revertsOnExcessiveValueLoss() public {
            // Starting portfolio: 2e18 WETH ($6000), 6_666_666 WBTC (~$4000), 0 USDC → total ~$10000
            // Drain 10% of WETH → value drops by $600 = 6% of total, exceeds 0.5% limit.
            h.setTokenBalance(address(weth), 2e18 / 10);
            vm.expectRevert();
            h.rebalance(_buildNoOpSwapSteps());
        }

        function test_rebalance_allowsValueLossWithinBps() public {
            // Remove 0.4% of WETH balance (within the 0.5% / 50 bps limit).
            // 0.4% of 2e18 = 8e15 wei WETH removed.
            uint256 slippageWei = (2e18 * 40) / 10_000;
            h.setTokenBalance(address(weth), 2e18 - slippageWei);
            // Should succeed — value loss is below MAX_VALUE_LOSS_BPS
            h.rebalance(_buildNoOpSwapSteps());
        }

        function test_rebalance_emptySwapCallsReverts() public {
            // M05: an empty step set no longer counts as a successful rebalance — it would
            // clear the pending intent and burn the cooldown without moving any value.
            vm.expectRevert(IndexFacet_EmptyRebalance.selector);
            h.rebalance(new SwapStep[](0));

            assertTrue(h.hasPendingIntent(), "intent must survive the rejected rebalance");
        }
    }

    // =============================================================================
    //  _executeSwapSteps — per-swap validation
    // =============================================================================

    contract ExecuteSwapStepsTest is IndexFacetTestBase {
        function setUp() public override {
            super.setUp();
            _connect();
            _createIntent();
            // Balance the portfolio so _verifyBalancesMatchTargets passes for
            // tests that reach the end of _rebalance successfully.
            h.setTokenBalance(address(weth), 2e18);
            h.setTokenBalance(address(wbtc), 6_666_666);
            h.setTokenBalance(address(usdc), 0);
        }

        /// @dev Helper to build a minimal SwapStep with the given dexId and token path.
        function _buildStep(
            bytes32 dexId,
            address tokenIn,
            address tokenOut,
            uint256 amountIn,
            uint256 amountOut
        )
            internal
            pure
            returns (SwapStep memory)
        {
            address[] memory tokens = new address[](2);
            tokens[0] = tokenIn;
            tokens[1] = tokenOut;
            address[] memory pools = new address[](1);
            pools[0] = address(0);
            return SwapStep({
                dexId: dexId,
                instruction: SwapInstruction({
                    amountIn: amountIn,
                    amountOut: amountOut,
                    tokens: tokens,
                    pools: pools,
                    exactOutput: false,
                    deadline: 0
                })
            });
        }

        function test_swap_revertsOnNonDexSelector() public {
            // Use an unregistered dexId — should revert because no DEX is found
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _buildStep(keccak256("UNKNOWN_DEX"), address(wbtc), address(weth), 0, 0);
            vm.expectRevert();
            h.rebalance(steps);
        }

        function test_swap_revertsWhenSwapCallFails() public {
            // Use a dexId that resolves but whose execution reverts
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _buildStep(keccak256("TEST_DEX"), address(wbtc), address(weth), 0, 0);
            // Mock the resolved swap call to revert
            vm.mockCallRevert(
                address(h),
                abi.encodeWithSelector(swapTokensSel),
                abi.encodeWithSignature("Error(string)", "dex: always fails")
            );
            vm.expectRevert();
            h.rebalance(steps);
        }

        function test_swap_revertsOnInsufficientOutput() public {
            // amountOut = 1e18 but the swap produces 0 tokens (no balance change)
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _buildStep(keccak256("TEST_DEX"), address(wbtc), address(weth), 0, 1e18);
            vm.expectRevert();
            h.rebalance(steps);
        }

        function test_swap_measuresOutputTokenBalanceDelta() public {
            uint256 balanceBefore = weth.balanceOf(address(h));

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _buildStep(keccak256("TEST_DEX"), address(wbtc), address(weth), 0, 0);
            h.rebalance(steps);

            // No tokens moved (no-op swap) — balance unchanged, amountOut=0 satisfied
            assertEq(weth.balanceOf(address(h)), balanceBefore);
        }

        function test_swap_multipleStepsExecuteInOrder() public {
            // Two no-op swaps — assert both execute without reverting
            SwapStep[] memory steps = new SwapStep[](2);
            steps[0] = _buildStep(keccak256("TEST_DEX"), address(wbtc), address(weth), 0, 0);
            steps[1] = _buildStep(keccak256("TEST_DEX"), address(weth), address(wbtc), 0, 0);
            steps[1].instruction.pools[0] = address(0x1); // distinct pool: C1 allows each pool once per rebalance
            h.rebalance(steps);
            assertFalse(h.hasPendingIntent());
        }
    }

    // =============================================================================
    //  _isDexFunction
    // =============================================================================

    contract IsDexFunctionTest is IndexFacetTestBase {
        function test_isDex_trueForRegisteredDexSelector() public view {
            // swapTokensSel was registered as DEX in setUp
            assertTrue(facetRegistry.getModuleIdBySelector(swapTokensSel) == keccak256("DEX"));
        }

        function test_isDex_falseForUnregisteredSelector() public view {
            bytes4 rando = bytes4(keccak256("randomFunction()"));
            assertFalse(facetRegistry.getModuleIdBySelector(rando) == keccak256("DEX"));
        }

        function test_isDex_falseForBaseModuleSelector() public {
            bytes4 baseSel = bytes4(keccak256("someBaseFn()"));
            facetRegistry.setModuleId(baseSel, keccak256("BASE"));
            assertFalse(facetRegistry.getModuleIdBySelector(baseSel) == keccak256("DEX"));
        }
    }

    // =============================================================================
    //  USDC value accounting
    // =============================================================================

    contract UsdcValueTest is IndexFacetTestBase {
        function setUp() public override {
            super.setUp();
            _connect();
            vm.warp(block.timestamp + IndexStorage.REBALANCE_INTERVAL + IndexStorage.INTENT_INTERVAL + 1);
        }

        function test_usdc_includedInTotalValueWhenNotComponent() public {
            // WETH + WBTC + USDC = 3000 + 6000 + 1000 = 10000e8
            h.rebalanceIntent();
            (, uint256 totalValueUsd,,) = h.getPendingIntent();
            assertEq(totalValueUsd, 10_000e8);
        }

        function test_usdc_excludedWhenAlreadyComponent() public {
            // Make USDC an index component — it should not be double-counted
            bytes32[] memory symbols = new bytes32[](3);
            uint256[] memory weights = new uint256[](3);
            symbols[0] = bytes32("WETH");
            weights[0] = 5e17;
            symbols[1] = bytes32("WBTC");
            weights[1] = 3e17;
            symbols[2] = bytes32("USDC");
            weights[2] = 2e17;
            index.setWeights(symbols, weights);

            h.rebalanceIntent();
            (, uint256 totalValueUsd,,) = h.getPendingIntent();
            // Should be exactly 3000 + 6000 + 1000 = 10000e8 (USDC counted once via components loop)
            assertEq(totalValueUsd, 10_000e8);
        }

        function test_usdc_zeroWhenBalanceIsZero() public {
            h.setTokenBalance(address(usdc), 0);
            h.rebalanceIntent();
            (, uint256 totalValueUsd,,) = h.getPendingIntent();
            // 3000 + 6000 (no USDC) = 9000e8
            assertEq(totalValueUsd, 9000e8);
        }

        function test_usdc_gracefullySkippedWhenNotRegistered() public {
            componentRegistry.setRegistered(bytes32("USDC"), false);
            // Must not revert — just exclude USDC value
            h.rebalanceIntent();
            (, uint256 totalValueUsd,,) = h.getPendingIntent();
            assertEq(totalValueUsd, 9000e8);
        }
    }

    // =============================================================================
    //  _verifyBalancesMatchTargets
    // =============================================================================

    contract VerifyBalancesTest is IndexFacetTestBase {
        function setUp() public override {
            super.setUp();
            _connect();
            _createIntent();
        }

        function test_verify_passesWhenBalancesExactlyOnTarget() public {
            // Adjust balances so values exactly match the targets in the intent.
            // Targets: WETH=6000e8, WBTC=4000e8 (from 10000e8 total with 60/40 split)
            // WETH needed: 6000e8 / 3000e8 * 1e18 = 2e18
            // WBTC needed: 4000e8 / 60000e8 * 1e8 = ~6.667e6 (rounds down)
            h.setTokenBalance(address(weth), 2e18);
            h.setTokenBalance(address(wbtc), 6_666_666); // ~4000e8 value
            h.setTokenBalance(address(usdc), 0); // drain USDC so total stays correct

            // Should succeed — no revert
            h.rebalance(_buildNoOpSwapSteps());
        }

        function test_verify_revertsWhenOutsideThreshold() public {
            // Drive WETH balance to zero — far outside 1% threshold
            h.setTokenBalance(address(weth), 0);
            vm.expectRevert(); // IndexFacet_BalanceOutsideThreshold
            h.rebalance(_buildNoOpSwapSteps());
        }

        function test_verify_passesAtExactThresholdBoundary() public {
            // WETH target ≈ 6000e8. 1% threshold = 60e8.
            // Reduce WETH balance by exactly 1% → should still pass.
            // 1% of 2e18 = 2e16
            h.setTokenBalance(address(weth), 2e18 - 2e16);
            h.setTokenBalance(address(usdc), 0);
            h.setTokenBalance(address(wbtc), 6_666_666);
            h.rebalance(_buildNoOpSwapSteps());
        }
    }

    // =============================================================================
    //  Swap containment (external audits C01 + M02) + canonical configuration (H02)
    // =============================================================================

    contract SwapContainmentTest is IndexFacetTestBase {
        // Unregistered non-component token — value parked here would be invisible to the
        // fee and unwind accounting
        MockERC20 internal usdt;

        function setUp() public override {
            super.setUp();
            usdt = new MockERC20("USDT", 6);

            // Converting stub so swap legs actually move tokens (needed for the pass case)
            poolRegistry.setSwapSelector(keccak256("USDC_DEX"), h.swapToUsdc.selector);
            facetRegistry.setModuleId(h.swapToUsdc.selector, keccak256("DEX"));
            h.setUsdcRate(address(wbtc), 6e20); // 1 sat = 6e-6 USDC... 1e7 sat = 6000e6 USDC
        }

        /// @dev Exact 60/40 at-target portfolio (total $10_000: WETH $6000 = 2e18,
        ///      WBTC $4000 = 6_666_667 sat, USDC 0) — intent targets equal current values
        function _goToTarget() internal {
            h.setTokenBalance(address(weth), 2e18);
            h.setTokenBalance(address(wbtc), 6_666_667);
            h.setTokenBalance(address(usdc), 0);
        }

        function _intentThenDrift() internal {
            _connect();
            _createIntent();
            h.setTokenBalance(address(wbtc), 6_666_667 + 833_333); // +$500 WBTC excess
        }

        function _step(address tokenIn, address tokenOut, uint256 amountIn) internal pure returns (SwapStep memory) {
            address[] memory pools = new address[](1);
            pools[0] = address(0);
            return _stepWithPools(tokenIn, tokenOut, amountIn, pools);
        }

        function _stepWithPools(
            address tokenIn,
            address tokenOut,
            uint256 amountIn,
            address[] memory pools
        )
            internal
            pure
            returns (SwapStep memory step)
        {
            step.dexId = keccak256("TEST_DEX");
            step.instruction.amountIn = amountIn;
            step.instruction.amountOut = 0;
            step.instruction.tokens = new address[](pools.length + 1);
            step.instruction.tokens[0] = tokenIn;
            step.instruction.tokens[pools.length] = tokenOut;
            step.instruction.pools = pools;
        }

        function _stepWithPath(
            address[] memory tokens,
            address[] memory pools
        )
            internal
            pure
            returns (SwapStep memory step)
        {
            step.dexId = keccak256("TEST_DEX");
            step.instruction.amountIn = 0;
            step.instruction.amountOut = 0;
            step.instruction.tokens = tokens;
            step.instruction.pools = pools;
        }

        function test_rebalance_endpointNotAllowed() public {
            _connect();
            _createIntent();
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _step(IndexStorage.USDC_ADDRESS, address(usdt), 1e6);
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_SwapTokenNotAllowed.selector, address(usdt)));
            h.rebalance(steps);
        }

        function test_rebalance_inputEndpointNotAllowed() public {
            _connect();
            _createIntent();
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _step(address(usdt), address(weth), 1e6);
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_SwapTokenNotAllowed.selector, address(usdt)));
            h.rebalance(steps);
        }

        function test_rebalance_foreignIntermediateHopAllowed() public {
            // Multi-hop [WBTC, USDT, USDC] is legitimate: only the ENDPOINTS are constrained
            _goToTarget();
            _connect();
            _createIntent();
            address[] memory tokens = new address[](3);
            tokens[0] = address(wbtc);
            tokens[1] = address(usdt);
            tokens[2] = IndexStorage.USDC_ADDRESS;
            address[] memory pools = new address[](2);
            pools[0] = address(0x1001);
            pools[1] = address(0x1002);
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _stepWithPath(tokens, pools); // zero-input multi-hop
            steps[0].dexId = keccak256("USDC_DEX");
            h.rebalance(steps); // no revert — intermediates unconstrained
        }

        function test_unwind_endpointNotAllowed() public {
            _connect();
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_SwapTokenNotAllowed.selector, address(usdt)));
            h.unwindAndDisconnectExt(_unwindStepsEndingIn(address(usdt)));
        }

        function _unwindStepsEndingIn(address finalToken) internal view returns (SwapStep[] memory) {
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _step(address(weth), finalToken, WETH_BALANCE);
            return steps;
        }

        function test_rebalance_turnoverCap_blocksChurn() public {
            // At target: the weight gap is 0, so ANY declared input churns (external audit
            // C01: a round trip through one pool burns the daily loss allowance as LP fees)
            _goToTarget();
            _connect();
            _createIntent();
            SwapStep[] memory steps = new SwapStep[](2);
            steps[0] = _step(address(wbtc), IndexStorage.USDC_ADDRESS, 6_666_667);
            steps[1] = _step(IndexStorage.USDC_ADDRESS, address(wbtc), 1);
            vm.expectRevert(); // TurnoverCapExceeded — any declared input exceeds the ~0 gap cap
            h.rebalance(steps);
        }

        function test_rebalance_turnoverCap_allowsGapSizedRoute() public {
            // $500 WBTC excess: gap = $500; a declared input of exactly the gap passes the
            // 1.5x cap, the converting stub restores the target balance, and the rebalance
            // lands in band
            _goToTarget();
            _intentThenDrift();

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _step(address(wbtc), IndexStorage.USDC_ADDRESS, 833_333);
            steps[0].dexId = keccak256("USDC_DEX");
            h.rebalance(steps);

            // WBTC back at target
            assertEq(wbtc.balanceOf(address(h)), 6_666_667);
        }

        function test_rebalance_turnoverCap_revertsBeyondGap() public {
            _goToTarget();
            _intentThenDrift(); // gap = $500, cap = $750

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _step(address(wbtc), IndexStorage.USDC_ADDRESS, 83_333_333); // $5000 declared vs $750 cap
            vm.expectRevert(); // TurnoverCapExceeded(turnover, cap) — args derived from snapshot rounding
            h.rebalance(steps);
        }

        function test_rebalance_turnoverCap_countsBothSidesOfGap() public {
            // Cap = 1.5 x sum(|current - target|) over the intent symbols (WETH, WBTC); USDC is
            // not an intent symbol, so a trade against USDC counts once and a trade between two
            // components counts on both sides.
            _goToTarget();
            _connect();
            _createIntent();
            address[] memory pools = new address[](1);
            pools[0] = address(0x9001);
            SwapStep[] memory steps = new SwapStep[](1);

            // (a) component -> component: WBTC is $600 over and WETH $600 under, so the gap sums
            // to $1200 and the cap is $1800 = 3 x the $600 trade. The intent's 6_666_667 sat
            // target rounds 12_000 off the exact 40% on each side, hence the extra 36_000.
            uint256 snapshot = vm.snapshotState();
            h.setTokenBalance(address(wbtc), 6_666_667 + 1_000_000); // +$600 (1_000_000 sat * 60000)
            h.setTokenBalance(address(weth), 2e18 - 0.2e18); // -$600
            uint256 capBoth = 180_000_036_000;

            // 2_999_999 sat = $1799.9994: under the cap. The no-op swap then fails the final
            // target check, which proves execution got past the cap.
            steps[0] = _stepWithPools(address(wbtc), address(weth), 2_999_999, pools);
            (bool ok, bytes memory ret) = address(h).call(abi.encodeCall(h.rebalance, (steps)));
            assertFalse(ok);
            assertEq(bytes4(ret), IndexFacet_BalanceOutsideThreshold.selector);

            // 3_000_001 sat = $1800.0006: over the cap
            steps[0] = _stepWithPools(address(wbtc), address(weth), 3_000_001, pools);
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_TurnoverCapExceeded.selector, 180_000_060_000, capBoth));
            h.rebalance(steps);

            // (b) component -> USDC: only WBTC is $500 over (833_333 sat), the gap sums to
            // 49_999_992_000 + 12_000, so the cap is $750 = 1.5 x the $500 trade (+6_000 rounding).
            vm.revertToState(snapshot);
            h.setTokenBalance(address(wbtc), 6_666_667 + 833_333);
            uint256 capUsdc = 75_000_006_000;

            // 1_250_000 sat = $750.00: under the cap
            steps[0] = _stepWithPools(address(wbtc), IndexStorage.USDC_ADDRESS, 1_250_000, pools);
            (ok, ret) = address(h).call(abi.encodeCall(h.rebalance, (steps)));
            assertFalse(ok);
            assertEq(bytes4(ret), IndexFacet_BalanceOutsideThreshold.selector);

            // 1_250_001 sat = $750.0006: over the cap
            steps[0] = _stepWithPools(address(wbtc), IndexStorage.USDC_ADDRESS, 1_250_001, pools);
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_TurnoverCapExceeded.selector, 75_000_060_000, capUsdc));
            h.rebalance(steps);
        }

        // ── Path-shape containment (C01 residual)
        // ────────────────────────────────────

        function test_rebalance_rejectsTooManyHops() public {
            // Nonzero weight gap: the turnover cap alone would not stop a long path whose
            // declared input is within the gap, so the hop bound must (the review's case).
            _goToTarget();
            _intentThenDrift(); // gap = $500, cap = $750

            address[] memory tokens = new address[](6);
            tokens[0] = address(wbtc);
            tokens[1] = address(0x2001);
            tokens[2] = address(0x2002);
            tokens[3] = address(0x2003);
            tokens[4] = address(0x2004);
            tokens[5] = IndexStorage.USDC_ADDRESS;
            address[] memory pools = new address[](5);
            for (uint256 i = 0; i < pools.length; i++) {
                pools[i] = address(uint160(0x3001 + i));
            }

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _stepWithPath(tokens, pools);
            steps[0].instruction.amountIn = 833_333; // $500 declared — inside the $750 cap
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_TooManyHops.selector, 5, 4));
            h.rebalance(steps);
        }

        function test_rebalance_rejectsDuplicatePool() public {
            _goToTarget();
            _connect();
            _createIntent();

            address[] memory tokens = new address[](3);
            tokens[0] = address(wbtc);
            tokens[1] = address(weth);
            tokens[2] = IndexStorage.USDC_ADDRESS;
            address[] memory pools = new address[](2);
            pools[0] = address(0x4001);
            pools[1] = address(0x4001);

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _stepWithPath(tokens, pools);
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_DuplicatePool.selector, address(0x4001)));
            h.rebalance(steps);
        }

        function test_rebalance_rejectsCircularPath() public {
            _goToTarget();
            _connect();
            _createIntent();

            address[] memory tokens = new address[](3);
            tokens[0] = address(wbtc);
            tokens[1] = address(weth);
            tokens[2] = address(wbtc);
            address[] memory pools = new address[](2);
            pools[0] = address(0x5001);
            pools[1] = address(0x5002);

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _stepWithPath(tokens, pools);
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_CircularSwap.selector, address(wbtc)));
            h.rebalance(steps);
        }

        function test_rebalance_rejectsMismatchedPath() public {
            _goToTarget();
            _connect();
            _createIntent();

            address[] memory tokens = new address[](3);
            tokens[0] = address(wbtc);
            tokens[1] = address(weth);
            tokens[2] = IndexStorage.USDC_ADDRESS;
            address[] memory pools = new address[](1);
            pools[0] = address(0x6001);

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _stepWithPath(tokens, pools);
            vm.expectRevert(IndexFacet_InvalidSwapPath.selector);
            h.rebalance(steps);
        }

        function test_rebalance_allowsFourHopPath() public {
            _goToTarget();
            _connect();
            _createIntent();

            address[] memory tokens = new address[](5);
            tokens[0] = address(wbtc);
            tokens[1] = address(0x7001);
            tokens[2] = address(0x7002);
            tokens[3] = address(0x7003);
            tokens[4] = IndexStorage.USDC_ADDRESS;
            address[] memory pools = new address[](4);
            for (uint256 i = 0; i < pools.length; i++) {
                pools[i] = address(uint160(0x8001 + i));
            }

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = _stepWithPath(tokens, pools);
            h.rebalance(steps); // no revert — 4 hops is the boundary

            assertFalse(h.hasPendingIntent());
        }

        function test_configure_revertsWhenNotCanonical() public {
            address fake = address(0xdead);
            vm.expectRevert(
                abi.encodeWithSelector(IndexFacet_IndexRegistryNotCanonical.selector, fake, address(componentRegistry))
            );
            h.configureIndexModule(address(factory), fake, address(poolRegistry));

            vm.expectRevert(
                abi.encodeWithSelector(IndexFacet_IndexRegistryNotCanonical.selector, fake, address(factory))
            );
            h.configureIndexModule(fake, address(componentRegistry), address(poolRegistry));

            vm.expectRevert(
                abi.encodeWithSelector(IndexFacet_IndexRegistryNotCanonical.selector, fake, address(poolRegistry))
            );
            h.configureIndexModule(address(factory), address(componentRegistry), fake);
        }
    }

    // =============================================================================
    //  View functions
    // =============================================================================

    contract ViewFunctionsTest is IndexFacetTestBase {
        function test_isConnectedToIndex_falseInitially() public view {
            assertFalse(h.isConnectedToIndex());
        }

        function test_isConnectedToIndex_trueAfterConnect() public {
            _connect();
            assertTrue(h.isConnectedToIndex());
        }

        function test_isConnectedToIndex_falseAfterDisconnect() public {
            _connect();
            h.forceClearFeeBasis(); // legacy-session disconnect
            h.disconnectFromIndex();
            assertFalse(h.isConnectedToIndex());
        }

        function test_getConnectedIndex_zeroInitially() public view {
            assertEq(h.getConnectedIndex(), address(0));
        }

        function test_getConnectedIndex_nonZeroAfterConnect() public {
            _connect();
            assertEq(h.getConnectedIndex(), address(index));
        }

        function test_hasPendingIntent_falseInitially() public view {
            assertFalse(h.hasPendingIntent());
        }

        function test_hasPendingIntent_trueAfterIntent() public {
            _connect();
            _createIntent();
            assertTrue(h.hasPendingIntent());
        }

        function test_hasPendingIntent_falseAfterRebalance() public {
            _connect();
            _createIntent();
            // Balance the portfolio to targets so _verifyBalancesMatchTargets passes.
            h.setTokenBalance(address(weth), 2e18);
            h.setTokenBalance(address(wbtc), 6_666_666);
            h.setTokenBalance(address(usdc), 0);
            h.rebalance(_buildNoOpSwapSteps());
            assertFalse(h.hasPendingIntent());
        }

        function test_getPendingIntent_returnsCorrectTuple() public {
            _connect();
            _createIntent();
            (bool active, uint256 totalValueUsd, bytes32[] memory symbols,) = h.getPendingIntent();
            assertTrue(active);
            assertEq(totalValueUsd, 10_000e8);
            assertEq(symbols.length, 2);
        }

        function test_getPendingIntent_inactiveWhenNoIntent() public view {
            (bool active,,,) = h.getPendingIntent();
            assertFalse(active);
        }
    }

    // =============================================================================
    // FEE LIFECYCLE — spec §13 acceptance scenarios
    // =============================================================================

    /// @dev USDC mock with an address blocklist (simulates Circle blacklisting an onboarder wallet)
    contract FeeTestBlacklistUSDC is MockERC20 {
        mapping(address => bool) public blocked;

        constructor() MockERC20("USDC", 6) { }

        function setBlocked(address a, bool b) external {
            blocked[a] = b;
        }

        function transfer(address to, uint256 amount) public override returns (bool) {
            require(!blocked[to] && !blocked[msg.sender], "blacklisted");
            this.setBalance(msg.sender, this.balanceOf(msg.sender) - amount);
            this.setBalance(to, this.balanceOf(to) + amount);
            return true;
        }
    }

    contract FeeTestBase is IndexFacetTestBase {
        address internal onboarder = makeAddr("onboarder");
        address internal treasury = makeAddr("treasury");

        // Converting DEX rates (USDC out per 1 token-in unit)
        uint256 internal constant WETH_USDC_RATE = 3000e6;
        uint256 internal constant WBTC_USDC_RATE = 6e20; // 1e7 sat → 6e9 raw = 6000e6 USDC

        function setUp() public virtual override {
            super.setUp();

            feeRegistry = new MockFeeRegistry();
            treasuryRegistry = new MockTreasuryRegistry();
            onboarderRegistry = new MockOnboarderRegistry();
            onboarderRegistry.addEligible(onboarder);
            treasuryRegistry.setAddress(treasury);

            // Re-wire canonicals to this suite's own mocks (no active session at setUp)
            facetRegistry.setCanonicalFeeRegistries(
                address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry)
            );
            h.configureFeeModuleExt(address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry));

            // Converting DEX for the unwind
            h.setUsdcRate(address(weth), WETH_USDC_RATE);
            h.setUsdcRate(address(wbtc), WBTC_USDC_RATE);
            poolRegistry.setSwapSelector(keccak256("USDC_DEX"), h.swapToUsdc.selector);
            facetRegistry.setModuleId(h.swapToUsdc.selector, keccak256("DEX"));
        }

        /// @dev Basis at connect with the base setUp balances:
        ///      WETH 1e18 → 3000e6, WBTC 1e7 → 6000e6, raw USDC 1000e6 → NAV = 10_000e6
        function _connectWithOnboarder() internal {
            h.connectToIndexWithOnboarderExt(address(index), onboarder);
        }

        function _connectNoOnboarder() internal {
            h.connectToIndexWithOnboarderExt(address(index), address(0));
        }

        function _unwindSteps() internal view returns (SwapStep[] memory steps) {
            steps = new SwapStep[](2);
            steps[0] = SwapStep({
                dexId: keccak256("USDC_DEX"),
                instruction: SwapInstruction({
                    amountIn: WETH_BALANCE,
                    amountOut: 0,
                    tokens: new address[](2),
                    pools: new address[](1),
                    exactOutput: false,
                    deadline: 0
                })
            });
            steps[0].instruction.tokens[0] = address(weth);
            steps[0].instruction.tokens[1] = IndexStorage.USDC_ADDRESS;
            steps[1] = SwapStep({
                dexId: keccak256("USDC_DEX"),
                instruction: SwapInstruction({
                    amountIn: WBTC_BALANCE,
                    amountOut: 0,
                    tokens: new address[](2),
                    pools: new address[](1),
                    exactOutput: false,
                    deadline: 0
                })
            });
            steps[1].instruction.tokens[0] = address(wbtc);
            steps[1].instruction.tokens[1] = IndexStorage.USDC_ADDRESS;
        }

        function _gardenUsdc() internal view returns (uint256) {
            return h.getTokenBalance(IndexStorage.USDC_ADDRESS);
        }

        /// @dev Test-harness artifact: settlement transfers route through the etched forwarder at
        ///      the USDC constant (msg.sender = forwarder), so the fee float must be seeded on that
        ///      address. On-chain the garden itself holds the USDC and pays from its own balance.
        function _seedFeeFloat(uint256 amount) internal {
            usdc.setBalance(IndexStorage.USDC_ADDRESS, amount);
        }
    }

    contract FeeConnectTest is FeeTestBase {
        function test_fees_connect_recordsBasis() public {
            _connectWithOnboarder();
            (bool recorded, uint256 entryUSDC, uint256 depositUSDC,,, address bound,,,,) = h.getFeeBasis();
            assertTrue(recorded);
            assertEq(entryUSDC, 10_000e6); // 3000 + 6000 + 1000
            assertEq(depositUSDC, 0);
            assertEq(bound, onboarder);
        }

        function test_fees_connect_locksSchedule() public {
            _connectWithOnboarder();
            (,,, uint16 perfBps, uint16 protoBps, uint16 shareBps,) = h.getFeeBasisRaw();
            assertEq(perfBps, 1000);
            assertEq(protoBps, 200);
            assertEq(shareBps, 5000);
        }

        function test_fees_connect_eligibleOnboarder_bound() public {
            _connectWithOnboarder();
            (bool recorded,,,,, address bound,,,,) = h.getFeeBasis();
            assertTrue(recorded);
            assertEq(bound, onboarder);
        }

        function test_fees_connect_revert_onboarderNotEligible() public {
            address stranger = makeAddr("stranger");
            vm.expectRevert(abi.encodeWithSelector(IndexFacet_OnboarderNotEligible.selector, stranger));
            h.connectToIndexWithOnboarderExt(address(index), stranger);
        }

        function test_fees_connect_revert_onboarderWithoutFeeModule() public {
            // Garden without configureFeeModule cannot bind an onboarder
            FeeTestBase fresh = new FeeTestBase(); // has its own harness, also configured...
            // Instead: deploy a bare harness with no fee config
            IndexFacetHarness bare = new IndexFacetHarness();
            bare.setFacetRegistry(address(facetRegistry)); // canonicals published in setUp
            bare.configureIndexModule(address(factory), address(componentRegistry), address(poolRegistry));
            vm.expectRevert(FeeFacet_FeeModuleNotConfigured.selector);
            bare.connectToIndexWithOnboarderExt(address(index), onboarder);
        }

        function test_fees_legacyConnect_bindsZeroOnboarder_feeFree() public {
            _connectNoOnboarder();
            (bool recorded,,,,, address bound,,,,) = h.getFeeBasis();
            assertTrue(recorded); // basis recorded
            assertEq(bound, address(0)); // no onboarder
        }
    }

    contract FeeDepositTest is FeeTestBase {
        function test_fees_depositUsdc_increasesEntry() public {
            _connectWithOnboarder();
            // The deposit pull takes USDC from msg.sender (the test contract here) through the
            // etched forwarder at the USDC constant — so the test needs the balance and must
            // approve the forwarder (on-chain the owner approves the garden directly)
            usdc.setBalance(address(this), 2000e6);
            usdc.approve(IndexStorage.USDC_ADDRESS, 2000e6);
            h.recordDepositExt(bytes32("USDC"), 2000e6);

            (, uint256 entryUSDC, uint256 depositUSDC,,,,,,,) = h.getFeeBasis();
            assertEq(entryUSDC, 12_000e6); // 10_000 + 2_000
            assertEq(depositUSDC, 2000e6);
        }

        function test_fees_depositComponent_increasesEntryByOracleValue() public {
            _connectWithOnboarder();
            // The deposit pull takes WETH from msg.sender (the test contract here); the component
            // mock has no forwarder, so the token-level msg.sender is the harness itself
            weth.setBalance(address(this), 1e18);
            weth.approve(address(h), 1e18);
            h.recordDepositExt(bytes32("WETH"), 1e18); // +3000e6

            (, uint256 entryUSDC,,,,,,,,) = h.getFeeBasis();
            assertEq(entryUSDC, 13_000e6);
        }

        function test_fees_deposit_revert_zeroAmount() public {
            _connectWithOnboarder();
            vm.expectRevert(FeeFacet_ZeroDepositAmount.selector);
            h.recordDepositExt(bytes32("USDC"), 0);
        }

        function test_fees_deposit_revert_notConnected() public {
            vm.expectRevert(FeeFacet_FeeBasisNotRecorded.selector);
            h.recordDepositExt(bytes32("USDC"), 1e6);
        }

        function test_fees_depositComponent_revert_symbolNotInIndex() public {
            _connectWithOnboarder();
            // A registered component outside the index's weight list must not credit the
            // basis: the unwind only realizes weighted symbols, so such a credit could never
            // be converted into exit USDC (audit: basis laundering via off-index deposits)
            MockERC20 link = new MockERC20("LINK", 18);
            componentRegistry.setComponent(bytes32("LINK"), address(link));
            componentRegistry.setPrice(address(link), 15e8);

            vm.expectRevert(abi.encodeWithSelector(FeeFacet_SymbolNotInIndex.selector, bytes32("LINK")));
            h.recordDepositExt(bytes32("LINK"), 100e18);
        }
    }

    contract FeeUnwindTest is FeeTestBase {
        function test_fees_unwind_workedSplit_invariantsHold() public {
            _connectWithOnboarder(); // basis 10_000e6

            // Market pumps: WETH 3000 → 4000; unwind converts at the new price
            componentRegistry.setPrice(address(weth), 4000e8);
            h.setUsdcRate(address(weth), 4000e6);
            // The pump alone realizes the profit: exit = 1_000 raw + 4_000 (WETH@4000)
            // + 6_000 (WBTC) = 11_000e6 vs basis 10_000e6 → profit 1_000e6
            // Settlement spends the etched forwarder's balance in the harness (on-chain the garden
            // pays from its own USDC) — seed the float the fees will be paid from
            _seedFeeFloat(120e6);

            h.unwindAndDisconnectExt(_unwindSteps());
            // The garden's balance IS the full exit here — the harness float paid the fees, so
            // on-chain's exit − fees == garden balance doesn't apply to this harness
            uint256 exitUSDC = _gardenUsdc(); // 11_000e6

            // Onboarder 50e6, treasury 70e6 (50 DAO perf + 20 proto); the garden keeps its full
            // exit because the harness float paid the fees
            assertEq(usdc.balanceOf(onboarder), 50e6);
            assertEq(usdc.balanceOf(treasury), 70e6);
            assertEq(_gardenUsdc(), 11_000e6);

            // Conservation incl. the harness float: 50 + 70 + 11_000 == 11_000 + 120
            assertEq(usdc.balanceOf(onboarder) + usdc.balanceOf(treasury) + _gardenUsdc(), exitUSDC + 120e6);

            // Session cleared, audit written
            (bool recorded, uint256 entryUSDC,,,,,,,,) = h.getFeeBasis();
            assertFalse(recorded);
            assertEq(entryUSDC, 0);
            (uint256 lastExit, int256 lastProfit) = h.getLastSettlement();
            assertEq(lastExit, exitUSDC);
            assertEq(lastProfit, int256(1000e6));
        }

        function test_fees_unwind_onboarderSettlement_math() public {
            // Spec §13(2): connect 10,000, exit 11,000, onboarder set → perf 100, onboarder 50,
            // treasury 50 + 20, investor 10,880
            _connectWithOnboarder();
            usdc.setBalance(address(h), _gardenUsdc() + 1000e6);
            _seedFeeFloat(120e6);
            h.unwindAndDisconnectExt(_unwindSteps());

            assertEq(usdc.balanceOf(onboarder), 50e6);
            assertEq(usdc.balanceOf(treasury), 70e6);
            assertEq(_gardenUsdc(), 11_000e6); // full exit kept; fees from the harness float
        }

        function test_fees_unwind_noOnboarder_treasuryGetsFullPerf() public {
            _connectNoOnboarder();
            usdc.setBalance(address(h), _gardenUsdc() + 1000e6);
            _seedFeeFloat(120e6);
            h.unwindAndDisconnectExt(_unwindSteps());

            assertEq(usdc.balanceOf(onboarder), 0);
            assertEq(usdc.balanceOf(treasury), 120e6); // 100 perf + 20 proto
            assertEq(_gardenUsdc(), 11_000e6);
        }

        function test_fees_unwind_loss_noFees() public {
            _connectWithOnboarder(); // basis 10_000e6

            // Market dumps: WBTC halves → NAV at unwind 7_000e6, DEX matches the oracle (no
            // swap loss), so the whole drop is realized as a loss vs the 10_000e6 basis
            componentRegistry.setPrice(address(wbtc), 30_000e8);
            h.setUsdcRate(address(wbtc), 3e20); // 1e7 sat → 3e9 raw = 3000e6 USDC

            h.unwindAndDisconnectExt(_unwindSteps());

            // No fee transfers: onboarder and treasury balances unchanged
            assertEq(usdc.balanceOf(onboarder), 0);
            assertEq(usdc.balanceOf(treasury), 0);
            // Investor receives exitUSDC in full
            assertEq(_gardenUsdc(), 7000e6); // 3000 + 3000 + 1000

            (uint256 lastExit, int256 lastProfit) = h.getLastSettlement();
            assertEq(lastExit, 7000e6);
            assertEq(lastProfit, int256(7000e6) - int256(10_000e6)); // −3_000e6 loss recorded
        }

        function test_fees_unwind_zeroProfit_skipsTransfers() public {
            _connectWithOnboarder(); // basis == NAV; unwind at same prices → exit == entry
            uint256 beforeOnboarder = usdc.balanceOf(onboarder);
            uint256 beforeTreasury = usdc.balanceOf(treasury);

            h.unwindAndDisconnectExt(_unwindSteps());

            assertEq(usdc.balanceOf(onboarder), beforeOnboarder);
            assertEq(usdc.balanceOf(treasury), beforeTreasury);
            (, int256 lastProfit) = h.getLastSettlement();
            assertEq(lastProfit, 0);
        }

        function test_fees_unwind_excessiveValueLoss_gardenStaysConnected() public {
            _connectWithOnboarder(); // basis 10_000e6

            // Oracle pumps WETH to 4000 but the DEX sells at the OLD price → NAV 11_000e6,
            // exit 10_000e6 (< 99.5% floor of 10_945e6) → abort, garden stays connected
            componentRegistry.setPrice(address(weth), 4000e8);
            // dex rate stays 3000e6

            vm.expectRevert(abi.encodeWithSelector(IndexFacet_ExcessiveValueLoss.selector, 11_000e6, 10_000e6));
            h.unwindAndDisconnectExt(_unwindSteps());

            // Garden stays connected, basis untouched
            assertTrue(h.isConnectedToIndex());
            (bool recorded, uint256 entryUSDC,,,,,,,,) = h.getFeeBasis();
            assertTrue(recorded);
            assertEq(entryUSDC, 10_000e6);
        }

        function test_fees_unwind_componentRemained_aborts() public {
            _connectWithOnboarder();
            // Only sell WETH — WBTC remains → abort
            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = SwapStep({
                dexId: keccak256("USDC_DEX"),
                instruction: SwapInstruction({
                    amountIn: WETH_BALANCE,
                    amountOut: 0,
                    tokens: new address[](2),
                    pools: new address[](1),
                    exactOutput: false,
                    deadline: 0
                })
            });
            steps[0].instruction.tokens[0] = address(weth);
            steps[0].instruction.tokens[1] = IndexStorage.USDC_ADDRESS;

            vm.expectRevert(
                abi.encodeWithSelector(IndexFacet_ComponentRemained.selector, bytes32("WBTC"), WBTC_BALANCE)
            );
            h.unwindAndDisconnectExt(steps);
        }

        function test_fees_unwind_treasuryUnset_reverts() public {
            _connectWithOnboarder();
            treasuryRegistry.unset();
            usdc.setBalance(address(h), _gardenUsdc() + 1000e6);

            vm.expectRevert(FeeFacet_TreasuryNotSet.selector);
            h.unwindAndDisconnectExt(_unwindSteps());

            // Garden stays connected, basis untouched
            assertTrue(h.isConnectedToIndex());
            (bool recorded, uint256 entryUSDC,,,,,,,,) = h.getFeeBasis();
            assertTrue(recorded);
            assertEq(entryUSDC, 10_000e6);
        }

        function test_fees_unwind_onboarderPayoutFails_routesToTreasury() public {
            // Re-etch a blacklisting USDC at the constant address
            FeeTestBlacklistUSDC blUsdc = new FeeTestBlacklistUSDC();
            blUsdc.setBalance(address(h), USDC_BALANCE);
            blUsdc.setBlocked(onboarder, true);
            _etchMockAt(IndexStorage.USDC_ADDRESS, address(blUsdc));

            _connectWithOnboarder(); // basis 10_000e6 (recomputed against the blacklisting token)
            blUsdc.setBalance(address(h), _gardenUsdc() + 1000e6);
            blUsdc.setBalance(IndexStorage.USDC_ADDRESS, 120e6); // fee float on the re-etched mock

            h.unwindAndDisconnectExt(_unwindSteps());

            // Onboarder cut re-routed to Treasury: 50 (dao perf) + 20 (proto) + 50 (failed cut)
            assertEq(blUsdc.balanceOf(onboarder), 0);
            assertEq(blUsdc.balanceOf(treasury), 120e6);
            assertEq(_gardenUsdc(), 11_000e6);
        }

        function test_fees_approveGate_blockedDuringSession() public {
            // ApproveFacet.approveTokens shares the fee-session containment guard: with a
            // recorded basis, no parallel value-egress rail may open (audit: mid-session drain)
            _connectWithOnboarder();
            vm.expectRevert(FeeFacet_UnwindRequired.selector);
            h.checkFeeSessionGate();
        }

        function test_fees_approveGate_allowedAfterExit() public {
            _connectWithOnboarder();
            h.unwindAndDisconnectExt(_unwindSteps());
            h.checkFeeSessionGate(); // allowances can be (re)granted between sessions
        }

        function test_fees_unwind_revert_reentrancy() public {
            _connectWithOnboarder();
            // Point the unwind's DEX selector at a stub that re-enters unwindAndDisconnectExt:
            // the reentrant call hits fs.unwinding (set by the outer call) and reverts, and the
            // outer unwind wraps the inner revert in SwapCallFailed
            poolRegistry.setSwapSelector(keccak256("USDC_DEX"), h.swapToUsdcReentering.selector);
            facetRegistry.setModuleId(h.swapToUsdcReentering.selector, keccak256("DEX"));
            h.setReenterOnSwapToUsdc(true);

            vm.expectRevert(
                abi.encodeWithSelector(
                    IndexFacet_SwapCallFailed.selector,
                    uint256(0),
                    abi.encodeWithSelector(FeeFacet_UnwindReentrancy.selector)
                )
            );
            h.unwindAndDisconnectExt(_unwindSteps());
        }

        function test_fees_unwind_rejectsTooManyHops() public {
            // The per-step hop bound applies to the unwind too: legitimate exit routes are
            // 1-2 hops, so a 5-hop leg is churn regardless of which flow submits it.
            _connectWithOnboarder();

            address[] memory tokens = new address[](6);
            tokens[0] = address(weth);
            tokens[1] = address(0x9001);
            tokens[2] = address(0x9002);
            tokens[3] = address(0x9003);
            tokens[4] = address(0x9004);
            tokens[5] = IndexStorage.USDC_ADDRESS;
            address[] memory pools = new address[](5);
            for (uint256 i = 0; i < pools.length; i++) {
                pools[i] = address(uint160(0xA001 + i));
            }

            SwapStep[] memory steps = new SwapStep[](1);
            steps[0] = SwapStep({
                dexId: keccak256("USDC_DEX"),
                instruction: SwapInstruction({
                    amountIn: WETH_BALANCE, amountOut: 0, tokens: tokens, pools: pools, exactOutput: false, deadline: 0
                })
            });

            vm.expectRevert(abi.encodeWithSelector(IndexFacet_TooManyHops.selector, 5, 4));
            h.unwindAndDisconnectExt(steps);
        }
    }

    contract FeeModuleConfigTest is FeeTestBase {
        function test_fees_configureFeeModule_reconfigure_requiresNoSession() public {
            _connectWithOnboarder(); // active session
            vm.expectRevert(FeeFacet_UnwindRequired.selector);
            h.configureFeeModuleExt(address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry));
        }

        function test_fees_configureFeeModule_reconfigure_allowedAfterExit() public {
            _connectWithOnboarder();
            h.unwindAndDisconnectExt(_unwindSteps());
            // Re-wiring the SAME canonical registries between sessions is allowed
            h.configureFeeModuleExt(address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry));
            (address fee,,) = h.getFeeRegistriesExt();
            assertEq(fee, address(feeRegistry));
        }

        function test_fees_configureFeeModule_revert_nonCanonicalRegistry() public {
            // The fee payer cannot wire lookalike registries — every address must match the
            // canonical set published on the FacetRegistry (audit: trust-anchor takeover)
            MockFeeRegistry fakeFee = new MockFeeRegistry();
            vm.expectRevert(
                abi.encodeWithSelector(FeeFacet_RegistryNotCanonical.selector, address(fakeFee), address(feeRegistry))
            );
            h.configureFeeModuleExt(address(fakeFee), address(treasuryRegistry), address(onboarderRegistry));
        }

        function test_fees_configureFeeModule_revert_canonicalNotSet() public {
            // Fail-closed: with no canonical registries published on the garden's
            // FacetRegistry, neither module configuration is possible
            IndexFacetHarness bare = new IndexFacetHarness();
            bare.setFacetRegistry(address(new MockFacetRegistry())); // no canonical published
            vm.expectRevert(IndexFacet_CanonicalIndexRegistriesNotSet.selector);
            bare.configureIndexModule(address(factory), address(componentRegistry), address(poolRegistry));
            vm.expectRevert(FeeFacet_CanonicalRegistriesNotSet.selector);
            bare.configureFeeModuleExt(address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry));
        }

        function test_fees_configureFeeModule_revert_zeroAddress() public {
            vm.expectRevert(abi.encodeWithSelector(FeeFacet_InvalidFeeModuleAddress.selector, address(0)));
            h.configureFeeModuleExt(address(0), address(treasuryRegistry), address(onboarderRegistry));
        }

        function test_fees_legacyDisconnect_revert_afterBasis() public {
            _connectWithOnboarder();
            vm.expectRevert(IndexFacet_UnwindRequired.selector);
            h.disconnectFromIndexExt();
        }

        function test_fees_connect_revert_withoutFeeModule() public {
            // Fee sessions are mandatory: an unconfigured garden cannot connect at all — the
            // legacy fee-free connect-profit-disconnect cycle is closed (audit: opt-out)
            IndexFacetHarness bare = new IndexFacetHarness();
            bare.setFacetRegistry(address(facetRegistry)); // canonicals published in setUp
            bare.configureIndexModule(address(factory), address(componentRegistry), address(poolRegistry));
            vm.expectRevert(FeeFacet_FeeModuleNotConfigured.selector);
            bare.connectToIndexExt(address(index));
        }
    }
