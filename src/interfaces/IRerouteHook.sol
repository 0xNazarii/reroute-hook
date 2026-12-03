// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId } from "@uniswap/v4-core/src/types/PoolId.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";
import { Hop, Route } from "@types/Route.sol";

/// @notice Interface for the reroute hook
interface IRerouteHook {
    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when a route is set for a pool and direction
    event RouteSet(PoolId indexed poolId, bool zeroForOne, address indexed setter, address beneficiary, uint256 hops);

    /// @notice Emitted when a swap is executed through the route instead of the pool
    /// @dev The setter's share went to the route's beneficiary; the LP share was donated to this pool's in-range LPs
    event Rerouted(
        PoolId indexed poolId,
        bool zeroForOne,
        uint256 amountIn,
        uint256 baselineOut,
        uint256 routeOut,
        uint256 swapperOut,
        uint256 setterOut,
        uint256 lpOut
    );

    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when a route has no hops or more than the maximum
    error TooManyHops();

    /// @notice Emitted when a route goes through a v4 pool that has a hook
    error HookedPoolNotAllowed();

    /// @notice Emitted when a route's hops do not lead from the swap's input to its output
    error RouteDoesNotConnect();

    /// @notice Emitted when a route goes through a v3 pool not deployed by the v3 factory
    error NotV3FactoryPool();

    /// @notice Emitted when a function meant for the hook's own self-calls is called by anyone else
    error NotSelf();

    /// @notice Emitted when a hop does not consume its full input
    error PartialFill();

    /// @notice Emitted when the route does not pay more than the pool
    error NotBetter(uint256 routeOut, uint256 baselineOut);

    /// @notice Carries the pool's quote out of the reverting simulation
    error BaselineQuote(uint256 out);

    /// @notice Emitted if the pool simulation returns instead of reverting with its quote; never expected
    error SimulationDidNotRevert();

    /// @notice Emitted when the setter and LP shares add up to more than 100%
    error InvalidShare();

    /// @notice Emitted when the v3 swap callback comes from anything but the pool being swapped
    error UnexpectedCallback();

    /// @notice Emitted when ether arrives from anything but the PoolManager or WETH
    error UnexpectedEth();

    /*//////////////////////////////////////////////////////////////
                                 ROUTE
    //////////////////////////////////////////////////////////////*/

    /// @notice Set the route used for swaps in `_key`'s `_zeroForOne` direction for the rest of this block
    /// @dev Permissionless: the block builder decides ordering, and the swapper is protected by the baseline
    ///      check, so a bad route only means the swap falls back to the pool
    /// @param _key The pool the route applies to
    /// @param _zeroForOne The swap direction the route applies to
    /// @param _hops The hops, in swap order, each a hookless v4 pool or a v3 factory pool
    /// @param _beneficiary Receives the setter's share of the surplus
    function setRoute(PoolKey calldata _key, bool _zeroForOne, Hop[] calldata _hops, address _beneficiary) external;

    /*//////////////////////////////////////////////////////////////
                               SELF-CALLS
    //////////////////////////////////////////////////////////////*/

    /// @notice Run the stored route for `_amountIn`, reverting unless every hop fills in full and the output beats
    ///         `_minOutExclusive`
    /// @dev Only callable by the hook itself, from inside an unlocked PoolManager
    /// @param _key The pool being swapped
    /// @param _zeroForOne The swap direction
    /// @param _amountIn The exact input of the swap
    /// @param _minOutExclusive The pool's output the route has to beat
    /// @return amountOut The route's output
    function executeRoute(
        PoolKey calldata _key,
        bool _zeroForOne,
        uint256 _amountIn,
        uint256 _minOutExclusive
    )
        external
        returns (uint256 amountOut);

    /// @notice Swap the pool for real and revert with the output in `BaselineQuote`
    /// @dev Only callable by the hook itself, from inside an unlocked PoolManager
    /// @param _key The pool being swapped
    /// @param _params The swap
    function simulateThisPool(PoolKey calldata _key, SwapParams calldata _params) external;

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @notice Get the route stored for a pool and direction
    /// @param _key The pool
    /// @param _zeroForOne The swap direction
    function getRoute(PoolKey calldata _key, bool _zeroForOne) external view returns (Route memory);

    /// @notice Share of the surplus paid to the route setter's beneficiary, in bps
    function SETTER_SHARE_BPS() external view returns (uint256);

    /// @notice Share of the surplus donated to the pool's in-range LPs, in bps
    function LP_SHARE_BPS() external view returns (uint256);

    /// @notice The maximum number of hops in a route
    function MAX_HOPS() external view returns (uint256);
}
