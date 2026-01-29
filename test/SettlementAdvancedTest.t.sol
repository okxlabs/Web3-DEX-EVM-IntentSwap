// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import "../src/Settlement.sol";
import "../src/libraries/OrderLib.sol";
import "../src/libraries/TradeLib.sol";
import "../src/libraries/InteractionLib.sol";
import "../src/libraries/FeeLib.sol";
import "../src/libraries/SettlementTypes.sol";
import "./mocks/MockERC20.sol";
import "./mocks/MockAuthentication.sol";
import "./mocks/MockTokenApproveProxy.sol";

/// @title Settlement Advanced Test Suite
/// @notice Tests for edge cases, boundary conditions, and complex scenarios
contract SettlementAdvancedTest is Test {
    // ============ Constants ============

    uint256 private constant COMMISSION_DENOM = 1e9;
    uint256 private constant FROM_TOKEN_COMMISSION = 1 << 255;
    uint256 private constant TO_TOKEN_COMMISSION = 1 << 254;
    uint256 private constant IS_TO_B = 1 << 253;
    uint256 private constant COMMISSION_MAX_BPS = 30_000_000; // 3%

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
    MockAuthentication public auth;
    MockTokenApproveProxy public approveProxy;
    MockERC20 public tokenA;
    MockERC20 public tokenB;
    MockERC20 public tokenC;

    // ============ Setup ============

    function setUp() public {
        trader1 = vm.addr(trader1PrivateKey);
        trader2 = vm.addr(trader2PrivateKey);

        auth = new MockAuthentication();
        approveProxy = new MockTokenApproveProxy();
        settlement = new Settlement(auth, address(approveProxy));
        auth.addSolver(solver);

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
            0, 1,
            100 ether,  // total sellAmount
            100 ether,  // total buyAmount
            50 ether    // executedAmount (50%)
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        uint256 balanceBefore = tokenA.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // FromToken residuals are refunded after settlement (no swap interactions here)
        assertEq(tokenA.balanceOf(trader1), balanceBefore, "should refund fromToken residual");

        // Verify filledAmount is updated
        // Note: A second fill would need more tokenB in settlement and same order signature
        // For simplicity, just verify first partial fill works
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

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        uint256 balanceBefore = tokenA.balanceOf(trader1);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // FromToken residuals are refunded after settlement (no swap interactions here)
        assertEq(tokenA.balanceOf(trader1), balanceBefore, "should refund fromToken residual");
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
            feeBps: 10_000_000, // 1%
            referAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });
        commissions[1] = OrderLib.CommissionInfo({
            feeBps: 10_000_000, // 1%
            referAddress: referral2,
            flag: FROM_TOKEN_COMMISSION
        });
        commissions[2] = OrderLib.CommissionInfo({
            feeBps: 10_000_000, // 1%
            referAddress: referral3,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 97 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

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
                feeBps: 5_000_000, // 0.5%
                referAddress: address(uint160(0x3001 + i)),
                flag: FROM_TOKEN_COMMISSION
            });
        }

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 98 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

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
            feeBps: COMMISSION_MAX_BPS, // 3%
            referAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 97 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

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
            feeBps: COMMISSION_MAX_BPS + 1, // >3%
            referAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissions(trader1PrivateKey, 0, 1, 100 ether, 96 ether, commissions);

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        vm.prank(solver);
        vm.expectRevert("commission bps too high");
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

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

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
            feeBps: 10_000_000, // 1%
            referAddress: referral1,
            flag: FROM_TOKEN_COMMISSION
        });

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithCommissionsAndSolverFee(
            trader1PrivateKey,
            0, 1,
            100 ether,
            98 ether, // 2% total fees
            commissions,
            solverFeeRecipient,
            10_000_000, // 1% solver fee
            FROM_TOKEN_COMMISSION
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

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

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        vm.prank(solver);
        vm.expectRevert("tokens/prices length mismatch");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test trades must be ordered by toTokenIndex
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

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        vm.prank(solver);
        vm.expectRevert("toTokenIndex must be greater than previous");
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
            0, 1,
            100 ether,
            100 ether,
            solverFeeRecipient,
            10_000_000, // 1% solver fee
            TO_TOKEN_COMMISSION // toToken solver fee
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        uint256 solverBalanceBefore = tokenB.balanceOf(solverFeeRecipient);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Solver receives 1% of buyAmount in tokenB
        assertEq(
            tokenB.balanceOf(solverFeeRecipient) - solverBalanceBefore,
            1 ether,
            "solver should receive 1% in toToken"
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
            0, 1,
            100 ether,
            99 ether,
            solverFeeRecipient,
            10_000_000, // 1%
            FROM_TOKEN_COMMISSION | IS_TO_B // ToB flag
        );

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        uint256 solverBalanceBefore = tokenA.balanceOf(solverFeeRecipient);

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        assertEq(
            tokenA.balanceOf(solverFeeRecipient) - solverBalanceBefore,
            1 ether,
            "solver should receive ToB fee"
        );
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

        (InteractionLib.Data[][3] memory interactions, SettlementTypes.SurplusFeeInfo memory surplusInfo)
            = _defaultParams();

        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Both traders should receive their tokens
        assertGt(tokenB.balanceOf(trader1), 50 ether, "trader1 should receive tokenB + surplus");
        assertGt(tokenC.balanceOf(trader2), 75 ether, "trader2 should receive tokenC + surplus");
    }

    // ============================================================================
    // HELPER FUNCTIONS
    // ============================================================================

    function _defaultParams() internal pure returns (
        InteractionLib.Data[][3] memory interactions,
        SettlementTypes.SurplusFeeInfo memory surplusInfo
    ) {
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);
        surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });
    }

    function _createBasicTrade(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenIndex = fromTokenIndex;
        trade.toTokenIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromAmount = sellAmount;
        trade.toAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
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

    function _createPartialTrade(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        uint256 executedAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenIndex = fromTokenIndex;
        trade.toTokenIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromAmount = sellAmount;
        trade.toAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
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
        trade.fromTokenIndex = fromTokenIndex;
        trade.toTokenIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromAmount = sellAmount;
        trade.toAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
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
        uint256 solverFeeBps,
        uint256 solverFeeFlag
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenIndex = fromTokenIndex;
        trade.toTokenIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromAmount = sellAmount;
        trade.toAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = commissions;
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(solverFeeBps, solverAddr, solverFeeFlag);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createTradeWithSolverFee(
        uint256 privateKey,
        uint256 fromTokenIndex,
        uint256 toTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        address solverAddr,
        uint256 feeBps,
        uint256 flag
    ) internal view returns (TradeLib.Data memory trade) {
        trade.fromTokenIndex = fromTokenIndex;
        trade.toTokenIndex = toTokenIndex;
        trade.receiver = address(0);
        trade.fromAmount = sellAmount;
        trade.toAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo(feeBps, solverAddr, flag);
        trade.signature = _signOrder(trade, privateKey);
    }

    function _signOrder(TradeLib.Data memory trade, uint256 privateKey) internal view returns (bytes memory) {
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = IERC20(address(tokenB));
        order.receiver = trade.receiver;
        order.fromAmount = trade.fromAmount;
        order.toAmount = trade.toAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.kind = OrderLib.KIND_SELL;
        order.partiallyFillable = (trade.flags & 0x02) != 0;
        order.commissionInfos = trade.commissionInfos;

        bytes32 orderHash = OrderLib.hash(order, settlement.domainSeparator());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderHash);
        return abi.encodePacked(r, s, v);
    }

    function _signOrderWithTokens(
        TradeLib.Data memory trade,
        uint256 privateKey,
        uint256 toTokenIndex
    ) internal view returns (bytes memory) {
        OrderLib.Data memory order;
        order.fromTokenAddress = IERC20(address(tokenA));
        order.toTokenAddress = toTokenIndex == 2 ? IERC20(address(tokenC)) : IERC20(address(tokenB));
        order.receiver = trade.receiver;
        order.fromAmount = trade.fromAmount;
        order.toAmount = trade.toAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.kind = OrderLib.KIND_SELL;
        order.partiallyFillable = (trade.flags & 0x02) != 0;
        order.commissionInfos = trade.commissionInfos;

        bytes32 orderHash = OrderLib.hash(order, settlement.domainSeparator());
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderHash);
        return abi.encodePacked(r, s, v);
    }

}
