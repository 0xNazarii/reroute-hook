// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

/// @title Constants
/// @notice Library containing constants used across tests
/// @dev Centralizes address constants and other values to avoid duplication
library Constants {
    /*//////////////////////////////////////////////////////////////
                          PROTOCOL ADDRESSES
    //////////////////////////////////////////////////////////////*/

    // UniswapV4 related addresses
    address internal constant UNISWAP_V4_POOL_MANAGER = 0x000000000004444c5dc75cB358380D2e3dE08A90;
    address internal constant UNISWAP_V4_QUOTER = 0x52F0E24D1c21C8A0cB1e5a5dD6198556BD9E1203;

    // UniswapV3 related addresses
    address internal constant UNISWAP_V3_FACTORY = 0x1F98431c8aD98523631AE4a59f267346ea31F984;
    address internal constant UNISWAP_V3_QUOTER_V2 = 0x61fFE014bA17989E743c5F6cB21bF9697530B21e;
    address internal constant UNISWAP_V3_USDC_WETH_005 = 0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640;
    address internal constant UNISWAP_V3_USDC_USDT_001 = 0x3416cF6C708Da44DB2624D63ea0AAef7113527C6;

    /*//////////////////////////////////////////////////////////////
                                TOKENS
    //////////////////////////////////////////////////////////////*/

    address internal constant ETH = address(0);
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address internal constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address internal constant APE = 0x4d224452801ACEd8B2F0aebE155379bb5D594381;
}
