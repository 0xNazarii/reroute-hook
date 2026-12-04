// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Contracts
import { BaseHook } from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

// Interfaces
import { IUnlockCallback } from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import { IPoolQuoter } from "@interfaces/IPoolQuoter.sol";

// Libraries
import { LowLevelCall } from "@openzeppelin/contracts/utils/LowLevelCall.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @title Pool Quoter
/// @notice Quotes the hooked pool for a swap by running the swap for real inside a self-call that reverts with the
///         output, so nothing changes
/// @dev The PoolManager does not call a hook for swaps the hook itself makes, so quoting does not re-enter the hook
abstract contract PoolQuoter is BaseHook, IUnlockCallback, IPoolQuoter {
    /*//////////////////////////////////////////////////////////////
                               SELF-CALLS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IPoolQuoter
    function simulateThisPool(PoolKey calldata _key, SwapParams calldata _params) external {
        if (msg.sender != address(this)) revert NotSelf();
        BalanceDelta delta = poolManager.swap(_key, _params, "");
        // v4 deltas are from the caller's side: negative = paid
        (int128 paid, int128 got) =
            _params.zeroForOne ? (delta.amount0(), delta.amount1()) : (delta.amount1(), delta.amount0());
        revert BaselineQuote(uint256(int256(-paid)), uint256(int256(got)));
    }

    /// @notice Quotes the pool inside the unlock opened by `_quote`
    function unlockCallback(bytes calldata _data) external onlyPoolManager returns (bytes memory) {
        (PoolKey memory key, SwapParams memory params) = abi.decode(_data, (PoolKey, SwapParams));
        (uint256 amountIn, uint256 amountOut) = _quoteThisPool(key, params);
        return abi.encode(amountIn, amountOut);
    }

    /*//////////////////////////////////////////////////////////////
                                INTERNAL
    //////////////////////////////////////////////////////////////*/

    /// @dev Quotes the pool from outside the PoolManager, opening an unlock to do it. Returns the input the pool would
    ///      take (less than asked when it stops early at the price limit or runs out of liquidity) and its output.
    function _quote(
        PoolKey memory key,
        SwapParams memory params
    )
        internal
        returns (uint256 amountIn, uint256 amountOut)
    {
        return abi.decode(poolManager.unlock(abi.encode(key, params)), (uint256, uint256));
    }

    /// @dev Quotes the pool from inside an unlocked PoolManager
    function _quoteThisPool(
        PoolKey memory key,
        SwapParams memory params
    )
        internal
        returns (uint256 amountIn, uint256 amountOut)
    {
        // simulateThisPool always reverts; were it ever to return, the quote would stay zero and setRoute would reject
        // the target as not filling in full
        // solhint-disable-next-line no-empty-blocks
        try this.simulateThisPool(key, params) { }
        catch (bytes memory reason) {
            // Bubble up anything that is not the quote
            if (reason.length != 68 || bytes4(reason) != BaselineQuote.selector) LowLevelCall.bubbleRevert(reason);
            // Read the two words after the selector directly: ~3k gas cheaper than copying and abi-decoding them
            assembly ("memory-safe") {
                amountIn := mload(add(reason, 36))
                amountOut := mload(add(reason, 68))
            }
        }
    }
}
