// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Errors raised while building or running a route, shared by the hook and its parts
interface IRouteErrors {
    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when a route has no hops or more than the maximum
    error TooManyHops();

    /// @notice Emitted when a route goes through a v4 pool that has a hook
    error HookedPoolNotAllowed();

    /// @notice Emitted when a route's hops do not lead from the swap's input to its output
    error RouteDoesNotConnect();

    /// @notice Emitted when a hop does not consume its full input
    error PartialFill();
}
