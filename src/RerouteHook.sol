// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Contracts
import { BaseHook } from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import { PoolQuoter } from "@base/PoolQuoter.sol";
import { SurplusSplitter } from "@base/SurplusSplitter.sol";
import { UniswapV3Hops } from "@base/UniswapV3Hops.sol";

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IRerouteHook } from "@interfaces/IRerouteHook.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {
    BeforeSwapDelta,
    BeforeSwapDeltaLibrary,
    toBeforeSwapDelta
} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import { SwapParams, ModifyLiquidityParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hop, StoredHop, Route, MAX_ROUTE_HOPS, POOL_UNCHANGED, POOL_CHANGED } from "@types/Route.sol";

// Libraries
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { SafeCast } from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import { HopLib } from "@libraries/HopLib.sol";

/// @title Reroute Hook
/// @notice Lets whoever builds the block point a swap on this pool at a better route for the current block. The
///         swapper always gets at least what this pool would have given them; the extra output is split between the
///         swapper, the route setter's beneficiary and this pool's in-range LPs.
/// @dev A route is set for one target swap: `setRoute` quotes this pool for that exact swap up front (`PoolQuoter`), so
///      the swap itself does not pay for the quote. The route is used only by that swap (same direction, amount and
///      price limit), in the same block, and only while the pool is unchanged since the quote: every other swap and
///      every liquidity change on the pool marks it changed. Anything else goes through the pool as usual. A route is
///      up to 3 hops, each a v4 pool with no hook or a Uniswap v3 pool (`UniswapV3Hops`); the surplus is split by
///      `SurplusSplitter`.
contract RerouteHook is BaseHook, PoolQuoter, UniswapV3Hops, SurplusSplitter, IRerouteHook {
    using PoolIdLibrary for PoolKey;
    using SafeCast for uint256;
    using HopLib for StoredHop;

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    uint256 public constant override MAX_HOPS = MAX_ROUTE_HOPS;

    /*//////////////////////////////////////////////////////////////
                               IMMUTABLES
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    uint256 public immutable override MAX_ROUTE_GAS;

    /// @inheritdoc IRerouteHook
    uint256 public immutable override FALLBACK_GAS;

    /*//////////////////////////////////////////////////////////////
                                 STATE
    //////////////////////////////////////////////////////////////*/

    /// @notice The route for each pool
    mapping(PoolId poolId => Route route) internal routes;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(
        IPoolManager _poolManager,
        uint256 _setterShareBps,
        uint256 _lpShareBps,
        IUniswapV3Factory _v3Factory,
        address _weth,
        uint256 _maxRouteGas,
        uint256 _fallbackGas
    )
        BaseHook(_poolManager)
        SurplusSplitter(_setterShareBps, _lpShareBps)
        UniswapV3Hops(_v3Factory, _weth)
    {
        MAX_ROUTE_GAS = _maxRouteGas;
        FALLBACK_GAS = _fallbackGas;
    }

    /*//////////////////////////////////////////////////////////////
                              PERMISSIONS
    //////////////////////////////////////////////////////////////*/

    /// @notice The hook runs before every swap and can take over the swap's accounting. It also sees liquidity changes,
    ///         so a route stops applying once the pool it quoted has changed.
    function getHookPermissions() public pure override returns (Hooks.Permissions memory permissions) {
        permissions.beforeAddLiquidity = true;
        permissions.beforeRemoveLiquidity = true;
        permissions.beforeSwap = true;
        permissions.beforeSwapReturnDelta = true;
    }

    /*//////////////////////////////////////////////////////////////
                                 ROUTE
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    function setRoute(
        PoolKey calldata _key,
        Hop[] calldata _hops,
        address _beneficiary,
        SwapParams calldata _target,
        uint32 _gasLimit
    )
        external
        override
    {
        // Only this hook's pools have routes; other keys would quote a pool whose hook is someone else's code
        if (address(_key.hooks) != address(this)) revert NotThisHooksPool();
        if (_target.amountSpecified >= 0) revert InvalidTargetSwap();
        if (_gasLimit > MAX_ROUTE_GAS) revert RouteGasTooHigh(_gasLimit, MAX_ROUTE_GAS);
        Route storage route = _storeRoute(_key, _target.zeroForOne, _hops, _beneficiary);

        // Quote this pool for the target swap now, so the swap itself does not have to. Only a swap the pool would fill
        // in full can be rerouted: a reroute always spends the whole input, so comparing outputs is only fair then.
        uint256 amountIn = uint256(-_target.amountSpecified);
        (uint256 poolAmountIn, uint256 baselineOut) = _quote(_key, _target);
        if (poolAmountIn != amountIn) revert TargetWouldPartiallyFill(amountIn, poolAmountIn);
        route.amountIn = amountIn.toUint128();
        route.baselineOut = baselineOut.toUint128();
        route.sqrtPriceLimitX96 = _target.sqrtPriceLimitX96;
        route.gasLimit = _gasLimit;
        emit RouteSet(_key.toId(), _target.zeroForOne, msg.sender, _beneficiary, _hops.length, baselineOut);
    }

    /*//////////////////////////////////////////////////////////////
                                 HOOKS
    //////////////////////////////////////////////////////////////*/

    /// @dev Reroutes the route's target swap when the pool is unchanged since `setRoute` and the route beats the
    ///      quote; every other swap goes through the pool
    function _beforeSwap(
        address,
        PoolKey calldata key,
        SwapParams calldata params,
        bytes calldata
    )
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        // No route for this pool in this block: the usual case, and a single storage read
        Route storage route = routes[key.toId()];
        if (route.blockNumber != block.number) return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);

        // Only the target swap, on an unchanged pool, is rerouted; anything else goes through the pool and changes it.
        // Exact-output swaps (amountSpecified > 0) are never a target.
        // Exact-output swaps (amountSpecified > 0) and inputs too large for a target (which also keeps the negation
        // below from overflowing) are never a target.
        if (params.amountSpecified >= 0 || params.amountSpecified < -int256(uint256(type(uint128).max))) {
            return _swapThroughPool(route);
        }
        uint256 amountIn = uint256(-params.amountSpecified);
        if (
            route.poolState != POOL_UNCHANGED || params.zeroForOne != route.zeroForOne || amountIn != route.amountIn
                || params.sqrtPriceLimitX96 != route.sqrtPriceLimitX96
        ) return _swapThroughPool(route);

        // Try the route only if the swap can afford its whole gas budget and still have enough left to go through
        // the pool should the route fail; a route can never use more than its budget
        uint256 gasLimit = route.gasLimit;
        if (gasleft() < gasLimit + FALLBACK_GAS) return _swapThroughPool(route);

        // Read before running the route: a token along a v3 route can call back into the hook
        address beneficiary = route.beneficiary;
        uint256 baselineOut = route.baselineOut;

        // Execute the route and pay the shares in a self-call, so anything that fails there (a worse or partially
        // filled route, a payout the beneficiary cannot receive) rolls back cleanly and the swap uses the pool
        uint256 swapperOut;
        try this.executeRoute{ gas: gasLimit }(key, params.zeroForOne, amountIn, baselineOut, beneficiary) returns (
            uint256 out
        ) {
            swapperOut = out;
        } catch {
            return _swapThroughPool(route);
        }

        // The hook takes the whole input (so this pool swaps nothing and stays unchanged) and owes the swapper
        // `swapperOut`. The route left this hook owing `amountIn` of the input and holding `routeOut` of the output in
        // the PoolManager, so these deltas net to zero
        return (this.beforeSwap.selector, toBeforeSwapDelta(amountIn.toInt128(), -swapperOut.toInt128()), 0);
    }

    /// @dev Liquidity changes alter what the pool pays, so the stored quote no longer holds
    function _beforeAddLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    )
        internal
        override
        returns (bytes4)
    {
        _touch(routes[key.toId()]);
        return this.beforeAddLiquidity.selector;
    }

    /// @dev Liquidity changes alter what the pool pays, so the stored quote no longer holds
    function _beforeRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    )
        internal
        override
        returns (bytes4)
    {
        _touch(routes[key.toId()]);
        return this.beforeRemoveLiquidity.selector;
    }

    /*//////////////////////////////////////////////////////////////
                               SELF-CALLS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    /// @dev Each hop starts and ends as PoolManager deltas on this hook: a v4 hop swaps in place; a v3 hop takes its
    ///      input out of the PoolManager, swaps on v3, and settles its output back in. The shares are paid here too, so
    ///      a payout that fails rolls back with the route.
    function executeRoute(
        PoolKey calldata _key,
        bool _zeroForOne,
        uint256 _amountIn,
        uint256 _baselineOut,
        address _beneficiary
    )
        external
        override
        returns (uint256 swapperOut)
    {
        if (msg.sender != address(this)) revert NotSelf();

        // Copied to memory up front: a token along a v3 route can call back into the hook mid-route
        Route storage route = routes[_key.toId()];
        uint256 n = route.hopCount;
        StoredHop[] memory hops = new StoredHop[](n);
        for (uint256 i = 0; i < n; i++) {
            hops[i] = route.hops[i];
        }

        Currency current = _zeroForOne ? _key.currency0 : _key.currency1;
        uint256 routeOut = _amountIn;
        for (uint256 i = 0; i < n; i++) {
            (current, routeOut) =
                hops[i].isV3() ? _swapV3(hops[i], current, routeOut) : _swapV4(hops[i], current, routeOut);
        }
        if (routeOut <= _baselineOut) revert NotBetter(routeOut, _baselineOut);

        // Pay the setter and the LPs their shares of the surplus
        swapperOut = _payShares(_key, _zeroForOne, _amountIn, _baselineOut, routeOut, _beneficiary);
    }

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    function getRoute(PoolKey calldata _key) external view override returns (Route memory) {
        return routes[_key.toId()];
    }

    /*//////////////////////////////////////////////////////////////
                                INTERNAL
    //////////////////////////////////////////////////////////////*/

    /// @dev Validates and stores `key`'s route in `zeroForOne`'s direction, for this block, with the pool marked
    ///      unchanged
    function _storeRoute(
        PoolKey calldata key,
        bool zeroForOne,
        Hop[] calldata hops,
        address beneficiary
    )
        internal
        returns (Route storage route)
    {
        // Check the number of hops
        uint256 n = hops.length;
        if (n == 0 || n > MAX_ROUTE_HOPS) revert TooManyHops();

        // Overwrite the stored route, packing each hop on the way; hops past `hopCount` are ignored
        route = routes[key.toId()];
        Currency target = zeroForOne ? key.currency1 : key.currency0;
        Currency current = zeroForOne ? key.currency0 : key.currency1;
        for (uint256 i = 0; i < n; i++) {
            StoredHop memory hop;
            (hop, current) = hops[i].isV3 ? _packV3(hops, i, current, target) : HopLib.packV4(hops[i].v4Key, current);
            route.hops[i] = hop;
        }
        // The last hop has to end on the swap's output
        if (!(current == target)) revert RouteDoesNotConnect();

        route.blockNumber = uint64(block.number);
        route.beneficiary = beneficiary;
        route.hopCount = uint8(n);
        route.zeroForOne = zeroForOne;
        route.poolState = POOL_UNCHANGED;
    }

    /// @dev Marks the pool changed if its route is live; only the first change writes
    function _touch(Route storage route) internal {
        if (route.blockNumber == block.number && route.poolState == POOL_UNCHANGED) route.poolState = POOL_CHANGED;
    }

    /// @dev Lets the swap go through the pool, which changes it
    function _swapThroughPool(Route storage route) internal returns (bytes4, BeforeSwapDelta, uint24) {
        _touch(route);
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    /// @dev Swaps `amountIn` of `currencyIn` through a v4 hop, as deltas in the PoolManager
    function _swapV4(
        StoredHop memory hop,
        Currency currencyIn,
        uint256 amountIn
    )
        internal
        returns (Currency currencyOut, uint256 amountOut)
    {
        PoolKey memory key = hop.v4Key();
        bool zeroForOne = key.currency0 == currencyIn;
        BalanceDelta delta = poolManager.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -amountIn.toInt256(),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        // v4 deltas are from the caller's side: negative = paid
        (int128 paid, int128 got) = zeroForOne ? (delta.amount0(), delta.amount1()) : (delta.amount1(), delta.amount0());
        if (uint256(int256(-paid)) != amountIn) revert PartialFill();
        return (zeroForOne ? key.currency1 : key.currency0, uint256(int256(got)));
    }
}
