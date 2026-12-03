// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

/// @notice Observer notified by `WeirdApproveToken` during every `approve` call.
interface IApproveObserver {
    function onApprove(address token, address spender, uint256 amount) external;
}

/// @title WeirdApproveToken
/// @notice Minimal ERC-20 whose `approve` can misbehave in the ways catalogued by weird-erc20:
///         returns false, reverts (always / only for zero / only for non-zero), USDT-style
///         non-zero to non-zero revert, notifies an observer, re-enters a target.
/// @dev No constructor state, so its runtime code can be etched at a fixed address (the Garden's
///      hardcoded USDC constant) and configured through the setters afterwards.
contract WeirdApproveToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    bool public returnsFalse;
    bool public revertOnNonZero;
    bool public revertOnZero;
    bool public usdtStyle;
    address public observer;

    address public reenterTarget;
    bytes public reenterData;
    bool public reenterArmed;
    uint256 public reenterAttempts;
    bool[] public reenterSuccess;
    bytes[] public reenterReturn;

    uint256 public approveCalls;

    function decimals() external pure returns (uint8) {
        return 18;
    }

    function setBalance(address who, uint256 amount) external {
        balanceOf[who] = amount;
    }

    function setReturnsFalse(bool v) external {
        returnsFalse = v;
    }

    function setRevertOnNonZero(bool v) external {
        revertOnNonZero = v;
    }

    function setRevertOnZero(bool v) external {
        revertOnZero = v;
    }

    function setUsdtStyle(bool v) external {
        usdtStyle = v;
    }

    function setObserver(address o) external {
        observer = o;
    }

    /// @dev Arms a one-shot callback: on the next `approve`, call `target` with `data` and record the outcome.
    function armReentry(address target, bytes calldata data) external {
        reenterTarget = target;
        reenterData = data;
        reenterArmed = true;
    }

    function reenterResultCount() external view returns (uint256) {
        return reenterSuccess.length;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        approveCalls++;
        if (observer != address(0)) IApproveObserver(observer).onApprove(address(this), spender, amount);

        if (reenterArmed) {
            reenterArmed = false;
            reenterAttempts++;
            (bool ok, bytes memory ret) = reenterTarget.call(reenterData);
            reenterSuccess.push(ok);
            reenterReturn.push(ret);
        }

        if (amount == 0 ? revertOnZero : revertOnNonZero) revert("WeirdApproveToken: approve reverted");
        if (usdtStyle && amount != 0 && allowance[msg.sender][spender] != 0) {
            revert("WeirdApproveToken: usdt non-zero to non-zero");
        }
        if (returnsFalse) return false;

        allowance[msg.sender][spender] = amount;
        return true;
    }
}

/// @title NoReturnApproveToken
/// @notice ERC-20 whose `approve` declares no return value (BNB-style).
contract NoReturnApproveToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function decimals() external pure returns (uint8) {
        return 18;
    }

    function setBalance(address who, uint256 amount) external {
        balanceOf[who] = amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }
}
