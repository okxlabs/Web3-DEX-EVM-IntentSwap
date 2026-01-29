/**
 * Core types for IntentSwap SDK
 * These types mirror the Solidity structs in the Settlement contract
 */

/**
 * Order kind - sell or buy
 */
export enum OrderKind {
  SELL = 'sell',
  BUY = 'buy',
}

/**
 * Order kind as bytes32 hash (matching Solidity constants)
 */
export const ORDER_KIND_HASH = {
  [OrderKind.SELL]: '0xf3b277728b3fee749481eb3e0b3b48980dbbab78658fc419025cb16eee346775',
  [OrderKind.BUY]: '0x6ed88e868af0a1983e3886d5f3e95a2fafbd6c3450bc229e27342283dc429ccc',
} as const;

/**
 * Signing scheme used for order validation
 */
export enum SigningScheme {
  /**
   * EIP-712 typed data signing
   */
  EIP712 = 0,
  /**
   * eth_sign message signing
   */
  ETH_SIGN = 1,
  /**
   * EIP-1271 smart contract signature
   */
  EIP1271 = 2,
  /**
   * Pre-signed order stored on-chain
   */
  PRE_SIGN = 3,
}

/**
 * Commission info flags - bit positions
 */
export const CommissionFlags = {
  /** Bit 255: Commission is taken from fromToken */
  FROM_TOKEN_COMMISSION: 1n << 255n,
  /** Bit 254: Commission is taken from toToken */
  TO_TOKEN_COMMISSION: 1n << 254n,
  /** Bit 253: ToB mode - Settlement pays fees instead of user */
  IS_TO_B: 1n << 253n,
} as const;

/**
 * Commission configuration signed by the user as part of the order
 * Mirrors OrderLib.CommissionInfo
 */
export interface CommissionInfo {
  /** Commission rate in 1e9 precision (decimal 9). Max 3% total per order */
  feeBps: bigint;
  /** Commission receiver address */
  referAddress: string;
  /** Compact bitmask (direction + fund-flow + offchain labels) */
  flag: bigint;
}

/**
 * Complete order data structure
 * Mirrors OrderLib.Data
 */
export interface Order {
  /** Token to sell */
  fromTokenAddress: string;
  /** Token to buy */
  toTokenAddress: string;
  /** Receiver of trade proceeds (address(0) = same as owner) */
  receiver: string;
  /** Amount of fromToken to sell */
  fromAmount: bigint;
  /** Minimum amount of toToken to receive */
  toAmount: bigint;
  /** Order expiry timestamp (unix seconds) */
  validTo: number;
  /** Application-specific data (bytes32) */
  appData: string;
  /** Order kind - sell or buy */
  kind: OrderKind;
  /** Whether order can be partially filled */
  partiallyFillable: boolean;
  /** Commission configurations */
  commissionInfos: CommissionInfo[];
}

/**
 * Order with EIP-712 typed data format for signing
 */
export interface OrderForSigning {
  fromTokenAddress: string;
  toTokenAddress: string;
  receiver: string;
  fromAmount: string;
  toAmount: string;
  validTo: number;
  appData: string;
  kind: string;
  partiallyFillable: boolean;
  commissionInfos: CommissionInfoForSigning[];
}

/**
 * CommissionInfo with string format for EIP-712 signing
 */
export interface CommissionInfoForSigning {
  feeBps: string;
  referAddress: string;
  flag: string;
}

/**
 * Solver fee configuration
 * Mirrors TradeLib.SolverFeeInfo
 */
export interface SolverFeeInfo {
  /** Fee rate in basis points */
  feeBps: bigint;
  /** Solver address */
  solverAddr: string;
  /** Direction + fund-flow flag */
  flag: bigint;
}

/**
 * Trade data for batch settlement
 * Mirrors TradeLib.Data
 */
export interface Trade {
  /** Index of fromToken in tokens array */
  fromTokenIndex: number;
  /** Index of toToken in tokens array */
  toTokenIndex: number;
  /** Receiver of trade proceeds */
  receiver: string;
  /** Amount of fromToken */
  fromAmount: bigint;
  /** Amount of toToken */
  toAmount: bigint;
  /** Order expiry timestamp */
  validTo: number;
  /** Application-specific data */
  appData: string;
  /** Encoded flags (kind, partiallyFillable, signingScheme) */
  flags: bigint;
  /** Executed amount for partial fills */
  executedAmount: bigint;
  /** Commission configurations */
  commissionInfos: CommissionInfo[];
  /** Order signature */
  signature: string;
  /** Solver fee configuration */
  solverFeeInfo: SolverFeeInfo;
}

/**
 * Signed order with signature and UID
 */
export interface SignedOrder {
  /** The order data */
  order: Order;
  /** Order signature */
  signature: string;
  /** Signing scheme used */
  signingScheme: SigningScheme;
  /** Order unique identifier (56 bytes) */
  uid: string;
  /** Order digest (EIP-712 hash) */
  orderDigest: string;
  /** Owner address (recovered from signature) */
  owner: string;
}

/**
 * Order parameters for creating a new order
 */
export interface OrderParameters {
  /** Token to sell */
  fromTokenAddress: string;
  /** Token to buy */
  toTokenAddress: string;
  /** Receiver of trade proceeds (optional, defaults to signer) */
  receiver?: string;
  /** Amount of fromToken to sell */
  fromAmount: bigint;
  /** Minimum amount of toToken to receive */
  toAmount: bigint;
  /** Order expiry timestamp (optional, defaults to 30 minutes) */
  validTo?: number;
  /** Application-specific data (optional) */
  appData?: string;
  /** Order kind (optional, defaults to SELL) */
  kind?: OrderKind;
  /** Whether order can be partially filled (optional, defaults to false) */
  partiallyFillable?: boolean;
  /** Commission configurations (optional) */
  commissionInfos?: CommissionInfo[];
}

/**
 * Interaction for external calls during settlement
 * Mirrors InteractionLib.Data
 */
export interface Interaction {
  /** Target contract address */
  target: string;
  /** ETH value to send */
  value: bigint;
  /** Calldata to execute */
  callData: string;
}

/**
 * Transfer data
 * Mirrors TransferLib.Data
 */
export interface Transfer {
  /** Account address */
  account: string;
  /** Token address */
  token: string;
  /** Amount to transfer */
  amount: bigint;
}

/**
 * Surplus fee distribution configuration
 * Mirrors SettlementTypes.SurplusFeeInfo
 */
export interface SurplusFeeInfo {
  /** Surplus fee rate (max 50%) */
  feeBps: bigint;
  /** Protocol fee recipient */
  trimReceiver: string;
  /** Flag */
  flag: bigint;
}
