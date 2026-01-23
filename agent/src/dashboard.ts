import express from 'express';
import fs from 'fs';
import path from 'path';
import type { RiskAwareProposal } from './types';
import { X402Policy } from './x402-policy';

interface DashboardLog extends RiskAwareProposal {
  timestamp: string;
  agentVersion: string;
}

interface StrategyStatus {
  id: string;
  onchainAddress: string;
  status: 'healthy' | 'warning' | 'critical' | 'unknown';
  lastAction: DashboardLog | null;
  actionCount: number;
  healthMetrics: {
    utilizationRate: number;
    liquidityScore: number;
    drawdownRisk: number;
  } | null;
}

export class TelemetryDashboard {
  private app = express();
  private logs: DashboardLog[] = [];
  private policy = new X402Policy();
  private server: any = null;

  constructor() {
    this.app.use(express.static(path.join(process.cwd(), 'public')));
    this.app.use(express.json());

    this.setupRoutes();
    this.loadLogs();
  }

  /**
   * Start the dashboard server
   */
  start(port: number = 3000): void {
    if (this.server) {
      console.log('Dashboard already running');
      return;
    }

    this.server = this.app.listen(port, () => {
      console.log(`Dashboard: http://localhost:${port}`);
    });
  }

  /**
   * Setup API routes
   */
  private setupRoutes(): void {
    // Main status endpoint
    this.app.get('/api/status', (req, res) => {
      const recentLogs = this.tailLogs(20);
      const policyStatus = this.policy.getRateLimitStatus();

      res.json({
        strategies: this.parseStrategies(recentLogs),
        recentActions: recentLogs.map(this.formatLogForUI),
        policyLimits: {
          maxTvlPct: '5%',
          maxActionsHour: policyStatus.maxActions,
          actionsUsed: policyStatus.actionsUsed,
          actionsRemaining: policyStatus.actionsRemaining,
          cooldownMs: policyStatus.cooldownMs,
          nextResetAt: policyStatus.nextResetAt,
        },
        stats: this.getStats(),
        uptime: Math.floor(process.uptime()),
      });
    });

    // Health endpoint for monitoring
    this.app.get('/api/health', (req, res) => {
      res.json({
        status: 'healthy',
        uptime: process.uptime(),
        logsCount: this.logs.length,
        lastLogTime: this.logs.length > 0 ? this.logs[this.logs.length - 1].timestamp : null,
      });
    });

    // Strategy details endpoint
    this.app.get('/api/strategy/:id', (req, res) => {
      const strategyId = req.params.id;
      const strategyLogs = this.logs.filter(
        l => l.strategyId.offchain === strategyId || l.strategyId.onchain === strategyId
      );

      if (strategyLogs.length === 0) {
        res.status(404).json({ error: 'Strategy not found' });
        return;
      }

      const lastLog = strategyLogs[strategyLogs.length - 1];
      res.json({
        id: strategyId,
        onchainAddress: lastLog.strategyId.onchain,
        history: strategyLogs.map(this.formatLogForUI),
        stats: {
          totalActions: strategyLogs.length,
          deploys: strategyLogs.filter(l => l.action === 'deploy').length,
          withdraws: strategyLogs.filter(l => l.action === 'withdraw').length,
          refused: strategyLogs.filter(l => l.action === 'refused').length,
        },
      });
    });

    // Logs stream endpoint for real-time updates
    this.app.get('/api/logs/stream', (req, res) => {
      res.setHeader('Content-Type', 'text/event-stream');
      res.setHeader('Cache-Control', 'no-cache');
      res.setHeader('Connection', 'keep-alive');

      const sendLogs = () => {
        const recent = this.tailLogs(5);
        res.write(`data: ${JSON.stringify(recent)}\n\n`);
      };

      const interval = setInterval(sendLogs, 5000);
      sendLogs();

      req.on('close', () => {
        clearInterval(interval);
      });
    });
  }

  /**
   * Log a decision
   */
  logDecision(proposal: RiskAwareProposal): void {
    const logEntry: DashboardLog = {
      ...proposal,
      timestamp: new Date().toISOString(),
      agentVersion: 'v1.0-complete',
    };

    this.logs.push(logEntry);

    // Persist to file
    try {
      fs.appendFileSync('agent-decisions.jsonl', JSON.stringify(logEntry) + '\n');
    } catch (error) {
      console.error('Failed to write log:', error);
    }

    console.log(`LOGGED: ${proposal.action} | ${proposal.reasoning.slice(0, 60)}... (confidence: ${(proposal.confidence * 100).toFixed(0)}%)`);
  }

  /**
   * Load existing logs from file
   */
  private loadLogs(): void {
    try {
      const data = fs.readFileSync('agent-decisions.jsonl', 'utf8');
      this.logs = data
        .split('\n')
        .filter(Boolean)
        .map(line => {
          try {
            return JSON.parse(line);
          } catch {
            return null;
          }
        })
        .filter(Boolean) as DashboardLog[];
      console.log(`Loaded ${this.logs.length} existing logs`);
    } catch (e) {
      console.log('No existing logs found, starting fresh');
    }
  }

  /**
   * Get last N logs
   */
  private tailLogs(n: number): DashboardLog[] {
    return this.logs.slice(-n);
  }

  /**
   * Parse logs into strategy summaries
   */
  private parseStrategies(logs: DashboardLog[]): StrategyStatus[] {
    const strategyMap = new Map<string, DashboardLog[]>();

    for (const log of logs) {
      if (!log.strategyId?.offchain) continue;
      const id = log.strategyId.offchain;
      if (!strategyMap.has(id)) {
        strategyMap.set(id, []);
      }
      strategyMap.get(id)!.push(log);
    }

    return Array.from(strategyMap.entries()).map(([id, strategyLogs]) => {
      const lastLog = strategyLogs[strategyLogs.length - 1];
      const health = lastLog.riskInputs;

      // Determine status based on health metrics
      let status: 'healthy' | 'warning' | 'critical' | 'unknown' = 'unknown';
      if (health) {
        if (health.utilizationRate > 95 || health.drawdownRisk > 10) {
          status = 'critical';
        } else if (health.utilizationRate > 80 || health.liquidityScore < 50) {
          status = 'warning';
        } else {
          status = 'healthy';
        }
      }

      return {
        id,
        onchainAddress: lastLog.strategyId.onchain,
        status,
        lastAction: lastLog,
        actionCount: strategyLogs.length,
        healthMetrics: health ? {
          utilizationRate: health.utilizationRate,
          liquidityScore: health.liquidityScore,
          drawdownRisk: health.drawdownRisk,
        } : null,
      };
    });
  }

  /**
   * Format log entry for UI display
   */
  private formatLogForUI(log: DashboardLog) {
    return {
      timestamp: log.timestamp,
      action: log.action,
      amount: log.amount,
      strategy: log.strategyId.offchain,
      strategyAddress: log.strategyId.onchain,
      confidence: log.confidence,
      reasoning: log.reasoning,
      txHash: log.txHash || null,
      health: log.riskInputs ? {
        utilization: log.riskInputs.utilizationRate,
        liquidity: log.riskInputs.liquidityScore,
        drawdown: log.riskInputs.drawdownRisk,
      } : null,
    };
  }

  /**
   * Get aggregate statistics
   */
  private getStats() {
    const last24h = this.logs.filter(
      l => Date.now() - new Date(l.timestamp).getTime() < 24 * 60 * 60 * 1000
    );

    return {
      totalLogs: this.logs.length,
      last24h: {
        total: last24h.length,
        deploys: last24h.filter(l => l.action === 'deploy').length,
        withdraws: last24h.filter(l => l.action === 'withdraw').length,
        idle: last24h.filter(l => l.action === 'idle').length,
        refused: last24h.filter(l => l.action === 'refused').length,
      },
      averageConfidence: this.logs.length > 0
        ? this.logs.reduce((sum, l) => sum + l.confidence, 0) / this.logs.length
        : 0,
    };
  }
}
