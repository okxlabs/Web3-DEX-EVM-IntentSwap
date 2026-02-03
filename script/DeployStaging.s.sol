// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "forge-std/Script.sol";
import "forge-std/StdJson.sol";

import "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";

import "../src/Settlement.sol";
import "../test/mocks/MockAuthentication.sol";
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

        // Deploy MockAuthentication
        MockAuthentication auth = new MockAuthentication();

        // Deploy ProxyAdmin for managing the Settlement proxy
        ProxyAdmin proxyAdmin = new ProxyAdmin();

        // Deploy Settlement implementation
        Settlement settlementImpl = new Settlement(auth, address(approveProxy));

        // Deploy TransparentUpgradeableProxy with Settlement as implementation
        // No initialization data needed as Settlement constructor handles setup
        TransparentUpgradeableProxy settlementProxy = new TransparentUpgradeableProxy(
            address(settlementImpl),
            address(proxyAdmin),
            "" // no initialization call
        );

        // Get the proxy address as Settlement interface
        address settlementAddr = address(settlementProxy);

        // Allow Settlement proxy to use ApproveProxy
        approveProxy.addProxy(settlementAddr);

        // Add solver to authentication
        auth.addSolver(solver);

        vm.stopBroadcast();

        // Write deployment addresses to JSON
        string memory outPath = vm.envOr("DEPLOY_OUT", string("deployments/eth_stg.json"));
        string memory obj = "eth_stg";
        vm.serializeAddress(obj, "auth", address(auth));
        vm.serializeAddress(obj, "tokenApprove", address(tokenApprove));
        vm.serializeAddress(obj, "approveProxy", address(approveProxy));
        vm.serializeAddress(obj, "proxyAdmin", address(proxyAdmin));
        vm.serializeAddress(obj, "settlementImpl", address(settlementImpl));
        vm.serializeAddress(obj, "settlement", settlementAddr);
        vm.serializeAddress(obj, "tokenA", WETH);
        vm.serializeAddress(obj, "tokenB", USDT);
        string memory json = vm.serializeAddress(obj, "solver", solver);
        if (trader != address(0)) {
            json = vm.serializeAddress(obj, "trader", trader);
        }
        vm.writeJson(json, outPath);

        console2.log("Deployed (eth_stg):");
        console2.log("  auth             ", address(auth));
        console2.log("  tokenApprove     ", address(tokenApprove));
        console2.log("  approveProxy     ", address(approveProxy));
        console2.log("  proxyAdmin       ", address(proxyAdmin));
        console2.log("  settlementImpl   ", address(settlementImpl));
        console2.log("  settlement(proxy)", settlementAddr);
        console2.log("  tokenA (WETH)    ", WETH);
        console2.log("  tokenB (USDT)    ", USDT);
        console2.log("  solver           ", solver);
        if (trader != address(0)) console2.log("  trader           ", trader);
        console2.log("Wrote JSON to:", outPath);
    }
}
