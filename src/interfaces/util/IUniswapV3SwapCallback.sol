// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IUniswapV3SwapCallback
/// @notice Callback a Uniswap V3 pool makes to the swap caller to collect the input of the swap
interface IUniswapV3SwapCallback {
    /// @notice Called by the pool during `swap`; the caller must pay the pool what it owes
    /// @param amount0Delta The pool's token0 balance change, positive when the caller owes token0
    /// @param amount1Delta The pool's token1 balance change, positive when the caller owes token1
    /// @param data The data passed to `swap`
    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata data) external;
}
