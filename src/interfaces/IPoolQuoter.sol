// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice Interface for quoting the hooked pool by swapping it for real and reverting
interface IPoolQuoter {
    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when a function meant for the hook's own self-calls is called by anyone else
    error NotSelf();

    /// @notice Carries the pool's quote out of the reverting simulation
    error BaselineQuote(uint256 out);

    /// @notice Emitted if the pool simulation returns instead of reverting with its quote; never expected
    error SimulationDidNotRevert();

    /*//////////////////////////////////////////////////////////////
                               SELF-CALLS
    //////////////////////////////////////////////////////////////*/

    /// @notice Swap the pool for real and revert with the output in `BaselineQuote`
    /// @dev Only callable by the hook itself, from inside an unlocked PoolManager
    /// @param _key The pool being swapped
    /// @param _params The swap
    function simulateThisPool(PoolKey calldata _key, SwapParams calldata _params) external;
}
