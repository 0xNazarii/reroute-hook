// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IUniswapV3Pool
/// @notice Minimal interface for a Uniswap V3 pool, only what the hook needs to route a swap through it
interface IUniswapV3Pool {
    /// @notice The first of the two tokens of the pool, sorted by address
    function token0() external view returns (address);

    /// @notice The second of the two tokens of the pool, sorted by address
    function token1() external view returns (address);

    /// @notice The pool's fee in hundredths of a bip
    function fee() external view returns (uint24);

    /// @notice Swap token0 for token1, or token1 for token0
    /// @param recipient The address to receive the output of the swap
    /// @param zeroForOne The direction of the swap, true for token0 to token1
    /// @param amountSpecified Exact input when positive, exact output when negative
    /// @param sqrtPriceLimitX96 The price limit of the swap
    /// @param data Passed through to the swap callback
    /// @return amount0 The pool's token0 balance change, positive when the pool received token0
    /// @return amount1 The pool's token1 balance change, positive when the pool received token1
    function swap(
        address recipient,
        bool zeroForOne,
        int256 amountSpecified,
        uint160 sqrtPriceLimitX96,
        bytes calldata data
    )
        external
        returns (int256 amount0, int256 amount1);
}
