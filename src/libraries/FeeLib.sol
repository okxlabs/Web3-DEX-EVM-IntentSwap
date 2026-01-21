// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "./OrderLib.sol";
import "./TradeLib.sol";

/// @title Fee Library
/// @notice Encapsulates all fee calculation logic for Settlement contract.
/// @dev Centralizes fee computation to ensure consistency and reduce code duplication.
library FeeLib {
    uint256 internal constant COMMISSION_DENOM = 1e9;
    uint256 internal constant COMMISSION_MAX_TOTAL_BPS = 30_000_000; // 3% in 1e9 precision

    // Flag bit masks (shared with offchain components)
    uint256 internal constant FROM_TOKEN_COMMISSION = 1 << 255;
    uint256 internal constant TO_TOKEN_COMMISSION = 1 << 254;
    uint256 internal constant IS_TO_B = 1 << 253;

    /// @dev Result of fee validation.
    struct FeeConfig {
        bool isFromToken;    // true = fromToken fees, false = toToken fees
        bool isToB;          // true = ToB (Settlement pays), false = ToC (user direct pays)
    }

    /// @dev Computed fee breakdown for a single trade.
    struct ComputedFees {
        uint256 totalFromTokenFee;      // Total fromToken fees (commission + solver)
        uint256 totalToTokenFee;        // Total toToken fees (commission + solver)
        uint256 tocFromTokenFee;        // ToC fromToken fee (user direct pay)
        uint256 tobFromTokenFee;        // ToB fromToken fee (Settlement pays pre-swap)
    }

    /// @notice Validates commission infos and returns fee configuration.
    /// @dev Enforces:
    ///   - Max 3 commission entries
    ///   - Total bps <= 3%
    ///   - Consistent direction (all fromToken OR all toToken)
    ///   - Consistent fund-flow (all ToB OR all ToC)
    /// @param infos Array of commission info from order.
    /// @return config Fee configuration indicating direction and fund-flow.
    function validateCommissionInfos(
        OrderLib.CommissionInfo[] memory infos
    ) internal pure returns (FeeConfig memory config) {
        require(infos.length <= 3, "too many commission infos");

        uint256 totalBps = 0;
        bool seenFrom = false;
        bool seenTo = false;
        bool seenToB = false;
        bool seenToC = false;

        for (uint256 i = 0; i < infos.length; i++) {
            OrderLib.CommissionInfo memory info = infos[i];
            totalBps += info.feeBps;

            bool isFrom = (info.flag & FROM_TOKEN_COMMISSION) != 0;
            bool isTo = (info.flag & TO_TOKEN_COMMISSION) != 0;

            require(!(isFrom && isTo), "invalid commission direction");
            require(isFrom || isTo, "missing commission direction");

            if (isFrom) seenFrom = true;
            if (isTo) seenTo = true;
            if ((info.flag & IS_TO_B) != 0) seenToB = true;
            else seenToC = true;
        }

        require(totalBps <= COMMISSION_MAX_TOTAL_BPS, "commission bps too high");
        require(!(seenFrom && seenTo), "mixed commission directions");
        require(!(seenToB && seenToC), "mixed isToB flags");

        config.isFromToken = seenFrom;
        config.isToB = seenToB;
    }

    /// @notice Calculates fee amount from base amount and bps.
    /// @param baseAmount The base amount to calculate fee from.
    /// @param feeBps Fee rate in 1e9 precision.
    /// @return feeAmount Computed fee amount.
    function calculateFee(
        uint256 baseAmount,
        uint256 feeBps
    ) internal pure returns (uint256 feeAmount) {
        if (feeBps == 0) return 0;
        feeAmount = (baseAmount * feeBps) / COMMISSION_DENOM;
    }

    /// @notice Computes total fromToken commission fees.
    /// @param infos Commission info array.
    /// @param sellAmountGross Gross sell amount (fee calculation base).
    /// @return totalFee Total fromToken commission fee.
    function computeFromTokenCommissionFees(
        OrderLib.CommissionInfo[] memory infos,
        uint256 sellAmountGross
    ) internal pure returns (uint256 totalFee) {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FROM_TOKEN_COMMISSION) == 0) continue;
            totalFee += calculateFee(sellAmountGross, infos[i].feeBps);
        }
    }

    /// @notice Computes total toToken commission fees.
    /// @param infos Commission info array.
    /// @param buyAmountGross Gross buy amount (fee calculation base).
    /// @return totalFee Total toToken commission fee.
    function computeToTokenCommissionFees(
        OrderLib.CommissionInfo[] memory infos,
        uint256 buyAmountGross
    ) internal pure returns (uint256 totalFee) {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & TO_TOKEN_COMMISSION) == 0) continue;
            totalFee += calculateFee(buyAmountGross, infos[i].feeBps);
        }
    }

    /// @notice Computes solver fee for fromToken side.
    /// @param solverFeeInfo Solver fee configuration.
    /// @param sellAmountGross Gross sell amount.
    /// @return fee Computed solver fee (0 if not applicable).
    function computeFromTokenSolverFee(
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        uint256 sellAmountGross
    ) internal pure returns (uint256 fee) {
        if (solverFeeInfo.feeBps == 0) return 0;
        if ((solverFeeInfo.flag & FROM_TOKEN_COMMISSION) == 0) return 0;
        if ((solverFeeInfo.flag & TO_TOKEN_COMMISSION) != 0) return 0;

        fee = calculateFee(sellAmountGross, solverFeeInfo.feeBps);
    }

    /// @notice Computes solver fee for toToken side.
    /// @param solverFeeInfo Solver fee configuration.
    /// @param buyAmountGross Gross buy amount.
    /// @return fee Computed solver fee (0 if not applicable).
    function computeToTokenSolverFee(
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        uint256 buyAmountGross
    ) internal pure returns (uint256 fee) {
        if (solverFeeInfo.feeBps == 0) return 0;
        if ((solverFeeInfo.flag & TO_TOKEN_COMMISSION) == 0) return 0;
        if ((solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0) return 0;

        fee = calculateFee(buyAmountGross, solverFeeInfo.feeBps);
    }

    /// @notice Checks if solver fee is for ToB fund-flow.
    /// @param solverFeeInfo Solver fee configuration.
    /// @return True if ToB, false if ToC.
    function isSolverFeeToB(
        TradeLib.SolverFeeInfo calldata solverFeeInfo
    ) internal pure returns (bool) {
        return (solverFeeInfo.flag & IS_TO_B) != 0;
    }

    /// @notice Checks if solver fee applies to fromToken.
    /// @param solverFeeInfo Solver fee configuration.
    /// @return True if fromToken fee.
    function isSolverFeeFromToken(
        TradeLib.SolverFeeInfo calldata solverFeeInfo
    ) internal pure returns (bool) {
        if (solverFeeInfo.feeBps == 0) return false;
        return (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0
            && (solverFeeInfo.flag & TO_TOKEN_COMMISSION) == 0;
    }

    /// @notice Checks if solver fee applies to toToken.
    /// @param solverFeeInfo Solver fee configuration.
    /// @return True if toToken fee.
    function isSolverFeeToToken(
        TradeLib.SolverFeeInfo calldata solverFeeInfo
    ) internal pure returns (bool) {
        if (solverFeeInfo.feeBps == 0) return false;
        return (solverFeeInfo.flag & TO_TOKEN_COMMISSION) != 0
            && (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) == 0;
    }
}
