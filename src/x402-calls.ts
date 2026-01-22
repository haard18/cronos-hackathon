import { walletClient } from './wallet';
import type { RiskAwareProposal } from './types';
import { X402Policy } from './x402-policy';

export async function prepareX402Call(proposal: RiskAwareProposal, vaultTvl: number) {
  const policy = new X402Policy();
  const policyCheck = policy.canExecute(proposal, vaultTvl);
  
  if (!policyCheck.allowed) {
    throw new Error(`x402 REFUSAL: ${policyCheck.reason}`);
  }

  // Day 03: Construct vault calldata (Haard's contract)
  const callData = {
    to: '0xVAULT_CONTRACT',  // Haard's vault
    data: '0xrequestDeploy...', // ABI encoded
    value: 0,
    gasLimit: 500000,
    permit: {  // x402 bounds encoded
      agent: await walletClient.getAddress(),
      maxAmount: proposal.amount,
      nonce: Date.now(),
      expiry: Date.now() + 24*60*60*1000
    }
  };

  policy.recordAction();
  return callData;
}
