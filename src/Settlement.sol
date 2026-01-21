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

    uint256 private constant COMMISSION_DENOM = 1e9;

    // ============ Immutables ============

    Authentication public immutable authenticator;
    address public immutable tokenApproveProxy;

    // ============ State ============

    mapping(bytes => uint256) public filledAmount;

    // ============ Events ============

    event Trade(
        address indexed owner,
        IERC20 indexed sellToken,
        IERC20 indexed buyToken,
        uint256 sellAmount,
        uint256 buyAmount,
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
        _executeFundPulls(result.tocFromTokenTransfers, result.inTransfers);

        // Phase 4: Execute ToB fromToken fees (Settlement ->ToB Fee recipients)
        _executeTransfers(result.tobFromTokenFeeTransfers);

        // Phase 5: Swap interactions
        _executeInteractions(interactions[1]);

        // Phase 6: Execute payouts (Settlement -> users/fee recipients)
        _executePayouts(result.outTransfers);

        // Phase 7: Post-swap interactions
        _executeInteractions(interactions[2]);

        // Phase 8: Distribute surplus and emit events
        _distributeSurplusAndEmitEvents(result.outTransfers, result.tradeInfos, surplusFeeInfo);

        emit Settlement(msg.sender, settleId);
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
        result.tocFromTokenTransfers = _finalizeToCArray(builder.tocTransfers, builder.tocCount);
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
        (uint256 sellGross, uint256 buyGross) = _validateAndComputeAmounts(
            order, clearingPrices[trade.sellTokenIndex], clearingPrices[trade.buyTokenIndex],
            trade.executedAmount, trade.solverFeeInfo
        );

        // Step 3: Process fromToken fees
        uint256 netInAmount = _processFromTokenFees(order, sellGross, trade.solverFeeInfo, builder);

        // Step 4: Process toToken fees and add user payout
        uint256 userPayoutIndex = _processToTokenFeesAndPayout(order, buyGross, trade.solverFeeInfo, builder);

        // Step 5: Add main pull transfer
        _addInTransfer(builder, order.owner, order.data.sellToken, netInAmount);

        // Step 6: Store trade info
        tradeInfos[tradeIndex] = SettlementTypes.TradeInfo({
            orderUid: order.uid,
            owner: order.owner,
            sellToken: order.data.sellToken,
            buyToken: order.data.buyToken,
            sellAmount: sellGross,
            payoutIndex: userPayoutIndex
        });
    }

    /// @dev Validates order and computes gross sell/buy amounts.
    /// @notice Single responsibility: validation + amount calculation.
    function _validateAndComputeAmounts(
        RecoveredOrder memory order,
        uint256 sellPrice,
        uint256 buyPrice,
        uint256 executedAmount,
        TradeLib.SolverFeeInfo calldata solverFeeInfo
    ) internal returns (uint256 sellGross, uint256 buyGross) {
        OrderLib.Data memory data = order.data;

        // Validate order
        require(data.validTo >= block.timestamp, "order expired");
        require(data.sellAmount.mul(sellPrice) >= data.buyAmount.mul(buyPrice), "limit price not respected");

        // Compute gross sell
        sellGross = data.partiallyFillable ? executedAmount : data.sellAmount;

        // Compute net sell for swap (deduct fromToken fees)
        uint256 fromFees = FeeLib.computeFromTokenCommissionFees(data.commissionInfos, sellGross)
            + FeeLib.computeFromTokenSolverFee(solverFeeInfo, sellGross);
        require(fromFees <= sellGross, "fees exceed sell");

        // Compute gross buy from net sell
        uint256 netSell = sellGross - fromFees;
        buyGross = netSell.mul(sellPrice).ceilDiv(buyPrice);

        // Update filled amount
        uint256 newFilled = filledAmount[order.uid].add(sellGross);
        require(newFilled <= data.sellAmount, "order filled");
        filledAmount[order.uid] = newFilled;
    }

    /// @dev Processes all fromToken fees for a trade.
    /// @notice Single responsibility: fromToken fee handling.
    /// @return netInAmount Amount to pull after ToC deductions.
    function _processFromTokenFees(
        RecoveredOrder memory order,
        uint256 sellGross,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        SettlementTypes.TransferBuilder memory builder
    ) internal returns (uint256 netInAmount) {
        OrderLib.CommissionInfo[] memory infos = order.data.commissionInfos;
        FeeLib.FeeConfig memory config;
        if (infos.length > 0) {
            config = FeeLib.validateCommissionInfos(infos);
        }

        uint256 tocTotal = 0;

        // Process commission fees if fromToken
        if (config.isFromToken && infos.length > 0) {
            if (config.isToB) {
                _addToBFromTokenCommissions(order, infos, sellGross, builder);
            } else {
                tocTotal += _addToCFromTokenCommissions(order, infos, sellGross, builder);
            }
        }

        // Process solver fee if fromToken
        if (FeeLib.isSolverFeeFromToken(solverFeeInfo)) {
            uint256 fee = FeeLib.computeFromTokenSolverFee(solverFeeInfo, sellGross);
            if (fee > 0) {
                _emitSolverFee(order.uid, order.data.sellToken, solverFeeInfo, fee);
                if (FeeLib.isSolverFeeToB(solverFeeInfo)) {
                    _addToBFromTokenSolverFee(order, solverFeeInfo, fee, builder);
                } else {
                    tocTotal += fee;
                    _addToCTransfer(builder, order.owner, order.data.sellToken, solverFeeInfo.solverAddr, fee);
                }
            }
        }

        require(tocTotal <= sellGross, "fees exceed sell");
        netInAmount = sellGross - tocTotal;
    }

    /// @dev Processes toToken fees and adds user payout.
    /// @notice Single responsibility: toToken fee handling + user payout.
    /// @return userPayoutIndex Index of user payout in outTransfers.
    function _processToTokenFeesAndPayout(
        RecoveredOrder memory order,
        uint256 buyGross,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        SettlementTypes.TransferBuilder memory builder
    ) internal returns (uint256 userPayoutIndex) {
        OrderLib.CommissionInfo[] memory infos = order.data.commissionInfos;
        FeeLib.FeeConfig memory config;
        if (infos.length > 0) {
            config = FeeLib.validateCommissionInfos(infos);
        }

        uint256 totalFees = 0;

        // Process commission fees if toToken
        if (!config.isFromToken && infos.length > 0) {
            totalFees += _addToTokenCommissions(order, infos, buyGross, builder);
        }

        // Process solver fee if toToken
        if (FeeLib.isSolverFeeToToken(solverFeeInfo)) {
            uint256 fee = FeeLib.computeToTokenSolverFee(solverFeeInfo, buyGross);
            if (fee > 0) {
                totalFees += fee;
                _emitSolverFee(order.uid, order.data.buyToken, solverFeeInfo, fee);
                _addOutTransfer(builder, solverFeeInfo.solverAddr, order.data.buyToken, fee);
            }
        }

        require(totalFees <= buyGross, "fees exceed buy");

        // Add user payout
        userPayoutIndex = builder.outCount;
        _addOutTransfer(builder, order.receiver, order.data.buyToken, buyGross - totalFees);
    }

    // ============================================================================
    // BUILDER HELPERS - Array construction
    // ============================================================================

    function _initTransferBuilder(uint256 tradeCount) private pure returns (SettlementTypes.TransferBuilder memory b) {
        b.inTransfers = new TransferLib.Data[](tradeCount);
        b.outTransfers = new TransferLib.Data[](tradeCount * 5);
        b.tocTransfers = new SettlementTypes.ToCFromTokenTransfer[](tradeCount * 4);
        b.tobFromTransfers = new SettlementTypes.ToBFromTokenFeeTransfer[](tradeCount * 4);
    }

    function _addInTransfer(SettlementTypes.TransferBuilder memory b, address account, IERC20 token, uint256 amount) private pure {
        b.inTransfers[b.inCount++] = TransferLib.Data(account, token, amount);
    }

    function _addOutTransfer(SettlementTypes.TransferBuilder memory b, address account, IERC20 token, uint256 amount) private pure {
        b.outTransfers[b.outCount++] = TransferLib.Data(account, token, amount);
    }

    function _addToCTransfer(SettlementTypes.TransferBuilder memory b, address owner, IERC20 token, address recipient, uint256 amount) private pure {
        b.tocTransfers[b.tocCount++] = SettlementTypes.ToCFromTokenTransfer(owner, token, recipient, amount);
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
        uint256 sellGross,
        SettlementTypes.TransferBuilder memory builder
    ) private returns (uint256 total) {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.FROM_TOKEN_COMMISSION) == 0 || infos[i].feeBps == 0) continue;
            uint256 fee = FeeLib.calculateFee(sellGross, infos[i].feeBps);
            if (fee == 0) continue;

            total += fee;
            emit CommissionFeePaid(order.uid, address(order.data.sellToken), infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
            _addToCTransfer(builder, order.owner, order.data.sellToken, infos[i].referAddress, fee);
        }
    }

    /// @dev Adds ToB fromToken commission transfers.
    function _addToBFromTokenCommissions(
        RecoveredOrder memory order,
        OrderLib.CommissionInfo[] memory infos,
        uint256 sellGross,
        SettlementTypes.TransferBuilder memory builder
    ) private {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.FROM_TOKEN_COMMISSION) == 0 || infos[i].feeBps == 0) continue;
            uint256 fee = FeeLib.calculateFee(sellGross, infos[i].feeBps);
            if (fee == 0) continue;

            emit CommissionFeePaid(order.uid, address(order.data.sellToken), infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
            _addToBFromTransfer(builder, order.uid, order.data.sellToken, infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
        }
    }

    /// @dev Adds toToken commission transfers.
    function _addToTokenCommissions(
        RecoveredOrder memory order,
        OrderLib.CommissionInfo[] memory infos,
        uint256 buyGross,
        SettlementTypes.TransferBuilder memory builder
    ) private returns (uint256 total) {
        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.TO_TOKEN_COMMISSION) == 0 || infos[i].feeBps == 0) continue;
            uint256 fee = FeeLib.calculateFee(buyGross, infos[i].feeBps);
            if (fee == 0) continue;

            total += fee;
            emit CommissionFeePaid(order.uid, address(order.data.buyToken), infos[i].referAddress, infos[i].feeBps, fee, infos[i].flag);
            _addOutTransfer(builder, infos[i].referAddress, order.data.buyToken, fee);
        }
    }

    /// @dev Adds ToB fromToken solver fee transfer.
    function _addToBFromTokenSolverFee(
        RecoveredOrder memory order,
        TradeLib.SolverFeeInfo calldata info,
        uint256 fee,
        SettlementTypes.TransferBuilder memory builder
    ) private pure {
        _addToBFromTransfer(builder, order.uid, order.data.sellToken, info.solverAddr, info.feeBps, fee, info.flag);
    }

    // ============================================================================
    // EXECUTION LAYER - Actual transfers, no computation
    // ============================================================================

    /// @dev Executes fund pulls from users.
    function _executeFundPulls(
        SettlementTypes.ToCFromTokenTransfer[] memory tocTransfers,
        TransferLib.Data[] memory inTransfers
    ) private {
        ITokenApproveProxy proxy = ITokenApproveProxy(tokenApproveProxy);

        // ToC direct payments (USER -> recipient)
        for (uint256 i = 0; i < tocTransfers.length; i++) {
            SettlementTypes.ToCFromTokenTransfer memory t = tocTransfers[i];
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
            require(t.token.transfer(t.recipient, t.amount), "transfer failed");
        }
    }

    /// @dev Executes payout transfers.
    function _executePayouts(TransferLib.Data[] memory transfers) private {
        for (uint256 i = 0; i < transfers.length; i++) {
            TransferLib.Data memory t = transfers[i];
            if (t.amount == 0) continue;
            _requireNotNativeETH(t.token);
            require(t.token.transfer(t.account, t.amount), "transfer failed");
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

        // Step 1: Collect token statistics
        (IERC20[] memory tokens, uint256[] memory sumBase, uint256[] memory counts, uint256[] memory tokenIdx, uint256 tokenCount)
            = _collectTokenStats(outTransfers, tradeInfos);

        // Step 2: Compute surplus per token
        uint256[] memory trimTotals = new uint256[](tokenCount);
        uint256[] memory userTotals = new uint256[](tokenCount);
        _computeSurplusTotals(tokens, sumBase, surplusInfo.feeBps, tokenCount, trimTotals, userTotals);

        // Step 3: Distribute and emit
        uint256[] memory bonuses = new uint256[](outTransfers.length);
        _distributeSurplus(outTransfers, tradeInfos, tokens, sumBase, counts, tokenIdx, trimTotals, userTotals, surplusInfo, bonuses);

        // Step 4: Emit trade events
        _emitTradeEvents(tradeInfos, outTransfers, bonuses);
    }

    /// @dev Collects per-token statistics from trades.
    function _collectTokenStats(
        TransferLib.Data[] memory outTransfers,
        SettlementTypes.TradeInfo[] memory tradeInfos
    ) private pure returns (
        IERC20[] memory tokens,
        uint256[] memory sumBase,
        uint256[] memory counts,
        uint256[] memory tokenIdx,
        uint256 tokenCount
    ) {
        uint256 n = tradeInfos.length;
        tokens = new IERC20[](n);
        sumBase = new uint256[](n);
        counts = new uint256[](n);
        tokenIdx = new uint256[](n);

        for (uint256 i = 0; i < n; i++) {
            uint256 idx = tradeInfos[i].payoutIndex;
            IERC20 token = outTransfers[idx].token;
            uint256 amount = outTransfers[idx].amount;

            // Find or add token
            uint256 tIdx = type(uint256).max;
            for (uint256 j = 0; j < tokenCount; j++) {
                if (address(tokens[j]) == address(token)) { tIdx = j; break; }
            }
            if (tIdx == type(uint256).max) {
                tIdx = tokenCount;
                tokens[tokenCount++] = token;
            }

            tokenIdx[i] = tIdx;
            sumBase[tIdx] += amount;
            counts[tIdx]++;
        }
    }

    /// @dev Computes surplus totals per token.
    function _computeSurplusTotals(
        IERC20[] memory tokens,
        uint256[] memory sumBase,
        uint256 feeBps,
        uint256 tokenCount,
        uint256[] memory trimTotals,
        uint256[] memory userTotals
    ) private view {
        for (uint256 t = 0; t < tokenCount; t++) {
            if (address(tokens[t]) == TransferLib.BUY_ETH_ADDRESS) continue;

            uint256 surplus = tokens[t].balanceOf(address(this));
            if (surplus == 0) continue;
            require(sumBase[t] > 0, "no user payouts");

            trimTotals[t] = (surplus * feeBps) / COMMISSION_DENOM;
            userTotals[t] = surplus - trimTotals[t];
        }
    }

    /// @dev Distributes surplus to users and trim receiver.
    function _distributeSurplus(
        TransferLib.Data[] memory outTransfers,
        SettlementTypes.TradeInfo[] memory tradeInfos,
        IERC20[] memory tokens,
        uint256[] memory sumBase,
        uint256[] memory counts,
        uint256[] memory tokenIdx,
        uint256[] memory trimTotals,
        uint256[] memory userTotals,
        SettlementTypes.SurplusFeeInfo calldata surplusInfo,
        uint256[] memory bonuses
    ) private {
        uint256[] memory seen = new uint256[](tokens.length);
        uint256[] memory distUser = new uint256[](tokens.length);
        uint256[] memory distTrim = new uint256[](tokens.length);

        for (uint256 i = 0; i < tradeInfos.length; i++) {
            uint256 payIdx = tradeInfos[i].payoutIndex;
            uint256 tIdx = tokenIdx[i];
            IERC20 token = tokens[tIdx];

            if (address(token) == TransferLib.BUY_ETH_ADDRESS) continue;
            if (userTotals[tIdx] == 0 && trimTotals[tIdx] == 0) continue;

            uint256 base = outTransfers[payIdx].amount;
            seen[tIdx]++;

            uint256 userShare;
            uint256 trimShare;
            if (seen[tIdx] == counts[tIdx]) {
                // Last one gets remainder
                userShare = userTotals[tIdx] - distUser[tIdx];
                trimShare = trimTotals[tIdx] - distTrim[tIdx];
            } else {
                userShare = (userTotals[tIdx] * base) / sumBase[tIdx];
                trimShare = (trimTotals[tIdx] * base) / sumBase[tIdx];
            }

            distUser[tIdx] += userShare;
            distTrim[tIdx] += trimShare;

            if (userShare > 0) {
                bonuses[payIdx] += userShare;
                require(token.transfer(outTransfers[payIdx].account, userShare), "transfer failed");
            }

            if (trimShare > 0) {
                address receiver = surplusInfo.trimReceiver == address(0) ? outTransfers[payIdx].account : surplusInfo.trimReceiver;
                require(token.transfer(receiver, trimShare), "transfer failed");
                emit SurplusFeePaid(address(token), receiver, surplusInfo.feeBps, trimShare, surplusInfo.flag);
            }
        }
    }

    // ============================================================================
    // UTILITIES
    // ============================================================================

    function _requireNotNativeETH(IERC20 token) private pure {
        require(address(token) != TransferLib.BUY_ETH_ADDRESS, "cannot transfer native ETH");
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
                infos[i].sellToken,
                infos[i].buyToken,
                infos[i].sellAmount,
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

    function _finalizeToCArray(SettlementTypes.ToCFromTokenTransfer[] memory src, uint256 len) private pure returns (SettlementTypes.ToCFromTokenTransfer[] memory dst) {
        dst = new SettlementTypes.ToCFromTokenTransfer[](len);
        for (uint256 i = 0; i < len; i++) dst[i] = src[i];
    }

    function _finalizeToBArray(SettlementTypes.ToBFromTokenFeeTransfer[] memory src, uint256 len) private pure returns (SettlementTypes.ToBFromTokenFeeTransfer[] memory dst) {
        dst = new SettlementTypes.ToBFromTokenFeeTransfer[](len);
        for (uint256 i = 0; i < len; i++) dst[i] = src[i];
    }
}
