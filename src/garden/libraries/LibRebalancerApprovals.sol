// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { EnumerableSet } from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import { ApproveStorage } from "src/garden/facets/utilityFacets/ApproveStorage.sol";
import { IIndex } from "src/garden/facets/indexFacets/IIndex.sol";

/// @title LibRebalancerApprovals
/// @author BLOK Capital DAO
/// @notice Grant and record routines for the garden's tracked ERC20 allowances.
///         IndexBase grants on connect; ApproveFacet reuses the record helper.
/// @dev Internal functions only, so the code runs inside the calling facet, in the garden's
///      storage. Uses the existing ApproveStorage layout as is (SPEC: B9).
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
}
