// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Contracts
import { BaseHook } from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

// Interfaces
import { IUnlockCallback } from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import { IPoolQuoter } from "@interfaces/IPoolQuoter.sol";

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
        int128 out = _params.zeroForOne ? delta.amount1() : delta.amount0();
        revert BaselineQuote(uint256(int256(out)));
    }

    /// @notice Quotes the pool inside the unlock opened by `_quote`
    function unlockCallback(bytes calldata _data) external onlyPoolManager returns (bytes memory) {
        (PoolKey memory key, SwapParams memory params) = abi.decode(_data, (PoolKey, SwapParams));
        return abi.encode(_quoteThisPool(key, params));
    }

    /*//////////////////////////////////////////////////////////////
                                INTERNAL
    //////////////////////////////////////////////////////////////*/

    /// @dev Quotes the pool from outside the PoolManager, opening an unlock to do it
    function _quote(PoolKey memory key, SwapParams memory params) internal returns (uint256) {
        return abi.decode(poolManager.unlock(abi.encode(key, params)), (uint256));
    }

    /// @dev Quotes the pool from inside an unlocked PoolManager
    function _quoteThisPool(PoolKey memory key, SwapParams memory params) internal returns (uint256 out) {
        try this.simulateThisPool(key, params) {
            // Unreachable: simulateThisPool always reverts
            revert SimulationDidNotRevert();
        } catch (bytes memory reason) {
            // Bubble up anything that is not the quote
            if (reason.length != 36 || bytes4(reason) != BaselineQuote.selector) {
                assembly ("memory-safe") {
                    revert(add(reason, 32), mload(reason))
                }
            }
            assembly ("memory-safe") {
                out := mload(add(reason, 36))
            }
        }
    }
}
