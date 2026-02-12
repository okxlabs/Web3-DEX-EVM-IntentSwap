// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "forge-std/Script.sol";
import "forge-std/StdJson.sol";

import "../src/Settlement.sol";
import "../test/mocks/TokenApprove.sol";
import "../test/mocks/TokenApproveProxy.sol";

/// @notice Deploy staging stack for ETH chain testing.
/// @dev Uses TransparentUpgradeableProxy for Settlement.
///      Uses TokenApprove + TokenApproveProxy instead of MockTokenApproveProxy.
///      Uses real WETH and USDT addresses on ETH mainnet.
contract DeployStaging is Script {
    using stdJson for string;

    // ETH Mainnet token addresses
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;

    function run() external {
        uint256 deployerPk = vm.envUint("PK");
        address deployer = vm.addr(deployerPk);
        address solver = vm.envOr("SOLVER", deployer);
        address trader = vm.envOr("TRADER", address(0));

        vm.startBroadcast(deployerPk);

        // Deploy TokenApproveProxy first
        TokenApproveProxy approveProxy = new TokenApproveProxy();

        // Deploy TokenApprove with proxy address
        TokenApprove tokenApprove = new TokenApprove(address(approveProxy));

        // Configure TokenApproveProxy to point to TokenApprove
        approveProxy.setTokenApprove(address(tokenApprove));

        // Deploy Settlement (not upgradeable; uses constructor + immutables)
        Settlement settlement = new Settlement(address(approveProxy));
        address settlementAddr = address(settlement);

        // Allow Settlement proxy to use ApproveProxy
        approveProxy.addProxy(settlementAddr);

        // Add solver to Settlement allowlist
        settlement.addSolver(solver);

        vm.stopBroadcast();

        // Write deployment addresses to JSON
        string memory outPath = vm.envOr("DEPLOY_OUT", string("deployments/eth_stg.json"));
        string memory obj = "eth_stg";
        vm.serializeAddress(obj, "tokenApprove", address(tokenApprove));
        vm.serializeAddress(obj, "approveProxy", address(approveProxy));
        vm.serializeAddress(obj, "settlement", settlementAddr);
        vm.serializeAddress(obj, "tokenA", WETH);
        vm.serializeAddress(obj, "tokenB", USDT);
        string memory json = vm.serializeAddress(obj, "solver", solver);
        if (trader != address(0)) {
            json = vm.serializeAddress(obj, "trader", trader);
        }
        vm.writeJson(json, outPath);

        console2.log("Deployed (eth_stg):");
        console2.log("  tokenApprove     ", address(tokenApprove));
        console2.log("  approveProxy     ", address(approveProxy));
        console2.log("  settlement       ", settlementAddr);
        console2.log("  tokenA (WETH)    ", WETH);
        console2.log("  tokenB (USDT)    ", USDT);
        console2.log("  solver           ", solver);
        if (trader != address(0)) console2.log("  trader           ", trader);
        console2.log("Wrote JSON to:", outPath);
    }
}
