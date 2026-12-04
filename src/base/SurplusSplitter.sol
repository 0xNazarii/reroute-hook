// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Contracts
import { BaseHook } from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { ISurplusSplitter } from "@interfaces/ISurplusSplitter.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";
import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";

// Libraries
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

/// @title Surplus Splitter
/// @notice Splits what a rerouted swap gets above the pool's quote: the setter's share to the route's beneficiary (as
///         PoolManager ERC-6909 claims on the output currency), the LP share donated to the pool's in-range LPs, the
/// rest to the swapper
abstract contract SurplusSplitter is BaseHook, ISurplusSplitter {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using StateLibrary for IPoolManager;

    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @dev Basis points denominator
    uint256 internal constant BPS = 10_000;

    /*//////////////////////////////////////////////////////////////
                               IMMUTABLES
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc ISurplusSplitter
    uint256 public immutable override SETTER_SHARE_BPS;

    /// @inheritdoc ISurplusSplitter
    uint256 public immutable override LP_SHARE_BPS;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(uint256 _setterShareBps, uint256 _lpShareBps) {
        if (_setterShareBps + _lpShareBps > BPS) revert InvalidShare();
        SETTER_SHARE_BPS = _setterShareBps;
        LP_SHARE_BPS = _lpShareBps;
    }

    /*//////////////////////////////////////////////////////////////
                                INTERNAL
    //////////////////////////////////////////////////////////////*/

    /// @dev Pays the setter's and the LPs' shares of the surplus out of the route's output; returns the swapper's part.
    ///      The LP share is donated to the pool's in-range liquidity; with none in range it goes to the swapper, since
    ///      a donation would revert.
    function _payShares(
        PoolKey calldata key,
        bool zeroForOne,
        uint256 amountIn,
        uint256 baselineOut,
        uint256 routeOut,
        address beneficiary
    )
        internal
        returns (uint256 swapperOut)
    {
        (uint256 setterOut, uint256 lpOut) = _shares(key, routeOut - baselineOut);
        swapperOut = routeOut - setterOut - lpOut;
        // The setter's share is credited as PoolManager ERC-6909 claims: cheaper than a token transfer, and it cannot
        // fail because of the recipient
        if (setterOut > 0) {
            poolManager.mint(beneficiary, (zeroForOne ? key.currency1 : key.currency0).toId(), setterOut);
        }
        if (lpOut > 0) {
            if (zeroForOne) poolManager.donate(key, 0, lpOut, "");
            else poolManager.donate(key, lpOut, 0, "");
        }
        emit Rerouted(key.toId(), zeroForOne, amountIn, baselineOut, routeOut, swapperOut, setterOut, lpOut);
    }

    /// @dev Splits the surplus into the setter's and the LPs' parts
    function _shares(PoolKey calldata key, uint256 surplus) internal view returns (uint256 setterOut, uint256 lpOut) {
        setterOut = surplus * SETTER_SHARE_BPS / BPS;
        if (poolManager.getLiquidity(key.toId()) > 0) lpOut = surplus * LP_SHARE_BPS / BPS;
    }
}
