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

## SDK

A TypeScript SDK is available for interacting with the protocol. See [sdk/README.md](sdk/README.md) for details.

```bash
pnpm add @intentswap/sdk ethers@^5.7.0
```

Quick example:

```typescript
import { TradingSdk, EthersV5Adapter, OrderKind, SupportedChainId } from '@intentswap/sdk';
import { ethers } from 'ethers';

const adapter = new EthersV5Adapter({ provider, signer: wallet });
const sdk = new TradingSdk({ chainId: SupportedChainId.MAINNET, appCode: 'my-app' }, adapter);

const signedOrder = await sdk.createOrder({
  swapMode: OrderKind.EXACT_IN,
  fromTokenAddress: '0x...',
  toTokenAddress: '0x...',
  fromTokenAmount: ethers.utils.parseEther('1').toBigInt(),
  toTokenAmount: ethers.utils.parseUnits('1000', 6).toBigInt(),
});
```

## E2E Testing

Run the full end-to-end test with local Anvil:

```bash
./scripts/sdk-e2e-anvil.sh
```

This script will:
1. Install Bun (if not present)
2. Start Anvil local node
3. Deploy contracts to Anvil
4. Build the SDK
5. Run the E2E test with `cast run` trace output

### Manual Setup

```bash
# Terminal 1: Start Anvil
anvil

# Terminal 2: Deploy contracts
forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast

# Terminal 3: Build and run SDK E2E
cd sdk && pnpm build
cd examples/nodejs-ethers5 && bun run build && bun dist/e2e-settle.js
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

- Reentrancy protection via `nonReentrant` modifier
- Signature verification (EIP-712, EIP-1271, PreSign)
- Commission rate capped at 3%
- Surplus fee capped at 50%
- TokenApproveProxy interaction forbidden

## License

LGPL-3.0-or-later
