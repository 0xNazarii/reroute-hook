// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Contracts
import { RerouteHook } from "../../../src/RerouteHook.sol";
import { PoolSwapTest } from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import { PoolModifyLiquidityTest } from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";
import { ISurplusSplitter } from "@interfaces/ISurplusSplitter.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hop } from "@types/Route.sol";

// Libraries
import { Vm } from "@forge-std/Vm.sol";
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { Constants } from "@test/utils/Constants.sol";

// Test
import { Fork_Test } from "@test/fork/Fork.t.sol";

interface IUniswapV3PoolState {
    function slot0() external view returns (uint160 sqrtPriceX96, int24, uint16, uint16, uint16, uint8, bool);
}

/// @notice Mainnet setup: a fresh ETH/USDC v4 pool with the hook and thin liquidity, priced like the v3 WETH/USDC
///         0.05% pool. Routes through real mainnet v3 and v4 pools should beat it.
abstract contract RerouteHook_Fork_Test is Fork_Test {
    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @dev The block to fork from
    uint256 internal constant FORK_BLOCK = 26_552_000;

    /*//////////////////////////////////////////////////////////////
                               VARIABLES
    //////////////////////////////////////////////////////////////*/

    /// @dev The hook under test, with v3 routing
    RerouteHook internal hook;

    /// @dev ETH/USDC 0.3% with the hook
    PoolKey internal hookKey;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor() Fork_Test(FORK_BLOCK, "mainnet") { }

    /*//////////////////////////////////////////////////////////////
                                 SETUP
    //////////////////////////////////////////////////////////////*/

    function setUp() public virtual override {
        // Setup Fork Test
        super.setUp();
        // Use the mainnet PoolManager with fresh test routers
        manager = IPoolManager(Constants.UNISWAP_V4_POOL_MANAGER);
        swapRouter = new PoolSwapTest(manager);
        modifyLiquidityRouter = new PoolModifyLiquidityTest(manager);
        // Deploy the hook at an address carrying its permission flags
        address flags = hookAddress(0x5555);
        deployCodeTo(
            "RerouteHook.sol:RerouteHook",
            abi.encode(
                manager,
                SETTER_SHARE_BPS,
                LP_SHARE_BPS,
                IUniswapV3Factory(Constants.UNISWAP_V3_FACTORY),
                Constants.WETH,
                MAX_ROUTE_GAS,
                FALLBACK_GAS
            ),
            flags
        );
        hook = RerouteHook(payable(flags));
        // Start the hook pool at the v3 WETH/USDC price (v3 orders USDC/WETH, v4 orders ETH/USDC)
        (uint160 v3SqrtPrice,,,,,,) = IUniswapV3PoolState(Constants.UNISWAP_V3_USDC_WETH_005).slot0();
        uint160 sqrtPrice = uint160((uint256(1) << 192) / v3SqrtPrice);
        hookKey = PoolKey(Currency.wrap(Constants.ETH), Currency.wrap(Constants.USDC), 3000, 60, IHooks(flags));
        manager.initialize(hookKey, sqrtPrice);
        // Fund this test contract, which swaps and provides liquidity through the routers
        deal(Constants.USDC, address(this), 10_000_000e6);
        vm.deal(address(this), 10_000 ether);
        IERC20(Constants.USDC).approve(address(swapRouter), type(uint256).max);
        IERC20(Constants.USDC).approve(address(modifyLiquidityRouter), type(uint256).max);
        // Liquidity around the price: deep enough (~70 ETH) that the test swaps fill in full, so the routes can be set,
        // yet much thinner and pricier (0.3%) than the mainnet v3 pools the routes use
        int24 tick = TickMath.getTickAtSqrtPrice(sqrtPrice) / 60 * 60;
        modifyLiquidityRouter.modifyLiquidity{ value: 100 ether }(
            hookKey,
            ModifyLiquidityParams({ tickLower: tick - 600, tickUpper: tick + 600, liquidityDelta: 1e17, salt: 0 }),
            ""
        );
        // Label the contracts
        vm.label({ account: flags, newLabel: "RerouteHook" });
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    /// @dev Exact-input swap on the hook pool; returns the output
    function swapHookPool(bool zeroForOne, uint256 amountIn) internal returns (uint256) {
        int128 delta = zeroForOne
            ? swap(hookKey, true, -int256(amountIn), "").amount1()
            : swap(hookKey, false, -int256(amountIn), "").amount0();
        return uint256(int256(delta));
    }

    /// @dev What the hook pool would pay right now, without changing state
    function quoteHookPool(bool zeroForOne, uint256 amountIn) internal returns (uint256 amountOut) {
        uint256 snapshot = vm.snapshotState();
        amountOut = swapHookPool(zeroForOne, amountIn);
        vm.revertToState(snapshot);
    }

    /// @dev The swap `swapHookPool(zeroForOne, amountIn)` makes, as a route target
    function targetSwap(bool zeroForOne, uint256 amountIn) internal pure returns (SwapParams memory) {
        return SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: -int256(amountIn),
            sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
        });
    }

    /// @dev A v3 hop to `tokenOut` through the `fee` tier pool
    function v3Hop(address tokenOut, uint24 fee) internal pure returns (Hop memory hop) {
        hop.isV3 = true;
        hop.v3TokenOut = tokenOut;
        hop.v3Fee = fee;
    }

    /// @dev A v4 hop through `key`
    function v4Hop(PoolKey memory key) internal pure returns (Hop memory hop) {
        hop.v4Key = key;
    }

    /// @dev Checks the last swap's `Rerouted` event: the swapper beat the pool, the setter got its share (`setterPaid`
    ///      is what the beneficiary received), the LPs were donated theirs, and the swapper got the rest. Call
    ///      `vm.recordLogs()` before the swap.
    function assertSplit(uint256 baseline, uint256 swapperOut, uint256 setterPaid) internal {
        (, uint256 baselineOut, uint256 routeOut, uint256 loggedSwapperOut, uint256 setterOut, uint256 lpOut) =
            reroutedEvent();
        assertEq(baselineOut, baseline, "baseline should match the pool's quote");
        assertEq(loggedSwapperOut, swapperOut, "logged swapper output should match what the swapper got");
        assertGt(swapperOut, baseline, "swapper should beat the pool");
        assertEq(setterPaid, setterOut, "beneficiary should hold the setter share as claims");
        uint256 surplus = routeOut - baselineOut;
        assertEq(setterOut, surplus * SETTER_SHARE_BPS / 10_000, "setter share should be its cut of the surplus");
        assertEq(lpOut, surplus * LP_SHARE_BPS / 10_000, "LP share should be its cut of the surplus");
        assertEq(swapperOut, routeOut - setterOut - lpOut, "swapper should get the rest");
    }

    /// @dev Decodes the `Rerouted` event from the recorded logs
    function reroutedEvent()
        internal
        returns (
            uint256 amountIn,
            uint256 baselineOut,
            uint256 routeOut,
            uint256 swapperOut,
            uint256 setterOut,
            uint256 lpOut
        )
    {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == ISurplusSplitter.Rerouted.selector) {
                (, amountIn, baselineOut, routeOut, swapperOut, setterOut, lpOut) =
                    abi.decode(logs[i].data, (bool, uint256, uint256, uint256, uint256, uint256, uint256));
                return (amountIn, baselineOut, routeOut, swapperOut, setterOut, lpOut);
            }
        }
        assertTrue(false, "Rerouted event should be emitted");
    }

    /// @dev Nothing is left behind in the hook
    function assertHookEmpty() internal view {
        assertEq(address(hook).balance, 0, "no ETH should be left in the hook");
        assertEq(IERC20(Constants.WETH).balanceOf(address(hook)), 0, "no WETH should be left in the hook");
        assertEq(IERC20(Constants.USDC).balanceOf(address(hook)), 0, "no USDC should be left in the hook");
        assertEq(IERC20(Constants.USDT).balanceOf(address(hook)), 0, "no USDT should be left in the hook");
    }
}
