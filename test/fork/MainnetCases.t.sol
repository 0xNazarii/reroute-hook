// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {IV4Quoter} from "@uniswap/v4-periphery/src/interfaces/IV4Quoter.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";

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

    function quoteExactInput(bytes memory path, uint256 amountIn)
        external
        returns (uint256 amountOut, uint160[] memory, uint32[] memory, uint256);
}

/// @notice Re-checks the README's mainnet cases. Each test forks Ethereum mainnet at the state right
/// before the swap's transaction (every earlier transaction in its block replayed), then:
///   1. quotes the pool the swap actually used and checks it reproduces the actual fill, which shows
///      the fork matches what the swap saw;
///   2. quotes the better route and checks it pays more.
/// Needs an archive RPC in ETH_RPC_URL; skipped without one.
///   forge test --match-path test/fork/MainnetCases.t.sol -vv
contract MainnetCasesTest is Test {
    IV4Quoter constant V4_QUOTER = IV4Quoter(0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203);
    IQuoterV2 constant V3_QUOTER = IQuoterV2(0x61fFE014bA17989E743c5F6cB21bF9697530B21e);

    address constant ETH = address(0);
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address constant APE = 0x4d224452801ACEd8B2F0aebE155379bb5D594381;

    uint24 constant DYNAMIC_FEE = 0x800000;

    function setUp() public {
        if (bytes(vm.envOr("ETH_RPC_URL", string(""))).length == 0) vm.skip(true);
    }

    function _forkBefore(bytes32 txHash) internal {
        vm.createSelectFork(vm.envString("ETH_RPC_URL"), txHash);
    }

    function _key(address c0, address c1, uint24 fee, int24 tickSpacing, address hooks)
        internal
        pure
        returns (PoolKey memory)
    {
        return PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, tickSpacing, IHooks(hooks));
    }

    function _v4(PoolKey memory key, address tokenIn, uint256 amountIn) internal returns (uint256 out) {
        (out,) = V4_QUOTER.quoteExactInputSingle(
            IV4Quoter.QuoteExactSingleParams({
                poolKey: key,
                zeroForOne: Currency.unwrap(key.currency0) == tokenIn,
                exactAmount: uint128(amountIn),
                hookData: ""
            })
        );
    }

    function _v3(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn) internal returns (uint256 out) {
        (out,,,) = V3_QUOTER.quoteExactInputSingle(
            IQuoterV2.QuoteExactInputSingleParams({
                tokenIn: tokenIn, tokenOut: tokenOut, amountIn: amountIn, fee: fee, sqrtPriceLimitX96: 0
            })
        );
    }

    function _v3Hop(address a, uint24 feeAB, address b, uint24 feeBC, address c, uint256 amountIn)
        internal
        returns (uint256 out)
    {
        (out,,,) = V3_QUOTER.quoteExactInput(abi.encodePacked(a, feeAB, b, feeBC, c), amountIn);
    }

    function _report(string memory name, uint256 actualOut, uint256 betterOut) internal pure {
        assertGt(betterOut, actualOut, "better route should pay more");
        console2.log(name);
        console2.log("  actual out:", actualOut);
        console2.log("  better out:", betterOut);
        console2.log("  gain (bps x100):", (betterOut - actualOut) * 1_000_000 / actualOut);
    }

    /// wstETH -> WBTC through v4 0.25%; the v4 0.23% pool pays ~2% more.
    function test_case1_wstEthToWbtc_v4() public {
        _forkBefore(0x0f617771c83943f0c2757cc8c2b31fa330e34b57d89ee7121b695ddc2650dfa2);
        uint256 amountIn = 26758836769801138176;
        uint256 actualOut = 98008298;

        assertEq(_v4(_key(WBTC, WSTETH, 2500, 50, address(0)), WSTETH, amountIn), actualOut, "fork reproduces fill");
        _report("wstETH -> WBTC", actualOut, _v4(_key(WBTC, WSTETH, 2300, 23, address(0)), WSTETH, amountIn));
    }

    /// APE -> ETH through v4 1.8%; the v4 ~1% pool pays ~1.1% more.
    function test_case2_apeToEth_v4() public {
        _forkBefore(0xc749a5a2fc158f3f49e88c3a38f99572628fc32742667d99e8b1006679a08fd6);
        uint256 amountIn = 1233398238000000000000000;
        uint256 actualOut = 42259931077218149631;

        assertEq(_v4(_key(ETH, APE, 18000, 180, address(0)), APE, amountIn), actualOut, "fork reproduces fill");
        _report("APE -> ETH", actualOut, _v4(_key(ETH, APE, 10006, 100, address(0)), APE, amountIn));
    }

    /// USDT -> ETH through v4 0.3%; v3 USDT -> USDC 0.01% -> WETH 0.3% pays ~2.4% more.
    function test_case3_usdtToEth_v3Hop() public {
        _forkBefore(0x2e15ddfd1603c9d644eabeb1546aba2e0c5854afe939a55a1a8563e3907fca32);
        uint256 amountIn = 50845458174;
        uint256 actualOut = 33715214061793121012;

        assertEq(_v4(_key(ETH, USDT, 3000, 60, address(0)), USDT, amountIn), actualOut, "fork reproduces fill");
        _report("USDT -> ETH", actualOut, _v3Hop(USDT, 100, USDC, 3000, WETH, amountIn));
    }

    /// Sandwiched USDT -> USDC in two legs (v4 0.0007% pool and a dynamic-fee hooked pool). Routing
    /// the combined amount through v3 USDC/USDT 0.01% once pays more than both legs together.
    function test_case4_sandwichedUsdtToUsdc_v3() public {
        _forkBefore(0xa573732e202a5b6b54c33a21bdf8202c19600fc8845c608637ef7e10c30fe43d);
        uint256 leg1In = 51500000000;
        uint256 leg1Out = 51183887675;
        uint256 leg2In = 137000000000;
        uint256 leg2Out = 136157544895;

        assertEq(_v4(_key(USDC, USDT, 7, 1, address(0)), USDT, leg1In), leg1Out, "fork reproduces leg 1");
        assertEq(
            _v4(_key(USDC, USDT, DYNAMIC_FEE, 1, 0x0000113dCf4ADd69999Fad8F20F2b63F979bfcC0), USDT, leg2In),
            leg2Out,
            "fork reproduces leg 2"
        );
        _report("USDT -> USDC (sandwiched, both legs)", leg1Out + leg2Out, _v3(USDT, 100, USDC, leg1In + leg2In));
    }

    /// ETH -> USDC through v4 0.05%; v3 WETH -> USDT 0.05% -> USDC 0.01% pays ~0.9% more.
    function test_case5_ethToUsdc_v3Hop() public {
        _forkBefore(0x5e2ce06545efe62a265362ba2b57436f6ca97b84d33bfdad76f81d5dd5f5a516);
        uint256 amountIn = 44623744362377345741;
        uint256 actualOut = 64230058184;

        assertEq(_v4(_key(ETH, USDC, 500, 10, address(0)), ETH, amountIn), actualOut, "fork reproduces fill");
        _report("ETH -> USDC", actualOut, _v3Hop(WETH, 500, USDT, 100, USDC, amountIn));
    }
}
