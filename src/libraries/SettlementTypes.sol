// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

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
        uint256 feeBps;
        uint256 amount;
        uint256 flag;
    }

    // ============ Configuration Types ============

    /// @dev Surplus fee distribution configuration.
    struct SurplusFeeInfo {
        uint256 feeBps;
        address trimReceiver;
        uint256 flag;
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

    /// @dev Per-trade metadata for event emission.
    struct TradeInfo {
        bytes orderUid;
        address owner;
        IERC20 fromTokenAddress;
        IERC20 toTokenAddress;
        uint256 fromAmount;
        uint256 netFromForSwap;
        uint256 payoutIndex;
    }

    // ============ Internal Processing Types ============

    /// @dev Single trade's computed fee breakdown.
    struct TradeFeeResult {
        uint256 tocFromTokenTotal;      // Total ToC fromToken fees (deducted from pull)
        uint256 netInAmount;            // Net amount to pull (gross - tocFromToken)
        uint256 netOutAmount;           // Net amount to user (gross - toToken fees)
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

    /// @dev Per-token surplus statistics.
    struct SurplusTokenStats {
        IERC20 token;
        uint256 sumUserBase;
        uint256 payoutCount;
        uint256 trimTotal;
        uint256 receiverTotal;
    }

    /// @dev Context for surplus distribution computation.
    /// @notice Encapsulates all per-token statistics to avoid stack-too-deep errors.
    struct SurplusContext {
        IERC20[] tokens;          // Unique tokens in the batch
        uint256[] sumBase;        // Sum of user payout base amounts per token
        uint256[] counts;         // Number of payouts per token
        uint256[] tokenIdx;       // Token index for each trade
        uint256[] trimTotals;     // Surplus fee totals per token
        uint256[] userTotals;     // User surplus totals per token
        uint256 tokenCount;       // Number of unique tokens
    }
}
