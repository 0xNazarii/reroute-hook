// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IV4Quoter } from "@uniswap/v4-periphery/src/interfaces/IV4Quoter.sol";
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";

// Libraries
import { console2 } from "@forge-std/console2.sol";
import { Constants } from "@test/utils/Constants.sol";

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

    function quoteExactInput(
        bytes memory path,
        uint256 amountIn
    )
        external
        returns (uint256 amountOut, uint160[] memory, uint32[] memory, uint256);
}

/// @notice Re-checks the README's mainnet cases. Each test forks mainnet at the state right before the swap's
///         transaction (every earlier transaction in its block replayed), checks the pool the swap used reproduces
///         the actual fill, and checks the better route pays more. Skipped when ETH_RPC_URL is not set.
contract MainnetCases is Base_Test {
    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    IV4Quoter internal constant V4_QUOTER = IV4Quoter(Constants.UNISWAP_V4_QUOTER);
    IQuoterV2 internal constant V3_QUOTER = IQuoterV2(Constants.UNISWAP_V3_QUOTER_V2);

    /// @dev Dynamic-fee flag for a v4 pool's fee
    uint24 internal constant DYNAMIC_FEE = 0x800000;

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
        // Arrange
        forkBefore(0x0f617771c83943f0c2757cc8c2b31fa330e34b57d89ee7121b695ddc2650dfa2);
        uint256 amountIn = 26_758_836_769_801_138_176;
        uint256 actualOut = 98_008_298;

        // Act & Assert
        assertEq(
            quoteV4(poolKeyOf(Constants.WBTC, Constants.WSTETH, 2500, 50, address(0)), Constants.WSTETH, amountIn),
            actualOut,
            "fork should reproduce the fill"
        );
        assertBetter(
            actualOut,
            quoteV4(poolKeyOf(Constants.WBTC, Constants.WSTETH, 2300, 23, address(0)), Constants.WSTETH, amountIn)
        );
    }

    /// @dev APE -> ETH through v4 1.8%; the v4 ~1% pool pays ~1.1% more
    function test_mainnetCases_ApeToEth() public {
        // Arrange
        forkBefore(0xc749a5a2fc158f3f49e88c3a38f99572628fc32742667d99e8b1006679a08fd6);
        uint256 amountIn = 1_233_398_238_000_000_000_000_000;
        uint256 actualOut = 42_259_931_077_218_149_631;

        // Act & Assert
        assertEq(
            quoteV4(poolKeyOf(Constants.ETH, Constants.APE, 18_000, 180, address(0)), Constants.APE, amountIn),
            actualOut,
            "fork should reproduce the fill"
        );
        assertBetter(
            actualOut,
            quoteV4(poolKeyOf(Constants.ETH, Constants.APE, 10_006, 100, address(0)), Constants.APE, amountIn)
        );
    }

    /// @dev USDT -> ETH through v4 0.3%; v3 USDT -> USDC 0.01% -> WETH 0.3% pays ~2.4% more
    function test_mainnetCases_UsdtToEth() public {
        // Arrange
        forkBefore(0x2e15ddfd1603c9d644eabeb1546aba2e0c5854afe939a55a1a8563e3907fca32);
        uint256 amountIn = 50_845_458_174;
        uint256 actualOut = 33_715_214_061_793_121_012;

        // Act & Assert
        assertEq(
            quoteV4(poolKeyOf(Constants.ETH, Constants.USDT, 3000, 60, address(0)), Constants.USDT, amountIn),
            actualOut,
            "fork should reproduce the fill"
        );
        assertBetter(actualOut, quoteV3Hop(Constants.USDT, 100, Constants.USDC, 3000, Constants.WETH, amountIn));
    }

    /// @dev Sandwiched USDT -> USDC in two legs (v4 0.0007% and a dynamic-fee hooked pool); the combined amount
    ///      through v3 USDC/USDT 0.01% once pays more than both legs together
    function test_mainnetCases_SandwichedUsdtToUsdc() public {
        // Arrange
        forkBefore(0xa573732e202a5b6b54c33a21bdf8202c19600fc8845c608637ef7e10c30fe43d);
        uint256 leg1In = 51_500_000_000;
        uint256 leg1Out = 51_183_887_675;
        uint256 leg2In = 137_000_000_000;
        uint256 leg2Out = 136_157_544_895;
        address hookedPoolHook = 0x0000113dCf4ADd69999Fad8F20F2b63F979bfcC0;

        // Act & Assert
        assertEq(
            quoteV4(poolKeyOf(Constants.USDC, Constants.USDT, 7, 1, address(0)), Constants.USDT, leg1In),
            leg1Out,
            "fork should reproduce leg 1"
        );
        assertEq(
            quoteV4(poolKeyOf(Constants.USDC, Constants.USDT, DYNAMIC_FEE, 1, hookedPoolHook), Constants.USDT, leg2In),
            leg2Out,
            "fork should reproduce leg 2"
        );
        assertBetter(leg1Out + leg2Out, quoteV3(Constants.USDT, 100, Constants.USDC, leg1In + leg2In));
    }

    /// @dev ETH -> USDC through v4 0.05%; v3 WETH -> USDT 0.05% -> USDC 0.01% pays ~0.9% more
    function test_mainnetCases_EthToUsdc() public {
        // Arrange
        forkBefore(0x5e2ce06545efe62a265362ba2b57436f6ca97b84d33bfdad76f81d5dd5f5a516);
        uint256 amountIn = 44_623_744_362_377_345_741;
        uint256 actualOut = 64_230_058_184;

        // Act & Assert
        assertEq(
            quoteV4(poolKeyOf(Constants.ETH, Constants.USDC, 500, 10, address(0)), Constants.ETH, amountIn),
            actualOut,
            "fork should reproduce the fill"
        );
        assertBetter(actualOut, quoteV3Hop(Constants.WETH, 500, Constants.USDT, 100, Constants.USDC, amountIn));
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    /// @dev Fork at the state right before `txHash`, with every earlier transaction in its block replayed
    function forkBefore(bytes32 txHash) internal {
        vm.createSelectFork(vm.envString("ETH_RPC_URL"), txHash);
    }

    function poolKeyOf(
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

    function quoteV4(PoolKey memory poolKey, address tokenIn, uint256 amountIn) internal returns (uint256 amountOut) {
        (amountOut,) = V4_QUOTER.quoteExactInputSingle(
            IV4Quoter.QuoteExactSingleParams({
                poolKey: poolKey,
                zeroForOne: Currency.unwrap(poolKey.currency0) == tokenIn,
                exactAmount: uint128(amountIn),
                hookData: ""
            })
        );
    }

    function quoteV3(address tokenIn, uint24 fee, address tokenOut, uint256 amountIn) internal returns (uint256 out) {
        (out,,,) = V3_QUOTER.quoteExactInputSingle(
            IQuoterV2.QuoteExactInputSingleParams({
                tokenIn: tokenIn, tokenOut: tokenOut, amountIn: amountIn, fee: fee, sqrtPriceLimitX96: 0
            })
        );
    }

    function quoteV3Hop(
        address tokenA,
        uint24 feeAB,
        address tokenB,
        uint24 feeBC,
        address tokenC,
        uint256 amountIn
    )
        internal
        returns (uint256 out)
    {
        (out,,,) = V3_QUOTER.quoteExactInput(abi.encodePacked(tokenA, feeAB, tokenB, feeBC, tokenC), amountIn);
    }

    /// @dev The better route pays more; logs the gain
    function assertBetter(uint256 actualOut, uint256 betterOut) internal pure {
        assertGt(betterOut, actualOut, "better route should pay more");
        console2.log("  actual out:", actualOut);
        console2.log("  better out:", betterOut);
        console2.log("  gain (hundredths of a bp):", (betterOut - actualOut) * 1_000_000 / actualOut);
    }
}
