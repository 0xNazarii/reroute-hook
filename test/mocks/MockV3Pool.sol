// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

/// @title MockV3Pool
/// @notice Looks like a Uniswap V3 pool but was not deployed by the v3 factory
contract MockV3Pool {
    /// @notice The first token of the pool
    address public token0;

    /// @notice The second token of the pool
    address public token1;

    /// @notice The pool's fee tier
    uint24 public fee = 500;

    constructor(address _token0, address _token1) {
        token0 = _token0;
        token1 = _token1;
    }
}
