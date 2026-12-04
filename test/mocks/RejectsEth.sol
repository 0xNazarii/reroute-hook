// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

/// @title RejectsEth
/// @notice A beneficiary that cannot receive ether
contract RejectsEth {
    /// @notice Emitted on any ether sent here
    error NoEth();

    receive() external payable {
        revert NoEth();
    }
}
