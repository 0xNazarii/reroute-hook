// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Dependencies
import { Deployers } from "@uniswap/v4-core/test/utils/Deployers.sol";

// Types
import { Users, UserData } from "./utils/Types.sol";

/// @notice An abstract base test contract that provides common test logic
/// @dev Builds on v4-core's Deployers, which brings forge-std's Test plus PoolManager and router deployment helpers
abstract contract Base_Test is Deployers {
    /*//////////////////////////////////////////////////////////////
                               CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @dev Setter share used across tests: 40% of the surplus
    uint256 internal constant SETTER_SHARE_BPS = 4000;

    /// @dev LP share used across tests: 20% of the surplus
    uint256 internal constant LP_SHARE_BPS = 2000;

    /// @dev Largest route gas budget the hook accepts in tests
    uint256 internal constant MAX_ROUTE_GAS = 2_000_000;

    /// @dev Gas the hook keeps back for the pool fallback in tests
    uint256 internal constant FALLBACK_GAS = 300_000;

    /// @dev Gas budget the tests give a route: room for up to three hops, v3 ones included
    uint32 internal constant ROUTE_GAS = 1_500_000;

    /*//////////////////////////////////////////////////////////////
                               VARIABLES
    //////////////////////////////////////////////////////////////*/

    Users internal users;

    /*//////////////////////////////////////////////////////////////
                                 SETUP
    //////////////////////////////////////////////////////////////*/

    function setUp() public virtual {
        // Create users
        users = Users({
            admin: createUser("admin"),
            builder: createUser("builder"),
            alice: createUser("alice"),
            eve: createUser("eve")
        });
    }

    /// @dev Create a user with a given name and initial balance of 100 ether
    function createUser(string memory name) internal returns (UserData memory userData) {
        (address user, uint256 key) = makeAddrAndKey(name);
        vm.deal({ account: user, newBalance: 100 ether });
        return UserData({ name: name, account: payable(user), privateKey: key });
    }

    /// @dev The address of a hook with the beforeAddLiquidity, beforeRemoveLiquidity, beforeSwap and
    ///      beforeSwapReturnDelta flags, made unique by `salt`
    function hookAddress(uint160 salt) internal pure returns (address) {
        return address(uint160(1 << 11 | 1 << 9 | 1 << 7 | 1 << 3) ^ (salt << 144));
    }
}
