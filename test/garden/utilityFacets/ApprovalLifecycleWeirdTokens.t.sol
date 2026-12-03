// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import { Vm } from "forge-std/Vm.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { ApprovalLifecycleBase, IApproveTokens } from "../../base/ApprovalLifecycleBase.sol";
import { IIndex, SwapStep } from "src/garden/facets/indexFacets/IIndex.sol";
import { IERC173 } from "src/interfaces/IERC173.sol";
import { Garden_UnauthorizedCaller } from "src/garden/facets/Facet.sol";
import { FeeFacet_UnwindRequired } from "src/garden/facets/feeBase/FeeBase.sol";
import { ApproveFacet_SpenderNotCanonicalRebalancer } from "src/garden/facets/utilityFacets/ApproveFacet.sol";
import { WeirdApproveToken, NoReturnApproveToken } from "../../mock/WeirdApproveTokens.sol";

/// @notice Slice 1: weird tokens (B3, B5), re-entrancy (B8), access (B7).
contract ApprovalLifecycleWeirdTokensTest is ApprovalLifecycleBase {
    bytes internal constant APPROVE_REVERT_DATA =
        abi.encodeWithSignature("Error(string)", "WeirdApproveToken: approve reverted");

    // =====================================================================
    // B3: connect fails closed
    // =====================================================================

    // SPEC: B3
    function test_connect_tokenReturnsFalse_revertsSafeERC20FailedOperation() public {
        _setIndexComponents(3);
        WeirdApproveToken(comps[1]).setReturnsFalse(true);

        vm.prank(gardenOwner);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, comps[1]));
        IIndex(garden).connectToIndex(address(index));

        assertFalse(IIndex(garden).isConnectedToIndex());
        assertEq(_trackedLen(), 0);
        assertEq(_version(), 0);
    }

    // SPEC: B3
    function test_connectWithOnboarder_usdcReturnsFalse_reverts() public {
        _setIndexComponents(2);
        WeirdApproveToken(USDC).setReturnsFalse(true);

        vm.prank(gardenOwner);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, USDC));
        IIndex(garden).connectToIndexWithOnboarder(address(index), onboarder);
    }

    // SPEC: B3
    function test_connect_approveReverts_bubblesRevertData() public {
        _setIndexComponents(3);
        WeirdApproveToken(comps[2]).setRevertOnNonZero(true);

        vm.prank(gardenOwner);
        vm.expectRevert(APPROVE_REVERT_DATA);
        IIndex(garden).connectToIndex(address(index));
        assertFalse(IIndex(garden).isConnectedToIndex());
    }

    // SPEC: B3
    function test_connect_failureOfTokenKOfN_leavesNoPartialState() public {
        _setIndexComponents(10);
        WeirdApproveToken(comps[7]).setRevertOnNonZero(true);

        vm.prank(gardenOwner);
        vm.expectRevert(APPROVE_REVERT_DATA);
        IIndex(garden).connectToIndex(address(index));

        address[] memory s = _session();
        for (uint256 i = 0; i < s.length; i++) {
            assertEq(_allowance(s[i], R1), 0, "no allowance survives a failed connect");
        }
        assertEq(_trackedLen(), 0);
        assertEq(_version(), 0);
        assertFalse(index.connectCalled());
    }

    // SPEC: B3
    function test_connect_noReturnValueToken_works() public {
        NoReturnApproveToken nr = new NoReturnApproveToken();
        address[] memory c = new address[](2);
        c[0] = address(nr);
        c[1] = address(_newToken());
        _setIndexTokens(c);

        _connect();
        _assertGranted(_session(), R1);
        _exit(true);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
    }

    // SPEC: B3
    function test_connect_usdtStyleToken_worksAcrossReconnect() public {
        _setIndexComponents(2);
        WeirdApproveToken(comps[0]).setUsdtStyle(true);
        WeirdApproveToken(USDC).setUsdtStyle(true);

        _connect();
        _assertGranted(_session(), R1);
        _exit(true);
        _connect();
        _assertGranted(_session(), R1);
        _exit(false);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
    }

    // SPEC: B3
    function test_connect_usdtStyleToken_withExistingNonZeroAllowance_works() public {
        _setIndexComponents(2);
        WeirdApproveToken(comps[0]).setUsdtStyle(true);
        _approveTokens(_one(comps[0]), R1);

        _connect();
        _assertGranted(_session(), R1);
    }

    // =====================================================================
    // B5: exit fails closed
    // =====================================================================

    function _exitFailsThenRecovers(bool unwind) internal {
        _setIndexComponents(4);
        _connect();
        WeirdApproveToken bad = WeirdApproveToken(comps[2]);
        bad.setRevertOnZero(true);

        if (unwind) {
            vm.prank(gardenOwner);
            vm.expectRevert(APPROVE_REVERT_DATA);
            IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        } else {
            _clearBasisFlag();
            vm.prank(gardenOwner);
            vm.expectRevert(APPROVE_REVERT_DATA);
            IIndex(garden).disconnectFromIndex();
        }

        assertTrue(IIndex(garden).isConnectedToIndex(), "still connected");
        assertEq(IIndex(garden).getConnectedIndex(), address(index));
        _assertGranted(_session(), R1);
        assertEq(_trackedLen(), _session().length, "tracked set untouched");

        bad.setRevertOnZero(false);
        _exit(unwind);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
        assertFalse(IIndex(garden).isConnectedToIndex());
    }

    // SPEC: B5
    function test_exitUnwind_approveZeroReverts_wholeExitRevertsThenSucceedsWhenFixed() public {
        _exitFailsThenRecovers(true);
    }

    // SPEC: B5
    function test_exitLegacy_approveZeroReverts_wholeExitRevertsThenSucceedsWhenFixed() public {
        _exitFailsThenRecovers(false);
    }

    // SPEC: B5
    function test_exit_tokenReturnsFalseOnZero_revertsSafeERC20FailedOperation() public {
        _setIndexComponents(2);
        _connect();
        WeirdApproveToken(comps[1]).setReturnsFalse(true);

        vm.prank(gardenOwner);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, comps[1]));
        IIndex(garden).unwindAndDisconnect(new SwapStep[](0));
        assertTrue(IIndex(garden).isConnectedToIndex());
    }

    // =====================================================================
    // B8: re-entrancy
    // =====================================================================

    function _reenterCalls() internal view returns (bytes[] memory d) {
        d = new bytes[](8);
        d[0] = abi.encodeCall(IIndex.connectToIndex, (address(0x1DE5)));
        d[1] = abi.encodeCall(IIndex.disconnectFromIndex, ());
        d[2] = abi.encodeCall(IIndex.unwindAndDisconnect, (new SwapStep[](0)));
        d[3] = abi.encodeCall(IApproveTokens.approveTokens, (_one(address(0xC0FFEE)), R1));
        d[4] = abi.encodeCall(IApproveTokens.revokeTokens, (_one(address(0xC0FFEE)), R1));
        d[5] = abi.encodeCall(IERC173.transferOwnership, (attacker));
        d[6] = abi.encodeCall(IIndex.rebalanceIntent, ());
        d[7] = abi.encodeCall(IIndex.rebalance, (new SwapStep[](0)));
    }

    // SPEC: B8
    function test_connect_reentrantTokenCannotChangeOutcome() public {
        bytes[] memory calls = _reenterCalls();
        for (uint256 k = 0; k < calls.length; k++) {
            uint256 snap = vm.snapshotState();
            _setIndexComponents(3);
            WeirdApproveToken(comps[1]).armReentry(garden, calls[k]);

            vm.recordLogs();
            _connect();
            Vm.Log[] memory logs = vm.getRecordedLogs();

            WeirdApproveToken t = WeirdApproveToken(comps[1]);
            assertEq(t.reenterAttempts(), 1, "callback ran");
            assertFalse(t.reenterSuccess(0), "re-entrant call must fail");
            _assertGranted(_session(), R1);
            assertEq(_granted(logs).length, 1);
            assertTrue(IIndex(garden).isConnectedToIndex());
            assertEq(_owner(), gardenOwner);
            vm.revertToState(snap);
        }
    }

    // SPEC: B8
    function test_connect_reentrantConnectHitsReentrancyGuard() public {
        _setIndexComponents(3);
        WeirdApproveToken(comps[0]).armReentry(garden, _reenterCalls()[0]);
        _connect();
        bytes memory ret = _ret(comps[0]);
        assertEq(bytes4(ret), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
    }

    // SPEC: B8
    function test_connect_reentrantOwnerOnlyCallHitsUnauthorized() public {
        _setIndexComponents(3);
        WeirdApproveToken(comps[0]).armReentry(garden, _reenterCalls()[3]);
        _connect();
        assertEq(bytes4(_ret(comps[0])), Garden_UnauthorizedCaller.selector);
    }

    // SPEC: B8
    function test_exitUnwind_reentrantTokenCannotChangeOutcome() public {
        bytes[] memory calls = _reenterCalls();
        for (uint256 k = 0; k < calls.length; k++) {
            uint256 snap = vm.snapshotState();
            _setIndexComponents(3);
            _connect();
            WeirdApproveToken t = WeirdApproveToken(comps[1]);
            t.armReentry(garden, calls[k]);

            vm.recordLogs();
            _exit(true);
            Vm.Log[] memory logs = vm.getRecordedLogs();

            assertEq(t.reenterAttempts(), 1);
            assertFalse(t.reenterSuccess(0), "re-entrant call must fail");
            (address[] memory ts, address[] memory ss) = _pairsOf(_session(), R1);
            _assertRevoked(ts, ss);
            assertEq(_revoked(logs).length, 1);
            assertFalse(IIndex(garden).isConnectedToIndex());
            vm.revertToState(snap);
        }
    }

    // SPEC: B8
    function test_exitLegacy_reentrantTokenCannotChangeOutcome() public {
        bytes[] memory calls = _reenterCalls();
        for (uint256 k = 0; k < calls.length; k++) {
            uint256 snap = vm.snapshotState();
            _setIndexComponents(3);
            _connect();
            WeirdApproveToken t = WeirdApproveToken(comps[1]);
            t.armReentry(garden, calls[k]);

            _exit(false);

            assertEq(t.reenterAttempts(), 1);
            assertFalse(t.reenterSuccess(0), "re-entrant call must fail");
            (address[] memory ts, address[] memory ss) = _pairsOf(_session(), R1);
            _assertRevoked(ts, ss);
            vm.revertToState(snap);
        }
    }

    // SPEC: B8
    function test_exitLegacy_reentrantConnectHitsReentrancyGuard() public {
        _setIndexComponents(3);
        _connect();
        WeirdApproveToken(comps[0]).armReentry(garden, _reenterCalls()[0]);
        _exit(false);
        assertEq(bytes4(_ret(comps[0])), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
    }

    function _ret(address token) internal view returns (bytes memory r) {
        (bool ok, bytes memory data) = token.staticcall(abi.encodeWithSignature("reenterReturn(uint256)", 0));
        assertTrue(ok);
        r = abi.decode(data, (bytes));
    }

    function _owner() internal view returns (address) {
        return IERC173(garden).owner();
    }

    // =====================================================================
    // B7: access, unchanged behaviour
    // =====================================================================

    // SPEC: B7
    function test_approveTokens_ownerWithNonCanonicalSpender_revertsExactly() public {
        _setIndexComponents(2);
        address evil = makeAddr("evil");
        vm.prank(gardenOwner);
        vm.expectRevert(abi.encodeWithSelector(ApproveFacet_SpenderNotCanonicalRebalancer.selector, evil, R1));
        IApproveTokens(garden).approveTokens(_one(comps[0]), evil);
    }

    // SPEC: B7
    function test_approveTokens_ownerCanonicalSpenderOutsideSession_works() public {
        _setIndexComponents(2);
        _approveTokens(_one(comps[0]), R1);
        assertEq(_allowance(comps[0], R1), type(uint256).max);
        assertTrue(_isTracked(comps[0], R1));
    }

    // SPEC: B7
    function test_approveTokens_duringFeeSession_revertsUnwindRequired() public {
        _setIndexComponents(2);
        _connect();
        vm.prank(gardenOwner);
        vm.expectRevert(FeeFacet_UnwindRequired.selector);
        IApproveTokens(garden).approveTokens(_one(comps[0]), R1);
    }

    // SPEC: B7
    function test_approveTokens_afterExit_works() public {
        _setIndexComponents(2);
        _connect();
        _exit(true);
        _approveTokens(_one(comps[0]), R1);
        assertEq(_allowance(comps[0], R1), type(uint256).max);
    }

    // SPEC: B7
    function test_approveAndRevoke_nonOwnerReverts() public {
        _setIndexComponents(2);
        address[] memory callers = new address[](4);
        callers[0] = nonOwner;
        callers[1] = attacker;
        callers[2] = R1;
        callers[3] = garden;
        for (uint256 i = 0; i < callers.length; i++) {
            vm.prank(callers[i]);
            vm.expectRevert(Garden_UnauthorizedCaller.selector);
            IApproveTokens(garden).approveTokens(_one(comps[0]), R1);
            vm.prank(callers[i]);
            vm.expectRevert(Garden_UnauthorizedCaller.selector);
            IApproveTokens(garden).revokeTokens(_one(comps[0]), R1);
        }
    }

    // SPEC: B7
    function test_approveAndRevoke_previousOwnerRevertsAfterTransfer() public {
        _setIndexComponents(2);
        vm.prank(gardenOwner);
        IERC173(garden).transferOwnership(alice);

        vm.prank(gardenOwner);
        vm.expectRevert(Garden_UnauthorizedCaller.selector);
        IApproveTokens(garden).approveTokens(_one(comps[0]), R1);
        vm.prank(gardenOwner);
        vm.expectRevert(Garden_UnauthorizedCaller.selector);
        IApproveTokens(garden).revokeTokens(_one(comps[0]), R1);
    }

    // SPEC: B7
    function test_revokeTokens_duringSession_removesOnePair_exitClearsTheRest() public {
        _setIndexComponents(3);
        _connect();
        vm.prank(gardenOwner);
        IApproveTokens(garden).revokeTokens(_one(comps[0]), R1);
        assertEq(_allowance(comps[0], R1), 0);
        assertFalse(_isTracked(comps[0], R1));
        assertEq(_trackedLen(), _session().length - 1);

        vm.recordLogs();
        _exit(true);
        (address[] memory t, address[] memory s) = _pairsOf(_session(), R1);
        _assertRevoked(t, s);
        Vm.Log[] memory r = _revoked(vm.getRecordedLogs());
        assertEq(r.length, 1);
        (address[] memory gt,) = _decodeRevoked(r[0]);
        assertEq(gt.length, _session().length - 1, "revoked pair is not cleared twice");
    }

    // SPEC: B7
    function test_connect_grantNotBlockedByFeeSession() public {
        _setIndexComponents(2);
        _connect();
        (bool basisRecorded,,,,,,,,,) = _feeBasisView();
        assertTrue(basisRecorded);
        _assertGranted(_session(), R1);
    }

    function _feeBasisView()
        internal
        view
        returns (bool, uint256, uint256, uint64, uint64, address, uint256, uint256, uint256, uint8)
    {
        (bool a, uint256 b, uint256 c, uint64 d, uint64 e, address f, uint16 g, uint16 h, uint16 i, uint8 j) =
            IFeeBasis(garden).getFeeBasis();
        return (a, b, c, d, e, f, g, h, i, j);
    }
}

interface IFeeBasis {
    function getFeeBasis()
        external
        view
        returns (bool, uint256, uint256, uint64, uint64, address, uint16, uint16, uint16, uint8);
}
