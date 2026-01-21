// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "../../src/interfaces/IERC20.sol";

/// @title Mock TokenApproveProxy for Testing
/// @notice Simulates the TokenApproveProxy that allows Settlement to pull tokens
contract MockTokenApproveProxy {
    /// @dev Claims tokens from `who` to `dest`. In production, this checks approvals.
    /// For testing, we assume all tokens are approved.
    function claimTokens(
        address token,
        address who,
        address dest,
        uint256 amount
    ) external {
        IERC20(token).transferFrom(who, dest, amount);
    }
}
