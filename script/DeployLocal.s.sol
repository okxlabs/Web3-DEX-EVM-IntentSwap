// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "forge-std/Script.sol";
import "forge-std/StdJson.sol";

import "../src/Settlement.sol";
import "../test/mocks/MockAuthentication.sol";
import "../test/mocks/MockTokenApproveProxy.sol";
import "../test/mocks/MockERC20.sol";

/// @notice Deploy local stack for Anvil testing.
/// @dev Mirrors `SettlementTest.setUp()` but as a broadcastable script.
contract DeployLocal is Script {
    using stdJson for string;

    function run() external {
        uint256 deployerPk = vm.envUint("ANVIL_DEPLOYER_PK");
        address solver = vm.envOr("ANVIL_SOLVER", vm.addr(deployerPk));

        vm.startBroadcast(deployerPk);

        // Mocks
        MockAuthentication auth = new MockAuthentication();
        MockTokenApproveProxy approveProxy = new MockTokenApproveProxy();

        // Core
        Settlement settlement = new Settlement(auth, address(approveProxy));

        // Allow solver to call settle()
        auth.addSolver(solver);

        // Tokens
        MockERC20 tokenA = new MockERC20("Token A", "TKA", 18);
        MockERC20 tokenB = new MockERC20("Token B", "TKB", 18);

        // Fund: trader gets fromToken; Settlement holds buyToken for payouts (and surplus)
        address trader = vm.envOr("ANVIL_TRADER", address(0));
        if (trader != address(0)) {
            tokenA.mint(trader, 1000 ether);
        }
        tokenB.mint(address(settlement), 2000 ether);

        vm.stopBroadcast();

        // Write deployment addresses to JSON for the Node E2E script.
        // Default path: ./deployments/anvil.json (relative to repo root)
        string memory outPath = vm.envOr("DEPLOY_OUT", string("deployments/anvil.json"));
        // Foundry's JSON serialization uses an object key, not a prior JSON string.
        string memory obj = "anvil";
        vm.serializeAddress(obj, "auth", address(auth));
        vm.serializeAddress(obj, "approveProxy", address(approveProxy));
        vm.serializeAddress(obj, "settlement", address(settlement));
        vm.serializeAddress(obj, "tokenA", address(tokenA));
        string memory json = vm.serializeAddress(obj, "tokenB", address(tokenB));
        json = vm.serializeAddress(obj, "solver", solver);
        if (trader != address(0)) {
            json = vm.serializeAddress(obj, "trader", trader);
        }
        vm.writeJson(json, outPath);

        console2.log("Deployed (anvil):");
        console2.log("  auth           ", address(auth));
        console2.log("  approveProxy   ", address(approveProxy));
        console2.log("  settlement     ", address(settlement));
        console2.log("  tokenA         ", address(tokenA));
        console2.log("  tokenB         ", address(tokenB));
        console2.log("  solver         ", solver);
        if (trader != address(0)) console2.log("  trader         ", trader);
        console2.log("Wrote JSON to:", outPath);
    }
}

