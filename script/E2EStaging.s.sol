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
/// @notice Executes 3 types of E2E transactions on ETH mainnet staging environment:
///         1. Order without commission
///         2. Order with commission (1% referral fee)
///         3. Order with commission + solver fee (0.5% each, 1% total)
/// @dev All orders: sell WETH -> buy USDT, fromAmount = 0.0000001 ether, minReturn = 0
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
        address settlement;
        address solver;
        address tokenApprove;
    }

    // ============ State ============

    Deployments public deploy;
    uint256 public traderPk;
    address public trader;
    uint256 public solverPk;
    address public solverAddr;

    // ============ Main Entry ============

    function run() external {
        // Load deployment addresses
        string memory json = vm.readFile("deployments/eth_stg.json");
        deploy.approveProxy = json.readAddress(".approveProxy");
        deploy.settlement = json.readAddress(".settlement");
        deploy.solver = json.readAddress(".solver");
        deploy.tokenApprove = json.readAddress(".tokenApprove");

        // Load private keys - both trader and solver use the same key for staging
        traderPk = vm.envUint("PK");
        trader = vm.addr(traderPk);
        solverPk = traderPk; // Same account acts as both trader and solver
        solverAddr = trader;

        console2.log("=== E2E Staging Configuration ===");
        console2.log("Settlement:", deploy.settlement);
        console2.log("ApproveProxy:", deploy.approveProxy);
        console2.log("TokenApprove:", deploy.tokenApprove);
        console2.log("Trader/Solver:", trader);
        console2.log("WETH:", WETH);
        console2.log("USDT:", USDT);
        console2.log("");

        // Check and setup approvals
        _ensureApprovals();

        // Execute 3 types of orders
        console2.log("=== Executing Order 1: Without Commission ===");
        _executeOrderWithoutCommission();

        console2.log("");
        console2.log("=== Executing Order 2: With Commission ===");
        _executeOrderWithCommission();

        console2.log("");
        console2.log("=== Executing Order 3: Commission + Solver Fee ===");
        _executeOrderWithSolverFee();

        console2.log("");
        console2.log("=== All E2E transactions completed ===");
    }

    // ============ Setup Functions ============

    /// @notice Ensure trader has approved TokenApprove to spend WETH
    function _ensureApprovals() internal {
        IERC20 weth = IERC20(WETH);
        uint256 allowance = weth.allowance(trader, deploy.tokenApprove);
        uint256 balance = weth.balanceOf(trader);

        console2.log("Trader WETH balance:", balance);
        console2.log("Trader WETH allowance to TokenApprove:", allowance);

        // Need at least 0.0000003 ether for 3 orders (0.0000001 ether each)
        uint256 requiredAmount = 0.0000003 ether;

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

    /// @notice Execute order without commission
    function _executeOrderWithoutCommission() internal {
        uint256 fromAmount = 0.0000001 ether; // 0.0000001 ether = 100000000000 wei (1e11)
        uint256 toAmount = 0; // minReturn = 0

        // Build order data
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, new OrderLib.CommissionInfo[](0));

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, new OrderLib.CommissionInfo[](0), _noSolverFee());

        // Build Uniswap interaction
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(fromAmount);

        // Execute settlement
        _settle(1, trades, interactions);

        console2.log("Order 1 (no commission) executed successfully");
    }

    /// @notice Execute order with commission (1% to referral)
    function _executeOrderWithCommission() internal {
        uint256 fromAmount = 0.0000001 ether; // 0.0000001 ether = 100000000000 wei (1e11)
        uint256 toAmount = 0; // minReturn = 0

        // Commission: 1% (10_000_000 in 1e9 precision) from fromToken, ToB mode
        OrderLib.CommissionInfo[] memory commissionInfos = new OrderLib.CommissionInfo[](1);
        commissionInfos[0] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: address(0xDeaD), // referral address
            flag: FROM_TOKEN_COMMISSION | IS_TO_B // fromToken commission, ToB mode
        });

        // Build order data
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, commissionInfos);

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, commissionInfos, _noSolverFee());

        // Build Uniswap interaction (swap net amount after commission)
        uint256 commission = (fromAmount * 10_000_000) / COMMISSION_DENOM; // 1% = 10 wei
        uint256 netFromAmount = fromAmount - commission;
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(netFromAmount);

        // Execute settlement
        _settle(2, trades, interactions);

        console2.log("Order 2 (with 1% commission) executed successfully");
        console2.log("  Commission:", commission, "wei WETH to 0xDeaD");
    }

    /// @notice Execute order with both commission fee and solver fee
    /// @dev Commission fee (0.5% referral) + Solver fee (0.5%) = 1% total from fromToken
    function _executeOrderWithSolverFee() internal {
        uint256 fromAmount = 0.0000001 ether; // 0.0000001 ether = 100000000000 wei (1e11)
        uint256 toAmount = 0; // minReturn = 0

        // Commission: 0.5% (5_000_000 in 1e9 precision) from fromToken, ToB mode
        // Note: commission and solver fee must use same direction (both fromToken here)
        OrderLib.CommissionInfo[] memory commissionInfos = new OrderLib.CommissionInfo[](1);
        commissionInfos[0] = OrderLib.CommissionInfo({
            feePercent: 5_000_000, // 0.5%
            referrerWalletAddress: address(0xDeaD), // referral address
            flag: FROM_TOKEN_COMMISSION | IS_TO_B // fromToken commission, ToB mode
        });

        // Solver fee: 0.5% (5_000_000 in 1e9 precision) from fromToken
        TradeLib.SolverFeeInfo memory solverFeeInfo = TradeLib.SolverFeeInfo({
            feePercent: 5_000_000, // 0.5%
            solverAddr: solverAddr, // solver receives the fee
            flag: FROM_TOKEN_COMMISSION | IS_TO_B // fromToken fee, ToB mode
        });

        // Build order data with commission (commission is part of signed order)
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, commissionInfos);

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade with both commission and solver fee
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, commissionInfos, solverFeeInfo);

        // Build Uniswap interaction (swap net amount after commission + solver fee)
        uint256 commission = (fromAmount * 5_000_000) / COMMISSION_DENOM; // 0.5%
        uint256 solverFee = (fromAmount * 5_000_000) / COMMISSION_DENOM; // 0.5%
        uint256 netFromAmount = fromAmount - commission - solverFee;
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(netFromAmount);

        // Execute settlement
        _settle(3, trades, interactions);

        console2.log("Order 3 (with commission + solver fee) executed successfully");
        console2.log("  Commission:", commission, "wei WETH to 0xDeaD");
        console2.log("  Solver fee:", solverFee, "wei WETH to", solverAddr);
    }

    // ============ Helper Functions ============

    function _buildOrder(
        uint256 fromTokenAmount,
        uint256 toTokenAmount,
        OrderLib.CommissionInfo[] memory commissionInfos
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
        order.appData = bytes32(0);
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

    function _settle(uint256 settleId, TradeLib.Data[] memory trades, InteractionLib.Data[][3] memory interactions)
        internal
    {
        Settlement settlement = Settlement(payable(deploy.settlement));

        // tokens: [WETH, USDT, WETH, USDT] - duplicated for proper indexing
        IERC20[] memory tokens = new IERC20[](4);
        tokens[0] = IERC20(WETH);
        tokens[1] = IERC20(USDT);
        tokens[2] = IERC20(WETH);
        tokens[3] = IERC20(USDT);

        // clearing prices: [0.000232, 0.0000001, 0.000232, 0.0000001]
        // In 1e18 precision:
        // 0.000232 = 232000000000000 (232 * 1e12)
        // 0.0000001 = 100000000000 (1e11)
        uint256[] memory prices = new uint256[](4);
        prices[0] = 0.000230 * 1e6; // 0.000232 * 1e18 = 2.32e14
        prices[1] = 100000000000; // 0.0000001 * 1e18 = 1e11
        prices[2] = 0.000230 * 1e6; // 0.000232 * 1e18 = 2.32e14
        prices[3] = 100000000000; // 0.0000001 * 1e18

        SettlementTypes.SurplusFeeInfo memory surplusFeeInfo =
            SettlementTypes.SurplusFeeInfo({feePercent: 0, trimReceiver: address(0), flag: 0});

        vm.startBroadcast(solverPk);
        settlement.settle(settleId, tokens, prices, trades, interactions, surplusFeeInfo);
        vm.stopBroadcast();
    }
}
