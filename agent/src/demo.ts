import { RiskAwareAgent } from './agent';
import { walletClient } from './wallet';
import { TelemetryDashboard } from './dashboard';
import type { VaultState, RiskAwareProposal } from './types';

const agent = new RiskAwareAgent(walletClient, { useMockData: true });
const dashboard = new TelemetryDashboard();

const SCENARIOS: Record<string, Partial<VaultState>> = {
  normal: {
    positions: [{
      strategyId: { onchain: '0x1234567890123456789012345678901234567890', offchain: 'vvs-finance-usdc' },
      allocated: 8_000,
      currentApy: 8.2,
      utilization: 0.7
    }]
  },
  risky: {
    positions: [{
      strategyId: { onchain: '0x1234567890123456789012345678901234567890', offchain: 'vvs-finance-usdc' },
      allocated: 15_000,
      currentApy: 3.1,
      utilization: 0.97
    }]
  },
  allBad: {
    positions: [{
      strategyId: { onchain: '0x1234567890123456789012345678901234567890', offchain: 'vvs-finance-usdc' },
      allocated: 18_000,
      currentApy: 1.2,
      utilization: 0.99
    }]
  }
};

async function runDemos() {
  console.log('\n=== YIELD OPTIMIZER DEMOS ===\n');

  dashboard.start();

  for (const [name, vaultState] of Object.entries(SCENARIOS)) {
    console.log(`\nSCENARIO: ${name.toUpperCase()}`);
    console.log('='.repeat(50));

    const fullVault: VaultState = {
      totalAssets: 100_000,
      maxPerStrategy: 20_000,
      emergency: false,
      positions: [vaultState.positions![0]]
    };

    const proposal = await agent.analyzeRiskAware(fullVault);
    dashboard.logDecision(proposal);

    console.log(`RESULT: ${proposal.action.toUpperCase()}`);
    console.log(`   Reasoning: ${proposal.reasoning}`);
    console.log(`   Confidence: ${(proposal.confidence * 100).toFixed(0)}%`);
    console.log(`   Reversible: ${proposal.reversibility.canRevert ? 'Yes' : 'No'} - ${proposal.reversibility.proof}`);

    // Wait between scenarios
    await new Promise(resolve => setTimeout(resolve, 2000));
  }

  console.log('\nALL SCENARIOS COMPLETE!');
  console.log('View logs: tail -f agent-decisions.jsonl');
  console.log('Dashboard: http://localhost:3000');
}

runDemos();
