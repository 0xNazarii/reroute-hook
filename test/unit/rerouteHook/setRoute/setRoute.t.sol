// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IRerouteHook } from "@interfaces/IRerouteHook.sol";
import { IRouteErrors } from "@interfaces/IRouteErrors.sol";
import { IUniswapV3Hops } from "@interfaces/IUniswapV3Hops.sol";

// Types
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hop, Route, POOL_UNCHANGED } from "@types/Route.sol";

// Test
import { RerouteHook_Test } from "../RerouteHook.t.sol";

contract RerouteHook_setRoute is RerouteHook_Test {
    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_setRoute_RevertsWhenNoHops() public {
        // Act & Assert
        vm.expectRevert(IRouteErrors.TooManyHops.selector);
        hook.setRoute(hookKey, new Hop[](0), users.builder.account, target(true, AMOUNT_IN));
    }

    function test_setRoute_RevertsWhenMoreThanMaxHops() public {
        // Arrange
        Hop[] memory hops = new Hop[](4);
        for (uint256 i = 0; i < 4; i++) {
            hops[i] = Hop({ v4Key: deepKey, isV3: false, v3TokenOut: address(0), v3Fee: 0 });
        }

        // Act & Assert
        vm.expectRevert(IRouteErrors.TooManyHops.selector);
        hook.setRoute(hookKey, hops, users.builder.account, target(true, AMOUNT_IN));
    }

    function test_setRoute_RevertsWhenV4HopHasHook() public {
        // Act & Assert
        vm.expectRevert(IRouteErrors.HookedPoolNotAllowed.selector);
        hook.setRoute(hookKey, v4Hops(hookKey), users.builder.account, target(true, AMOUNT_IN));
    }

    function test_setRoute_RevertsWhenV3PoolNotDeployed() public {
        // Arrange: no v3 factory is configured locally, so no v3 pool exists at the derived address
        Hop[] memory hops = new Hop[](1);
        hops[0] = Hop({ v4Key: deepKey, isV3: true, v3TokenOut: Currency.unwrap(currency1), v3Fee: 500 });

        // Act & Assert
        vm.expectRevert(IUniswapV3Hops.V3PoolNotDeployed.selector);
        hook.setRoute(hookKey, hops, users.builder.account, target(true, AMOUNT_IN));
    }

    function test_setRoute_RevertsWhenRouteDoesNotConnect() public {
        // Arrange: token0 -> token1, then token1 -> token0 ends on the wrong token
        Hop[] memory hops = new Hop[](2);
        hops[0] = Hop({ v4Key: deepKey, isV3: false, v3TokenOut: address(0), v3Fee: 0 });
        hops[1] = Hop({ v4Key: deepKey, isV3: false, v3TokenOut: address(0), v3Fee: 0 });

        // Act & Assert
        vm.expectRevert(IRouteErrors.RouteDoesNotConnect.selector);
        hook.setRoute(hookKey, hops, users.builder.account, target(true, AMOUNT_IN));
    }

    function test_setRoute_RevertsWhenTargetIsExactOutput() public {
        // Act & Assert
        vm.expectRevert(IRerouteHook.InvalidTargetSwap.selector);
        hook.setRoute(hookKey, v4Hops(deepKey), users.builder.account, target(true, 0.05e18));
    }

    function test_setRoute_StoresRouteAndQuote() public {
        // Arrange
        uint256 expectedQuote = quote(twinKey);

        // Act
        vm.prank(users.alice.account);
        setRouteVia(hookKey, deepKey);

        // Assert
        Route memory route = hook.getRoute(hookKey);
        assertEq(route.blockNumber, block.number, "route should be for this block");
        assertEq(route.beneficiary, users.builder.account, "beneficiary should be stored");
        assertEq(route.hopCount, 1, "one hop should be stored");
        assertEq(route.hops[0].fee, deepKey.fee, "the deep pool should be stored");
        assertTrue(route.zeroForOne, "target direction should be stored");
        assertEq(route.amountIn, uint256(-AMOUNT_IN), "target amount should be stored");
        assertEq(route.sqrtPriceLimitX96, MIN_PRICE_LIMIT, "target price limit should be stored");
        assertEq(route.baselineOut, expectedQuote, "the pool's quote for the target swap should be stored");
        assertEq(route.poolState, POOL_UNCHANGED, "pool should be marked unchanged");
    }

    function test_setRoute_ReplacesPreviousRoute() public {
        // Arrange
        hook.setRoute(hookKey, v4Hops(thinKey), users.eve.account, target(true, AMOUNT_IN));

        // Act
        setRouteVia(hookKey, deepKey);

        // Assert
        Route memory route = hook.getRoute(hookKey);
        assertEq(route.beneficiary, users.builder.account, "beneficiary should be replaced");
        assertEq(route.hopCount, 1, "only the new hop should count");
        assertEq(route.hops[0].fee, deepKey.fee, "the new pool should be stored");
    }
}
