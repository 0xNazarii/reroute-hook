// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IPoolQuoter } from "@interfaces/IPoolQuoter.sol";

// Types
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";

// Test
import { RerouteHook_Test } from "../RerouteHook.t.sol";

contract RerouteHook_selfCalls is RerouteHook_Test {
    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_executeRoute_RevertsWhenNotSelf() public {
        // Act & Assert
        vm.prank(users.eve.account);
        vm.expectRevert(IPoolQuoter.NotSelf.selector);
        hook.executeRoute(hookKey, true, 1, 0, users.builder.account);
    }

    function test_simulateThisPool_RevertsWhenNotSelf() public {
        // Act & Assert
        vm.prank(users.eve.account);
        vm.expectRevert(IPoolQuoter.NotSelf.selector);
        hook.simulateThisPool(hookKey, SwapParams({ zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: 0 }));
    }
}
