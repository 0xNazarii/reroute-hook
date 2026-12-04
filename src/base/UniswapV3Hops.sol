// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Contracts
import { BaseHook } from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

// Interfaces
import { IUniswapV3Hops } from "@interfaces/IUniswapV3Hops.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";
import { IUniswapV3Pool } from "@interfaces/util/IUniswapV3Pool.sol";
import { IUniswapV3SwapCallback } from "@interfaces/util/IUniswapV3SwapCallback.sol";
import { IWETH9 } from "@interfaces/util/IWETH9.sol";

// Types
import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { Hop, StoredHop, HOP_V3, HOP_ZERO_FOR_ONE, HOP_UNWRAP_OUT } from "@types/Route.sol";

// Libraries
import { TickMath } from "@uniswap/v4-core/src/libraries/TickMath.sol";
import { SafeCast } from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import { HopLib } from "@libraries/HopLib.sol";
import { V3PoolAddress } from "@libraries/V3PoolAddress.sol";

/// @title Uniswap V3 Hops
/// @notice Routes part of a v4 swap through Uniswap v3 pools. A v3 hop takes its input out of the PoolManager, swaps on
///         v3, and settles its output back in, so from the outside it looks like a v4 hop.
/// @dev v3 works in WETH: native ETH is wrapped going into a v3 hop and unwrapped coming out when the next step needs
///      native ETH. A v3 pool is never taken from the caller; its address is derived from the factory, so the hook only
///      hands tokens to, and accepts callbacks from, pools the factory deployed.
abstract contract UniswapV3Hops is BaseHook, IUniswapV3SwapCallback, IUniswapV3Hops {
    using CurrencyLibrary for Currency;
    using SafeCast for uint256;
    using HopLib for StoredHop;

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @dev Native ETH as a v4 currency
    Currency internal constant NATIVE = Currency.wrap(address(0));

    /// @dev Transient slot holding the v3 pool allowed to call `uniswapV3SwapCallback`
    bytes32 internal constant EXPECTED_V3_POOL_SLOT = keccak256("RerouteHook.expectedV3Pool");

    /*//////////////////////////////////////////////////////////////
                               IMMUTABLES
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IUniswapV3Hops
    IUniswapV3Factory public immutable override V3_FACTORY;

    /// @inheritdoc IUniswapV3Hops
    address public immutable override WETH;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    /// @dev A deployment without v3 routing passes the zero address for the factory and WETH
    constructor(IUniswapV3Factory _v3Factory, address _weth) {
        V3_FACTORY = _v3Factory;
        WETH = _weth;
    }

    /*//////////////////////////////////////////////////////////////
                                RECEIVE
    //////////////////////////////////////////////////////////////*/

    /// @notice Native ETH arrives from the PoolManager (taking ETH into a v3 hop) and from WETH (unwrapping)
    receive() external payable {
        if (msg.sender != address(poolManager) && msg.sender != WETH) revert UnexpectedEth();
    }

    /*//////////////////////////////////////////////////////////////
                              V3 CALLBACK
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IUniswapV3SwapCallback
    function uniswapV3SwapCallback(int256 _amount0Delta, int256 _amount1Delta, bytes calldata _data) external {
        // Only the v3 pool the hook is swapping on right now
        if (msg.sender != _expectedPool()) revert UnexpectedCallback();
        // Pay the pool the input it is owed
        address tokenIn = abi.decode(_data, (address));
        uint256 owed = uint256(_amount0Delta > 0 ? _amount0Delta : _amount1Delta);
        Currency.wrap(tokenIn).transfer(msg.sender, owed);
    }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL - ROUTE
    //////////////////////////////////////////////////////////////*/

    /// @dev Checks hop `i` as a v3 hop (its pool is derived from the factory and must be deployed) and packs it;
    ///      wraps native ETH input and decides whether WETH output needs unwrapping
    function _packV3(
        Hop[] calldata hops,
        uint256 i,
        Currency currencyIn,
        Currency target
    )
        internal
        view
        returns (StoredHop memory hop, Currency currencyOut)
    {
        address tokenIn = currencyIn.isAddressZero() ? WETH : Currency.unwrap(currencyIn);
        address tokenOut = hops[i].v3TokenOut;
        if (tokenOut == tokenIn) revert RouteDoesNotConnect();
        address pool = V3PoolAddress.compute(address(V3_FACTORY), tokenIn, tokenOut, hops[i].v3Fee);
        if (pool.code.length == 0) revert V3PoolNotDeployed();

        bool unwrapOut = tokenOut == WETH && _nextNeedsNative(hops, i, target);
        hop.a = pool;
        hop.b = tokenOut;
        hop.flags = HOP_V3 | (tokenIn < tokenOut ? HOP_ZERO_FOR_ONE : 0) | (unwrapOut ? HOP_UNWRAP_OUT : 0);
        currencyOut = unwrapOut ? NATIVE : Currency.wrap(tokenOut);
    }

    /// @dev Whether the step after hop `i` takes native ETH rather than WETH
    function _nextNeedsNative(Hop[] calldata hops, uint256 i, Currency target) internal view returns (bool) {
        if (i + 1 == hops.length) return target.isAddressZero();
        Hop calldata next = hops[i + 1];
        // v3 takes WETH
        if (next.isV3) return false;
        Currency c0 = next.v4Key.currency0;
        Currency c1 = next.v4Key.currency1;
        if (Currency.unwrap(c0) == WETH || Currency.unwrap(c1) == WETH) return false;
        return c0.isAddressZero() || c1.isAddressZero();
    }

    /*//////////////////////////////////////////////////////////////
                            INTERNAL - SWAP
    //////////////////////////////////////////////////////////////*/

    /// @dev Swaps `amountIn` of `currencyIn` through a v3 hop: takes the input out of the PoolManager (as a debt),
    ///      swaps on v3, and settles the output back in (as a credit)
    function _swapV3(
        StoredHop memory hop,
        Currency currencyIn,
        uint256 amountIn
    )
        internal
        returns (Currency currencyOut, uint256 amountOut)
    {
        bool wrapIn = currencyIn.isAddressZero();
        address tokenIn = wrapIn ? WETH : Currency.unwrap(currencyIn);
        bool zeroForOne = hop.v3ZeroForOne();

        // Input: PoolManager -> this hook
        poolManager.take(currencyIn, address(this), amountIn);
        if (wrapIn) IWETH9(WETH).deposit{ value: amountIn }();

        // Swap, allowing only this pool to call back
        _setExpectedPool(hop.a);
        (int256 amount0, int256 amount1) = IUniswapV3Pool(hop.a)
            .swap(
                address(this),
                zeroForOne,
                amountIn.toInt256(),
                zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1,
                abi.encode(tokenIn)
            );
        _setExpectedPool(address(0));

        // v3 amounts are from the pool's side: positive = paid into the pool
        (int256 paid, int256 got) = zeroForOne ? (amount0, -amount1) : (amount1, -amount0);
        if (uint256(paid) != amountIn) revert PartialFill();
        amountOut = uint256(got);

        // Output: this hook -> PoolManager. Carry on with what the PoolManager credited, which is less than what was
        // sent for a token that takes a fee on transfer
        if (hop.unwrapsOut()) {
            IWETH9(WETH).withdraw(amountOut);
            currencyOut = NATIVE;
            amountOut = poolManager.settle{ value: amountOut }();
        } else {
            currencyOut = Currency.wrap(hop.b);
            poolManager.sync(currencyOut);
            currencyOut.transfer(address(poolManager), amountOut);
            amountOut = poolManager.settle();
        }
    }

    /*//////////////////////////////////////////////////////////////
                         INTERNAL - TRANSIENT
    //////////////////////////////////////////////////////////////*/

    /// @dev Sets the v3 pool allowed to call `uniswapV3SwapCallback`
    function _setExpectedPool(address pool) internal {
        bytes32 slot = EXPECTED_V3_POOL_SLOT;
        assembly ("memory-safe") {
            tstore(slot, pool)
        }
    }

    /// @dev The v3 pool allowed to call `uniswapV3SwapCallback`, or the zero address
    function _expectedPool() internal view returns (address pool) {
        bytes32 slot = EXPECTED_V3_POOL_SLOT;
        assembly ("memory-safe") {
            pool := tload(slot)
        }
    }
}
