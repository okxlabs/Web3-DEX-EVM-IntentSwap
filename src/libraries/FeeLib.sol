// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.24;

import "./OrderLib.sol";
import "./TradeLib.sol";

/// @title Fee Library
/// @notice Encapsulates all fee calculation logic for Settlement contract.
/// @dev Centralizes fee computation to ensure consistency and reduce code duplication.
library FeeLib {
    uint256 internal constant COMMISSION_DENOM = 1e9;
    uint256 internal constant COMMISSION_MAX_TOTAL_PERCENT = 30_000_000; // 3% in 1e9 precision
    uint256 internal constant MAX_COMMISSION_ENTRIES = 3;

    // Flag bit masks (shared with offchain components)
    uint256 internal constant FROM_TOKEN_COMMISSION = 1 << 255;
    uint256 internal constant TO_TOKEN_COMMISSION = 1 << 254;
    uint256 internal constant IS_TO_B = 1 << 253;

    /// @dev Result of fromToken fee computation.
    struct FromFeeResult {
        uint256 totalFee; // Total fromToken fees (commission + solver)
        uint256 tocFee; // ToC fees (user direct pay, deducted from pull)
        bool isToB; // Fee fund-flow mode
        bool solverIsFrom; // Solver fee is fromToken
        bool solverIsTo; // Solver fee is toToken
    }

    /// @notice Validates commission config and computes fromToken fees in one pass.
    /// @dev Enforces: max MAX_COMMISSION_ENTRIES entries, total <= 3%, consistent direction/fund-flow.
    /// @return result Fee computation result.
    function validateAndComputeFromFees(
        OrderLib.CommissionInfo[] memory infos,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        uint256 fromGross
    ) internal pure returns (FromFeeResult memory result) {
        require(infos.length <= MAX_COMMISSION_ENTRIES, "too many commission infos");

        uint256 totalPercent;
        bool seenFrom;
        bool seenTo;
        bool seenToB;
        bool seenToC;

        // Single pass: validate + compute fromToken fees
        for (uint256 i = 0; i < infos.length; i++) {
            OrderLib.CommissionInfo memory info = infos[i];
            totalPercent += info.feePercent;

            bool isFrom = (info.flag & FROM_TOKEN_COMMISSION) != 0;
            bool isTo = (info.flag & TO_TOKEN_COMMISSION) != 0;
            bool isToB = (info.flag & IS_TO_B) != 0;

            require(!(isFrom && isTo) && (isFrom || isTo), "invalid commission direction");
            if (info.feePercent > 0) {
                require(info.referrerWalletAddress != address(0), "zero fee recipient");
            }

            // Only track direction/fund-flow when feePercent > 0
            if (info.feePercent > 0) {
                if (isFrom) seenFrom = true;
                if (isTo) seenTo = true;
                if (isToB) seenToB = true;
                else seenToC = true;
            }

            // Compute fromToken fee (fee may be 0 due to small amount, which is allowed)
            if (isFrom && info.feePercent > 0) {
                uint256 fee = calculateFee(fromGross, info.feePercent);
                result.totalFee += fee;
                if (!isToB) result.tocFee += fee;
            }
        }

        require(totalPercent <= COMMISSION_MAX_TOTAL_PERCENT, "commission percent too high");
        require(!(seenFrom && seenTo), "mixed commission directions");
        require(!(seenToB && seenToC), "mixed isToB flags");

        result.isToB = seenToB;

        // Validate and compute solver fee
        // Solver fee is market-driven. Greedy solvers lose to competitive ones.
        result.solverIsFrom = solverFeeInfo.feePercent > 0 && (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0
            && (solverFeeInfo.flag & TO_TOKEN_COMMISSION) == 0;
        result.solverIsTo = solverFeeInfo.feePercent > 0 && (solverFeeInfo.flag & TO_TOKEN_COMMISSION) != 0
            && (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) == 0;

        if (solverFeeInfo.feePercent > 0) {
            require(solverFeeInfo.solverAddr != address(0), "zero solver addr");
            require(!(result.solverIsFrom && result.solverIsTo), "invalid solver fee direction");
            if (totalPercent > 0) {
                require(
                    (seenFrom && result.solverIsFrom) || (seenTo && result.solverIsTo),
                    "solver/referral fee direction mismatch"
                );
            }
        }

        // Add solver fromToken fee
        if (result.solverIsFrom) {
            uint256 fee = calculateFee(fromGross, solverFeeInfo.feePercent);
            result.totalFee += fee;
            if ((solverFeeInfo.flag & IS_TO_B) == 0) result.tocFee += fee;
        }

        require(result.totalFee <= fromGross, "fees exceed from");
    }

    /// @notice Computes toToken fees (commission + solver).
    function computeToTokenFees(
        OrderLib.CommissionInfo[] memory infos,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        uint256 toGross,
        bool solverIsTo
    ) internal pure returns (uint256 totalFee) {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & TO_TOKEN_COMMISSION) == 0 || infos[i].feePercent == 0) continue;
            totalFee += calculateFee(toGross, infos[i].feePercent);
        }
        if (solverIsTo) {
            totalFee += calculateFee(toGross, solverFeeInfo.feePercent);
        }
        require(totalFee <= toGross, "fees exceed to");
    }

    /// @notice Calculates fee amount from base amount and fee rate.
    /// @param baseAmount The base amount to calculate fee from.
    /// @param feePercent Fee rate in 1e9 precision.
    /// @return feeAmount Computed fee amount.
    function calculateFee(uint256 baseAmount, uint256 feePercent) internal pure returns (uint256 feeAmount) {
        if (feePercent == 0) return 0;
        feeAmount = (baseAmount * feePercent) / COMMISSION_DENOM;
    }
}
