# OKX Intent Swap

A batch settlement protocol for decentralized exchange orders with intent-based trading on EVM chains.

## Overview

This protocol enables efficient batch settlement of signed orders with:
- **Intent-based trading**: Users sign orders expressing their trading intent
- **Batch settlement**: Multiple orders settled in a single transaction
- **Flexible fee system**: Support for commission fees, solver fees, and surplus distribution
- **MEV protection**: Solver-mediated execution with price protection
- **EIP-712 Signing**: Typed data signing with domain `OKX Intent Swap` v1.0.0

## Architecture

```
src/
├── Settlement.sol          # Main settlement contract
├── libraries/
│   ├── FeeLib.sol          # Fee calculation & validation logic
│   ├── SettlementTypes.sol # Type definitions & transfer structs
│   ├── OrderLib.sol        # Order encoding/hashing
│   ├── TradeLib.sol        # Trade data structures
│   ├── TransferLib.sol     # Transfer utilities
│   └── InteractionLib.sol  # External call handling
├── mixins/
│   ├── Signing.sol         # Signature verification
│   ├── ReentrancyGuard.sol # Reentrancy protection
│   └── StorageAccessible.sol
└── interfaces/
    ├── IERC20.sol
    ├── ITokenApproveProxy.sol
    └── EIP1271.sol
```

### Settlement Flow

```
settle()
├── Phase 1: Pre-settlement interactions
├── Phase 2: Compute all transfers (validate orders, fees, filledAmount)
├── Phase 3: Pull funds from users (USER -> Settlement/recipients)
├── Phase 4: Execute ToB fromToken fees (Settlement -> fee recipients)
├── Phase 5: Mid-settlement interactions (e.g. swaps)
├── Phase 6: Execute payouts (Settlement -> users/fee recipients)
├── Phase 7: Distribute surplus pool (weighted by execution contribution)
├── Phase 8: Post-settlement interactions
└── Phase 9: Emit trade events
```

## Fee System

| Fee Type | Direction | Fund Flow | Description |
|----------|-----------|-----------|-------------|
| Commission | fromToken/toToken | ToC/ToB | Referral fees (up to 3 entries) |
| Solver Fee | fromToken/toToken | ToC/ToB | Solver compensation |
| Surplus Fee | per-token | per-order cap | Protocol/trimReceiver share of batch surplus |

- **ToC (To Customer)**: User pays fee recipient directly via TokenApproveProxy
- **ToB (To Business)**: Settlement contract pays from pulled funds

### Surplus Distribution
- Distributes remaining token balances after settlement to batch participants
- Weighted by execution contribution (from-side and to-side)

## Integration

For external developers integrating with the Settlement contract (token approval, EIP-712 signing, order construction, settle calldata format), see the [Integration Guide](.claude/skills/integration-guide/SKILL.md).

A TypeScript SDK is also available at [`@okx-intent-swap/sdk-solver`](https://github.com/okxlabs/web3-dex-evm-intent-sdk) — it converts `/solve` API responses into ABI-encoded `settle()` calldata.

## Development

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)

### Build

```shell
forge build
```

### Test

```shell
forge test
```

Run with verbosity:
```shell
forge test -vvv
```

### Format

```shell
forge fmt
```

### Gas Snapshots

```shell
forge snapshot
```

## Testing

The test suite covers:

| Category | Tests |
|----------|-------|
| Basic Flow | Single/multiple trades |
| Fee Processing | Commission, Solver, ToC/ToB modes |
| Surplus Distribution | Multi-token, proportional, trim cap |
| Validation | Expiry, limit price, fee limits, order invalidation |
| Edge Cases | Partial fills, max commission |

Run specific test:
```shell
forge test --match-test test_settle_basicSingleTrade
```

## EIP-712 Domain

The protocol uses the following EIP-712 domain for order signing:

| Field | Value |
|-------|-------|
| name | `OKX Intent Swap` |
| version | `v1.0.0` |
| chainId | Network chain ID |
| verifyingContract | Settlement contract address |

## Security Considerations

- **Reentrancy protection**: `nonReentrant` modifier on `settle()`
- **Signature verification**: EIP-712 typed data with ECDSA, EIP-1271 (smart contract wallets), and PreSign support
- **Commission rate**: Total capped at 3% across all commission entries
- **Surplus fee**: Capped at 50%, with per-order per-side cap of 0.98% (combined theoretical cap ~1.96% if an order participates in both from-side and to-side surplus)
- **TokenApproveProxy**: Interaction with proxy contract forbidden in external calls

## License

LGPL-3.0-only - see [LICENSE](LICENSE)
