// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IRerouteHook } from "@interfaces/IRerouteHook.sol";

// Types
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hop, Route } from "@types/Route.sol";

// Test
import { RerouteHook_Test } from "../RerouteHook.t.sol";

contract RerouteHook_setRoute is RerouteHook_Test {
    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_setRoute_RevertsWhenNoHops() public {
        // Act & Assert
        vm.expectRevert(IRerouteHook.TooManyHops.selector);
        hook.setRoute(hookKey, true, new Hop[](0), users.builder.account);
    }

    function test_setRoute_RevertsWhenMoreThanMaxHops() public {
        // Arrange
        Hop[] memory hops = new Hop[](4);
        for (uint256 i = 0; i < 4; i++) {
            hops[i] = Hop({ v4Key: deepKey, isV3: false, v3TokenOut: address(0), v3Fee: 0 });
        }

        // Act & Assert
        vm.expectRevert(IRerouteHook.TooManyHops.selector);
        hook.setRoute(hookKey, true, hops, users.builder.account);
    }

    function test_setRoute_RevertsWhenV4HopHasHook() public {
        // Act & Assert
        vm.expectRevert(IRerouteHook.HookedPoolNotAllowed.selector);
        hook.setRoute(hookKey, true, v4Hops(hookKey), users.builder.account);
    }

    function test_setRoute_RevertsWhenRouteDoesNotConnect() public {
        // Arrange: token0 -> token1, then token1 -> token0 ends on the wrong token
        Hop[] memory hops = new Hop[](2);
        hops[0] = Hop({ v4Key: deepKey, isV3: false, v3TokenOut: address(0), v3Fee: 0 });
        hops[1] = Hop({ v4Key: deepKey, isV3: false, v3TokenOut: address(0), v3Fee: 0 });

        // Act & Assert
        vm.expectRevert(IRerouteHook.RouteDoesNotConnect.selector);
        hook.setRoute(hookKey, true, hops, users.builder.account);
    }

    function test_setRoute_RevertsWhenV3PoolNotDeployed() public {
        // Arrange: no v3 factory is configured locally, so no v3 pool exists at the derived address
        Hop[] memory hops = new Hop[](1);
        hops[0] = Hop({ v4Key: deepKey, isV3: true, v3TokenOut: Currency.unwrap(currency1), v3Fee: 500 });

        // Act & Assert
        vm.expectRevert(IRerouteHook.V3PoolNotDeployed.selector);
        hook.setRoute(hookKey, true, hops, users.builder.account);
    }

    function test_setRoute_StoresRouteForCurrentBlock() public {
        // Act
        vm.prank(users.alice.account);
        hook.setRoute(hookKey, true, v4Hops(deepKey), users.builder.account);

        // Assert
        Route memory route = hook.getRoute(hookKey, true);
        assertEq(route.blockNumber, block.number, "route should be for this block");
        assertEq(route.beneficiary, users.builder.account, "beneficiary should be stored");
        assertEq(route.hopCount, 1, "one hop should be stored");
        assertEq(route.hops[0].fee, deepKey.fee, "the deep pool should be stored");
        assertEq(hook.getRoute(hookKey, false).blockNumber, 0, "the other direction should be untouched");
    }

    function test_setRoute_ReplacesPreviousRoute() public {
        // Arrange
        hook.setRoute(hookKey, true, v4Hops(thinKey), users.eve.account);

        // Act
        hook.setRoute(hookKey, true, v4Hops(deepKey), users.builder.account);

        // Assert
        Route memory route = hook.getRoute(hookKey, true);
        assertEq(route.beneficiary, users.builder.account, "beneficiary should be replaced");
        assertEq(route.hopCount, 1, "only the new hop should count");
        assertEq(route.hops[0].fee, deepKey.fee, "the new pool should be stored");
    }
}
