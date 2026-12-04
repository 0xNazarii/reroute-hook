// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Types
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";

/// @notice Interface for splitting a rerouted swap's surplus between the swapper, the route setter and the LPs
interface ISurplusSplitter {
    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when a swap is executed through the route instead of the pool
    /// @dev The setter's share was credited to the route's beneficiary as PoolManager ERC-6909 claims on the output
    ///      currency (id = the currency's address), redeemable through the PoolManager; the LP share was donated to the
    ///      pool's in-range LPs
    event Rerouted(
        PoolId indexed poolId,
        bool zeroForOne,
        uint256 amountIn,
        uint256 baselineOut,
        uint256 routeOut,
        uint256 swapperOut,
        uint256 setterOut,
        uint256 lpOut
    );

    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when the setter and LP shares add up to more than 100%
    error InvalidShare();

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @notice Share of the surplus paid to the route setter's beneficiary, in bps
    function SETTER_SHARE_BPS() external view returns (uint256);

    /// @notice Share of the surplus donated to the pool's in-range LPs, in bps
    function LP_SHARE_BPS() external view returns (uint256);
}
