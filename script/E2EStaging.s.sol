// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "forge-std/Script.sol";
import "forge-std/StdJson.sol";

import "../src/Settlement.sol";
import "../src/libraries/OrderLib.sol";
import "../src/libraries/TradeLib.sol";
import "../src/libraries/InteractionLib.sol";
import "../src/libraries/FeeLib.sol";
import "../src/libraries/SettlementTypes.sol";

/// @title E2E Staging Script
/// @notice Executes 5 types of E2E transactions on ETH mainnet staging environment:
///         1. Order without commission
///         2. Order with commission (1% referral fee)
///         3. Order with commission + solver fee (0.5% each, 1% total)
///         4. Order with surplus fee (triggers SurplusFeePaid event)
///         5. Order invalidation (triggers OrderInvalidated event)
/// @dev All swap orders: sell WETH -> buy USDT, fromAmount = 0.0000001 ether, minReturn = 0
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

    function run() external {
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
        console2.log("ApproveProxy:", deploy.approveProxy);
        console2.log("TokenApprove:", deploy.tokenApprove);
        console2.log("DexRouter:", deploy.dexRouter);
        console2.log("SurplusFeeReceiver:", deploy.surplusfeeReceiver);
        console2.log("Trader:", trader);
        console2.log("Solver:", solverAddr);
        console2.log("WETH:", WETH);
        console2.log("USDT:", USDT);
        console2.log("");

        // Check and setup approvals
        _ensureApprovals();

        // Execute 5 types of E2E scenarios
        console2.log("=== Executing Order 1: Without Commission ===");
        _executeOrderWithoutCommission();

        console2.log("");
        console2.log("=== Executing Order 2: With Commission ===");
        _executeOrderWithCommission();

        console2.log("");
        console2.log("=== Executing Order 3: Commission + Solver Fee ===");
        _executeOrderWithSolverFee();

        console2.log("");
        console2.log("=== Executing Order 4: With Surplus Fee ===");
        _executeOrderWithSurplusFee();

        console2.log("");
        console2.log("=== Executing Order 5: Order Invalidation ===");
        _executeOrderInvalidation();

        console2.log("");
        console2.log("=== All 5 E2E transactions completed ===");
    }

    // ============ Setup Functions ============

    /// @notice Ensure trader has approved TokenApprove to spend WETH
    function _ensureApprovals() internal {
        IERC20 weth = IERC20(WETH);
        uint256 allowance = weth.allowance(trader, deploy.tokenApprove);
        uint256 balance = weth.balanceOf(trader);

        console2.log("Trader WETH balance:", balance);
        console2.log("Trader WETH allowance to TokenApprove:", allowance);

        // Need at least 0.0000004 ether for 4 swap orders (0.0000001 ether each)
        // Order 5 (invalidation) does not require WETH
        uint256 requiredAmount = 0.0000004 ether;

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
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, new OrderLib.CommissionInfo[](0), bytes32(0));

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, new OrderLib.CommissionInfo[](0), _noSolverFee());

        // Build Uniswap interaction
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(fromAmount);

        // Execute settlement (no surplus fee)
        _settle(1, trades, interactions, _noSurplusFee());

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
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, commissionInfos, bytes32(0));

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, commissionInfos, _noSolverFee());

        // Build Uniswap interaction (swap net amount after commission)
        uint256 commission = (fromAmount * 10_000_000) / COMMISSION_DENOM; // 1% = 10 wei
        uint256 netFromAmount = fromAmount - commission;
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(netFromAmount);

        // Execute settlement (no surplus fee)
        _settle(2, trades, interactions, _noSurplusFee());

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
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, commissionInfos, bytes32(0));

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

        // Execute settlement (no surplus fee)
        _settle(3, trades, interactions, _noSurplusFee());

        console2.log("Order 3 (with commission + solver fee) executed successfully");
        console2.log("  Commission:", commission, "wei WETH to 0xDeaD");
        console2.log("  Solver fee:", solverFee, "wei WETH to", solverAddr);
    }

    /// @notice Execute order that triggers SurplusFeePaid event
    /// @dev Uses a low clearing price so Uniswap output exceeds payout, creating surplus.
    ///      The surplus is split between user and trimReceiver per surplusFeeInfo.
    function _executeOrderWithSurplusFee() internal {
        uint256 fromAmount = 0.0000001 ether; // 1e11 wei
        uint256 toAmount = 0; // minReturn = 0

        // Build order (no commission to keep it simple; use unique appData to avoid "order filled")
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, new OrderLib.CommissionInfo[](0), bytes32(uint256(4)));

        // Sign order
        bytes memory signature = _signOrder(order, traderPk);

        // Build trade
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _buildTrade(order, signature, new OrderLib.CommissionInfo[](0), _noSolverFee());

        // Build Uniswap interaction (full amount)
        InteractionLib.Data[][3] memory interactions = _buildUniswapInteraction(fromAmount);

        // Surplus fee: 50% of surplus to trimReceiver (surplusfee_receiver)
        SettlementTypes.SurplusFeeInfo memory surplusFeeInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 5e8, // 50% of surplus
            trimReceiver: deploy.surplusfeeReceiver,
            flag: 0
        });

        // Execute settlement with surplus fee
        _settle(4, trades, interactions, surplusFeeInfo);

        console2.log("Order 4 (with surplus fee) executed successfully");
        console2.log("  SurplusFee: 50% to", deploy.surplusfeeReceiver);
    }

    /// @notice Invalidate an order (triggers OrderInvalidated event)
    /// @dev Creates an order, computes its UID, then calls invalidateOrder() from the owner.
    ///      No actual settlement occurs — the order is simply marked as fully filled (type(uint256).max).
    function _executeOrderInvalidation() internal {
        uint256 fromAmount = 0.0000001 ether;
        uint256 toAmount = 0;

        // Build order (any valid order works for invalidation; use unique appData)
        OrderLib.Data memory order = _buildOrder(fromAmount, toAmount, new OrderLib.CommissionInfo[](0), bytes32(uint256(5)));

        // Compute order UID: abi.encodePacked(orderDigest, owner, validTo)
        Settlement settlement = Settlement(payable(deploy.settlement));
        bytes32 orderDigest = OrderLib.hash(order, settlement.domainSeparator());

        bytes memory orderUid = new bytes(56);
        OrderLib.packOrderUidParams(orderUid, orderDigest, trader, order.validTo);

        // Invalidate from the order owner
        vm.startBroadcast(traderPk);
        settlement.invalidateOrder(orderUid);
        vm.stopBroadcast();

        console2.log("Order 5 (invalidation) executed successfully");
        console2.log("  Owner:", trader);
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
        Settlement settlement = Settlement(payable(deploy.settlement));

        // tokens: [WETH, USDT, WETH, USDT] - duplicated for proper indexing
        IERC20[] memory tokens = new IERC20[](4);
        tokens[0] = IERC20(WETH);
        tokens[1] = IERC20(USDT);
        tokens[2] = IERC20(WETH);
        tokens[3] = IERC20(USDT);

        // clearing prices: ETH ~ $2000
        // payout_USDT = (executedAmount * fromPrice) / toPrice
        // For 1e11 wei WETH at $2000: payout = (1e11 * 200) / 1e11 = 200 USDT units
        uint256[] memory prices = new uint256[](4);
        prices[0] = 0.000200 * 1e6; // WETH clearing price (~$2000)
        prices[1] = 100000000000; // USDT clearing price (1e11)
        prices[2] = 0.000200 * 1e6; // WETH clearing price (~$2000)
        prices[3] = 100000000000; // USDT clearing price (1e11)

        vm.startBroadcast(solverPk);
        settlement.settle(settleId, tokens, prices, trades, interactions, surplusFeeInfo);
        vm.stopBroadcast();
    }
}
