/**
 * EIP-712 typed data signing utilities for IntentSwap orders
 */

import type { Order, CommissionInfo, Adapter, TypedDataDomain } from '@intentswap/sdk-common';
import { ORDER_KIND_HASH, OrderKind } from '@intentswap/sdk-common';
import { EIP712_DOMAIN_NAME, EIP712_DOMAIN_VERSION, EIP712_ORDER_TYPES } from '@intentswap/sdk-config';

/**
 * EIP-712 type definitions for Order signing
 */
export const ORDER_TYPES = {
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
};

/**
 * Create EIP-712 domain for a specific chain and settlement contract
 */
export function createDomain(chainId: number, settlementAddress: string): TypedDataDomain {
  return {
    name: EIP712_DOMAIN_NAME,
    version: EIP712_DOMAIN_VERSION,
    chainId,
    verifyingContract: settlementAddress,
  };
}

/**
 * Convert Order to EIP-712 message format
 */
export function orderToEIP712Message(order: Order): Record<string, unknown> {
  return {
    fromTokenAddress: order.fromTokenAddress,
    toTokenAddress: order.toTokenAddress,
    receiver: order.receiver,
    fromAmount: order.fromAmount.toString(),
    toAmount: order.toAmount.toString(),
    validTo: order.validTo,
    appData: order.appData,
    kind: ORDER_KIND_HASH[order.kind],
    partiallyFillable: order.partiallyFillable,
    commissionInfos: order.commissionInfos.map(commissionInfoToMessage),
  };
}

/**
 * Convert CommissionInfo to EIP-712 message format
 */
export function commissionInfoToMessage(info: CommissionInfo): Record<string, unknown> {
  return {
    feeBps: info.feeBps.toString(),
    referAddress: info.referAddress,
    flag: info.flag.toString(),
  };
}

/**
 * Sign an order using EIP-712 typed data
 */
export async function signOrderEIP712(
  order: Order,
  chainId: number,
  settlementAddress: string,
  adapter: Adapter
): Promise<string> {
  const domain = createDomain(chainId, settlementAddress);
  const message = orderToEIP712Message(order);

  return adapter.signTypedData(domain, ORDER_TYPES, message);
}

/**
 * Sign an order using eth_sign (legacy)
 * The message is prefixed with "\x19Ethereum Signed Message:\n32" + orderDigest
 */
export async function signOrderEthSign(orderDigest: string, adapter: Adapter): Promise<string> {
  // The orderDigest is already a 32-byte hash
  // eth_sign will prefix it with "\x19Ethereum Signed Message:\n32"
  const digestBytes = hexToBytes(orderDigest);
  return adapter.signMessage(digestBytes);
}

/**
 * Convert hex string to Uint8Array
 */
function hexToBytes(hex: string): Uint8Array {
  const cleanHex = hex.startsWith('0x') ? hex.slice(2) : hex;
  const bytes = new Uint8Array(cleanHex.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(cleanHex.substring(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}
