// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @dev Maximum hops in a route; `Route.hops` is sized to it
uint256 constant MAX_ROUTE_HOPS = 3;

/// @dev `StoredHop.flags`: the hop is a Uniswap v3 pool
uint8 constant HOP_V3 = 1;

/// @dev `StoredHop.flags`: a v3 hop swaps token0 for token1
uint8 constant HOP_ZERO_FOR_ONE = 2;

/// @dev `StoredHop.flags`: a v3 hop outputs WETH but the next step needs native ETH
uint8 constant HOP_UNWRAP_OUT = 4;

/// @dev One hop of a route as given to `setRoute`
struct Hop {
    /// @dev The v4 pool to swap through; must have no hook. Ignored for a v3 hop.
    PoolKey v4Key;
    /// @dev True for a Uniswap v3 hop
    bool isV3;
    /// @dev A v3 hop's output token (WETH for ETH); the pool is derived from the input token, this and `v3Fee`
    address v3TokenOut;
    /// @dev A v3 hop's fee tier
    uint24 v3Fee;
}

/// @dev One hop of a route as stored, packed into two slots
struct StoredHop {
    /// @dev v4: currency0. v3: the pool.
    address a;
    /// @dev v4: the pool's fee. v3: unused.
    uint24 fee;
    /// @dev v4: the pool's tick spacing. v3: unused.
    int24 tickSpacing;
    /// @dev `HOP_*` flags
    uint8 flags;
    /// @dev v4: currency1. v3: the output token.
    address b;
}

/// @dev A route for one pool and swap direction, valid for a single block
struct Route {
    /// @dev The block the route was set in; it is ignored in any other block
    uint64 blockNumber;
    /// @dev Receives the route setter's share of the surplus
    address beneficiary;
    /// @dev The number of hops used in `hops`
    uint8 hopCount;
    /// @dev The hops, in swap order; only the first `hopCount` are used
    StoredHop[MAX_ROUTE_HOPS] hops;
}
