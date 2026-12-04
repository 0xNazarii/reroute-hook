// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Contracts
import { RerouteHook } from "../../../../src/RerouteHook.sol";

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { ISurplusSplitter } from "@interfaces/ISurplusSplitter.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";

// Libraries
import { Hooks } from "@uniswap/v4-core/src/libraries/Hooks.sol";
import { HookMiner } from "@uniswap/v4-periphery/src/utils/HookMiner.sol";

// Test
import { RerouteHook_Test } from "../RerouteHook.t.sol";

contract RerouteHook_constructor is RerouteHook_Test {
    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @dev The permission flags the hook's address has to carry
    uint160 internal constant FLAGS = Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        | Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_constructor_StoresConfig() public {
        // Arrange: mine a CREATE2 salt that puts the hook at an address carrying its flags
        IUniswapV3Factory factory = IUniswapV3Factory(makeAddr("factory"));
        address weth = makeAddr("weth");
        (address expected, bytes32 salt) = _mine(manager, 2500, 1500, factory, weth, 1_000_000, 250_000);

        // Act
        RerouteHook deployed = new RerouteHook{ salt: salt }(manager, 2500, 1500, factory, weth, 1_000_000, 250_000);

        // Assert
        assertEq(address(deployed), expected, "hook should be at the mined address");
        assertEq(deployed.SETTER_SHARE_BPS(), 2500, "setter share should be stored");
        assertEq(deployed.LP_SHARE_BPS(), 1500, "LP share should be stored");
        assertEq(address(deployed.V3_FACTORY()), address(factory), "v3 factory should be stored");
        assertEq(deployed.WETH(), weth, "WETH should be stored");
        assertEq(address(deployed.poolManager()), address(manager), "PoolManager should be stored");
        assertEq(deployed.MAX_ROUTE_GAS(), 1_000_000, "max route gas should be stored");
        assertEq(deployed.FALLBACK_GAS(), 250_000, "fallback gas should be stored");
    }

    function test_constructor_RevertsWhenSharesAboveHundredPercent() public {
        // Arrange: a valid hook address, so BaseHook's address check passes and the share check is reached
        IUniswapV3Factory factory = IUniswapV3Factory(address(0));
        (, bytes32 salt) = _mine(manager, 6000, 4001, factory, address(0), 1_000_000, 250_000);

        // Act & Assert
        vm.expectRevert(ISurplusSplitter.InvalidShare.selector);
        new RerouteHook{ salt: salt }(manager, 6000, 4001, factory, address(0), 1_000_000, 250_000);
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    /// @dev A salt that makes this test contract deploy the hook at an address carrying its flags
    function _mine(
        IPoolManager poolManager,
        uint256 setterShareBps,
        uint256 lpShareBps,
        IUniswapV3Factory factory,
        address weth,
        uint256 maxRouteGas,
        uint256 fallbackGas
    )
        internal
        view
        returns (address, bytes32)
    {
        bytes memory args = abi.encode(poolManager, setterShareBps, lpShareBps, factory, weth, maxRouteGas, fallbackGas);
        return HookMiner.find(address(this), FLAGS, type(RerouteHook).creationCode, args);
    }
}
