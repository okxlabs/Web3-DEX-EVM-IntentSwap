// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.24;

import "forge-std/Script.sol";
import "../src/Settlement.sol";

/// @title AddSolver Script
/// @notice Adds a solver address to a Settlement contract.
/// @dev Reads ADMIN_PK, SETTLEMENT_ADDR, and SOLVER_TO_ADD from environment.
///      Checks isSolver() first to avoid redundant calls.
///
/// Usage:
///   ADMIN_PK=<owner_pk> SETTLEMENT_ADDR=<addr> SOLVER_TO_ADD=<solver> \
///     forge script script/AddSolvers.s.sol --rpc-url <rpc> --broadcast
///
/// Settlement addresses:
///   ETH:  0x1a34E1e604D8a55405172C0717B17F7631d5f265
///   Arb:  0x2889B9b5Bbb92ecF1bCf9E1D29EBb211b147b6E6
///   Base: 0xb18792Ba1dbd677EB300660304E9E71E372DA421
///   BSC:  0xF81805E9034f4F6B3D639517Cf4760D2e924Fc39
contract AddSolvers is Script {
    function run() external {
        uint256 adminPk = vm.envUint("ADMIN_PK");
        address admin = vm.addr(adminPk);
        address settlementAddr = vm.envAddress("SETTLEMENT_ADDR");
        address solverToAdd = vm.envAddress("SOLVER_TO_ADD");

        Settlement settlement = Settlement(payable(settlementAddr));

        console2.log("=== AddSolver ===");
        console2.log("Settlement:", settlementAddr);
        console2.log("Admin:", admin);
        console2.log("Chain ID:", block.chainid);
        console2.log("Solver:", solverToAdd);

        if (settlement.isSolver(solverToAdd)) {
            console2.log("Solver already added, skipping.");
            return;
        }

        vm.startBroadcast(adminPk);
        settlement.addSolver(solverToAdd);
        vm.stopBroadcast();

        console2.log("Solver added successfully.");
    }
}
