# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

OKX Intent Swap — an EVM batch settlement protocol for intent-based decentralized trading. Users sign EIP-712 typed orders expressing swap intent; authorized solvers batch-settle multiple orders in a single transaction via `Settlement.settle()`.

## Build & Test Commands

### Solidity (Foundry)

```bash
forge build                                              # Compile contracts
forge test                                               # Run all tests
forge test -vvv                                          # Verbose output
forge test --match-test test_settle_basicSingleTrade     # Single test
forge fmt                                                # Format Solidity
forge snapshot                                           # Gas snapshots
```

### Local Deployment (Anvil)

```bash
anvil                                                    # Start local node
forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
```

### SDK (TypeScript MonoRepo)

```bash
cd sdk
pnpm install                # Install dependencies
pnpm build                  # Build all packages (Turbo)
pnpm test                   # Run all tests (Jest)
pnpm typecheck              # TypeScript type checking
pnpm lint                   # Linting
pnpm format                 # Prettier format
pnpm format:check           # Check format
pnpm clean                  # Clean all packages
```

### E2E Integration Test

```bash
./scripts/sdk-e2e-anvil.sh  # Full pipeline: Anvil → deploy → build SDK → E2E test
```

## Architecture

### Settlement Contract (src/Settlement.sol)

The `settle()` function executes 9 sequential phases:

1. Pre-swap interactions
2. Compute all transfers (validate orders, compute fees, build transfer arrays)
3. Pull funds from users via TokenApproveProxy
4. Execute ToB fromToken fees
5. Swap interactions (external DEX calls)
6. Execute payouts to users and fee recipients
7. Distribute surplus pool (execution-weighted proportional allocation)
8. Post-settlement interactions (self-calls only, e.g. storage cleanup via `freeFilledAmountStorage`)
9. Emit Trade events

### Key Libraries

| Library | Role |
|---------|------|
| `OrderLib` | EIP-712 order encoding, hashing, UID packing. OrderLib.Data is the canonical order struct |
| `FeeLib` | Fee validation and computation. Enforces COMMISSION_MAX_TOTAL_PERCENT (3%), MAX_COMMISSION_ENTRIES (3) |
| `TradeLib` | Trade data struct with packed `flags` field encoding swapMode + partiallyFillable + signing scheme |
| `SettlementTypes` | Shared structs: FeeTransfer, TradeInfo, SurplusFeeInfo, SettleConfig, SettleResult |
| `TransferLib` | Safe ERC20 + native ETH transfers |
| `InteractionLib` | Arbitrary external call execution (with TokenApproveProxy call forbidden) |

### Fee System

Three fee types, each with direction (fromToken/toToken) and fund flow (ToC/ToB):

- **Commission** — referral fees, capped at 3% total across max 3 entries
- **Solver Fee** — solver compensation, must match commission direction
- **Surplus Fee** — protocol share of excess execution, per-order cap 0.98% (QUOTE_IMPROVEMENT_FEE_CAP_PERCENT)

Flag bits in `CommissionInfo.flag`: `FROM_TOKEN_COMMISSION (1<<255)`, `TO_TOKEN_COMMISSION (1<<254)`, `IS_TO_B (1<<253)`.

### Signature Verification (src/mixins/Signing.sol)

Supports three schemes via `TradeLib.flags`:
- **EIP-712** (default) — typed data signing with domain `{name: "OKX Intent Swap", version: "v1.0.0", chainId, verifyingContract}`
- **EIP-1271** — smart contract wallet signatures (Gnosis Safe, etc.)
- **PreSign** — on-chain pre-approval via `setPreSignature()`

### SDK Package Dependency Graph

```
@intentswap/sdk (main entry, re-exports everything)
├── sdk-trading (TradingSdk high-level API)
│   ├── sdk-order-signing (EIP-712 order signing)
│   ├── sdk-contracts (ABI + TypeScript bindings)
│   ├── sdk-config (chain addresses, constants)
│   └── sdk-common (shared types)
└── sdk-ethers-v5-adapter (provider adapter)
```

Build order matters: `common → config → contracts → order-signing → trading → sdk`.
Turbo handles this automatically via `pnpm build`.

## Compiler Configuration

- Solidity 0.8.17 (pinned, `auto_detect_solc = false`)
- Optimizer: enabled, 200 runs, `via_ir = true` (required to avoid "Stack too deep" in Settlement)
- OpenZeppelin remapping: `@openzeppelin/=lib/openzeppelin-contracts/`

## Code Conventions

- Comments in English
- Settlement.sol follows strict phase separation: `_computeXxx()` (pure computation) vs `_executeXxx()` (state changes/transfers)
- Fee precision: 1e9 (COMMISSION_DENOM). A feePercent of 30_000_000 = 3%
- Order UIDs: packed as `abi.encodePacked(OrderLib.hash(order), owner, validTo)`
