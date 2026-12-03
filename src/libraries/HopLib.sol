// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Interfaces
import { IHooks } from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import { IRouteErrors } from "@interfaces/IRouteErrors.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency } from "@uniswap/v4-core/src/types/Currency.sol";
import { StoredHop, HOP_V3, HOP_ZERO_FOR_ONE, HOP_UNWRAP_OUT } from "@types/Route.sol";

/// @title HopLib
/// @notice Packs and reads route hops (see `StoredHop`)
library HopLib {
    /// @notice Checks a v4 hop (no hook, which also excludes the hooked pool itself, and it connects to `currencyIn`)
    ///         and packs it
    function packV4(
        PoolKey calldata key,
        Currency currencyIn
    )
        internal
        pure
        returns (StoredHop memory hop, Currency currencyOut)
    {
        if (address(key.hooks) != address(0)) revert IRouteErrors.HookedPoolNotAllowed();
        if (key.currency0 == currencyIn) currencyOut = key.currency1;
        else if (key.currency1 == currencyIn) currencyOut = key.currency0;
        else revert IRouteErrors.RouteDoesNotConnect();
        hop.a = Currency.unwrap(key.currency0);
        hop.b = Currency.unwrap(key.currency1);
        hop.fee = key.fee;
        hop.tickSpacing = key.tickSpacing;
    }

    /// @notice A v4 hop's pool key; v4 hops never have a hook
    function v4Key(StoredHop memory hop) internal pure returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(hop.a),
            currency1: Currency.wrap(hop.b),
            fee: hop.fee,
            tickSpacing: hop.tickSpacing,
            hooks: IHooks(address(0))
        });
    }

    /// @notice Whether the hop is a Uniswap v3 pool
    function isV3(StoredHop memory hop) internal pure returns (bool) {
        return hop.flags & HOP_V3 != 0;
    }

    /// @notice Whether a v3 hop swaps token0 for token1
    function v3ZeroForOne(StoredHop memory hop) internal pure returns (bool) {
        return hop.flags & HOP_ZERO_FOR_ONE != 0;
    }

    /// @notice Whether a v3 hop's WETH output is unwrapped to native ETH
    function unwrapsOut(StoredHop memory hop) internal pure returns (bool) {
        return hop.flags & HOP_UNWRAP_OUT != 0;
    }
}
