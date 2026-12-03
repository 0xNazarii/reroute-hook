// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Tests
import { Base_Test } from "@test/Base.t.sol";

/// @notice Base for tests on a mainnet fork. Skipped when ETH_RPC_URL is not set.
abstract contract Fork_Test is Base_Test {
    /*//////////////////////////////////////////////////////////////
                               VARIABLES
    //////////////////////////////////////////////////////////////*/

    // The block number to fork from
    uint256 internal forkBlockNumber;

    // The network url or alias to fork from
    string internal forkUrlOrAlias;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(uint256 _forkBlockNumber, string memory _forkUrlOrAlias) {
        forkBlockNumber = _forkBlockNumber;
        forkUrlOrAlias = _forkUrlOrAlias;
    }

    /*//////////////////////////////////////////////////////////////
                                 SETUP
    //////////////////////////////////////////////////////////////*/

    function setUp() public virtual override {
        // Skip without an RPC, so CI runs the unit tests only
        skipWithoutRpc();
        // Fork Ethereum Mainnet
        vm.createSelectFork({ blockNumber: forkBlockNumber, urlOrAlias: forkUrlOrAlias });
        // Setup base test
        super.setUp();
    }

    /// @dev Skip the test when no mainnet RPC is configured
    function skipWithoutRpc() internal {
        if (bytes(vm.envOr("ETH_RPC_URL", string(""))).length == 0) vm.skip(true);
    }
}
