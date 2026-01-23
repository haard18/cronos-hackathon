import 'dotenv/config';
import { fetchYieldData } from './fetch';
import { queryAdapterHealth, isAdapterRisky, RISK_THRESHOLDS } from './adapter-health';
import type { VaultState, HealthMetrics, RiskAwareProposal, StrategyID, Position } from './types';

/**
 * Risk-Aware Agent for Yield Optimization
 *
 * This agent analyzes vault state and market conditions to propose
 * safe capital allocation decisions. It prioritizes safety over yield.
 *
 * DECISION RULES:
 * 1. BLOCK UNSAFE: Never deploy to unhealthy adapters
 * 2. DE-RISK: Withdraw from risky positions
 * 3. ALLOCATE: Deploy to healthy, underallocated strategies with good yield
 * 4. IDLE: When no safe opportunities exist
 */
export class RiskAwareAgent {
  private useMockData: boolean;

  constructor(
    private walletClient: any,
    options?: { useMockData?: boolean }
  ) {
    this.useMockData = options?.useMockData ?? false;
  }

  /**
   * Analyze vault state and propose a risk-aware action
   */
  async analyzeRiskAware(vaultState: VaultState): Promise<RiskAwareProposal> {
    // Fetch market yield data
    const marketYields = await fetchYieldData('vvs-finance', 'cronos');

    for (const position of vaultState.positions) {
      // 1. Fetch adapter health (real or mock)
      const health = await this.getAdapterHealth(position.strategyId);

      // 2. RISK RULES - Check if adapter is unsafe
      const riskCheck = isAdapterRisky(health);

      if (riskCheck.risky || health.disabled) {
        // High utilization or drawdown risk -> de-risk
        if (health.utilizationRate > RISK_THRESHOLDS.maxUtilization ||
            health.drawdownRisk > RISK_THRESHOLDS.maxDrawdownRisk) {
          return this.proposeDeRisk(position, health, riskCheck.reasons);
        }
        // Other risk factors -> skip this adapter
        continue;
      }

      // 3. ALLOCATION OPPORTUNITY
      const targetAlloc = vaultState.maxPerStrategy * 0.4;
      const underAllocated = position.allocated < targetAlloc * 0.9;

      // Find yield for this strategy
      const yieldData = marketYields.find(y =>
        y.strategyId.offchain === position.strategyId.offchain
      );
      const currentAPY = parseFloat(yieldData?.apyTotal || '0');
      const goodYield = currentAPY > 5;

      if (underAllocated && goodYield) {
        const deployAmount = Math.min(
          5000,
          vaultState.maxPerStrategy - position.allocated
        );

        return {
          action: 'deploy',
          strategyId: position.strategyId,
          amount: deployAmount,
          reasoning: `Under-allocated (${position.allocated.toFixed(0)}/${vaultState.maxPerStrategy}), healthy adapter, good yield (${currentAPY.toFixed(2)}%)`,
          confidence: 0.85,
          riskInputs: health,
          reversibility: {
            canRevert: true,
            proof: 'Standard withdrawal available via requestWithdraw()',
          },
          expectedState: {
            allocation: position.allocated + deployAmount,
            projectedAPY: currentAPY,
          },
        };
      }
    }

    // 4. NO SAFE OPPORTUNITIES - IDLE
    return {
      action: 'idle',
      strategyId: { onchain: '', offchain: '' },
      amount: 0,
      reasoning: 'No safe opportunities: all adapters unhealthy, at limits, or poor yield',
      confidence: 1.0,
      riskInputs: {
        utilizationRate: 100,
        liquidityScore: 0,
        drawdownRisk: 20,
        disabled: true,
      },
      reversibility: {
        canRevert: true,
        proof: 'No action taken',
      },
      expectedState: {
        allocation: 0,
        projectedAPY: 0,
      },
    };
  }

  /**
   * Check if health metrics indicate an unsafe adapter
   */
  private isUnsafe(health: HealthMetrics): boolean {
    return (
      health.disabled === true ||
      health.utilizationRate > RISK_THRESHOLDS.maxUtilization ||
      health.liquidityScore < RISK_THRESHOLDS.minLiquidityScore ||
      health.drawdownRisk > RISK_THRESHOLDS.maxDrawdownRisk
    );
  }

  /**
   * Propose a de-risking action (withdrawal)
   */
  private proposeDeRisk(
    position: Position,
    health: HealthMetrics,
    reasons: string[]
  ): RiskAwareProposal {
    // Determine withdrawal amount based on risk severity
    let withdrawPct = 0.5; // Default: 50% withdrawal
    if (health.drawdownRisk > RISK_THRESHOLDS.emergencyDrawdownRisk) {
      withdrawPct = 1.0; // Emergency: full withdrawal
    }

    const withdrawAmount = position.allocated * withdrawPct;

    return {
      action: 'withdraw',
      strategyId: position.strategyId,
      amount: withdrawAmount,
      reasoning: `De-risking: ${reasons.join(', ')}`,
      confidence: 0.95,
      riskInputs: health,
      reversibility: {
        canRevert: true,
        proof: 'Funds return to vault idle balance',
      },
      expectedState: {
        allocation: position.allocated - withdrawAmount,
        projectedAPY: 0,
      },
    };
  }

  /**
   * Get adapter health metrics (real or mock)
   */
  private async getAdapterHealth(strategyId: StrategyID): Promise<HealthMetrics> {
    if (this.useMockData) {
      return this.getMockHealth();
    }

    // Real adapter health query
    if (strategyId.onchain && strategyId.onchain !== '') {
      try {
        return await queryAdapterHealth(strategyId.onchain as `0x${string}`);
      } catch (error) {
        console.error('Failed to query adapter health, using conservative defaults:', error);
      }
    }

    // Conservative defaults on error
    return {
      utilizationRate: 100,
      liquidityScore: 0,
      drawdownRisk: 50,
      disabled: true,
    };
  }

  /**
   * Get mock health data for demos
   */
  private getMockHealth(): HealthMetrics {
    const scenarios = ['normal', 'risky', 'allBad'];
    const scenario = scenarios[Math.floor(Math.random() * scenarios.length)];

    switch (scenario) {
      case 'risky':
        return {
          utilizationRate: 97,
          liquidityScore: 25,
          drawdownRisk: 12,
          disabled: false,
        };
      case 'allBad':
        return {
          utilizationRate: 99,
          liquidityScore: 10,
          drawdownRisk: 15,
          disabled: true,
        };
      default:
        return {
          utilizationRate: 82,
          liquidityScore: 85,
          drawdownRisk: 2.1,
          disabled: false,
        };
    }
  }

  /**
   * Enable or disable mock data mode
   */
  setMockMode(enabled: boolean): void {
    this.useMockData = enabled;
  }
}
