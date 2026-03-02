// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import "forge-std/Test.sol";
import "../src/Settlement.sol";
import "../src/libraries/OrderLib.sol";
import "../src/libraries/TradeLib.sol";
import "../src/libraries/InteractionLib.sol";
import "../src/libraries/FeeLib.sol";
import "../src/libraries/SettlementTypes.sol";
import "./mocks/MockERC20.sol";
import "./mocks/MockTokenApproveProxy.sol";

/// @title Settlement Advanced Test Suite
/// @notice Tests for edge cases, boundary conditions, and complex scenarios
contract SettlementAdvancedTest is Test {
    // ============ Constants ============

    uint256 private constant COMMISSION_DENOM = 1e9;
    uint256 private constant FROM_TOKEN_COMMISSION = 1 << 255;
    uint256 private constant TO_TOKEN_COMMISSION = 1 << 254;
    uint256 private constant IS_TO_B = 1 << 253;
    uint256 private constant COMMISSION_MAX_PERCENT = 30_000_000; // 3%

    // ============ Test Accounts ============

    address public solver = address(0x1001);
    uint256 public trader1PrivateKey = 0xA11CE;
    uint256 public trader2PrivateKey = 0xB0B;
    address public trader1;
    address public trader2;
    address public referral1 = address(0x3001);
    address public referral2 = address(0x3002);
    address public referral3 = address(0x3003);
    address public solverFeeRecipient = address(0x4001);
    address public trimReceiver = address(0x5001);

    // ============ Contracts ============

    Settlement public settlement;
    MockTokenApproveProxy public approveProxy;
    MockERC20 public tokenA;
    MockERC20 public tokenB;
    MockERC20 public tokenC;

    // ============ Setup ============

    function setUp() public {
        trader1 = vm.addr(trader1PrivateKey);
        trader2 = vm.addr(trader2PrivateKey);

        approveProxy = new MockTokenApproveProxy();
        settlement = new Settlement(address(approveProxy));
        settlement.addSolver(solver);

        tokenA = new MockERC20("Token A", "TKA", 18);
        tokenB = new MockERC20("Token B", "TKB", 18);
        tokenC = new MockERC20("Token C", "TKC", 18);

        // Fund traders
        tokenA.mint(trader1, 10000 ether);
        tokenA.mint(trader2, 10000 ether);
        tokenB.mint(address(settlement), 20000 ether);
        tokenC.mint(address(settlement), 20000 ether);

        // Approve
        vm.prank(trader1);
        tokenA.approve(address(approveProxy), type(uint256).max);
        vm.prank(trader2);
        tokenA.approve(address(approveProxy), type(uint256).max);
    }

    // ============================================================================
    // PARTIAL FILL TESTS
    // ============================================================================

    /// @notice Test partially fillable order with partial execution
    function test_settle_partiallyFillableOrder() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createPartialTrade(
            trader1PrivateKey,
            0,
            1,
            100 ether, // total sellAmount
            100 ether, // total buyAmount
            50 ether // executedAmount (50%)
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 balanceBefore = tokenA.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // FromToken residuals are refunded after settlement (no swap interactions here)
        assertEq(tokenA.balanceOf(trader1), balanceBefore, "should refund fromToken residual");

        // Verify filledAmount is updated to 50 ether (the executedAmount)
        // Reconstruct the exact order that was signed (toTokenAmount is scaled proportionally)
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = IERC20(address(tokenB));
        order.owner = trader1;
        order.receiver = address(0);
        order.fromTokenAmount = 100 ether;
        order.toTokenAmount = trades[0].toTokenAmount; // full-order minimum: 100 ether
        order.validTo = trades[0].validTo;
        order.appData = bytes32(0);
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = true;
        order.commissionInfos = new OrderLib.CommissionInfo[](0);

        bytes32 digest = OrderLib.hash(order, settlement.domainSeparator());
        bytes memory uid = new bytes(56);
        OrderLib.packOrderUidParams(uid, digest, trader1, trades[0].validTo);

        assertEq(settlement.filledAmount(uid), 50 ether, "filledAmount should be 50 ether after partial fill");
    }

    /// @notice Test that non-partial order cannot be partially filled
    function test_settle_nonPartialOrderMustFillCompletely() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        // Non-partial order (flags = 0)
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);
        // executedAmount is ignored for non-partial orders
        trades[0].executedAmount = 50 ether;

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 balanceBefore = tokenA.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Prove that fromGross = fromTokenAmount (100), NOT executedAmount (50):
        // filledAmount must equal the full order amount
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = IERC20(address(tokenB));
        order.owner = trader1;
        order.receiver = address(0);
        order.fromTokenAmount = 100 ether;
        order.toTokenAmount = 100 ether;
        order.validTo = trades[0].validTo;
        order.appData = bytes32(0);
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = false;
        order.commissionInfos = new OrderLib.CommissionInfo[](0);

        bytes32 digest = OrderLib.hash(order, settlement.domainSeparator());
        bytes memory uid = new bytes(OrderLib.UID_LENGTH);
        OrderLib.packOrderUidParams(uid, digest, trader1, trades[0].validTo);

        assertEq(
            settlement.filledAmount(uid),
            100 ether,
            "non-partial order must fill full fromTokenAmount, not executedAmount"
        );
    }

    // ============================================================================
    // MULTIPLE COMMISSION RECIPIENTS TESTS
    // ============================================================================

    /// @notice Test order with 3 commission recipients (max allowed)
    function test_settle_multipleCommissionRecipients() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // 3 referrals, each 1% = 3% total (max)
        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](3);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });
        commissions[1] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral2,
            flag: FROM_TOKEN_COMMISSION
        });
        commissions[2] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral3,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 97 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Each referral should receive 1%
        assertEq(tokenA.balanceOf(referral1), 1 ether, "referral1 should receive 1%");
        assertEq(tokenA.balanceOf(referral2), 1 ether, "referral2 should receive 1%");
        assertEq(tokenA.balanceOf(referral3), 1 ether, "referral3 should receive 1%");
    }

    /// @notice Test that more than 3 commission recipients reverts
    function test_settle_revertIfTooManyCommissions() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // 4 referrals - exceeds max
        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](4);
        for (uint256 i = 0; i < 4; i++) {
            commissions[i] = OrderLib.CommissionInfo({
                feePercent: 5_000_000, // 0.5%
                referrerWalletAddress: address(uint160(0x3001 + i)),
                flag: FROM_TOKEN_COMMISSION
            });
        }

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 98 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("too many commission infos");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // BOUNDARY VALUE TESTS
    // ============================================================================

    /// @notice Test maximum commission rate (3%)
    function test_settle_maxCommissionRate() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](1);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: COMMISSION_MAX_PERCENT, // 3%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 97 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        assertEq(tokenA.balanceOf(referral1), 3 ether, "referral should receive 3%");
    }

    /// @notice Test commission rate exceeding max (>3%)
    function test_settle_revertIfCommissionExceedsMax() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](1);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: COMMISSION_MAX_PERCENT + 1, // >3%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 96 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("commission percent too high");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test order already filled
    function test_settle_revertIfOrderAlreadyFilled() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        // First settlement
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Second settlement with same order
        vm.prank(solver);
        vm.expectRevert("order filled");
        settlement.settle(2, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // MIXED FEE SCENARIOS
    // ============================================================================

    /// @notice Test commission + solver fee together
    function test_settle_commissionAndSolverFeeTogether() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](1);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissionsAndSolverFee(
            trader1PrivateKey,
            0,
            1,
            100 ether,
            98 ether, // 2% total fees
            commissions,
            solverFeeRecipient,
            10_000_000, // 1% solver fee
            FROM_TOKEN_COMMISSION
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        assertEq(tokenA.balanceOf(referral1), 1 ether, "referral should receive 1%");
        assertEq(tokenA.balanceOf(solverFeeRecipient), 1 ether, "solver should receive 1%");
    }

    // ============================================================================
    // INPUT VALIDATION TESTS
    // ============================================================================

    /// @notice Test tokens/prices length mismatch
    function test_settle_revertIfTokensPricesMismatch() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](3); // Mismatch!
        prices[0] = 1 ether;
        prices[1] = 1 ether;
        prices[2] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](0);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("tokens/prices length mismatch");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test trades must be ordered by toTokenAddressIndex
    function test_settle_revertIfTradesNotOrdered() public {
        IERC20[] memory tokens = new IERC20[](3);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));
        tokens[2] = IERC20(address(tokenC));

        uint256[] memory prices = new uint256[](3);
        prices[0] = 1 ether;
        prices[1] = 1 ether;
        prices[2] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        trades[0] = _createBasicTradeWithBuyToken(trader1PrivateKey, 0, 2, 50 ether, 50 ether);
        trades[1] = _createBasicTradeWithBuyToken(trader2PrivateKey, 0, 1, 75 ether, 75 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("trades not ordered by toToken");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // INVALIDATE ORDER TESTS
    // ============================================================================

    /// @notice Test that only owner can invalidate order (basic validation)
    function test_invalidateOrder_revertIfNotOwner() public {
        // Create a mock order UID with trader1 as owner
        bytes memory orderUid = new bytes(56);
        // Pack: orderDigest (32 bytes) + owner (20 bytes) + validTo (4 bytes)
        assembly {
            mstore(add(orderUid, 32), 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef)
            mstore(add(orderUid, 52), shl(96, 0xe05fcC23807536bEe418f142D19fa0d21BB0cfF7)) // trader1
            mstore(add(orderUid, 56), shl(224, 0xFFFFFFFF))
        }

        vm.prank(trader2); // Wrong owner
        vm.expectRevert("caller does not own order");
        settlement.invalidateOrder(orderUid);
    }

    // ============================================================================
    // TOTOKEN SOLVER FEE TESTS
    // ============================================================================

    /// @notice Test toToken solver fee
    function test_settle_toTokenSolverFee() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithSolverFee(
            trader1PrivateKey,
            0,
            1,
            100 ether,
            100 ether,
            solverFeeRecipient,
            10_000_000, // 1% solver fee
            TO_TOKEN_COMMISSION // toToken solver fee
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 solverBalanceBefore = tokenB.balanceOf(solverFeeRecipient);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Solver receives 1% of buyAmount in tokenB
        assertEq(
            tokenB.balanceOf(solverFeeRecipient) - solverBalanceBefore, 1 ether, "solver should receive 1% in toToken"
        );
    }

    /// @notice Test ToB solver fee (Settlement pays)
    function test_settle_tobSolverFee() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithSolverFee(
            trader1PrivateKey,
            0,
            1,
            100 ether,
            99 ether,
            solverFeeRecipient,
            10_000_000, // 1%
            FROM_TOKEN_COMMISSION | IS_TO_B // ToB flag
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 solverBalanceBefore = tokenA.balanceOf(solverFeeRecipient);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        assertEq(tokenA.balanceOf(solverFeeRecipient) - solverBalanceBefore, 1 ether, "solver should receive ToB fee");
    }

    // ============================================================================
    // MULTI-TOKEN SURPLUS TESTS
    // ============================================================================

    /// @notice Test surplus distribution with multiple buy tokens
    function test_settle_multiTokenSurplus() public {
        IERC20[] memory tokens = new IERC20[](3);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));
        tokens[2] = IERC20(address(tokenC));

        uint256[] memory prices = new uint256[](3);
        prices[0] = 1 ether;
        prices[1] = 1 ether;
        prices[2] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        // Trade 1: A -> B
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 50 ether, 50 ether);
        // Trade 2: A -> C
        trades[1] = _createBasicTradeWithBuyToken(trader2PrivateKey, 0, 2, 75 ether, 75 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Both traders should receive their tokens
        assertGt(tokenB.balanceOf(trader1), 50 ether, "trader1 should receive tokenB + surplus");
        assertGt(tokenC.balanceOf(trader2), 75 ether, "trader2 should receive tokenC + surplus");
    }

    // ============================================================================
    // FROMTOKEN REFUND TESTS
    // ============================================================================

    /// @notice Test single trade fromToken refund
    function test_settle_singleTradeFromTokenRefund() public {
        // Mint extra tokenA to settlement (simulating residual from swap)
        tokenA.mint(address(settlement), 10 ether);

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 trader1BalanceBefore = tokenA.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Trader1 should get back the 10 ether residual (plus original 100 ether pulled then refunded)
        // Since no actual swap happens, all fromToken is refunded
        assertEq(
            tokenA.balanceOf(trader1), trader1BalanceBefore + 10 ether, "trader1 should receive fromToken residual"
        );
    }

    /// @notice Test multiple trades with same fromToken - pro-rata refund
    function test_settle_multipleTradesProRataRefund() public {
        // Mint extra tokenA to settlement (simulating residual from swap)
        tokenA.mint(address(settlement), 25 ether);

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // Two trades with different amounts (100 and 150)
        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);
        trades[1] = _createBasicTrade(trader2PrivateKey, 0, 1, 150 ether, 150 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 trader1BalanceBefore = tokenA.balanceOf(trader1);
        uint256 trader2BalanceBefore = tokenA.balanceOf(trader2);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Pro-rata distribution: trader1 gets 100/250 * 25 = 10 ether, trader2 gets 150/250 * 25 = 15 ether
        // Plus their original amounts refunded (since no actual swap)
        uint256 trader1Refund = tokenA.balanceOf(trader1) - (trader1BalanceBefore - 100 ether);
        uint256 trader2Refund = tokenA.balanceOf(trader2) - (trader2BalanceBefore - 150 ether);

        // Total refund should include initial residual (25) + pulled amounts (250)
        assertEq(trader1Refund + trader2Refund, 25 ether + 250 ether, "total refund should match");

        // Pro-rata check: trader1 should get 100/250 of the refund, trader2 gets 150/250
        // Allow small rounding error
        assertApproxEqRel(trader1Refund * 150, trader2Refund * 100, 0.01e18, "refund should be pro-rata");
    }

    /// @notice Test A->B + B->A cross trades: tokenA is both fromToken and toToken
    /// Surplus for the shared token should be distributed correctly without double-counting.
    function test_settle_fromTokenSameAsToToken_noDoubleRefund() public {
        // Use fresh tokens so no pre-existing settlement balance distorts the test.
        MockERC20 freshA = new MockERC20("Fresh A", "FA", 18);
        MockERC20 freshB = new MockERC20("Fresh B", "FB", 18);

        // Fund trader1 with freshA, trader2 with freshB
        freshA.mint(trader1, 1000 ether);
        freshB.mint(trader2, 1000 ether);
        vm.prank(trader1);
        freshA.approve(address(approveProxy), type(uint256).max);
        vm.prank(trader2);
        freshB.approve(address(approveProxy), type(uint256).max);

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(freshA));
        tokens[1] = IERC20(address(freshB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // Two cross trades: A->B and B->A, toTokenIndex ascending (0, 1)
        // Trade1 (B->A): from=freshB(index=1), to=freshA(index=0)
        // Trade2 (A->B): from=freshA(index=0), to=freshB(index=1)
        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        trades[0] = _createTradeWithCustomTokens(trader2PrivateKey, 1, 0, 100 ether, 100 ether, freshB, freshA);
        trades[1] = _createTradeWithCustomTokens(trader1PrivateKey, 0, 1, 100 ether, 100 ether, freshA, freshB);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Both traders swapped exactly: no surplus (cross-trade is perfectly matched)
        assertEq(freshA.balanceOf(trader1), 900 ether, "trader1 should have 900 freshA (sold 100)");
        assertEq(freshB.balanceOf(trader1), 100 ether, "trader1 should have 100 freshB (bought 100)");
        assertEq(freshA.balanceOf(trader2), 100 ether, "trader2 should have 100 freshA (bought 100)");
        assertEq(freshB.balanceOf(trader2), 900 ether, "trader2 should have 900 freshB (sold 100)");

        // Settlement fully drained — no double-refund of the shared token
        assertEq(freshA.balanceOf(address(settlement)), 0, "settlement should have no freshA left");
        assertEq(freshB.balanceOf(address(settlement)), 0, "settlement should have no freshB left");
    }

    /// @notice Test refund with multiple different fromTokens
    function test_settle_multipleFromTokensRefund() public {
        // Fund trader2 with tokenB for second trade
        tokenB.mint(trader2, 1000 ether);
        vm.prank(trader2);
        tokenB.approve(address(approveProxy), type(uint256).max);

        // Mint residuals
        tokenA.mint(address(settlement), 20 ether);
        tokenB.mint(address(settlement), 30 ether);

        IERC20[] memory tokens = new IERC20[](3);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));
        tokens[2] = IERC20(address(tokenC));

        uint256[] memory prices = new uint256[](3);
        prices[0] = 1 ether;
        prices[1] = 1 ether;
        prices[2] = 1 ether;

        // Trade1: A -> C (toTokenIndex=2)
        // Trade2: B -> C (toTokenIndex=2)
        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        trades[0] = _createBasicTradeWithBuyToken(trader1PrivateKey, 0, 2, 100 ether, 100 ether);
        trades[1] = _createTradeWithFromToken(trader2PrivateKey, 1, 2, 80 ether, 80 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 trader1TokenABefore = tokenA.balanceOf(trader1);
        uint256 trader2TokenBBefore = tokenB.balanceOf(trader2);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Each trader should get their respective fromToken residual back
        // trader1 gets tokenA residual, trader2 gets tokenB residual
        assertGt(tokenA.balanceOf(trader1), trader1TokenABefore - 100 ether, "trader1 should get tokenA refund");
        assertGt(tokenB.balanceOf(trader2), trader2TokenBBefore - 80 ether, "trader2 should get tokenB refund");
    }

    /// @notice Test zero residual - no refund event
    function test_settle_zeroResidual_noRefund() public {
        // No extra tokens minted to settlement

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        // No extra residual, so after pull and refund, trader should have original balance
        uint256 trader1BalanceBefore = tokenA.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Trader gets back exactly what was pulled (since no swap consumes it)
        assertEq(tokenA.balanceOf(trader1), trader1BalanceBefore, "trader1 should get back pulled amount");
    }

    /// @notice Test fromToken surplus distribution when settlement holds extra fromToken
    function test_settle_fromTokenSurplusDistributedToTrader() public {
        // Mint extra 50 tokenA to settlement (simulates surplus from e.g. interaction)
        tokenA.mint(address(settlement), 50 ether);

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 traderBefore = tokenA.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Trader gets pulled 100, then surplus distribution returns 150 (100 pulled + 50 extra)
        // Net gain = +50 tokenA
        uint256 traderAfter = tokenA.balanceOf(trader1);
        assertEq(traderAfter - traderBefore, 50 ether, "trader should receive 50 extra tokenA as surplus");
        assertEq(tokenA.balanceOf(address(settlement)), 0, "settlement should have no tokenA left");
    }

    // ============================================================================
    // SURPLUS FEE EDGE CASE TESTS
    // ============================================================================

    /// @notice Test that feePercent > 0 with trimReceiver = address(0) reverts
    function test_settle_revertIfTrimReceiverZeroWithFee() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](0);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        // feePercent > 0 but trimReceiver = address(0) — must revert
        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 100_000_000, // 10%
            trimReceiver: address(0),
            flag: 0
        });

        vm.prank(solver);
        vm.expectRevert("trimReceiver required");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that feePercent = 0 with trimReceiver = address(0) is valid
    function test_settle_zeroFeeWithZeroTrimReceiver_succeeds() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        // feePercent = 0, trimReceiver = address(0) — should be fine
        SettlementTypes.SurplusFeeInfo memory surplusInfo =
            SettlementTypes.SurplusFeeInfo({feePercent: 0, trimReceiver: address(0), flag: 0});

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
        // No revert means success
    }

    /// @notice Test 0.98% cap triggers when surplus is much larger than volume
    function test_settle_surplusTrimCapTriggered() public {
        // Settlement has 20000 tokenB. Trade toGross = 100 ether.
        // After payout of 100 ether, surplus = 19900 ether.
        // trimTotal uncapped = 19900 * 50% = 9950 ether
        // trimCap = 100 * 0.98% = 0.98 ether
        // Since 9950 >> 0.98, cap MUST trigger.

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        // 50% surplus fee (max allowed)
        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 500_000_000, // 50%
            trimReceiver: trimReceiver,
            flag: 0
        });

        uint256 trimBefore = tokenB.balanceOf(trimReceiver);
        uint256 traderBefore = tokenB.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        uint256 trimReceived = tokenB.balanceOf(trimReceiver) - trimBefore;
        uint256 traderReceived = tokenB.balanceOf(trader1) - traderBefore;

        // The cap should be 0.98% of toGross (100 ether)
        uint256 expectedCap = (100 ether * 9_800_000) / 1e9; // 0.98 ether
        assertEq(trimReceived, expectedCap, "trimReceiver should receive exactly the 0.98% cap");

        // Surplus = 19900, user gets: 100 (payout) + 19900 - 0.98 (surplus - fee)
        uint256 surplus = 20000 ether - 100 ether; // 19900
        assertEq(
            traderReceived, 100 ether + surplus - expectedCap, "trader should receive payout + surplus - capped fee"
        );

        // Settlement drained
        assertEq(tokenB.balanceOf(address(settlement)), 0, "settlement should be drained");
    }

    /// @notice Test that when surplus fee < cap, actual fee is less than cap (no overcollection)
    function test_settle_surplusFeeUnderCap() public {
        // Trade: sell 100 tokenA for 100 tokenB (payout = 100)
        // Settlement has 20000 tokenB, surplus = 19900
        // With a 0.001% fee: trimTotal = 19900 * 0.001% = 0.199 ether
        // trimCap = 100 * 0.98% = 0.98 ether
        // Since 0.199 < 0.98, cap does NOT trigger.

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        // Very small fee: 0.001% = 10_000 in 1e9 precision
        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 10_000, // 0.001%
            trimReceiver: trimReceiver,
            flag: 0
        });

        uint256 trimBefore = tokenB.balanceOf(trimReceiver);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        uint256 trimReceived = tokenB.balanceOf(trimReceiver) - trimBefore;
        uint256 surplus = 20000 ether - 100 ether; // 19900
        uint256 expectedFee = (surplus * 10_000) / 1e9; // 0.199 ether
        uint256 cap = (100 ether * 9_800_000) / 1e9; // 0.98 ether

        // Fee should be the uncapped amount (since it's below cap)
        assertEq(trimReceived, expectedFee, "trimReceiver should receive uncapped fee");
        assertLt(trimReceived, cap, "fee should be below the 0.98% cap");
    }

    /// @notice Test surplus = 0 with feePercent > 0 (no surplus to distribute)
    function test_settle_zeroSurplusWithPositiveFeePercent() public {
        // Use a fresh token to avoid the default 20000 balance
        MockERC20 freshTokenB = new MockERC20("Fresh B", "FTB", 18);

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(freshTokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // Mint exactly 100 ether to settlement (matches payout exactly, zero surplus)
        freshTokenB.mint(address(settlement), 100 ether);

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCustomBuyToken(trader1PrivateKey, 0, 1, 100 ether, 100 ether, freshTokenB);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        // 50% surplus fee configured, but there should be zero surplus
        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 500_000_000, // 50%
            trimReceiver: trimReceiver,
            flag: 0
        });

        uint256 trimBefore = freshTokenB.balanceOf(trimReceiver);
        uint256 traderBefore = freshTokenB.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // trimReceiver gets nothing (no surplus)
        assertEq(freshTokenB.balanceOf(trimReceiver) - trimBefore, 0, "trimReceiver should get nothing when surplus=0");
        // trader gets exactly the payout amount
        assertEq(
            freshTokenB.balanceOf(trader1) - traderBefore, 100 ether, "trader should get exact payout when surplus=0"
        );
        // Settlement drained
        assertEq(freshTokenB.balanceOf(address(settlement)), 0, "settlement should be drained");
    }

    /// @notice Test ETH (BUY_ETH_ADDRESS) as toToken with surplus distribution
    function test_settle_ethSurplusDistribution() public {
        address BUY_ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(BUY_ETH);

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // Fund settlement with ETH (payout 100 + surplus 10)
        vm.deal(address(settlement), 110 ether);

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCustomBuyToken(trader1PrivateKey, 0, 1, 100 ether, 100 ether, IERC20(BUY_ETH));

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        // 50% surplus fee
        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 500_000_000, // 50%
            trimReceiver: trimReceiver,
            flag: 0
        });

        uint256 trimEthBefore = trimReceiver.balance;
        uint256 traderEthBefore = trader1.balance;

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Surplus = 10 ether, trimTotal = 10 * 50% = 5 ether
        // Cap = 100 * 0.98% = 0.98 ether
        // Since 5 > 0.98, cap applies
        uint256 expectedCap = (100 ether * 9_800_000) / 1e9; // 0.98 ether
        uint256 trimEthReceived = trimReceiver.balance - trimEthBefore;
        uint256 traderEthReceived = trader1.balance - traderEthBefore;

        assertEq(trimEthReceived, expectedCap, "trimReceiver should receive capped ETH fee");
        // trader receives: payout (100) + surplus (10) - fee (0.98) = 109.02
        assertEq(
            traderEthReceived, 100 ether + 10 ether - expectedCap, "trader should receive ETH payout + surplus - fee"
        );
        // Settlement drained
        assertEq(address(settlement).balance, 0, "settlement should have no ETH left");
    }

    /// @notice Test surplus distribution with multiple users — verifies pro-rata + trim cap
    function test_settle_surplusMultiUserWithTrimCap() public {
        // Two users buying tokenB. Settlement has large surplus.
        // trader1: 100 ether payout, trader2: 200 ether payout
        // total toGross = 300, total payout base = 300
        // surplus = 20000 - 300 = 19700
        // trimTotal uncapped = 19700 * 50% = 9850
        // trimCap = 300 * 0.98% = 2.94 ether
        // cap triggers.

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);
        trades[1] = _createBasicTrade(trader2PrivateKey, 0, 1, 200 ether, 200 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 500_000_000, // 50%
            trimReceiver: trimReceiver,
            flag: 0
        });

        uint256 trimBefore = tokenB.balanceOf(trimReceiver);
        uint256 trader1Before = tokenB.balanceOf(trader1);
        uint256 trader2Before = tokenB.balanceOf(trader2);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        uint256 trimReceived = tokenB.balanceOf(trimReceiver) - trimBefore;
        uint256 trader1Received = tokenB.balanceOf(trader1) - trader1Before;
        uint256 trader2Received = tokenB.balanceOf(trader2) - trader2Before;

        // sumToGross = 100 + 200 = 300 ether
        uint256 expectedCap = (300 ether * 9_800_000) / 1e9; // 2.94 ether
        assertEq(trimReceived, expectedCap, "trimReceiver should receive 0.98% cap of total volume");

        // Total surplus distributed to users = 19700 - 2.94
        uint256 surplus = 20000 ether - 300 ether;
        uint256 userTotal = surplus - expectedCap;

        // All tokens distributed
        uint256 totalDistributed = trader1Received + trader2Received;
        assertEq(totalDistributed, 300 ether + userTotal, "total received should be payouts + user surplus");

        // Pro-rata check: trader1/trader2 ≈ 100/200 = 1/2
        assertApproxEqRel(trader1Received * 2, trader2Received, 0.001e18, "surplus should be distributed pro-rata");

        // Settlement drained
        assertEq(tokenB.balanceOf(address(settlement)), 0, "settlement should be drained");
    }

    /// @notice Test surplus cap is applied per order (not per batch)
    /// @dev Constructs two trades with the same toToken:
    /// - trade1: toGross=100, base payout=100 (no toToken fees)
    /// - trade2: toGross=10000, base payout=100 (99% toToken solver fee)
    /// Fund settlement so that token surplus after payouts is exactly 100.
    ///
    /// Surplus allocation is weighted by toGross (100 : 10000), then per-order
    /// caps are applied on each order's allocated gross share.
    function test_settle_surplusTrimCapIsPerOrderNotBatch() public {
        // Use a fresh buy token to avoid interference with default balances.
        MockERC20 freshTokenB = new MockERC20("Fresh B", "FTB", 18);

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(freshTokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // Fund settlement:
        // Total toGross across trades = 100 + 10000 = 10100.
        // Leave a surplus of exactly 100 after executing all payouts (including solver fee).
        freshTokenB.mint(address(settlement), 10_200 ether);

        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        trades[0] = _createTradeWithCustomBuyToken(trader1PrivateKey, 0, 1, 100 ether, 100 ether, freshTokenB);
        // Very loose limit price so that user payout can be as low as 100 even with huge toGross.
        trades[1] = _createTradeWithCustomBuyToken(trader2PrivateKey, 0, 1, 10_000 ether, 100 ether, freshTokenB);

        // Make trade2 pay a 99% solver fee on toToken (reduces base payout from 10,000 to 100).
        trades[1].solverFeeInfo = TradeLib.SolverFeeInfo({
            feePercent: 990_000_000, // 99%
            solverAddr: solver,
            flag: FeeLib.TO_TOKEN_COMMISSION
        });

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feePercent: 500_000_000, // 50%
            trimReceiver: trimReceiver,
            flag: 0
        });

        uint256 trimBefore = freshTokenB.balanceOf(trimReceiver);
        uint256 trader1Before = freshTokenB.balanceOf(trader1);
        uint256 trader2Before = freshTokenB.balanceOf(trader2);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        uint256 trimReceived = freshTokenB.balanceOf(trimReceiver) - trimBefore;
        uint256 trader1Received = freshTokenB.balanceOf(trader1) - trader1Before;
        uint256 trader2Received = freshTokenB.balanceOf(trader2) - trader2Before;

        // userPayout-weighted allocation + per-order cap (based on toGross):
        // weight1 = userPayout1 = 100 ether (no fees)
        // weight2 = userPayout2 = 10,000 - 99% solver fee = 100 ether
        // totalWeight = 200 ether → equal split
        // gross1 = pool * 100 / 200 = 50
        // gross2 = pool - gross1 = 50
        // cap based on toGross (order volume):
        // cap1 = toGross1 * 0.98% = 100 * 0.98% = 0.98
        // cap2 = toGross2 * 0.98% = 10,000 * 0.98% = 98
        // fee1 = min(50 * 50%, 0.98) = 0.98 (capped)
        // fee2 = min(50 * 50%, 98) = 25 (uncapped)
        uint256 pool = 100 ether;
        uint256 userPayout1 = 100 ether;
        uint256 userPayout2 = 100 ether; // 10,000 - 99% solver fee
        uint256 gross1 = (pool * userPayout1) / (userPayout1 + userPayout2);
        uint256 gross2 = pool - gross1;
        uint256 cap1 = (100 ether * 9_800_000) / 1e9; // 0.98 (based on toGross)
        uint256 cap2 = (10_000 ether * 9_800_000) / 1e9; // 98 (based on toGross)
        uint256 fee1 = (gross1 * 500_000_000) / 1e9;
        if (fee1 > cap1) fee1 = cap1;
        uint256 fee2 = (gross2 * 500_000_000) / 1e9;
        if (fee2 > cap2) fee2 = cap2;
        uint256 expectedTrim = fee1 + fee2;
        assertEq(trimReceived, expectedTrim, "trimReceiver should receive per-order capped fee");

        uint256 net1 = gross1 - fee1;
        uint256 net2 = gross2 - fee2;
        assertEq(trader1Received, 100 ether + net1, "trader1 should receive payout + weighted surplus share");
        assertEq(trader2Received, 100 ether + net2, "trader2 should receive payout + weighted surplus share");

        // Settlement drained
        assertEq(freshTokenB.balanceOf(address(settlement)), 0, "settlement should be drained");
    }

    // ============================================================================
    // VALIDATION EDGE CASE TESTS
    // ============================================================================

    /// @notice Test that same token swap reverts
    function test_settle_revertIfSameTokenSwap() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        // Both indices point to tokenA (index 0)
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 0, 100 ether, 100 ether);
        // Re-sign with fromToken = toToken = tokenA
        trades[0].signature =
            _signOrderWithCustomTokens(trades[0], trader1PrivateKey, IERC20(address(tokenA)), IERC20(address(tokenA)));

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("same token swap");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that zero clearing price reverts
    function test_settle_revertIfZeroClearingPrice() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 0; // zero toToken price

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("zero clearing price");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that toTokenAmount not respected reverts when fees eat into minimum
    function test_settle_revertIfToTokenAmountNotRespected() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // 2% toToken commission
        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](1);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 20_000_000, // 2%
            referrerWalletAddress: referral1,
            flag: TO_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        // sell 100, toGross = 100, toFees = 4% (2% commission + 2% solver), net = 96
        // toTokenAmount = 97 > 96 → revert
        trades[0] = _createTradeWithCommissionsAndSolverFee(
            trader1PrivateKey,
            0,
            1,
            100 ether,
            97 ether,
            commissions,
            solverFeeRecipient,
            20_000_000,
            TO_TOKEN_COMMISSION
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("toTokenAmount not respected");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that partial fill enforces proportional toTokenAmount protection
    function test_settle_partialFillRevertIfToTokenAmountNotRespected() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // 2% toToken commission
        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](1);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 20_000_000, // 2%
            referrerWalletAddress: referral1,
            flag: TO_TOKEN_COMMISSION
        });

        // Partial fill: sell 100, buy 100, execute 50
        // Contract scales minToAmount = 100 * 50 / 100 = 50
        // toGross = 50, totalToFee = 4% of 50 = 2, net = 48 < 50 → revert
        TradeLib.Data memory trade;
        trade.fromTokenAddressIndex = 0;
        trade.toTokenAddressIndex = 1;
        trade.receiver = address(0);
        trade.fromTokenAmount = 100 ether;
        trade.toTokenAmount = 100 ether;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = trader1;
        trade.flags = 0x02; // partiallyFillable
        trade.executedAmount = 50 ether;
        trade.commissionInfos = commissions;
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(20_000_000, solverFeeRecipient, TO_TOKEN_COMMISSION);
        trade.signature = _signOrder(trade, trader1PrivateKey);

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = trade;

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("toTokenAmount not respected");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // FORBIDDEN INTERACTION TEST
    // ============================================================================

    /// @notice Test that interaction targeting approveProxy reverts
    function test_settle_revertIfForbiddenInteraction() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](0);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](1);
        interactions[0][0] = InteractionLib.Data({target: address(approveProxy), value: 0, callData: hex""});
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo =
            SettlementTypes.SurplusFeeInfo({feePercent: 0, trimReceiver: address(0), flag: 0});

        vm.prank(solver);
        vm.expectRevert("forbidden interaction");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // INVALIDATE ORDER INTEGRATION TEST
    // ============================================================================

    /// @notice Test that invalidating an order prevents subsequent settlement
    function test_invalidateOrder_preventsSettlement() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        // Compute the order digest to build the orderUid
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = IERC20(address(tokenB));
        order.owner = trader1;
        order.receiver = address(0);
        order.fromTokenAmount = 100 ether;
        order.toTokenAmount = 100 ether;
        order.validTo = trades[0].validTo;
        order.appData = bytes32(0);
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = false;
        order.commissionInfos = new OrderLib.CommissionInfo[](0);

        bytes32 orderDigest = OrderLib.hash(order, settlement.domainSeparator());
        bytes memory orderUid = new bytes(56);
        OrderLib.packOrderUidParams(orderUid, orderDigest, trader1, trades[0].validTo);

        // Invalidate the order
        vm.prank(trader1);
        settlement.invalidateOrder(orderUid);

        // Attempt to settle — should revert because filledAmount is set to max
        // Solidity 0.8 native overflow: type(uint256).max + fromGross → Panic(0x11)
        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert(stdError.arithmeticError);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // RECEIVER TESTS
    // ============================================================================

    /// @notice Test that toToken payout goes to receiver when different from owner
    function test_settle_receiverDifferentFromOwner() public {
        address receiver = address(0x9999);

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTradeWithReceiver(trader1PrivateKey, 0, 1, 100 ether, 100 ether, receiver);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // toToken payout + to-side surplus goes to receiver
        assertGt(tokenB.balanceOf(receiver), 0, "receiver should receive toToken");
        // Owner should NOT receive any toToken
        assertEq(tokenB.balanceOf(trader1), 0, "owner should NOT receive toToken");
        // fromToken surplus goes back to owner
        assertEq(tokenA.balanceOf(trader1), 10000 ether, "owner should get fromToken surplus back");
    }

    // ============================================================================
    // CUMULATIVE PARTIAL FILL TEST
    // ============================================================================

    /// @notice Test two sequential partial fills that cumulatively fill an order
    function test_settle_partialFillCumulativeFill() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // First fill: 50 of 100 ether
        TradeLib.Data[] memory trades1 = new TradeLib.Data[](1);
        trades1[0] = _createPartialTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether, 50 ether);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades1, interactions, surplusInfo);

        // Re-fund settlement with tokenB for second fill (first fill drained it)
        tokenB.mint(address(settlement), 50 ether);

        // Second fill: remaining 50 of 100 ether (same order params, same signature)
        TradeLib.Data[] memory trades2 = new TradeLib.Data[](1);
        trades2[0] = _createPartialTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether, 50 ether);

        vm.prank(solver);
        settlement.settle(2, tokens, prices, trades2, interactions, surplusInfo);

        // Both fills succeeded — order is now fully filled
        // Verify a third fill would fail
        tokenB.mint(address(settlement), 50 ether);
        TradeLib.Data[] memory trades3 = new TradeLib.Data[](1);
        trades3[0] = _createPartialTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether, 50 ether);

        vm.prank(solver);
        vm.expectRevert("order filled");
        settlement.settle(3, tokens, prices, trades3, interactions, surplusInfo);
    }

    // ============================================================================
    // FEE VALIDATION EDGE CASE TESTS
    // ============================================================================

    /// @notice Test that mixed commission directions (FROM + TO) reverts
    function test_settle_revertIfMixedCommissionDirections() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](2);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });
        commissions[1] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral2,
            flag: TO_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 98 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("mixed commission directions");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that total from fees exceeding fromGross reverts
    function test_settle_revertIfFeesExceedFromGross() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // 3% commission (max)
        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](1);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 30_000_000, // 3%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        // 3% commission + 98% solver fee on fromToken = 101% > 100%
        trades[0] = _createTradeWithCommissionsAndSolverFee(
            trader1PrivateKey,
            0,
            1,
            100 ether,
            0, // will revert before toTokenAmount check
            commissions,
            solverFeeRecipient,
            980_000_000, // 98% solver fee
            FROM_TOKEN_COMMISSION
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("fees exceed from");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // ADDITIONAL VALIDATION TESTS
    // ============================================================================

    /// @notice Test that zero fromTokenAmount reverts
    function test_settle_revertIfZeroFromTokenAmount() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 0, 0);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("zero fromTokenAmount");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that partial fill with zero executedAmount reverts
    function test_settle_revertIfZeroExecutedAmount() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createPartialTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether, 0);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("zero executedAmount");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that mixing ToB and ToC fund-flow in commissions reverts
    function test_settle_revertIfMixedToBFlags() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](2);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION | IS_TO_B // ToB
        });
        commissions[1] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral2,
            flag: FROM_TOKEN_COMMISSION // ToC (no IS_TO_B)
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 98 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("mixed isToB flags");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that toToken fees exceeding toGross reverts
    function test_settle_revertIfFeesExceedTo() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // No commissions, just an oversized toToken solver fee (200%)
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 0);
        trades[0].solverFeeInfo = TradeLib.SolverFeeInfo({
            feePercent: 2_000_000_000, // 200% — solver fee has no cap
            solverAddr: solverFeeRecipient,
            flag: TO_TOKEN_COMMISSION
        });

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("fees exceed to");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that solver fee direction must match commission direction
    function test_settle_revertIfSolverReferralDirectionMismatch() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // FROM_TOKEN commission
        OrderLib.CommissionInfo[] memory commissions = new OrderLib.CommissionInfo[](1);
        commissions[0] = OrderLib.CommissionInfo({
            feePercent: 10_000_000, // 1%
            referrerWalletAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        // Commission is FROM_TOKEN but solver fee is TO_TOKEN → mismatch
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissionsAndSolverFee(
            trader1PrivateKey,
            0,
            1,
            100 ether,
            99 ether,
            commissions,
            solverFeeRecipient,
            10_000_000,
            TO_TOKEN_COMMISSION
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("solver/referral fee direction mismatch");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that trade.owner must match signature signer
    function test_settle_revertIfOwnerMismatch() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // Create trade owned by trader1, but sign with trader2's key
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1PrivateKey, 0, 1, 100 ether, 100 ether);
        trades[0].signature = _signOrder(trades[0], trader2PrivateKey);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("owner mismatch");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // EXACTOUT SCENARIO TESTS
    // ============================================================================

    /// @notice Test that exactOut mode (flags bit0 = 1) is rejected
    function test_settle_revertIfExactOutFlag() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // Build trade with flags bit0 = 1 (exactOut / buy mode)
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0].fromTokenAddressIndex = 0;
        trades[0].toTokenAddressIndex = 1;
        trades[0].owner = trader1;
        trades[0].receiver = address(0);
        trades[0].fromTokenAmount = 100 ether;
        trades[0].toTokenAmount = 100 ether;
        trades[0].validTo = uint32(block.timestamp + 1 hours);
        trades[0].appData = bytes32(0);
        trades[0].flags = 0x01; // bit0 = 1 → exactOut
        trades[0].executedAmount = 100 ether;
        trades[0].commissionInfos = new OrderLib.CommissionInfo[](0);
        trades[0].solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trades[0].signature = _signOrder(trades[0], trader1PrivateKey);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("only exactIn supported");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test that exactOut combined with partial fill flag also reverts
    function test_settle_revertIfExactOutPartialFlag() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // flags = 0x03: bit0 = 1 (exactOut) + bit1 = 1 (partial)
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0].fromTokenAddressIndex = 0;
        trades[0].toTokenAddressIndex = 1;
        trades[0].owner = trader1;
        trades[0].receiver = address(0);
        trades[0].fromTokenAmount = 100 ether;
        trades[0].toTokenAmount = 100 ether;
        trades[0].validTo = uint32(block.timestamp + 1 hours);
        trades[0].appData = bytes32(0);
        trades[0].flags = 0x03; // exactOut + partial
        trades[0].executedAmount = 50 ether;
        trades[0].commissionInfos = new OrderLib.CommissionInfo[](0);
        trades[0].solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trades[0].signature = _signOrder(trades[0], trader1PrivateKey);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        vm.prank(solver);
        vm.expectRevert("only exactIn supported");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // PRESIGN TEST
    // ============================================================================

    /// @notice Test preSign settle flow (no ECDSA signature needed)
    function test_settle_preSignSettleFlow() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        uint32 validTo = uint32(block.timestamp + 1 hours);

        // Build the order for computing the digest
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = IERC20(address(tokenB));
        order.owner = trader1;
        order.receiver = address(0);
        order.fromTokenAmount = 100 ether;
        order.toTokenAmount = 100 ether;
        order.validTo = validTo;
        order.appData = bytes32(0);
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = false;
        order.commissionInfos = new OrderLib.CommissionInfo[](0);

        bytes32 orderDigest = OrderLib.hash(order, settlement.domainSeparator());
        bytes memory orderUid = new bytes(56);
        OrderLib.packOrderUidParams(orderUid, orderDigest, trader1, validTo);

        // Pre-sign the order
        vm.prank(trader1);
        settlement.setPreSignature(orderUid, true);

        // Build the trade with PreSign scheme (flags = 0x60)
        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0].fromTokenAddressIndex = 0;
        trades[0].toTokenAddressIndex = 1;
        trades[0].owner = trader1;
        trades[0].receiver = address(0);
        trades[0].fromTokenAmount = 100 ether;
        trades[0].toTokenAmount = 100 ether;
        trades[0].validTo = validTo;
        trades[0].appData = bytes32(0);
        trades[0].flags = 0x60; // PreSign scheme (bits 5-6 = 11)
        trades[0].executedAmount = 100 ether;
        trades[0].commissionInfos = new OrderLib.CommissionInfo[](0);
        trades[0].solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trades[0].signature = abi.encodePacked(trader1); // 20-byte owner address

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo) =
            _defaultParams();

        uint256 traderBalanceBefore = tokenB.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Verify settlement succeeded — trader received toTokens
        assertGt(tokenB.balanceOf(trader1), traderBalanceBefore, "trader should receive toTokens via preSign");
    }

    // ============================================================================
    // HELPER FUNCTIONS
    // ============================================================================

    /// @dev Creates a trade with a custom buy token (for fresh token and ETH tests)
    function _createTradeWithCustomBuyToken(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        IERC20 buyToken
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trade.signature = _signOrderWithCustomTokens(trade, privateKey, IERC20(address(tokenA)), buyToken);
    }

    /// @dev Signs order with arbitrary from/to token addresses
    function _signOrderWithCustomTokens(
        TradeLib.Data memory trade,
        uint256 privateKey,
        IERC20 fromToken,
        IERC20 toToken
    ) internal view returns (bytes memory) {
        OrderLib.Data memory order;
        order.fromTokenAddress = fromToken;
        order.toTokenAddress = toToken;
        order.receiver = trade.receiver;
        order.fromTokenAmount = trade.fromTokenAmount;
        order.toTokenAmount = trade.toTokenAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = (trade.flags & 0x02) != 0;
        order.owner = vm.addr(privateKey);
        order.commissionInfos = trade.commissionInfos;

        bytes32 orderHash = OrderLib.hash(order, settlement.domainSeparator());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderHash);
        return abi.encodePacked(r, s, v);
    }

    /// @dev Creates a trade with specific fromToken (for multi-fromToken tests)
    function _createTradeWithFromToken(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trade.signature = _signOrderWithFromToken(trade, privateKey, fromTokenIndex, toTokenIndex);
    }

    /// @dev Signs order with specific fromToken
    function _signOrderWithFromToken(
        TradeLib.Data memory trade,
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex
    ) internal view returns (bytes memory) {
        OrderLib.Data memory order;
        order.fromTokenAddress = fromTokenIndex == 0
            ? IERC20(address(tokenA))
            : fromTokenIndex == 1 ? IERC20(address(tokenB)) : IERC20(address(tokenC));
        order.toTokenAddress = toTokenIndex == 0
            ? IERC20(address(tokenA))
            : toTokenIndex == 1 ? IERC20(address(tokenB)) : IERC20(address(tokenC));
        order.receiver = trade.receiver;
        order.fromTokenAmount = trade.fromTokenAmount;
        order.toTokenAmount = trade.toTokenAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = (trade.flags & 0x02) != 0;
        order.owner = vm.addr(privateKey);
        order.commissionInfos = trade.commissionInfos;

        bytes32 orderHash = OrderLib.hash(order, settlement.domainSeparator());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderHash);
        return abi.encodePacked(r, s, v);
    }

    function _defaultParams()
        internal
        pure
        returns (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
    {
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);
        surplusInfo = SettlementTypes.SurplusFeeInfo({feePercent: 0, trimReceiver: address(0), flag: 0});
    }

    function _createBasicTrade(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createBasicTradeWithBuyToken(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade = _createBasicTrade(privateKey, fromTokenIndex, toTokenIndex, sellAmount, buyAmount);
        // Re-sign with correct tokens
        trade.signature = _signOrderWithTokens(trade, privateKey, toTokenIndex);
    }

    function _createBasicTradeWithReceiver(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        address receiver
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = receiver;
        trade.fromTokenAmount = sellAmount;
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createPartialTrade(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        uint256 executedAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        // `toTokenAmount` is the full-order minimum buy amount. The contract scales it
        // proportionally by `fromGross / fromTokenAmount` for partial fills.
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0x02; // partiallyFillable = true
        trade.executedAmount = executedAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createTradeWithCommissions(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        OrderLib.CommissionInfo[] memory commissions
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = commissions;
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createTradeWithCommissionsAndSolverFee(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        OrderLib.CommissionInfo[] memory commissions,
        address solverAddr,
        uint256 solverFeePercent,
        uint256 solverFeeFlag
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = commissions;
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(solverFeePercent, solverAddr, solverFeeFlag);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createTradeWithSolverFee(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        address solverAddr,
        uint256 feePercent,
        uint256 flag
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        // `toTokenAmount` is the minimum amount the user must receive after fees.
        uint256 minToAmount = buyAmount;
        if ((flag & TO_TOKEN_COMMISSION) != 0) {
            minToAmount = buyAmount - (buyAmount * feePercent) / 1e9;
        }
        trade.toTokenAmount = minToAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(feePercent, solverAddr, flag);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _signOrder(TradeLib.Data memory trade, uint256 privateKey) internal view returns (bytes memory) {
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = IERC20(address(tokenB));
        order.receiver = trade.receiver;
        order.fromTokenAmount = trade.fromTokenAmount;
        order.toTokenAmount = trade.toTokenAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = (trade.flags & 0x02) != 0;
        order.owner = vm.addr(privateKey);
        order.commissionInfos = trade.commissionInfos;

        bytes32 orderHash = OrderLib.hash(order, settlement.domainSeparator());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderHash);
        return abi.encodePacked(r, s, v);
    }

    function _signOrderWithTokens(TradeLib.Data memory trade, uint256 privateKey, uint256 toTokenIndex)
        internal
        view
        returns (bytes memory)
    {
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = toTokenIndex == 2 ? IERC20(address(tokenC)) : IERC20(address(tokenB));
        order.receiver = trade.receiver;
        order.fromTokenAmount = trade.fromTokenAmount;
        order.toTokenAmount = trade.toTokenAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.swapMode = OrderLib.SWAPMODE_EXACTIN;
        order.partiallyFillable = (trade.flags & 0x02) != 0;
        order.owner = vm.addr(privateKey);
        order.commissionInfos = trade.commissionInfos;

        bytes32 orderHash = OrderLib.hash(order, settlement.domainSeparator());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderHash);
        return abi.encodePacked(r, s, v);
    }

    /// @dev Creates a trade with arbitrary fromToken and toToken (for cross-trade tests with fresh tokens)
    function _createTradeWithCustomTokens(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        MockERC20 fromToken,
        MockERC20 toToken
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenAddressIndex = fromTokenIndex;
        trade.toTokenAddressIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromTokenAmount = sellAmount;
        trade.toTokenAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.owner = vm.addr(privateKey);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(0, address(0), 0);
        trade.signature =
            _signOrderWithCustomTokens(trade, privateKey, IERC20(address(fromToken)), IERC20(address(toToken)));
    }
}
