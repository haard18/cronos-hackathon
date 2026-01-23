import type { RiskAwareProposal } from './types';

export class X402Policy {
  private limits = {
    maxTvlPctPerAction: 0.05,    // 5% of vault TVL
    maxActionsPerHour: 3,
    cooldownMs: 60 * 60 * 1000,  // 1hr
  };

  private recentActions: number[] = [];

  canExecute(proposal: RiskAwareProposal, vaultTvl: number): { allowed: boolean; reason: string } {
    const now = Date.now();
    
    // 1. SIZE LIMIT (Day 3 Goal)
    const pctOfTvl = proposal.amount / vaultTvl;
    if (pctOfTvl > this.limits.maxTvlPctPerAction) {
      return { 
        allowed: false, 
        reason: `Exceeds ${this.limits.maxTvlPctPerAction*100}% TVL limit (${(pctOfTvl*100).toFixed(2)}% requested)` 
      };
    }

    // 2. RATE LIMIT (Day 3 Goal)
    const recent = this.recentActions.filter(ts => now - ts < this.limits.cooldownMs);
    if (recent.length >= this.limits.maxActionsPerHour) {
      return { 
        allowed: false, 
        reason: `Rate limited: ${recent.length}/${this.limits.maxActionsPerHour} actions/hour` 
      };
    }

    return { allowed: true, reason: 'Within x402 bounds' };
  }

  recordAction() {
    this.recentActions.push(Date.now());
    // Cleanup old actions
    this.recentActions = this.recentActions.filter(ts =>
      Date.now() - ts < this.limits.cooldownMs
    );
  }

  /**
   * Get number of actions remaining in current time window
   */
  actionsRemaining(): number {
    const now = Date.now();
    const recent = this.recentActions.filter(ts => now - ts < this.limits.cooldownMs);
    return Math.max(0, this.limits.maxActionsPerHour - recent.length);
  }

  /**
   * Get timestamp when cooldown ends (or 0 if no cooldown)
   */
  cooldownEndsAt(): number {
    if (this.recentActions.length === 0) return 0;
    const oldestInWindow = Math.min(...this.recentActions);
    return oldestInWindow + this.limits.cooldownMs;
  }

  /**
   * Get current limits configuration
   */
  getLimits() {
    return { ...this.limits };
  }

  /**
   * Get rate limit status
   */
  getRateLimitStatus() {
    const now = Date.now();
    const recent = this.recentActions.filter(ts => now - ts < this.limits.cooldownMs);
    return {
      actionsUsed: recent.length,
      actionsRemaining: this.actionsRemaining(),
      maxActions: this.limits.maxActionsPerHour,
      cooldownMs: this.limits.cooldownMs,
      nextResetAt: this.cooldownEndsAt(),
    };
  }
}
