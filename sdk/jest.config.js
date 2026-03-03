/** @type {import('jest').Config} */
module.exports = {
  preset: 'ts-jest',
  testEnvironment: 'node',
  roots: ['<rootDir>/packages'],
  testMatch: ['**/__tests__/**/*.test.ts'],
  transform: {
    '^.+\\.tsx?$': [
      'ts-jest',
      {
        tsconfig: '<rootDir>/tsconfig.jest.json',
      },
    ],
  },
  moduleNameMapper: {
    '^@intentswap/sdk-common$': '<rootDir>/packages/common/src',
    '^@intentswap/sdk-config$': '<rootDir>/packages/config/src',
    '^@intentswap/sdk-contracts$': '<rootDir>/packages/contracts/src',
    '^@intentswap/sdk-order-signing$': '<rootDir>/packages/order-signing/src',
    '^@intentswap/sdk-trading$': '<rootDir>/packages/trading/src',
    '^@intentswap/sdk-ethers-v5-adapter$': '<rootDir>/packages/providers/ethers-v5-adapter/src',
    '^@intentswap/sdk-solver$': '<rootDir>/packages/solver/src',
    '^@intentswap/sdk$': '<rootDir>/packages/sdk/src',
  },
  collectCoverageFrom: [
    'packages/*/src/**/*.ts',
    '!packages/*/src/**/*.test.ts',
    '!packages/*/src/**/__tests__/**',
    '!packages/*/src/index.ts',
  ],
  coverageDirectory: 'coverage',
  coverageReporters: ['text', 'lcov', 'html'],
};
