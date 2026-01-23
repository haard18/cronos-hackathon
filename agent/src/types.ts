export interface StrategyID {
  onchain: string;
  offchain: string;
}

export interface Position {
  strategyId: StrategyID;
  allocated: number;
  currentApy: number;
  utilization: number;
}

export interface VaultState {
  totalAssets: number;
  positions: Position[];
  maxPerStrategy: number;
  emergency: boolean;
}

export interface HealthMetrics {
  utilizationRate: number;     // 0-100 percentage
  liquidityScore: number;      // 0-100 score
  drawdownRisk: number;        // 0-100 percentage risk
  disabled?: boolean;          // Optional: adapter disabled flag
}

export type AgentAction = 'deploy' | 'withdraw' | 'idle' | 'refused';

export interface Reversibility {
  canRevert: boolean;
  proof: string;
}

export interface RiskAwareProposal {
  action: AgentAction;
  strategyId: StrategyID;
  amount: number;
  reasoning: string;
  confidence: number;
  riskInputs: HealthMetrics;
  reversibility: Reversibility;
  expectedState: {
    allocation: number;
    projectedAPY: number;
  };
  txHash?: string;
}

// Legacy format for backwards compatibility
export interface LegacyRiskAwareProposal {
  action: AgentAction;
  strategyId: StrategyID;
  amount: number;
  reason: string;
  inputs: {
    apy: number;
    health: HealthMetrics;
    currentAllocation: number;
    maxAllocation: number;
  };
  expectedState: {
    newAllocationPct: number;
    withinBounds: boolean;
  };
  confidence: number;
  txHash?: string;
}
