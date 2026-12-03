// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

// Interfaces
import { IPoolManager } from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";

// Types
import { PoolKey } from "@uniswap/v4-core/src/types/PoolKey.sol";
import { PoolId, PoolIdLibrary } from "@uniswap/v4-core/src/types/PoolId.sol";

// Libraries
import { StateLibrary } from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import { Vm } from "@forge-std/Vm.sol";

/// @title PoolCloner
/// @notice Copies a v4 pool's swap state into another pool key inside the same PoolManager, so a real pool can be
///         replayed with a different hook on a fork
/// @dev Copies slot0, fee growth, liquidity, and the tick bitmap words (with their initialized ticks) within
///      `wordRadius` words of the current tick. Positions are not copied; swaps and donations do not read them.
library PoolCloner {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @dev Slots of Pool.State before the mappings: slot0, feeGrowthGlobal0, feeGrowthGlobal1, liquidity
    uint256 private constant HEAD_SLOTS = 4;

    /// @dev Slots of a TickInfo: liquidityGross + liquidityNet, feeGrowthOutside0, feeGrowthOutside1
    uint256 private constant TICK_INFO_SLOTS = 3;

    /// @notice Copy `from`'s state into `to`, which must share its currencies and tick spacing
    function clone(IPoolManager manager, PoolKey memory from, PoolKey memory to, int16 wordRadius) internal {
        bytes32 src = _stateSlot(from.toId());
        bytes32 dst = _stateSlot(to.toId());

        // slot0, fee growth and liquidity
        for (uint256 i = 0; i < HEAD_SLOTS; i++) {
            _copy(manager, _offset(src, i), _offset(dst, i));
        }

        // Tick bitmap words around the current tick, and every initialized tick in them
        (, int24 tick,,) = manager.getSlot0(from.toId());
        int24 compressed = tick / from.tickSpacing;
        if (tick < 0 && tick % from.tickSpacing != 0) compressed--;
        int16 center = int16(compressed >> 8);
        for (int16 w = center - wordRadius; w <= center + wordRadius; w++) {
            bytes32 word = VM.load(address(manager), _bitmapSlot(src, w));
            if (word == bytes32(0)) continue;
            VM.store(address(manager), _bitmapSlot(dst, w), word);
            for (uint256 bit = 0; bit < 256; bit++) {
                if (uint256(word) & (1 << bit) == 0) continue;
                int24 initialized = (int24(w) * 256 + int24(int256(bit))) * from.tickSpacing;
                for (uint256 i = 0; i < TICK_INFO_SLOTS; i++) {
                    _copy(manager, _offset(_tickSlot(src, initialized), i), _offset(_tickSlot(dst, initialized), i));
                }
            }
        }
    }

    function _copy(IPoolManager manager, bytes32 from, bytes32 to) private {
        VM.store(address(manager), to, VM.load(address(manager), from));
    }

    function _stateSlot(PoolId id) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(PoolId.unwrap(id), StateLibrary.POOLS_SLOT));
    }

    function _tickSlot(bytes32 state, int24 tick) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(int256(tick), _offset(state, StateLibrary.TICKS_OFFSET)));
    }

    function _bitmapSlot(bytes32 state, int16 word) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(int256(word), _offset(state, StateLibrary.TICK_BITMAP_OFFSET)));
    }

    function _offset(bytes32 slot, uint256 offset) private pure returns (bytes32) {
        return bytes32(uint256(slot) + offset);
    }
}
