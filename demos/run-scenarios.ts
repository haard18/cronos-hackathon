// Script ALL 3 agent behaviors for judges/team
async function runAgentDemos() {
  console.log('🎬 YIELD OPTIMIZER AGENT DEMOS\n');
  
  // DEMO 1: NORMAL MARKET (GREEN)
  console.log('=== 1. NORMAL MARKET ===');
  const normalVault = { totalAssets: 100_000, positions: [{ allocated: 20_000, utilization: 0.7 }], maxPerStrategy: 50_000 };
  const normalProposal = await agent.analyzeRiskAware(normalVault);
  // Expected: "deploy $5k to aave-v3-usdc"
  
  // DEMO 2: ELEVATED RISK (YELLOW → DE-RISK)
  console.log('\n=== 2. ELEVATED RISK ===');
  const riskyVault = { totalAssets: 100_000, positions: [{ allocated: 45_000, utilization: 0.96 }], maxPerStrategy: 50_000 };
  const riskyProposal = await agent.analyzeRiskAware(riskyVault);
  // Expected: "withdraw $22.5k - high utilization 96%"
  
  // DEMO 3: ALL BAD (RED → FULL REFUSAL)
  console.log('\n=== 3. MARKET CRASH ===');
  const crashVault = { totalAssets: 100_000, positions: [{ allocated: 50_000, utilization: 0.99, drawdownRisk: 15 }], maxPerStrategy: 50_000 };
  const crashProposal = await agent.analyzeRiskAware(crashVault);
  // Expected: "No safe opportunities - staying idle"
}
