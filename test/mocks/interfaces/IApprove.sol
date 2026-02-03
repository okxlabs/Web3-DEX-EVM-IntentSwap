// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

interface IApprove {
    function claimTokens(
        address _token,
        address _who,
        address _dest,
        uint256 _amount
    ) external;
}
