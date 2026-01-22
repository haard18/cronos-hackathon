import { RiskAwareAgent } from './agent';
import { walletClient } from './wallet';
import { TelemetryDashboard } from './dashboard';
import type { VaultState } from './types';

const agent = new RiskAwareAgent(walletClient);
const dashboard = new TelemetryDashboard();

const SCENARIOS: Record<string, Partial<VaultState>> = {
  normal: {
    positions: [{
      strategyId: { onchain: '0x123', offchain: 'vvs-finance-usdc' },
      allocated: 8_000,
      currentApy: 8.2,
      utilization: 0.7
    }]
  },
  risky: {
    positions: [{
      strategyId: { onchain: '0x123', offchain: 'vvs-finance-usdc' },
      allocated: 15_000,
      currentApy: 3.1,
      utilization: 0.97
    }]
  },
  allBad: {
    positions: [{
      strategyId: { onchain: '0x123', offchain: 'vvs-finance-usdc' },
      allocated: 18_000,
      currentApy: 1.2,
      utilization: 0.99
    }]
  }
};

async function runDemos() {
  console.log('\n🎬 === TANISHA DAY 4 DEMOS ===\n');
  
  for (const [name, vaultState] of Object.entries(SCENARIOS)) {
    console.log(`\n🧪 SCENARIO: ${name.toUpperCase()}`);
    console.log('═'.repeat(50));
    
    const fullVault: VaultState = {
      totalAssets: 100_000,
      maxPerStrategy: 20_000,
      emergency: false,
      positions: [vaultState.positions![0]]
    };
    
    const proposal = await agent.analyzeRiskAware(fullVault);
    dashboard.logDecision(proposal);
    
    console.log(`✅ RESULT: ${proposal.action.toUpperCase()}`);
    console.log(`   Reason: ${proposal.reason}`);
    console.log(`   Confidence: ${proposal.confidence}`);
    console.log(`   Reversible: ${reversibilityProof(proposal)}`);
  }
  
  console.log('\n🎉 ALL DAY 4 SCENARIOS COMPLETE!');
  console.log('📊 View logs: tail -f agent-decisions.jsonl');
  console.log('📈 Dashboard: http://localhost:3000/api/status');
}

function reversibilityProof(proposal: any): string {
  if (proposal.action === 'deploy') {
    return 'Yes → requestWithdraw()';
  }
  return 'Already safe';
}

runDemos();
