// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Contracts
import { RerouteHook } from "../../../src/RerouteHook.sol";
import { SwapRouter } from "@test/utils/SwapRouter.sol";

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hop, Route, HOP_V3 } from "@types/Route.sol";

// Libraries
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { console2 } from "@forge-std/console2.sol";
import { Constants } from "@test/utils/Constants.sol";
import { PoolCloner } from "@test/utils/PoolCloner.sol";

// Test
import { Base_Test } from "@test/Base.t.sol";

interface IQuoterV2 {
    struct QuoteExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint24 fee;
        uint160 sqrtPriceLimitX96;
    }

    function quoteExactInputSingle(QuoteExactInputSingleParams memory params)
        external
        returns (uint256 amountOut, uint160, uint32, uint256);
}

/// @notice Replays the README's mainnet cases through a pool with this hook. Each test forks mainnet right before the
///         real swap's transaction (every earlier transaction in its block replayed), then:
///           1. swaps on the original pool and checks it reproduces the real fill;
///           2. clones the original pool into a pool with this hook and checks it gives the same fill with no route;
///           3. has the builder set the better route and swaps again through the hooked clone;
///           4. charges the swapper the hook's extra gas at the transaction's real gas price, converted into the output
///              token, and checks the swapper still comes out ahead.
///         Skipped when ETH_RPC_URL is not set.
contract MainnetCases is Base_Test {
    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    IQuoterV2 internal constant V3_QUOTER = IQuoterV2(Constants.UNISWAP_V3_QUOTER_V2);

    /// @dev Dynamic-fee flag for a v4 pool's fee
    uint24 internal constant DYNAMIC_FEE = 0x800000;

    /// @dev Tick bitmap words copied on each side of the current tick when cloning a pool
    int16 internal constant WORD_RADIUS = 2;

    /*//////////////////////////////////////////////////////////////
                                 TYPES
    //////////////////////////////////////////////////////////////*/

    /// @dev One real swap leg
    struct Leg {
        /// @dev The pool the real swap used
        PoolKey source;
        /// @dev The swap's exact input
        uint256 amountIn;
        /// @dev What the real swap received
        uint256 actualOut;
    }

    /// @dev One real transaction and the route the builder would set
    struct Case {
        string name;
        bytes32 txHash;
        /// @dev The transaction's effective gas price, in wei
        uint256 gasPrice;
        address tokenIn;
        address tokenOut;
        /// @dev Fee tier of the v3 WETH/tokenOut pool used to price gas in the output token (unused for ETH output)
        uint24 gasPricingFee;
        Leg[] legs;
        Hop[] hops;
    }

    /// @dev What a case measured
    struct Result {
        /// @dev Output token per ETH, to price gas in the output token
        uint256 outPerEth;
        /// @dev Total output of the original pools (the real fills)
        uint256 actualOut;
        /// @dev Gas of the swaps on the original pools
        uint256 gasPlain;
        /// @dev Total output through the hooked pools with the route set
        uint256 hookedOut;
        /// @dev Gas of the swaps through the hooked pools
        uint256 gasHooked;
        /// @dev Gas the builder spent on setRoute
        uint256 setRouteGas;
    }

    /*//////////////////////////////////////////////////////////////
                               VARIABLES
    //////////////////////////////////////////////////////////////*/

    RerouteHook internal hook;

    /// @dev Router the swapper uses on both paths
    SwapRouter internal router;

    /*//////////////////////////////////////////////////////////////
                                 SETUP
    //////////////////////////////////////////////////////////////*/

    function setUp() public override {
        // Skip without an RPC, so CI runs the unit tests only
        if (bytes(vm.envOr("ETH_RPC_URL", string(""))).length == 0) vm.skip(true);
        super.setUp();
    }

    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/

    /// @dev wstETH -> WBTC through v4 0.25%; the v4 0.23% pool pays ~2% more
    function test_mainnetCases_WstEthToWbtc() public {
        Case memory c = _case(
            "wstETH -> WBTC",
            0x0f617771c83943f0c2757cc8c2b31fa330e34b57d89ee7121b695ddc2650dfa2,
            58_282_389_244,
            Constants.WSTETH,
            Constants.WBTC,
            500
        );
        c.legs =
            _legs(_key(Constants.WBTC, Constants.WSTETH, 2500, 50, address(0)), 26_758_836_769_801_138_176, 98_008_298);
        c.hops = _hops(_v4Hop(_key(Constants.WBTC, Constants.WSTETH, 2300, 23, address(0))));
        _run(c);
    }

    /// @dev APE -> ETH through v4 1.8%; the v4 ~1% pool pays ~1.1% more
    function test_mainnetCases_ApeToEth() public {
        Case memory c = _case(
            "APE -> ETH",
            0xc749a5a2fc158f3f49e88c3a38f99572628fc32742667d99e8b1006679a08fd6,
            706_553_730,
            Constants.APE,
            Constants.ETH,
            0
        );
        c.legs = _legs(
            _key(Constants.ETH, Constants.APE, 18_000, 180, address(0)),
            1_233_398_238_000_000_000_000_000,
            42_259_931_077_218_149_631
        );
        c.hops = _hops(_v4Hop(_key(Constants.ETH, Constants.APE, 10_006, 100, address(0))));
        _run(c);
    }

    /// @dev USDT -> ETH through v4 0.3%; v3 USDT -> USDC 0.01% -> WETH 0.3%, unwrapped to ETH, pays ~2.4% more
    function test_mainnetCases_UsdtToEth() public {
        Case memory c = _case(
            "USDT -> ETH",
            0x2e15ddfd1603c9d644eabeb1546aba2e0c5854afe939a55a1a8563e3907fca32,
            15_054_300_751,
            Constants.USDT,
            Constants.ETH,
            0
        );
        c.legs = _legs(
            _key(Constants.ETH, Constants.USDT, 3000, 60, address(0)), 50_845_458_174, 33_715_214_061_793_121_012
        );
        c.hops = new Hop[](2);
        c.hops[0] = _v3Hop(Constants.USDC, 100);
        c.hops[1] = _v3Hop(Constants.WETH, 3000);
        _run(c);
    }

    /// @dev Sandwiched USDT -> USDC in two legs, a v4 0.0007% pool then a dynamic-fee pool; both routed through v3
    ///      USDC/USDT 0.01%, one after the other
    function test_mainnetCases_SandwichedUsdtToUsdc() public {
        Case memory c = _case(
            "USDT -> USDC (sandwiched, 2 legs)",
            0xa573732e202a5b6b54c33a21bdf8202c19600fc8845c608637ef7e10c30fe43d,
            306_088_753,
            Constants.USDT,
            Constants.USDC,
            500
        );
        c.legs = new Leg[](2);
        c.legs[0] = Leg(_key(Constants.USDC, Constants.USDT, 7, 1, address(0)), 51_500_000_000, 51_183_887_675);
        c.legs[1] = Leg(
            _key(Constants.USDC, Constants.USDT, DYNAMIC_FEE, 1, 0x0000113dCf4ADd69999Fad8F20F2b63F979bfcC0),
            137_000_000_000,
            136_157_544_895
        );
        c.hops = _hops(_v3Hop(Constants.USDC, 100));
        _run(c);
    }

    /// @dev ETH -> USDC through v4 0.05%; v3 WETH -> USDT 0.05% -> USDC 0.01%, with ETH wrapped, pays ~0.9% more
    function test_mainnetCases_EthToUsdc() public {
        Case memory c = _case(
            "ETH -> USDC",
            0x5e2ce06545efe62a265362ba2b57436f6ca97b84d33bfdad76f81d5dd5f5a516,
            8_669_164_431,
            Constants.ETH,
            Constants.USDC,
            500
        );
        c.legs = _legs(
            _key(Constants.ETH, Constants.USDC, 500, 10, address(0)), 44_623_744_362_377_345_741, 64_230_058_184
        );
        c.hops = new Hop[](2);
        c.hops[0] = _v3Hop(Constants.USDT, 500);
        c.hops[1] = _v3Hop(Constants.USDC, 100);
        _run(c);
    }

    /*//////////////////////////////////////////////////////////////
                                  RUN
    //////////////////////////////////////////////////////////////*/

    function _run(Case memory c) internal {
        Result memory r;
        // Fork right before the real transaction, deploy the hook and a swap router, fund the swapper
        vm.createSelectFork(vm.envString("ETH_RPC_URL"), c.txHash);
        _deploy();
        _fund(c);
        r.outPerEth = _outPerEth(c);

        // 1. The original pools reproduce the real fills
        uint256 snapshot = vm.snapshotState();
        (r.actualOut, r.gasPlain) = _swapLegs(c, _sources(c), true);
        vm.revertToState(snapshot);

        // 2. Clones with this hook give the same fills when no route is set
        PoolKey[] memory hooked = _cloneWithHook(c);
        snapshot = vm.snapshotState();
        _swapLegs(c, hooked, true);
        vm.revertToState(snapshot);

        // 3. The builder sets the route for each hooked pool, then the swapper swaps through them
        r.setRouteGas = _setRoutes(c, hooked);
        (r.hookedOut, r.gasHooked) = _swapLegs(c, hooked, false);

        // 4. The swapper pays the hook's extra gas at the transaction's gas price, in the output token
        uint256 gasCost = _gasCost(c, r, r.gasHooked > r.gasPlain ? r.gasHooked - r.gasPlain : 0);
        _report(c, r, gasCost);
        assertGt(r.hookedOut, r.actualOut + gasCost, "swapper should come out ahead after paying the hook's extra gas");
    }

    /// @dev `gasUsed` at the transaction's gas price, in the output token
    function _gasCost(Case memory c, Result memory r, uint256 gasUsed) internal pure returns (uint256) {
        return gasUsed * c.gasPrice * r.outPerEth / 1 ether;
    }

    /// @dev Swaps every leg in order through `pools`; when `expectActual`, checks each leg reproduces the real fill
    function _swapLegs(
        Case memory c,
        PoolKey[] memory pools,
        bool expectActual
    )
        internal
        returns (uint256 totalOut, uint256 gasUsed)
    {
        _cool(c, pools);
        for (uint256 i = 0; i < c.legs.length; i++) {
            uint256 gasBefore = gasleft();
            uint256 out = _swap(pools[i], c.tokenIn, c.legs[i].amountIn);
            gasUsed += gasBefore - gasleft();
            if (expectActual) assertEq(out, c.legs[i].actualOut, "pool should reproduce the real fill");
            totalOut += out;
        }
    }

    /// @dev Exact-input swap through the test router; returns the output
    function _swap(PoolKey memory key, address tokenIn, uint256 amountIn) internal returns (uint256) {
        bool zeroForOne = Currency.unwrap(key.currency0) == tokenIn;
        BalanceDelta delta = router.swap{ value: tokenIn == Constants.ETH ? amountIn : 0 }(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            })
        );
        return uint256(int256(zeroForOne ? delta.amount1() : delta.amount0()));
    }

    /// @dev The builder sets the case's route on every hooked pool, each for that pool's leg (which makes the hook
    ///      quote the pool); returns the gas it spent
    function _setRoutes(Case memory c, PoolKey[] memory hooked) internal returns (uint256 gasUsed) {
        _cool(c, hooked);
        for (uint256 i = 0; i < hooked.length; i++) {
            bool zeroForOne = Currency.unwrap(hooked[i].currency0) == c.tokenIn;
            vm.prank(users.builder.account);
            uint256 gasBefore = gasleft();
            hook.setRoute(
                hooked[i],
                c.hops,
                users.builder.account,
                SwapParams({
                    zeroForOne: zeroForOne,
                    amountSpecified: -int256(c.legs[i].amountIn),
                    sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                }),
                ROUTE_GAS
            );
            gasUsed += gasBefore - gasleft();
        }
    }

    /*//////////////////////////////////////////////////////////////
                                 SETUP
    //////////////////////////////////////////////////////////////*/

    function _deploy() internal {
        manager = IPoolManager(Constants.UNISWAP_V4_POOL_MANAGER);
        router = new SwapRouter(manager);
        address flags = hookAddress(0x6666);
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
    }

    function _fund(Case memory c) internal {
        uint256 total;
        for (uint256 i = 0; i < c.legs.length; i++) {
            total += c.legs[i].amountIn;
        }
        if (c.tokenIn == Constants.ETH) {
            vm.deal(address(this), total * 2);
        } else {
            deal(c.tokenIn, address(this), total * 2);
            // approve(router, max); low-level so USDT's missing return value is fine
            (bool success,) =
                c.tokenIn.call(abi.encodeWithSignature("approve(address,uint256)", address(router), type(uint256).max));
            assertTrue(success, "approve should succeed");
        }
    }

    /// @dev Copies each leg's pool into a pool with the same currencies, fee and tick spacing but this hook
    function _cloneWithHook(Case memory c) internal returns (PoolKey[] memory hooked) {
        hooked = new PoolKey[](c.legs.length);
        for (uint256 i = 0; i < c.legs.length; i++) {
            PoolKey memory source = c.legs[i].source;
            hooked[i] =
                PoolKey(source.currency0, source.currency1, source.fee, source.tickSpacing, IHooks(address(hook)));
            PoolCloner.clone(manager, source, hooked[i], WORD_RADIUS);
        }
    }

    /// @dev How much output token one ETH buys, from the v3 WETH pool (1:1 for ETH output)
    function _outPerEth(Case memory c) internal returns (uint256 out) {
        if (c.tokenOut == Constants.ETH) return 1 ether;
        (out,,,) = V3_QUOTER.quoteExactInputSingle(
            IQuoterV2.QuoteExactInputSingleParams({
                tokenIn: Constants.WETH,
                tokenOut: c.tokenOut,
                amountIn: 1 ether,
                fee: c.gasPricingFee,
                sqrtPriceLimitX96: 0
            })
        );
    }

    /// @dev Marks the contracts both paths touch as cold, so each measurement starts like a fresh transaction
    function _cool(Case memory c, PoolKey[] memory pools) internal {
        vm.cool(address(manager));
        vm.cool(address(router));
        vm.cool(address(hook));
        vm.cool(c.tokenIn);
        vm.cool(c.tokenOut);
        vm.cool(Constants.WETH);
        vm.cool(Constants.USDC);
        vm.cool(Constants.USDT);
        // v3 pools on the route, if one is set on these pools
        Route memory route = hook.getRoute(pools[0]);
        for (uint256 i = 0; i < route.hopCount; i++) {
            if (route.hops[i].flags & HOP_V3 != 0) vm.cool(route.hops[i].a);
        }
    }

    /*//////////////////////////////////////////////////////////////
                                REPORT
    //////////////////////////////////////////////////////////////*/

    function _report(Case memory c, Result memory r, uint256 gasCost) internal pure {
        uint256 net = r.hookedOut - r.actualOut - gasCost;
        console2.log(c.name);
        console2.log("  real swap got:                ", r.actualOut);
        console2.log("  through the hook got:         ", r.hookedOut);
        console2.log("  gain:                         ", r.hookedOut - r.actualOut);
        console2.log("  hook's extra gas:             ", r.gasHooked - r.gasPlain);
        console2.log("  extra gas cost, output token: ", gasCost);
        console2.log("  net gain after gas:           ", net);
        console2.log("  net gain (hundredths of a bp):", net * 1_000_000 / r.actualOut);
        console2.log("  builder setRoute gas:         ", r.setRouteGas);
        console2.log("  builder setRoute cost, output:", _gasCost(c, r, r.setRouteGas));
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    function _case(
        string memory name,
        bytes32 txHash,
        uint256 gasPrice,
        address tokenIn,
        address tokenOut,
        uint24 gasPricingFee
    )
        internal
        pure
        returns (Case memory c)
    {
        c.name = name;
        c.txHash = txHash;
        c.gasPrice = gasPrice;
        c.tokenIn = tokenIn;
        c.tokenOut = tokenOut;
        c.gasPricingFee = gasPricingFee;
    }

    function _legs(
        PoolKey memory source,
        uint256 amountIn,
        uint256 actualOut
    )
        internal
        pure
        returns (Leg[] memory legs)
    {
        legs = new Leg[](1);
        legs[0] = Leg(source, amountIn, actualOut);
    }

    function _hops(Hop memory hop) internal pure returns (Hop[] memory h) {
        h = new Hop[](1);
        h[0] = hop;
    }

    function _sources(Case memory c) internal pure returns (PoolKey[] memory pools) {
        pools = new PoolKey[](c.legs.length);
        for (uint256 i = 0; i < c.legs.length; i++) {
            pools[i] = c.legs[i].source;
        }
    }

    function _key(
        address currency0,
        address currency1,
        uint24 fee,
        int24 tickSpacing,
        address hooks
    )
        internal
        pure
        returns (PoolKey memory)
    {
        return PoolKey(Currency.wrap(currency0), Currency.wrap(currency1), fee, tickSpacing, IHooks(hooks));
    }

    function _v4Hop(PoolKey memory key) internal pure returns (Hop memory hop) {
        hop.v4Key = key;
    }

    function _v3Hop(address tokenOut, uint24 fee) internal pure returns (Hop memory hop) {
        hop.isV3 = true;
        hop.v3TokenOut = tokenOut;
        hop.v3Fee = fee;
    }
}
