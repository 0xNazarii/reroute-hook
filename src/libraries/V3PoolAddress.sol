// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title V3PoolAddress
/// @notice Derives a Uniswap v3 pool's address from its factory, tokens and fee, as the factory deploys it (CREATE2)
library V3PoolAddress {
    /// @dev Init code hash of Uniswap v3 pools (canonical deployments; not chains that deploy v3 differently, e.g.
    ///      zkSync)
    bytes32 internal constant POOL_INIT_CODE_HASH = 0xe34f199b19b2b4f47f68442619d555527d244f78a3297ea89325f843f87b8b54;

    /// @notice The address of the `fee` tier pool for two tokens, in either order
    function compute(address factory, address tokenA, address tokenB, uint24 fee) internal pure returns (address) {
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        bytes32 salt = keccak256(abi.encode(token0, token1, fee));
        return address(uint160(uint256(keccak256(abi.encodePacked(hex"ff", factory, salt, POOL_INIT_CODE_HASH)))));
    }
}
