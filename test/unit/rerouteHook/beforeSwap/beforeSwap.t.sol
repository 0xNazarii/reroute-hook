// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Types
import { PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";

// Libraries
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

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

    function test_beforeSwap_SplitsSurplusWhenRouteIsBetter() public {
        // Arrange
        uint256 baseline = quote(twinKey);
        uint256 routeOut = quote(deepKey);
        assertGt(routeOut, baseline, "setup: deep pool should be better");
        (uint160 priceBefore,,,) = manager.getSlot0(hookKey.toId());
        hook.setRoute(hookKey, true, v4Hops(deepKey), users.builder.account);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        uint256 setterOut = (routeOut - baseline) * SHARE_BPS / 10_000;
        assertEq(got, routeOut - setterOut, "swapper should get the route output minus the setter share");
        assertEq(currency1.balanceOf(users.builder.account), setterOut, "beneficiary should get the setter share");
        assertGt(got, baseline, "swapper should beat the pool");
        (uint160 priceAfter,,,) = manager.getSlot0(hookKey.toId());
        assertEq(priceAfter, priceBefore, "hook pool should not trade");
        assertEq(currency0.balanceOf(address(hook)) + currency1.balanceOf(address(hook)), 0, "hook should keep nothing");
    }

    function test_beforeSwap_SwapsThroughPoolWhenRouteIsWorse() public {
        // Arrange
        uint256 baseline = quote(twinKey);
        assertLt(quote(thinKey), baseline, "setup: thin pool should be worse");
        hook.setRoute(hookKey, true, v4Hops(thinKey), users.builder.account);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        assertEq(got, baseline, "swapper should get the pool's output");
        assertEq(currency1.balanceOf(users.builder.account), 0, "beneficiary should get nothing");
    }

    function test_beforeSwap_SwapsThroughPoolInOtherDirection() public {
        // Arrange
        hook.setRoute(hookKey, true, v4Hops(deepKey), users.builder.account);
        uint256 snapshot = vm.snapshotState();
        int128 expected = swap(twinKey, false, AMOUNT_IN, "").amount0();
        vm.revertToState(snapshot);

        // Act
        int128 got = swap(hookKey, false, AMOUNT_IN, "").amount0();

        // Assert
        assertEq(got, expected, "swapper should get the pool's output");
    }

    function test_beforeSwap_SwapsThroughPoolWhenExactOutput() public {
        // Arrange
        hook.setRoute(hookKey, true, v4Hops(deepKey), users.builder.account);
        uint256 snapshot = vm.snapshotState();
        int128 expected = swap(twinKey, true, 0.05e18, "").amount0();
        vm.revertToState(snapshot);

        // Act
        int128 got = swap(hookKey, true, 0.05e18, "").amount0();

        // Assert
        assertEq(got, expected, "swapper should pay the pool's input");
        assertEq(currency1.balanceOf(users.builder.account), 0, "beneficiary should get nothing");
    }

    function test_beforeSwap_IgnoresRouteFromEarlierBlock() public {
        // Arrange
        uint256 baseline = quote(twinKey);
        hook.setRoute(hookKey, true, v4Hops(deepKey), users.builder.account);
        vm.roll(block.number + 1);

        // Act
        uint256 got = out(swap(hookKey, true, AMOUNT_IN, ""));

        // Assert
        assertEq(got, baseline, "swapper should get the pool's output");
    }
}
