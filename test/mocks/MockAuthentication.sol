// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "@openzeppelin/contracts/access/Ownable.sol";
import "../../src/interfaces/Authentication.sol";

/// @title Mock Authentication for Testing
contract MockAuthentication is Authentication, Ownable {
    mapping(address => bool) public solvers;

    function addSolver(address solver) external onlyOwner {
        solvers[solver] = true;
    }

    function removeSolver(address solver) external onlyOwner {
        solvers[solver] = false;
    }

    function isSolver(address solver) external view override returns (bool) {
        return solvers[solver];
    }
}
