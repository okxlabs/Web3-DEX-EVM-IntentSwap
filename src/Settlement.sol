// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;

import "./interfaces/Authentication.sol";
import "./interfaces/IERC20.sol";
import "./libraries/InteractionLib.sol";
import "./libraries/OrderLib.sol";
import "./libraries/TradeLib.sol";
import "./libraries/TransferLib.sol";
import "./libraries/SafeCast.sol";
import "./libraries/SafeMath.sol";
import "./mixins/Signing.sol";
import "./mixins/ReentrancyGuard.sol";
import "./mixins/StorageAccessible.sol";

interface ITokenApproveProxy {
    function claimTokens(address token, address who, address dest, uint256 amount) external;
}

/// @title Settlement Contract
contract Settlement is Signing, ReentrancyGuard, StorageAccessible {
    using OrderLib for bytes;
    using SafeCast for int256;
    using SafeCast for uint256;
    using SafeMath for uint256;

    /// @dev The authenticator is used to determine who can call the settle function.
    /// That is, only authorized solvers have the ability to invoke settlements.
    /// Any valid authenticator implements an isSolver method called by the onlySolver
    /// modifier below.
    Authentication public immutable authenticator;

    /// @dev TokenApproveProxy address that must not be callable via interactions.
    /// This prevents solvers from using `interactions` to move user-approved funds.
    address public immutable tokenApproveProxy;

    /// @dev Map each user order by UID to the amount that has been filled so
    /// far. If this amount is larger than or equal to the amount traded in the
    /// order (amount sold for sell orders, amount bought for buy orders) then
    /// the order cannot be traded anymore. If the order is fill or kill, then
    /// this value is only used to determine whether the order has already been
    /// executed.
    mapping(bytes => uint256) public filledAmount;

    uint256 private constant COMMISSION_DENOM = 1e9;
    uint256 private constant COMMISSION_MAX_TOTAL_BPS = 30_000_000; // 3% in 1e9 precision
    // CommissionInfo.flag bit layout (shared with offchain components):
    // - FROM_TOKEN_COMMISSION: indicates fromToken commission (sell-side fee base).
    // - TO_TOKEN_COMMISSION: indicates toToken commission (buy-side fee base).
    // - IS_TO_B: indicates ToB fund-flow (fees are first pulled to settlement then distributed).
    //
    // The following label bits are NOT processed onchain. They are reserved for offchain parsing
    // and analytics (e.g. OKX/parent/child referral semantics).
    // - LABEL_OKX / LABEL_PARENT / LABEL_CHILD
    //
    // Full mask (for reference):
    // FLAG = FROM_TOKEN_COMMISSION | TO_TOKEN_COMMISSION | IS_TO_B | LABEL_OKX | LABEL_PARENT | LABEL_CHILD
    uint256 private constant FROM_TOKEN_COMMISSION = 1 << 255;
    uint256 private constant TO_TOKEN_COMMISSION = 1 << 254;
    uint256 private constant IS_TO_B = 1 << 253;
    uint256 private constant LABEL_OKX = 1 << 248;
    uint256 private constant LABEL_PARENT = 1 << 247;
    uint256 private constant LABEL_CHILD = 1 << 246;

    /// @dev ToC fromToken direct transfer (user pays referral/solver directly).
    /// Minimal data required for executing `TokenApproveProxy.claimTokens`.
    struct ToCFromTokenTransfer {
        address owner;
        IERC20 token;
        address recipient; // referral/solver address
        uint256 amount;
    }

    /// @dev Pre-swap ToB fromToken fee transfer paid from Settlement balance.
    /// Executed after pulls (USER -> Settlement) and before swap interactions, so swap
    /// cannot spend fromToken that must be paid as fees.
    struct ToBFromTokenFeeTransfer {
        bytes orderUid;
        IERC20 token;
        address recipient;
        uint256 feeBps;
        uint256 amount;
        uint256 flag;
    }

    struct SurplusFeeInfo {
        uint256 feeBps; // surplus fee share to surplus Receiver, if 0, then default 100% to order's receiver; if 100%, then 100% to surplus fee Receiver
        address trimReceiver; // Surplus fee receiver. If address(0), use the order receiver.
        uint256 flag; // Reserved for future use.
    }

    /// @dev Event emitted for each executed trade.
    event Trade(
        address indexed owner,
        IERC20 indexed fromTokenAddress,
        IERC20 indexed toTokenAddress,
        uint256 fromAmount,
        uint256 toAmount,
        bytes orderUid
    );

    /// @dev Event emitted for each executed interaction.
    ///
    /// For gas efficiency, only the interaction calldata selector (first 4
    /// bytes) is included in the event. For interactions without calldata or
    /// whose calldata is shorter than 4 bytes, the selector will be `0`.
    event Interaction(address indexed target, uint256 value, bytes4 selector);

    /// @dev Event emitted when a settlement completes.
    /// @notice `settleId` is an offchain/business identifier used to correlate this settlement tx
    /// with an auction/batch/solution in backend systems.
    event Settlement(address indexed solver, uint256 indexed settleId);

    /// @dev Event emitted when an order is invalidated.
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
        uint256 feeBps,
        uint256 feeAmount
    );

    constructor(Authentication authenticator_, address tokenApproveProxy_) {
        authenticator = authenticator_;
        tokenApproveProxy = tokenApproveProxy_;
    }

    // solhint-disable-next-line no-empty-blocks
    receive() external payable {
        // NOTE: Include an empty receive function so that the settlement
        // contract can receive Ether from contract interactions.
    }

    /// @dev This modifier is called by settle function to block any non-listed
    /// senders from settling batches.
    modifier onlySolver() {
        require(authenticator.isSolver(msg.sender), "not a solver");
        _;
    }

    /// @dev Modifier to ensure that an external function is only callable as a
    /// settlement interaction.
    modifier onlyInteraction() {
        require(address(this) == msg.sender, "not an interaction");
        _;
    }

    /// @dev Settle the specified orders at a clearing price. Note that it is
    /// the responsibility of the caller to ensure that all protocol invariants
    /// are upheld for the input settlement, otherwise this call will revert.
    /// Namely:
    /// - All orders are valid and signed
    /// - Accounts have sufficient balance and approval.
    /// - Settlement contract has sufficient balance to execute trades. Note
    ///   this implies that the accumulated fees held in the contract can also
    ///   be used for settlement. This is OK since:
    ///   - Solvers need to be authorized
    ///   - Misbehaving solvers will be slashed for abusing accumulated fees for
    ///     settlement
    ///   - Critically, user orders are entirely protected
    ///
    /// @param tokens An array of ERC20 tokens to be traded in the settlement.
    /// Trades encode tokens as indices into this array.
    /// @param clearingPrices An array of clearing prices where the `i`-th price
    /// is for the `i`-th token in the [`tokens`] array.
    /// @param trades Trades for signed orders.
    /// @param interactions Smart contract interactions split into three
    /// separate lists to be run before the settlement, during the settlement
    /// and after the settlement respectively.
    function settle(
        IERC20[] calldata tokens,
        uint256[] calldata clearingPrices,
        TradeLib.Data[] calldata trades,
        InteractionLib.Data[][3] calldata interactions,
        SurplusFeeInfo calldata surplusFeeInfo,
        uint256 settleId
    ) external nonReentrant onlySolver {
        _validateSurplusFeeInfo(surplusFeeInfo);
        executeInteractions(interactions[0]);

        // 资金流/金额口径说明：
        //
        // 1) computeTradeExecution 的口径：
        // - executedFromAmountGross：用户本笔 trade 的 gross spend（包含 fromToken 侧的 referral/solver fee 的计费基数）
        // - executedToAmountGross：用净卖出量 netFromAmountForSwap 推导出的“基准买入量”（清算价推导），还未扣 toToken fee、未加 surplus
        // - fromToken fee 不会改变 gross spend，只会减少用于换汇计算的 netSellForSwap
        //
        // 2) settle() 里资金动作分层：
        // - ToC fromToken fee：用户直付（USER -> referral/solver），通过 TokenApproveProxy.claimTokens 执行
        // - inTransfers：用户拉款到 Settlement（USER -> Settlement），金额为 gross spend 扣掉 ToC fromToken 直付后的 net
        // - ToB fromToken fee：由 Settlement 在 swap 前支付（Settlement -> referral/solver），确保 swap 不会把 sellToken 花光导致付费失败
        // - outTransfers：swap 后由 Settlement 余额支付（Settlement -> account），包含：
        //   (a) 用户 buyToken 净收款（已扣 toToken fee）
        //   (b) toToken referral/solver fee（ToC/ToB 都一样走 Settlement 支付）

        // computeTradeExecutions 返回 settle 主流程所需的所有数据：
        //
        // - tocFromTokenTransfers：ToC fromToken 直付列表（USER -> referral/solver），在 settle() 里先执行
        // - inTransfers：拉款列表（USER -> Settlement），金额为扣掉 ToC fromToken 直付后的 net
        // - tobFromTokenFeeTransfers：ToB fromToken 费用列表（Settlement -> referral/solver），在 swap 前执行
        // - outTransfers：swap 后付款列表（Settlement -> account），包含用户净买入款 + toToken 侧费用
        //
        // - tradeFromAmounts：每笔 trade 的 gross from amount（用于 Trade 事件）
        // - tradePayoutIndices：每笔 trade 在 outTransfers 中对应用户 payout 的索引，用于：
        //   (a) emit Trade（用户最终收到 = outTransfer.amount + surplusBonus）
        //   (b) _applySurplus 定位到正确的用户 payout
        (
            TransferLib.Data[] memory inTransfers,
            ToCFromTokenTransfer[] memory tocFromTokenTransfers,
            ToBFromTokenFeeTransfer[] memory tobFromTokenFeeTransfers,
            TransferLib.Data[] memory outTransfers,
            bytes[] memory tradeOrderUids, // 每笔 trade 对应的 order UID（bytes），用于事件与存储追踪（filledAmount 等）。
            IERC20[] memory tradeFromTokenAddresses, // Each trade's fromToken (used by Trade event).
            IERC20[] memory tradeToTokenAddresses, // Each trade's toToken (used by Trade event).
            uint256[] memory tradeFromAmounts,
            uint256[] memory tradePayoutIndices,
            address[] memory tradeOwners // 每笔 trade 恢复出来的订单 owner，用于 Trade 事件。
        ) = computeTradeExecutions(tokens, clearingPrices, trades);
        
        _pullFromTokenTransfers(tocFromTokenTransfers, inTransfers);

        _payToBFromTokenFees(tobFromTokenFeeTransfers);

        executeInteractions(interactions[1]);

        _payoutOutTransfers(outTransfers);

        executeInteractions(interactions[2]);

        uint256[] memory surplusBonusPerOutTransfer = _applySurplus(outTransfers, tradeOrderUids, tradePayoutIndices, surplusFeeInfo); //计算和转账拆分

        for (uint256 i = 0; i < tradeOrderUids.length; i++) {
            uint256 payoutIndex = tradePayoutIndices[i];
            emit Trade(
                tradeOwners[i],
                tradeFromTokenAddresses[i],
                tradeToTokenAddresses[i],
                tradeFromAmounts[i],
                outTransfers[payoutIndex].amount + surplusBonusPerOutTransfer[payoutIndex],
                tradeOrderUids[i]
            );
        }

        emit Settlement(msg.sender, settleId);
    }

    /// @dev Handles fromToken-side fund movement:
    /// 1) ToC fromToken direct payments: USER -> referral/solver
    /// 2) Main pulls: USER -> Settlement (net after ToC fromToken fees)
    function _pullFromTokenTransfers(
        ToCFromTokenTransfer[] memory tocFromTokenTransfers,
        TransferLib.Data[] memory inTransfers
    ) private {
        ITokenApproveProxy approveProxy = ITokenApproveProxy(tokenApproveProxy);
        // 1) ToC fromToken direct payments: USER -> referral/solver
        for (uint256 i = 0; i < tocFromTokenTransfers.length; i++) {
            ToCFromTokenTransfer memory t = tocFromTokenTransfers[i];
            if (t.amount == 0) continue;
            require(address(t.token) != TransferLib.BUY_ETH_ADDRESS, "cannot transfer native ETH");
            approveProxy.claimTokens(address(t.token), t.owner, t.recipient, t.amount);
        }

        // 2) Main pulls: USER -> Settlement (net after ToC fromToken fees)
        for (uint256 i = 0; i < inTransfers.length; i++) {
            TransferLib.Data memory t = inTransfers[i];
            if (t.amount == 0) continue;
            require(address(t.token) != TransferLib.BUY_ETH_ADDRESS, "cannot transfer native ETH");
            approveProxy.claimTokens(address(t.token), t.account, address(this), t.amount);
        }
    }

    /// @dev Pays ToB fromToken commission/solver fees from Settlement balance pre-swap.
    function _payToBFromTokenFees(ToBFromTokenFeeTransfer[] memory transfers) private {
        for (uint256 i = 0; i < transfers.length; i++) {
            ToBFromTokenFeeTransfer memory t = transfers[i];
            if (t.amount == 0) continue;
            require(address(t.token) != TransferLib.BUY_ETH_ADDRESS, "cannot transfer native ETH");
            require(t.token.transfer(t.recipient, t.amount), "transfer failed");
        }
    }

    function _applySurplus(
        TransferLib.Data[] memory outTransfers,
        bytes[] memory tradeOrderUids,
        uint256[] memory tradePayoutIndices,
        SurplusFeeInfo calldata info
    ) private returns (uint256[] memory bonusPerOutTransfer) {
        bonusPerOutTransfer = new uint256[](outTransfers.length);
        if (outTransfers.length == 0) return bonusPerOutTransfer;

        // Phase 1: Collect unique buy tokens from user payout transfers, while also aggregating per-token stats.
        IERC20[] memory tokens = new IERC20[](tradePayoutIndices.length);
        uint256[] memory sumUserBaseByToken = new uint256[](tradePayoutIndices.length);
        uint256[] memory payoutCountByToken = new uint256[](tradePayoutIndices.length);
        uint256[] memory tokenIndexByPayoutPos = new uint256[](tradePayoutIndices.length);
        uint256 tokenCount = 0;

        for (uint256 i = 0; i < tradePayoutIndices.length; i++) {
            uint256 payoutIndex = tradePayoutIndices[i];
            IERC20 token = outTransfers[payoutIndex].token;
            uint256 base = outTransfers[payoutIndex].amount;

            uint256 tokenIndex = type(uint256).max;
            // Still O(n^2) on tokenCount (which is typically small), but avoids repeated full scans later.
            for (uint256 j = 0; j < tokenCount; j++) {
                if (address(tokens[j]) == address(token)) {
                    tokenIndex = j;
                    break;
                }
            }
            if (tokenIndex == type(uint256).max) {
                tokenIndex = tokenCount;
                tokens[tokenCount++] = token;
            }

            tokenIndexByPayoutPos[i] = tokenIndex;
            sumUserBaseByToken[tokenIndex] += base;
            payoutCountByToken[tokenIndex] += 1;
        }

        // Phase 2/3: First compute trim/receiver totals per token, then distribute shares over payouts
        // (last-one eats dust) and execute transfers.
        uint256[] memory seenByToken = new uint256[](tokenCount);
        uint256[] memory distributedUserByToken = new uint256[](tokenCount);
        uint256[] memory distributedTrimByToken = new uint256[](tokenCount);
        uint256[] memory trimTotalByToken = new uint256[](tokenCount);
        uint256[] memory receiverTotalByToken = new uint256[](tokenCount);

        // Phase 2: compute totals per token once (before executing any transfers).
        for (uint256 t = 0; t < tokenCount; t++) {
            IERC20 token = tokens[t];
            if (address(token) == TransferLib.BUY_ETH_ADDRESS) continue;

            // At this point (after payout + interactions[2]), any remaining balance of the buyToken
            // is treated as surplus to be distributed.
            uint256 surplus = token.balanceOf(address(this));
            if (surplus == 0) continue;

            require(sumUserBaseByToken[t] > 0, "no user payouts");

            uint256 trimTotal = (surplus * info.feeBps) / COMMISSION_DENOM;
            trimTotalByToken[t] = trimTotal;
            receiverTotalByToken[t] = surplus - trimTotal;
        }

        for (uint256 i = 0; i < tradePayoutIndices.length; i++) {
            uint256 payoutIndex = tradePayoutIndices[i];
            uint256 tokenIndex = tokenIndexByPayoutPos[i];
            IERC20 token = tokens[tokenIndex];

            if (address(token) == TransferLib.BUY_ETH_ADDRESS) continue;

            uint256 receiverTotal = receiverTotalByToken[tokenIndex];
            uint256 trimTotal = trimTotalByToken[tokenIndex];
            if (receiverTotal == 0 && trimTotal == 0) continue;

            TransferLib.Data memory p = outTransfers[payoutIndex];
            uint256 base = p.amount;
            uint256 sumUserBase = sumUserBaseByToken[tokenIndex];

            seenByToken[tokenIndex] += 1;
            uint256 seen = seenByToken[tokenIndex];
            uint256 totalForToken = payoutCountByToken[tokenIndex];

            uint256 userExtra = (receiverTotal * base) / sumUserBase;
            uint256 trimShare = (trimTotal * base) / sumUserBase;

            // Last payout for this token gets the remainder/dust.
            if (seen == totalForToken) {
                userExtra = receiverTotal - distributedUserByToken[tokenIndex];
                trimShare = trimTotal - distributedTrimByToken[tokenIndex];
            }

            distributedUserByToken[tokenIndex] += userExtra;
            distributedTrimByToken[tokenIndex] += trimShare;

            if (userExtra > 0) {
                bonusPerOutTransfer[payoutIndex] += userExtra;
                require(token.transfer(p.account, userExtra), "transfer failed");
                emit SurplusFeeUserPaid(
                    tradeOrderUids[i],
                    address(token),
                    p.account,
                    info.feeBps,
                    userExtra
                );
            }

            if (trimShare > 0) {
                address trimReceiver = info.trimReceiver == address(0)
                    ? p.account
                    : info.trimReceiver;
                require(token.transfer(trimReceiver, trimShare), "transfer failed");
                emit SurplusFeePaid(
                    address(token),
                    trimReceiver,
                    info.feeBps,
                    trimShare,
                    info.flag
                );
            }
        }
    }

    function _payoutOutTransfers(TransferLib.Data[] memory outTransfers) private {
        for (uint256 i = 0; i < outTransfers.length; i++) {
            TransferLib.Data memory t = outTransfers[i];
            if (t.amount == 0) continue;
            require(
                address(t.token) != TransferLib.BUY_ETH_ADDRESS,
                "cannot transfer native ETH"
            );
            // OutTransfers are strictly Settlement -> account.
            require(t.token.transfer(t.account, t.amount), "transfer failed");
        }
    }

    function _validateCommissionInfos(
        OrderLib.CommissionInfo[] memory infos
    ) private pure returns (bool isFromTokenCommission, bool isToB) {
        require(infos.length <= 3, "too many commission infos");
        uint256 totalBps = 0;
        bool seenFrom = false;
        bool seenTo = false;
        bool seenToB = false;
        bool seenToC = false;

        for (uint256 i = 0; i < infos.length; i++) {
            OrderLib.CommissionInfo memory info = infos[i];
            totalBps += info.feeBps;

            bool isFrom = (info.flag & FROM_TOKEN_COMMISSION) != 0;
            bool isTo = (info.flag & TO_TOKEN_COMMISSION) != 0;
            require(!(isFrom && isTo), "invalid commission direction");
            // Strict rule (recommended for explicit CommissionInfo[] encoding):
            // each entry must explicitly specify exactly one direction bit.
            require(isFrom || isTo, "missing commission direction");
            if (isFrom) seenFrom = true;
            if (isTo) seenTo = true;

            if ((info.flag & IS_TO_B) != 0) {
                seenToB = true;
            } else {
                seenToC = true;
            }
        }

        require(totalBps <= COMMISSION_MAX_TOTAL_BPS, "commission bps too high");
        // Require all commission infos to share the same direction.
        require(!(seenFrom && seenTo), "mixed commission directions");
        // Require all commission infos to share the same isToB bit.
        require(!(seenToB && seenToC), "mixed isToB flags");

        // Derived results (safe after the consistency checks above).
        isFromTokenCommission = seenFrom;
        isToB = seenToB;
    }

    function _validateSurplusFeeInfo(
        SurplusFeeInfo calldata info
    ) private pure {
        // Hard cap 50% to the trimReceiver.
        require(info.feeBps <= 5e8, "invalid surplus fee bps");
    }

    /// @dev Invalidate onchain an order that has been signed offline.
    ///
    /// @param orderUid The unique identifier of the order that is to be made
    /// invalid after calling this function. The user that created the order
    /// must be the sender of this message. See [`extractOrderUidParams`]
    /// for details on orderUid.
    function invalidateOrder(bytes calldata orderUid) external {
        (, address owner, ) = orderUid.extractOrderUidParams();
        // NOTE: Only the order owner (user) can invalidate their order.
        require(owner == msg.sender, "caller does not own order");
        filledAmount[orderUid] = type(uint256).max;
        emit OrderInvalidated(owner, orderUid);
    }

    /// @dev Free storage from the filled amounts of **expired** orders to claim
    /// a gas refund. This method can only be called as an interaction.
    ///
    /// @param orderUids The unique identifiers of the expired order to free
    /// storage for.
    function freeFilledAmountStorage(
        bytes[] calldata orderUids
    ) external onlyInteraction {
        freeOrderStorage(filledAmount, orderUids);
    }

    /// @dev Free storage from the pre signatures of **expired** orders to claim
    /// a gas refund. This method can only be called as an interaction.
    ///
    /// @param orderUids The unique identifiers of the expired order to free
    /// storage for.
    function freePreSignatureStorage(
        bytes[] calldata orderUids
    ) external onlyInteraction {
        freeOrderStorage(preSignature, orderUids);
    }

    /// @param tokens An array of ERC20 tokens to be traded in the settlement.
    /// @param clearingPrices An array of token clearing prices.
    /// @param trades Trades for signed orders.
    /// @return inTransfers USER -> Settlement pulls (net after ToC fromToken fees).
    /// @return tocFromTokenTransfers ToC fromToken direct payments (USER -> referral/solver).
    /// @return tobFromTokenFeeTransfers ToB fromToken fees paid pre-swap (Settlement -> referral/solver).
    /// @return outTransfers Post-swap payments from Settlement balance (user payouts + toToken fees).
    /// @return tradeOrderUids Order UIDs in trade order.
    /// @return tradeFromTokenAddresses From token per trade.
    /// @return tradeToTokenAddresses To token per trade.
    /// @return tradeFromAmounts Gross from amount per trade.
    /// @return tradePayoutIndices Index into outTransfers for the user payout transfer per trade.
    /// @return tradeOwners Order owner per trade.
    function computeTradeExecutions(
        IERC20[] calldata tokens,
        uint256[] calldata clearingPrices,
        TradeLib.Data[] calldata trades
    )
        internal
        returns (
            TransferLib.Data[] memory inTransfers,
            ToCFromTokenTransfer[] memory tocFromTokenTransfers,
            ToBFromTokenFeeTransfer[] memory tobFromTokenFeeTransfers,
            TransferLib.Data[] memory outTransfers,
            bytes[] memory tradeOrderUids,
            IERC20[] memory tradeFromTokenAddresses,
            IERC20[] memory tradeToTokenAddresses,
            uint256[] memory tradeFromAmounts,
            uint256[] memory tradePayoutIndices,
            address[] memory tradeOwners
        )
    {
        // NOTE:
        // - `computeTradeExecution` 先产出每笔 trade 的 gross:
        //   - inTransfer.amount = executedFromAmountGross（用户总支出，作为 fromToken fee 的计费基数）
        //   - outTransfer.amount = executedToAmountGross（由 netFromAmountForSwap 按清算价推导）
        // - `computeTradeExecutions` 随后会把 inTransfer.amount 改写为“USER -> Settlement 的净拉款”
        //   （扣掉 ToC fromToken 的用户直付部分），所以最终返回的 inTransfers 是 net，而不是 gross。
        RecoveredOrder memory recoveredOrder = allocateRecoveredOrder();

        // Max per trade:
        // - inTransfers: 1 main pull (USER -> Settlement)
        // - outTransfers:
        //   - 1 user payout
        //   - up to 3 toToken referral payouts + 1 toToken solver payout
        //   => max 5 per trade
        TransferLib.Data[] memory tmpIn = new TransferLib.Data[](trades.length);
        TransferLib.Data[] memory tmpOut = new TransferLib.Data[](trades.length * 5); // 临时拼装 outTransfers 的大数组缓冲区，避免动态 push 的复杂度/stack-too-deep
        uint256 inCount = 0;
        uint256 outCount = 0;

        // Max per trade: up to 3 referral + 1 solver.
        ToCFromTokenTransfer[] memory tmpToC = new ToCFromTokenTransfer[](trades.length * 4);
        uint256 tocCount = 0;

        // Max per trade: up to 3 referral + 1 solver (ToB fromToken pre-swap fees).
        ToBFromTokenFeeTransfer[] memory tmpToBFrom = new ToBFromTokenFeeTransfer[](trades.length * 4);
        uint256 tobFromCount = 0;

        tradeOrderUids = new bytes[](trades.length);
        tradeFromTokenAddresses = new IERC20[](trades.length);
        tradeToTokenAddresses = new IERC20[](trades.length);
        tradeFromAmounts = new uint256[](trades.length);
        tradePayoutIndices = new uint256[](trades.length);
        tradeOwners = new address[](trades.length);

        for (uint256 i; i < trades.length; ++i) {
            TradeLib.Data calldata trade = trades[i];

            recoverOrderFromTrade(recoveredOrder, tokens, trade);
            TransferLib.Data memory inTransfer;
            TransferLib.Data memory outTransfer;
            computeTradeExecution(
                recoveredOrder,
                clearingPrices[trade.fromTokenIndex],
                clearingPrices[trade.toTokenIndex],
                trade.executedAmount,
                trade.solverFeeInfo,
                inTransfer,
                outTransfer
            );

            uint256 executedFromAmountGross = inTransfer.amount; // English comments: align with from/to naming.
            // This inTransfer equals the trade gross fromAmount (user spend), but is not necessarily the final amount pulled into Settlement.
            uint256 executedToAmountGross = outTransfer.amount;
            // This outTransfer equals the trade gross toAmount (reference output before fees/surplus), but is not necessarily the final amount paid to the user wallet.

            tradeOrderUids[i] = recoveredOrder.uid;
            tradeFromTokenAddresses[i] = recoveredOrder.data.fromTokenAddress;
            tradeToTokenAddresses[i] = recoveredOrder.data.toTokenAddress;
            tradeFromAmounts[i] = executedFromAmountGross;
            tradeOwners[i] = recoveredOrder.owner;

            // Compute ToC fromToken fees (user direct payments) so we can pull net to settlement.
            uint256 totalToCFromToken = 0;

            OrderLib.CommissionInfo[] memory infos = recoveredOrder.data.commissionInfos;
            (bool isFrom, bool isCommissionToB) = (false, false);
            if (infos.length > 0) {
                (isFrom, isCommissionToB) = _validateCommissionInfos(infos);
            }

            // Enforce fee direction consistency:
            // - If referral commission is effectively enabled (any feeBps > 0), then solver fee must use the same direction.
            // - If referral is not charging (no commission infos or all feeBps == 0), solver may choose either direction.
            bool hasReferralFee = false;
            for (uint256 j = 0; j < infos.length; j++) {
                if (infos[j].feeBps > 0) {
                    hasReferralFee = true;
                    break;
                }
            }

            if (isFrom && !isCommissionToB) {
                for (uint256 j = 0; j < infos.length; j++) {
                    OrderLib.CommissionInfo memory info = infos[j];
                    if ((info.flag & FROM_TOKEN_COMMISSION) == 0) continue;
                    if (info.feeBps == 0) continue;
                    // 精度处理
                    uint256 feeAmount = (executedFromAmountGross * info.feeBps) / COMMISSION_DENOM;
                    if (feeAmount == 0) continue;

                    totalToCFromToken += feeAmount;
                    // Emit fee event during computation (by request).
                    emit CommissionFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.fromTokenAddress),
                        info.referAddress,
                        info.feeBps,
                        feeAmount,
                        info.flag
                    );

                    require(tocCount < tmpToC.length, "too many ToC fee transfers");
                    tmpToC[tocCount++] = ToCFromTokenTransfer({
                        owner: recoveredOrder.owner,
                        token: recoveredOrder.data.fromTokenAddress,
                        recipient: info.referAddress,
                        amount: feeAmount
                    });
                }
            }

            // ToB fromToken commission is paid pre-swap from settlement balance (sellToken -> referral).
            if (isFrom && isCommissionToB) {
                for (uint256 j = 0; j < infos.length; j++) {
                    OrderLib.CommissionInfo memory info = infos[j];
                    if ((info.flag & FROM_TOKEN_COMMISSION) == 0) continue;
                    if (info.feeBps == 0) continue;

                    uint256 feeAmount = (executedFromAmountGross * info.feeBps) / COMMISSION_DENOM;
                    if (feeAmount == 0) continue;

                    // Emit fee event during computation (consistent with ToC & toToken fee events).
                    emit CommissionFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.fromTokenAddress),
                        info.referAddress,
                        info.feeBps,
                        feeAmount,
                        info.flag
                    );

                    require(tobFromCount < tmpToBFrom.length, "too many ToB fee transfers");
                    tmpToBFrom[tobFromCount++] = ToBFromTokenFeeTransfer({
                        orderUid: recoveredOrder.uid,
                        token: recoveredOrder.data.fromTokenAddress,
                        recipient: info.referAddress,
                        feeBps: info.feeBps,
                        amount: feeAmount,
                        flag: info.flag
                    });
                }
            }

            TradeLib.SolverFeeInfo calldata solverFeeInfo = trade.solverFeeInfo;
            if (solverFeeInfo.feeBps > 0) {
                bool solverIsFrom = (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0;
                bool solverIsTo = (solverFeeInfo.flag & TO_TOKEN_COMMISSION) != 0;
                require(!(solverIsFrom && solverIsTo), "invalid solver fee direction");
                require(solverIsFrom || solverIsTo, "missing solver fee direction");
                if (hasReferralFee) {
                    require(
                        (isFrom && solverIsFrom) || (!isFrom && solverIsTo),
                        "solver/referral fee direction mismatch"
                    );
                }
            }
            if (
                solverFeeInfo.feeBps > 0 &&
                (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0 &&
                (solverFeeInfo.flag & TO_TOKEN_COMMISSION) == 0
            ) {
                bool isSolverToB = (solverFeeInfo.flag & IS_TO_B) != 0;
                if (!isSolverToB) {
                    uint256 feeAmount =
                        (executedFromAmountGross * solverFeeInfo.feeBps) / COMMISSION_DENOM;
                    if (feeAmount > 0) {
                        totalToCFromToken += feeAmount;
                        // Emit fee event during computation (by request).
                        emit SolverFeePaid(
                            recoveredOrder.uid,
                            address(recoveredOrder.data.fromTokenAddress),
                            solverFeeInfo.solverAddr,
                            solverFeeInfo.feeBps,
                            feeAmount,
                            solverFeeInfo.flag
                        );

                        require(tocCount < tmpToC.length, "too many ToC fee transfers");
                        tmpToC[tocCount++] = ToCFromTokenTransfer({
                            owner: recoveredOrder.owner,
                            token: recoveredOrder.data.fromTokenAddress,
                            recipient: solverFeeInfo.solverAddr,
                            amount: feeAmount
                        });
                    }
                }
                // ToB fromToken solver fee is paid pre-swap from settlement balance (sellToken -> solver).
                if (isSolverToB) {
                    uint256 feeAmount =
                        (executedFromAmountGross * solverFeeInfo.feeBps) / COMMISSION_DENOM;
                    if (feeAmount > 0) {
                        // Emit fee event during computation (consistent with ToC & toToken fee events).
                        emit SolverFeePaid(
                            recoveredOrder.uid,
                            address(recoveredOrder.data.fromTokenAddress),
                            solverFeeInfo.solverAddr,
                            solverFeeInfo.feeBps,
                            feeAmount,
                            solverFeeInfo.flag
                        );

                        require(tobFromCount < tmpToBFrom.length, "too many ToB fee transfers");
                        tmpToBFrom[tobFromCount++] = ToBFromTokenFeeTransfer({
                            orderUid: recoveredOrder.uid,
                            token: recoveredOrder.data.fromTokenAddress,
                            recipient: solverFeeInfo.solverAddr,
                            feeBps: solverFeeInfo.feeBps,
                            amount: feeAmount,
                            flag: solverFeeInfo.flag
                        });
                    }
                }
            }

            require(totalToCFromToken <= executedFromAmountGross, "fees exceed from");

            // InTransfers are strictly USER -> Settlement. Pull net after ToC fromToken fees.
            inTransfer.amount = executedFromAmountGross - totalToCFromToken;
            require(inCount < tmpIn.length, "too many transfers");
            tmpIn[inCount++] = inTransfer;

            // --- toToken referral / solver fee (swap after) ---
            uint256 totalToCommissionAmount = 0;
            bool isToTokenCommission = infos.length > 0 && !isFrom;
            if (isToTokenCommission) {
                for (uint256 j = 0; j < infos.length; j++) {
                    OrderLib.CommissionInfo memory info = infos[j];
                    if ((info.flag & TO_TOKEN_COMMISSION) == 0) continue;
                    if (info.feeBps == 0) continue;

                    uint256 feeAmount = (executedToAmountGross * info.feeBps) / COMMISSION_DENOM;
                    if (feeAmount == 0) continue;
                    totalToCommissionAmount += feeAmount;

                    TransferLib.Data memory t;
                    t.account = info.referAddress;
                    t.token = recoveredOrder.data.toTokenAddress;
                    t.amount = feeAmount;
                    require(outCount < tmpOut.length, "too many transfers");
                    tmpOut[outCount++] = t;

                    emit CommissionFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.toTokenAddress),
                        info.referAddress,
                        info.feeBps,
                        feeAmount,
                        info.flag
                    );
                }
            }

            uint256 totalToSolverFeeAmount = 0;
            if (
                solverFeeInfo.feeBps > 0 &&
                (solverFeeInfo.flag & TO_TOKEN_COMMISSION) != 0 &&
                (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) == 0
            ) {
                uint256 feeAmount = (executedToAmountGross * solverFeeInfo.feeBps) /
                    COMMISSION_DENOM;
                if (feeAmount > 0) {
                    totalToSolverFeeAmount = feeAmount;

                    TransferLib.Data memory t;
                    t.account = solverFeeInfo.solverAddr;
                    t.token = recoveredOrder.data.toTokenAddress;
                    t.amount = feeAmount;
                    require(outCount < tmpOut.length, "too many transfers");
                    tmpOut[outCount++] = t;

                    emit SolverFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.toTokenAddress),
                        solverFeeInfo.solverAddr,
                        solverFeeInfo.feeBps,
                        feeAmount,
                        solverFeeInfo.flag
                    );
                }
            }

            require(
                totalToCommissionAmount + totalToSolverFeeAmount <= executedToAmountGross,
                "fees exceed to"
            );

            // User receives the net buy amount after toToken fees.
            outTransfer.amount = executedToAmountGross - totalToCommissionAmount - totalToSolverFeeAmount;
            require(outCount < tmpOut.length, "too many transfers");
            tradePayoutIndices[i] = outCount;
            tmpOut[outCount++] = outTransfer;
        }

        inTransfers = new TransferLib.Data[](inCount);
        for (uint256 i = 0; i < inCount; i++) {
            inTransfers[i] = tmpIn[i];
        }

        tocFromTokenTransfers = new ToCFromTokenTransfer[](tocCount);
        for (uint256 i = 0; i < tocCount; i++) {
            tocFromTokenTransfers[i] = tmpToC[i];
        }

        tobFromTokenFeeTransfers = new ToBFromTokenFeeTransfer[](tobFromCount);
        for (uint256 i = 0; i < tobFromCount; i++) {
            tobFromTokenFeeTransfers[i] = tmpToBFrom[i];
        }

        outTransfers = new TransferLib.Data[](outCount); //  tmpOut 预分配的是上限容量，用 outCount 截断拷贝成真正返回的 outTransfers
        for (uint256 i = 0; i < outCount; i++) {
            outTransfers[i] = tmpOut[i];
        }
    }

    /// @dev Compute the in and out transfer amounts for a single trade.
    /// This function reverts if:
    /// - The order has expired
    /// - The order's limit price is not respected
    /// - The order gets over-filled
    ///
    /// @param recoveredOrder The recovered order to process.
    /// @param fromTokenPrice The price of the order's from token.
    /// @param toTokenPrice The price of the order's to token.
    /// @param executedAmount The portion of the order to execute. This will be
    /// ignored for fill-or-kill orders.
    /// @param inTransfer Memory location for computed executed sell amount
    /// transfer.
    /// @param outTransfer Memory location for computed executed buy amount
    /// transfer.
    function computeTradeExecution(
        RecoveredOrder memory recoveredOrder,
        uint256 fromTokenPrice,
        uint256 toTokenPrice,
        uint256 executedAmount,
        TradeLib.SolverFeeInfo calldata solverFeeInfo,
        TransferLib.Data memory inTransfer,
        TransferLib.Data memory outTransfer
    ) internal {
        OrderLib.Data memory order = recoveredOrder.data;
        bytes memory orderUid = recoveredOrder.uid;

        // solhint-disable-next-line not-rely-on-time
        require(order.validTo >= block.timestamp, "order expired");

        require(
            order.fromAmount.mul(fromTokenPrice) >= order.toAmount.mul(toTokenPrice),
            "limit price not respected"
        );

        uint256 executedFromAmount;
        uint256 executedToAmount;
        uint256 currentFilledAmount;

        // NOTE: `executedFromAmountGross` is the user's total spend for this trade.
        // fromToken commission/solver fee are computed from this base and subtracted
        // for swap amount (net sell).
        uint256 executedFromAmountGross = order.partiallyFillable ? executedAmount : order.fromAmount;
        executedFromAmount = executedFromAmountGross;

        // Compute fromToken referral fee amount based on executedSellAmount.
        uint256 totalFromCommission = 0;
        for (uint256 i = 0; i < order.commissionInfos.length; i++) {
            OrderLib.CommissionInfo memory info = order.commissionInfos[i];
            if (info.feeBps == 0) continue;
            if ((info.flag & FROM_TOKEN_COMMISSION) == 0) continue;
            totalFromCommission += (executedFromAmount * info.feeBps) / COMMISSION_DENOM;
        }

        // Compute fromToken solver fee amount based on executedSellAmount.
        uint256 totalFromSolverFee = 0;
        if (
            solverFeeInfo.feeBps > 0 &&
            (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0 &&
            (solverFeeInfo.flag & TO_TOKEN_COMMISSION) == 0
        ) {
            totalFromSolverFee = (executedFromAmount * solverFeeInfo.feeBps) / COMMISSION_DENOM;
        }

        require(
            totalFromCommission + totalFromSolverFee <= executedFromAmount,
            "fees exceed from"
        );

        // Use net sell amount for amountOut calculation when fromToken fees apply.
        uint256 netFromAmountForSwap = executedFromAmount - totalFromCommission - totalFromSolverFee;

        executedToAmount = netFromAmountForSwap.mul(fromTokenPrice).ceilDiv(toTokenPrice);

        currentFilledAmount = filledAmount[orderUid].add(executedFromAmount);
        require(
            currentFilledAmount <= order.fromAmount,
            "order filled"
        );

        filledAmount[orderUid] = currentFilledAmount;

        // InTransfer: USER -> Settlement (gross spend).
        inTransfer.account = recoveredOrder.owner;
        inTransfer.token = order.fromTokenAddress;
        inTransfer.amount = executedFromAmount;

        // 这里的 outTransfer.amount 是按清算价推导出来的 “基准买入量 / gross buy amount（未扣 toToken 费用、未加 surplus）”
        // 不是 swap 实际最终产出（实际产出要等 interactions[1] 执行后才知道），更不是用户最终到手（之后会发生两次改写/增量）
        // 1) In computeTradeExecutions, we subtract toToken referral/solver fees to get user net payout.
        // 2) In settle(), _applySurplus may add extra buyToken to the user (emitted in Trade event).
        // OutTransfer: Settlement -> receiver (gross buy amount; fees/surplus may adjust later).
        outTransfer.account = recoveredOrder.receiver;
        outTransfer.token = order.toTokenAddress;
        outTransfer.amount = executedToAmount;
    }

    /// @dev Execute a list of arbitrary contract calls from this contract.
    /// @param interactions The list of interactions to execute.
    function executeInteractions(
        InteractionLib.Data[] calldata interactions
    ) internal {
        for (uint256 i; i < interactions.length; ++i) {
            InteractionLib.Data calldata interaction = interactions[i];

            // To prevent possible attack on user funds, we explicitly disable
            // any interactions with token-approve proxy contract.
            require(
                interaction.target != tokenApproveProxy,
                "forbidden interaction"
            );
            InteractionLib.execute(interaction);

            emit Interaction(
                interaction.target,
                interaction.value,
                InteractionLib.selector(interaction)
            );
        }
    }

    /// @dev Claims refund for the specified storage and order UIDs.
    ///
    /// This method reverts if any of the orders are still valid.
    ///
    /// @param orderUids Order refund data for freeing storage.
    /// @param orderStorage Order storage mapped on a UID.
    function freeOrderStorage(
        mapping(bytes => uint256) storage orderStorage,
        bytes[] calldata orderUids
    ) internal {
        for (uint256 i; i < orderUids.length; ++i) {
            bytes calldata orderUid = orderUids[i];

            (, , uint32 validTo) = orderUid.extractOrderUidParams();
            // solhint-disable-next-line not-rely-on-time
            require(validTo < block.timestamp, "order still valid");

            orderStorage[orderUid] = 0;
        }
    }
}

