/**
 * Settlement contract ABI
 * Generated from Settlement.sol
 */

export const SETTLEMENT_ABI = [
  // Constructor
  {
    type: 'constructor',
    inputs: [
      { name: 'authenticator_', type: 'address', internalType: 'contract Authentication' },
      { name: 'tokenApproveProxy_', type: 'address', internalType: 'address' },
    ],
    stateMutability: 'nonpayable',
  },

  // Receive function
  { type: 'receive', stateMutability: 'payable' },

  // State variables (getters)
  {
    type: 'function',
    name: 'authenticator',
    inputs: [],
    outputs: [{ name: '', type: 'address', internalType: 'contract Authentication' }],
    stateMutability: 'view',
  },
  {
    type: 'function',
    name: 'tokenApproveProxy',
    inputs: [],
    outputs: [{ name: '', type: 'address', internalType: 'address' }],
    stateMutability: 'view',
  },
  {
    type: 'function',
    name: 'domainSeparator',
    inputs: [],
    outputs: [{ name: '', type: 'bytes32', internalType: 'bytes32' }],
    stateMutability: 'view',
  },
  {
    type: 'function',
    name: 'filledAmount',
    inputs: [{ name: 'orderUid', type: 'bytes', internalType: 'bytes' }],
    outputs: [{ name: '', type: 'uint256', internalType: 'uint256' }],
    stateMutability: 'view',
  },
  {
    type: 'function',
    name: 'preSignature',
    inputs: [{ name: 'orderUid', type: 'bytes', internalType: 'bytes' }],
    outputs: [{ name: '', type: 'uint256', internalType: 'uint256' }],
    stateMutability: 'view',
  },

  // Main settle function
  {
    type: 'function',
    name: 'settle',
    inputs: [
      { name: 'settleId', type: 'uint256', internalType: 'uint256' },
      { name: 'tokens', type: 'address[]', internalType: 'contract IERC20[]' },
      { name: 'clearingPrices', type: 'uint256[]', internalType: 'uint256[]' },
      {
        name: 'trades',
        type: 'tuple[]',
        internalType: 'struct TradeLib.Data[]',
        components: [
          { name: 'fromTokenIndex', type: 'uint256', internalType: 'uint256' },
          { name: 'toTokenIndex', type: 'uint256', internalType: 'uint256' },
          { name: 'receiver', type: 'address', internalType: 'address' },
          { name: 'fromAmount', type: 'uint256', internalType: 'uint256' },
          { name: 'toAmount', type: 'uint256', internalType: 'uint256' },
          { name: 'validTo', type: 'uint32', internalType: 'uint32' },
          { name: 'appData', type: 'bytes32', internalType: 'bytes32' },
          { name: 'flags', type: 'uint256', internalType: 'uint256' },
          { name: 'executedAmount', type: 'uint256', internalType: 'uint256' },
          {
            name: 'commissionInfos',
            type: 'tuple[]',
            internalType: 'struct OrderLib.CommissionInfo[]',
            components: [
              { name: 'feePercent', type: 'uint256', internalType: 'uint256' },
              { name: 'referAddress', type: 'address', internalType: 'address' },
              { name: 'flag', type: 'uint256', internalType: 'uint256' },
            ],
          },
          { name: 'signature', type: 'bytes', internalType: 'bytes' },
          {
            name: 'solverFeeInfo',
            type: 'tuple',
            internalType: 'struct TradeLib.SolverFeeInfo',
            components: [
              { name: 'feePercent', type: 'uint256', internalType: 'uint256' },
              { name: 'solverAddr', type: 'address', internalType: 'address' },
              { name: 'flag', type: 'uint256', internalType: 'uint256' },
            ],
          },
        ],
      },
      {
        name: 'interactions',
        type: 'tuple[][3]',
        internalType: 'struct InteractionLib.Data[][3]',
        components: [
          { name: 'target', type: 'address', internalType: 'address' },
          { name: 'value', type: 'uint256', internalType: 'uint256' },
          { name: 'callData', type: 'bytes', internalType: 'bytes' },
        ],
      },
      {
        name: 'surplusFeeInfo',
        type: 'tuple',
        internalType: 'struct SettlementTypes.SurplusFeeInfo',
        components: [
          { name: 'feePercent', type: 'uint256', internalType: 'uint256' },
          { name: 'trimReceiver', type: 'address', internalType: 'address' },
          { name: 'flag', type: 'uint256', internalType: 'uint256' },
        ],
      },
    ],
    outputs: [],
    stateMutability: 'nonpayable',
  },

  // Order management
  {
    type: 'function',
    name: 'setPreSignature',
    inputs: [
      { name: 'orderUid', type: 'bytes', internalType: 'bytes' },
      { name: 'signed', type: 'bool', internalType: 'bool' },
    ],
    outputs: [],
    stateMutability: 'nonpayable',
  },
  {
    type: 'function',
    name: 'invalidateOrder',
    inputs: [{ name: 'orderUid', type: 'bytes', internalType: 'bytes' }],
    outputs: [],
    stateMutability: 'nonpayable',
  },
  {
    type: 'function',
    name: 'freeFilledAmountStorage',
    inputs: [{ name: 'orderUids', type: 'bytes[]', internalType: 'bytes[]' }],
    outputs: [],
    stateMutability: 'nonpayable',
  },
  {
    type: 'function',
    name: 'freePreSignatureStorage',
    inputs: [{ name: 'orderUids', type: 'bytes[]', internalType: 'bytes[]' }],
    outputs: [],
    stateMutability: 'nonpayable',
  },

  // StorageAccessible
  {
    type: 'function',
    name: 'getStorageAt',
    inputs: [
      { name: 'offset', type: 'uint256', internalType: 'uint256' },
      { name: 'length', type: 'uint256', internalType: 'uint256' },
    ],
    outputs: [{ name: '', type: 'bytes', internalType: 'bytes' }],
    stateMutability: 'view',
  },
  {
    type: 'function',
    name: 'simulateDelegatecall',
    inputs: [
      { name: 'targetContract', type: 'address', internalType: 'address' },
      { name: 'calldataPayload', type: 'bytes', internalType: 'bytes' },
    ],
    outputs: [{ name: '', type: 'bytes', internalType: 'bytes' }],
    stateMutability: 'nonpayable',
  },
  {
    type: 'function',
    name: 'simulateDelegatecallInternal',
    inputs: [
      { name: 'targetContract', type: 'address', internalType: 'address' },
      { name: 'calldataPayload', type: 'bytes', internalType: 'bytes' },
    ],
    outputs: [{ name: '', type: 'bytes', internalType: 'bytes' }],
    stateMutability: 'nonpayable',
  },

  // Events
  {
    type: 'event',
    name: 'Trade',
    inputs: [
      { name: 'owner', type: 'address', indexed: true, internalType: 'address' },
      { name: 'fromTokenAddress', type: 'address', indexed: true, internalType: 'contract IERC20' },
      { name: 'toTokenAddress', type: 'address', indexed: true, internalType: 'contract IERC20' },
      { name: 'fromAmount', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'toAmount', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'orderUid', type: 'bytes', indexed: false, internalType: 'bytes' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'Interaction',
    inputs: [
      { name: 'target', type: 'address', indexed: true, internalType: 'address' },
      { name: 'value', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'selector', type: 'bytes4', indexed: false, internalType: 'bytes4' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'Settlement',
    inputs: [
      { name: 'solver', type: 'address', indexed: true, internalType: 'address' },
      { name: 'settleId', type: 'uint256', indexed: true, internalType: 'uint256' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'OrderInvalidated',
    inputs: [
      { name: 'owner', type: 'address', indexed: true, internalType: 'address' },
      { name: 'orderUid', type: 'bytes', indexed: false, internalType: 'bytes' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'PreSignature',
    inputs: [
      { name: 'owner', type: 'address', indexed: true, internalType: 'address' },
      { name: 'orderUid', type: 'bytes', indexed: false, internalType: 'bytes' },
      { name: 'signed', type: 'bool', indexed: false, internalType: 'bool' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'CommissionFeePaid',
    inputs: [
      { name: 'orderUID', type: 'bytes', indexed: false, internalType: 'bytes' },
      { name: 'token', type: 'address', indexed: true, internalType: 'address' },
      { name: 'referral', type: 'address', indexed: true, internalType: 'address' },
      { name: 'feePercent', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'feeAmount', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'flag', type: 'uint256', indexed: false, internalType: 'uint256' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'SolverFeePaid',
    inputs: [
      { name: 'orderUID', type: 'bytes', indexed: false, internalType: 'bytes' },
      { name: 'token', type: 'address', indexed: true, internalType: 'address' },
      { name: 'solverAddr', type: 'address', indexed: true, internalType: 'address' },
      { name: 'feePercent', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'feeAmount', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'flag', type: 'uint256', indexed: false, internalType: 'uint256' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'SurplusFeePaid',
    inputs: [
      { name: 'token', type: 'address', indexed: true, internalType: 'address' },
      { name: 'trimAddress', type: 'address', indexed: true, internalType: 'address' },
      { name: 'feePercent', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'feeAmount', type: 'uint256', indexed: false, internalType: 'uint256' },
      { name: 'flag', type: 'uint256', indexed: false, internalType: 'uint256' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'SurplusFeeUserPaid',
    inputs: [
      { name: 'orderUID', type: 'bytes', indexed: false, internalType: 'bytes' },
      { name: 'token', type: 'address', indexed: true, internalType: 'address' },
      { name: 'userAddress', type: 'address', indexed: true, internalType: 'address' },
      { name: 'feeAmount', type: 'uint256', indexed: false, internalType: 'uint256' },
    ],
    anonymous: false,
  },
  {
    type: 'event',
    name: 'FromTokenRefunded',
    inputs: [
      { name: 'orderUID', type: 'bytes', indexed: false, internalType: 'bytes' },
      { name: 'token', type: 'address', indexed: true, internalType: 'address' },
      { name: 'owner', type: 'address', indexed: true, internalType: 'address' },
      { name: 'amount', type: 'uint256', indexed: false, internalType: 'uint256' },
    ],
    anonymous: false,
  },
] as const;

export type SettlementABI = typeof SETTLEMENT_ABI;
