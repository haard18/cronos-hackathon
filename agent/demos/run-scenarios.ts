import { RiskAwareAgent } from '../src/agent';
import { walletClient } from '../src/wallet';
import type { VaultState } from '../src/types';

const agent = new RiskAwareAgent(walletClient, { useMockData: true });

// Script ALL 3 agent behaviors for judges/team
async function runAgentDemos() {
  console.log('YIELD OPTIMIZER AGENT DEMOS\n');

  // DEMO 1: NORMAL MARKET (GREEN)
  console.log('=== 1. NORMAL MARKET ===');
  const normalVault: VaultState = {
    totalAssets: 100_000,
    positions: [{
      strategyId: { onchain: '0x1234567890123456789012345678901234567890', offchain: 'vvs-finance-usdc' },
      allocated: 20_000,
      currentApy: 8.0,
      utilization: 0.7
    }],
    maxPerStrategy: 50_000,
    emergency: false
  };
  const normalProposal = await agent.analyzeRiskAware(normalVault);
  console.log(`Result: ${normalProposal.action} - ${normalProposal.reasoning}`);
  // Expected: "deploy $5k to aave-v3-usdc"

  // DEMO 2: ELEVATED RISK (YELLOW -> DE-RISK)
  console.log('\n=== 2. ELEVATED RISK ===');
  const riskyVault: VaultState = {
    totalAssets: 100_000,
    positions: [{
      strategyId: { onchain: '0x1234567890123456789012345678901234567890', offchain: 'vvs-finance-usdc' },
      allocated: 45_000,
      currentApy: 3.0,
      utilization: 0.96
    }],
    maxPerStrategy: 50_000,
    emergency: false
  };
  const riskyProposal = await agent.analyzeRiskAware(riskyVault);
  console.log(`Result: ${riskyProposal.action} - ${riskyProposal.reasoning}`);
  // Expected: "withdraw $22.5k - high utilization 96%"

  // DEMO 3: ALL BAD (RED -> FULL REFUSAL)
  console.log('\n=== 3. MARKET CRASH ===');
  const crashVault: VaultState = {
    totalAssets: 100_000,
    positions: [{
      strategyId: { onchain: '0x1234567890123456789012345678901234567890', offchain: 'vvs-finance-usdc' },
      allocated: 50_000,
      currentApy: 1.0,
      utilization: 0.99
    }],
    maxPerStrategy: 50_000,
    emergency: false
  };
  const crashProposal = await agent.analyzeRiskAware(crashVault);
  console.log(`Result: ${crashProposal.action} - ${crashProposal.reasoning}`);
  // Expected: "No safe opportunities - staying idle"

  console.log('\n=== DEMOS COMPLETE ===');
}

runAgentDemos().catch(console.error);
