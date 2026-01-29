/**
 * Order hashing utilities
 * Implements the same hashing logic as OrderLib.sol
 */

import type { Order, CommissionInfo } from '@intentswap/sdk-common';
import { ORDER_KIND_HASH } from '@intentswap/sdk-common';

/**
 * Simple keccak256 implementation using Web Crypto API polyfill
 * Note: In production, you would use ethers.utils.keccak256 or similar
 */
export function keccak256(data: Uint8Array): string {
  // This is a placeholder - actual implementation would use a crypto library
  // The ethers adapter will provide the actual implementation
  throw new Error('Use adapter.keccak256 or ethers.utils.keccak256');
}

/**
 * ABI encode parameters
 */
export function abiEncode(types: string[], values: unknown[]): Uint8Array {
  // This is a placeholder - actual implementation would use a crypto library
  // The ethers adapter will provide the actual implementation
  throw new Error('Use adapter.abiEncode or ethers.utils.defaultAbiCoder.encode');
}

/**
 * Type hashes as computed in Solidity
 */
export const TYPE_HASHES = {
  // keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
  DOMAIN: '0x8b73c3c69bb8fe3d512ecc4cf759cc79239f7b179b0ffacaa9a75d522b39400f',

  // keccak256("Order(address fromTokenAddress,address toTokenAddress,address receiver,uint256 fromAmount,uint256 toAmount,uint32 validTo,bytes32 appData,bytes32 kind,bool partiallyFillable,CommissionInfo[] commissionInfos)CommissionInfo(uint256 feeBps,address referAddress,uint256 flag)")
  ORDER:
    '0x' +
    'TODO_COMPUTE_ACTUAL_HASH', // This would be computed from the actual type string

  // keccak256("CommissionInfo(uint256 feeBps,address referAddress,uint256 flag)")
  COMMISSION_INFO:
    '0x' +
    'TODO_COMPUTE_ACTUAL_HASH', // This would be computed from the actual type string
};

/**
 * Compute the EIP-712 domain separator
 */
export function computeDomainSeparator(
  name: string,
  version: string,
  chainId: number,
  verifyingContract: string,
  keccak256Fn: (data: Uint8Array) => string,
  abiEncodeFn: (types: string[], values: unknown[]) => Uint8Array
): string {
  const nameHash = keccak256Fn(new TextEncoder().encode(name));
  const versionHash = keccak256Fn(new TextEncoder().encode(version));

  const encoded = abiEncodeFn(
    ['bytes32', 'bytes32', 'bytes32', 'uint256', 'address'],
    [TYPE_HASHES.DOMAIN, nameHash, versionHash, chainId, verifyingContract]
  );

  return keccak256Fn(encoded);
}

/**
 * Hash a commission info struct
 */
export function hashCommissionInfo(
  info: CommissionInfo,
  typeHash: string,
  keccak256Fn: (data: Uint8Array) => string,
  abiEncodeFn: (types: string[], values: unknown[]) => Uint8Array
): string {
  const encoded = abiEncodeFn(
    ['bytes32', 'uint256', 'address', 'uint256'],
    [typeHash, info.feeBps.toString(), info.referAddress, info.flag.toString()]
  );

  return keccak256Fn(encoded);
}

/**
 * Hash an array of commission infos
 */
export function hashCommissionInfos(
  infos: CommissionInfo[],
  typeHash: string,
  keccak256Fn: (data: Uint8Array) => string,
  abiEncodeFn: (types: string[], values: unknown[]) => Uint8Array
): string {
  const hashes = infos.map((info) => hashCommissionInfo(info, typeHash, keccak256Fn, abiEncodeFn));

  // Concatenate all hashes and hash the result
  const concatenated = hashes.map((h) => h.slice(2)).join('');
  const bytes = new Uint8Array(concatenated.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(concatenated.substring(i * 2, i * 2 + 2), 16);
  }

  return keccak256Fn(bytes);
}

/**
 * Compute the struct hash for an order
 */
export function hashOrderStruct(
  order: Order,
  orderTypeHash: string,
  commissionTypeHash: string,
  keccak256Fn: (data: Uint8Array) => string,
  abiEncodeFn: (types: string[], values: unknown[]) => Uint8Array
): string {
  const commissionInfosHash = hashCommissionInfos(
    order.commissionInfos,
    commissionTypeHash,
    keccak256Fn,
    abiEncodeFn
  );

  const encoded = abiEncodeFn(
    [
      'bytes32', // type hash
      'address', // fromTokenAddress
      'address', // toTokenAddress
      'address', // receiver
      'uint256', // fromAmount
      'uint256', // toAmount
      'uint32', // validTo
      'bytes32', // appData
      'bytes32', // kind
      'bool', // partiallyFillable
      'bytes32', // commissionInfosHash
    ],
    [
      orderTypeHash,
      order.fromTokenAddress,
      order.toTokenAddress,
      order.receiver,
      order.fromAmount.toString(),
      order.toAmount.toString(),
      order.validTo,
      order.appData,
      ORDER_KIND_HASH[order.kind],
      order.partiallyFillable,
      commissionInfosHash,
    ]
  );

  return keccak256Fn(encoded);
}

/**
 * Compute the EIP-712 order digest
 */
export function computeOrderDigest(
  order: Order,
  domainSeparator: string,
  orderTypeHash: string,
  commissionTypeHash: string,
  keccak256Fn: (data: Uint8Array) => string,
  abiEncodeFn: (types: string[], values: unknown[]) => Uint8Array
): string {
  const structHash = hashOrderStruct(
    order,
    orderTypeHash,
    commissionTypeHash,
    keccak256Fn,
    abiEncodeFn
  );

  // EIP-712 signing hash: keccak256("\x19\x01" || domainSeparator || structHash)
  const prefix = new Uint8Array([0x19, 0x01]);
  const domainBytes = hexToBytes(domainSeparator);
  const structBytes = hexToBytes(structHash);

  const message = new Uint8Array(prefix.length + domainBytes.length + structBytes.length);
  message.set(prefix, 0);
  message.set(domainBytes, prefix.length);
  message.set(structBytes, prefix.length + domainBytes.length);

  return keccak256Fn(message);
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
