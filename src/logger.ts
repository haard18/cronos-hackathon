import fs from 'fs';
import type { RiskAwareProposal } from './types';

export class AgentLogger {
  private logFile = 'agent-decisions.jsonl';
  
  logDecision(proposal: RiskAwareProposal, timestamp: string) {
    const logEntry = {
      timestamp,
      agent: 'yield-optimizer-v1',
      ...proposal,
      rawInputs: proposal.inputs
    };
    
    fs.appendFileSync(this.logFile, JSON.stringify(logEntry) + '\n');
    console.log(`📋 LOGGED: ${proposal.reason} (confidence: ${proposal.confidence})`);
  }
}
