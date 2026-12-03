// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IUniswapV3Hops } from "@interfaces/IUniswapV3Hops.sol";

// Test
import { RerouteHook_Test } from "../RerouteHook.t.sol";

contract RerouteHook_uniswapV3SwapCallback is RerouteHook_Test {
    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_uniswapV3SwapCallback_RevertsOutsideV3Hop() public {
        // Act & Assert
        vm.prank(users.eve.account);
        vm.expectRevert(IUniswapV3Hops.UnexpectedCallback.selector);
        hook.uniswapV3SwapCallback(1, 0, abi.encode(address(0)));
    }

    function test_receive_RevertsOnStrayEth() public {
        // Act & Assert
        vm.prank(users.eve.account);
        vm.expectRevert(IUniswapV3Hops.UnexpectedEth.selector);
        (bool ok,) = address(hook).call{ value: 1 }("");
        ok;
    }
}
