# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

### Smart Contracts (Foundry)

```bash
forge build
forge test
forge test -vvv                                # Verbose test output
forge test --match-test test_settle_basicSingleTrade  # Run a single test
forge fmt                                      # Format Solidity
forge snapshot                                 # Gas snapshots
```

### TypeScript SDK (pnpm monorepo under `sdk/`)

```bash
cd sdk
pnpm install       # Install dependencies
pnpm build         # Build all packages (via Turbo)
pnpm test          # Run Jest tests
pnpm typecheck     # TypeScript type checking
pnpm lint          # Lint
pnpm format        # Format with Prettier
pnpm format:check  # Check formatting
pnpm clean         # Remove node_modules and build artifacts
```

### End-to-End Testing

```bash
./scripts/sdk-e2e-anvil.sh   # Automated: starts Anvil, deploys, builds SDK, runs E2E
```

Manual E2E (three terminals):
```bash
# Terminal 1
anvil

# Terminal 2
forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast

# Terminal 3
cd sdk && pnpm build
cd examples/nodejs-ethers5 && bun run build && bun dist/e2e-settle.js
```

## Architecture

### Smart Contracts

The protocol implements batch settlement of signed EIP-712 orders. `Settlement.sol` is the sole entry point; all complex logic is split into libraries under `src/libraries/` and composable behaviors under `src/mixins/`.

**Settlement flow** (`settle()` in [src/Settlement.sol](src/Settlement.sol)):
1. Pre-swap interactions
2. Compute all transfers (pure, no side effects except `filledAmount`)
3. Pull funds from users via TokenApproveProxy
4. Execute ToB fromToken fees
5. Swap interactions
6. Execute payouts
7. Post-swap interactions
8. Distribute surplus

**Function naming convention** enforced throughout `Settlement.sol`:
- `_computeXxx()` — pure calculation, no external calls or state writes (except `filledAmount`)
- `_executeXxx()` — performs actual transfers/calls
- `_buildXxx()` — array construction helpers

**Fee system** — three fee types, two fund-flow directions:
- `ToC` (To Customer): user pays directly via TokenApproveProxy at pull time
- `ToB` (To Business): settlement contract pays from already-pulled funds
- Commission fees capped at **3% total per order** (max 3 entries)
- Surplus fee capped at **50%**

**Key libraries:**
- [src/libraries/OrderLib.sol](src/libraries/OrderLib.sol) — EIP-712 order hash/encoding
- [src/libraries/FeeLib.sol](src/libraries/FeeLib.sol) — fee calculation
- [src/libraries/TradeLib.sol](src/libraries/TradeLib.sol) — trade data structures
- [src/libraries/SettlementTypes.sol](src/libraries/SettlementTypes.sol) — shared type definitions
- [src/mixins/Signing.sol](src/mixins/Signing.sol) — EIP-712 + EIP-1271 + PreSign + eth_sign

**Foundry config notes** ([foundry.toml](foundry.toml)):
- Solidity pinned to `0.8.17` (`auto_detect_solc = false`)
- `via_ir = true` is required to avoid "Stack too deep" in Settlement.sol
- OpenZeppelin imported via git submodule: `@openzeppelin/=lib/openzeppelin-contracts/`
- Deployment artifacts written to `./deployments/` (used by SDK E2E tests)

### TypeScript SDK

Monorepo under `sdk/` managed with pnpm workspaces and Turbo. All packages are under `sdk/packages/` and published as `@intentswap/*`.

| Package | Role |
|---------|------|
| `sdk-common` | Core types, constants |
| `sdk-config` | Chain IDs, contract addresses (`packages/config/src/contracts.ts`) |
| `sdk-contracts` | Contract ABIs and TypeScript bindings |
| `sdk-order-signing` | EIP-712 signing (`OrderSigningUtils`) |
| `sdk-trading` | High-level `TradingSdk` class |
| `sdk-ethers-v5-adapter` | Ethers v5 provider adapter |
| `sdk` | Re-exports all of the above |

**EIP-712 domain:**
```
name: "OKX Intent Swap"
version: "v1.0.0"
chainId: <network chain id>
verifyingContract: <Settlement contract address>
```

After deploying to a new chain, update `sdk/packages/config/src/contracts.ts`.
