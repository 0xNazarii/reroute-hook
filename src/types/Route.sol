// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @dev One hop of a route as given to `setRoute`: a v4 pool, or a v3 pool when `v3Pool` is set
struct Hop {
    /// @dev The v4 pool to swap through, ignored for a v3 hop; must have no hook
    PoolKey v4Key;
    /// @dev The v3 pool to swap through, or the zero address for a v4 hop; must come from the v3 factory
    address v3Pool;
}

/// @dev One hop of a route as stored, with what execution needs resolved when the route is set
struct StoredHop {
    /// @dev The v4 pool to swap through, ignored for a v3 hop
    PoolKey v4Key;
    /// @dev The v3 pool to swap through, or the zero address for a v4 hop
    address v3Pool;
    /// @dev The v3 pool's token0
    address v3Token0;
    /// @dev The v3 pool's token1
    address v3Token1;
    /// @dev True when a v3 hop outputs WETH but the next step needs native ETH
    bool unwrapOut;
}

/// @dev A route for one pool and swap direction, valid for a single block
struct Route {
    /// @dev The block the route was set in; it is ignored in any other block
    uint64 blockNumber;
    /// @dev Receives the route setter's share of the surplus
    address beneficiary;
    /// @dev The hops, in swap order
    StoredHop[] hops;
}
