// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IPoolQuoter } from "@interfaces/IPoolQuoter.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { POOL_UNCHANGED, POOL_CHANGED } from "@types/Route.sol";

// Libraries
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { FixedPoint128 } from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";

// Mocks
import { RejectsEth } from "@mocks/RejectsEth.sol";

// Test
import { RerouteHook_Test } from "../RerouteHook.t.sol";

contract RerouteHook_beforeSwap is RerouteHook_Test {
    using PoolIdLibrary for *;
    using StateLibrary for *;

    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_beforeSwap_SwapsLikeTwinPoolWhenNoRoute() public {
        // Arrange
        uint256 expected = quote(twinKey);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        assertEq(got, expected, "swapper should get the pool's output");
    }

    function test_beforeSwap_ReroutesTargetSwapAndSplitsSurplus() public {
        // Arrange
        uint256 baseline = quote(twinKey);
        uint256 routeOut = quote(deepKey);
        assertGt(routeOut, baseline, "setup: deep pool should be better");
        (uint160 priceBefore,,,) = manager.getSlot0(hookKey.toId());
        (, uint256 feeGrowth1Before) = manager.getFeeGrowthGlobals(hookKey.toId());
        uint128 liquidity = manager.getLiquidity(hookKey.toId());
        setRouteVia(hookKey, deepKey);

        // Act: the swap uses the quote stored by setRoute and never simulates the pool itself
        vm.expectCall(address(hook), abi.encodeWithSelector(IPoolQuoter.simulateThisPool.selector), 0);
        BalanceDelta delta = swap(hookKey, true, AMOUNT_IN, "");
        uint256 got = out(delta);

        // Assert
        assertEq(delta.amount0(), AMOUNT_IN, "swapper should pay exactly the target input, as through the pool");
        uint256 setterOut = (routeOut - baseline) * SETTER_SHARE_BPS / 10_000;
        uint256 lpOut = (routeOut - baseline) * LP_SHARE_BPS / 10_000;
        assertEq(got, routeOut - setterOut - lpOut, "swapper should get the route output minus both shares");
        assertGt(got, baseline, "swapper should beat the pool");
        assertEq(
            manager.balanceOf(users.builder.account, currency1.toId()),
            setterOut,
            "beneficiary should get the setter share as claims"
        );
        (, uint256 feeGrowth1After) = manager.getFeeGrowthGlobals(hookKey.toId());
        assertEq(
            feeGrowth1After - feeGrowth1Before,
            FullMath.mulDiv(lpOut, FixedPoint128.Q128, liquidity),
            "LPs should be donated the LP share"
        );
        (uint160 priceAfter,,,) = manager.getSlot0(hookKey.toId());
        assertEq(priceAfter, priceBefore, "hook pool should not trade");
        assertEq(hook.getRoute(hookKey).poolState, POOL_UNCHANGED, "an untraded pool stays unchanged");
        assertEq(currency0.balanceOf(address(hook)) + currency1.balanceOf(address(hook)), 0, "hook should keep nothing");
    }

    function test_beforeSwap_GivesLpShareToSwapperWhenNoLiquidityInRange() public {
        // Arrange: a hook pool whose only liquidity sits above the price. A token1 -> token0 swap moves the price up
        // into that liquidity and fills in full, but no liquidity is in range when the shares are paid.
        (PoolKey memory emptyKey,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            emptyKey, ModifyLiquidityParams({ tickLower: 600, tickUpper: 1200, liquidityDelta: 1e18, salt: 0 }), ""
        );
        assertEq(manager.getLiquidity(emptyKey.toId()), 0, "setup: no liquidity in range");
        uint256 snapshot = vm.snapshotState();
        uint256 baseline = uint256(int256(swap(emptyKey, false, AMOUNT_IN, "").amount0()));
        uint256 routeOut = uint256(int256(swap(deepKey, false, AMOUNT_IN, "").amount0()));
        vm.revertToState(snapshot);
        hook.setRoute(emptyKey, v4Hops(deepKey), users.builder.account, target(false, AMOUNT_IN), ROUTE_GAS);

        // Act
        BalanceDelta delta = swap(emptyKey, false, AMOUNT_IN, "");

        // Assert
        uint256 setterOut = (routeOut - baseline) * SETTER_SHARE_BPS / 10_000;
        assertEq(delta.amount1(), AMOUNT_IN, "swapper should pay exactly the target input");
        assertEq(uint256(int256(delta.amount0())), routeOut - setterOut, "swapper should also get the LP share");
        assertEq(
            manager.balanceOf(users.builder.account, currency0.toId()),
            setterOut,
            "beneficiary should get the setter share as claims"
        );
    }

    function test_beforeSwap_PaysSetterInClaimsEvenIfBeneficiaryRejectsEth() public {
        // Arrange: native ETH pools, so the setter's share is in ETH, to a beneficiary that rejects ETH transfers
        (PoolKey memory ethHookKey,) = initPoolAndAddLiquidityETH(
            CurrencyLibrary.ADDRESS_ZERO, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1, 1 ether
        );
        (PoolKey memory ethDeepKey,) = initPoolAndAddLiquidityETH(
            CurrencyLibrary.ADDRESS_ZERO, currency1, IHooks(address(0)), 500, SQRT_PRICE_1_1, 1 ether
        );
        int256 amountIn = -0.001e18;
        uint256 snapshot = vm.snapshotState();
        int128 poolOut = swap(ethHookKey, false, amountIn, "").amount0();
        vm.revertToState(snapshot);
        address rejecting = address(new RejectsEth());
        hook.setRoute(ethHookKey, v4Hops(ethDeepKey), rejecting, target(false, amountIn), ROUTE_GAS);

        // Act
        int128 got = swap(ethHookKey, false, amountIn, "").amount0();

        // Assert: the swap is rerouted, and the beneficiary holds its share as ETH claims in the PoolManager
        assertGt(got, poolOut, "swap should be rerouted and beat the pool");
        assertGt(manager.balanceOf(rejecting, CurrencyLibrary.ADDRESS_ZERO.toId()), 0, "beneficiary should hold claims");
        assertEq(rejecting.balance, 0, "no ETH should be sent to the beneficiary");
    }

    function test_beforeSwap_SwapsThroughPoolWhenRouteIsWorse() public {
        // Arrange
        uint256 baseline = quote(twinKey);
        assertLt(quote(thinKey), baseline, "setup: thin pool should be worse");
        setRouteVia(hookKey, thinKey);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        assertEq(got, baseline, "swapper should get the pool's output");
        assertEq(manager.balanceOf(users.builder.account, currency1.toId()), 0, "beneficiary should get nothing");
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "the pool traded, so it is marked changed");
    }

    function test_beforeSwap_SwapsThroughPoolWhenARouteHopPartiallyFills() public {
        // Arrange: a route pool with too little liquidity to take the whole input. A wide tick spacing keeps the
        // swap to the price limit cheap enough to finish inside the route's gas budget and reach the fill check.
        (PoolKey memory shallowKey,) = initPool(currency0, currency1, IHooks(address(0)), 9000, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            shallowKey, ModifyLiquidityParams({ tickLower: -180, tickUpper: 180, liquidityDelta: 1e15, salt: 0 }), ""
        );
        uint256 baseline = quote(twinKey);
        setRouteVia(hookKey, shallowKey);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        assertEq(got, baseline, "swapper should get the pool's output");
        assertEq(manager.balanceOf(users.builder.account, currency1.toId()), 0, "beneficiary should get nothing");
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "the pool traded, so it is marked changed");
    }

    function test_beforeSwap_SkipsRouteWhenSwapCannotAffordItsGasBudget() public {
        // Arrange: enough gas for a plain swap, not for the route's budget plus the fallback reserve
        uint256 baseline = quote(twinKey);
        setRouteVia(hookKey, deepKey);

        // Act
        BalanceDelta delta = swapRouter.swap{ gas: 500_000 }(
            hookKey,
            target(true, AMOUNT_IN),
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false }),
            ""
        );

        // Assert
        assertEq(out(delta), baseline, "swapper should get the pool's output");
        assertEq(manager.balanceOf(users.builder.account, currency1.toId()), 0, "beneficiary should get nothing");
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "the pool traded, so it is marked changed");
    }

    function test_beforeSwap_SwapsThroughPoolWhenRouteRunsOutOfItsGasBudget() public {
        // Arrange: a budget too small for even one v4 hop
        uint256 baseline = quote(twinKey);
        hook.setRoute(hookKey, v4Hops(deepKey), users.builder.account, target(true, AMOUNT_IN), 20_000);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        assertEq(got, baseline, "swapper should get the pool's output");
        assertEq(manager.balanceOf(users.builder.account, currency1.toId()), 0, "beneficiary should get nothing");
    }

    function test_beforeSwap_SwapsThroughPoolForInputsTooLargeForATarget() public {
        // Arrange: "swap everything up to the price limit", while a route is live
        setRouteVia(hookKey, deepKey);
        SwapParams memory everything =
            SwapParams({ zeroForOne: true, amountSpecified: type(int256).min, sqrtPriceLimitX96: SQRT_PRICE_1_2 });
        PoolSwapTest.TestSettings memory settings =
            PoolSwapTest.TestSettings({ takeClaims: false, settleUsingBurn: false });
        uint256 snapshot = vm.snapshotState();
        BalanceDelta expected = swapRouter.swap(twinKey, everything, settings, "");
        vm.revertToState(snapshot);

        // Act
        BalanceDelta got = swapRouter.swap(hookKey, everything, settings, "");

        // Assert
        assertEq(got.amount1(), expected.amount1(), "swap should go through the pool, like the twin");
    }

    function test_beforeSwap_SwapsThroughPoolWhenAmountDiffers() public {
        // Arrange
        setRouteVia(hookKey, deepKey);
        uint256 snapshot = vm.snapshotState();
        uint256 expected = out(swap(twinKey, true, AMOUNT_IN / 2, ""));
        vm.revertToState(snapshot);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN / 2, ""));

        // Assert
        assertEq(got, expected, "a non-target swap should get the pool's output");
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "the pool traded, so it is marked changed");
    }

    function test_beforeSwap_OtherSwapEndsTheRoute() public {
        // Arrange: another swap trades the pool after setRoute quoted it
        setRouteVia(hookKey, deepKey);
        swap(hookKey, false, AMOUNT_IN / 10, "");

        // Act
        swap(hookKey, true, AMOUNT_IN, "");

        // Assert
        assertEq(
            manager.balanceOf(users.builder.account, currency1.toId()), 0, "the target swap should go through the pool"
        );
    }

    function test_beforeSwap_ExactOutputSwapEndsTheRoute() public {
        // Arrange
        setRouteVia(hookKey, deepKey);
        uint256 snapshot = vm.snapshotState();
        int128 expected = swap(twinKey, true, 0.01e18, "").amount0();
        vm.revertToState(snapshot);

        // Act
        int128 got = swap(hookKey, true, 0.01e18, "").amount0();
        swap(hookKey, true, AMOUNT_IN, "");

        // Assert
        assertEq(got, expected, "the exact-output swap should pay the pool's input");
        assertEq(
            manager.balanceOf(users.builder.account, currency1.toId()),
            0,
            "the target swap should then go through the pool"
        );
    }

    function test_beforeSwap_AddingLiquidityEndsTheRoute() public {
        // Arrange
        setRouteVia(hookKey, deepKey);

        // Act
        addLiquidity(hookKey, 0.1e18);
        swap(hookKey, true, AMOUNT_IN, "");

        // Assert
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "adding liquidity should mark the pool changed");
        assertEq(
            manager.balanceOf(users.builder.account, currency1.toId()), 0, "the target swap should go through the pool"
        );
    }

    function test_beforeSwap_RemovingLiquidityEndsTheRoute() public {
        // Arrange
        setRouteVia(hookKey, deepKey);

        // Act
        addLiquidity(hookKey, -0.1e18);
        swap(hookKey, true, AMOUNT_IN, "");

        // Assert
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "removing liquidity should mark the pool changed");
        assertEq(
            manager.balanceOf(users.builder.account, currency1.toId()), 0, "the target swap should go through the pool"
        );
    }

    function test_beforeSwap_IgnoresRouteFromEarlierBlock() public {
        // Arrange
        uint256 baseline = quote(twinKey);
        setRouteVia(hookKey, deepKey);
        vm.roll(block.number + 1);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        assertEq(got, baseline, "swapper should get the pool's output");
        assertEq(hook.getRoute(hookKey).poolState, POOL_UNCHANGED, "a stale route is left untouched");
    }
}
