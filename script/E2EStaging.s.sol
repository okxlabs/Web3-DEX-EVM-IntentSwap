// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.24;

import "forge-std/Script.sol";
import "forge-std/StdJson.sol";

import "../src/Settlement.sol";
import "../src/libraries/OrderLib.sol";
import "../src/libraries/TradeLib.sol";
import "../src/libraries/InteractionLib.sol";
import "../src/libraries/FeeLib.sol";
import "../src/libraries/SettlementTypes.sol";

/// @title E2E Staging Script
/// @notice Executes 2 E2E transactions on ETH mainnet staging environment:
///         1. Successful settlement (order without commission, minReturn = 0)
///         2. Failed settlement (order with unrealistic minReturn, reverts with "limit price not respected")
/// @dev All swap orders: sell WETH -> buy USDT, fromAmount = 0.0000001 ether
///      Solver provides Uniswap V3 interaction to swap WETH for USDT
contract E2EStaging is Script {
    using stdJson for string;

    // ============ Constants ============

    // Fee precision (1e9)
    uint256 private constant COMMISSION_DENOM = 1e9;
    uint256 private constant FROM_TOKEN_COMMISSION = 1 << 255;
    uint256 private constant TO_TOKEN_COMMISSION = 1 << 254;
    uint256 private constant IS_TO_B = 1 << 253;

    // Uniswap V3 SwapRouter on ETH mainnet
    address constant UNISWAP_V3_ROUTER = 0xE592427A0AEce92De3Edee1F18E0157C05861564;

    // Token addresses (ETH mainnet)
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;

    // ============ Deployment Addresses ============

    struct Deployments {
        address approveProxy;
        address dexRouter;
        address settlement;
        address solver;
        address surplusfeeReceiver;
        address tokenApprove;
    }

    // ============ State ============

    Deployments public deploy;
    uint256 public traderPk;
    address public trader;
    uint256 public solverPk;
    address public solverAddr;

    // ============ Main Entry ============

    /// @notice Shared initialization for all entry points
    function _init() internal {
        // Load deployment addresses
        string memory json = vm.readFile("deployments/eth_stg.json");
        deploy.approveProxy = json.readAddress(".approveProxy");
        deploy.dexRouter = json.readAddress(".dexRouter");
        deploy.settlement = json.readAddress(".settlement");
        deploy.solver = json.readAddress(".solver");
        deploy.surplusfeeReceiver = json.readAddress(".surplusfee_receiver");
        deploy.tokenApprove = json.readAddress(".tokenApprove");

        // Load private keys - trader and solver use separate keys
        traderPk = vm.envUint("PK");
        trader = vm.addr(traderPk);
        solverPk = vm.envUint("SOLVER_PK");
        solverAddr = vm.addr(solverPk);

        console2.log("=== E2E Staging Configuration ===");
        console2.log("Settlement:", deploy.settlement);
        console2.log("Trader:", trader);
        console2.log("Solver:", solverAddr);
        console2.log("");
    }

    /// @notice Entry point: execute both successful and failed settlements
    function run() external {
        _init();
        _ensureApprovals();

        console2.log("=== Executing Order 1: Successful Settlement ===");
        _executeSuccessfulSettlement();

        console2.log("");
        console2.log("=== Executing Order 2: Failed Settlement ===");
        _executeFailedSettlement();

        console2.log("");
        console2.log("=== All 2 E2E transactions completed ===");
    }

    /// @notice Entry point: only successful settlement (use with --broadcast)
    function runSuccess() external {
        _init();
        _ensureApprovals();

        console2.log("=== Executing Successful Settlement ===");
        _executeSuccessfulSettlement();
        console2.log("=== Done ===");
    }

    /// @notice Entry point: only failed settlement (use with --broadcast --skip-simulation)
    function runFailed() external {
        _init();

        console2.log("=== Executing Failed Settlement ===");
        _executeFailedSettlement();
        console2.log("=== Done ===");
    }

    // ============ Setup Functions ============

    /// @notice Ensure trader has approved TokenApprove to spend WETH
    function _ensureApprovals() internal {
        IERC20 weth = IERC20(WETH);
        uint256 allowance = weth.allowance(trader, deploy.tokenApprove);
        uint256 balance = weth.balanceOf(trader);

        console2.log("Trader WETH balance:", balance);
        console2.log("Trader WETH allowance to TokenApprove:", allowance);

        // Need at least 0.0000001 ether for 1 successful swap order
        // The failed order will revert before transferring tokens
        uint256 requiredAmount = 0.0000001 ether;

        require(balance >= requiredAmount, "Insufficient WETH balance");

        if (allowance < requiredAmount) {
            console2.log("Approving TokenApprove to spend WETH...");
            vm.startBroadcast(traderPk);
            weth.approve(deploy.tokenApprove, type(uint256).max);
            vm.stopBroadcast();
            console2.log("Approval completed");
        } else {
            console2.log("Sufficient allowance already exists");
        }
        console2.log("");
    }

    // ============ Order Execution Functions ============

    /// @notice Execute a successful settlement (no commission, minReturn = 0)
    function _executeSuccessfulSettlement() internal {
        uint256 fromAmount = 0.0000001 ether; // 1e11 wei
        uint256 toAmount = 0; // minReturn = 0, any output is accepted

        // Build order data
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, new OrderLib.CommissionInfo[](0), bytes32(0));

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, new OrderLib.CommissionInfo[](0), _noSolverFee());

        // Build Uniswap interaction
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(fromAmount);

        // Execute settlement
        _settle(1, trades, interactions, _noSurplusFee());

        console2.log("Order 1 (successful settlement) executed successfully");
    }

    /// @notice Execute a settlement that will revert
    /// @dev Sets toTokenAmount to an impossibly high value (1e18 USDT = 1e12 USD).
    ///      The clearing price check will fail:
    ///      require(fromTokenAmount * fromPrice >= toTokenAmount * toPrice)
    ///      => 1e11 * 200 >= 1e18 * 1e11 => 2e13 >= 1e29 => REVERT "limit price not respected"
    function _executeFailedSettlement() internal {
        uint256 fromAmount = 0.0000001 ether; // 1e11 wei
        uint256 toAmount = 1e18; // unrealistic minReturn: 1e18 USDT (1e12 USD)

        // Build order with unrealistic minReturn (use unique appData to avoid collision)
        OrderLib.Data memory order = _buildOrder(
            fromAmount, toAmount, new OrderLib.CommissionInfo[](0), bytes32(uint256(0xdead))
        );

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, new OrderLib.CommissionInfo[](0), _noSolverFee());

        // Build Uniswap interaction (same as normal, but settlement will revert before swap matters)
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(fromAmount);

        // This will revert on-chain with "limit price not respected"
        // try/catch prevents script from halting; --skip-simulation forces broadcast
        vm.startBroadcast(solverPk);
        try Settlement(payable(deploy.settlement)).settle(
            2, _buildTokens(), _buildPrices(), trades, interactions, _noSurplusFee()
        ) {
            console2.log("  ERROR: settlement should have reverted but did not!");
        } catch Error(string memory reason) {
            console2.log("  Settlement reverted as expected:", reason);
        } catch (bytes memory) {
            console2.log("  Settlement reverted with low-level error");
        }
        vm.stopBroadcast();
    }

    // ============ Helper Functions ============

    function _buildOrder(
        uint256 fromTokenAmount,
        uint256 toTokenAmount,
        OrderLib.CommissionInfo[] memory commissionInfos,
        bytes32 appData
    )
        internal
        view
        returns (OrderLib.Data memory order)
    {
        order.fromTokenAddress = IERC20(WETH);
        order.toTokenAddress = IERC20(USDT);
        order.receiver = address(0); // same as owner
        order.fromTokenAmount = fromTokenAmount;
        order.toTokenAmount = toTokenAmount;
        order.validTo = uint32(block.timestamp + 1 hours);
        order.appData = appData;
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = false;
        order.owner = trader;
        order.commissionInfos = commissionInfos;
    }

    function _signOrder(OrderLib.Data memory order, uint256 privateKey) internal view returns (bytes memory) {
        Settlement settlement = Settlement(payable(deploy.settlement));
        bytes32 orderDigest = OrderLib.hash(order, settlement.domainSeparator());

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderDigest);
        return abi.encodePacked(r, s, v);
    }

    function _buildTrade(
        OrderLib.Data memory order,
        bytes memory signature,
        OrderLib.CommissionInfo[] memory commissionInfos,
        TradeLib.SolverFeeInfo memory solverFeeInfo
    ) internal pure returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = 2; // WETH
        trade.toTokenAddressIndex = 3; // USDT
        trade.receiver = order.receiver;
        trade.fromTokenAmount = order.fromTokenAmount;
        trade.toTokenAmount = order.toTokenAmount;
        trade.validTo = order.validTo;
        trade.appData = order.appData;
        trade.owner = order.owner;
        trade.flags = 0; // EXACT_IN + fill-or-kill + EIP-712
        trade.executedAmount = order.fromTokenAmount;
        trade.commissionInfos = commissionInfos;
        trade.signature = signature;
        trade.solverFeeInfo = solverFeeInfo;
    }

    function _noSolverFee() internal pure returns (TradeLib.SolverFeeInfo memory) {
        return TradeLib.SolverFeeInfo({feePercent: 0, solverAddr: address(0), flag: 0});
    }

    function _noSurplusFee() internal pure returns (SettlementTypes.SurplusFeeInfo memory) {
        return SettlementTypes.SurplusFeeInfo({feePercent: 0, trimReceiver: address(0), flag: 0});
    }

    function _buildTokens() internal pure returns (IERC20[] memory tokens) {
        tokens = new IERC20[](4);
        tokens[0] = IERC20(WETH);
        tokens[1] = IERC20(USDT);
        tokens[2] = IERC20(WETH);
        tokens[3] = IERC20(USDT);
    }

    function _buildPrices() internal pure returns (uint256[] memory prices) {
        prices = new uint256[](4);
        prices[0] = 0.000200 * 1e6; // WETH clearing price (~$2000)
        prices[1] = 100000000000; // USDT clearing price (1e11)
        prices[2] = 0.000200 * 1e6; // WETH clearing price (~$2000)
        prices[3] = 100000000000; // USDT clearing price (1e11)
    }

    function _buildUniswapInteraction(uint256 amountIn)
        internal
        view
        returns (InteractionLib.Data[][3] memory interactions)
    {
        // Pre-swap: approve WETH to Uniswap V3 Router
        interactions[0] = new InteractionLib.Data[](1);
        interactions[0][0] = InteractionLib.Data({
            target: WETH,
            value: 0,
            callData: abi.encodeWithSignature("approve(address,uint256)", UNISWAP_V3_ROUTER, amountIn)
        });

        // Swap: WETH -> USDT via Uniswap V3
        // Use exactInputSingle for direct swap
        // struct ExactInputSingleParams {
        //     address tokenIn;
        //     address tokenOut;
        //     uint24 fee;
        //     address recipient;
        //     uint256 deadline;
        //     uint256 amountIn;
        //     uint256 amountOutMinimum;
        //     uint160 sqrtPriceLimitX96;
        // }
        interactions[1] = new InteractionLib.Data[](1);
        interactions[1][0] = InteractionLib.Data({
            target: UNISWAP_V3_ROUTER,
            value: 0,
            callData: abi.encodeWithSignature(
                "exactInputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))",
                WETH, // tokenIn
                USDT, // tokenOut
                uint24(3000), // fee tier 0.3%
                deploy.settlement, // recipient
                block.timestamp + 1 hours, // deadline
                amountIn, // amountIn
                uint256(0), // amountOutMinimum = 0
                uint160(0) // sqrtPriceLimitX96 = 0 (no limit)
            )
        });

        // Post-swap: empty
        interactions[2] = new InteractionLib.Data[](0);
    }

    function _settle(
        uint256 settleId,
        TradeLib.Data[] memory trades,
        InteractionLib.Data[][3] memory interactions,
        SettlementTypes.SurplusFeeInfo memory surplusFeeInfo
    ) internal {
        vm.startBroadcast(solverPk);
        Settlement(payable(deploy.settlement)).settle(
            settleId, _buildTokens(), _buildPrices(), trades, interactions, surplusFeeInfo
        );
        vm.stopBroadcast();
    }
}
