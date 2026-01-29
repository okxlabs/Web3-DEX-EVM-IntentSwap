/**
 * EIP-712 configuration for order signing
 */

import type { SupportedChainId } from './chains';
import { getSettlementAddress } from './contracts';

/**
 * EIP-712 domain separator parameters
 */
export const EIP712_DOMAIN_NAME = 'OKX Intent Swap';
export const EIP712_DOMAIN_VERSION = 'v1.0.0';

/**
 * EIP-712 type definitions for Order
 */
export const EIP712_ORDER_TYPES = {
  Order: [
    { name: 'fromTokenAddress', type: 'address' },
    { name: 'toTokenAddress', type: 'address' },
    { name: 'receiver', type: 'address' },
    { name: 'fromAmount', type: 'uint256' },
    { name: 'toAmount', type: 'uint256' },
    { name: 'validTo', type: 'uint32' },
    { name: 'appData', type: 'bytes32' },
    { name: 'kind', type: 'bytes32' },
    { name: 'partiallyFillable', type: 'bool' },
    { name: 'commissionInfos', type: 'CommissionInfo[]' },
  ],
  CommissionInfo: [
    { name: 'feeBps', type: 'uint256' },
    { name: 'referAddress', type: 'address' },
    { name: 'flag', type: 'uint256' },
  ],
} as const;

/**
 * EIP-712 domain for a specific chain
 */
export interface EIP712Domain {
  name: string;
  version: string;
  chainId: number;
  verifyingContract: string;
}

/**
 * Get EIP-712 domain for a specific chain
 */
export function getEIP712Domain(
  chainId: SupportedChainId,
  settlementAddress?: string
): EIP712Domain {
  const verifyingContract = settlementAddress || getSettlementAddress(chainId);

  if (!verifyingContract) {
    throw new Error(`No settlement contract address for chain ${chainId}`);
  }

  return {
    name: EIP712_DOMAIN_NAME,
    version: EIP712_DOMAIN_VERSION,
    chainId,
    verifyingContract,
  };
}

/**
 * Compute domain separator hash
 * Note: This is a placeholder - actual computation uses keccak256
 */
export function computeDomainSeparator(domain: EIP712Domain): string {
  // Domain separator is computed as:
  // keccak256(
  //   abi.encode(
  //     keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
  //     keccak256(bytes(domain.name)),
  //     keccak256(bytes(domain.version)),
  //     domain.chainId,
  //     domain.verifyingContract
  //   )
  // )
  // This will be implemented in the order-signing package with proper crypto
  throw new Error('Use OrderSigningUtils.computeDomainSeparator instead');
}

/**
 * EIP-712 primary type for orders
 */
export const EIP712_PRIMARY_TYPE = 'Order';

/**
 * Full EIP-712 typed data structure for orders
 */
export interface OrderTypedData {
  types: typeof EIP712_ORDER_TYPES;
  primaryType: typeof EIP712_PRIMARY_TYPE;
  domain: EIP712Domain;
  message: Record<string, unknown>;
}
