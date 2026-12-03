// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary, toBeforeSwapDelta} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @title RerouteHook
/// @notice Lets whoever builds the block point a swap on this pool at a better v4 route for the
/// current block. The swapper always gets at least what this pool would have given them; the extra
/// output is split between the swapper and the route setter's beneficiary.
/// @dev MVP scope: exact-input swaps only, v4 pools only, routed pools must have no hook.
/// Exact-output swaps and swaps with no route for this block go through this pool unchanged.
contract RerouteHook is BaseHook {
    using PoolIdLibrary for PoolKey;
    using SafeCast for uint256;
    using SafeCast for int256;

    uint256 public constant MAX_HOPS = 3;
    uint256 internal constant BPS = 10_000;

    /// @notice Share of the surplus (route output minus this pool's output) paid to the route
    /// setter's beneficiary. The rest goes to the swapper.
    uint256 public immutable setterShareBps;

    struct Route {
        uint64 blockNumber; // route is only valid in this block
        address beneficiary; // receives the setter's share of the surplus
        PoolKey[] hops; // v4 pools, in swap order, each with no hook
    }

    /// poolId => zeroForOne => route for the current block
    mapping(PoolId => mapping(bool => Route)) internal routes;

    event RouteSet(PoolId indexed poolId, bool zeroForOne, address indexed setter, address beneficiary, uint256 hops);
    event Rerouted(
        PoolId indexed poolId,
        bool zeroForOne,
        uint256 amountIn,
        uint256 baselineOut,
        uint256 routeOut,
        uint256 swapperOut,
        uint256 setterOut,
        address beneficiary
    );

    error TooManyHops();
    error HookedPoolNotAllowed();
    error RouteDoesNotConnect();
    error NotSelf();
    error PartialFill();
    error NotBetter(uint256 routeOut, uint256 baselineOut);
    error BaselineQuote(uint256 out);
    error InvalidShare();

    constructor(IPoolManager _poolManager, uint256 _setterShareBps) BaseHook(_poolManager) {
        if (_setterShareBps > BPS) revert InvalidShare();
        setterShareBps = _setterShareBps;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeSwap = true;
        p.beforeSwapReturnDelta = true;
    }

    // ---------------------------------------------------------------------------------------------
    // Route setting
    // ---------------------------------------------------------------------------------------------

    /// @notice Set the route used for swaps in `key`'s `zeroForOne` direction for the rest of this
    /// block. Permissionless: the block builder decides ordering, and the swapper is protected by
    /// the baseline check, so a bad route only means the swap falls back to this pool.
    function setRoute(PoolKey calldata key, bool zeroForOne, PoolKey[] calldata hops, address beneficiary) external {
        uint256 n = hops.length;
        if (n == 0 || n > MAX_HOPS) revert TooManyHops();

        Currency current = zeroForOne ? key.currency0 : key.currency1;
        Currency target = zeroForOne ? key.currency1 : key.currency0;
        for (uint256 i; i < n; ++i) {
            // routed pools must not call back into anything: no hook, and not this pool
            if (address(hops[i].hooks) != address(0)) revert HookedPoolNotAllowed();
            if (hops[i].currency0 == current) current = hops[i].currency1;
            else if (hops[i].currency1 == current) current = hops[i].currency0;
            else revert RouteDoesNotConnect();
        }
        if (!(current == target)) revert RouteDoesNotConnect();

        Route storage r = routes[key.toId()][zeroForOne];
        r.blockNumber = uint64(block.number);
        r.beneficiary = beneficiary;
        delete r.hops;
        for (uint256 i; i < n; ++i) r.hops.push(hops[i]);

        emit RouteSet(key.toId(), zeroForOne, msg.sender, beneficiary, n);
    }

    function getRoute(PoolKey calldata key, bool zeroForOne) external view returns (Route memory) {
        return routes[key.toId()][zeroForOne];
    }

    // ---------------------------------------------------------------------------------------------
    // Swap path
    // ---------------------------------------------------------------------------------------------

    function _beforeSwap(address, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        Route storage route = routes[key.toId()][params.zeroForOne];
        // exact-output (amountSpecified > 0) and swaps without a route for this block go through the pool
        if (params.amountSpecified >= 0 || route.blockNumber != block.number) {
            return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        uint256 amountIn = uint256(-params.amountSpecified);
        uint256 baselineOut = _quoteThisPool(key, params);

        // Execute the route in a self-call so a worse or partially filled route rolls back cleanly.
        uint256 routeOut;
        try this.executeRoute(key, params.zeroForOne, amountIn, baselineOut) returns (uint256 out) {
            routeOut = out;
        } catch {
            return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        uint256 surplus = routeOut - baselineOut;
        uint256 setterOut = surplus * setterShareBps / BPS;
        uint256 swapperOut = routeOut - setterOut;

        Currency currencyOut = params.zeroForOne ? key.currency1 : key.currency0;
        if (setterOut > 0) poolManager.take(currencyOut, route.beneficiary, setterOut);

        emit Rerouted(
            key.toId(), params.zeroForOne, amountIn, baselineOut, routeOut, swapperOut, setterOut, route.beneficiary
        );

        // Hook takes the whole input (so this pool swaps nothing) and owes the swapper `swapperOut`.
        // The route swaps above left this hook owing `amountIn` of the input and holding `routeOut`
        // of the output, so these deltas net to zero.
        return (
            this.beforeSwap.selector,
            toBeforeSwapDelta(amountIn.toInt128(), -swapperOut.toInt128()),
            0
        );
    }

    /// @notice Runs the stored route for `amountIn`. Reverts unless it fills in full and beats
    /// `minOutExclusive`. Only callable by this hook, from inside an unlocked PoolManager.
    function executeRoute(PoolKey calldata key, bool zeroForOne, uint256 amountIn, uint256 minOutExclusive)
        external
        returns (uint256 amount)
    {
        if (msg.sender != address(this)) revert NotSelf();
        PoolKey[] storage hops = routes[key.toId()][zeroForOne].hops;
        Currency current = zeroForOne ? key.currency0 : key.currency1;
        amount = amountIn;
        for (uint256 i; i < hops.length; ++i) {
            PoolKey memory hop = hops[i];
            bool hopZeroForOne = hop.currency0 == current;
            BalanceDelta d = poolManager.swap(
                hop,
                SwapParams({
                    zeroForOne: hopZeroForOne,
                    amountSpecified: -amount.toInt256(),
                    sqrtPriceLimitX96: hopZeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                }),
                ""
            );
            (int128 paid, int128 got) = hopZeroForOne ? (d.amount0(), d.amount1()) : (d.amount1(), d.amount0());
            if (uint256(int256(-paid)) != amount) revert PartialFill();
            amount = uint256(int256(got));
            current = hopZeroForOne ? hop.currency1 : hop.currency0;
        }
        if (amount <= minOutExclusive) revert NotBetter(amount, minOutExclusive);
    }

    /// @dev What this pool would pay for `params` right now: swap it for real inside a self-call
    /// and revert with the result. The PoolManager does not call a hook for swaps the hook itself
    /// makes, so this does not re-enter `_beforeSwap`.
    function _quoteThisPool(PoolKey calldata key, SwapParams calldata params) internal returns (uint256) {
        try this.simulateThisPool(key, params) {
            revert(); // unreachable: simulateThisPool always reverts
        } catch (bytes memory reason) {
            if (reason.length != 36 || bytes4(reason) != BaselineQuote.selector) {
                assembly ("memory-safe") {
                    revert(add(reason, 32), mload(reason))
                }
            }
            uint256 out;
            assembly ("memory-safe") {
                out := mload(add(reason, 36))
            }
            return out;
        }
    }

    function simulateThisPool(PoolKey calldata key, SwapParams calldata params) external {
        if (msg.sender != address(this)) revert NotSelf();
        BalanceDelta d = poolManager.swap(key, params, "");
        int128 out = params.zeroForOne ? d.amount1() : d.amount0();
        revert BaselineQuote(uint256(int256(out)));
    }
}
