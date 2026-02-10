// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import "../src/AllowListAuthentication.sol";

/// @title AllowListAuthentication Tests
/// @notice Tests for solver management and access control.
contract AllowListAuthenticationTest is Test {
    AllowListAuthentication public auth;

    address public manager = address(0x1);
    address public solver1 = address(0x2);
    address public solver2 = address(0x3);
    address public nonManager = address(0x4);

    event ManagerChanged(address newManager, address oldManager);
    event SolverAdded(address solver);
    event SolverRemoved(address solver);

    function setUp() public {
        auth = new AllowListAuthentication();
        auth.initializeManager(manager);
    }

    // ============ initializeManager Tests ============

    function test_initializeManager_setsManager() public view {
        assertEq(auth.manager(), manager);
    }

    function test_initializeManager_cannotReinitialize() public {
        vm.expectRevert("Initializable: initialized");
        auth.initializeManager(nonManager);
    }

    function test_initializeManager_emitsEvent() public {
        AllowListAuthentication newAuth = new AllowListAuthentication();
        vm.expectEmit(true, true, true, true);
        emit ManagerChanged(manager, address(0));
        newAuth.initializeManager(manager);
    }

    // ============ setManager Tests ============

    function test_setManager_byManager() public {
        vm.prank(manager);
        vm.expectEmit(true, true, true, true);
        emit ManagerChanged(solver1, manager);
        auth.setManager(solver1);

        assertEq(auth.manager(), solver1);
    }

    function test_setManager_revertIfNotManagerOrOwner() public {
        vm.prank(nonManager);
        vm.expectRevert("not authorized");
        auth.setManager(solver1);
    }

    // ============ addSolver Tests ============

    function test_addSolver_byManager() public {
        vm.prank(manager);
        vm.expectEmit(true, true, true, true);
        emit SolverAdded(solver1);
        auth.addSolver(solver1);

        assertTrue(auth.isSolver(solver1));
    }

    function test_addSolver_revertIfNotManager() public {
        vm.prank(nonManager);
        vm.expectRevert("caller not manager");
        auth.addSolver(solver1);
    }

    function test_addSolver_idempotent() public {
        vm.startPrank(manager);
        auth.addSolver(solver1);
        auth.addSolver(solver1); // Should not revert
        vm.stopPrank();

        assertTrue(auth.isSolver(solver1));
    }

    function test_addSolver_multiplesolvers() public {
        vm.startPrank(manager);
        auth.addSolver(solver1);
        auth.addSolver(solver2);
        vm.stopPrank();

        assertTrue(auth.isSolver(solver1));
        assertTrue(auth.isSolver(solver2));
    }

    // ============ removeSolver Tests ============

    function test_removeSolver_byManager() public {
        vm.startPrank(manager);
        auth.addSolver(solver1);
        assertTrue(auth.isSolver(solver1));

        vm.expectEmit(true, true, true, true);
        emit SolverRemoved(solver1);
        auth.removeSolver(solver1);
        vm.stopPrank();

        assertFalse(auth.isSolver(solver1));
    }

    function test_removeSolver_revertIfNotManager() public {
        vm.prank(manager);
        auth.addSolver(solver1);

        vm.prank(nonManager);
        vm.expectRevert("caller not manager");
        auth.removeSolver(solver1);
    }

    function test_removeSolver_idempotent() public {
        vm.startPrank(manager);
        auth.addSolver(solver1);
        auth.removeSolver(solver1);
        auth.removeSolver(solver1); // Should not revert
        vm.stopPrank();

        assertFalse(auth.isSolver(solver1));
    }

    // ============ isSolver Tests ============

    function test_isSolver_returnsFalseForNonSolver() public view {
        assertFalse(auth.isSolver(nonManager));
    }

    function test_isSolver_returnsTrueAfterAdd() public {
        vm.prank(manager);
        auth.addSolver(solver1);
        assertTrue(auth.isSolver(solver1));
    }

    function test_isSolver_returnsFalseAfterRemove() public {
        vm.startPrank(manager);
        auth.addSolver(solver1);
        auth.removeSolver(solver1);
        vm.stopPrank();

        assertFalse(auth.isSolver(solver1));
    }
}
