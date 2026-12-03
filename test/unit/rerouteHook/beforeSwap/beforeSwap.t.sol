// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IPoolQuoter } from "@interfaces/IPoolQuoter.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { ModifyLiquidityParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { POOL_UNCHANGED, POOL_CHANGED } from "@types/Route.sol";

// Libraries
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { FullMath } from "@uniswap/v4-core/src/libraries/FullMath.sol";
import { FixedPoint128 } from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";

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
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        uint256 setterOut = (routeOut - baseline) * SETTER_SHARE_BPS / 10_000;
        uint256 lpOut = (routeOut - baseline) * LP_SHARE_BPS / 10_000;
        assertEq(got, routeOut - setterOut - lpOut, "swapper should get the route output minus both shares");
        assertGt(got, baseline, "swapper should beat the pool");
        assertEq(currency1.balanceOf(users.builder.account), setterOut, "beneficiary should get the setter share");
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
        // Arrange: a hook pool whose only liquidity sits above the price, out of range for this swap
        (PoolKey memory emptyKey,) = initPool(currency0, currency1, IHooks(address(hook)), 500, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            emptyKey, ModifyLiquidityParams({ tickLower: 600, tickUpper: 1200, liquidityDelta: 1e18, salt: 0 }), ""
        );
        assertEq(manager.getLiquidity(emptyKey.toId()), 0, "setup: no liquidity in range");
        uint256 snapshot = vm.snapshotState();
        uint256 baseline = out(swap(emptyKey, true, AMOUNT_IN, ""));
        vm.revertToState(snapshot);
        uint256 routeOut = quote(deepKey);
        setRouteVia(emptyKey, deepKey);

        // Act
        uint256 got = out(swap(emptyKey, true, AMOUNT_IN, ""));

        // Assert
        uint256 setterOut = (routeOut - baseline) * SETTER_SHARE_BPS / 10_000;
        assertEq(got, routeOut - setterOut, "swapper should also get the LP share");
        assertEq(currency1.balanceOf(users.builder.account), setterOut, "beneficiary should get the setter share");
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
        assertEq(currency1.balanceOf(users.builder.account), 0, "beneficiary should get nothing");
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "the pool traded, so it is marked changed");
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
        assertEq(currency1.balanceOf(users.builder.account), 0, "the target swap should go through the pool");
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
        assertEq(currency1.balanceOf(users.builder.account), 0, "the target swap should then go through the pool");
    }

    function test_beforeSwap_AddingLiquidityEndsTheRoute() public {
        // Arrange
        setRouteVia(hookKey, deepKey);

        // Act
        addLiquidity(hookKey, 0.1e18);
        swap(hookKey, true, AMOUNT_IN, "");

        // Assert
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "adding liquidity should mark the pool changed");
        assertEq(currency1.balanceOf(users.builder.account), 0, "the target swap should go through the pool");
    }

    function test_beforeSwap_RemovingLiquidityEndsTheRoute() public {
        // Arrange
        setRouteVia(hookKey, deepKey);

        // Act
        addLiquidity(hookKey, -0.1e18);
        swap(hookKey, true, AMOUNT_IN, "");

        // Assert
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "removing liquidity should mark the pool changed");
        assertEq(currency1.balanceOf(users.builder.account), 0, "the target swap should go through the pool");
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
