# Contract Design Document Template

This template guides you in creating a `design.md` for your project. A well-written design document is **essential** for Phase 1 (Logic Review) of the security audit.

> **Why this matters**: Without a design document, auditors cannot verify if your code does what you *intended*. They can only check for known vulnerability patterns, missing the unique logic bugs in your specific protocol.

---

## 1. Project Overview

### 1.1 Purpose
*What problem does this contract/protocol solve?*

**Example**:
```markdown
OKX Intent Swap enables gasless, batch settlement of user swap intents. Users sign
EIP-712 orders off-chain, and a solver executes them on-chain in a single atomic
transaction.
```

### 1.2 Key Actors
*Who interacts with the system and what are their roles?*

**Example**:
```markdown
- **Users**: Sign swap intents off-chain
- **Solvers**: Execute batches of user orders on-chain
- **Liquidity Providers**: Provide liquidity to fulfil swaps (e.g., DEXs, RFQ makers)
- **Fee Recipients**: Receive protocol and solver fees
- **Admin**: Can pause contract in emergencies (optional)
```

### 1.3 Trust Assumptions
*What do we trust/not trust? Critical for security review.*

**Example**:
```markdown
**Trusted**:
- Admin address (multi-sig controlled)
- Deployed swap implementations (UniswapV3, etc.)
- EIP-712 signature verification

**Not Trusted**:
- User-provided orders (must validate all fields)
- External token contracts (use SafeERC20)
- Interaction contracts provided in orders (can be malicious)
- Solver behavior (incentivized but not trusted)
```

### 1.4 Out of Scope
*What is explicitly NOT covered by this design?*

**Example**:
```markdown
- Off-chain order matching and RFQ mechanisms
- Solver incentive optimization
- Front-end user experience
- Token listing and whitelisting
```

---

## 2. Core Functionality

### 2.1 Main Functions
*For each important function, specify:*

#### Function: `functionName()`

**Purpose**: What should this function do?

**Preconditions**: What must be true before calling?
- Condition 1
- Condition 2

**Postconditions**: What must be true after calling?
- State change 1
- State change 2

**Access Control**: Who can call this?
- `public` / `external` / `internal`
- Access modifier: `onlyOwner`, `whenNotPaused`, etc.

**Example**:
```markdown
#### Function: `settle(Order[] calldata orders, Trade[] calldata trades)`

**Purpose**: Atomically execute a batch of user orders

**Preconditions**:
- All orders have valid EIP-712 signatures
- Orders are not expired (deadline check)
- Orders are not already fully filled
- Contract is not paused

**Postconditions**:
- User tokens are transferred to settlement contract
- Swaps are executed via specified interactions
- Output tokens are sent to users
- Fees are distributed to recipients
- `filledAmount` is updated for each order
- Surplus (if any) is distributed

**Access Control**: `external` - anyone can call (permissionless settlement)

**Atomicity**: MUST be all-or-nothing. If any step fails, entire transaction reverts.
```

### 2.2 State Variables
*Key state variables and their purpose*

**Example**:
```markdown
- `mapping(bytes32 => uint256) public filledAmount`: Tracks filled amount per order hash
- `address public tokenApproveProxy`: Trusted proxy for pulling user tokens
- `bool public paused`: Emergency pause flag
- `bytes32 public DOMAIN_SEPARATOR`: EIP-712 domain separator for signature verification
```

### 2.3 Events
*Important events and when they're emitted*

**Example**:
```markdown
- `OrderFilled(bytes32 indexed orderHash, address indexed user, uint256 fillAmount)`: Emitted when order is filled
- `FeePaid(address indexed recipient, address token, uint256 amount)`: Emitted for each fee payment
```

---

## 3. State Machine (if applicable)

*Define the states your contract can be in and valid transitions*

### 3.1 States
```markdown
- **Active**: Normal operation
- **Paused**: Emergency pause active, no settlements allowed
```

### 3.2 State Transitions
```markdown
Active -> Paused: `pause()` called by admin
Paused -> Active: `unpause()` called by admin
```

### 3.3 Invariants
*What must ALWAYS be true, regardless of state?*

**Example**:
```markdown
1. `filledAmount[orderHash] <= order.fromAmount` (never overfill)
2. Sum of fees never exceeds available funds
3. User never receives less than `minToAmount` specified in order
4. No reentrancy during settlement
```

---

## 4. Economic Model

### 4.1 Fee Structure
*How are fees calculated and collected?*

**Example**:
```markdown
**Commission Fees**:
- Type: ToC (To Customer - user pays) or ToB (To Business - contract pays from pulled funds)
- Cap: Maximum 3% total across all commission fees per order
- Structure: Up to 3 fee entries per order, each with (recipient, rate, type)

**Surplus Fees**:
- When actual output > expected output
- Surplus split: User gets at least 50%, fee recipients get up to 50%
- Calculated after all swaps complete
```

### 4.2 Incentives
*What incentivizes good behavior? What prevents bad behavior?*

**Example**:
```markdown
**Solver Incentives**:
- Earn fees by executing orders efficiently
- Reputation system (off-chain) incentivizes honest behavior
- Can be anyone (permissionless)

**User Protection**:
- `minToAmount` prevents sandwich attacks
- `deadline` prevents stale order execution
- Atomic settlement: all-or-nothing
```

### 4.3 Attack Cost Analysis
*How much would common attacks cost?*

**Example**:
```markdown
- **Front-running**: Mitigated by `minToAmount` slippage protection
- **Sandwich attacks**: User can set tight slippage bounds
- **Fake tokens**: User signs specific token addresses, cannot be changed
- **Fee manipulation**: Hard-coded 3% and 50% caps enforced on-chain
```

---

## 5. Technical Details

### 5.1 Call Flow
*Describe the sequence of operations for main functions*

**Example for `settle()`**:
```markdown
1. **Pre-swap interactions**: Execute user-specified pre-swap logic
2. **Compute transfers**: Calculate all token movements (pure, no side effects except filledAmount)
3. **Pull funds**: Transfer user tokens to settlement contract via TokenApproveProxy
4. **Execute ToB fees**: Pay business fees from pulled funds
5. **Swap interactions**: Execute actual swaps via DEXs/RFQ
6. **Execute payouts**: Send output tokens to users
7. **Post-swap interactions**: Execute user-specified post-swap logic
8. **Distribute surplus**: Calculate and distribute surplus if any

Note: Steps are strictly ordered. Compute before execute. State before external calls.
```

### 5.2 External Calls
*What external contracts are called? In what order?*

**Example**:
```markdown
1. **TokenApproveProxy**: `pull(token, from, to, amount)` - pull user tokens
2. **ERC20 tokens**: `transfer()`, `transferFrom()` - token movements
3. **Swap implementations**: Via `delegatecall` or `call` to perform swaps
4. **User-specified interactions**: Can call arbitrary contracts (untrusted)

**Reentrancy Risks**: Interactions (pre/swap/post) allow reentrancy, but:
- State is updated before critical external calls (CEI pattern)
- Atomic settlement ensures consistency
- No vulnerable state reads during external calls
```

### 5.3 Computation vs Execution
*Which functions compute vs execute? (Important pattern)*

**Example**:
```markdown
**_computeXxx() functions** (pure, no side effects except filledAmount):
- `_computeTransfers()`: Calculate all token movements
- `_computeSurplus()`: Calculate surplus distribution
- No external calls, no storage writes (except filledAmount tracking)

**_executeXxx() functions** (perform actual actions):
- `_executePull()`: Actually pull tokens
- `_executePayouts()`: Actually send tokens
- `_executeInteractions()`: Actually call external contracts

This separation ensures:
1. All calculations done before execution (easier to audit)
2. Clear separation of concerns
3. Prevents accidental state changes during calculation
```

### 5.4 Edge Cases
*Boundary conditions and special cases*

**Example**:
```markdown
- **Zero amounts**: Skip processing, don't revert
- **Max uint256**: Check for overflow in fee calculations
- **Empty arrays**: Valid, just no-op
- **Duplicate orders**: Allowed, each tracked by unique hash
- **Partial fills**: Supported via filledAmount tracking
- **Token with transfer fees**: Handled by checking actual received amount
- **ERC777 callback tokens**: Reentrancy guard or CEI pattern protects
- **Failed interactions**: Entire settlement reverts (atomic)
```

---

## 6. Security Requirements

### 6.1 Access Control
```markdown
- `settle()`: permissionless (anyone can call)
- `pause()`: only admin
- `unpause()`: only admin
- `setTokenApproveProxy()`: only admin, only once (immutable after deployment)
```

### 6.2 Validation Requirements
*What MUST be validated?*

```markdown
**Order Validation**:
- [ ] Valid EIP-712 signature
- [ ] Not expired (deadline)
- [ ] Not overfilled (filledAmount check)
- [ ] Non-zero addresses
- [ ] Fee rates within caps

**Trade Validation**:
- [ ] Matches order specifications
- [ ] Output amount >= minToAmount
- [ ] All token addresses are valid contracts
```

### 6.3 Failure Modes
*How should the system behave when things go wrong?*

```markdown
- **Invalid signature**: Revert transaction
- **Expired order**: Revert transaction
- **Insufficient output**: Revert transaction (slippage protection)
- **External call failure**: Revert entire settlement (atomic)
- **Emergency**: Admin can pause contract
```

---

## 7. Gas Optimization Goals

*What are the gas optimization priorities?*

**Example**:
```markdown
1. Batch processing: Multiple orders in one transaction
2. Efficient storage: Minimal storage writes
3. Computation optimization: Calculate once, reuse results
4. No redundant checks: Trust computed values

**Trade-offs**: Prioritize security over gas savings
```

---

## 8. Integration Points

### 8.1 External Protocols
*What external protocols/standards are integrated?*

**Example**:
```markdown
- **EIP-712**: Typed structured data signing
- **EIP-1271**: Smart contract signature validation
- **ERC20**: Token standard
- **Uniswap V3**: Swap execution
- **TokenApproveProxy**: Unified token approval
```

### 8.2 Deployment Configuration
*What needs to be configured at deployment?*

**Example**:
```markdown
- Network chain ID (for EIP-712 domain separator)
- TokenApproveProxy address
- Admin address (multi-sig)
- Initial paused state (usually false)
```

---

## 9. Testing Requirements

### 9.1 Unit Tests
*What should be tested in isolation?*

```markdown
- [ ] Order signature verification
- [ ] Fee calculation with various rates
- [ ] Surplus distribution logic
- [ ] filledAmount tracking
- [ ] Access control (pause/unpause)
```

### 9.2 Integration Tests
*What should be tested end-to-end?*

```markdown
- [ ] Full settlement flow with real DEXs
- [ ] Multiple orders in single batch
- [ ] Partial fills and re-fills
- [ ] Token with transfer fees
- [ ] ERC777 callback tokens
- [ ] Failed interactions (should revert)
```

### 9.3 Edge Case Tests
```markdown
- [ ] Zero amounts
- [ ] Max uint256 values
- [ ] Deadline exactly at block.timestamp
- [ ] Order filled exactly to capacity
- [ ] Empty arrays
```

### 9.4 Negative Tests
*What should fail?*

```markdown
- [ ] Invalid signature
- [ ] Expired order
- [ ] Overfilled order
- [ ] Fees exceeding caps
- [ ] Output less than minToAmount
```

---

## 10. Upgrade and Migration Plan (if applicable)

*Is the contract upgradeable? What's the migration strategy?*

**Example**:
```markdown
**Upgradeability**: No proxy pattern (immutable contracts)

**Migration Path**:
1. Deploy new version
2. Announce deprecation of old version
3. Users re-sign orders for new contract
4. No automatic migration needed (no locked funds)

**Emergency Plan**:
- Pause old contract if critical bug found
- Deploy fixed version
- Users migrate orders
```

---

## 11. Audit Focus Areas

*Where should auditors pay extra attention?*

**Example**:
```markdown
1. **Signature verification**: EIP-712, EIP-1271, replay protection
2. **Fee calculation**: Caps enforcement, overflow protection
3. **Reentrancy**: Interactions allow external calls
4. **Atomicity**: All-or-nothing settlement guarantee
5. **Token handling**: SafeERC20, fee-on-transfer tokens
6. **Access control**: Who can do what
7. **State consistency**: filledAmount tracking
```

---

## 12. Known Limitations

*What are accepted trade-offs or known issues?*

**Example**:
```markdown
- **MEV exposure**: Solvers can extract MEV, but users protected by slippage bounds
- **Gas costs**: Batch processing is cheaper than individual, but still uses gas
- **Order cancellation**: No on-chain cancellation, use nonce/deadline instead
- **Token compatibility**: Some exotic tokens may not work (e.g., rebase tokens)
```

---

## Example: Settlement.sol Design Summary

*Put it all together for your main contract*

```markdown
# Settlement.sol Design

## Purpose
Atomically execute batches of user swap intents with EIP-712 signatures.

## Core Guarantee
**Atomicity**: 8-step settlement process is all-or-nothing. Any failure reverts entire transaction.

## Key Invariants
1. `filledAmount[orderHash] <= order.fromAmount` (never overfill)
2. User receives >= `minToAmount` (slippage protection)
3. Commission fees <= 3% total per order
4. Surplus fee <= 50% of surplus

## Critical Functions
1. `settle(orders, trades)` - Main entry point, permissionless
2. `_computeTransfers()` - Pure calculation of all token movements
3. `_executePayouts()` - Actual token transfers to users

## Trust Model
- Trust: Admin (pause), TokenApproveProxy, EIP-712 signatures
- Don't trust: User input, external tokens, interaction contracts, solvers

## Audit Focus
1. Signature validation (replay, expiry, forgery)
2. Fee cap enforcement
3. Reentrancy via interactions
4. Atomicity guarantee
5. Token handling edge cases
```

---

## Tips for Writing a Good Design Document

1. **Be specific**: "Fees are capped" → "Commission fees capped at 3% per order"
2. **Include examples**: Show concrete numbers and scenarios
3. **State invariants**: What must ALWAYS be true?
4. **Document trade-offs**: Why did you choose this approach?
5. **Update regularly**: Keep design in sync with code
6. **Think like an attacker**: What would you exploit?
7. **Explain "why"**, not just "what": Help auditors understand intent

---

**Document Version**: 1.0.0
**Last Updated**: 2026-02-25

---

**Next Steps**: Use this template to write `design.md` for your project, then run:
```bash
/review-contract src/ --design design.md
```
