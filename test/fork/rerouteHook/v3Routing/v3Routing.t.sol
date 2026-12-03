// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IRerouteHook } from "@interfaces/IRerouteHook.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hop } from "@types/Route.sol";

// Libraries
import { Constants } from "@test/utils/Constants.sol";

// Mocks
import { MockV3Pool } from "@mocks/MockV3Pool.sol";

// Test
import { RerouteHook_Fork_Test } from "../RerouteHookFork.t.sol";

contract RerouteHook_v3Routing is RerouteHook_Fork_Test {
    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_v3Routing_WrapsEthIn() public {
        // Arrange
        uint256 amountIn = 10 ether;
        uint256 baseline = quoteHookPool(true, amountIn);
        Hop[] memory hops = new Hop[](1);
        hops[0] = v3Hop(Constants.UNISWAP_V3_USDC_WETH_005);
        hook.setRoute(hookKey, true, hops, users.builder.account);

        // Act
        vm.recordLogs();
        uint256 got = swapHookPool(true, amountIn);

        // Assert
        assertSplit(baseline, got, IERC20(Constants.USDC).balanceOf(users.builder.account));
        assertHookEmpty();
    }

    function test_v3Routing_UnwrapsWethOut() public {
        // Arrange
        uint256 amountIn = 20_000e6;
        uint256 baseline = quoteHookPool(false, amountIn);
        uint256 builderBefore = users.builder.account.balance;
        Hop[] memory hops = new Hop[](1);
        hops[0] = v3Hop(Constants.UNISWAP_V3_USDC_WETH_005);
        hook.setRoute(hookKey, false, hops, users.builder.account);
        assertTrue(hook.getRoute(hookKey, false).hops[0].unwrapOut, "route should unwrap WETH to ETH");

        // Act
        vm.recordLogs();
        uint256 got = swapHookPool(false, amountIn);

        // Assert
        assertSplit(baseline, got, users.builder.account.balance - builderBefore);
        assertHookEmpty();
    }

    function test_v3Routing_V4ThenV3() public {
        // Arrange: v4 ETH/USDT 0.3% (hookless, on mainnet), then v3 USDT/USDC 0.01%
        uint256 amountIn = 10 ether;
        uint256 baseline = quoteHookPool(true, amountIn);
        Hop[] memory hops = new Hop[](2);
        hops[0] =
            v4Hop(PoolKey(Currency.wrap(Constants.ETH), Currency.wrap(Constants.USDT), 3000, 60, IHooks(address(0))));
        hops[1] = v3Hop(Constants.UNISWAP_V3_USDC_USDT_001);
        hook.setRoute(hookKey, true, hops, users.builder.account);

        // Act
        vm.recordLogs();
        uint256 got = swapHookPool(true, amountIn);

        // Assert
        assertSplit(baseline, got, IERC20(Constants.USDC).balanceOf(users.builder.account));
        assertHookEmpty();
    }

    function test_v3Routing_RevertsWhenPoolNotFromV3Factory() public {
        // Arrange
        Hop[] memory hops = new Hop[](1);
        hops[0] = v3Hop(address(new MockV3Pool(Constants.USDC, Constants.WETH)));

        // Act & Assert
        vm.expectRevert(IRerouteHook.NotV3FactoryPool.selector);
        hook.setRoute(hookKey, true, hops, users.builder.account);
    }
}
