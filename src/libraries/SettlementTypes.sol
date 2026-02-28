// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import "../interfaces/IERC20.sol";
import "./TransferLib.sol";

/// @title Settlement Types
/// @notice Centralized type definitions for Settlement contract.
library SettlementTypes {
    // ============ Fee Transfer Types ============

    /// @dev ToC fromToken fee transfer (USER -> referral/solver, pre-swap).
    struct ToCFromTokenFeeTransfer {
        address owner;
        IERC20 token;
        address recipient;
        uint256 amount;
    }

    /// @dev ToB fromToken fee transfer (Settlement -> referral/solver, pre-swap).
    struct ToBFromTokenFeeTransfer {
        bytes orderUid;
        IERC20 token;
        address recipient;
        uint256 feePercent;
        uint256 amount;
        uint256 flag;
    }

    // ============ Configuration Types ============

    /// @dev Surplus fee distribution configuration.
    struct SurplusFeeInfo {
        uint256 feePercent;
        address trimReceiver;
        uint256 flag; // reserved for future use.
    }

    // ============ Result Types ============

    /// @dev Complete result of trade execution computation.
    struct ExecutionResult {
        TransferLib.Data[] inTransfers;
        ToCFromTokenFeeTransfer[] tocFromTokenFeeTransfers;
        ToBFromTokenFeeTransfer[] tobFromTokenFeeTransfers;
        TransferLib.Data[] outTransfers;
        TradeInfo[] tradeInfos;
    }

    /// @dev Per-trade metadata for surplus distribution and event emission.
    struct TradeInfo {
        bytes orderUid;
        address owner;
        IERC20 fromTokenAddress;
        IERC20 toTokenAddress;
        uint256 fromTokenAmount;
        uint256 toGross;
        uint256 netFromForSwap;
        uint256 payoutIndex;
    }

    // ============ Internal Processing Types ============

    /// @dev Single trade's computed fee breakdown.
    struct TradeFeeResult {
        uint256 tocFromTokenTotal; // Total ToC fromToken fees (deducted from pull)
        uint256 netInAmount; // Net amount to pull (gross - tocFromToken)
        uint256 netOutAmount; // Net amount to user (gross - toToken fees)
    }

    /// @dev Builder for accumulating transfers during batch processing.
    struct TransferBuilder {
        TransferLib.Data[] inTransfers;
        TransferLib.Data[] outTransfers;
        ToCFromTokenFeeTransfer[] tocFromTransfers;
        ToBFromTokenFeeTransfer[] tobFromTransfers;
        uint256 inCount;
        uint256 outCount;
        uint256 tocFromCount;
        uint256 tobFromCount;
    }
}
