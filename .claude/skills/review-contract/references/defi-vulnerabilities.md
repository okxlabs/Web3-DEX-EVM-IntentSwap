# DeFi-Specific Vulnerabilities

This document covers vulnerabilities specific to DeFi protocols (DEXs, lending platforms, yield farming, etc.). These go beyond generic smart contract vulnerabilities.

---

## 1. Price Oracle Manipulation

### Description
Attackers manipulate price feeds to exploit protocols that rely on them for valuation.

### Common Patterns

**Single DEX as Oracle**:
```solidity
// ❌ Vulnerable
function getPrice() public view returns (uint) {
    return uniswapPair.reserve1() / uniswapPair.reserve0();
}
```

**Flash Loan Price Manipulation**:
1. Attacker takes flash loan
2. Manipulates DEX price in same transaction
3. Exploits protocol using manipulated price
4. Repays flash loan with profit

### Secure Approaches

**Chainlink Price Feeds**:
```solidity
// ✅ Secure
import "@chainlink/contracts/src/v0.8/interfaces/AggregatorV3Interface.sol";

function getPrice() public view returns (uint) {
    (, int price, , uint timeStamp, ) = priceFeed.latestRoundData();
    require(timeStamp > block.timestamp - 1 hours, "Stale price");
    require(price > 0, "Invalid price");
    return uint(price);
}
```

**Time-Weighted Average Price (TWAP)**:
```solidity
// ✅ Uniswap V3 TWAP
function getTWAP(uint32 twapInterval) public view returns (uint) {
    uint32[] memory secondsAgos = new uint32[](2);
    secondsAgos[0] = twapInterval;
    secondsAgos[1] = 0;

    (int56[] memory tickCumulatives, ) = pool.observe(secondsAgos);
    int56 tickCumulativesDelta = tickCumulatives[1] - tickCumulatives[0];
    int24 arithmeticMeanTick = int24(tickCumulativesDelta / twapInterval);

    return OracleLibrary.getQuoteAtTick(
        arithmeticMeanTick,
        amountIn,
        baseToken,
        quoteToken
    );
}
```

### Detection Checklist
- [ ] Does the protocol use a single DEX for pricing?
- [ ] Can prices be manipulated within a single transaction?
- [ ] Are TWAP or Chainlink oracles used?
- [ ] Are price sanity bounds checked?
- [ ] Is there protection against stale prices?

---

## 2. Flash Loan Attacks

### Description
Attackers borrow large amounts to manipulate protocol state, then repay within same transaction.

### Attack Vectors

**Governance Manipulation**:
- Borrow governance tokens
- Vote on malicious proposal
- Execute immediately if possible
- Repay tokens

**Collateral Manipulation**:
- Borrow assets to inflate collateral value
- Take out loans against inflated collateral
- Crash collateral price
- Keep borrowed funds, default on loan

### Mitigation Strategies

**Time-Locked Governance**:
```solidity
// ✅ Require delay between proposal and execution
function executeProposal(uint proposalId) public {
    Proposal storage proposal = proposals[proposalId];
    require(block.timestamp >= proposal.votingEnds + TIMELOCK_DURATION);
    require(proposal.executed == false);
    // Execute...
}
```

**Snapshot-Based Voting**:
```solidity
// ✅ Use token balance at specific block
function getVotingPower(address voter, uint blockNumber) public view returns (uint) {
    return token.balanceOfAt(voter, blockNumber);
}
```

**Multi-Block Requirements**:
```solidity
// ✅ Require operations across multiple blocks
mapping(address => uint) public depositBlock;

function deposit() public {
    depositBlock[msg.sender] = block.number;
}

function withdraw() public {
    require(block.number > depositBlock[msg.sender] + 1, "Too soon");
}
```

### Detection Checklist
- [ ] Can attacker benefit from temporary large balance?
- [ ] Are operations atomic that should require time delay?
- [ ] Does governance use snapshot voting?
- [ ] Are price dependencies protected against manipulation?

---

## 3. MEV (Miner Extractable Value)

### Description
Miners/validators can reorder, insert, or censor transactions for profit.

### Attack Types

**Sandwich Attack**:
1. User submits swap transaction
2. Attacker front-runs with buy
3. User's swap executes at worse price
4. Attacker back-runs with sell
5. Attacker profits from price impact

**Front-Running**:
- Attacker sees profitable transaction in mempool
- Submits same transaction with higher gas
- Executes first and takes profit

**Back-Running**:
- Attacker executes transaction after target transaction
- Profits from state changes caused by target

### Mitigation

**Slippage Protection**:
```solidity
// ✅ Always include slippage bounds
function swap(
    uint amountIn,
    uint minAmountOut,
    address[] calldata path,
    uint deadline
) external {
    require(block.timestamp <= deadline, "Expired");
    uint amountOut = getAmountOut(amountIn, path);
    require(amountOut >= minAmountOut, "Slippage exceeded");
    // Execute swap...
}
```

**Deadline Parameter**:
```solidity
// ✅ Add deadline to prevent stale transactions
function trade(uint amount, uint deadline) external {
    require(block.timestamp <= deadline, "Transaction expired");
    // Execute trade...
}
```

**Commit-Reveal Scheme**:
```solidity
// ✅ For sensitive operations
function commit(bytes32 commitment) external {
    commitments[msg.sender] = commitment;
    commitBlock[msg.sender] = block.number;
}

function reveal(uint amount, bytes32 secret) external {
    require(block.number > commitBlock[msg.sender], "Too early");
    require(
        keccak256(abi.encode(msg.sender, amount, secret)) == commitments[msg.sender],
        "Invalid reveal"
    );
    // Execute with amount...
}
```

**Private Mempools** (External):
- Flashbots Protect
- Eden Network
- Other private relay services

### Detection Checklist
- [ ] Do swaps have slippage protection?
- [ ] Is there a deadline parameter?
- [ ] Can transaction ordering affect outcomes?
- [ ] Are there front-running opportunities?

---

## 4. Liquidation Issues

### Description
Problems with liquidation mechanisms in lending protocols.

### Common Issues

**Liquidation DoS**:
```solidity
// ❌ Vulnerable - liquidator must liquidate all at once
function liquidate(address user) external {
    require(isUndercollateralized(user));
    uint debt = debts[user];
    // Must pay entire debt - could be too expensive
    token.transferFrom(msg.sender, address(this), debt);
    collateral.transfer(msg.sender, collateral[user]);
}
```

**No Partial Liquidations**:
- Forces all-or-nothing liquidation
- Can prevent liquidation if position too large
- Creates bad debt when no one can liquidate

**Insufficient Liquidation Incentive**:
```solidity
// ❌ Incentive too low
uint liquidationBonus = 1; // 1% - might not cover gas
```

### Secure Implementation

**Partial Liquidations**:
```solidity
// ✅ Allow liquidating portion of debt
function liquidate(address user, uint repayAmount) external {
    require(isUndercollateralized(user));
    require(repayAmount <= debts[user]);

    uint collateralToSeize = repayAmount * liquidationRatio / PRECISION;

    debts[user] -= repayAmount;
    collateral[user] -= collateralToSeize;

    token.transferFrom(msg.sender, address(this), repayAmount);
    collateral.transfer(msg.sender, collateralToSeize);
}
```

**Appropriate Incentive**:
```solidity
// ✅ Balance incentive and risk
uint constant LIQUIDATION_INCENTIVE = 108; // 8% bonus
uint constant MAX_LIQUIDATION_CLOSE_FACTOR = 50; // Can close up to 50% of debt
```

**Safety Module for Bad Debt**:
```solidity
// ✅ Insurance fund for bad debt
function handleBadDebt(address user) external onlyGovernance {
    if (debts[user] > collateral[user]) {
        uint badDebt = debts[user] - collateral[user];
        safetyModule.coverBadDebt(badDebt);
        debts[user] = collateral[user];
    }
}
```

### Detection Checklist
- [ ] Can liquidations be DoS'd?
- [ ] Are partial liquidations supported?
- [ ] Is liquidation incentive sufficient?
- [ ] Is there a bad debt handling mechanism?
- [ ] Are liquidation thresholds appropriate?

---

## 5. Yield Farming / Staking Issues

### Description
Vulnerabilities in reward distribution mechanisms.

### Common Issues

**Reward Calculation Errors**:
```solidity
// ❌ Vulnerable to manipulation
function calculateReward(address user) public view returns (uint) {
    uint timeStaked = block.timestamp - stakeTime[user];
    return stakedAmount[user] * rewardRate * timeStaked;
    // Can overflow, precision loss, manipulation
}
```

**First Depositor Advantage**:
```solidity
// ❌ First depositor can inflate share price
function deposit(uint amount) external {
    uint shares = totalShares == 0 ? amount : amount * totalShares / totalAssets;
    // First depositor: shares = amount
    // Can donate assets to inflate price for subsequent depositors
}
```

**Reward Token Inflation Attack**:
- Attacker stakes large amount
- Inflates their share of rewards
- Withdraws immediately
- Repeats to drain reward pool

### Secure Implementation

**Proper Reward Accounting**:
```solidity
// ✅ Use reward per token accounting
uint public rewardPerTokenStored;
mapping(address => uint) public userRewardPerTokenPaid;
mapping(address => uint) public rewards;

function rewardPerToken() public view returns (uint) {
    if (totalSupply == 0) return rewardPerTokenStored;
    return rewardPerTokenStored + (
        (lastUpdateTime - block.timestamp) * rewardRate * 1e18 / totalSupply
    );
}

function earned(address account) public view returns (uint) {
    return balanceOf[account] * (
        rewardPerToken() - userRewardPerTokenPaid[account]
    ) / 1e18 + rewards[account];
}
```

**Minimum Liquidity Lock**:
```solidity
// ✅ Lock minimum liquidity to prevent share price manipulation
uint constant MINIMUM_LIQUIDITY = 1000;

function initialize() external {
    require(totalSupply == 0);
    _mint(address(0), MINIMUM_LIQUIDITY); // Burn minimum shares
}
```

**Time-Weighted Rewards**:
```solidity
// ✅ Require minimum staking period
mapping(address => uint) public stakingStart;
uint constant MIN_STAKE_DURATION = 1 days;

function withdraw() external {
    require(
        block.timestamp >= stakingStart[msg.sender] + MIN_STAKE_DURATION,
        "Too early"
    );
}
```

### Detection Checklist
- [ ] Are reward calculations correct and safe from overflow?
- [ ] Can first depositor manipulate share price?
- [ ] Is there protection against flash deposit/withdraw?
- [ ] Are time-weighted rewards used?
- [ ] Is minimum liquidity locked?

---

## 6. Cross-Protocol Integration Risks

### Description
Risks from depending on external DeFi protocols.

### Risk Categories

**Composability Risks**:
- External protocol gets hacked
- External protocol upgrades incompatibly
- External protocol pauses
- External protocol adds fees

**Oracle Dependency**:
- External oracle fails
- External oracle is manipulated
- Oracle update frequency insufficient

**Token Dependency**:
- Token contract has vulnerabilities
- Token is pausable
- Token has blacklist
- Token has fee-on-transfer

### Mitigation

**Circuit Breakers**:
```solidity
// ✅ Add emergency pause
bool public paused;
uint public lastOracleUpdate;
uint constant ORACLE_TIMEOUT = 1 hours;

modifier whenNotPaused() {
    require(!paused, "Paused");
    require(block.timestamp - lastOracleUpdate < ORACLE_TIMEOUT, "Oracle stale");
    _;
}

function emergencyPause() external onlyGovernance {
    paused = true;
}
```

**Sanity Bounds**:
```solidity
// ✅ Check price changes are reasonable
uint public lastPrice;
uint constant MAX_PRICE_CHANGE = 10; // 10%

function updatePrice(uint newPrice) internal {
    if (lastPrice != 0) {
        uint change = newPrice > lastPrice ?
            (newPrice - lastPrice) * 100 / lastPrice :
            (lastPrice - newPrice) * 100 / lastPrice;
        require(change <= MAX_PRICE_CHANGE, "Price change too large");
    }
    lastPrice = newPrice;
}
```

**Graceful Degradation**:
```solidity
// ✅ Have fallback mechanisms
function getPrice() public view returns (uint) {
    try primaryOracle.latestAnswer() returns (int price) {
        if (price > 0) return uint(price);
    } catch {}

    try secondaryOracle.latestAnswer() returns (int price) {
        if (price > 0) return uint(price);
    } catch {}

    revert("All oracles failed");
}
```

### Detection Checklist
- [ ] Does protocol depend on external contracts?
- [ ] Are there circuit breakers for external failures?
- [ ] Are price bounds checked?
- [ ] Is there graceful degradation?
- [ ] Are external contract upgrades monitored?

---

## 7. Governance Attacks

### Description
Exploits of decentralized governance mechanisms.

### Attack Vectors

**Governance Token Accumulation**:
- Attacker slowly accumulates tokens
- Proposes malicious change
- Votes pass with accumulated power

**Proposal Spam**:
- Submit many proposals
- Exhaust governance resources
- Sneak malicious proposal through

**Time-Lock Bypass**:
- Find way to execute proposals early
- Exploit gap in time-lock implementation

### Mitigation

**Quorum Requirements**:
```solidity
// ✅ Require minimum participation
uint constant QUORUM_VOTES = 100_000e18; // 100k tokens

function executeProposal(uint proposalId) external {
    Proposal storage proposal = proposals[proposalId];
    require(proposal.forVotes >= QUORUM_VOTES, "Quorum not reached");
}
```

**Token Time-Locks**:
```solidity
// ✅ Require tokens locked before voting
mapping(address => uint) public tokenLockTime;
uint constant VOTE_LOCK_DURATION = 7 days;

function lockTokensForVoting() external {
    tokenLockTime[msg.sender] = block.timestamp + VOTE_LOCK_DURATION;
}

function vote(uint proposalId) external {
    require(tokenLockTime[msg.sender] >= proposal.endTime, "Tokens not locked");
}
```

**Execution Delay**:
```solidity
// ✅ Time-lock between passing and execution
uint constant EXECUTION_DELAY = 2 days;

function executeProposal(uint proposalId) external {
    Proposal storage proposal = proposals[proposalId];
    require(proposal.passed, "Not passed");
    require(
        block.timestamp >= proposal.passedAt + EXECUTION_DELAY,
        "Still in timelock"
    );
    // Execute...
}
```

### Detection Checklist
- [ ] Are quorum requirements sufficient?
- [ ] Is there a time-lock between voting and execution?
- [ ] Can governance be DoS'd or spammed?
- [ ] Is voting power snapshot-based?
- [ ] Are there emergency pause mechanisms?

---

## Summary

DeFi protocols face unique challenges beyond standard smart contract security:

1. **Price manipulation** is the #1 risk - use reliable oracles
2. **Flash loans** enable complex attacks - add multi-block requirements
3. **MEV** is unavoidable - add slippage protection and deadlines
4. **Liquidations** must be robust - allow partial liquidations
5. **Yield farming** math must be precise - use proven reward formulas
6. **External dependencies** are risks - add circuit breakers
7. **Governance** can be attacked - use time-locks and quorums

Always consider:
- Economic incentives and game theory
- Composability risks with other protocols
- Extreme market conditions (black swan events)
- Miner/validator behavior (MEV)

---

**Document Version**: 1.0.0
**Last Updated**: 2026-02-25
