# Web3 DEX EVM Intent Swap

A batch settlement protocol for decentralized exchange orders with intent-based trading.

## Overview

This protocol enables efficient batch settlement of signed orders with:
- **Intent-based trading**: Users sign orders expressing their trading intent
- **Batch settlement**: Multiple orders settled in a single transaction
- **Flexible fee system**: Support for commission fees, solver fees, and surplus distribution
- **MEV protection**: Solver-mediated execution with price protection

## Architecture

```
src/
├── Settlement.sol          # Main settlement contract
├── libraries/
│   ├── FeeLib.sol          # Fee calculation logic
│   ├── SettlementTypes.sol # Type definitions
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
    └── Authentication.sol
```

### Settlement Flow

```
settle()
├── Phase 1: Pre-swap interactions
├── Phase 2: Compute all transfers
├── Phase 3: Pull funds from users
├── Phase 4: Execute ToB fromToken fees
├── Phase 5: Swap interactions
├── Phase 6: Execute payouts
├── Phase 7: Post-swap interactions
└── Phase 8: Distribute surplus
```

## Fee System

| Fee Type | Direction | Fund Flow | Description |
|----------|-----------|-----------|-------------|
| Commission | fromToken/toToken | ToC/ToB | Referral fees |
| Solver Fee | fromToken/toToken | ToC/ToB | Solver compensation |
| Surplus Fee | toToken | - | Protocol/trimReceiver share |

- **ToC (To Customer)**: User pays directly via TokenApproveProxy
- **ToB (To Business)**: Settlement contract pays from pulled funds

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
| Fee Processing | Commission, Solver, ToC/ToB |
| Surplus Distribution | Multi-token, proportional |
| Validation | Expiry, limit price, fee limits |
| Edge Cases | Partial fills, max commission |

Run specific test:
```shell
forge test --match-test test_settle_basicSingleTrade
```

## Security Considerations

- Reentrancy protection via `nonReentrant` modifier
- Signature verification (EIP-712, EIP-1271, PreSign)
- Commission rate capped at 3%
- Surplus fee capped at 50%
- TokenApproveProxy interaction forbidden

## License

LGPL-3.0-or-later
