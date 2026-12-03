// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Contracts
import { RerouteHook } from "../../../../src/RerouteHook.sol";

// Interfaces
import { ISurplusSplitter } from "@interfaces/ISurplusSplitter.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";

// Test
import { RerouteHook_Test } from "../RerouteHook.t.sol";

contract RerouteHook_constructor is RerouteHook_Test {
    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_constructor_StoresConfig() public {
        // Arrange
        address flags = hookAddress(0x1111);
        address factory = makeAddr("factory");
        address weth = makeAddr("weth");

        // Act
        deployCodeTo("RerouteHook.sol:RerouteHook", abi.encode(manager, 2500, 1500, factory, weth), flags);
        RerouteHook deployed = RerouteHook(payable(flags));

        // Assert
        assertEq(deployed.SETTER_SHARE_BPS(), 2500, "setter share should be stored");
        assertEq(deployed.LP_SHARE_BPS(), 1500, "LP share should be stored");
        assertEq(address(deployed.V3_FACTORY()), factory, "v3 factory should be stored");
        assertEq(deployed.WETH(), weth, "WETH should be stored");
    }

    function test_constructor_RevertsWhenSharesAboveHundredPercent() public {
        // Arrange: run the creation code at a valid hook address, so BaseHook's address check passes
        address flags = hookAddress(0x2222);
        bytes memory args = abi.encode(manager, 6000, 4001, IUniswapV3Factory(address(0)), address(0));
        vm.etch(flags, abi.encodePacked(vm.getCode("RerouteHook.sol:RerouteHook"), args));

        // Act
        (bool success, bytes memory reason) = flags.call("");

        // Assert
        assertFalse(success, "deployment should fail");
        assertEq(bytes4(reason), ISurplusSplitter.InvalidShare.selector, "should revert with InvalidShare");
    }
}
