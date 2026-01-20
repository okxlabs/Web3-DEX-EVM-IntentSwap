// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "../interfaces/IERC20.sol";

/// @title Transfer Library
library TransferLib {
    /// @dev Transfer data.
    struct Data {
        address account;
        IERC20 token;
        uint256 amount;
        bytes32 balance;
    }

    /// @dev Ether marker address used to indicate an Ether transfer.
    address internal constant BUY_ETH_ADDRESS =
        0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
}
