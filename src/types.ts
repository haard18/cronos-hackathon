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
  utilization: number;
  liquidityScore: number;
  drawdownRisk: number;
  disabled: boolean;
}

export type AgentAction = 'deploy' | 'withdraw' | 'idle' | 'refused';

export interface RiskAwareProposal {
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
