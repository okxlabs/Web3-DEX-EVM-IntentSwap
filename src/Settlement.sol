// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity 0.8.17;
pragma abicoder v2;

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

/// @dev Minimal interface for `8/TokenApproveProxy.sol`.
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
    /// cannot spend sellToken that must be paid as fees.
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
        IERC20 indexed sellToken,
        IERC20 indexed buyToken,
        uint256 sellAmount,
        uint256 buyAmount,
        bytes orderUid
    );

    /// @dev Event emitted for each executed interaction.
    ///
    /// For gas efficiency, only the interaction calldata selector (first 4
    /// bytes) is included in the event. For interactions without calldata or
    /// whose calldata is shorter than 4 bytes, the selector will be `0`.
    event Interaction(address indexed target, uint256 value, bytes4 selector);

    /// @dev Event emitted when a settlement completes
    event Settlement(address indexed solver);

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
        bytes orderUID,
        address indexed token,
        address indexed trimAddress,
        uint256 feeBps,
        uint256 feeAmount,
        uint256 flag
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
        SurplusFeeInfo calldata surplusFeeInfo
    ) external nonReentrant onlySolver {
        _validateSurplusFeeInfo(surplusFeeInfo);
        executeInteractions(interactions[0]);

        // inTransfers的组装需要处理：
        //   executedSellAmount = order.partialFill ? executedAmount : order.sellAmount
        //   executedSellAmount 包含fromToken的referral fee/solver fee
        //   如果有fromToken referral fee/solver fee，由计算executedSellAmount计算出totalFromCommissionAmount和totalFromSolverFeeAmount，然后根据ToC/ToB的不同fundflow组装inTransfers：
        // ToC：
        //   fromToken的referral fee（可能多个referral）直接在inTransfers中组装，因为user->referral
        //   fromToken的solver fee（只有一个solver）直接在inTransfers中组装，因为user->solver
        //   实际兑换数量是user_swap_amount = executedAmount - from_commission_amount1 - from_commission_amount2 - from_commission_amount3
        //   所以没有fromToken分佣和solver fee的情况其实inTransfers就是trades.sellAmount
        // ToB:
        // - fromToken referral/solver fees are paid pre-swap from Settlement balance (USER -> Settlement -> recipient).
        // ToC:
        // - fromToken referral/solver fees are paid directly by user via TokenApproveProxy.claimTokens (USER -> recipient).
        // outTransfers only includes post-swap payments from Settlement balance:
        // - user buyToken payouts (net after toToken fees)
        // - toToken referral/solver fees (ToC/ToB)

        // computeTradeExecutions 返回 settle 主流程所需的所有数据：

        // - inTransfers：所有需要通过 TokenApproveProxy.claimTokens(...) 执行的“拉款”转账列表。
        //   仅包含 USER 主卖出转账（user -> settlement）。
        // - outTransfers：所有由 settlement 合约余额执行的“付款”转账列表。
        //   其中包含 USER 买入款发放（settlement -> receiver），以及 toToken 侧的费用发放
        //   （settlement -> referral/solver，适用于 ToC/ToB）。

        // - tradeSellAmounts：每笔 trade 的实际“卖出总额”（gross，若 fromToken 费用在卖出侧收取则包含在内），用于 Trade 事件。
        // - tradePayoutIndices：每笔 trade 在 outTransfers 中对应 USER payout 的索引。用于：
        //   (a) 正确 emit Trade（用户最终收到的数量）
        //   (b) 将 surplus 应用到正确的 USER 转账
        //   (c) 统计 surplus 产生的额外到账（bonus）。
        (
            TransferLib.Data[] memory inTransfers,
            ToCFromTokenTransfer[] memory tocFromTokenTransfers,
            ToBFromTokenFeeTransfer[] memory tobFromTokenFeeTransfers,
            TransferLib.Data[] memory outTransfers,
            bytes[] memory tradeOrderUids, // 每笔 trade 对应的 order UID（bytes），用于事件与存储追踪（filledAmount 等）。
            IERC20[] memory tradeSellTokens, // 每笔 trade 的卖出 token，用于 Trade 事件。
            IERC20[] memory tradeBuyTokens, // 每笔 trade 的买入 token，用于 Trade 事件。
            uint256[] memory tradeSellAmounts,
            uint256[] memory tradePayoutIndices,
            address[] memory tradeOwners // 每笔 trade 恢复出来的订单 owner，用于 Trade 事件。
        ) = computeTradeExecutions(tokens, clearingPrices, trades);
        
        _pullFromTokenTransfers(tocFromTokenTransfers, inTransfers);

        _payToBFromTokenFees(tobFromTokenFeeTransfers);

        executeInteractions(interactions[1]);

        _payoutOutTransfers(outTransfers);

        executeInteractions(interactions[2]);

        uint256[] memory surplusBonusPerOutTransfer = _applySurplus(outTransfers, tradeOrderUids, tradePayoutIndices, surplusFeeInfo);

        for (uint256 i = 0; i < tradeOrderUids.length; i++) {
            uint256 payoutIndex = tradePayoutIndices[i];
            emit Trade(
                tradeOwners[i],
                tradeSellTokens[i],
                tradeBuyTokens[i],
                tradeSellAmounts[i],
                outTransfers[payoutIndex].amount + surplusBonusPerOutTransfer[payoutIndex],
                tradeOrderUids[i]
            );
        }

        emit Settlement(msg.sender);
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

        // Collect unique buy tokens from user payout transfers.
        IERC20[] memory tokens = new IERC20[](tradePayoutIndices.length);
        uint256 tokenCount = 0;
        for (uint256 i = 0; i < tradePayoutIndices.length; i++) {
            IERC20 token = outTransfers[tradePayoutIndices[i]].token;
            bool exists = false;
            for (uint256 j = 0; j < tokenCount; j++) {
                if (address(tokens[j]) == address(token)) {
                    exists = true;
                    break;
                }
            }
            if (!exists) {
                tokens[tokenCount++] = token;
            }
        }

        for (uint256 t = 0; t < tokenCount; t++) {
            IERC20 token = tokens[t];

            if (address(token) == TransferLib.BUY_ETH_ADDRESS) continue;

            // At this point (after payout + interactions[2]), any remaining balance of the buyToken
            // is treated as surplus to be distributed.
            uint256 surplus = token.balanceOf(address(this));
            if (surplus == 0) continue;

            uint256 trimTotal = (surplus * info.feeBps) / COMMISSION_DENOM;
            uint256 receiverTotal = surplus - trimTotal;

            // Distribute surplus only to user payout transfers of this token.
            uint256 sumUserBase = 0;
            for (uint256 i = 0; i < tradePayoutIndices.length; i++) {
                TransferLib.Data memory p = outTransfers[tradePayoutIndices[i]];
                if (address(p.token) != address(token)) continue;
                sumUserBase += p.amount;
            }
            require(sumUserBase > 0, "no user payouts");

            uint256 distributedUser = 0;
            uint256 distributedTrim = 0;
            uint256 seen = 0;
            uint256 totalForToken = 0;
            for (uint256 i = 0; i < tradePayoutIndices.length; i++) {
                if (address(outTransfers[tradePayoutIndices[i]].token) == address(token)) {
                    totalForToken++;
                }
            }

            for (uint256 i = 0; i < tradePayoutIndices.length; i++) {
                uint256 payoutIndex = tradePayoutIndices[i];
                TransferLib.Data memory p = outTransfers[payoutIndex];
                if (address(p.token) != address(token)) continue;

                seen++;
                uint256 base = p.amount;

                uint256 userExtra = (receiverTotal * base) / sumUserBase;
                uint256 trimShare = (trimTotal * base) / sumUserBase;

                if (seen == totalForToken) {
                    // Assign rounding dust to the last payout.
                    userExtra = receiverTotal - distributedUser;
                    trimShare = trimTotal - distributedTrim;
                }

                distributedUser += userExtra;
                distributedTrim += trimShare;

                if (userExtra > 0) {
                    bonusPerOutTransfer[payoutIndex] += userExtra;
                    require(token.transfer(p.account, userExtra), "transfer failed");
                }

                if (trimShare > 0) {
                    address trimReceiver = info.trimReceiver == address(0)
                        ? p.account
                        : info.trimReceiver;
                    require(token.transfer(trimReceiver, trimShare), "transfer failed");
                    emit SurplusFeePaid(
                        tradeOrderUids[i],
                        address(token),
                        trimReceiver,
                        info.feeBps,
                        trimShare,
                        info.flag
                    );
                }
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
    /// @return tradeSellTokens Sell token per trade.
    /// @return tradeBuyTokens Buy token per trade.
    /// @return tradeSellAmounts Gross sell amount per trade.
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
            IERC20[] memory tradeSellTokens,
            IERC20[] memory tradeBuyTokens,
            uint256[] memory tradeSellAmounts,
            uint256[] memory tradePayoutIndices,
            address[] memory tradeOwners
        )
    {
        // NOTE:
        // - `computeTradeExecution` computes the *gross* executedSellAmount (user spend) and *gross* executedBuyAmount
        //   (at clearing price). fromToken fees are accounted for inside `computeTradeExecution` by reducing
        //   the net sell amount used to derive the expected buy amount.
        // - InTransfers are strictly USER -> Settlement (gross spend).
        RecoveredOrder memory recoveredOrder = allocateRecoveredOrder();

        // Max per trade:
        // - inTransfers: 1 main pull (USER -> Settlement)
        // - outTransfers:
        //   - 1 user payout
        //   - up to 3 toToken referral payouts + 1 toToken solver payout
        //   => max 5 per trade
        TransferLib.Data[] memory tmpIn = new TransferLib.Data[](trades.length);
        TransferLib.Data[] memory tmpOut = new TransferLib.Data[](trades.length * 5);
        uint256 inCount = 0;
        uint256 outCount = 0;

        // Max per trade: up to 3 referral + 1 solver.
        ToCFromTokenTransfer[] memory tmpToC = new ToCFromTokenTransfer[](trades.length * 4);
        uint256 tocCount = 0;

        // Max per trade: up to 3 referral + 1 solver (ToB fromToken pre-swap fees).
        ToBFromTokenFeeTransfer[] memory tmpToBFrom = new ToBFromTokenFeeTransfer[](trades.length * 4);
        uint256 tobFromCount = 0;

        tradeOrderUids = new bytes[](trades.length);
        tradeSellTokens = new IERC20[](trades.length);
        tradeBuyTokens = new IERC20[](trades.length);
        tradeSellAmounts = new uint256[](trades.length);
        tradePayoutIndices = new uint256[](trades.length);
        tradeOwners = new address[](trades.length);

        for (uint256 i; i < trades.length; ++i) {
            TradeLib.Data calldata trade = trades[i];

            recoverOrderFromTrade(recoveredOrder, tokens, trade);
            TransferLib.Data memory inTransfer;
            TransferLib.Data memory outTransfer;
            computeTradeExecution(
                recoveredOrder,
                clearingPrices[trade.sellTokenIndex],
                clearingPrices[trade.buyTokenIndex],
                trade.executedAmount,
                trade.solverFeeInfo,
                inTransfer,
                outTransfer
            );

            uint256 executedSellAmountGross = inTransfer.amount; //这里的 inTransfer 等于用户本笔 trade 的总 input（gross spend），但不一定等于最终拉到 Settlement 的金额
            uint256 executedBuyAmountGross = outTransfer.amount; // 这里的 outTransfer 等于用户本笔 trade 的总 output（gross receive），但不一定等于最终发到用户的钱包的金额

            tradeOrderUids[i] = recoveredOrder.uid;
            tradeSellTokens[i] = recoveredOrder.data.sellToken;
            tradeBuyTokens[i] = recoveredOrder.data.buyToken;
            tradeSellAmounts[i] = executedSellAmountGross;
            tradeOwners[i] = recoveredOrder.owner;

            // Compute ToC fromToken fees (user direct payments) so we can pull net to settlement.
            uint256 totalToCFromToken = 0;

            OrderLib.CommissionInfo[] memory infos = recoveredOrder.data.commissionInfos;
            (bool isFrom, bool isCommissionToB) = (false, false);
            if (infos.length > 0) {
                (isFrom, isCommissionToB) = _validateCommissionInfos(infos);
            }

            if (isFrom && !isCommissionToB) {
                for (uint256 j = 0; j < infos.length; j++) {
                    OrderLib.CommissionInfo memory info = infos[j];
                    if ((info.flag & FROM_TOKEN_COMMISSION) == 0) continue;
                    if (info.feeBps == 0) continue;

                    uint256 feeAmount = (executedSellAmountGross * info.feeBps) / COMMISSION_DENOM;
                    if (feeAmount == 0) continue;

                    totalToCFromToken += feeAmount;
                    // Emit fee event during computation (by request).
                    emit CommissionFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.sellToken),
                        info.referAddress,
                        info.feeBps,
                        feeAmount,
                        info.flag
                    );

                    require(tocCount < tmpToC.length, "too many ToC fee transfers");
                    tmpToC[tocCount++] = ToCFromTokenTransfer({
                        owner: recoveredOrder.owner,
                        token: recoveredOrder.data.sellToken,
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

                    uint256 feeAmount = (executedSellAmountGross * info.feeBps) / COMMISSION_DENOM;
                    if (feeAmount == 0) continue;

                    // Emit fee event during computation (consistent with ToC & toToken fee events).
                    emit CommissionFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.sellToken),
                        info.referAddress,
                        info.feeBps,
                        feeAmount,
                        info.flag
                    );

                    require(tobFromCount < tmpToBFrom.length, "too many ToB fee transfers");
                    tmpToBFrom[tobFromCount++] = ToBFromTokenFeeTransfer({
                        orderUid: recoveredOrder.uid,
                        token: recoveredOrder.data.sellToken,
                        recipient: info.referAddress,
                        feeBps: info.feeBps,
                        amount: feeAmount,
                        flag: info.flag
                    });
                }
            }

            TradeLib.SolverFeeInfo calldata solverFeeInfo = trade.solverFeeInfo;
            if (
                solverFeeInfo.feeBps > 0 &&
                (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0 &&
                (solverFeeInfo.flag & TO_TOKEN_COMMISSION) == 0
            ) {
                bool isSolverToB = (solverFeeInfo.flag & IS_TO_B) != 0;
                if (!isSolverToB) {
                    uint256 feeAmount =
                        (executedSellAmountGross * solverFeeInfo.feeBps) / COMMISSION_DENOM;
                    if (feeAmount > 0) {
                        totalToCFromToken += feeAmount;
                        // Emit fee event during computation (by request).
                        emit SolverFeePaid(
                            recoveredOrder.uid,
                            address(recoveredOrder.data.sellToken),
                            solverFeeInfo.solverAddr,
                            solverFeeInfo.feeBps,
                            feeAmount,
                            solverFeeInfo.flag
                        );

                        require(tocCount < tmpToC.length, "too many ToC fee transfers");
                        tmpToC[tocCount++] = ToCFromTokenTransfer({
                            owner: recoveredOrder.owner,
                            token: recoveredOrder.data.sellToken,
                            recipient: solverFeeInfo.solverAddr,
                            amount: feeAmount
                        });
                    }
                }
                // ToB fromToken solver fee is paid pre-swap from settlement balance (sellToken -> solver).
                if (isSolverToB) {
                    uint256 feeAmount =
                        (executedSellAmountGross * solverFeeInfo.feeBps) / COMMISSION_DENOM;
                    if (feeAmount > 0) {
                        // Emit fee event during computation (consistent with ToC & toToken fee events).
                        emit SolverFeePaid(
                            recoveredOrder.uid,
                            address(recoveredOrder.data.sellToken),
                            solverFeeInfo.solverAddr,
                            solverFeeInfo.feeBps,
                            feeAmount,
                            solverFeeInfo.flag
                        );

                        require(tobFromCount < tmpToBFrom.length, "too many ToB fee transfers");
                        tmpToBFrom[tobFromCount++] = ToBFromTokenFeeTransfer({
                            orderUid: recoveredOrder.uid,
                            token: recoveredOrder.data.sellToken,
                            recipient: solverFeeInfo.solverAddr,
                            feeBps: solverFeeInfo.feeBps,
                            amount: feeAmount,
                            flag: solverFeeInfo.flag
                        });
                    }
                }
            }

            require(totalToCFromToken <= executedSellAmountGross, "fees exceed sell");

            // InTransfers are strictly USER -> Settlement. Pull net after ToC fromToken fees.
            inTransfer.amount = executedSellAmountGross - totalToCFromToken;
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

                    uint256 feeAmount = (executedBuyAmountGross * info.feeBps) / COMMISSION_DENOM;
                    if (feeAmount == 0) continue;
                    totalToCommissionAmount += feeAmount;

                    TransferLib.Data memory t;
                    t.account = info.referAddress;
                    t.token = recoveredOrder.data.buyToken;
                    t.amount = feeAmount;
                    t.label = TransferLib.Label.REFERRAL;
                    require(outCount < tmpOut.length, "too many transfers");
                    tmpOut[outCount++] = t;

                    emit CommissionFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.buyToken),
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
                uint256 feeAmount = (executedBuyAmountGross * solverFeeInfo.feeBps) /
                    COMMISSION_DENOM;
                if (feeAmount > 0) {
                    totalToSolverFeeAmount = feeAmount;

                    TransferLib.Data memory t;
                    t.account = solverFeeInfo.solverAddr;
                    t.token = recoveredOrder.data.buyToken;
                    t.amount = feeAmount;
                    t.label = TransferLib.Label.SOLVER;
                    require(outCount < tmpOut.length, "too many transfers");
                    tmpOut[outCount++] = t;

                    emit SolverFeePaid(
                        recoveredOrder.uid,
                        address(recoveredOrder.data.buyToken),
                        solverFeeInfo.solverAddr,
                        solverFeeInfo.feeBps,
                        feeAmount,
                        solverFeeInfo.flag
                    );
                }
            }

            require(
                totalToCommissionAmount + totalToSolverFeeAmount <= executedBuyAmountGross,
                "fees exceed buy"
            );

            // User receives the net buy amount after toToken fees.
            outTransfer.amount =
                executedBuyAmountGross -
                totalToCommissionAmount -
                totalToSolverFeeAmount;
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

        outTransfers = new TransferLib.Data[](outCount);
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
    /// @param sellPrice The price of the order's sell token.
    /// @param buyPrice The price of the order's buy token.
    /// @param executedAmount The portion of the order to execute. This will be
    /// ignored for fill-or-kill orders.
    /// @param inTransfer Memory location for computed executed sell amount
    /// transfer.
    /// @param outTransfer Memory location for computed executed buy amount
    /// transfer.
    function computeTradeExecution(
        RecoveredOrder memory recoveredOrder,
        uint256 sellPrice,
        uint256 buyPrice,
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
            order.sellAmount.mul(sellPrice) >= order.buyAmount.mul(buyPrice),
            "limit price not respected"
        );

        uint256 executedSellAmount;
        uint256 executedBuyAmount;
        uint256 currentFilledAmount;

        // NOTE: `executedSellAmountGross` is the user's total spend for this trade.
        // fromToken commission/solver fee are computed from this base and subtracted
        // for swap amount (net sell).
        uint256 executedSellAmountGross = order.partiallyFillable ? executedAmount : order.sellAmount;
        executedSellAmount = executedSellAmountGross;

        // Compute fromToken referral fee amount based on executedSellAmount.
        uint256 totalFromCommission = 0;
        for (uint256 i = 0; i < order.commissionInfos.length; i++) {
            OrderLib.CommissionInfo memory info = order.commissionInfos[i];
            if (info.feeBps == 0) continue;
            if ((info.flag & FROM_TOKEN_COMMISSION) == 0) continue;
            totalFromCommission += (executedSellAmount * info.feeBps) / COMMISSION_DENOM;
        }

        // Compute fromToken solver fee amount based on executedSellAmount.
        uint256 totalFromSolverFee = 0;
        if (
            solverFeeInfo.feeBps > 0 &&
            (solverFeeInfo.flag & FROM_TOKEN_COMMISSION) != 0 &&
            (solverFeeInfo.flag & TO_TOKEN_COMMISSION) == 0
        ) {
            totalFromSolverFee = (executedSellAmount * solverFeeInfo.feeBps) / COMMISSION_DENOM;
        }

        require(
            totalFromCommission + totalFromSolverFee <= executedSellAmount,
            "fees exceed sell"
        );

        // Use net sell amount for amountOut calculation when fromToken fees apply.
        uint256 netSellForSwap = executedSellAmount - totalFromCommission - totalFromSolverFee;

        executedBuyAmount = netSellForSwap.mul(sellPrice).ceilDiv(buyPrice);

        currentFilledAmount = filledAmount[orderUid].add(executedSellAmount);
        require(
            currentFilledAmount <= order.sellAmount,
            "order filled"
        );

        filledAmount[orderUid] = currentFilledAmount;

        // InTransfer: USER -> Settlement (gross spend).
        inTransfer.account = recoveredOrder.owner;
        inTransfer.token = order.sellToken;
        inTransfer.amount = executedSellAmount;
        inTransfer.label = TransferLib.Label.USER;

        // 这里的 outTransfer.amount 是按清算价推导出来的 “基准买入量 / gross buy amount（未扣 toToken 费用、未加 surplus）”
        // 不是 swap 实际最终产出（实际产出要等 interactions[1] 执行后才知道），更不是用户最终到手（之后会发生两次改写/增量）
        // 1) In computeTradeExecutions, we subtract toToken referral/solver fees to get user net payout.
        // 2) In settle(), _applySurplus may add extra buyToken to the user (emitted in Trade event).
        // OutTransfer: Settlement -> receiver (gross buy amount; fees/surplus may adjust later).
        outTransfer.account = recoveredOrder.receiver;
        outTransfer.token = order.buyToken;
        outTransfer.amount = executedBuyAmount;
        outTransfer.label = TransferLib.Label.USER;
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

