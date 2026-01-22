import type { Proposal } from './types';
import { walletClient } from './wallet'; // Your viem client

export interface X402Permit {
  agent: string;                    // 0xf964...
  vault: string;                    // Vault contract
  nonce: number;
  maxDeploySize: number;            // 10k USD
  maxActionsHour: number;           // 3
  expiry: number;                   // 24hr
  allowedStrategies: string[];      // ["aave-v3-usdc"]
  signature: `0x${string}`;
}

export async function createPermit(proposal: Proposal): Promise<X402Permit> {
  const nonce = Date.now();
  const permit: X402Permit = {
    agent: await walletClient.getAddress(),
    vault: '0xVAULT_ADDRESS', // Atherva's contract
    nonce,
    maxDeploySize: 10000,
    maxActionsHour: 3,
    expiry: nonce + 24*60*60*1000,
    allowedStrategies: ['aave-v3-usdc'],
    signature: '0x...' // Sign later
  };
  
  // EIP-712 sign (Day 02)
  // permit.signature = await walletClient.signTypedData({...});
  
  return permit;
}
