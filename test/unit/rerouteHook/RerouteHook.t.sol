// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Contracts
import { RerouteHook } from "../../../src/RerouteHook.sol";

// Interfaces
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { ModifyLiquidityParams, SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hop } from "@types/Route.sol";

// Test
import { Base_Test } from "@test/Base.t.sol";

/// @notice Local setup: four pools on the same pair. Only v4 routes can be tested locally; v3 routes are covered on a
///         mainnet fork.
abstract contract RerouteHook_Test is Base_Test {
    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @dev Exact input used by the swaps under test; small enough for every pool to fill it in full
    int256 internal constant AMOUNT_IN = -0.01e18;

    /*//////////////////////////////////////////////////////////////
                               VARIABLES
    //////////////////////////////////////////////////////////////*/

    /// @dev The hook under test, v4 routing only (no v3 factory or WETH locally)
    RerouteHook internal hook;

    /// @dev Pool with the hook, shallow liquidity
    PoolKey internal hookKey;

    /// @dev Identical pool without the hook: the baseline the swapper must never fall below
    PoolKey internal twinKey;

    /// @dev Hookless pool with much deeper liquidity: a better route
    PoolKey internal deepKey;

    /// @dev Hookless pool that is worse than the hook pool
    PoolKey internal thinKey;

    /*//////////////////////////////////////////////////////////////
                                 SETUP
    //////////////////////////////////////////////////////////////*/

    function setUp() public virtual override {
        // Setup Base Test
        super.setUp();
        // Deploy the PoolManager, routers and two tokens
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        // Deploy the hook at an address carrying its permission flags
        address flags = hookAddress(0x4444);
        deployCodeTo(
            "RerouteHook.sol:RerouteHook",
            abi.encode(
                manager,
                SETTER_SHARE_BPS,
                LP_SHARE_BPS,
                IUniswapV3Factory(address(0)),
                address(0),
                MAX_ROUTE_GAS,
                FALLBACK_GAS
            ),
            flags
        );
        hook = RerouteHook(payable(flags));
        // Create the pools
        (hookKey,) = initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
        (twinKey,) = initPool(currency0, currency1, IHooks(address(0)), 3000, SQRT_PRICE_1_1);
        (deepKey,) = initPool(currency0, currency1, IHooks(address(0)), 500, SQRT_PRICE_1_1);
        (thinKey,) = initPool(currency0, currency1, IHooks(address(0)), 10_000, SQRT_PRICE_1_1);
        addLiquidity(hookKey, 1e18);
        addLiquidity(twinKey, 1e18);
        addLiquidity(deepKey, 100e18);
        addLiquidity(thinKey, 0.5e18);
        // Label the contracts
        vm.label({ account: address(hook), newLabel: "RerouteHook" });
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    /// @dev Add liquidity over -600..600, aligned with every tick spacing used here (10, 60, 200)
    function addLiquidity(PoolKey memory key, int256 liquidity) internal {
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams({ tickLower: -600, tickUpper: 600, liquidityDelta: liquidity, salt: 0 }), ""
        );
    }

    /// @dev The token1 the swapper received
    function out(BalanceDelta delta) internal pure returns (uint256) {
        return uint256(int256(delta.amount1()));
    }

    /// @dev A single v4 hop through `key`
    function v4Hops(PoolKey memory key) internal pure returns (Hop[] memory hops) {
        hops = new Hop[](1);
        hops[0] = Hop({ v4Key: key, isV3: false, v3TokenOut: address(0), v3Fee: 0 });
    }

    /// @dev The exact-input swap `swap(key, zeroForOne, amountSpecified, "")` makes, as a route target
    function target(bool zeroForOne, int256 amountSpecified) internal pure returns (SwapParams memory) {
        return SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: amountSpecified,
            sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
        });
    }

    /// @dev Sets `key`'s route through `via` for the AMOUNT_IN token0 -> token1 swap
    function setRouteVia(PoolKey memory key, PoolKey memory via) internal {
        hook.setRoute(key, v4Hops(via), users.builder.account, target(true, AMOUNT_IN), ROUTE_GAS);
    }

    /// @dev What `key` would pay for AMOUNT_IN token0 right now, without changing state
    function quote(PoolKey memory key) internal returns (uint256 amountOut) {
        uint256 snapshot = vm.snapshotState();
        amountOut = out(swap(key, true, AMOUNT_IN, ""));
        vm.revertToState(snapshot);
    }
}
