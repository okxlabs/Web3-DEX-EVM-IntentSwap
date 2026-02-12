// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "../interfaces/IERC20.sol";
import "../mixins/Signing.sol";
import "./OrderLib.sol";

/// @title Trade Library
library TradeLib {
    using OrderLib for OrderLib.Data;
    using OrderLib for bytes;

    struct SolverFeeInfo {
        uint256 feePercent;
        address solverAddr;
        uint256 flag;
    }

    /// @dev A struct representing a trade to be executed as part a batch
    /// settlement.
    struct Data {
        uint256 fromTokenIndex;
        uint256 toTokenIndex;
        address receiver;
        uint256 fromTokenAmount;
        uint256 toTokenAmount;
        uint32 validTo;
        bytes32 appData;
        address owner;
        uint256 flags;
        uint256 executedAmount;
        OrderLib.CommissionInfo[] commissionInfos;
        bytes signature;
        SolverFeeInfo solverFeeInfo;
    }

    /// @dev Extracts the order data and signing scheme for the specified trade.
    ///
    /// @param trade The trade.
    /// @param tokens The list of tokens included in the settlement. The token
    /// indices in the trade parameters map to tokens in this array.
    /// @param order The memory location to extract the order data to.
    function extractOrder(Data calldata trade, IERC20[] calldata tokens, OrderLib.Data memory order)
        internal
        pure
        returns (Signing.Scheme signingScheme)
    {
        order.fromTokenAddress = tokens[trade.fromTokenIndex];
        order.toTokenAddress = tokens[trade.toTokenIndex];
        order.receiver = trade.receiver;
        order.fromTokenAmount = trade.fromTokenAmount;
        order.toTokenAmount = trade.toTokenAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.owner = trade.owner;
        order.commissionInfos = copyCommissionInfos(trade.commissionInfos);
        (order.swapMode, order.partiallyFillable, signingScheme) = extractFlags(trade.flags);
    }

    /// @dev Decodes trade flags.
    ///
    /// Trade flags are used to tightly encode information on how to decode
    /// an order. Examples that directly affect the structure of an order are
    /// the kind of order (either a sell or a buy order) as well as whether the
    /// order is partially fillable or if it is a "fill-or-kill" order. It also
    /// encodes the signature scheme used to validate the order. As the most
    /// likely values are fill-or-kill sell orders by an externally owned
    /// account, the flags are chosen such that `0x00` represents this kind of
    /// order. The flags byte uses the following format:
    ///
    /// ```
    /// bit | 31 ...   | 6 | 5 | 4 | 3 | 2 | 1 | 0 |
    /// ----+----------+-------+---+-------+---+---+
    ///     | reserved | *   * | * | *   * | * | * |
    ///                  |   |   |   |   |   |   |
    ///                  |   |   |   |   |   |   +---- order swapMode bit, 0 for exactIn
    ///                  |   |   |   |   |   |         and 1 for a buy order
    ///                  |   |   |   |   |   |
    ///                  |   |   |   |   |   +-------- order fill bit, 0 for fill-or-kill
    ///                  |   |   |   |   |             and 1 for a partially fillable order
    ///                  |   |   |   |   |
    ///                  |   |   |   +---+------------ use internal sell token balance bit:
    ///                  |   |   |                     0x: ERC20 token balance
    ///                  |   |   |                     10: external balance mode
    ///                  |   |   |                     11: internal balance mode
    ///                  |   |   |
    ///                  |   |   +-------------------- use buy token balance bit
    ///                  |   |                         0: ERC20 token balance
    ///                  |   |                         1: internal balance mode
    ///                  |   |
    ///                  +---+------------------------ signature scheme bits:
    ///                                                00: EIP-712
    ///                                                01: eth_sign
    ///                                                10: EIP-1271
    ///                                                11: pre_sign
    /// ```
    function extractFlags(uint256 flags)
        internal
        pure
        returns (bytes32 swapMode, bool partiallyFillable, Signing.Scheme signingScheme)
    {
        // NOTE: Only exactIn orders are supported by the current design.
        require(flags & 0x01 == 0, "only exactIn supported");
        swapMode = OrderLib.SWAPMODE_EXACTIN;
        partiallyFillable = flags & 0x02 != 0;

        // NOTE: Take advantage of the fact that Solidity will revert if the
        // following expression does not produce a valid enum value. This means
        // we check here that the leading reserved bits must be 0.
        signingScheme = Signing.Scheme(flags >> 5);
    }

    function copyCommissionInfos(OrderLib.CommissionInfo[] calldata infos)
        private
        pure
        returns (OrderLib.CommissionInfo[] memory copied)
    {
        assembly {
            let length := infos.length

            // Get free memory pointer
            copied := mload(0x40)

            // Memory layout for struct[] memory:
            // [0..32): array length
            // [32..32+length*32): pointer array (each points to a struct)
            // [32+length*32..end): struct data (each struct = 96 bytes)
            // Total size = 32 + length * 32 + length * 96 = 32 + length * 128
            mstore(0x40, add(copied, add(32, mul(length, 128))))

            // Store length
            mstore(copied, length)

            // Calculate positions
            let ptrArrayStart := add(copied, 32)
            let dataStart := add(ptrArrayStart, mul(length, 32))

            // Copy each struct
            for { let i := 0 } lt(i, length) { i := add(i, 1) } {
                // Position of struct data in memory
                let structPtr := add(dataStart, mul(i, 96))

                // Store pointer in pointer array
                mstore(add(ptrArrayStart, mul(i, 32)), structPtr)

                // Copy 96 bytes from calldata to memory
                calldatacopy(structPtr, add(infos.offset, mul(i, 96)), 96)
            }
        }
    }
}
