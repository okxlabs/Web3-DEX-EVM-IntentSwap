// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.24;

import "@openzeppelin/contracts/access/Ownable.sol";

/// @title Mock Authentication for Testing
contract MockAuthentication is Ownable {
    mapping(address => bool) public solvers;

    function addSolver(address solver) external onlyOwner {
        solvers[solver] = true;
    }

    function removeSolver(address solver) external onlyOwner {
        solvers[solver] = false;
    }

    function isSolver(address solver) external view returns (bool) {
        return solvers[solver];
    }
}
