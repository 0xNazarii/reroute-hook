// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Interfaces
import { IPoolQuoter } from "@interfaces/IPoolQuoter.sol";
import { ISurplusSplitter } from "@interfaces/ISurplusSplitter.sol";
import { IUniswapV3Hops } from "@interfaces/IUniswapV3Hops.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hop, Route } from "@types/Route.sol";

/// @notice Interface for the reroute hook
interface IRerouteHook is IPoolQuoter, IUniswapV3Hops, ISurplusSplitter {
    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when a route is set for a pool, with the pool's quote for the target swap
    event RouteSet(
        PoolId indexed poolId,
        bool zeroForOne,
        address indexed setter,
        address beneficiary,
        uint256 hops,
        uint256 baselineOut
    );

    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when the route does not pay more than the pool
    error NotBetter(uint256 routeOut, uint256 baselineOut);

    /// @notice Emitted when `setRoute` is given an exact-output target swap
    error InvalidTargetSwap();

    /*//////////////////////////////////////////////////////////////
                                 ROUTE
    //////////////////////////////////////////////////////////////*/

    /// @notice Set the pool's route for one target swap in this block, and quote the pool for that swap now
    /// @dev Permissionless: the block builder decides ordering, and the swapper is protected by the quote, so a bad
    ///      route only means the swap goes through the pool. The route applies only to a swap with the target's
    ///      direction, amount and price limit, in this block, while the pool is unchanged since this call; every other
    ///      swap and every liquidity change on the pool ends it. The caller pays for the quote.
    /// @param _key The pool the route applies to
    /// @param _hops The hops, in swap order, each a hookless v4 pool or a v3 hop
    /// @param _beneficiary Receives the setter's share of the surplus
    /// @param _target The exact-input swap the route is for
    function setRoute(
        PoolKey calldata _key,
        Hop[] calldata _hops,
        address _beneficiary,
        SwapParams calldata _target
    )
        external;

    /*//////////////////////////////////////////////////////////////
                               SELF-CALLS
    //////////////////////////////////////////////////////////////*/

    /// @notice Run the stored route for `_amountIn`, reverting unless every hop fills in full and the output beats
    ///         `_minOutExclusive`
    /// @dev Only callable by the hook itself, from inside an unlocked PoolManager
    /// @param _key The pool being swapped
    /// @param _zeroForOne The swap direction
    /// @param _amountIn The exact input of the swap
    /// @param _minOutExclusive The pool's output the route has to beat
    /// @return amountOut The route's output
    function executeRoute(
        PoolKey calldata _key,
        bool _zeroForOne,
        uint256 _amountIn,
        uint256 _minOutExclusive
    )
        external
        returns (uint256 amountOut);

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @notice Get the route stored for a pool
    /// @param _key The pool
    function getRoute(PoolKey calldata _key) external view returns (Route memory);

    /// @notice The maximum number of hops in a route
    function MAX_HOPS() external view returns (uint256);
}
