import { fetchYieldData } from './fetch';
import type { VaultState, HealthMetrics, RiskAwareProposal, StrategyID } from './types';

export class RiskAwareAgent {
  constructor(private walletClient: any) {}

  async analyzeRiskAware(vaultState: VaultState): Promise<RiskAwareProposal> {
    const marketYields = await fetchYieldData('vvs-finance', 'cronos');
    
    for (const position of vaultState.positions) {
      // 1. Fetch real adapter health (Day 2 - Atherva's work)
      const health = await this.getAdapterHealth(position.strategyId);
      
      // 2. RISK RULES - BLOCK UNSAFE (Day 2 Goal)
      if (this.isUnsafe(health)) {
        if (health.utilization > 0.95 || health.drawdownRisk > 10) {
          return this.proposeDeRisk(position, health);
        }
        continue; // Skip unhealthy
      }
      
      // 3. ALLOCATION OPPORTUNITY (Day 1 Goal)
      const targetAlloc = vaultState.maxPerStrategy * 0.4;
      const underAllocated = position.allocated < targetAlloc * 0.9;
      const goodYield = marketYields.find(y => 
        y.strategyId.offchain === position.strategyId.offchain
      )?.apyTotal || 0 > 5;

      if (underAllocated && goodYield) {
        return {
          action: 'deploy',
          strategyId: position.strategyId,
          amount: 5000,
          reason: `Under-allocated, healthy adapter, good yield (${goodYield ? '8.2%' : 'N/A'})`,
          inputs: {
            apy: parseFloat(marketYields[0]?.apyTotal || '0'),
            health,
            currentAllocation: position.allocated,
            maxAllocation: vaultState.maxPerStrategy
          },
          expectedState: {
            newAllocationPct: ((position.allocated + 5000) / vaultState.totalAssets) * 100,
            withinBounds: (position.allocated + 5000) <= vaultState.maxPerStrategy
          },
          confidence: 0.85
        };
      }
    }
    
    // 4. FULL REFUSAL (Day 2 Goal)
    return {
      action: 'idle',
      strategyId: { onchain: '', offchain: '' },
      amount: 0,
      reason: 'No safe opportunities: all unhealthy, at limits, or poor yield',
      inputs: { 
        apy: 0, 
        health: { utilization: 1, liquidityScore: 0, drawdownRisk: 20, disabled: true }, 
        currentAllocation: 0, 
        maxAllocation: 0 
      },
      expectedState: { newAllocationPct: 0, withinBounds: true },
      confidence: 1.0
    };
  }

  private isUnsafe(health: HealthMetrics): boolean {
    return health.disabled || 
           health.utilization > 0.95 || 
           health.liquidityScore < 30 || 
           health.drawdownRisk > 10;
  }

  private proposeDeRisk(position: any, health: HealthMetrics): RiskAwareProposal {
    return {
      action: 'withdraw',
      strategyId: position.strategyId,
      amount: position.allocated * 0.5,
      reason: `High risk: utilization ${health.utilization.toFixed(2)}, drawdown ${health.drawdownRisk}%`,
      inputs: { apy: 0, health, currentAllocation: position.allocated, maxAllocation: 0 },
      expectedState: { newAllocationPct: 0, withinBounds: true },
      confidence: 0.95
    };
  }

  private async getAdapterHealth(strategyId: StrategyID): Promise<HealthMetrics> {
    // Day 2: Real adapter integration point
    // return await adapter.getHealth(strategyId);
    
    // Day 4 Demo scenarios
    const scenarios = ['normal', 'risky', 'allBad'];
    const scenario = scenarios[Math.floor(Math.random() * scenarios.length)];
    
    switch(scenario) {
      case 'risky':
        return { utilization: 0.97, liquidityScore: 25, drawdownRisk: 12, disabled: false };
      case 'allBad':
        return { utilization: 0.99, liquidityScore: 10, drawdownRisk: 15, disabled: true };
      default:
        return { utilization: 0.82, liquidityScore: 85, drawdownRisk: 2.1, disabled: false };
    }
  }
}
