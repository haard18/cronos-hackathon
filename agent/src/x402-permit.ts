import 'dotenv/config';
import type { RiskAwareProposal } from './types';
import { walletClient, account, cronosTestnet } from './wallet';

/**
 * x402 Permit Structure for Yield Optimizer
 *
 * This permit authorizes the x402 Facilitator to execute vault operations
 * on behalf of the agent, with strict bounds on what can be done.
 */
export interface X402Permit {
  // Agent identity
  agent: `0x${string}`;

  // Vault contract address
  vault: `0x${string}`;

  // Unique nonce to prevent replay attacks
  nonce: bigint;

  // Maximum amount per single action (in USDC, 6 decimals)
  maxAmountPerAction: bigint;

  // Maximum number of actions in the time window
  maxActionsInWindow: number;

  // Time window in seconds for rate limiting
  timeWindowSeconds: bigint;

  // Permit expiry timestamp
  expiry: bigint;

  // Allowed strategy addresses
  allowedStrategies: `0x${string}`[];

  // Allowed function selectors
  allowedFunctions: `0x${string}`[];

  // EIP-712 signature
  signature: `0x${string}`;
}

/**
 * EIP-712 Domain for x402 Yield Optimizer Permits
 */
const EIP712_DOMAIN = {
  name: 'YieldOptimizer-x402',
  version: '1',
  chainId: cronosTestnet.id,
  verifyingContract: process.env.VAULT_ADDRESS as `0x${string}` || '0x0000000000000000000000000000000000000000',
} as const;

/**
 * EIP-712 Types for Permit
 */
const PERMIT_TYPES = {
  X402Permit: [
    { name: 'agent', type: 'address' },
    { name: 'vault', type: 'address' },
    { name: 'nonce', type: 'uint256' },
    { name: 'maxAmountPerAction', type: 'uint256' },
    { name: 'maxActionsInWindow', type: 'uint8' },
    { name: 'timeWindowSeconds', type: 'uint256' },
    { name: 'expiry', type: 'uint256' },
    { name: 'allowedStrategies', type: 'address[]' },
    { name: 'allowedFunctions', type: 'bytes4[]' },
  ],
} as const;

/**
 * Vault function selectors
 */
export const VAULT_FUNCTIONS = {
  requestDeploy: '0x7c025200' as `0x${string}`,     // requestDeploy(address,uint256)
  requestWithdraw: '0x441a3e70' as `0x${string}`,   // requestWithdraw(address,uint256)
  emergencyExit: '0x5641ec03' as `0x${string}`,     // emergencyExit(address)
} as const;

// Nonce counter (in production, track this in persistent storage)
let nonceCounter = BigInt(Date.now());

/**
 * Create a signed x402 permit for a proposal
 *
 * @param proposal The risk-aware proposal to create a permit for
 * @param vaultAddress Address of the Vault contract
 * @param strategyAddresses Allowed strategy adapter addresses
 * @returns Signed x402 permit
 */
export async function createPermit(
  proposal: RiskAwareProposal,
  vaultAddress: `0x${string}`,
  strategyAddresses: `0x${string}`[]
): Promise<X402Permit> {
  const nonce = nonceCounter++;

  // Convert amount to USDC units (6 decimals)
  const maxAmount = BigInt(Math.floor(proposal.amount * 1e6));

  // Determine allowed functions based on proposal action
  let allowedFunctions: `0x${string}`[];
  switch (proposal.action) {
    case 'deploy':
      allowedFunctions = [VAULT_FUNCTIONS.requestDeploy];
      break;
    case 'withdraw':
      allowedFunctions = [VAULT_FUNCTIONS.requestWithdraw];
      break;
    default:
      allowedFunctions = [];
  }

  // Create permit data
  const permitData = {
    agent: account.address,
    vault: vaultAddress,
    nonce,
    maxAmountPerAction: maxAmount,
    maxActionsInWindow: 3,          // Max 3 actions per window
    timeWindowSeconds: BigInt(3600), // 1 hour window
    expiry: BigInt(Math.floor(Date.now() / 1000) + 24 * 60 * 60), // 24h expiry
    allowedStrategies: strategyAddresses,
    allowedFunctions,
  };

  // Sign the permit using EIP-712
  const signature = await walletClient.signTypedData({
    account,
    domain: {
      ...EIP712_DOMAIN,
      verifyingContract: vaultAddress,
    },
    types: PERMIT_TYPES,
    primaryType: 'X402Permit',
    message: permitData,
  });

  return {
    ...permitData,
    signature,
  };
}

/**
 * Create a standard permit for a specific amount and action
 */
export async function createStandardPermit(
  action: 'deploy' | 'withdraw',
  amount: number,
  strategyAddress: `0x${string}`,
  vaultAddress: `0x${string}`
): Promise<X402Permit> {
  const proposal: RiskAwareProposal = {
    strategyId: {
      onchain: strategyAddress,
      offchain: 'strategy',
    },
    action,
    amount,
    confidence: 1.0,
    reasoning: '',
    riskInputs: {
      utilizationRate: 0,
      liquidityScore: 100,
      drawdownRisk: 0,
    },
    reversibility: {
      canRevert: true,
      proof: 'Standard withdrawal available',
    },
    expectedState: {
      allocation: amount,
      projectedAPY: 0,
    },
  };

  return createPermit(proposal, vaultAddress, [strategyAddress]);
}

/**
 * Verify a permit signature (for testing)
 */
export function verifyPermitSignature(permit: X402Permit): boolean {
  // In production, this would verify the signature on-chain
  return permit.signature.length === 132; // Basic check for 65-byte signature
}

/**
 * Encode permit for on-chain verification
 */
export function encodePermitForChain(permit: X402Permit): `0x${string}` {
  // ABI encode the permit for on-chain verification
  // This is a simplified version - production would use proper ABI encoding
  const encoded = `0x${Buffer.from(JSON.stringify({
    agent: permit.agent,
    vault: permit.vault,
    nonce: permit.nonce.toString(),
    maxAmountPerAction: permit.maxAmountPerAction.toString(),
    maxActionsInWindow: permit.maxActionsInWindow,
    timeWindowSeconds: permit.timeWindowSeconds.toString(),
    expiry: permit.expiry.toString(),
    allowedStrategies: permit.allowedStrategies,
    allowedFunctions: permit.allowedFunctions,
    signature: permit.signature,
  })).toString('hex')}` as `0x${string}`;

  return encoded;
}
