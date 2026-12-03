// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// Interfaces
import { IRouteErrors } from "@interfaces/IRouteErrors.sol";
import { IUniswapV3Factory } from "@interfaces/util/IUniswapV3Factory.sol";

/// @notice Interface for routing through Uniswap v3 pools from inside a v4 hook
interface IUniswapV3Hops is IRouteErrors {
    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when a v3 hop names a pool the v3 factory has not deployed
    error V3PoolNotDeployed();

    /// @notice Emitted when the v3 swap callback comes from anything but the pool being swapped
    error UnexpectedCallback();

    /// @notice Emitted when ether arrives from anything but the PoolManager or WETH
    error UnexpectedEth();

    /*//////////////////////////////////////////////////////////////
                                GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @notice The Uniswap v3 factory that v3 hops must come from
    function V3_FACTORY() external view returns (IUniswapV3Factory);

    /// @notice Wrapped ether, the token v3 pools use for ETH
    function WETH() external view returns (address);
}
