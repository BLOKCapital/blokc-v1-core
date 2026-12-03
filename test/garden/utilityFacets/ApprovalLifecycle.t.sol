// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import { Vm } from "forge-std/Vm.sol";

import { ApprovalLifecycleBase } from "../../base/ApprovalLifecycleBase.sol";
import { IIndex, SwapStep } from "src/garden/facets/indexFacets/IIndex.sol";
import { IndexStorage } from "src/garden/facets/indexFacets/IndexStorage.sol";
import { ApproveStorage } from "src/garden/facets/utilityFacets/ApproveStorage.sol";
import { Garden_UnauthorizedCaller } from "src/garden/facets/Facet.sol";
import { IndexFacet_NotConnectedToIndex } from "src/garden/facets/indexFacets/IndexBase.sol";
import { WeirdApproveToken } from "../../mock/WeirdApproveTokens.sol";

/// @notice Slice 1 spec tests: grant on connect (B1), skip (B2), revoke on exit (B4), no new storage (B9).
contract ApprovalLifecycleTest is ApprovalLifecycleBase {
    // =====================================================================
    // B1: grant on connect
    // =====================================================================

    // SPEC: B1
    function test_connect_grantsMaxAllowanceAndTracks_twoComponents() public {
        _setIndexComponents(2);
        _connect();
        _assertGranted(_session(), R1);
    }

    // SPEC: B1
    function test_connectWithOnboarder_grantsMaxAllowanceAndTracks() public {
        _setIndexComponents(2);
        _connectWithOnboarder();
        _assertGranted(_session(), R1);
    }

    // SPEC: B1
    function test_connect_grants_fiveComponents() public {
        _setIndexComponents(5);
        _connect();
        assertEq(_session().length, 6);
        _assertGranted(_session(), R1);
    }

    // SPEC: B1
    function test_connect_grants_tenComponentsElevenSessionTokens() public {
        _setIndexComponents(10);
        _connect();
        assertEq(_session().length, 11);
        _assertGranted(_session(), R1);
        assertEq(_trackedLen(), 11);
    }

    // SPEC: B1
    function test_connect_setsLayoutVersionFromZero() public {
        _setIndexComponents(2);
        assertEq(_version(), 0, "fresh garden has version 0");
        _connect();
        assertEq(_version(), ApproveStorage.STORAGE_LAYOUT_VERSION);
        assertEq(_version(), 1);
    }

    // SPEC: B1
    function test_connect_emitsGrantedOnceEachTokenOnce_notSkipped() public {
        _setIndexComponents(3);
        vm.recordLogs();
        _connect();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        Vm.Log[] memory g = _granted(logs);
        assertEq(g.length, 1, "exactly one Granted");
        (address r, address[] memory tokens) = _decodeGranted(g[0]);
        assertEq(r, R1);
        _assertSameSet(tokens, _session(), "granted tokens");
        assertEq(_skipped(logs).length, 0, "Skipped must not fire when R != 0");
    }

    // SPEC: B1
    function test_connectWithOnboarder_emitsGrantedOnce() public {
        _setIndexComponents(3);
        vm.recordLogs();
        _connectWithOnboarder();
        Vm.Log[] memory g = _granted(vm.getRecordedLogs());
        assertEq(g.length, 1);
        (address r, address[] memory tokens) = _decodeGranted(g[0]);
        assertEq(r, R1);
        _assertSameSet(tokens, _session(), "granted tokens");
    }

    // SPEC: B1
    function test_connect_grantsOnlyToCanonicalRebalancer() public {
        _setIndexComponents(3);
        _connect();
        address[] memory s = _session();
        for (uint256 i = 0; i < s.length; i++) {
            assertEq(_allowance(s[i], R2), 0, "non-canonical spender");
            assertEq(_allowance(s[i], attacker), 0, "random spender");
            assertEq(_allowance(s[i], gardenOwner), 0, "owner spender");
            assertEq(_spendersLen(s[i]), 1, "exactly one tracked spender");
            assertEq(_spenderAt(s[i], 0), R1);
        }
    }

    // SPEC: B1
    function test_connect_nonOwnerCannotConnect_noGrants() public {
        _setIndexComponents(2);
        vm.prank(attacker);
        vm.expectRevert(Garden_UnauthorizedCaller.selector);
        IIndex(garden).connectToIndex(address(index));

        assertEq(_trackedLen(), 0);
        assertEq(_version(), 0);
        assertEq(_allowance(comps[0], R1), 0);
    }

    // SPEC: B1
    function test_connect_usdcComponentSameAddress_grantedOnce() public {
        address[] memory c = new address[](2);
        c[0] = address(_newToken());
        c[1] = USDC;
        _setIndexTokens(c);

        vm.recordLogs();
        _connect();
        Vm.Log[] memory g = _granted(vm.getRecordedLogs());

        address[] memory want = new address[](2);
        want[0] = c[0];
        want[1] = USDC;
        assertEq(g.length, 1, "exactly one Granted");
        (, address[] memory tokens) = _decodeGranted(g[0]);
        _assertSameSet(tokens, want, "granted");
        _assertGranted(want, R1);
        assertEq(WeirdApproveToken(USDC).approveCalls(), 1, "USDC approved once (dedup by address)");
        assertEq(_trackedLen(), 2);
    }

    // SPEC: B1
    function test_connect_usdcSymbolWithDifferentAddress_bothGranted() public {
        WeirdApproveToken usdcLookalike = _newToken();
        address[] memory c = new address[](2);
        c[0] = address(_newToken());
        c[1] = address(usdcLookalike);
        _setIndexTokens(c);

        _connect();

        address[] memory want = new address[](3);
        want[0] = c[0];
        want[1] = c[1];
        want[2] = USDC;
        _assertGranted(want, R1);
        assertEq(_trackedLen(), 3);
    }

    // SPEC: B1
    function test_connect_sameAddressUnderTwoSymbols_grantedOnce() public {
        address t = address(_newToken());
        address[] memory c = new address[](3);
        c[0] = t;
        c[1] = address(_newToken());
        c[2] = t;
        _setIndexTokens(c);

        vm.recordLogs();
        _connect();
        Vm.Log[] memory g = _granted(vm.getRecordedLogs());

        assertEq(g.length, 1, "exactly one Granted");
        (, address[] memory tokens) = _decodeGranted(g[0]);
        assertEq(tokens.length, 3, "two distinct components plus USDC");
        _assertSameSet(tokens, _session(), "granted");
        assertEq(WeirdApproveToken(t).approveCalls(), 1, "duplicate address approved once");
    }

    // SPEC: B1
    function test_connect_stateWrittenBeforeFirstApprove_andApprovesBeforeIndexConnect() public {
        _setIndexComponents(4);
        _observeAll();
        _connect();

        uint256 n = _session().length;
        assertEq(obs.length, n, "one approve per session token (value non-zero, first call succeeds)");
        for (uint256 i = 0; i < obs.length; i++) {
            assertEq(obs[i].spender, R1);
            assertEq(obs[i].amount, type(uint256).max);
            assertTrue(obs[i].connected, "connected flag written before approve");
            assertEq(obs[i].connectedIndex, address(index), "index address written before approve");
            assertTrue(obs[i].basisRecorded, "fee basis written before approve");
            assertEq(obs[i].version, 1, "version written before approve");
            assertEq(obs[i].trackedLen, n, "all tracked records written before the first approve");
            assertFalse(obs[i].indexConnectCalled, "approve must precede Index.connectGardenToIndex");
        }
        assertTrue(index.connectCalled());
    }

    // =====================================================================
    // B4: revoke on every exit
    // =====================================================================

    // SPEC: B4
    function test_exitUnwind_revokesAllAndClearsTracked() public {
        _setIndexComponents(3);
        _connect();
        _assertGranted(_session(), R1);
        _exit(true);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
        assertFalse(IIndex(garden).isConnectedToIndex());
    }

    // SPEC: B4
    function test_exitLegacyDisconnect_revokesAllAndClearsTracked() public {
        _setIndexComponents(3);
        _connectWithOnboarder();
        _assertGranted(_session(), R1);
        _exit(false);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
        assertFalse(IIndex(garden).isConnectedToIndex());
    }

    // SPEC: B4
    function test_exit_elevenTokens_bothPaths() public {
        _setIndexComponents(10);
        uint256 snap = vm.snapshotState();
        _connect();
        _assertGranted(_session(), R1);
        _exit(true);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);

        vm.revertToState(snap);
        _connect();
        _exit(false);
        _assertRevoked(t, s);
    }

    // SPEC: B4
    function test_exit_emitsExactlyOneRevokedWithClearedPairs() public {
        _setIndexComponents(3);
        _connect();
        vm.recordLogs();
        _exit(true);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1, "exactly one Revoked per exit");
        (address[] memory t, address[] memory s) = _decodeRevoked(r[0]);
        (address[] memory wantT, address[] memory wantS) = _pairsOf(_session(), R1);
        _assertSamePairs(t, s, wantT, wantS);
    }

    // SPEC: B4
    function test_exitLegacy_emitsExactlyOneRevoked() public {
        _setIndexComponents(2);
        _connect();
        vm.recordLogs();
        _exit(false);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1);
        (address[] memory t, address[] memory s) = _decodeRevoked(r[0]);
        (address[] memory wantT, address[] memory wantS) = _pairsOf(_session(), R1);
        _assertSamePairs(t, s, wantT, wantS);
    }

    // SPEC: B4
    function test_exit_orderIndexDisconnectedAndRecordsClearedBeforeApproveZero() public {
        _setIndexComponents(3);
        _connect();
        _observeAll();
        delete obs;
        assertFalse(index.disconnectCalled());

        _exit(true);

        uint256 n = _session().length;
        assertEq(obs.length, n, "one approve(0) per pair");
        for (uint256 i = 0; i < obs.length; i++) {
            assertEq(obs[i].spender, R1);
            assertEq(obs[i].amount, 0);
            assertFalse(obs[i].connected, "session cleared before approve(0)");
            assertEq(obs[i].connectedIndex, address(0), "index address cleared before approve(0)");
            assertEq(obs[i].trackedLen, 0, "tracked records removed before approve(0)");
            assertTrue(obs[i].indexDisconnectCalled, "Index.disconnectGardenFromIndex before approve(0)");
        }
    }

    // SPEC: B4
    function test_exitLegacy_orderIndexDisconnectedAndRecordsClearedBeforeApproveZero() public {
        _setIndexComponents(3);
        _connect();
        _observeAll();
        delete obs;

        _exit(false);

        assertEq(obs.length, _session().length);
        for (uint256 i = 0; i < obs.length; i++) {
            assertEq(obs[i].amount, 0);
            assertFalse(obs[i].connected);
            assertEq(obs[i].trackedLen, 0);
            assertTrue(obs[i].indexDisconnectCalled);
        }
    }

    // SPEC: B4
    function test_exit_doesNotTouchTokensThatWereNeverTracked() public {
        _setIndexComponents(2);
        WeirdApproveToken bystander = _newToken();
        _connect();
        _exit(true);
        assertEq(bystander.approveCalls(), 0, "untracked token must not be approved");
        assertEq(_allowance(address(bystander), R1), 0);
    }

    // SPEC: B4
    function test_exit_notConnected_revertsAndKeepsPreExistingPairs() public {
        _setIndexComponents(2);
        address[] memory one = _one(comps[0]);
        _approveTokens(one, R1);

        vm.prank(gardenOwner);
        vm.expectRevert(IndexFacet_NotConnectedToIndex.selector);
        IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        vm.prank(gardenOwner);
        vm.expectRevert(IndexFacet_NotConnectedToIndex.selector);
        IIndex(garden).disconnectFromIndex();

        assertEq(_allowance(comps[0], R1), type(uint256).max, "exit that reverts must not revoke");
        assertTrue(_isTracked(comps[0], R1));
    }

    // SPEC: B4
    function test_exitTwice_secondRevertsAndEmitsNoRevoked() public {
        _setIndexComponents(2);
        _connect();
        _exit(true);

        vm.recordLogs();
        vm.prank(gardenOwner);
        vm.expectRevert(IndexFacet_NotConnectedToIndex.selector);
        IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        assertEq(_revoked(vm.getRecordedLogs()).length, 0);
    }

    // SPEC: B4
    function test_exit_nonOwnerCannotExit_allowancesStay() public {
        _setIndexComponents(2);
        _connect();
        vm.prank(attacker);
        vm.expectRevert(Garden_UnauthorizedCaller.selector);
        IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        vm.prank(attacker);
        vm.expectRevert(Garden_UnauthorizedCaller.selector);
        IIndex(garden).disconnectFromIndex();

        _assertGranted(_session(), R1);
    }

    // =====================================================================
    // B9: no new storage
    // =====================================================================

    // SPEC: B9
    function test_layoutVersionConstantUnchanged() public pure {
        assertEq(ApproveStorage.STORAGE_LAYOUT_VERSION, 1);
    }

    // SPEC: B9
    function test_connect_writesOnlyTheExistingApproveLayoutSlots() public {
        _setIndexComponents(2);
        _connect();
        // Slots S+4.. of ApproveStorage are past the declared layout (version, approvedTokens x2, spendersByToken).
        for (uint256 i = 4; i < 8; i++) {
            assertEq(uint256(vm.load(garden, bytes32(_s() + i))), 0, "no new field in ApproveStorage");
        }
    }
}

/// @notice B2: the registry never published a canonical Rebalancer.
contract ApprovalLifecycleNoRebalancerTest is ApprovalLifecycleBase {
    function _initialRebalancer() internal pure override returns (address) {
        return address(0);
    }

    function _checkSkipped(bool withOnboarder) internal {
        _setIndexComponents(3);
        _observeAll();
        vm.recordLogs();
        if (withOnboarder) _connectWithOnboarder();
        else _connect();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertTrue(IIndex(garden).isConnectedToIndex(), "connect succeeds");
        assertEq(obs.length, 0, "no approve call");
        address[] memory s = _session();
        for (uint256 i = 0; i < s.length; i++) {
            assertEq(WeirdApproveToken(s[i]).approveCalls(), 0);
        }
        assertEq(_version(), 0, "ApproveStorage not written");
        assertEq(_trackedLen(), 0);
        assertEq(_granted(logs).length, 0);
        Vm.Log[] memory sk = _skipped(logs);
        assertEq(sk.length, 1, "exactly one Skipped");
        assertEq(abi.decode(sk[0].data, (address)), address(index));
    }

    // SPEC: B2
    function test_connect_noRebalancer_succeedsAndSkips() public {
        _checkSkipped(false);
    }

    // SPEC: B2
    function test_connectWithOnboarder_noRebalancer_succeedsAndSkips() public {
        _checkSkipped(true);
    }

    // SPEC: B4
    function test_exit_noRebalancer_emitsRevokedWithEmptyArrays() public {
        _setIndexComponents(2);
        _connect();
        vm.recordLogs();
        _exit(true);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1, "exactly one Revoked");
        (address[] memory t, address[] memory s) = _decodeRevoked(r[0]);
        assertEq(t.length, 0);
        assertEq(s.length, 0);
    }

    // SPEC: B4
    function test_exitLegacy_noRebalancer_emitsRevokedWithEmptyArrays() public {
        _setIndexComponents(2);
        _connect();
        vm.recordLogs();
        _exit(false);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1);
        (address[] memory t,) = _decodeRevoked(r[0]);
        assertEq(t.length, 0);
    }
}
