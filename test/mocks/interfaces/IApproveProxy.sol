// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

interface IApproveProxy {
    function tokenApprove() external view returns (address);

    function claimTokens(
        address _token,
        address _who,
        address _dest,
        uint256 _amount
    ) external;

    function isAllowedProxy(address _proxy) external view returns (bool);
}
