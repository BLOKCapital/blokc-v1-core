// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import { Vm } from "forge-std/Vm.sol";

import { ApprovalLifecycleBase } from "../../base/ApprovalLifecycleBase.sol";
import { IIndex, SwapStep } from "src/garden/facets/indexFacets/IIndex.sol";
import { IERC173 } from "src/interfaces/IERC173.sol";
import { WeirdApproveToken } from "../../mock/WeirdApproveTokens.sol";

/// @notice Slice 1 scenarios: reconnect, Rebalancer rotation, pre-existing pairs, ownership transfer, gas.
contract ApprovalLifecycleScenariosTest is ApprovalLifecycleBase {
    // =====================================================================
    // Reconnect
    // =====================================================================

    function _reconnectCycle(bool unwind) internal {
        _setIndexComponents(3);
        address[] memory session = _session();

        _connect();
        _assertGranted(session, R1);
        _exit(unwind);

        vm.recordLogs();
        _connect();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        _assertGranted(session, R1);
        assertEq(_trackedLen(), session.length, "no duplicate tracked tokens after reconnect");
        _assertSameSet(_trackedTokens(), session, "tracked set");
        for (uint256 i = 0; i < session.length; i++) {
            assertEq(_spendersLen(session[i]), 1, "no duplicate spenders after reconnect");
        }
        Vm.Log[] memory g = _granted(logs);
        assertEq(g.length, 1);
        (address r, address[] memory tokens) = _decodeGranted(g[0]);
        assertEq(r, R1);
        _assertSameSet(tokens, session, "second grant");
    }

    // SPEC: B1
    function test_reconnect_afterUnwindExit_sameTrackedSetAndAllowances() public {
        _reconnectCycle(true);
    }

    // SPEC: B1
    function test_reconnect_afterLegacyExit_sameTrackedSetAndAllowances() public {
        _reconnectCycle(false);
    }

    // SPEC: B4
    function test_reconnect_secondExitStillRevokesAll() public {
        _setIndexComponents(3);
        _connect();
        _exit(true);
        _connect();
        vm.recordLogs();
        _exit(true);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
        (address[] memory gt, address[] memory gs) = _decodeRevoked(r[0]);
        _assertSamePairs(gt, gs, t, s);
    }

    // =====================================================================
    // Rebalancer changes
    // =====================================================================

    // SPEC: B4
    function test_rebalancerChangedMidSession_exitClearsOldRebalancer() public {
        _setIndexComponents(3);
        _connect();
        registry.setCanonicalRebalancer(R2);

        vm.recordLogs();
        _exit(true);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());

        address[] memory session = _session();
        address[] memory spenders = new address[](2);
        spenders[0] = R1;
        spenders[1] = R2;
        _assertRevoked(session, spenders);
        (address[] memory t, address[] memory s) = _pairsOf(session, R1);
        (address[] memory gt, address[] memory gs) = _decodeRevoked(r[0]);
        _assertSamePairs(gt, gs, t, s);
    }

    // SPEC: B1
    function test_rebalancerChangedMidSession_noGrantToNewRebalancerUntilReconnect() public {
        _setIndexComponents(2);
        _connect();
        registry.setCanonicalRebalancer(R2);
        address[] memory session = _session();
        for (uint256 i = 0; i < session.length; i++) {
            assertEq(_allowance(session[i], R2), 0, "new R must not be granted mid-session");
        }

        _exit(true);
        _connect();
        _assertGranted(session, R2);
        for (uint256 i = 0; i < session.length; i++) {
            assertEq(_allowance(session[i], R1), 0, "old R stays revoked");
            assertFalse(_isTracked(session[i], R1));
        }
    }

    // SPEC: B6
    function test_preExistingPairWithOldRebalancer_clearedAtExit() public {
        _setIndexComponents(2);
        _approveTokens(_one(comps[0]), R1);
        registry.setCanonicalRebalancer(R2);

        _connect();
        assertTrue(_isTracked(comps[0], R1), "pair tracked before connect survives connect");
        assertEq(_allowance(comps[0], R1), type(uint256).max);
        assertTrue(_isTracked(comps[0], R2));
        assertEq(_spendersLen(comps[0]), 2);

        vm.recordLogs();
        _exit(true);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());

        address[] memory session = _session();
        address[] memory spenders = new address[](2);
        spenders[0] = R1;
        spenders[1] = R2;
        _assertRevoked(session, spenders);

        (address[] memory gt, address[] memory gs) = _decodeRevoked(r[0]);
        assertEq(gt.length, session.length + 1, "session pairs plus the old-R pair");
        _assertSamePairs(gt, gs, _concat(session, _one(comps[0])), _concatS(session.length, R2, R1));
    }

    // =====================================================================
    // Pairs that exist before connect (B6)
    // =====================================================================

    // SPEC: B6
    function test_preExistingPair_staysTrackedThroughSession_andIsClearedAtExit() public {
        _setIndexComponents(2);
        _approveTokens(_one(comps[0]), R1);
        assertEq(_version(), 1);

        _connect();
        assertTrue(_isTracked(comps[0], R1));
        assertEq(_allowance(comps[0], R1), type(uint256).max);
        assertEq(_spendersLen(comps[0]), 1, "no duplicate record for the pre-existing pair");

        vm.recordLogs();
        _exit(false);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1);
        (address[] memory gt, address[] memory gs) = _decodeRevoked(r[0]);
        _assertSamePairs(gt, gs, t, s);
    }

    // SPEC: B6
    function test_preExistingPairOutsideSession_stillTrackedAfterConnect_clearedAtExit() public {
        _setIndexComponents(2);
        WeirdApproveToken extra = _newToken();
        _approveTokens(_one(address(extra)), R1);

        _connect();
        assertTrue(_isTracked(address(extra), R1), "outside-session pair is not dropped by connect");
        assertEq(_allowance(address(extra), R1), type(uint256).max);
        assertEq(_trackedLen(), _session().length + 1);

        vm.recordLogs();
        _exit(true);
        address[] memory all = _concat(_session(), _one(address(extra)));
        address[] memory spenders = _one(R1);
        _assertRevoked(all, spenders);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1);
        (address[] memory gt,) = _decodeRevoked(r[0]);
        assertEq(gt.length, all.length);
    }

    // SPEC: B6
    function test_connect_doesNotInventPairsForTokensOutsideSession() public {
        _setIndexComponents(2);
        WeirdApproveToken extra = _newToken();
        _connect();
        assertFalse(_isTracked(address(extra), R1));
        assertEq(extra.approveCalls(), 0);
    }

    // =====================================================================
    // Ownership and storage
    // =====================================================================

    // SPEC: B4
    function test_transferOwnershipMidSession_clearsTrackedPairs() public {
        _setIndexComponents(3);
        _connect();
        _assertGranted(_session(), R1);

        vm.prank(gardenOwner);
        IERC173(garden).transferOwnership(alice);

        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
    }

    // SPEC: B4
    function test_exitAfterOwnershipTransfer_succeedsWithEmptyRevoked() public {
        _setIndexComponents(2);
        _connect();
        vm.prank(gardenOwner);
        IERC173(garden).transferOwnership(alice);

        vm.recordLogs();
        vm.prank(alice);
        IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());

        assertEq(r.length, 1, "exactly one Revoked even when nothing is tracked");
        (address[] memory t, address[] memory s) = _decodeRevoked(r[0]);
        assertEq(t.length, 0);
        assertEq(s.length, 0);
        assertFalse(IIndex(garden).isConnectedToIndex());
    }

    // =====================================================================
    // Gas (recorded, never asserted exactly)
    // =====================================================================

    // SPEC: B10
    function test_gas_connectAndExit_elevenTokens() public {
        _setIndexComponents(10);
        assertEq(_session().length, 11);

        vm.prank(gardenOwner);
        uint256 g0 = gasleft();
        IIndex(garden).connectToIndex(address(index));
        uint256 connectGas = g0 - gasleft();

        vm.prank(gardenOwner);
        g0 = gasleft();
        IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        uint256 exitGas = g0 - gasleft();

        assertLt(connectGas, 8_000_000, "connect gas ceiling");
        assertLt(exitGas, 8_000_000, "exit gas ceiling");
    }

    // =====================================================================
    // helpers
    // =====================================================================

    function _concat(address[] memory a, address[] memory b) internal pure returns (address[] memory o) {
        o = new address[](a.length + b.length);
        for (uint256 i = 0; i < a.length; i++) {
            o[i] = a[i];
        }
        for (uint256 i = 0; i < b.length; i++) {
            o[a.length + i] = b[i];
        }
    }

    /// @dev `n` copies of `first` followed by one `last`.
    function _concatS(uint256 n, address first, address last) internal pure returns (address[] memory o) {
        o = new address[](n + 1);
        for (uint256 i = 0; i < n; i++) {
            o[i] = first;
        }
        o[n] = last;
    }
}
