// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { EnumerableSet } from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import { ApproveStorage } from "src/garden/facets/utilityFacets/ApproveStorage.sol";
import { IIndex } from "src/garden/facets/indexFacets/IIndex.sol";

/// @title LibRebalancerApprovals
/// @author BLOK Capital DAO
/// @notice Grant, record and revoke-all routines for the garden's tracked ERC20 allowances.
///         IndexBase grants on connect and revokes on every exit; ApproveFacet reuses the
///         track/untrack helpers.
/// @dev Internal functions only, so the code runs inside the calling facet, in the garden's
///      storage. Uses the existing ApproveStorage layout as is (SPEC: B9).
///      Tracked-set invariant kept by every writer (this library and OwnershipBase): a token is
///      in `approvedTokens` exactly when its `spendersByToken` set is non-empty.
library LibRebalancerApprovals {
    using SafeERC20 for IERC20;
    using EnumerableSet for EnumerableSet.AddressSet;

    /// @notice Records (`token`, `spender`) as a tracked pair.
    /// @dev Idempotent: adding a pair that is already tracked changes nothing. No external call.
    /// @param approvals The garden's ApproveStorage layout
    /// @param token The token the allowance is on
    /// @param spender The spender holding the allowance
    function track(ApproveStorage.Layout storage approvals, address token, address spender) internal {
        approvals.approvedTokens.add(token);
        approvals.spendersByToken[token].add(spender);
    }

    /// @notice Removes (`token`, `spender`) from the tracked set, and removes `token` once it has
    ///         no tracked spender left.
    /// @dev No-op for a pair that is not tracked. No external call.
    /// @param approvals The garden's ApproveStorage layout
    /// @param token The token the allowance is on
    /// @param spender The spender holding the allowance
    function untrack(ApproveStorage.Layout storage approvals, address token, address spender) internal {
        EnumerableSet.AddressSet storage spenders = approvals.spendersByToken[token];
        spenders.remove(spender);
        if (spenders.length() == 0) approvals.approvedTokens.remove(token);
    }

    /// @notice Grants `rebalancer` an allowance of type(uint256).max on every token in `tokens`,
    ///         tracks each pair, and emits RebalancerApprovalsGranted (SPEC: B1).
    /// @dev Called only from IndexBase during connect, with `rebalancer` non-zero and `tokens`
    ///      already free of duplicates. Every write (layout version if it was 0, then each
    ///      tracked pair) happens before the first approve call (SPEC: B1). Approvals use
    ///      SafeERC20.forceApprove. Not subject to the fee-session block (SPEC: B7).
    ///      Reverts, failing the whole connect, if any approve reverts (the token's revert data
    ///      bubbles up) or returns false (SafeERC20FailedOperation(token)) (SPEC: B3).
    /// @param rebalancer The canonical Rebalancer read from the FacetRegistry during connect
    /// @param tokens The session tokens, each once
    function grantAll(address rebalancer, address[] memory tokens) internal {
        ApproveStorage.Layout storage approvals = ApproveStorage.layout();
        if (approvals._storageLayoutVersion == 0) {
            approvals._storageLayoutVersion = ApproveStorage.STORAGE_LAYOUT_VERSION;
        }
        for (uint256 i = 0; i < tokens.length; i++) {
            track(approvals, tokens[i], rebalancer);
        }
        for (uint256 i = 0; i < tokens.length; i++) {
            IERC20(tokens[i]).forceApprove(rebalancer, type(uint256).max);
        }
        emit IIndex.RebalancerApprovalsGranted(rebalancer, tokens);
    }

    /// @notice Copies every tracked pair to memory, then removes all of them from ApproveStorage.
    /// @dev Called only from IndexBase on exit, before Index.disconnectGardenFromIndex and before
    ///      revokeAll (SPEC: B4). Every pair is copied before the first removal, so no
    ///      EnumerableSet is changed while it is being read. Covers any token and any spender,
    ///      including an earlier canonical Rebalancer and pairs added by approveTokens
    ///      (SPEC: B4, B6). Afterwards `approvedTokens` and every copied token's
    ///      `spendersByToken` set are empty. No external call.
    ///      Loop bound (SPEC: B10): pair count = this session's tokens (11 for the largest index
    ///      today; CHECKS: test_exit_elevenTokens_bothPaths) + pairs added with approveTokens
    ///      before connect (any token, any earlier canonical Rebalancer). No on-chain cap; the
    ///      owner controls the extra pairs. If an exit runs out of gas, the owner can shrink the
    ///      set mid-session with revokeTokens, which is not fee-gated.
    /// @return tokens Token of each removed pair, parallel to `spenders` (empty if none tracked)
    /// @return spenders Spender of each removed pair
    function untrackAll() internal returns (address[] memory tokens, address[] memory spenders) {
        ApproveStorage.Layout storage approvals = ApproveStorage.layout();
        address[] memory trackedTokens = approvals.approvedTokens.values();

        uint256 pairs = 0;
        for (uint256 i = 0; i < trackedTokens.length; i++) {
            pairs += approvals.spendersByToken[trackedTokens[i]].length();
        }

        tokens = new address[](pairs);
        spenders = new address[](pairs);
        uint256 next = 0;
        for (uint256 i = 0; i < trackedTokens.length; i++) {
            address[] memory tokenSpenders = approvals.spendersByToken[trackedTokens[i]].values();
            for (uint256 j = 0; j < tokenSpenders.length; j++) {
                tokens[next] = trackedTokens[i];
                spenders[next] = tokenSpenders[j];
                next++;
            }
        }

        for (uint256 i = 0; i < pairs; i++) {
            untrack(approvals, tokens[i], spenders[i]);
        }
    }

    /// @notice Sets the allowance of every given (token, spender) pair to 0 and emits one
    ///         RebalancerApprovalsRevoked, with empty arrays when there is nothing to revoke
    ///         (SPEC: B4).
    /// @dev Called only from IndexBase on exit, after untrackAll and after
    ///      Index.disconnectGardenFromIndex (SPEC: B4). Uses SafeERC20.forceApprove.
    ///      Reverts, failing the whole exit, if any approve reverts or returns false (SPEC: B5).
    ///      This is the one place that zeroes allowances on exit, so a later change to "exit
    ///      continues and the pair stays recorded" stays local to this function (SPEC: B5).
    ///      Loop bound: one external call per pair from untrackAll, no on-chain cap (see
    ///      untrackAll, SPEC: B10).
    /// @param tokens Token of each pair, parallel to `spenders`
    /// @param spenders Spender of each pair
    function revokeAll(address[] memory tokens, address[] memory spenders) internal {
        for (uint256 i = 0; i < tokens.length; i++) {
            IERC20(tokens[i]).forceApprove(spenders[i], 0);
        }
        emit IIndex.RebalancerApprovalsRevoked(tokens, spenders);
    }
}
