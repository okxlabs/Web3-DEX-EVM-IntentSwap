// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.24;

interface ITokenApproveProxy {
    function claimTokens(address token, address who, address dest, uint256 amount) external;
}
