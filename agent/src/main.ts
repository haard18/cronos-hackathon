import 'dotenv/config';
import { walletClient, cronosTestnet } from './wallet';
import { RiskAwareAgent } from './agent';
import { TelemetryDashboard } from './dashboard';
import { X402Policy } from './x402-policy';
import type { VaultState, RiskAwareProposal } from './types';

const agent = new RiskAwareAgent(walletClient);
const dashboard = new TelemetryDashboard();
const x402policy = new X402Policy();

// Day 4: Realistic mock vault (replace with real contract calls)
const mockVault: VaultState = {
  totalAssets: 100_000,
  maxPerStrategy: 20_000, // 20% max
  emergency: false,
  positions: [{
    strategyId: { onchain: '0x123', offchain: 'vvs-finance-usdc' },
    allocated: 8_000,
    currentApy: 7.2,
    utilization: 0.7
  }]
};

async function agentLoop() {
  console.log(`\n🤖 [${new Date().toTimeString().slice(0,8)}] Scanning vault...`);
  
  // Day 1: Fetch state → analyze → propose
  const proposal = await agent.analyzeRiskAware(mockVault);
  
  try {
    // Day 3: x402 POLICY ENFORCEMENT
    const policyCheck = x402policy.canExecute(proposal, mockVault.totalAssets);
    console.log(`🔒 x402 Policy: ${policyCheck.reason}`);
    
    if (policyCheck.allowed && proposal.action !== 'idle') {
      x402policy.recordAction();
      // Day 4: Real vault interaction
      console.log(`✅ EXECUTING: ${proposal.amount} to ${proposal.strategyId.offchain}`);
      proposal.txHash = '0x' + 'a'.repeat(64); // Mock tx
    } else if (!policyCheck.allowed) {
      proposal.action = 'refused';
      proposal.reason += ` | x402: ${policyCheck.reason}`;
    }
  } catch (error: any) {
    proposal.action = 'refused';
    proposal.reason = error.message;
  }
  
  // Day 1: LOG EVERYTHING
  dashboard.logDecision(proposal);
}

// Day 1 Goal: Agent loop every 20s (demo speed)
setInterval(agentLoop, 20 * 1000);
agentLoop();
