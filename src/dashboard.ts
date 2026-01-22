import express from 'express';
import fs from 'fs';
import type { RiskAwareProposal } from './types';

export class TelemetryDashboard {
  private app = express();
  private logs: any[] = [];

  constructor() {
    this.app.use(express.static('public'));
    this.app.use(express.json());
    
    // Day 3 Goal: Live dashboard
    this.app.get('/api/status', (req, res) => {
      const recentLogs = this.tailLogs(10);
      res.json({
        strategies: this.parseStrategies(recentLogs),
        recentActions: recentLogs,
        policyLimits: {
          maxTvlPct: '5%',
          maxActionsHour: 3,
          activeCooldowns: recentLogs.filter(l => 
            Date.now() - new Date(l.timestamp).getTime() < 60*60*1000
          ).length
        },
        uptime: process.uptime()
      });
    });

    this.loadLogs();
    this.app.listen(3000, () => {
      console.log('📊 Dashboard: http://localhost:3000/api/status');
    });
  }

  logDecision(proposal: RiskAwareProposal) {
    const logEntry = { 
      ...proposal, 
      timestamp: new Date().toISOString(),
      agentVersion: 'v1.0-tanisha-complete'
    };
    
    this.logs.push(logEntry);
    fs.appendFileSync('agent-decisions.jsonl', JSON.stringify(logEntry) + '\n');
    
    console.log(`📋 LOGGED: ${proposal.reason} (confidence: ${proposal.confidence})`);
  }

  private loadLogs() {
    try {
      const data = fs.readFileSync('agent-decisions.jsonl', 'utf8');
      this.logs = data.split('\n').filter(Boolean).map(JSON.parse);
    } catch (e) {
      console.log('📄 No existing logs found');
    }
  }

  private tailLogs(n: number) {
    return this.logs.slice(-n);
  }

  private parseStrategies(logs: any[]) {
    const strategyIds = [...new Set(logs.map(l => l.strategyId.offchain))];
    return strategyIds.map(id => ({
      id,
      status: 'healthy',
      lastAction: logs.find(l => l.strategyId.offchain === id),
      actionCount: logs.filter(l => l.strategyId.offchain === id).length
    }));
  }
}
