// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IWETH9
/// @notice Minimal interface for wrapped ether
interface IWETH9 {
    /// @notice Wrap the sent ether
    function deposit() external payable;

    /// @notice Unwrap `amount` of WETH back to ether, sent to the caller
    /// @param amount The amount to unwrap
    function withdraw(uint256 amount) external;
}
