// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Contracts
import { BaseHook } from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IRerouteHook } from "@interfaces/IRerouteHook.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";
import { IUniswapV3Pool } from "@interfaces/util/IUniswapV3Pool.sol";
import { IUniswapV3SwapCallback } from "@interfaces/util/IUniswapV3SwapCallback.sol";
import { IWETH9 } from "@interfaces/util/IWETH9.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {
    BeforeSwapDelta,
    BeforeSwapDeltaLibrary,
    toBeforeSwapDelta
} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hop, StoredHop, Route, MAX_ROUTE_HOPS, HOP_V3, HOP_ZERO_FOR_ONE, HOP_UNWRAP_OUT } from "@types/Route.sol";

// Libraries
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { SafeCast } from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

/// @title Reroute Hook
/// @notice Lets whoever builds the block point a swap on this pool at a better route for the current block. The
///         swapper always gets at least what this pool would have given them; the extra output is split between the
///         swapper, the route setter's beneficiary and this pool's in-range LPs.
/// @dev Exact-input swaps only. A route is up to 3 hops, each either a v4 pool with no hook or a Uniswap v3 pool
///      deployed by the v3 factory. v3 works in WETH; native ETH is wrapped going into a v3 hop and unwrapped coming
///      out when the next hop or the swap's output is native ETH. Exact-output swaps and swaps with no route for this
///      block go through this pool unchanged.
contract RerouteHook is BaseHook, IRerouteHook, IUniswapV3SwapCallback {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using SafeCast for uint256;
    using SafeCast for int256;
    using StateLibrary for IPoolManager;

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    uint256 public constant override MAX_HOPS = MAX_ROUTE_HOPS;

    /// @dev Basis points denominator
    uint256 internal constant BPS = 10_000;

    /// @dev Native ETH as a v4 currency
    Currency internal constant NATIVE = Currency.wrap(address(0));

    /// @dev Init code hash of Uniswap v3 pools, used to derive a pool's address from the factory, tokens and fee
    bytes32 internal constant V3_POOL_INIT_CODE_HASH =
        0xe34f199b19b2b4f47f68442619d555527d244f78a3297ea89325f843f87b8b54;

    /// @dev Transient slot holding the v3 pool allowed to call `uniswapV3SwapCallback`
    bytes32 internal constant EXPECTED_V3_POOL_SLOT = keccak256("RerouteHook.expectedV3Pool");

    /*//////////////////////////////////////////////////////////////
                               IMMUTABLES
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    uint256 public immutable override SETTER_SHARE_BPS;

    /// @inheritdoc IRerouteHook
    uint256 public immutable override LP_SHARE_BPS;

    /// @notice The Uniswap v3 factory that v3 hops must come from
    IUniswapV3Factory public immutable V3_FACTORY;

    /// @notice Wrapped ether, the token v3 pools use for ETH
    address public immutable WETH;

    /*//////////////////////////////////////////////////////////////
                                 STATE
    //////////////////////////////////////////////////////////////*/

    /// @notice The route for each pool and swap direction
    mapping(PoolId poolId => mapping(bool zeroForOne => Route route)) internal routes;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(
        IPoolManager _poolManager,
        uint256 _setterShareBps,
        uint256 _lpShareBps,
        IUniswapV3Factory _v3Factory,
        address _weth
    )
        BaseHook(_poolManager)
    {
        // A deployment without v3 routing passes the zero address for the factory and WETH
        if (_setterShareBps + _lpShareBps > BPS) revert InvalidShare();
        SETTER_SHARE_BPS = _setterShareBps;
        LP_SHARE_BPS = _lpShareBps;
        V3_FACTORY = _v3Factory;
        WETH = _weth;
    }

    /*//////////////////////////////////////////////////////////////
                                RECEIVE
    //////////////////////////////////////////////////////////////*/

    /// @notice Native ETH arrives from the PoolManager (taking ETH into a v3 hop) and from WETH (unwrapping)
    receive() external payable {
        if (msg.sender != address(poolManager) && msg.sender != WETH) revert UnexpectedEth();
    }

    /*//////////////////////////////////////////////////////////////
                              PERMISSIONS
    //////////////////////////////////////////////////////////////*/

    /// @notice The hook runs before every swap and can take over the swap's accounting
    function getHookPermissions() public pure override returns (Hooks.Permissions memory permissions) {
        permissions.beforeSwap = true;
        permissions.beforeSwapReturnDelta = true;
    }

    /*//////////////////////////////////////////////////////////////
                                 ROUTE
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    function setRoute(
        PoolKey calldata _key,
        bool _zeroForOne,
        Hop[] calldata _hops,
        address _beneficiary
    )
        external
        override
    {
        // Check the number of hops
        uint256 n = _hops.length;
        if (n == 0 || n > MAX_ROUTE_HOPS) revert TooManyHops();

        // Overwrite the stored route, resolving each hop on the way; hops past `hopCount` are ignored
        Route storage route = routes[_key.toId()][_zeroForOne];
        Currency target = _zeroForOne ? _key.currency1 : _key.currency0;
        Currency current = _zeroForOne ? _key.currency0 : _key.currency1;
        for (uint256 i = 0; i < n; i++) {
            StoredHop memory hop;
            (hop, current) =
                _hops[i].isV3 ? _resolveV3Hop(_hops, i, current, target) : _resolveV4Hop(_hops[i].v4Key, current);
            route.hops[i] = hop;
        }
        // The last hop has to end on the swap's output
        if (!(current == target)) revert RouteDoesNotConnect();

        route.blockNumber = uint64(block.number);
        route.beneficiary = _beneficiary;
        route.hopCount = uint8(n);
        emit RouteSet(_key.toId(), _zeroForOne, msg.sender, _beneficiary, n);
    }

    /*//////////////////////////////////////////////////////////////
                                  SWAP
    //////////////////////////////////////////////////////////////*/

    /// @dev Reroutes an exact-input swap when a route is set for this block and it beats the pool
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
        // Exact-output swaps (amountSpecified > 0) and swaps with no route for this block go through the pool
        Route storage route = routes[key.toId()][params.zeroForOne];
        if (params.amountSpecified >= 0 || route.blockNumber != block.number) {
            return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        // Read before running the route: a token along a v3 route can call back into setRoute
        address beneficiary = route.beneficiary;
        uint256 amountIn = uint256(-params.amountSpecified);
        uint256 baselineOut = _quoteThisPool(key, params);

        // Execute the route in a self-call so a worse or partially filled route rolls back cleanly
        uint256 routeOut;
        try this.executeRoute(key, params.zeroForOne, amountIn, baselineOut) returns (uint256 out) {
            routeOut = out;
        } catch {
            return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        // Pay the setter and the LPs their shares of the surplus
        uint256 swapperOut = _payShares(key, params.zeroForOne, amountIn, baselineOut, routeOut, beneficiary);

        // The hook takes the whole input (so this pool swaps nothing) and owes the swapper `swapperOut`. The route
        // left this hook owing `amountIn` of the input and holding `routeOut` of the output in the PoolManager, so
        // these deltas net to zero
        return (this.beforeSwap.selector, toBeforeSwapDelta(amountIn.toInt128(), -swapperOut.toInt128()), 0);
    }

    /*//////////////////////////////////////////////////////////////
                               SELF-CALLS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    /// @dev Each hop starts and ends as PoolManager deltas on this hook: a v4 hop swaps in place; a v3 hop takes its
    ///      input out of the PoolManager, swaps on v3, and settles its output back in
    function executeRoute(
        PoolKey calldata _key,
        bool _zeroForOne,
        uint256 _amountIn,
        uint256 _minOutExclusive
    )
        external
        override
        returns (uint256 amountOut)
    {
        if (msg.sender != address(this)) revert NotSelf();

        // Copied to memory up front: a token along a v3 route can call back into setRoute mid-route
        Route storage route = routes[_key.toId()][_zeroForOne];
        uint256 n = route.hopCount;
        StoredHop[] memory hops = new StoredHop[](n);
        for (uint256 i = 0; i < n; i++) {
            hops[i] = route.hops[i];
        }

        Currency current = _zeroForOne ? _key.currency0 : _key.currency1;
        amountOut = _amountIn;
        for (uint256 i = 0; i < n; i++) {
            (current, amountOut) = hops[i].flags & HOP_V3 == 0
                ? _swapV4(hops[i], current, amountOut)
                : _swapV3(hops[i], current, amountOut);
        }
        if (amountOut <= _minOutExclusive) revert NotBetter(amountOut, _minOutExclusive);
    }

    /// @inheritdoc IRerouteHook
    /// @dev The PoolManager does not call a hook for swaps the hook itself makes, so this does not re-enter
    ///      `_beforeSwap`
    function simulateThisPool(PoolKey calldata _key, SwapParams calldata _params) external override {
        if (msg.sender != address(this)) revert NotSelf();
        BalanceDelta delta = poolManager.swap(_key, _params, "");
        int128 out = _params.zeroForOne ? delta.amount1() : delta.amount0();
        revert BaselineQuote(uint256(int256(out)));
    }

    /*//////////////////////////////////////////////////////////////
                              V3 CALLBACK
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IUniswapV3SwapCallback
    function uniswapV3SwapCallback(int256 _amount0Delta, int256 _amount1Delta, bytes calldata _data) external {
        // Only the v3 pool the hook is swapping on right now
        if (msg.sender != _expectedPool()) revert UnexpectedCallback();
        // Pay the pool the input it is owed
        address tokenIn = abi.decode(_data, (address));
        uint256 owed = uint256(_amount0Delta > 0 ? _amount0Delta : _amount1Delta);
        Currency.wrap(tokenIn).transfer(msg.sender, owed);
    }

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IRerouteHook
    function getRoute(PoolKey calldata _key, bool _zeroForOne) external view override returns (Route memory) {
        return routes[_key.toId()][_zeroForOne];
    }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL - ROUTE
    //////////////////////////////////////////////////////////////*/

    /// @dev Checks a v4 hop: no hook (which also excludes this pool) and it connects to `currencyIn`
    function _resolveV4Hop(
        PoolKey calldata key,
        Currency currencyIn
    )
        internal
        pure
        returns (StoredHop memory stored, Currency currencyOut)
    {
        if (address(key.hooks) != address(0)) revert HookedPoolNotAllowed();
        if (key.currency0 == currencyIn) currencyOut = key.currency1;
        else if (key.currency1 == currencyIn) currencyOut = key.currency0;
        else revert RouteDoesNotConnect();
        stored.a = Currency.unwrap(key.currency0);
        stored.b = Currency.unwrap(key.currency1);
        stored.fee = key.fee;
        stored.tickSpacing = key.tickSpacing;
    }

    /// @dev Checks a v3 hop: its pool is derived from the factory, so the hook only ever hands tokens to (and accepts
    ///      callbacks from) pools the factory deployed. Wraps native ETH input and decides whether WETH output needs
    ///      unwrapping.
    function _resolveV3Hop(
        Hop[] calldata hops,
        uint256 i,
        Currency currencyIn,
        Currency target
    )
        internal
        view
        returns (StoredHop memory stored, Currency currencyOut)
    {
        address tokenIn = currencyIn.isAddressZero() ? WETH : Currency.unwrap(currencyIn);
        address tokenOut = hops[i].v3TokenOut;
        if (tokenOut == tokenIn) revert RouteDoesNotConnect();
        address pool = _v3PoolAddress(tokenIn, tokenOut, hops[i].v3Fee);
        if (pool.code.length == 0) revert V3PoolNotDeployed();

        bool unwrapOut = tokenOut == WETH && _nextNeedsNative(hops, i, target);
        stored.a = pool;
        stored.b = tokenOut;
        stored.flags = HOP_V3 | (tokenIn < tokenOut ? HOP_ZERO_FOR_ONE : 0) | (unwrapOut ? HOP_UNWRAP_OUT : 0);
        currencyOut = unwrapOut ? NATIVE : Currency.wrap(tokenOut);
    }

    /// @dev Whether the step after hop `i` takes native ETH rather than WETH
    function _nextNeedsNative(Hop[] calldata hops, uint256 i, Currency target) internal view returns (bool) {
        if (i + 1 == hops.length) return target.isAddressZero();
        Hop calldata next = hops[i + 1];
        // v3 takes WETH
        if (next.isV3) return false;
        Currency c0 = next.v4Key.currency0;
        Currency c1 = next.v4Key.currency1;
        if (Currency.unwrap(c0) == WETH || Currency.unwrap(c1) == WETH) return false;
        return c0.isAddressZero() || c1.isAddressZero();
    }

    /// @dev The address of the v3 pool for two tokens and a fee tier, as the factory deploys it with CREATE2
    function _v3PoolAddress(address tokenA, address tokenB, uint24 fee) internal view returns (address) {
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        bytes32 salt = keccak256(abi.encode(token0, token1, fee));
        return address(
            uint160(uint256(keccak256(abi.encodePacked(hex"ff", address(V3_FACTORY), salt, V3_POOL_INIT_CODE_HASH))))
        );
    }

    /*//////////////////////////////////////////////////////////////
                            INTERNAL - SWAP
    //////////////////////////////////////////////////////////////*/

    /// @dev What this pool would pay for `params` right now: swap it for real inside a self-call that reverts with
    ///      the result
    function _quoteThisPool(PoolKey calldata key, SwapParams calldata params) internal returns (uint256 out) {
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

    /// @dev Pays the setter's and the LPs' shares of the surplus out of the route's output; returns the swapper's part.
    ///      The LP share is donated to this pool's in-range liquidity; with none in range it goes to the swapper, since
    ///      a donation would revert.
    function _payShares(
        PoolKey calldata key,
        bool zeroForOne,
        uint256 amountIn,
        uint256 baselineOut,
        uint256 routeOut,
        address beneficiary
    )
        internal
        returns (uint256 swapperOut)
    {
        (uint256 setterOut, uint256 lpOut) = _shares(key, routeOut - baselineOut);
        swapperOut = routeOut - setterOut - lpOut;
        if (setterOut > 0) poolManager.take(zeroForOne ? key.currency1 : key.currency0, beneficiary, setterOut);
        if (lpOut > 0) {
            if (zeroForOne) poolManager.donate(key, 0, lpOut, "");
            else poolManager.donate(key, lpOut, 0, "");
        }
        emit Rerouted(key.toId(), zeroForOne, amountIn, baselineOut, routeOut, swapperOut, setterOut, lpOut);
    }

    /// @dev Splits the surplus into the setter's and the LPs' parts
    function _shares(PoolKey calldata key, uint256 surplus) internal view returns (uint256 setterOut, uint256 lpOut) {
        setterOut = surplus * SETTER_SHARE_BPS / BPS;
        if (poolManager.getLiquidity(key.toId()) > 0) lpOut = surplus * LP_SHARE_BPS / BPS;
    }

    /// @dev Swaps `amountIn` of `currencyIn` through a v4 pool, as deltas in the PoolManager
    function _swapV4(
        StoredHop memory hop,
        Currency currencyIn,
        uint256 amountIn
    )
        internal
        returns (Currency currencyOut, uint256 amountOut)
    {
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(hop.a),
            currency1: Currency.wrap(hop.b),
            fee: hop.fee,
            tickSpacing: hop.tickSpacing,
            hooks: IHooks(address(0))
        });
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

    /// @dev Swaps `amountIn` of `currencyIn` through a v3 pool: takes the input out of the PoolManager (as a debt),
    ///      swaps on v3, and settles the output back in (as a credit)
    function _swapV3(
        StoredHop memory hop,
        Currency currencyIn,
        uint256 amountIn
    )
        internal
        returns (Currency currencyOut, uint256 amountOut)
    {
        bool wrapIn = currencyIn.isAddressZero();
        address tokenIn = wrapIn ? WETH : Currency.unwrap(currencyIn);
        bool zeroForOne = hop.flags & HOP_ZERO_FOR_ONE != 0;
        address tokenOut = hop.b;

        // Input: PoolManager -> this hook
        poolManager.take(currencyIn, address(this), amountIn);
        if (wrapIn) IWETH9(WETH).deposit{ value: amountIn }();

        // Swap, allowing only this pool to call back
        _setExpectedPool(hop.a);
        (int256 amount0, int256 amount1) = IUniswapV3Pool(hop.a)
            .swap(
                address(this),
                zeroForOne,
                amountIn.toInt256(),
                zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1,
                abi.encode(tokenIn)
            );
        _setExpectedPool(address(0));

        // v3 amounts are from the pool's side: positive = paid into the pool
        (int256 paid, int256 got) = zeroForOne ? (amount0, -amount1) : (amount1, -amount0);
        if (uint256(paid) != amountIn) revert PartialFill();
        amountOut = uint256(got);

        // Output: this hook -> PoolManager
        if (hop.flags & HOP_UNWRAP_OUT != 0) {
            IWETH9(WETH).withdraw(amountOut);
            currencyOut = NATIVE;
            poolManager.settle{ value: amountOut }();
        } else {
            currencyOut = Currency.wrap(tokenOut);
            poolManager.sync(currencyOut);
            currencyOut.transfer(address(poolManager), amountOut);
            poolManager.settle();
        }
    }

    /*//////////////////////////////////////////////////////////////
                         INTERNAL - TRANSIENT
    //////////////////////////////////////////////////////////////*/

    /// @dev Sets the v3 pool allowed to call `uniswapV3SwapCallback`
    function _setExpectedPool(address pool) internal {
        bytes32 slot = EXPECTED_V3_POOL_SLOT;
        assembly ("memory-safe") {
            tstore(slot, pool)
        }
    }

    /// @dev The v3 pool allowed to call `uniswapV3SwapCallback`, or the zero address
    function _expectedPool() internal view returns (address pool) {
        bytes32 slot = EXPECTED_V3_POOL_SLOT;
        assembly ("memory-safe") {
            pool := tload(slot)
        }
    }
}
