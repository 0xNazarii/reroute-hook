// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import { IUnlockCallback } from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { Currency, CurrencyLibrary } from "@uniswap/v4-core/src/types/Currency.sol";
import { BalanceDelta } from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import { SwapParams } from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @title SwapRouter
/// @notice Minimal v4 swap router for fork tests that also works with tokens that return nothing from
///         `transferFrom` (USDT), unlike v4-core's PoolSwapTest
contract SwapRouter is IUnlockCallback {
    using CurrencyLibrary for Currency;

    /// @notice Emitted when the unlock callback comes from anything but the PoolManager
    error NotManager();

    /// @notice Emitted when the input token's transferFrom fails
    error TransferFromFailed();

    /// @notice The PoolManager swaps go through
    IPoolManager public immutable MANAGER;

    constructor(IPoolManager _manager) {
        MANAGER = _manager;
    }

    /// @notice Swap through `_key`, paying from and paying out to the caller
    function swap(PoolKey calldata _key, SwapParams calldata _params) external payable returns (BalanceDelta) {
        return abi.decode(MANAGER.unlock(abi.encode(msg.sender, _key, _params)), (BalanceDelta));
    }

    /// @notice Runs the swap, then settles what the caller owes and takes what it is owed
    function unlockCallback(bytes calldata _data) external returns (bytes memory) {
        if (msg.sender != address(MANAGER)) revert NotManager();
        (address payer, PoolKey memory key, SwapParams memory params) =
            abi.decode(_data, (address, PoolKey, SwapParams));
        BalanceDelta delta = MANAGER.swap(key, params, "");
        _resolve(key.currency0, payer, delta.amount0());
        _resolve(key.currency1, payer, delta.amount1());
        return abi.encode(delta);
    }

    function _resolve(Currency currency, address payer, int128 amount) internal {
        if (amount < 0) {
            uint256 owed = uint256(int256(-amount));
            if (currency.isAddressZero()) {
                MANAGER.settle{ value: owed }();
            } else {
                MANAGER.sync(currency);
                // transferFrom without requiring a return value
                (bool success, bytes memory data) = Currency.unwrap(currency)
                    .call(
                        abi.encodeWithSignature("transferFrom(address,address,uint256)", payer, address(MANAGER), owed)
                    );
                if (!success || (data.length != 0 && !abi.decode(data, (bool)))) revert TransferFromFailed();
                MANAGER.settle();
            }
        } else if (amount > 0) {
            MANAGER.take(currency, payer, uint256(int256(amount)));
        }
    }
}
