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

    /// @notice Emitted when `setRoute` is called for a pool that does not use this hook
    error NotThisHooksPool();

    /// @notice Emitted when a route's gas budget is above the maximum set at deployment
    error RouteGasTooHigh(uint256 gasLimit, uint256 maxRouteGas);

    /// @notice Emitted when the pool would not take the target swap's whole input (it stops at the price limit or runs
    ///         out of liquidity); a reroute always spends the whole input, so it could leave the swapper worse off
    error TargetWouldPartiallyFill(uint256 amountIn, uint256 poolAmountIn);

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
    /// @param _gasLimit Most gas the route (hops and payouts) may use, at most `MAX_ROUTE_GAS`. The route is tried only
    ///        when the swap has this much gas plus `FALLBACK_GAS` left, so a route that fails costs the swap at most
    ///        this and the swap can still go through the pool.
    function setRoute(
        PoolKey calldata _key,
        Hop[] calldata _hops,
        address _beneficiary,
        SwapParams calldata _target,
        uint32 _gasLimit
    )
        external;

    /*//////////////////////////////////////////////////////////////
                               SELF-CALLS
    //////////////////////////////////////////////////////////////*/

    /// @notice Run the stored route for `_amountIn` and pay the setter and LP shares of the surplus, reverting unless
    ///         every hop fills in full, the output beats `_baselineOut`, and the payouts go through
    /// @dev Only callable by the hook itself, from inside an unlocked PoolManager
    /// @param _key The pool being swapped
    /// @param _zeroForOne The swap direction
    /// @param _amountIn The exact input of the swap
    /// @param _baselineOut The pool's output the route has to beat
    /// @param _beneficiary Receives the setter's share
    /// @return swapperOut What the swapper gets: the route's output minus the setter and LP shares
    function executeRoute(
        PoolKey calldata _key,
        bool _zeroForOne,
        uint256 _amountIn,
        uint256 _baselineOut,
        address _beneficiary
    )
        external
        returns (uint256 swapperOut);

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @notice Get the route stored for a pool
    /// @param _key The pool
    function getRoute(PoolKey calldata _key) external view returns (Route memory);

    /// @notice The maximum number of hops in a route
    function MAX_HOPS() external view returns (uint256);

    /// @notice The largest gas budget a route may have
    function MAX_ROUTE_GAS() external view returns (uint256);

    /// @notice Gas kept back so a swap whose route fails can still go through the pool
    function FALLBACK_GAS() external view returns (uint256);
}
