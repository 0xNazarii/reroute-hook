// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IUniswapV3Factory
/// @notice Minimal interface for the Uniswap V3 factory, only pool lookup is needed by the hook
interface IUniswapV3Factory {
    /// @notice Returns the pool for a token pair and fee tier, or the zero address if it does not exist
    /// @param tokenA One of the two tokens, in either order
    /// @param tokenB The other token
    /// @param fee The fee tier of the pool
    /// @return pool The pool address
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address pool);
}
