// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;
pragma abicoder v2;

import "../interfaces/IERC20.sol";
import "./OrderLib.sol";

/// @title Transfer Library
library TransferLib {
    /// @dev Logical tag for a transfer (e.g., user/referral/solver).
    /// This is metadata and does not affect transfer semantics.
    enum Label {
        USER,
        REFERRAL,
        SOLVER
    }

    /// @dev Transfer data.
    struct Data {
        address account;
        IERC20 token;
        uint256 amount;
        bytes32 balance;
        Label label;
    }

    /// @dev Ether marker address used to indicate an Ether transfer.
    address internal constant BUY_ETH_ADDRESS =
        0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    // NOTE: This library intentionally only defines shared transfer structs and constants.
    // Actual token movements are performed via TokenApproveProxy in Settlement.
}
