// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import { Vm } from "forge-std/Vm.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { DiamondTestBase } from "./DiamondTestBase.sol";
import { IUpgrade } from "src/garden/facets/baseFacets/upgrade/IUpgrade.sol";
import { IERC173 } from "src/interfaces/IERC173.sol";
import { IIndex, SwapStep } from "src/garden/facets/indexFacets/IIndex.sol";
import { IndexFacet } from "src/garden/facets/indexFacets/IndexFacet.sol";
import { IndexStorage } from "src/garden/facets/indexFacets/IndexStorage.sol";
import { FeeFacet } from "src/garden/facets/feeFacet/FeeFacet.sol";
import { ApproveFacet } from "src/garden/facets/utilityFacets/ApproveFacet.sol";

import {
    MockIndexFactory,
    MockIndex,
    MockComponentRegistry,
    MockPoolRegistry,
    MockFeeRegistry,
    MockTreasuryRegistry,
    MockOnboarderRegistry
} from "../IndexFacets/unit/IndexFacetTest.t.sol";
import { WeirdApproveToken, IApproveObserver } from "../mock/WeirdApproveTokens.sol";

interface IApproveTokens {
    function approveTokens(address[] calldata tokens, address spender) external;
    function revokeTokens(address[] calldata tokens, address spender) external;
}

/// @title ApprovalLifecycleBase
/// @notice Real diamond (IndexFacet + FeeFacet + ApproveFacet + base facets) with mock protocol
///         services, used by the Sprint 1 slice 1 spec tests (connect grants, exit revokes).
/// @dev Expected values in the tests come from slice1-brief.md, never from the implementation.
///      USDC_ADDRESS holds an etched `WeirdApproveToken`, so allowances are recorded against the
///      Garden (no CALL-forwarder quirk). All balances are zero: NAV is 0, so an unwind with no
///      swap steps is a legal exit.
abstract contract ApprovalLifecycleBase is DiamondTestBase, IApproveObserver {
    event RebalancerApprovalsGranted(address indexed rebalancer, address[] tokens);
    event RebalancerApprovalsSkipped(address index);
    event RebalancerApprovalsRevoked(address[] tokens, address[] spenders);

    address internal constant USDC = IndexStorage.USDC_ADDRESS;
    address internal constant R1 = address(0xB0B);
    address internal constant R2 = address(0xB0B2);

    address internal garden;
    address internal gardenOwnerAddr;
    MockIndexFactory internal factory;
    MockIndex internal index;
    MockComponentRegistry internal componentRegistry;
    MockPoolRegistry internal poolRegistry;
    address internal onboarder = makeAddr("onboarder");

    /// @dev Components of the current index, in symbol order.
    address[] internal comps;

    struct ApproveObs {
        address token;
        address spender;
        uint256 amount;
        bool connected;
        address connectedIndex;
        uint256 version;
        uint256 trackedLen;
        bool basisRecorded;
        bool indexConnectCalled;
        bool indexDisconnectCalled;
    }

    ApproveObs[] internal obs;

    /// @dev Override to return address(0) for a registry that never published a Rebalancer.
    function _initialRebalancer() internal view virtual returns (address) {
        return R1;
    }

    function setUp() public virtual override {
        super.setUp();
        gardenOwnerAddr = gardenOwner;

        factory = new MockIndexFactory();
        index = new MockIndex();
        componentRegistry = new MockComponentRegistry();
        poolRegistry = new MockPoolRegistry();
        factory.setRegistered(address(index), true);

        MockFeeRegistry feeRegistry = new MockFeeRegistry();
        MockTreasuryRegistry treasuryRegistry = new MockTreasuryRegistry();
        MockOnboarderRegistry onboarderRegistry = new MockOnboarderRegistry();
        treasuryRegistry.setAddress(makeAddr("treasury"));
        onboarderRegistry.addEligible(onboarder);

        registry.setCanonicalIndexRegistries(address(factory), address(componentRegistry), address(poolRegistry));
        registry.setCanonicalFeeRegistries(address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry));
        if (_initialRebalancer() != address(0)) registry.setCanonicalRebalancer(_initialRebalancer());

        _registerModule(INDEX_MODULE);
        _addFacetToModule(INDEX_MODULE, address(new IndexFacet()), _indexSelectors());
        _addFacetToModule(INDEX_MODULE, address(new FeeFacet()), _feeSelectors());
        _addFacetToModule(INDEX_MODULE, address(new ApproveFacet()), _approveSelectors());
        bytes32[] memory modules = new bytes32[](1);
        modules[0] = INDEX_MODULE;
        _addGardenType(GARDEN_TYPE_INDEX, modules);
        garden = _deployGarden(GARDEN_TYPE_INDEX, gardenOwner);
        _performUpgrade(garden, gardenOwner);

        vm.etch(USDC, address(new WeirdApproveToken()).code);

        vm.startPrank(gardenOwner);
        IndexFacet(garden).configureIndexModule(address(factory), address(componentRegistry), address(poolRegistry));
        FeeFacet(garden).configureFeeModule(address(feeRegistry), address(treasuryRegistry), address(onboarderRegistry));
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ selectors

    function _indexSelectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](11);
        s[0] = IndexFacet.configureIndexModule.selector;
        s[1] = IIndex.connectToIndex.selector;
        s[2] = IIndex.connectToIndexWithOnboarder.selector;
        s[3] = IIndex.disconnectFromIndex.selector;
        s[4] = IIndex.unwindAndDisconnect.selector;
        s[5] = IIndex.rebalanceIntent.selector;
        s[6] = IIndex.rebalance.selector;
        s[7] = IIndex.isConnectedToIndex.selector;
        s[8] = IIndex.getConnectedIndex.selector;
        s[9] = IIndex.hasPendingIntent.selector;
        s[10] = IIndex.getPendingIntent.selector;
    }

    function _feeSelectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](2);
        s[0] = FeeFacet.configureFeeModule.selector;
        s[1] = FeeFacet.getFeeBasis.selector;
    }

    function _approveSelectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](2);
        s[0] = ApproveFacet.approveTokens.selector;
        s[1] = ApproveFacet.revokeTokens.selector;
    }

    // ------------------------------------------------------------------ index and tokens

    function _newToken() internal returns (WeirdApproveToken t) {
        t = new WeirdApproveToken();
    }

    /// @dev Registers `n` fresh components under symbols "C0".."C{n-1}" and sets them as the index weights.
    function _setIndexComponents(uint256 n) internal returns (address[] memory out) {
        out = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = address(_newToken());
        }
        _setIndexTokens(out);
    }

    /// @dev Maps symbol i to `tokens[i]` (a repeated address gives two symbols for one token).
    function _setIndexTokens(address[] memory tokens) internal {
        bytes32[] memory syms = new bytes32[](tokens.length);
        uint256[] memory wts = new uint256[](tokens.length);
        delete comps;
        for (uint256 i = 0; i < tokens.length; i++) {
            syms[i] = bytes32(abi.encodePacked("C", bytes1(uint8(48 + i))));
            wts[i] = 1e18 / tokens.length;
            componentRegistry.setComponent(syms[i], tokens[i]);
            componentRegistry.setPrice(tokens[i], 1e8);
            comps.push(tokens[i]);
        }
        componentRegistry.setPrice(USDC, 1e8);
        index.setWeights(syms, wts);
    }

    /// @dev Session tokens per brief B1/B10: components plus USDC_ADDRESS, duplicate addresses removed.
    function _expectedSession(address[] memory components) internal pure returns (address[] memory out) {
        address[] memory tmp = new address[](components.length + 1);
        uint256 n;
        for (uint256 i = 0; i <= components.length; i++) {
            address t = i == components.length ? USDC : components[i];
            bool seen;
            for (uint256 j = 0; j < n; j++) {
                if (tmp[j] == t) seen = true;
            }
            if (!seen) tmp[n++] = t;
        }
        out = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = tmp[i];
        }
    }

    function _session() internal view returns (address[] memory) {
        return _expectedSession(comps);
    }

    function _observeAll() internal {
        address[] memory s = _session();
        for (uint256 i = 0; i < s.length; i++) {
            WeirdApproveToken(s[i]).setObserver(address(this));
        }
    }

    function onApprove(address token, address spender, uint256 amount) external override {
        bool connected = IIndex(garden).isConnectedToIndex();
        address connectedIndex = IIndex(garden).getConnectedIndex();
        (bool basisRecorded,,,,,,,,,) = FeeFacet(garden).getFeeBasis();
        obs.push(
            ApproveObs({
                token: token,
                spender: spender,
                amount: amount,
                connected: connected,
                connectedIndex: connectedIndex,
                version: _version(),
                trackedLen: _trackedLen(),
                basisRecorded: basisRecorded,
                indexConnectCalled: index.connectCalled(),
                indexDisconnectCalled: index.disconnectCalled()
            })
        );
    }

    // ------------------------------------------------------------------ actions

    function _connect() internal {
        vm.prank(gardenOwner);
        IIndex(garden).connectToIndex(address(index));
    }

    function _connectWithOnboarder() internal {
        vm.prank(gardenOwner);
        IIndex(garden).connectToIndexWithOnboarder(address(index), onboarder);
    }

    /// @dev Exit through unwindAndDisconnect (`unwind`) or the legacy disconnect path. The legacy path
    ///      only runs for a fee-free session, so the recorded basis flag is cleared in storage first.
    function _exit(bool unwind) internal {
        if (unwind) {
            vm.prank(gardenOwner);
            IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        } else {
            _clearBasisFlag();
            vm.prank(gardenOwner);
            IIndex(garden).disconnectFromIndex();
        }
    }

    /// @dev FeeStorage packs `basisRecorded` into the slot of `onboarderRegistry` (slot 3, byte offset 20).
    function _clearBasisFlag() internal {
        bytes32 slot = bytes32(uint256(keccak256(bytes("FeeStorage")) & ~bytes32(uint256(0xff))) + 3);
        uint256 word = uint256(vm.load(garden, slot));
        vm.store(garden, slot, bytes32(word & ~(uint256(0xff) << 160)));
    }

    function _approveTokens(address[] memory tokens, address spender) internal {
        vm.prank(gardenOwner);
        IApproveTokens(garden).approveTokens(tokens, spender);
    }

    // ------------------------------------------------------------------ ApproveStorage via vm.load

    function _s() internal pure returns (uint256) {
        return uint256(keccak256(bytes("ApproveStorage")) & ~bytes32(uint256(0xff)));
    }

    function _version() internal view returns (uint256) {
        return uint256(vm.load(garden, bytes32(_s())));
    }

    function _trackedLen() internal view returns (uint256) {
        return uint256(vm.load(garden, bytes32(_s() + 1)));
    }

    function _trackedAt(uint256 i) internal view returns (address) {
        bytes32 data = keccak256(abi.encode(_s() + 1));
        return address(uint160(uint256(vm.load(garden, bytes32(uint256(data) + i)))));
    }

    function _spendersBase(address token) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(token, _s() + 3)));
    }

    function _spendersLen(address token) internal view returns (uint256) {
        return uint256(vm.load(garden, bytes32(_spendersBase(token))));
    }

    function _spenderAt(address token, uint256 i) internal view returns (address) {
        bytes32 data = keccak256(abi.encode(_spendersBase(token)));
        return address(uint160(uint256(vm.load(garden, bytes32(uint256(data) + i)))));
    }

    function _isTracked(address token, address spender) internal view returns (bool) {
        uint256 n = _spendersLen(token);
        for (uint256 i = 0; i < n; i++) {
            if (_spenderAt(token, i) == spender) return true;
        }
        return false;
    }

    function _trackedTokens() internal view returns (address[] memory out) {
        out = new address[](_trackedLen());
        for (uint256 i = 0; i < out.length; i++) {
            out[i] = _trackedAt(i);
        }
    }

    /// @dev Asserts B4's "tracked set is empty" at the raw storage level for every token in `tokens`.
    function _assertNothingTracked(address[] memory tokens) internal view {
        assertEq(_trackedLen(), 0, "approvedTokens length");
        assertEq(uint256(vm.load(garden, bytes32(uint256(keccak256(abi.encode(_s() + 1)))))), 0, "values[0] dirty");
        for (uint256 i = 0; i < tokens.length; i++) {
            assertEq(_spendersLen(tokens[i]), 0, "spenders length");
            bytes32 posSlot = keccak256(abi.encode(bytes32(uint256(uint160(tokens[i]))), _s() + 2));
            assertEq(uint256(vm.load(garden, posSlot)), 0, "token position dirty");
        }
    }

    function _allowance(address token, address spender) internal view returns (uint256) {
        return IERC20(token).allowance(garden, spender);
    }

    /// @dev B1 postcondition for connect with `r != 0`.
    function _assertGranted(address[] memory tokens, address r) internal view {
        for (uint256 i = 0; i < tokens.length; i++) {
            assertEq(_allowance(tokens[i], r), type(uint256).max, "allowance != max");
            assertTrue(_isTracked(tokens[i], r), "pair not tracked");
        }
        assertEq(_version(), 1, "layout version");
    }

    /// @dev B4 postcondition for every (token, spender) in `tokens` x `spenders`.
    function _assertRevoked(address[] memory tokens, address[] memory spenders) internal view {
        for (uint256 i = 0; i < tokens.length; i++) {
            for (uint256 j = 0; j < spenders.length; j++) {
                assertEq(_allowance(tokens[i], spenders[j]), 0, "allowance != 0");
            }
        }
        _assertNothingTracked(tokens);
    }

    function _one(address a) internal pure returns (address[] memory o) {
        o = new address[](1);
        o[0] = a;
    }

    // ------------------------------------------------------------------ event decoding

    function _gardenLogs(Vm.Log[] memory logs, bytes32 topic0) internal view returns (Vm.Log[] memory out) {
        uint256 n;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == garden && logs[i].topics[0] == topic0) n++;
        }
        out = new Vm.Log[](n);
        n = 0;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == garden && logs[i].topics[0] == topic0) out[n++] = logs[i];
        }
    }

    function _granted(Vm.Log[] memory logs) internal view returns (Vm.Log[] memory) {
        return _gardenLogs(logs, RebalancerApprovalsGranted.selector);
    }

    function _skipped(Vm.Log[] memory logs) internal view returns (Vm.Log[] memory) {
        return _gardenLogs(logs, RebalancerApprovalsSkipped.selector);
    }

    function _revoked(Vm.Log[] memory logs) internal view returns (Vm.Log[] memory) {
        return _gardenLogs(logs, RebalancerApprovalsRevoked.selector);
    }

    function _decodeGranted(Vm.Log memory l) internal pure returns (address r, address[] memory tokens) {
        r = address(uint160(uint256(l.topics[1])));
        tokens = abi.decode(l.data, (address[]));
    }

    function _decodeRevoked(Vm.Log memory l) internal pure returns (address[] memory t, address[] memory s) {
        (t, s) = abi.decode(l.data, (address[], address[]));
    }

    /// @dev Order-insensitive comparison of two address lists; also fails on duplicates in `got`.
    function _assertSameSet(address[] memory got, address[] memory want, string memory what) internal pure {
        assertEq(got.length, want.length, string.concat(what, ": length"));
        for (uint256 i = 0; i < got.length; i++) {
            bool found;
            for (uint256 j = 0; j < want.length; j++) {
                if (got[i] == want[j]) found = true;
            }
            assertTrue(found, string.concat(what, ": unexpected element"));
            for (uint256 k = i + 1; k < got.length; k++) {
                assertTrue(got[i] != got[k], string.concat(what, ": duplicate"));
            }
        }
    }

    /// @dev Order-insensitive comparison of parallel (token, spender) arrays.
    function _assertSamePairs(
        address[] memory gotT,
        address[] memory gotS,
        address[] memory wantT,
        address[] memory wantS
    )
        internal
        pure
    {
        assertEq(gotT.length, gotS.length, "revoked arrays not parallel");
        assertEq(gotT.length, wantT.length, "revoked pair count");
        for (uint256 i = 0; i < gotT.length; i++) {
            bool found;
            for (uint256 j = 0; j < wantT.length; j++) {
                if (gotT[i] == wantT[j] && gotS[i] == wantS[j]) found = true;
            }
            assertTrue(found, "revoked: unexpected pair");
            for (uint256 k = i + 1; k < gotT.length; k++) {
                assertTrue(!(gotT[i] == gotT[k] && gotS[i] == gotS[k]), "revoked: duplicate pair");
            }
        }
    }

    function _pairsOf(
        address[] memory tokens,
        address spender
    )
        internal
        pure
        returns (address[] memory t, address[] memory s)
    {
        t = tokens;
        s = new address[](tokens.length);
        for (uint256 i = 0; i < s.length; i++) {
            s[i] = spender;
        }
    }
}
