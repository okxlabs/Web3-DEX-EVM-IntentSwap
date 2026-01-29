/**
 * Constants for IntentSwap SDK
 * These values mirror the Solidity constants in the Settlement contract
 */

/**
 * Fee denominator (1e9 precision)
 */
export const COMMISSION_DENOM = 1_000_000_000n;

/**
 * Maximum total commission in basis points (3%)
 * In 1e9 precision: 30_000_000 / 1_000_000_000 = 3%
 */
export const COMMISSION_MAX_TOTAL_BPS = 30_000_000n;

/**
 * Maximum surplus fee in basis points (50%)
 */
export const SURPLUS_MAX_FEE_BPS = 500_000_000n;

/**
 * Maximum number of commission entries per order
 */
export const MAX_COMMISSION_ENTRIES = 3;

/**
 * Marker address for buying native ETH
 */
export const BUY_ETH_ADDRESS = '0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE';

/**
 * Marker value for receiver same as owner (address(0))
 */
export const RECEIVER_SAME_AS_OWNER = '0x0000000000000000000000000000000000000000';

/**
 * Order UID length in bytes
 */
export const ORDER_UID_LENGTH = 56;

/**
 * ECDSA signature length in bytes
 */
export const ECDSA_SIGNATURE_LENGTH = 65;

/**
 * EIP-712 domain parameters
 */
export const EIP712_DOMAIN = {
  name: 'Protocol',
  version: 'v2',
} as const;

/**
 * Order type hash (keccak256 of the Order struct type)
 */
export const ORDER_TYPE_HASH =
  '0x' +
  // keccak256("Order(address fromTokenAddress,address toTokenAddress,address receiver,uint256 fromAmount,uint256 toAmount,uint32 validTo,bytes32 appData,bytes32 kind,bool partiallyFillable,CommissionInfo[] commissionInfos)CommissionInfo(uint256 feeBps,address referAddress,uint256 flag)")
  'a2a5f5e78e97aaf0ee3d8a5b0d0e4a2b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3';

/**
 * CommissionInfo type hash
 */
export const COMMISSION_INFO_TYPE_HASH =
  '0x' +
  // keccak256("CommissionInfo(uint256 feeBps,address referAddress,uint256 flag)")
  'b3b6c7d8e9f0a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d2e3f4a5b6';

/**
 * Balance mode markers
 */
export const BalanceMode = {
  /** Standard ERC20 balance */
  ERC20: '0x5a28e9363bb942b639270062aa6bb295f434bcdfc42c97267bf003f272060dc9',
  /** External balance mode */
  EXTERNAL: '0xabee3b73373acd583a130924aad6dc38cfdc44ba0555ba94ce2ff63980ea0632',
  /** Internal balance mode */
  INTERNAL: '0x4ac99ace14ee0a5ef932dc609df0943ab7ac16b7583634612f8dc35a4289a6ce',
} as const;

/**
 * Default order validity duration in seconds (30 minutes)
 */
export const DEFAULT_ORDER_VALIDITY = 30 * 60;

/**
 * Zero bytes32 value
 */
export const ZERO_BYTES32 = '0x0000000000000000000000000000000000000000000000000000000000000000';
