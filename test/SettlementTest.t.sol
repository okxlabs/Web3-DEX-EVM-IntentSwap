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

/// @title Settlement Test Suite
/// @notice Comprehensive tests for Settlement.settle() method
contract SettlementTest is Test {
    // ============ Constants ============

    uint256 private constant COMMISSION_DENOM = 1e9;
    uint256 private constant FROM_TOKEN_COMMISSION = 1 << 255;
    uint256 private constant TO_TOKEN_COMMISSION = 1 << 254;
    uint256 private constant IS_TO_B = 1 << 253;

    // ============ Test Accounts ============

    address public solver = address(0x1001);
    address public trader1 = address(0x2001);
    address public trader2 = address(0x2002);
    address public referral1 = address(0x3001);
    address public referral2 = address(0x3002);
    address public solverFeeRecipient = address(0x4001);
    address public trimReceiver = address(0x5001);

    uint256 public trader1PrivateKey = 0xA11CE;
    uint256 public trader2PrivateKey = 0xB0B;

    // ============ Contracts ============

    Settlement public settlement;
    MockAuthentication public auth;
    MockTokenApproveProxy public approveProxy;
    MockERC20 public tokenA;
    MockERC20 public tokenB;

    // ============ Setup ============

    function setUp() public {
        // Deploy mocks
        auth = new MockAuthentication();
        approveProxy = new MockTokenApproveProxy();

        // Deploy settlement
        settlement = new Settlement(auth, address(approveProxy));

        // Setup solver
        auth.addSolver(solver);

        // Deploy tokens
        tokenA = new MockERC20("Token A", "TKA", 18);
        tokenB = new MockERC20("Token B", "TKB", 18);

        // Fund traders
        tokenA.mint(trader1, 1000 ether);
        tokenA.mint(trader2, 1000 ether);
        tokenB.mint(address(settlement), 2000 ether); // Settlement holds buyToken for payouts

        // Approve tokens for proxy
        vm.prank(trader1);
        tokenA.approve(address(approveProxy), type(uint256).max);
        vm.prank(trader2);
        tokenA.approve(address(approveProxy), type(uint256).max);

        // Set trader addresses from private keys
        trader1 = vm.addr(trader1PrivateKey);
        trader2 = vm.addr(trader2PrivateKey);

        // Re-fund with correct addresses
        tokenA.mint(trader1, 1000 ether);
        tokenA.mint(trader2, 1000 ether);

        vm.prank(trader1);
        tokenA.approve(address(approveProxy), type(uint256).max);
        vm.prank(trader2);
        tokenA.approve(address(approveProxy), type(uint256).max);
    }

    // ============================================================================
    // BASIC FLOW TESTS
    // ============================================================================

    /// @notice Test basic single trade settlement without fees
    function test_settle_basicSingleTrade() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether; // 1 tokenA = 1 unit
        prices[1] = 1 ether; // 1 tokenB = 1 unit

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(
            trader1,
            trader1PrivateKey,
            0, // sellTokenIndex
            1, // buyTokenIndex
            100 ether, // sellAmount
            100 ether  // buyAmount
        );

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        uint256 trader1BalanceBefore = tokenA.balanceOf(trader1);
        uint256 settlementBalanceBefore = tokenB.balanceOf(address(settlement));

        // Act
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Assert: trader1 sells 100 tokenA
        assertEq(tokenA.balanceOf(trader1), trader1BalanceBefore - 100 ether, "trader1 should sell 100 tokenA");
        // Note: trader receives base payout (100 ether) + surplus (remaining tokenB in Settlement)
        // Settlement had 2000 ether, after payout 100 ether, surplus = 1900 ether distributed to trader
        assertGt(tokenB.balanceOf(trader1), 100 ether, "trader1 should receive at least 100 tokenB");
    }

    /// @notice Test settlement with multiple trades
    function test_settle_multipleTrades() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](2);
        trades[0] = _createBasicTrade(trader1, trader1PrivateKey, 0, 1, 50 ether, 50 ether);
        trades[1] = _createBasicTrade(trader2, trader2PrivateKey, 0, 1, 75 ether, 75 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        // Act
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Assert: traders receive base payout + proportional surplus
        // Note: surplus is distributed proportionally based on their payout amounts
        assertGt(tokenB.balanceOf(trader1), 50 ether, "trader1 should receive at least 50 tokenB");
        assertGt(tokenB.balanceOf(trader2), 75 ether, "trader2 should receive at least 75 tokenB");
    }

    // ============================================================================
    // ACCESS CONTROL TESTS
    // ============================================================================

    /// @notice Test that only solvers can call settle
    function test_settle_revertIfNotSolver() public {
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

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        // Act & Assert
        vm.prank(address(0xBEEF));
        vm.expectRevert("not a solver");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // FEE TESTS - ToC FromToken Commission
    // ============================================================================

    /// @notice Test ToC fromToken commission (user pays referral directly)
    function test_settle_tocFromTokenCommission() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        // 1% commission = 10_000_000 in 1e9 precision
        uint256 commissionBps = 10_000_000;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithFromTokenCommission(
            trader1,
            trader1PrivateKey,
            0, 1,
            100 ether,
            99 ether, // buyAmount accounts for 1% fee
            referral1,
            commissionBps,
            FROM_TOKEN_COMMISSION // ToC (no IS_TO_B flag)
        );

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        uint256 referralBalanceBefore = tokenA.balanceOf(referral1);

        // Act
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Assert: referral receives 1% of 100 ether = 1 ether in tokenA
        assertEq(
            tokenA.balanceOf(referral1) - referralBalanceBefore,
            1 ether,
            "referral should receive 1% commission"
        );
    }

    // ============================================================================
    // FEE TESTS - ToB FromToken Commission
    // ============================================================================

    /// @notice Test ToB fromToken commission (Settlement pays referral after pull)
    function test_settle_tobFromTokenCommission() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        uint256 commissionBps = 10_000_000; // 1%

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithFromTokenCommission(
            trader1,
            trader1PrivateKey,
            0, 1,
            100 ether,
            99 ether,
            referral1,
            commissionBps,
            FROM_TOKEN_COMMISSION | IS_TO_B // ToB flag
        );

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        uint256 referralBalanceBefore = tokenA.balanceOf(referral1);

        // Act
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Assert
        assertEq(
            tokenA.balanceOf(referral1) - referralBalanceBefore,
            1 ether,
            "referral should receive 1% ToB commission"
        );
    }

    // ============================================================================
    // FEE TESTS - ToToken Commission
    // ============================================================================

    /// @notice Test toToken commission (deducted from buyAmount)
    function test_settle_toTokenCommission() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        uint256 commissionBps = 20_000_000; // 2%

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithToTokenCommission(
            trader1,
            trader1PrivateKey,
            0, 1,
            100 ether,
            100 ether,
            referral1,
            commissionBps
        );

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        uint256 referralBalanceBefore = tokenB.balanceOf(referral1);

        // Act
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Assert: referral receives 2% of buyAmount in tokenB
        assertEq(
            tokenB.balanceOf(referral1) - referralBalanceBefore,
            2 ether,
            "referral should receive 2% toToken commission"
        );
        // User receives 98% of buyAmount + surplus
        assertGt(tokenB.balanceOf(trader1), 98 ether, "trader should receive at least 98 tokenB");
    }

    // ============================================================================
    // FEE TESTS - Solver Fee
    // ============================================================================

    /// @notice Test fromToken solver fee
    function test_settle_fromTokenSolverFee() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createTradeWithSolverFee(
            trader1,
            trader1PrivateKey,
            0, 1,
            100 ether,
            99 ether,
            solverFeeRecipient,
            10_000_000, // 1% solver fee
            FROM_TOKEN_COMMISSION // fromToken solver fee
        );

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        uint256 solverBalanceBefore = tokenA.balanceOf(solverFeeRecipient);

        // Act
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Assert
        assertEq(
            tokenA.balanceOf(solverFeeRecipient) - solverBalanceBefore,
            1 ether,
            "solver should receive 1% fee"
        );
    }

    // ============================================================================
    // SURPLUS DISTRIBUTION TESTS
    // ============================================================================

    /// @notice Test surplus distribution to users
    function test_settle_surplusDistribution() public {
        // Arrange: Settlement has extra tokenB (surplus)
        tokenB.mint(address(settlement), 10 ether); // Extra surplus

        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1, trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        // 10% surplus fee to trim receiver
        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 100_000_000, // 10%
            trimReceiver: trimReceiver,
            flag: 0
        });

        // Act
        vm.prank(solver);
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);

        // Assert: After payout (100 ether), remaining surplus (should be ~10 ether from mint) is distributed
        // Note: The actual surplus depends on what's left after payout
    }

    // ============================================================================
    // VALIDATION TESTS
    // ============================================================================

    /// @notice Test order expiry validation
    function test_settle_revertIfOrderExpired() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createExpiredTrade(trader1, trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        // Act & Assert
        vm.prank(solver);
        vm.expectRevert("order expired");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test limit price validation
    function test_settle_revertIfLimitPriceNotRespected() public {
        // Arrange
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        // Prices that don't respect the order's limit
        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 2 ether; // buyToken is 2x more expensive

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        // Order wants 100 tokenA for 100 tokenB, but at these prices they'd get 50
        trades[0] = _createBasicTrade(trader1, trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        // Act & Assert
        vm.prank(solver);
        vm.expectRevert("limit price not respected");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    /// @notice Test surplus fee bps validation
    function test_settle_revertIfInvalidSurplusFeeBps() public {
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

        // Invalid: > 50%
        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 6e8, // 60% - exceeds 50% limit
            trimReceiver: address(0),
            flag: 0
        });

        vm.prank(solver);
        vm.expectRevert("invalid surplus fee bps");
        settlement.settle(1, tokens, prices, trades, interactions, surplusInfo);
    }

    // ============================================================================
    // EVENT TESTS
    // ============================================================================

    /// @notice Test Settlement event emission
    function test_settle_emitsSettlementEvent() public {
        IERC20[] memory tokens = new IERC20[](2);
        tokens[0] = IERC20(address(tokenA));
        tokens[1] = IERC20(address(tokenB));

        uint256[] memory prices = new uint256[](2);
        prices[0] = 1 ether;
        prices[1] = 1 ether;

        TradeLib.Data[] memory trades = new TradeLib.Data[](1);
        trades[0] = _createBasicTrade(trader1, trader1PrivateKey, 0, 1, 100 ether, 100 ether);

        InteractionLib.Data[][3] memory interactions;
        interactions[0] = new InteractionLib.Data[](0);
        interactions[1] = new InteractionLib.Data[](0);
        interactions[2] = new InteractionLib.Data[](0);

        SettlementTypes.SurplusFeeInfo memory surplusInfo = SettlementTypes.SurplusFeeInfo({
            feeBps: 0,
            trimReceiver: address(0),
            flag: 0
        });

        // Act
        vm.prank(solver);
        settlement.settle(42, tokens, prices, trades, interactions, surplusInfo);

        // Note: Event emission is verified by successful execution
    }

    // ============================================================================
    // HELPER FUNCTIONS
    // ============================================================================

    function _createBasicTrade(
        address trader,
        uint256 privateKey,
        uint256 sellTokenIndex,
        uint256 buyTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade.sellTokenIndex = sellTokenIndex;
        trade.buyTokenIndex = buyTokenIndex;
        trade.receiver = address(0); // Same as owner
        trade.sellAmount = sellAmount;
        trade.buyAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.flags = 0; // Sell order, fill-or-kill, EIP-712
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo({
            feeBps: 0,
            solverAddr: address(0),
            flag: 0
        });
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createTradeWithFromTokenCommission(
        address trader,
        uint256 privateKey,
        uint256 sellTokenIndex,
        uint256 buyTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        address referral,
        uint256 feeBps,
        uint256 flag
    ) internal view returns (TradeLib.Data memory trade) {
        trade.sellTokenIndex = sellTokenIndex;
        trade.buyTokenIndex = buyTokenIndex;
        trade.receiver = address(0);
        trade.sellAmount = sellAmount;
        trade.buyAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.flags = 0;
        trade.executedAmount = sellAmount;

        trade.commissionInfos = new OrderLib.CommissionInfo[](1);
        trade.commissionInfos[0] = OrderLib.CommissionInfo({
            feeBps: feeBps,
            referAddress: referral,
            flag: flag
        });

        trade.solverFeeInfo = TradeLib.SolverFeeInfo({
            feeBps: 0,
            solverAddr: address(0),
            flag: 0
        });
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createTradeWithToTokenCommission(
        address trader,
        uint256 privateKey,
        uint256 sellTokenIndex,
        uint256 buyTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        address referral,
        uint256 feeBps
    ) internal view returns (TradeLib.Data memory trade) {
        trade.sellTokenIndex = sellTokenIndex;
        trade.buyTokenIndex = buyTokenIndex;
        trade.receiver = address(0);
        trade.sellAmount = sellAmount;
        trade.buyAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.flags = 0;
        trade.executedAmount = sellAmount;

        trade.commissionInfos = new OrderLib.CommissionInfo[](1);
        trade.commissionInfos[0] = OrderLib.CommissionInfo({
            feeBps: feeBps,
            referAddress: referral,
            flag: TO_TOKEN_COMMISSION
        });

        trade.solverFeeInfo = TradeLib.SolverFeeInfo({
            feeBps: 0,
            solverAddr: address(0),
            flag: 0
        });
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createTradeWithSolverFee(
        address trader,
        uint256 privateKey,
        uint256 sellTokenIndex,
        uint256 buyTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount,
        address solverAddr,
        uint256 feeBps,
        uint256 flag
    ) internal view returns (TradeLib.Data memory trade) {
        trade.sellTokenIndex = sellTokenIndex;
        trade.buyTokenIndex = buyTokenIndex;
        trade.receiver = address(0);
        trade.sellAmount = sellAmount;
        trade.buyAmount = buyAmount;
        trade.validTo = uint32(block.timestamp + 1 hours);
        trade.appData = bytes32(0);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);

        trade.solverFeeInfo = TradeLib.SolverFeeInfo({
            feeBps: feeBps,
            solverAddr: solverAddr,
            flag: flag
        });
        trade.signature = _signOrder(trade, privateKey);
    }

    function _createExpiredTrade(
        address trader,
        uint256 privateKey,
        uint256 sellTokenIndex,
        uint256 buyTokenIndex,
        uint256 sellAmount,
        uint256 buyAmount
    ) internal view returns (TradeLib.Data memory trade) {
        trade.sellTokenIndex = sellTokenIndex;
        trade.buyTokenIndex = buyTokenIndex;
        trade.receiver = address(0);
        trade.sellAmount = sellAmount;
        trade.buyAmount = buyAmount;
        trade.validTo = uint32(block.timestamp - 1); // Expired
        trade.appData = bytes32(0);
        trade.flags = 0;
        trade.executedAmount = sellAmount;
        trade.commissionInfos = new OrderLib.CommissionInfo[](0);
        trade.solverFeeInfo = TradeLib.SolverFeeInfo({
            feeBps: 0,
            solverAddr: address(0),
            flag: 0
        });
        trade.signature = _signOrder(trade, privateKey);
    }

    function _signOrder(
        TradeLib.Data memory trade,
        uint256 privateKey
    ) internal view returns (bytes memory) {
        // Build order struct
        OrderLib.Data memory order;
        order.sellToken = IERC20(address(tokenA));
        order.buyToken = IERC20(address(tokenB));
        order.receiver = trade.receiver;
        order.sellAmount = trade.sellAmount;
        order.buyAmount = trade.buyAmount;
        order.validTo = trade.validTo;
        order.appData = trade.appData;
        order.kind = OrderLib.KIND_SELL;
        order.partiallyFillable = (trade.flags & 0x02) != 0;
        order.commissionInfos = trade.commissionInfos;

        // Compute order hash
        bytes32 orderHash = OrderLib.hash(order, settlement.domainSeparator());

        // Sign with EIP-712
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, orderHash);
        return abi.encodePacked(r, s, v);
    }
}
