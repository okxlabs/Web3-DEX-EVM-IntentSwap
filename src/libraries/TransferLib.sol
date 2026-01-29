// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "../interfaces/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20 as OZ_IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title Transfer Library
library TransferLib {

    /// @dev Transfer data.
    struct Data {
        address account;
        IERC20 token;
        uint256 amount;
    }

    /// @dev Ether marker address used to indicate an Ether transfer.
    address internal constant BUY_ETH_ADDRESS =
        0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @dev Safely transfers tokens or native ETH.
    /// @param token The token to transfer (BUY_ETH_ADDRESS for native ETH).
    /// @param to The recipient address.
    /// @param amount The amount to transfer.
    function safeTransfer(IERC20 token, address to, uint256 amount) internal {
        if (amount == 0) return;
        if (address(token) == BUY_ETH_ADDRESS) {
            (bool success, ) = to.call{value: amount}("");
            require(success, "ETH transfer failed");
        } else {
            SafeERC20.safeTransfer(OZ_IERC20(address(token)), to, amount);
        }
    }
}
