// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IUniswapV3Hops } from "@interfaces/IUniswapV3Hops.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hop, Route, HOP_UNWRAP_OUT, POOL_CHANGED } from "@types/Route.sol";
import { MockERC20 } from "solmate/src/test/utils/mocks/MockERC20.sol";

// Libraries
import { Constants } from "@test/utils/Constants.sol";

// Test
import { RerouteHook_Fork_Test } from "../RerouteHookFork.t.sol";

interface IUniswapV3FactoryCreate {
    function createPool(address tokenA, address tokenB, uint24 fee) external returns (address pool);
}

interface IUniswapV3PoolInit {
    function initialize(uint160 sqrtPriceX96) external;
}

contract RerouteHook_v3Routing is RerouteHook_Fork_Test {
    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    function test_v3Routing_WrapsEthIn() public {
        // Arrange
        uint256 amountIn = 10 ether;
        uint256 baseline = quoteHookPool(true, amountIn);
        Hop[] memory hops = new Hop[](1);
        hops[0] = v3Hop(Constants.USDC, 500);
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(true, amountIn), ROUTE_GAS);

        // Act
        vm.recordLogs();
        uint256 got = swapHookPool(true, amountIn);

        // Assert
        assertSplit(baseline, got, manager.balanceOf(users.builder.account, uint160(Constants.USDC)));
        assertHookEmpty();
    }

    function test_v3Routing_UnwrapsWethOut() public {
        // Arrange
        uint256 amountIn = 20_000e6;
        uint256 baseline = quoteHookPool(false, amountIn);
        Hop[] memory hops = new Hop[](1);
        hops[0] = v3Hop(Constants.WETH, 500);
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(false, amountIn), ROUTE_GAS);
        assertTrue(hook.getRoute(hookKey).hops[0].flags & HOP_UNWRAP_OUT != 0, "route should unwrap WETH to ETH");

        // Act
        vm.recordLogs();
        uint256 got = swapHookPool(false, amountIn);

        // Assert
        assertSplit(baseline, got, manager.balanceOf(users.builder.account, uint160(Constants.ETH)));
        assertHookEmpty();
    }

    function test_v3Routing_V4ThenV3() public {
        // Arrange: v4 ETH/USDT 0.3% (hookless, on mainnet), then v3 USDT/USDC 0.01%
        uint256 amountIn = 10 ether;
        uint256 baseline = quoteHookPool(true, amountIn);
        Hop[] memory hops = new Hop[](2);
        hops[0] =
            v4Hop(PoolKey(Currency.wrap(Constants.ETH), Currency.wrap(Constants.USDT), 3000, 60, IHooks(address(0))));
        hops[1] = v3Hop(Constants.USDC, 100);
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(true, amountIn), ROUTE_GAS);

        // Act
        vm.recordLogs();
        uint256 got = swapHookPool(true, amountIn);

        // Assert
        assertSplit(baseline, got, manager.balanceOf(users.builder.account, uint160(Constants.USDC)));
        assertHookEmpty();
    }

    function test_v3Routing_RevertsWhenV3PoolNotDeployed() public {
        // Arrange: there is no 0.0777% fee tier, so no pool at the derived address
        Hop[] memory hops = new Hop[](1);
        hops[0] = v3Hop(Constants.USDC, 777);

        // Act & Assert
        vm.expectRevert(IUniswapV3Hops.V3PoolNotDeployed.selector);
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(true, 1 ether), ROUTE_GAS);
    }

    function test_v3Routing_KeepsWethBeforeAnotherV3Hop() public {
        // Arrange: ETH -> USDT (v4), USDT -> WETH (v3), WETH -> USDC (v3)
        Hop[] memory hops = new Hop[](3);
        hops[0] = v4Hop(_key(Constants.ETH, Constants.USDT, 3000, 60));
        hops[1] = v3Hop(Constants.WETH, 500);
        hops[2] = v3Hop(Constants.USDC, 500);

        // Act
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(true, 1 ether), ROUTE_GAS);

        // Assert
        Route memory route = hook.getRoute(hookKey);
        assertEq(route.hopCount, 3, "three hops should be stored");
        assertEq(route.hops[1].flags & HOP_UNWRAP_OUT, 0, "WETH feeding a v3 hop should stay wrapped");
    }

    function test_v3Routing_KeepsWethBeforeAV4WethPool() public {
        // Arrange: USDC -> WETH (v3), WETH -> ETH (v4 ETH/WETH pool)
        Hop[] memory hops = new Hop[](2);
        hops[0] = v3Hop(Constants.WETH, 500);
        hops[1] = v4Hop(_key(Constants.ETH, Constants.WETH, 500, 10));

        // Act
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(false, 2000e6), ROUTE_GAS);

        // Assert
        assertEq(
            hook.getRoute(hookKey).hops[0].flags & HOP_UNWRAP_OUT, 0, "WETH feeding a WETH pool should stay wrapped"
        );
    }

    function test_v3Routing_UnwrapsWethBeforeAV4EthPool() public {
        // Arrange: ETH -> USDT (v4), USDT -> WETH (v3), ETH -> USDC (v4, native ETH pool)
        Hop[] memory hops = new Hop[](3);
        hops[0] = v4Hop(_key(Constants.ETH, Constants.USDT, 3000, 60));
        hops[1] = v3Hop(Constants.WETH, 500);
        hops[2] = v4Hop(_key(Constants.ETH, Constants.USDC, 500, 10));
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(true, 1 ether), ROUTE_GAS);
        assertTrue(hook.getRoute(hookKey).hops[1].flags & HOP_UNWRAP_OUT != 0, "WETH feeding an ETH pool should unwrap");

        // Act: whether or not the route wins, the swap settles and leaves nothing behind
        swapHookPool(true, 1 ether);

        // Assert
        assertHookEmpty();
    }

    function test_v3Routing_SwapsThroughPoolWhenAV3HopPartiallyFills() public {
        // Arrange: ETH -> MOCK -> USDC through two freshly created v3 pools with no liquidity. The 1% tier's wide tick
        // spacing keeps the swap to the price limit cheap enough to finish inside the route's gas budget.
        MockERC20 mock = new MockERC20("Mock", "MOCK", 18);
        _createEmptyV3Pool(Constants.WETH, address(mock));
        _createEmptyV3Pool(address(mock), Constants.USDC);
        Hop[] memory hops = new Hop[](2);
        hops[0] = v3Hop(address(mock), 10_000);
        hops[1] = v3Hop(Constants.USDC, 10_000);
        uint256 baseline = quoteHookPool(true, 1 ether);
        hook.setRoute(hookKey, hops, users.builder.account, targetSwap(true, 1 ether), ROUTE_GAS);

        // Act
        uint256 got = swapHookPool(true, 1 ether);

        // Assert
        assertEq(got, baseline, "swapper should get the pool's output");
        assertEq(manager.balanceOf(users.builder.account, uint160(Constants.USDC)), 0, "beneficiary should get nothing");
        assertEq(hook.getRoute(hookKey).poolState, POOL_CHANGED, "the pool traded, so it is marked changed");
        assertHookEmpty();
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    function _key(address c0, address c1, uint24 fee, int24 tickSpacing) internal pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, tickSpacing, IHooks(address(0)));
    }

    function _createEmptyV3Pool(address tokenA, address tokenB) internal {
        address pool = IUniswapV3FactoryCreate(Constants.UNISWAP_V3_FACTORY).createPool(tokenA, tokenB, 10_000);
        IUniswapV3PoolInit(pool).initialize(uint160(1 << 96));
    }
}
