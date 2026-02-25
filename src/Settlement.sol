// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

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
import "@openzeppelin/contracts/access/Ownable.sol";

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
contract Settlement is Signing, ReentrancyGuard, StorageAccessible, Ownable {
    using OrderLib for bytes;
    using SafeMath for uint256;

    // ============ Constants ============

    /// @dev Quote improvement fee cap: 0.98% of order volume (1e9 precision).
    uint256 private constant QUOTE_IMPROVEMENT_FEE_CAP_PERCENT = 9_800_000;
    uint256 private constant TOKEN_SET_HASH_MULTIPLIER = 0x9e3779b97f4a7c15;

    // ============ Access Control ============

    /// @dev Allowed solvers mapping.
    mapping(address => bool) private solvers;

    // ============ Immutables ============

    address public immutable tokenApproveProxy;

    // ============ State ============

    mapping(bytes => uint256) public filledAmount;

    struct SurplusAccumulator {
        uint256 totalWeight;
        uint256 participantCount;
        uint256 trimTotal;
        uint256 distributedGross;
        uint256 seen;
    }

    // ============ Events ============

    event Trade(
        address indexed owner,
        IERC20 indexed fromTokenAddress,
        IERC20 indexed toTokenAddress,
        uint256 fromTokenAmount,
        uint256 toTokenAmount,
        bytes orderUid
    );

    event Interaction(address indexed target, uint256 value, bytes4 selector);
    event Settlement(address indexed solver, uint256 indexed settleId);
    event OrderInvalidated(address indexed owner, bytes orderUid);

    event SolverAdded(address solver);
    event SolverRemoved(address solver);

    event CommissionFeePaid(
        bytes orderUID,
        address indexed token,
        address indexed referral,
        uint256 feePercent,
        uint256 feeAmount,
        uint256 flag
    );

    event SolverFeePaid(
        bytes orderUID,
        address indexed token,
        address indexed solverAddr,
        uint256 feePercent,
        uint256 feeAmount,
        uint256 flag
    );

    event SurplusFeePaid(
        address indexed token,
        address indexed trimAddress,
        uint256 feePercent,
        uint256 feeAmount,
        uint256 flag
    );

    event SurplusFeeUserPaid(bytes orderUID, address indexed token, address indexed userAddress, uint256 feeAmount);

    // ============ Constructor ============

    constructor(address tokenApproveProxy_) Ownable() {
        require(tokenApproveProxy_ != address(0), "zero proxy");
        tokenApproveProxy = tokenApproveProxy_;
    }

    // ============ Modifiers ============

    modifier onlySolver() {
        require(solvers[msg.sender], "not a solver");
        _;
    }

    modifier onlyInteraction() {
        require(address(this) == msg.sender, "not an interaction");
        _;
    }

    // ============ External Functions ============

    receive() external payable {}

    /// @notice Returns whether an address is an authorized solver.
    function isSolver(address prospectiveSolver) external view returns (bool) {
        return solvers[prospectiveSolver];
    }

    /// @notice Add an address to the set of allowed solvers.
    /// @dev Idempotent.
    function addSolver(address solver) external onlyOwner {
        solvers[solver] = true;
        emit SolverAdded(solver);
    }

    /// @notice Remove an address from the set of allowed solvers.
    /// @dev Idempotent.
    function removeSolver(address solver) external onlyOwner {
        solvers[solver] = false;
        emit SolverRemoved(solver);
    }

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
        require(surplusFeeInfo.feePercent <= 5e8, "invalid surplus fee percent");
        require(surplusFeeInfo.feePercent == 0 || surplusFeeInfo.trimReceiver != address(0), "trimReceiver required");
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

        // Phase 7: Distribute surplus pool (all remaining token balances) to batch participants by execution-weighted contribution.
        uint256[] memory bonuses = _executeSurplusDistribution(result.outTransfers, result.tradeInfos, surplusFeeInfo);

        // Phase 8: Post-settlement interactions (self-calls only, e.g. storage cleanup)
        _executePostInteractions(interactions[2]);

        // Phase 9: Emit trade events
        _emitTradeEvents(result.tradeInfos, result.outTransfers, bonuses);

        emit Settlement(msg.sender, settleId);
    }

    /// @dev Checks if token is in list (up to count).
    function _isInList(IERC20[] memory tokens, uint256 count, IERC20 token) private pure returns (bool) {
        for (uint256 i = 0; i < count; i++) {
            if (address(tokens[i]) == address(token)) return true;
        }
        return false;
    }

    function invalidateOrder(bytes calldata orderUid) external {
        (, address owner,) = orderUid.extractOrderUidParams();
        require(owner == msg.sender, "caller does not own order");
        filledAmount[orderUid] = type(uint256).max;
        emit OrderInvalidated(owner, orderUid);
    }

    /// @dev Clears filledAmount storage for expired orders to reclaim gas refunds.
    /// @notice Only callable via self-call in post-settlement interactions (Phase 9).
    function freeFilledAmountStorage(bytes[] calldata orderUids) external onlyInteraction {
        _freeOrderStorage(filledAmount, orderUids);
    }

    /// @dev Clears preSignature storage for expired orders to reclaim gas refunds.
    /// @notice Same restrictions and safety guarantees as freeFilledAmountStorage.
    function freePreSignatureStorage(bytes[] calldata orderUids) external onlyInteraction {
        _freeOrderStorage(preSignature, orderUids);
    }

    // ============================================================================
    // COMPUTATION LAYER - Pure calculations, no external calls (except filledAmount)
    // ============================================================================

    /// @dev Returns the next power of two >= x. x must be > 0.
    function _nextPowerOfTwo(uint256 x) private pure returns (uint256 p) {
        p = 1;
        while (p < x) {
            p <<= 1;
        }
    }

    /// @dev Inserts token key into an in-memory open-addressing set.
    /// @return inserted True if token was not present and has been inserted.
    function _insertUniqueToken(uint256[] memory tokenSet, uint256 mask, IERC20 token) private pure returns (bool inserted) {
        uint256 key = uint256(uint160(address(token))) + 1;
        uint256 slot = (key * TOKEN_SET_HASH_MULTIPLIER) & mask;
        while (true) {
            uint256 existing = tokenSet[slot];
            if (existing == 0) {
                tokenSet[slot] = key;
                return true;
            }
            if (existing == key) {
                return false;
            }
            slot = (slot + 1) & mask;
        }
    }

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

        uint256 prevToTokenIndex = 0;
        for (uint256 i = 0; i < n; ++i) {
            require(trades[i].toTokenAddressIndex >= prevToTokenIndex, "toTokenAddressIndex must be greater than previous");
            _processSingleTrade(tokens, clearingPrices, trades[i], order, builder, result.tradeInfos, i);
            prevToTokenIndex = trades[i].toTokenAddressIndex;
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
        recoverOrderFromTrade(order, tokens, trade);

        // Step 1: Validate order and compute amounts
        (uint256 fromGross, uint256 fromPrice, uint256 toPrice) = _validateOrder(order.data, clearingPrices, trade);

        // Step 2: Compute all fees via FeeLib
        FeeLib.FromFeeResult memory feeResult =
            FeeLib.validateAndComputeFromFees(order.data.commissionInfos, trade.solverFeeInfo, fromGross);
        uint256 netFromForSwap = fromGross - feeResult.totalFee;
        uint256 toGross = netFromForSwap.mul(fromPrice).ceilDiv(toPrice);
        uint256 totalToFee =
            FeeLib.computeToTokenFees(order.data.commissionInfos, trade.solverFeeInfo, toGross, feeResult.solverIsTo);

        // Step 3: Build fee transfers and emit events
        _buildFromTokenFeeTransfers(order, fromGross, trade.solverFeeInfo, builder, feeResult);
        _buildToTokenFeeTransfers(order, toGross, trade.solverFeeInfo, builder, feeResult.solverIsTo);

        // Step 4: Update state and finalize
        _updateFilledAmount(order.uid, order.data.fromTokenAmount, fromGross);
        _addInTransfer(builder, order.owner, order.data.fromTokenAddress, fromGross - feeResult.tocFee);
        uint256 userPayoutIndex = builder.outCount;
        _addOutTransfer(builder, order.receiver, order.data.toTokenAddress, toGross - totalToFee);
        require(toGross - totalToFee >= order.data.toTokenAmount, "toTokenAmount not respected");

        tradeInfos[tradeIndex] = SettlementTypes.TradeInfo({
            orderUid: order.uid,
            owner: order.owner,
            fromTokenAddress: order.data.fromTokenAddress,
            toTokenAddress: order.data.toTokenAddress,
            fromTokenAmount: fromGross,
            toGross: toGross,
            netFromForSwap: netFromForSwap,
            payoutIndex: userPayoutIndex
        });
    }

    /// @dev Validates order basics and returns computed amounts.
    function _validateOrder(OrderLib.Data memory data, uint256[] calldata clearingPrices, TradeLib.Data calldata trade)
        private
        view
        returns (uint256 fromGross, uint256 fromPrice, uint256 toPrice)
    {
        require(data.validTo >= block.timestamp, "order expired");
        require(data.fromTokenAmount > 0, "zero fromTokenAmount");
        fromPrice = clearingPrices[trade.fromTokenAddressIndex];
        toPrice = clearingPrices[trade.toTokenAddressIndex];
        require(fromPrice > 0 && toPrice > 0, "zero clearing price");
        require(data.fromTokenAmount.mul(fromPrice) >= data.toTokenAmount.mul(toPrice), "limit price not respected");
        if (data.partiallyFillable) {
            require(trade.executedAmount > 0, "zero executedAmount");
            fromGross = trade.executedAmount;
        } else {
            fromGross = data.fromTokenAmount;
        }
    }

    /// @dev Builds fromToken fee transfers and emits events.
    function _buildFromTokenFeeTransfers(
        RecoveredOrder memory order,
        uint256 fromGross,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        SettlementTypes.TransferBuilder memory builder,
        FeeLib.FromFeeResult memory feeResult
    ) private {
        OrderLib.CommissionInfo[] memory infos = order.data.commissionInfos;
        IERC20 token = order.data.fromTokenAddress;

        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.FROM_TOKEN_COMMISSION) == 0 || infos[i].feePercent == 0) continue;
            uint256 fee = FeeLib.calculateFee(fromGross, infos[i].feePercent);
            if (fee == 0) continue;

            emit CommissionFeePaid(
                order.uid, address(token), infos[i].referrerWalletAddress, infos[i].feePercent, fee, infos[i].flag
            );
            if (feeResult.isToB) {
                _addToBFromTransfer(
                    builder, order.uid, token, infos[i].referrerWalletAddress, infos[i].feePercent, fee, infos[i].flag
                );
            } else {
                _addToCTransfer(builder, order.owner, token, infos[i].referrerWalletAddress, fee);
            }
        }

        // Solver fromToken fee
        if (feeResult.solverIsFrom) {
            uint256 fee = FeeLib.calculateFee(fromGross, solverFeeInfo.feePercent);
            if (fee > 0) {
                _emitSolverFee(order.uid, token, solverFeeInfo, fee);
                if ((solverFeeInfo.flag & FeeLib.IS_TO_B) != 0) {
                    _addToBFromTransfer(
                        builder,
                        order.uid,
                        token,
                        solverFeeInfo.solverAddr,
                        solverFeeInfo.feePercent,
                        fee,
                        solverFeeInfo.flag
                    );
                } else {
                    _addToCTransfer(builder, order.owner, token, solverFeeInfo.solverAddr, fee);
                }
            }
        }
    }

    /// @dev Builds toToken fee transfers and emits events.
    function _buildToTokenFeeTransfers(
        RecoveredOrder memory order,
        uint256 toGross,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        SettlementTypes.TransferBuilder memory builder,
        bool solverIsTo
    ) private {
        OrderLib.CommissionInfo[] memory infos = order.data.commissionInfos;
        IERC20 token = order.data.toTokenAddress;

        for (uint256 i = 0; i < infos.length; i++) {
            if ((infos[i].flag & FeeLib.TO_TOKEN_COMMISSION) == 0 || infos[i].feePercent == 0) continue;
            uint256 fee = FeeLib.calculateFee(toGross, infos[i].feePercent);
            if (fee == 0) continue;

            emit CommissionFeePaid(
                order.uid, address(token), infos[i].referrerWalletAddress, infos[i].feePercent, fee, infos[i].flag
            );
            _addOutTransfer(builder, infos[i].referrerWalletAddress, token, fee);
        }

        // Solver toToken fee
        if (solverIsTo) {
            uint256 fee = FeeLib.calculateFee(toGross, solverFeeInfo.feePercent);
            if (fee > 0) {
                _emitSolverFee(order.uid, token, solverFeeInfo, fee);
                _addOutTransfer(builder, solverFeeInfo.solverAddr, token, fee);
            }
        }
    }

    /// @dev Updates filled amount with overflow check.
    function _updateFilledAmount(bytes memory uid, uint256 maxAmount, uint256 fillAmount) private {
        uint256 newFilled = filledAmount[uid].add(fillAmount);
        require(newFilled <= maxAmount, "order filled");
        filledAmount[uid] = newFilled;
    }

    // ============================================================================
    // BUILDER HELPERS - Array construction
    // ============================================================================

    function _initTransferBuilder(uint256 tradeCount) private pure returns (SettlementTypes.TransferBuilder memory b) {
        b.inTransfers = new TransferLib.Data[](tradeCount);
        // - outTransfers per trade: 1 user payout + up to FeeLib.MAX_COMMISSION_ENTRIES toToken commissions + up to 1 toToken solver fee
        // - fromToken fee transfers per trade (ToC/ToB arrays): up to FeeLib.MAX_COMMISSION_ENTRIES referral fees + up to 1 solver fee
        b.outTransfers = new TransferLib.Data[](tradeCount * (1 + FeeLib.MAX_COMMISSION_ENTRIES + 1));
        b.tocFromTransfers =
            new SettlementTypes.ToCFromTokenFeeTransfer[](tradeCount * (FeeLib.MAX_COMMISSION_ENTRIES + 1));
        b.tobFromTransfers =
            new SettlementTypes.ToBFromTokenFeeTransfer[](tradeCount * (FeeLib.MAX_COMMISSION_ENTRIES + 1));
    }

    function _addInTransfer(SettlementTypes.TransferBuilder memory b, address account, IERC20 token, uint256 amount)
        private
        pure
    {
        b.inTransfers[b.inCount++] = TransferLib.Data(account, token, amount);
    }

    function _addOutTransfer(SettlementTypes.TransferBuilder memory b, address account, IERC20 token, uint256 amount)
        private
        pure
    {
        b.outTransfers[b.outCount++] = TransferLib.Data(account, token, amount);
    }

    function _addToCTransfer(
        SettlementTypes.TransferBuilder memory b,
        address owner,
        IERC20 token,
        address recipient,
        uint256 amount
    ) private pure {
        b.tocFromTransfers[b.tocFromCount++] = SettlementTypes.ToCFromTokenFeeTransfer(owner, token, recipient, amount);
    }

    function _addToBFromTransfer(
        SettlementTypes.TransferBuilder memory b,
        bytes memory uid,
        IERC20 token,
        address recipient,
        uint256 feePercent,
        uint256 amount,
        uint256 flag
    ) private pure {
        b.tobFromTransfers[b.tobFromCount++] =
            SettlementTypes.ToBFromTokenFeeTransfer(uid, token, recipient, feePercent, amount, flag);
    }

    // ============================================================================
    // EXECUTION LAYER - Transfers, interactions, and surplus execution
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
            TransferLib.safeTransfer(t.token, t.recipient, t.amount);
        }
    }

    /// @dev Executes payout transfers.
    function _executePayouts(TransferLib.Data[] memory transfers) private {
        for (uint256 i = 0; i < transfers.length; i++) {
            TransferLib.Data memory t = transfers[i];
            if (t.amount == 0) continue;
            TransferLib.safeTransfer(t.token, t.account, t.amount);
        }
    }

    /// @dev Distributes all remaining token balances as a surplus pool.
    /// Participants for each token are all executed trades that involve the token
    /// on either side (from/to), weighted by executed amount in that token.
    function _executeSurplusDistribution(
        TransferLib.Data[] memory outTransfers,
        SettlementTypes.TradeInfo[] memory tradeInfos,
        SettlementTypes.SurplusFeeInfo calldata surplusInfo
    ) private returns (uint256[] memory bonuses) {
        bonuses = new uint256[](outTransfers.length);
        uint256 n = tradeInfos.length;
        if (outTransfers.length == 0 || n == 0) return bonuses;

        // Collect unique settlement tokens participating in this batch.
        // Use an in-memory open-addressing set for near O(1) membership checks.
        IERC20[] memory poolTokens = new IERC20[](n * 2);
        uint256 setCapacity = _nextPowerOfTwo(n * 4);
        uint256[] memory tokenSet = new uint256[](setCapacity);
        uint256 setMask = setCapacity - 1;
        uint256 tokenCount = 0;

        // First pass: add toTokens via contiguous dedup (tradeInfos is grouped by toToken index).
        IERC20 lastToToken = tradeInfos[0].toTokenAddress;
        _insertUniqueToken(tokenSet, setMask, lastToToken);
        poolTokens[tokenCount++] = lastToToken;
        for (uint256 i = 1; i < n; i++) {
            IERC20 toToken = tradeInfos[i].toTokenAddress;
            if (address(toToken) == address(lastToToken)) continue;
            _insertUniqueToken(tokenSet, setMask, toToken);
            poolTokens[tokenCount++] = toToken;
            lastToToken = toToken;
        }

        // Second pass: add fromTokens not yet seen (near O(1) hash-set membership).
        for (uint256 i = 0; i < n; i++) {
            IERC20 fromToken = tradeInfos[i].fromTokenAddress;
            if (_insertUniqueToken(tokenSet, setMask, fromToken)) {
                poolTokens[tokenCount++] = fromToken;
            }
        }

        for (uint256 t = 0; t < tokenCount; t++) {
            _executeSingleTokenSurplusDistribution(poolTokens[t], outTransfers, tradeInfos, surplusInfo, bonuses, n);
        }
    }

    function _executeSingleTokenSurplusDistribution(
        IERC20 token,
        TransferLib.Data[] memory outTransfers,
        SettlementTypes.TradeInfo[] memory tradeInfos,
        SettlementTypes.SurplusFeeInfo calldata surplusInfo,
        uint256[] memory bonuses,
        uint256 n
    ) private {
        // Pool is the token's current on-contract balance after mandatory payouts.
        uint256 pool = address(token) == TransferLib.BUY_ETH_ADDRESS ? address(this).balance : token.balanceOf(address(this));
        if (pool == 0) return;

        // First pass: collect participant weights.
        // from-side weight uses fromTokenAmount; to-side weight uses toGross.
        SurplusAccumulator memory acc;
        for (uint256 i = 0; i < n; i++) {
            if (address(tradeInfos[i].fromTokenAddress) == address(token)) {
                uint256 fromWeight = tradeInfos[i].fromTokenAmount;
                if (fromWeight > 0) {
                    acc.totalWeight += fromWeight;
                    acc.participantCount++;
                }
            }

            if (address(tradeInfos[i].toTokenAddress) == address(token)) {
                uint256 toWeight = tradeInfos[i].toGross;
                if (toWeight > 0) {
                    acc.totalWeight += toWeight;
                    acc.participantCount++;
                }
            }
        }
        if (acc.totalWeight == 0 || acc.participantCount == 0) return;

        // Second pass: allocate gross pool pro-rata by weight, then apply
        // per-participant trim cap:
        // fee_i = min(grossShare_i * feePercent, weight_i * capPercent)
        // Last participant absorbs rounding dust for gross share conservation.
        for (uint256 i = 0; i < n; i++) {
            if (address(tradeInfos[i].fromTokenAddress) == address(token)) {
                uint256 fromWeight = tradeInfos[i].fromTokenAmount;
                if (fromWeight > 0) {
                    acc.seen++;
                    uint256 grossShare =
                        (acc.seen == acc.participantCount)
                            ? (pool - acc.distributedGross)
                            : (pool * fromWeight) / acc.totalWeight;
                    if (grossShare > 0) {
                        acc.distributedGross += grossShare;
                        // from-side per-order cap base is executed fromTokenAmount.
                        (uint256 netShare, uint256 fee) =
                            _computeNetShareWithOrderCap(grossShare, fromWeight, surplusInfo.feePercent);
                        acc.trimTotal += fee;
                        if (netShare > 0) {
                            TransferLib.safeTransfer(token, tradeInfos[i].owner, netShare);
                            emit SurplusFeeUserPaid(tradeInfos[i].orderUid, address(token), tradeInfos[i].owner, netShare);
                        }
                    }
                }
            }

            if (address(tradeInfos[i].toTokenAddress) == address(token)) {
                uint256 toWeight = tradeInfos[i].toGross;
                if (toWeight > 0) {
                    acc.seen++;
                    uint256 grossShare =
                        (acc.seen == acc.participantCount)
                            ? (pool - acc.distributedGross)
                            : (pool * toWeight) / acc.totalWeight;
                    if (grossShare > 0) {
                        acc.distributedGross += grossShare;
                        // to-side per-order cap base is toGross.
                        (uint256 netShare, uint256 fee) =
                            _computeNetShareWithOrderCap(grossShare, toWeight, surplusInfo.feePercent);
                        acc.trimTotal += fee;
                        uint256 idx = tradeInfos[i].payoutIndex;
                        address recipient = outTransfers[idx].account;
                        bonuses[idx] += netShare;
                        if (netShare > 0) {
                            TransferLib.safeTransfer(token, recipient, netShare);
                            emit SurplusFeeUserPaid(tradeInfos[i].orderUid, address(token), recipient, netShare);
                        }
                    }
                }
            }
        }

        if (acc.trimTotal > 0) {
            TransferLib.safeTransfer(token, surplusInfo.trimReceiver, acc.trimTotal);
            emit SurplusFeePaid(
                address(token), surplusInfo.trimReceiver, surplusInfo.feePercent, acc.trimTotal, surplusInfo.flag
            );
        }
    }

    /// @dev Executes pre-swap and mid-swap interaction calls.
    function _executeInteractions(InteractionLib.Data[] calldata interactions) private {
        for (uint256 i = 0; i < interactions.length; ++i) {
            InteractionLib.Data calldata ix = interactions[i];
            require(ix.target != address(this), "forbidden self-call");
            require(ix.target != tokenApproveProxy, "forbidden interaction");
            InteractionLib.execute(ix);
            emit Interaction(ix.target, ix.value, InteractionLib.selector(ix));
        }
    }

    /// @dev Post-settlement interactions are restricted to self-calls only.
    /// @notice Used exclusively for storage cleanup.
    function _executePostInteractions(InteractionLib.Data[] calldata interactions) private {
        for (uint256 i = 0; i < interactions.length; ++i) {
            InteractionLib.Data calldata ix = interactions[i];
            require(ix.target == address(this), "post-interaction must target self");
            InteractionLib.execute(ix);
            emit Interaction(ix.target, ix.value, InteractionLib.selector(ix));
        }
    }

    // ============================================================================
    // UTILITIES
    // ============================================================================

    function _requireNotNativeETH(IERC20 token) private pure {
        require(address(token) != TransferLib.BUY_ETH_ADDRESS, "cannot transfer native ETH");
    }

    function _computeNetShareWithOrderCap(uint256 grossShare, uint256 orderCapBaseAmount, uint256 feePercent)
        private
        pure
        returns (uint256 netShare, uint256 fee)
    {
        // Per-order cap:
        // orderCap = orderCapBaseAmount * QUOTE_IMPROVEMENT_FEE_CAP_PERCENT / COMMISSION_DENOM
        // from-side: orderCapBaseAmount = fromTokenAmount
        // to-side: orderCapBaseAmount = toGross
        fee = (grossShare * feePercent) / FeeLib.COMMISSION_DENOM;
        uint256 cap = (orderCapBaseAmount * QUOTE_IMPROVEMENT_FEE_CAP_PERCENT) / FeeLib.COMMISSION_DENOM;
        if (fee > cap) fee = cap;
        netShare = grossShare - fee;
    }

    function _emitSolverFee(bytes memory uid, IERC20 token, TradeLib.SolverFeeInfo calldata info, uint256 amount)
        private
    {
        emit SolverFeePaid(uid, address(token), info.solverAddr, info.feePercent, amount, info.flag);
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
                infos[i].fromTokenAmount,
                outTransfers[idx].amount + bonuses[idx],
                infos[i].orderUid
            );
        }
    }

    function _freeOrderStorage(mapping(bytes => uint256) storage store, bytes[] calldata uids) private {
        for (uint256 i = 0; i < uids.length; ++i) {
            (,, uint32 validTo) = uids[i].extractOrderUidParams();
            require(validTo < block.timestamp, "order still valid");
            store[uids[i]] = 0;
        }
    }

    // ============================================================================
    // ARRAY FINALIZATION
    // ============================================================================

    function _finalizeArray(TransferLib.Data[] memory src, uint256 len)
        private
        pure
        returns (TransferLib.Data[] memory dst)
    {
        assembly {
            dst := src
            mstore(dst, len)
        }
    }

    function _finalizeToCArray(SettlementTypes.ToCFromTokenFeeTransfer[] memory src, uint256 len)
        private
        pure
        returns (SettlementTypes.ToCFromTokenFeeTransfer[] memory dst)
    {
        assembly {
            dst := src
            mstore(dst, len)
        }
    }

    function _finalizeToBArray(SettlementTypes.ToBFromTokenFeeTransfer[] memory src, uint256 len)
        private
        pure
        returns (SettlementTypes.ToBFromTokenFeeTransfer[] memory dst)
    {
        assembly {
            dst := src
            mstore(dst, len)
        }
    }
}
