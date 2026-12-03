// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {RerouteHook} from "../src/RerouteHook.sol";

contract RerouteHookTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    RerouteHook hook;
    PoolKey hookKey; // pool with the hook, shallow liquidity
    PoolKey twinKey; // identical pool without the hook: the baseline the swapper must never fall below
    PoolKey deepKey; // hookless pool with much deeper liquidity: the better route
    PoolKey thinKey; // hookless pool that is worse than the hook pool
    address beneficiary = makeAddr("builder");
    uint256 constant SHARE_BPS = 5_000;
    int256 constant AMOUNT_IN = -0.1e18;

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        address flags =
            address(uint160(Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG) ^ (0x4444 << 144));
        deployCodeTo("RerouteHook.sol:RerouteHook", abi.encode(manager, SHARE_BPS), flags);
        hook = RerouteHook(flags);

        (hookKey,) = initPool(currency0, currency1, IHooks(address(hook)), 3000, SQRT_PRICE_1_1);
        (twinKey,) = initPool(currency0, currency1, IHooks(address(0)), 3000, SQRT_PRICE_1_1);
        (deepKey,) = initPool(currency0, currency1, IHooks(address(0)), 500, SQRT_PRICE_1_1);
        (thinKey,) = initPool(currency0, currency1, IHooks(address(0)), 10_000, SQRT_PRICE_1_1);
        _addLiquidity(hookKey, 1e18);
        _addLiquidity(twinKey, 1e18);
        _addLiquidity(deepKey, 100e18);
        _addLiquidity(thinKey, 0.5e18);
    }

    function _addLiquidity(PoolKey memory key, int256 liquidity) internal {
        modifyLiquidityRouter.modifyLiquidity(
            // -600..600 is aligned with the tick spacing of every fee tier used here (10, 60, 200)
            key,
            ModifyLiquidityParams({tickLower: -600, tickUpper: 600, liquidityDelta: liquidity, salt: 0}),
            ""
        );
    }

    function _out(BalanceDelta d) internal pure returns (uint256) {
        return uint256(int256(d.amount1()));
    }

    function _hops(PoolKey memory k) internal pure returns (PoolKey[] memory hops) {
        hops = new PoolKey[](1);
        hops[0] = k;
    }

    /// what `key` would pay for AMOUNT_IN right now, without changing state
    function _quote(PoolKey memory key) internal returns (uint256 out) {
        uint256 snap = vm.snapshotState();
        out = _out(swap(key, true, AMOUNT_IN, ""));
        vm.revertToState(snap);
    }

    function test_noRoute_swapsLikeTheTwinPool() public {
        uint256 expected = _quote(twinKey);
        uint256 got = _out(swap(hookKey, true, AMOUNT_IN, ""));
        assertEq(got, expected);
    }

    function test_betterRoute_swapperGetsBaselinePlusShare() public {
        uint256 baseline = _quote(twinKey);
        uint256 routeOut = _quote(deepKey);
        assertGt(routeOut, baseline, "setup: deep pool should be better");
        (uint160 priceBefore,,,) = manager.getSlot0(hookKey.toId());

        hook.setRoute(hookKey, true, _hops(deepKey), beneficiary);
        uint256 got = _out(swap(hookKey, true, AMOUNT_IN, ""));

        uint256 setterOut = (routeOut - baseline) * SHARE_BPS / 10_000;
        assertEq(got, routeOut - setterOut, "swapper gets route output minus setter share");
        assertEq(currency1.balanceOf(beneficiary), setterOut, "beneficiary gets its share");
        assertGt(got, baseline, "swapper beats the baseline");
        (uint160 priceAfter,,,) = manager.getSlot0(hookKey.toId());
        assertEq(priceAfter, priceBefore, "hook pool did not trade");
        assertEq(currency0.balanceOf(address(hook)) + currency1.balanceOf(address(hook)), 0, "hook keeps nothing");
    }

    function test_worseRoute_fallsBackToPool() public {
        uint256 baseline = _quote(twinKey);
        assertLt(_quote(thinKey), baseline, "setup: thin pool should be worse");

        hook.setRoute(hookKey, true, _hops(thinKey), beneficiary);
        uint256 got = _out(swap(hookKey, true, AMOUNT_IN, ""));

        assertEq(got, baseline);
        assertEq(currency1.balanceOf(beneficiary), 0);
    }

    function test_routeFromPreviousBlock_isIgnored() public {
        uint256 baseline = _quote(twinKey);
        hook.setRoute(hookKey, true, _hops(deepKey), beneficiary);
        vm.roll(block.number + 1);
        assertEq(_out(swap(hookKey, true, AMOUNT_IN, "")), baseline);
    }

    function test_otherDirection_isNotRerouted() public {
        hook.setRoute(hookKey, true, _hops(deepKey), beneficiary);
        uint256 snap = vm.snapshotState();
        uint256 twin = uint256(int256(swap(twinKey, false, AMOUNT_IN, "").amount0()));
        vm.revertToState(snap);
        assertEq(uint256(int256(swap(hookKey, false, AMOUNT_IN, "").amount0())), twin);
    }

    function test_exactOutput_passesThrough() public {
        hook.setRoute(hookKey, true, _hops(deepKey), beneficiary);
        uint256 snap = vm.snapshotState();
        int128 twinIn = swap(twinKey, true, 0.05e18, "").amount0();
        vm.revertToState(snap);
        assertEq(swap(hookKey, true, 0.05e18, "").amount0(), twinIn);
        assertEq(currency1.balanceOf(beneficiary), 0);
    }

    function test_setRoute_rejectsHookedPool() public {
        vm.expectRevert(RerouteHook.HookedPoolNotAllowed.selector);
        hook.setRoute(hookKey, true, _hops(hookKey), beneficiary);
    }

    function test_setRoute_rejectsRouteThatDoesNotConnect() public {
        PoolKey[] memory hops = new PoolKey[](2);
        hops[0] = deepKey; // token0 -> token1
        hops[1] = deepKey; // token1 -> token0: ends on the wrong token
        vm.expectRevert(RerouteHook.RouteDoesNotConnect.selector);
        hook.setRoute(hookKey, true, hops, beneficiary);
    }

    function test_executeRoute_onlySelf() public {
        vm.expectRevert(RerouteHook.NotSelf.selector);
        hook.executeRoute(hookKey, true, 1, 0);
    }
}
