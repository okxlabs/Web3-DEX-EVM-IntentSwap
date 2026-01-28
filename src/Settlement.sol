// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "./interfaces/Authentication.sol";
import "./interfaces/IERC20.sol";
import "./libraries/InteractionLib.sol";
import "./libraries/OrderLib.sol";
import "./libraries/TradeLib.sol";
import "./libraries/TransferLib.sol";
import "./libraries/SafeMath.sol";
import "./libraries/FeeLib.sol";
import "./libraries/SettlementTypes.sol";
import "./mixins/Signing.sol";
import "./mixins/ReentrancyGuard.sol";
import "./mixins/StorageAccessible.sol";

interface ITokenApproveProxy {
    function claimTokens(address token, address who, address dest, uint256 amount) external;
}

/// @title Settlement Contract
/// @notice Handles batch settlement of signed orders with fee distribution.
/// @dev Architecture:
///   - settle(): Orchestration only, delegates to specialized functions
///   - _computeXxx(): Pure computation, no side effects except filledAmount
///   - _executeXxx(): Execution only, performs actual transfers
///   - _buildXxx(): Array construction helpers
contract Settlement is Signing, ReentrancyGuard, StorageAccessible {
    using OrderLib for bytes;
    using SafeMath for uint256;

    // ============ Constants ============

    /// @dev Use FeeLib.COMMISSION_DENOM for consistency - kept here for local gas optimization
    uint256 private constant COMMISSION_DENOM = 1e9;

    // ============ Immutables ============

    Authentication public immutable authenticator;
    address public immutable tokenApproveProxy;

    // ============ State ============

    mapping(bytes => uint256) public filledAmount;

    // ============ Events ============

    event Trade(
        address indexed owner,
        IERC20 indexed fromTokenAddress,
        IERC20 indexed toTokenAddress,
        uint256 fromAmount,
        uint256 toAmount,
        bytes orderUid
    );

    event Interaction(address indexed target, uint256 value, bytes4 selector);
    event Settlement(address indexed solver, uint256 indexed settleId);
    event OrderInvalidated(address indexed owner, bytes orderUid);

    event CommissionFeePaid(
        bytes orderUID,
        address indexed token,
        address indexed referral,
        uint256 feeBps,
        uint256 feeAmount,
        uint256 flag
    );

    event SolverFeePaid(
        bytes orderUID,
        address indexed token,
        address indexed sovlerAddr,
        uint256 feeBps,
        uint256 feeAmount,
        uint256 flag
    );

    event SurplusFeePaid(
        address indexed token,
        address indexed trimAddress,
        uint256 feeBps,
        uint256 feeAmount,
        uint256 flag
    );

    event SurplusFeeUserPaid(
        bytes orderUID,
        address indexed token,
        address indexed userAddress,
        uint256 feeAmount
    );

    event FromTokenRefunded(
        bytes orderUID,
        address indexed token,
        address indexed owner,
        uint256 amount
    );

    // ============ Constructor ============

    constructor(Authentication authenticator_, address tokenApproveProxy_) {
        authenticator = authenticator_;
        tokenApproveProxy = tokenApproveProxy_;
    }

    // ============ Modifiers ============

    modifier onlySolver() {
        require(authenticator.isSolver(msg.sender), "not a solver");
        _;
    }

    modifier onlyInteraction() {
        require(address(this) == msg.sender, "not an interaction");
        _;
    }

    // ============ External Functions ============

    receive() external payable {}

    /// @notice Main settlement entry point.
    /// @dev Orchestrates the settlement flow in distinct phases.
    function settle(
        uint256 settleId,
        IERC20[] calldata tokens,
        uint256[] calldata clearingPrices,
        TradeLib.Data[] calldata trades,
        InteractionLib.Data[][3] calldata interactions,
        SettlementTypes.SurplusFeeInfo calldata surplusFeeInfo
    ) external nonReentrant onlySolver {
        require(surplusFeeInfo.feeBps <= 5e8, "invalid surplus fee bps");
        require(tokens.length == clearingPrices.length, "tokens/prices length mismatch");

        // Phase 1: Pre-swap interactions
        _executeInteractions(interactions[0]);

        // Phase 2: Compute all transfers
        SettlementTypes.ExecutionResult memory result = _computeAllTransfers(tokens, clearingPrices, trades);

        // Phase 3: Execute fund pulls (USER -> Settlement/recipients)
        _executeFundPulls(result.tocFromTokenFeeTransfers, result.inTransfers);

        // Phase 4: Execute ToB fromToken fees (Settlement ->ToB Fee recipients)
        _executeTransfers(result.tobFromTokenFeeTransfers);

        // Phase 5: Swap interactions
        _executeInteractions(interactions[1]);

        // Phase 6: Execute payouts (Settlement -> users/fee recipients)
        _executePayouts(result.outTransfers);

        // Phase 7: Distribute surplus and emit events
        _distributeSurplusAndEmitEvents(result.outTransfers, result.tradeInfos, surplusFeeInfo);

        // Phase 8: Refund any remaining fromToken balance to users (pro-rata by netFromForSwap).
        _refundFromTokenResiduals(result.tradeInfos);

        // Phase 9: Post-settlement interactions (cleanup-only)
        _executePostInteractions(interactions[2]);

        emit Settlement(msg.sender, settleId);
    }

    /// @dev Executes post interactions.
    function _executePostInteractions(InteractionLib.Data[] calldata interactions) private {
        for (uint256 i = 0; i < interactions.length; ++i) {
            InteractionLib.Data calldata ix = interactions[i];
            require(ix.target == address(this), "post interaction must target self");
            InteractionLib.execute(ix);
            emit Interaction(ix.target, ix.value, InteractionLib.selector(ix));
        }
    }

    /// @dev Refunds this batch's fromToken residual to users, pro-rata by netFromForSwap.
    function _refundFromTokenResiduals(SettlementTypes.TradeInfo[] memory tradeInfos) private {
        uint256 n = tradeInfos.length;
        if (n == 0) return;

        // Build per-token refund context (similar structure to surplus distribution):
        // - tokens[]: unique fromToken list
        // - sumBase[]: sum of netFromForSwap per token (pro-rata weight)
        // - lastTradeIdx[]: last trade index with netFromForSwap > 0 per token (absorbs dust)
        // - tradeTokenIdx[]: token index per trade (avoid repeated scans)
        IERC20[] memory tokens = new IERC20[](n);
        uint256[] memory sumBase = new uint256[](n);
        uint256[] memory lastTradeIdx = new uint256[](n);
        uint256[] memory tradeTokenIdx = new uint256[](n);
        uint256 tokenCount = 0;

        for (uint256 i = 0; i < n; i++) {
            IERC20 token = tradeInfos[i].fromTokenAddress;
            // NOTE: Skip invalid token entries (defensive) and native-ETH sentinel.
            if (address(token) == address(0) || address(token) == TransferLib.BUY_ETH_ADDRESS) {
                tradeTokenIdx[i] = type(uint256).max;
                continue;
            }

            uint256 tIdx = _findOrAddToken(tokens, token, tokenCount);
            if (tIdx == tokenCount) {
                tokenCount++;
            }

            tradeTokenIdx[i] = tIdx;
            uint256 w = tradeInfos[i].netFromForSwap;
            if (w > 0) {
                sumBase[tIdx] += w;
                lastTradeIdx[tIdx] = i;
            }
        }

        // Distribute current fromToken balances (no delta) pro-rata to trade owners.
        for (uint256 t = 0; t < tokenCount; t++) {
            IERC20 token = tokens[t];
            uint256 residual = token.balanceOf(address(this));
            if (residual == 0) continue;

            uint256 baseSum = sumBase[t];
            if (baseSum == 0) continue;

            // Distribute residual pro-rata to trade owners.
            uint256 distributed = 0;
            uint256 lastIdx = lastTradeIdx[t];

            for (uint256 i = 0; i < n; i++) {
                if (tradeTokenIdx[i] != t) continue;
                if (tradeInfos[i].netFromForSwap == 0) continue;

                uint256 share = (i == lastIdx)
                    ? (residual - distributed)
                    : (residual * tradeInfos[i].netFromForSwap) / baseSum;

                if (share == 0) continue;
                distributed += share;
                _safeTransfer(token, tradeInfos[i].owner, share);
                emit FromTokenRefunded(tradeInfos[i].orderUid, address(token), tradeInfos[i].owner, share);
            }
        }
    }

    function invalidateOrder(bytes calldata orderUid) external {
        (, address owner, ) = orderUid.extractOrderUidParams();
        require(owner == msg.sender, "caller does not own order");
        filledAmount[orderUid] = type(uint256).max;
        emit OrderInvalidated(owner, orderUid);
    }

    function freeFilledAmountStorage(bytes[] calldata orderUids) external onlyInteraction {
        _freeOrderStorage(filledAmount, orderUids);
    }

    function freePreSignatureStorage(bytes[] calldata orderUids) external onlyInteraction {
        _freeOrderStorage(preSignature, orderUids);
    }

    // ============================================================================
    // COMPUTATION LAYER - Pure calculations, no external calls (except filledAmount)
    // ============================================================================

    /// @dev Computes all transfer arrays for the batch.
    /// @notice Single responsibility: iterate trades and aggregate results.
    function _computeAllTransfers(
        IERC20[] calldata tokens,
        uint256[] calldata clearingPrices,
        TradeLib.Data[] calldata trades
    ) internal returns (SettlementTypes.ExecutionResult memory result) {
        uint256 n = trades.length;
        SettlementTypes.TransferBuilder memory builder = _initTransferBuilder(n);
        result.tradeInfos = new SettlementTypes.TradeInfo[](n);

        RecoveredOrder memory order = allocateRecoveredOrder();

        for (uint256 i = 0; i < n; ++i) {
            _processSingleTrade(tokens, clearingPrices, trades[i], order, builder, result.tradeInfos, i);
        }

        result.inTransfers = _finalizeArray(builder.inTransfers, builder.inCount);
        result.outTransfers = _finalizeArray(builder.outTransfers, builder.outCount);
        result.tocFromTokenFeeTransfers = _finalizeToCArray(builder.tocFromTransfers, builder.tocFromCount);
        result.tobFromTokenFeeTransfers = _finalizeToBArray(builder.tobFromTransfers, builder.tobFromCount);
    }

    /// @dev Processes a single trade: validates, computes amounts, builds transfers.
    function _processSingleTrade(
        IERC20[] calldata tokens,
        uint256[] calldata clearingPrices,
        TradeLib.Data calldata trade,
        RecoveredOrder memory order,
        SettlementTypes.TransferBuilder memory builder,
        SettlementTypes.TradeInfo[] memory tradeInfos,
        uint256 tradeIndex
    ) internal {
        // Step 1: Recover order from trade
        recoverOrderFromTrade(order, tokens, trade);

        // Step 2: Validate and compute base amounts
        (uint256 fromGross, uint256 toGross) = _validateAndComputeAmounts(
            order, clearingPrices[trade.fromTokenIndex], clearingPrices[trade.toTokenIndex],
            trade.executedAmount, trade.solverFeeInfo
        );
        uint256 netFromForSwap = _netFromForSwap(order.data.commissionInfos, trade.solverFeeInfo, fromGross);

        // Step 3: Validate fee config once and enforce solver/referral fee direction consistency.
        FeeLib.FeeConfig memory feeConfig = _getValidatedFeeConfig(order.data.commissionInfos, trade.solverFeeInfo);

        // Step 4: Process fromToken fees
        uint256 netInAmount = _processFromTokenFees(order, fromGross, trade.solverFeeInfo, builder, feeConfig);

        // Step 5: Process toToken fees and add user payout
        uint256 userPayoutIndex = _processToTokenFeesAndPayout(order, toGross, trade.solverFeeInfo, builder, feeConfig);

        // Step 6: Add main pull transfer
        _addInTransfer(builder, order.owner, order.data.fromTokenAddress, netInAmount);

        // Step 7: Store trade info
        tradeInfos[tradeIndex] = SettlementTypes.TradeInfo({
            orderUid: order.uid,
            owner: order.owner,
            fromTokenAddress: order.data.fromTokenAddress,
            toTokenAddress: order.data.toTokenAddress,
            fromAmount: fromGross,
            netFromForSwap: netFromForSwap,
            payoutIndex: userPayoutIndex
        });
    }

    function _netFromForSwap(
        OrderLib.CommissionInfo[] memory infos,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        uint256 fromGross
    ) private pure returns (uint256) {
        uint256 fromFees = FeeLib.computeFromTokenCommissionFees(infos, fromGross)
            + FeeLib.computeFromTokenSolverFee(solverFeeInfo, fromGross);
        require(fromFees <= fromGross, "fees exceed from");
        return fromGross - fromFees;
    }

    /// @dev Validates order and computes gross sell/buy amounts.
    /// @notice Single responsibility: validation + amount calculation.
    function _validateAndComputeAmounts(
        RecoveredOrder memory order,
        uint256 fromPrice,
        uint256 toPrice,
        uint256 executedAmount,
        TradeLib.SolverFeeInfo calldata solverFeeInfo
    ) internal returns (uint256 fromGross, uint256 toGross) {
        OrderLib.Data memory data = order.data;

        // Validate order
        require(data.validTo >= block.timestamp, "order expired");
        require(data.fromAmount.mul(fromPrice) >= data.toAmount.mul(toPrice), "limit price not respected");

        // Compute gross sell
        fromGross = data.partiallyFillable ? executedAmount : data.fromAmount;

        // Compute net sell for swap (deduct fromToken fees)
        uint256 fromFees = FeeLib.computeFromTokenCommissionFees(data.commissionInfos, fromGross)
            + FeeLib.computeFromTokenSolverFee(solverFeeInfo, fromGross);
        require(fromFees <= fromGross, "fees exceed from");

        // Compute gross buy from net sell
        uint256 netFrom = fromGross - fromFees;
        toGross = netFrom.mul(fromPrice).ceilDiv(toPrice);

        // Update filled amount
        uint256 newFilled = filledAmount[order.uid].add(fromGross);
        require(newFilled <= data.fromAmount, "order filled");
        filledAmount[order.uid] = newFilled;
    }

    /// @dev Processes all fromToken fees for a trade.
    /// @notice Single responsibility: fromToken fee handling.
    /// @return netInAmount Amount to pull after ToC deductions.
    function _processFromTokenFees(
        RecoveredOrder memory order,
        uint256 fromGross,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        SettlementTypes.TransferBuilder memory builder,
        FeeLib.FeeConfig memory config
    ) internal returns (uint256 netInAmount) {
        OrderLib.CommissionInfo[] memory infos = order.data.commissionInfos;
        uint256 tocTotal = 0;

        // Process commission fees if fromToken
        if (config.isFromToken && infos.length > 0) {
            if (config.isToB) {
                _addToBFromTokenCommissions(order, infos, fromGross, builder);
            } else {
                tocTotal += _addToCFromTokenCommissions(order, infos, fromGross, builder);
            }
        }

        // Process solver fee if fromToken
        if (FeeLib.isSolverFeeFromToken(solverFeeInfo)) {
            uint256 fee = FeeLib.computeFromTokenSolverFee(solverFeeInfo, fromGross);
            if (fee > 0) {
                _emitSolverFee(order.uid, order.data.fromTokenAddress, solverFeeInfo, fee);
                if (FeeLib.isSolverFeeToB(solverFeeInfo)) {
                    _addToBFromTokenSolverFee(order, solverFeeInfo, fee, builder);
                } else {
                    tocTotal += fee;
                    _addToCTransfer(builder, order.owner, order.data.fromTokenAddress, solverFeeInfo.solverAddr, fee);
                }
            }
        }

        require(tocTotal <= fromGross, "fees exceed from");
        netInAmount = fromGross - tocTotal;
    }

    /// @dev Processes toToken fees and adds user payout.
    /// @notice Single responsibility: toToken fee handling + user payout.
    /// @return userPayoutIndex Index of user payout in outTransfers.
    function _processToTokenFeesAndPayout(
        RecoveredOrder memory order,
        uint256 toGross,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        SettlementTypes.TransferBuilder memory builder,
        FeeLib.FeeConfig memory config
    ) internal returns (uint256 userPayoutIndex) {
        OrderLib.CommissionInfo[] memory infos = order.data.commissionInfos;
        uint256 totalFees = 0;

        // Process commission fees if toToken
        if (!config.isFromToken && infos.length > 0) {
            totalFees += _addToTokenCommissions(order, infos, toGross, builder);
        }

        // Process solver fee if toToken
        if (FeeLib.isSolverFeeToToken(solverFeeInfo)) {
            uint256 fee = FeeLib.computeToTokenSolverFee(solverFeeInfo, toGross);
            if (fee > 0) {
                totalFees += fee;
                _emitSolverFee(order.uid, order.data.toTokenAddress, solverFeeInfo, fee);
                _addOutTransfer(builder, solverFeeInfo.solverAddr, order.data.toTokenAddress, fee);
            }
        }

        require(totalFees <= toGross, "fees exceed to");

        // Add user payout
        userPayoutIndex = builder.outCount;
        _addOutTransfer(builder, order.receiver, order.data.toTokenAddress, toGross - totalFees);
    }

    // ============================================================================
    // FEE CONFIG HELPERS
    // ============================================================================

    /// @dev Validates commission infos once and returns fee config.
    /// @notice Centralizes fee config validation to avoid duplicate calls.
    function _getValidatedFeeConfig(
        OrderLib.CommissionInfo[] memory infos,
        TradeLib.SolverFeeInfo calldata solverFeeInfo
    ) private pure returns (FeeLib.FeeConfig memory config) {
        bool hasReferralFee = false;
        for (uint256 i = 0; i < infos.length; i++) {
            if (infos[i].feeBps > 0) {
                hasReferralFee = true;
                break;
            }
        }

        if (infos.length > 0) {
            config = FeeLib.validateCommissionInfos(infos);
        }

        // No solver fee => nothing to validate.
        if (solverFeeInfo.feeBps == 0) return config;

        bool solverIsFrom = (solverFeeInfo.flag & FeeLib.FROM_TOKEN_COMMISSION) != 0;
        bool solverIsTo = (solverFeeInfo.flag & FeeLib.TO_TOKEN_COMMISSION) != 0;

        // Solver fee must specify exactly one direction bit.
        require(!(solverIsFrom && solverIsTo), "invalid solver fee direction");
        require(solverIsFrom || solverIsTo, "missing solver fee direction");

        // When referral fee is effectively enabled, enforce same direction.
        if (hasReferralFee) {
            require(
                (config.isFromToken && solverIsFrom) || (!config.isFromToken && solverIsTo),
                "solver/referral fee direction mismatch"
            );
        }
    }

    // ============================================================================
    // BUILDER HELPERS - Array construction
    // ============================================================================

    function _initTransferBuilder(uint256 tradeCount) private pure returns (SettlementTypes.TransferBuilder memory b) {
        b.inTransfers = new TransferLib.Data[](tradeCount);
        b.outTransfers = new TransferLib.Data[](tradeCount * 5);
        b.tocFromTransfers = new SettlementTypes.ToCFromTokenFeeTransfer[](tradeCount * 4);
        b.tobFromTransfers = new SettlementTypes.ToBFromTokenFeeTransfer[](tradeCount * 4);
    }

    function _addInTransfer(SettlementTypes.TransferBuilder memory b, address account, IERC20 token, uint256 amount) private pure {
        b.inTransfers[b.inCount++] = TransferLib.Data(account, token, amount);
    }

    function _addOutTransfer(SettlementTypes.TransferBuilder memory b, address account, IERC20 token, uint256 amount) private pure {
        b.outTransfers[b.outCount++] = TransferLib.Data(account, token, amount);
    }

    function _addToCTransfer(SettlementTypes.TransferBuilder memory b, address owner, IERC20 token, address recipient, uint256 amount) private pure {
        b.tocFromTransfers[b.tocFromCount++] = SettlementTypes.ToCFromTokenFeeTransfer(owner, token, recipient, amount);
    }

    function _addToBFromTransfer(SettlementTypes.TransferBuilder memory b, bytes memory uid, IERC20 token, address recipient, uint256 feeBps, uint256 amount, uint256 flag) private pure {
        b.tobFromTransfers[b.tobFromCount++] = SettlementTypes.ToBFromTokenFeeTransfer(uid, token, recipient, feeBps, amount, flag);
    }

    // ============================================================================
    // FEE PROCESSING HELPERS - Build fee transfers
    // ============================================================================

    /// @dev Adds ToC fromToken commission transfers.
    function _addToCFromTokenCommissions(
        RecoveredOrder memory order,
        OrderLib.CommissionInfo[] memory infos,
        uint256 fromGross,
        SettlementTypes.TransferBuilder memory builder
    ) private returns (uint256 total) {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.FROM_TOKEN_COMMISSION) == 0 || infos[i].feeBps == 0) continue;
            uint256 fee = FeeLib.calculateFee(fromGross, infos[i].feeBps);
            if (fee == 0) continue;

            total += fee;
            emit CommissionFeePaid(order.uid, address(order.data.fromTokenAddress), infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
            _addToCTransfer(builder, order.owner, order.data.fromTokenAddress, infos[i].referAddress, fee);
        }
    }

    /// @dev Adds ToB fromToken commission transfers.
    function _addToBFromTokenCommissions(
        RecoveredOrder memory order,
        OrderLib.CommissionInfo[] memory infos,
        uint256 fromGross,
        SettlementTypes.TransferBuilder memory builder
    ) private {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.FROM_TOKEN_COMMISSION) == 0 || infos[i].feeBps == 0) continue;
            uint256 fee = FeeLib.calculateFee(fromGross, infos[i].feeBps);
            if (fee == 0) continue;

            emit CommissionFeePaid(order.uid, address(order.data.fromTokenAddress), infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
            _addToBFromTransfer(builder, order.uid, order.data.fromTokenAddress, infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
        }
    }

    /// @dev Adds toToken commission transfers.
    function _addToTokenCommissions(
        RecoveredOrder memory order,
        OrderLib.CommissionInfo[] memory infos,
        uint256 toGross,
        SettlementTypes.TransferBuilder memory builder
    ) private returns (uint256 total) {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.TO_TOKEN_COMMISSION) == 0 || infos[i].feeBps == 0) continue;
            uint256 fee = FeeLib.calculateFee(toGross, infos[i].feeBps);
            if (fee == 0) continue;

            total += fee;
            emit CommissionFeePaid(order.uid, address(order.data.toTokenAddress), infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
            _addOutTransfer(builder, infos[i].referAddress, order.data.toTokenAddress, fee);
        }
    }

    /// @dev Adds ToB fromToken solver fee transfer.
    function _addToBFromTokenSolverFee(
        RecoveredOrder memory order,
        TradeLib.SolverFeeInfo calldata info,
        uint256 fee,
        SettlementTypes.TransferBuilder memory builder
    ) private pure {
        _addToBFromTransfer(builder, order.uid, order.data.fromTokenAddress, info.solverAddr, info.feeBps, fee, info.flag);
    }

    // ============================================================================
    // EXECUTION LAYER - Actual transfers, no computation
    // ============================================================================

    /// @dev Executes fund pulls from users.
    function _executeFundPulls(
        SettlementTypes.ToCFromTokenFeeTransfer[] memory tocFromTransfers,
        TransferLib.Data[] memory inTransfers
    ) private {
        ITokenApproveProxy proxy = ITokenApproveProxy(tokenApproveProxy);

        // ToC direct payments (USER -> recipient)
        for (uint256 i = 0; i < tocFromTransfers.length; i++) {
            SettlementTypes.ToCFromTokenFeeTransfer memory t = tocFromTransfers[i];
            if (t.amount == 0) continue;
            _requireNotNativeETH(t.token);
            proxy.claimTokens(address(t.token), t.owner, t.recipient, t.amount);
        }

        // Main pulls (USER -> Settlement)
        for (uint256 i = 0; i < inTransfers.length; i++) {
            TransferLib.Data memory t = inTransfers[i];
            if (t.amount == 0) continue;
            _requireNotNativeETH(t.token);
            proxy.claimTokens(address(t.token), t.account, address(this), t.amount);
        }
    }

    /// @dev Executes ToB fromToken fee transfers.
    function _executeTransfers(SettlementTypes.ToBFromTokenFeeTransfer[] memory transfers) private {
        for (uint256 i = 0; i < transfers.length; i++) {
            SettlementTypes.ToBFromTokenFeeTransfer memory t = transfers[i];
            if (t.amount == 0) continue;
            _requireNotNativeETH(t.token);
            _safeTransfer(t.token, t.recipient, t.amount);
        }
    }

    /// @dev Executes payout transfers.
    function _executePayouts(TransferLib.Data[] memory transfers) private {
        for (uint256 i = 0; i < transfers.length; i++) {
            TransferLib.Data memory t = transfers[i];
            if (t.amount == 0) continue;
            _requireNotNativeETH(t.token);
            _safeTransfer(t.token, t.account, t.amount);
        }
    }

    /// @dev Executes interaction calls.
    function _executeInteractions(InteractionLib.Data[] calldata interactions) private {
        for (uint256 i = 0; i < interactions.length; ++i) {
            InteractionLib.Data calldata ix = interactions[i];
            require(ix.target != tokenApproveProxy, "forbidden interaction");
            InteractionLib.execute(ix);
            emit Interaction(ix.target, ix.value, InteractionLib.selector(ix));
        }
    }

    // ============================================================================
    // SURPLUS DISTRIBUTION - Separate phase after all interactions
    // ============================================================================

    /// @dev Distributes surplus and emits trade events.
    function _distributeSurplusAndEmitEvents(
        TransferLib.Data[] memory outTransfers,
        SettlementTypes.TradeInfo[] memory tradeInfos,
        SettlementTypes.SurplusFeeInfo calldata surplusInfo
    ) private {
        if (outTransfers.length == 0) return;

        // Step 1: Build surplus context (collects token stats + computes surplus totals)
        SettlementTypes.SurplusContext memory ctx = _buildSurplusContext(outTransfers, tradeInfos, surplusInfo.feeBps);

        // Step 2: Distribute surplus and collect bonuses
        uint256[] memory bonuses = _distributeSurplus(outTransfers, tradeInfos, ctx, surplusInfo);

        // Step 3: Emit trade events
        _emitTradeEvents(tradeInfos, outTransfers, bonuses);
    }

    /// @dev Builds surplus context with all per-token statistics.
    function _buildSurplusContext(
        TransferLib.Data[] memory outTransfers,
        SettlementTypes.TradeInfo[] memory tradeInfos,
        uint256 surplusFeeBps
    ) private view returns (SettlementTypes.SurplusContext memory ctx) {
        uint256 n = tradeInfos.length;
        ctx.tokens = new IERC20[](n);
        ctx.sumBase = new uint256[](n);
        ctx.counts = new uint256[](n);
        ctx.tokenIdx = new uint256[](n);
        ctx.trimTotals = new uint256[](n);
        ctx.userTotals = new uint256[](n);

        // Collect token statistics
        for (uint256 i = 0; i < n; i++) {
            uint256 idx = tradeInfos[i].payoutIndex;
            IERC20 token = outTransfers[idx].token;
            uint256 amount = outTransfers[idx].amount;

            uint256 tIdx = _findOrAddToken(ctx.tokens, token, ctx.tokenCount);
            if (tIdx == ctx.tokenCount) {
                ctx.tokenCount++;
            }

            ctx.tokenIdx[i] = tIdx;
            ctx.sumBase[tIdx] += amount;
            ctx.counts[tIdx]++;
        }

        // Compute surplus totals per token
        for (uint256 t = 0; t < ctx.tokenCount; t++) {
            if (address(ctx.tokens[t]) == TransferLib.BUY_ETH_ADDRESS) continue;

            uint256 surplus = ctx.tokens[t].balanceOf(address(this));
            if (surplus == 0) continue;
            require(ctx.sumBase[t] > 0, "no user payouts");

            ctx.trimTotals[t] = (surplus * surplusFeeBps) / COMMISSION_DENOM;
            ctx.userTotals[t] = surplus - ctx.trimTotals[t];
        }
    }

    /// @dev Finds token index or adds new token.
    function _findOrAddToken(IERC20[] memory tokens, IERC20 token, uint256 count) private pure returns (uint256) {
        for (uint256 j = 0; j < count; j++) {
            if (address(tokens[j]) == address(token)) return j;
        }
        tokens[count] = token;
        return count;
    }

    /// @dev Distributes surplus to users and trim receiver.
    /// @return bonuses Array of bonus amounts per payout index.
    function _distributeSurplus(
        TransferLib.Data[] memory outTransfers,
        SettlementTypes.TradeInfo[] memory tradeInfos,
        SettlementTypes.SurplusContext memory ctx,
        SettlementTypes.SurplusFeeInfo calldata surplusInfo
    ) private returns (uint256[] memory bonuses) {
        bonuses = new uint256[](outTransfers.length);
        uint256[] memory seen = new uint256[](ctx.tokenCount);
        uint256[] memory distUser = new uint256[](ctx.tokenCount);
        uint256[] memory distTrim = new uint256[](ctx.tokenCount);

        for (uint256 i = 0; i < tradeInfos.length; i++) {
            uint256 payIdx = tradeInfos[i].payoutIndex;
            uint256 tIdx = ctx.tokenIdx[i];
            IERC20 token = ctx.tokens[tIdx];

            if (address(token) == TransferLib.BUY_ETH_ADDRESS) continue;
            if (ctx.userTotals[tIdx] == 0 && ctx.trimTotals[tIdx] == 0) continue;

            uint256 base = outTransfers[payIdx].amount;
            seen[tIdx]++;

            (uint256 userShare, uint256 trimShare) = _computeShares(
                seen[tIdx], ctx.counts[tIdx], base, ctx.sumBase[tIdx],
                ctx.userTotals[tIdx], ctx.trimTotals[tIdx], distUser[tIdx], distTrim[tIdx]
            );

            distUser[tIdx] += userShare;
            distTrim[tIdx] += trimShare;

            _transferSurplusShares(
                tradeInfos[i].orderUid,
                token,
                outTransfers[payIdx].account,
                userShare,
                trimShare,
                surplusInfo,
                bonuses,
                payIdx
            );
        }
    }

    /// @dev Computes user and trim shares for a single payout.
    function _computeShares(
        uint256 seen,
        uint256 count,
        uint256 base,
        uint256 sumBase,
        uint256 userTotal,
        uint256 trimTotal,
        uint256 distUser,
        uint256 distTrim
    ) private pure returns (uint256 userShare, uint256 trimShare) {
        if (seen == count) {
            // Last one gets remainder to avoid rounding dust
            userShare = userTotal - distUser;
            trimShare = trimTotal - distTrim;
        } else {
            userShare = (userTotal * base) / sumBase;
            trimShare = (trimTotal * base) / sumBase;
        }
    }

    /// @dev Transfers surplus shares to user and trim receiver.
    function _transferSurplusShares(
        bytes memory orderUid,
        IERC20 token,
        address userAccount,
        uint256 userShare,
        uint256 trimShare,
        SettlementTypes.SurplusFeeInfo calldata surplusInfo,
        uint256[] memory bonuses,
        uint256 payIdx
    ) private {
        if (userShare > 0) {
            bonuses[payIdx] += userShare;
            _safeTransfer(token, userAccount, userShare);
            emit SurplusFeeUserPaid(orderUid, address(token), userAccount, userShare);
        }

        if (trimShare > 0) {
            address receiver = surplusInfo.trimReceiver == address(0) ? userAccount : surplusInfo.trimReceiver;
            _safeTransfer(token, receiver, trimShare);
            emit SurplusFeePaid(address(token), receiver, surplusInfo.feeBps, trimShare, surplusInfo.flag);
        }
    }

    // ============================================================================
    // UTILITIES
    // ============================================================================

    function _requireNotNativeETH(IERC20 token) private pure {
        require(address(token) != TransferLib.BUY_ETH_ADDRESS, "cannot transfer native ETH");
    }

    /// @dev Safe ERC20 transfer that handles non-standard tokens (e.g., USDT).
    /// @notice Some tokens don't return bool on transfer, this handles both cases.
    function _safeTransfer(IERC20 token, address to, uint256 amount) private {
        (bool success, bytes memory data) = address(token).call(
            abi.encodeWithSelector(token.transfer.selector, to, amount)
        );
        require(success && (data.length == 0 || abi.decode(data, (bool))), "transfer failed");
    }

    function _emitSolverFee(bytes memory uid, IERC20 token, TradeLib.SolverFeeInfo calldata info, uint256 amount) private {
        emit SolverFeePaid(uid, address(token), info.solverAddr, info.feeBps, amount, info.flag);
    }

    function _emitTradeEvents(
        SettlementTypes.TradeInfo[] memory infos,
        TransferLib.Data[] memory outTransfers,
        uint256[] memory bonuses
    ) private {
        for (uint256 i = 0; i < infos.length; i++) {
            uint256 idx = infos[i].payoutIndex;
            emit Trade(
                infos[i].owner,
                infos[i].fromTokenAddress,
                infos[i].toTokenAddress,
                infos[i].fromAmount,
                outTransfers[idx].amount + bonuses[idx],
                infos[i].orderUid
            );
        }
    }

    function _freeOrderStorage(mapping(bytes => uint256) storage store, bytes[] calldata uids) private {
        for (uint256 i = 0; i < uids.length; ++i) {
            (, , uint32 validTo) = uids[i].extractOrderUidParams();
            require(validTo < block.timestamp, "order still valid");
            store[uids[i]] = 0;
        }
    }

    // ============================================================================
    // ARRAY FINALIZATION
    // ============================================================================

    function _finalizeArray(TransferLib.Data[] memory src, uint256 len) private pure returns (TransferLib.Data[] memory dst) {
        dst = new TransferLib.Data[](len);
        for (uint256 i = 0; i < len; i++) dst[i] = src[i];
    }

    function _finalizeToCArray(SettlementTypes.ToCFromTokenFeeTransfer[] memory src, uint256 len) private pure returns (SettlementTypes.ToCFromTokenFeeTransfer[] memory dst) {
        dst = new SettlementTypes.ToCFromTokenFeeTransfer[](len);
        for (uint256 i = 0; i < len; i++) dst[i] = src[i];
    }

    function _finalizeToBArray(SettlementTypes.ToBFromTokenFeeTransfer[] memory src, uint256 len) private pure returns (SettlementTypes.ToBFromTokenFeeTransfer[] memory dst) {
        dst = new SettlementTypes.ToBFromTokenFeeTransfer[](len);
        for (uint256 i = 0; i < len; i++) dst[i] = src[i];
    }
}
