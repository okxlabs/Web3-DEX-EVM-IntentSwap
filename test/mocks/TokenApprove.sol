// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "@openzeppelin/contracts/access/Ownable.sol";

import "./interfaces/IERC20.sol";
import "./libraries/SafeERC20.sol";

/// @title Handle authorizations in dex platform
/// @notice Explain to an end user what this does
/// @dev Explain to a developer any extra details
contract TokenApprove is Ownable {
    using MockSafeERC20 for IMockERC20;

    address public tokenApproveProxy;

    constructor(address _tokenApproveProxy) {
        tokenApproveProxy = _tokenApproveProxy;
    }

    //-------------------------------
    //------- Events ----------------
    //-------------------------------

    event ProxyUpdate(address indexed oldProxy, address indexed newProxy);

    //---------------------------------
    //------- Admin functions ---------
    //---------------------------------

    function setApproveProxy(address _newTokenApproveProxy) external onlyOwner {
        emit ProxyUpdate(tokenApproveProxy, _newTokenApproveProxy);
        tokenApproveProxy = _newTokenApproveProxy;
    }

    //---------------------------------
    //-------  Users Functions --------
    //---------------------------------

    function claimTokens(address _token, address _who, address _dest, uint256 _amount) external {
        require(msg.sender == tokenApproveProxy, "TokenApprove: Access restricted");
        if (_amount > 0) {
            IMockERC20(_token).safeTransferFrom(_who, _dest, _amount);
        }
    }
}
