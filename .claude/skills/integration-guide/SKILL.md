# Integration Guide — Settlement Contract

## Overview

Helps external developers (solver / frontend / backend) integrate with the Settlement contract. Covers: token approval, EIP-712 signature construction, order structure, settle call format, and common error troubleshooting.

## Trigger Words

`integration-guide`, `how to sign`, `how to settle`, `integration`

## Contract Addresses

All chains deploy at the same Settlement address: `0x25ED72C3f671b626810A6dB597DCFD50F215A423`

| Chain | chainId | Settlement | TokenApprove (user approval target) |
|-------|---------|-----------|-------------------------------------|
| ETH | 1 | 0x25ED72C3f671b626810A6dB597DCFD50F215A423 | 0x40aA958dd87FC8305b97f2BA922CDdCa374bcD7f |
| ARB | 42161 | 0x25ED72C3f671b626810A6dB597DCFD50F215A423 | 0x70cBb871E8f30Fc8Ce23609E9E0Ea87B6b222F58 |
| BASE | 8453 | 0x25ED72C3f671b626810A6dB597DCFD50F215A423 | 0x57df6092665eb6058DE53939612413ff4B09114E |
| BSC | 56 | 0x25ED72C3f671b626810A6dB597DCFD50F215A423 | 0x2c34A2Fb1d0b4f55de51E1d0bDEfaDDce6b7cDD6 |

## Function Selector

```
settle(uint256,address[],uint256[],(uint256,uint256,address,address,uint256,uint256,uint32,bytes32,uint256,uint256,(uint256,address,uint256)[],bytes,(uint256,address,uint256))[],(address,uint256,bytes)[][3],(uint256,address,uint256))
selector: 0xf1c95699
```

---

## 1. Token Approval (First Step)

Users must approve the sell token to **TokenApprove** (not Settlement). See the contract addresses table above for each chain's TokenApprove address.

```typescript
// Approve to TokenApprove, NOT Settlement
await token.approve(tokenApproveAddress, amount);
```

> **Common mistake**: Approving to the wrong address (e.g., Settlement) will cause the transaction to revert due to insufficient allowance.

---

## 2. EIP-712 Signing

### 2.1 Domain Separator

```
EIP712Domain(string name, string version, uint256 chainId, address verifyingContract)
```

| Field | Value |
|-------|-------|
| name | `"OKX Intent Swap"` |
| version | `"v1.0.0"` |
| chainId | Target chain's chainId |
| verifyingContract | Settlement contract address |

### 2.2 Order Type Definition

EIP-712 type string:

```
Order(address fromTokenAddress,address toTokenAddress,address owner,address receiver,uint256 fromTokenAmount,uint256 toTokenAmount,uint32 validTo,bytes32 appData,bytes32 swapMode,bool partiallyFillable,CommissionInfo[] commissionInfos)CommissionInfo(uint256 feePercent,address referrerWalletAddress,uint256 flag)
```

**Note**: Per EIP-712 spec, referenced types (`CommissionInfo`) are appended alphabetically after the primary type.

### 2.3 Order Struct Fields

```solidity
struct Order {
    address fromTokenAddress;   // Sell token
    address toTokenAddress;     // Buy token
    address owner;              // Order owner (signer)
    address receiver;           // Payout recipient; address(0) means same as owner
    uint256 fromTokenAmount;    // Sell amount
    uint256 toTokenAmount;      // Minimum buy amount (user price protection)
    uint32  validTo;            // Expiry timestamp (unix)
    bytes32 appData;            // Application data (freely defined)
    bytes32 swapMode;           // Currently only exactIn supported
    bool    partiallyFillable;  // Currently only false supported (fill-or-kill)
    CommissionInfo[] commissionInfos; // Fee config (max 3 entries)
}

struct CommissionInfo {
    uint256 feePercent;          // Fee rate, 1e9 precision (e.g., 1% = 10_000_000)
    address referrerWalletAddress; // Fee recipient address
    uint256 flag;                // Direction + fund-flow bitmask
}
```

### 2.4 swapMode Values

Currently only exactIn is supported:

```
swapMode = keccak256("exactIn") = 0x39124995febcd74fadbdf9bbad44826dab79bc9478b4965fd0d2381c0d649b2c
```

### 2.5 CommissionInfo Flag Bit Definitions

```
bit 255: FROM_TOKEN_COMMISSION  — Fee deducted from sell token
bit 254: TO_TOKEN_COMMISSION    — Fee deducted from buy token
bit 253: IS_TO_B                — ToB mode (contract collects then pays out); otherwise ToC (user pays directly)
bit 0~252: Business label bits (parsed offchain only, contract ignores)
```

**Constraints**:
- Each CommissionInfo must set exactly one of FROM/TO, not both
- All CommissionInfos in an order must have the same direction (all FROM or all TO)
- All CommissionInfos in an order must have consistent IS_TO_B flags
- Total commission fee rates must be <= 3% (30_000_000 / 1e9)
- Maximum 3 CommissionInfo entries

### 2.6 Signing Flow (TypedData v4)

```typescript
// 1. Construct EIP-712 typed data
const domain = {
  name: "OKX Intent Swap",
  version: "v1.0.0",
  chainId: 1,                    // target chain
  verifyingContract: "0x25ED72C3f671b626810A6dB597DCFD50F215A423"
};

const types = {
  Order: [
    { name: "fromTokenAddress", type: "address" },
    { name: "toTokenAddress", type: "address" },
    { name: "owner", type: "address" },
    { name: "receiver", type: "address" },
    { name: "fromTokenAmount", type: "uint256" },
    { name: "toTokenAmount", type: "uint256" },
    { name: "validTo", type: "uint32" },
    { name: "appData", type: "bytes32" },
    { name: "swapMode", type: "bytes32" },
    { name: "partiallyFillable", type: "bool" },
    { name: "commissionInfos", type: "CommissionInfo[]" }
  ],
  CommissionInfo: [
    { name: "feePercent", type: "uint256" },
    { name: "referrerWalletAddress", type: "address" },
    { name: "flag", type: "uint256" }
  ]
};

const order = {
  fromTokenAddress: "0xA0b8...",    // USDC
  toTokenAddress: "0xC02a...",      // WETH
  owner: userAddress,
  receiver: "0x0000000000000000000000000000000000000000", // same as owner
  fromTokenAmount: "1000000000",    // 1000 USDC (6 decimals)
  toTokenAmount: "400000000000000000", // 0.4 WETH minimum
  validTo: Math.floor(Date.now() / 1000) + 600,  // 10 min
  appData: "0x0000000000000000000000000000000000000000000000000000000000000000",
  swapMode: "0x39124995febcd74fadbdf9bbad44826dab79bc9478b4965fd0d2381c0d649b2c",
  partiallyFillable: false,
  commissionInfos: []               // no fees
};

// 2. Sign
const signature = await signer.signTypedData(domain, types, order);
```

### 2.7 Supported Signing Schemes

| Scheme | flags encoding (bit 5~6) | Description |
|--------|--------------------------|-------------|
| EIP-712 | `0x00` | EOA standard typed data signature |
| eth_sign | `0x20` | EOA `eth_sign` signature |
| EIP-1271 | `0x40` | Contract wallet signature (signature = address + sig bytes) |
| PreSign | `0x60` | On-chain pre-signature (call `setPreSignature` first) |

---

## 3. Order UID

Order UID is a 56-byte unique identifier, tightly packed from three components:

```
orderUID = abi.encodePacked(orderDigest, owner, validTo)
           |--- 32 bytes ---|-- 20 bytes --|-- 4 bytes --|
           Total: 56 bytes
```

- `orderDigest`: EIP-712 struct hash
- `owner`: Order signer address
- `validTo`: Expiry timestamp (uint32)

Users can cancel their own orders via `invalidateOrder(orderUid)`.

---

## 4. Settle Call (Solver Side)

> **Recommended**: Use the [TypeScript SDK](https://github.com/okxlabs/web3-dex-evm-intent-sdk) (`buildSettleCalldata()`) to build calldata. The sections below are a low-level reference for solvers not using the SDK (e.g., Go/Python/Rust implementations).

### 4.1 Function Signature

```solidity
function settle(
    uint256 settleId,                          // Batch unique identifier (from auctionId)
    IERC20[] calldata tokens,                  // Deduplicated token list
    uint256[] calldata clearingPrices,          // 1:1 mapped to tokens
    TradeLib.Data[] calldata trades,            // Trade array (sorted by toTokenAddressIndex ascending)
    InteractionLib.Data[][3] calldata interactions, // [pre, swap, post] external calls
    SettlementTypes.SurplusFeeInfo calldata surplusFeeInfo
) external
```

Selector: `0xf1c95699`

### 4.2 Key Constraints

- **Trades ordering**: Must be sorted by `toTokenAddressIndex` in non-decreasing order
- **Clearing price invariant**: `fromTokenAmount * fromPrice >= toTokenAmount * toPrice`
- **Interaction target**: Must not be tokenApproveProxy
- **SurplusFeeInfo**: `feePercent` <= 50% (500_000_000 / 1e9)

For full struct definitions (`Trade`, `Interaction`, `SurplusFeeInfo`, flags encoding), see the [Settlement ABI](https://github.com/okxlabs/web3-dex-evm-intent-sdk/blob/main/packages/contracts/src/abis/Settlement.abi.json) or the contract source at `src/Settlement.sol`.

---

## 5. Pre-Signing (PreSign)

For contract wallets or scenarios where EIP-712 signing is not possible:

```solidity
// 1. User submits on-chain pre-signature
settlement.setPreSignature(orderUid, true);

// 2. Solver submits settle with PreSign scheme
// flags = 0x60, signature = abi.encodePacked(ownerAddress)
```

To revoke a pre-signature:

```solidity
settlement.setPreSignature(orderUid, false);
```

---

## 6. Order Cancellation

Users can cancel their own orders at any time:

```solidity
settlement.invalidateOrder(orderUid);
```

After cancellation, `filledAmount[orderUid]` is set to `type(uint256).max`, permanently invalidating the order.

---

## 7. Common Errors

| Error Message | Cause | Solution |
|---------------|-------|----------|
| `not a solver` | Caller not in solver whitelist | Contact owner to call `addSolver` |
| `order expired` | `validTo < block.timestamp` | Check order expiry time |
| `owner mismatch` | Recovered signer does not match order.owner | Verify signature parameters match the order |
| `limit price not respected` | Clearing prices violate user's limit price | Adjust clearingPrices |
| `order filled` | Order already fully filled | Check `filledAmount` |
| `order invalidated` | Order cancelled by user | Order cannot be used again |
| `toTokenAmount not respected` | Net payout after all fees < signed toTokenAmount | Check fee config and clearing prices |
| `forbidden interaction` | Interaction target is tokenApproveProxy | Cannot call approveProxy directly |
| `trades not ordered by toToken` | Trades not sorted by toTokenAddressIndex | Re-sort trades array |
| `invalid surplus fee percent` | surplusFeeInfo.feePercent > 50% | Check surplus fee config |
| `commission percent too high` | Total commission rate > 3% | Reduce commission rates |
| `mixed commission directions` | FROM/TO directions inconsistent within an order | Unify all CommissionInfo directions |
| `invalid ecdsa signature` | Invalid ECDSA signature | Check signing process and parameters |
| `invalid eip1271 signature` | Contract wallet isValidSignature returned invalid value | Check contract wallet implementation |

---

## 8. Usage

```bash
# Generate full integration documentation
/integration-guide

# Signing section only
/integration-guide --signing

# Generate signing examples for a specific language
/integration-guide --example typescript
/integration-guide --example python
/integration-guide --example go
```
