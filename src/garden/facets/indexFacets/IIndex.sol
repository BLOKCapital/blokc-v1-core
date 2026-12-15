// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

/*###############################################################################

    ▗▄▄▖ ▗▖    ▗▄▖ ▗▖ ▗▖     ▗▄▄▖ ▗▄▖ ▗▄▄▖▗▄▄▄▖▗▄▄▄▖▗▄▖ ▗▖       ▗▄▄▄  ▗▄▖  ▗▄▖
    ▐▌ ▐▌▐▌   ▐▌ ▐▌▐▌▗▞▘    ▐▌   ▐▌ ▐▌▐▌ ▐▌ █    █ ▐▌ ▐▌▐▌       ▐▌  █▐▌ ▐▌▐▌ ▐▌
    ▐▛▀▚▖▐▌   ▐▌ ▐▌▐▛▚▖     ▐▌   ▐▛▀▜▌▐▛▀▘  █    █ ▐▛▀▜▌▐▌       ▐▌  █▐▛▀▜▌▐▌ ▐▌
    ▐▙▄▞▘▐▙▄▄▖▝▚▄▞▘▐▌ ▐▌    ▝▚▄▄▖▐▌ ▐▌▐▌  ▗▄█▄▖  █ ▐▌ ▐▌▐▙▄▄▖    ▐▙▄▄▀▐▌ ▐▌▝▚▄▞▘

################################################################################*/

import { SwapInstruction } from "src/interfaces/ISwapInstruction.sol";

/// @notice A single swap step used to rebalance the garden.
///         The dexId is used to resolve the swap selector from the PoolRegistry at execution time.
/// @param dexId DEX identifier (e.g. keccak256("UNISWAP_V3")) — resolved to a selector on-chain
/// @param instruction The universal SwapInstruction containing tokens, pools, amounts
struct SwapStep {
    bytes32 dexId;
    SwapInstruction instruction;
}

/// @notice Pending rebalance intent data (slimmed for gas efficiency)
/// @param active Whether there's an active pending intent
/// @param totalValueUsd Total value of the garden in USD at the time of intent creation
/// @param symbols Array of token symbols in the garden (bytes32 encoded)
/// @param targetValues Array of target token values based on the index (same order as symbols)
struct PendingIntent {
    bool active;
    uint256 totalValueUsd;
    bytes32[] symbols;
    uint256[] targetValues;
}

/// @title IIndex
/// @author BLOK Capital DAO
/// @notice Interface for Index Facet operations, enabling gardens to connect to indices for automated rebalancing
/// @dev Defines events and functions for managing index connections, creating rebalance intents, and executing
///      rebalances with caller-provided swap calls
interface IIndex {
    // ========================================================================
    // Events
    // ========================================================================

    /// @notice Emitted when a garden connects to an index
    /// @param indexAddress The address of the index contract that was connected
    event IndexConnected(address indexed indexAddress);

    /// @notice Emitted when a garden disconnects from an index
    /// @param indexAddress The address of the index contract that was disconnected
    event IndexDisconnected(address indexed indexAddress);

    /// @notice Emitted when a rebalance intent is created
    /// @param garden The address of the garden creating the intent
    /// @param indexAddress The address of the connected index contract
    /// @param symbols Array of token symbols included in the rebalance (bytes32 encoded)
    /// @param currentValues Array of current token values in USD (8 decimals)
    /// @param targetValues Array of target token values in USD (8 decimals)
    /// @param totalValueUsd Total portfolio value in USD (8 decimals)
    event RebalanceIntentCreated(
        address indexed garden,
        address indexed indexAddress,
        bytes32[] symbols,
        uint256[] currentValues,
        uint256[] targetValues,
        uint256 totalValueUsd
    );

    /// @notice Emitted when a rebalance is completed
    /// @param garden The address of the garden that was rebalanced
    /// @param indexAddress The address of the connected index contract
    /// @param timestamp The block timestamp when the rebalance was executed
    /// @param nextRebalanceTimestamp lastRebalanceTimestamp + REBALANCE_INTERVAL. When every intent
    ///        token was already inside its band before the swaps, the cooldown does not start
    ///        (SPEC: R2, M05), so this is the previous, already-passed value
    event RebalanceCompleted(
        address indexed garden, address indexed indexAddress, uint256 timestamp, uint256 nextRebalanceTimestamp
    );

    // ========================================================================
    // Fee lifecycle events
    // ========================================================================

    /// @notice Emitted when a fee session starts and the garden's USDC basis is recorded
    /// @param garden The address of the garden
    /// @param entryUSDC The USDC-denominated basis snapshot (6 decimals)
    /// @param indexAddress The address of the session's index (session reference)
    /// @param onboarder The bound onboarder (address(0) = none)
    event BasisRecorded(
        address indexed garden, uint256 entryUSDC, address indexed indexAddress, address indexed onboarder
    );

    /// @notice Emitted when a fee session's unwind completes — every non-USDC component sold
    /// @param garden The address of the garden
    /// @param exitUSDC The realized USDC balance at exit (6 decimals)
    event GardenUnwound(address indexed garden, uint256 exitUSDC);

    /// @notice Emitted when fees are settled at session exit (always, even when all zeros)
    /// @param garden The address of the garden
    /// @param profit Realized profit (0 on a loss)
    /// @param performanceFee The performance fee charged
    /// @param protocolFee The protocol fee charged
    /// @param onboarderCut The onboarder's share of the performance fee (0 if unbound or failed)
    /// @param treasuryTotal The total USDC sent to the Treasury (DAO perf share + protocol fee,
    ///        plus a failed onboarder cut re-routed per spec)
    event FeesSettled(
        address indexed garden,
        uint256 profit,
        uint256 performanceFee,
        uint256 protocolFee,
        uint256 onboarderCut,
        uint256 treasuryTotal
    );

    /// @notice Emitted when the fee session ends and the garden detaches from the index
    /// @param garden The address of the garden
    /// @param indexAddress The index the garden was connected to
    event Disconnected(address indexed garden, address indexed indexAddress);

    /// @notice Emitted when the onboarder payout reverts on receive — the cut is re-routed to
    ///         the Treasury so the exit never bricks
    /// @param garden The address of the garden
    /// @param onboarder The onboarder wallet that failed to receive
    /// @param amount The re-routed amount
    event OnboarderPayoutFailed(address indexed garden, address indexed onboarder, uint256 amount);

    /// @notice Emitted when a deposit is recorded into an active fee session
    /// @param garden The address of the garden
    /// @param token The deposited token
    /// @param amount The deposited amount
    /// @param usdcValue The USDC value credited to the basis
    event DepositRecorded(address indexed garden, address indexed token, uint256 amount, uint256 usdcValue);

    // ========================================================================
    // Rebalancer allowance lifecycle events
    // ========================================================================

    /// @notice Emitted when a connect grants the canonical Rebalancer a type(uint256).max
    ///         allowance on every session token (SPEC: B1)
    /// @param rebalancer The canonical Rebalancer read from the FacetRegistry during connect
    /// @param tokens Every granted session token, each once, in no guaranteed order
    event RebalancerApprovalsGranted(address indexed rebalancer, address[] tokens);

    /// @notice Emitted when a connect finds no canonical Rebalancer published and grants
    ///         nothing (SPEC: B2)
    /// @param index The index the garden connected to
    event RebalancerApprovalsSkipped(address index);

    /// @notice Emitted once per exit after every tracked allowance is set to 0 and untracked
    ///         (SPEC: B4)
    /// @param tokens Token of each cleared pair, parallel to `spenders`, each pair once, in no
    ///        guaranteed order; empty when nothing was tracked
    /// @param spenders Spender of each cleared pair
    event RebalancerApprovalsRevoked(address[] tokens, address[] spenders);

    // ========================================================================
    // Functions
    // ========================================================================

    /// @notice Connect the garden to an index for automated rebalancing
    /// @dev Also grants the canonical Rebalancer a type(uint256).max allowance on every session
    ///      token (index components plus USDC), or emits RebalancerApprovalsSkipped when no
    ///      canonical Rebalancer is published. Reverts if any approve fails (SPEC: B1, B2, B3).
    /// @param indexAddress Address of the index contract to connect to
    function connectToIndex(address indexAddress) external;

    /// @notice Connect the garden to an index, recording the fee basis and binding the onboarder
    /// @dev Grants the canonical Rebalancer's allowances exactly like connectToIndex
    ///      (SPEC: B1, B2, B3).
    /// @param indexAddress Address of the index contract to connect to
    /// @param onboarder The onboarder to bind for this session (must be allowlisted;
    ///        address(0) = none)
    function connectToIndexWithOnboarder(address indexAddress, address onboarder) external;

    /// @notice Unwind every non-USDC index component to USDC, settle the fee session
    ///        (performance/protocol fees + onboarder cut), and disconnect — atomic
    /// @dev Owner-only; if any stage aborts the garden stays connected with its basis untouched.
    ///      Also sets every tracked allowance (any token, any spender) to 0 and untracks it,
    ///      emitting RebalancerApprovalsRevoked; reverts if any revoke fails (SPEC: B4, B5).
    /// @param steps The unwind swap steps (caller/CRE-supplied, PoolRegistry-resolved)
    function unwindAndDisconnect(SwapStep[] calldata steps) external;

    /// @notice Disconnect the garden from its connected index
    /// @dev Also sets every tracked allowance (any token, any spender) to 0 and untracks it,
    ///      emitting RebalancerApprovalsRevoked; reverts if any revoke fails (SPEC: B4, B5).
    function disconnectFromIndex() external;

    /// @notice Create a rebalance intent - calculates target allocations
    /// @dev Can be called by anyone (permissionless)
    function rebalanceIntent() external;

    /// @notice Execute rebalance with caller-provided swap steps
    /// @dev Can be called by anyone (permissionless).
    ///      Each SwapStep contains a dexId (resolved to a selector on-chain via PoolRegistry)
    ///      and a universal SwapInstruction with tokens, pools, and amounts.
    ///      Reverts IndexFacet_TooManySteps (steps > 2 x intent symbols; CHECKS:
    ///      test_C2_oneMoreThanLimit_reverts), IndexFacet_DuplicatePool (a pool reused anywhere
    ///      in the call; CHECKS: test_C1_reusedPoolAcrossSteps_reverts) and
    ///      IndexFacet_StepBelowFairValue (a step more than 55 bps below oracle value; CHECKS:
    ///      test_C3_usdcLeg_belowMinimumByOneUnit_reverts).
    /// @param steps Array of swap steps from the caller
    function rebalance(SwapStep[] calldata steps) external;

    /// @notice Check if the garden is connected to an index
    /// @return True if connected to an index
    function isConnectedToIndex() external view returns (bool);

    /// @notice Get the connected index address
    /// @return The connected index address (address(0) if not connected)
    function getConnectedIndex() external view returns (address);

    /// @notice Check if there's a pending rebalance intent
    /// @return True if there's an active pending intent
    function hasPendingIntent() external view returns (bool);

    /// @notice Get pending intent details
    function getPendingIntent()
        external
        view
        returns (bool active, uint256 totalValueUsd, bytes32[] memory symbols, uint256[] memory targetValues);
}
