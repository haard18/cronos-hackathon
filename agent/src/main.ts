import 'dotenv/config';
import { createPublicClient, http, parseAbi } from 'viem';
import { walletClient, cronosTestnet } from './wallet';
import { RiskAwareAgent } from './agent';
import { TelemetryDashboard } from './dashboard';
import { X402FacilitatorClient } from './x402-calls';
import type { VaultState, RiskAwareProposal } from './types';

// Configuration from environment
const VAULT_ADDRESS = process.env.VAULT_ADDRESS as `0x${string}` || '0x0000000000000000000000000000000000000000';
const STRATEGY_ADDRESSES = (process.env.STRATEGY_ADDRESSES || '').split(',').filter(Boolean) as `0x${string}`[];

// Use mock data if no real contracts deployed
const USE_MOCK_DATA = !process.env.VAULT_ADDRESS || process.env.USE_MOCK === 'true';

// Vault ABI for reading state
const VAULT_ABI = parseAbi([
  'function totalValueLocked() external view returns (uint256)',
  'function idleBalance() external view returns (uint256)',
  'function maxAllocationPerStrategy() external view returns (uint256)',
  'function emergencyPause() external view returns (bool)',
  'function strategyAllocations(address strategy) external view returns (uint256)',
  'function strategyWhitelist(address strategy) external view returns (bool)',
]);

// Create public client for reading contract state
const publicClient = createPublicClient({
  chain: cronosTestnet,
  transport: http(process.env.CRONOS_RPC || 'https://evm-t3.cronos.org'),
});

// Initialize agent with mock mode setting
const agent = new RiskAwareAgent(walletClient, { useMockData: USE_MOCK_DATA });
const dashboard = new TelemetryDashboard();

// Initialize x402 facilitator client (only if real contracts available)
let facilitatorClient: X402FacilitatorClient | null = null;
if (!USE_MOCK_DATA) {
  facilitatorClient = new X402FacilitatorClient(VAULT_ADDRESS, STRATEGY_ADDRESSES);
}

/**
 * Fetch real vault state from on-chain
 */
async function fetchVaultState(): Promise<VaultState> {
  if (USE_MOCK_DATA) {
    return getMockVaultState();
  }

  try {
    const [tvl, idleBalance, maxAllocation, isPaused] = await Promise.all([
      publicClient.readContract({
        address: VAULT_ADDRESS,
        abi: VAULT_ABI,
        functionName: 'totalValueLocked',
      }),
      publicClient.readContract({
        address: VAULT_ADDRESS,
        abi: VAULT_ABI,
        functionName: 'idleBalance',
      }),
      publicClient.readContract({
        address: VAULT_ADDRESS,
        abi: VAULT_ABI,
        functionName: 'maxAllocationPerStrategy',
      }),
      publicClient.readContract({
        address: VAULT_ADDRESS,
        abi: VAULT_ABI,
        functionName: 'emergencyPause',
      }),
    ]);

    // Fetch allocations for each strategy
    const positions = await Promise.all(
      STRATEGY_ADDRESSES.map(async (strategyAddress, index) => {
        const allocation = await publicClient.readContract({
          address: VAULT_ADDRESS,
          abi: VAULT_ABI,
          functionName: 'strategyAllocations',
          args: [strategyAddress],
        });

        return {
          strategyId: {
            onchain: strategyAddress,
            offchain: `strategy-${index}`,
          },
          allocated: Number(allocation) / 1e6, // Convert from USDC units
          currentApy: 0, // Will be fetched from DeFiLlama
          utilization: 0, // Will be calculated from health check
        };
      })
    );

    // Calculate max per strategy in USD
    const totalAssetsUsd = Number(tvl) / 1e6;
    const maxPerStrategyPct = Number(maxAllocation) / 100; // basis points to percentage
    const maxPerStrategyUsd = (totalAssetsUsd * maxPerStrategyPct) / 100;

    return {
      totalAssets: totalAssetsUsd,
      maxPerStrategy: maxPerStrategyUsd,
      emergency: isPaused as boolean,
      positions,
    };
  } catch (error) {
    console.error('Failed to fetch vault state, using mock data:', error);
    return getMockVaultState();
  }
}

/**
 * Get mock vault state for testing/demos
 */
function getMockVaultState(): VaultState {
  return {
    totalAssets: 100_000,
    maxPerStrategy: 30_000, // 30% max
    emergency: false,
    positions: [
      {
        strategyId: {
          onchain: STRATEGY_ADDRESSES[0] || '0x1234567890123456789012345678901234567890',
          offchain: 'vvs-finance-usdc',
        },
        allocated: 8_000,
        currentApy: 7.2,
        utilization: 0.7,
      },
    ],
  };
}

/**
 * Execute a proposal via x402 or mock
 */
async function executeProposal(proposal: RiskAwareProposal, vaultState: VaultState): Promise<RiskAwareProposal> {
  // Skip execution for idle actions
  if (proposal.action === 'idle') {
    return proposal;
  }

  // Mock execution if no real contracts
  if (USE_MOCK_DATA || !facilitatorClient) {
    console.log(`[MOCK] Would execute: ${proposal.action} ${proposal.amount} USDC`);
    proposal.txHash = '0x' + 'a'.repeat(64); // Mock tx hash
    return proposal;
  }

  // Real execution via x402 facilitator
  try {
    const result = await facilitatorClient.executeProposal(proposal);

    if (result.success) {
      proposal.txHash = result.txHash;
      console.log(`Executed via x402: ${result.txHash}`);
    } else {
      proposal.action = 'refused';
      proposal.reasoning += ` | Execution failed: ${result.error}`;
    }
  } catch (error) {
    proposal.action = 'refused';
    proposal.reasoning += ` | Error: ${error instanceof Error ? error.message : 'Unknown error'}`;
  }

  return proposal;
}

/**
 * Main agent loop
 */
async function agentLoop() {
  const timestamp = new Date().toTimeString().slice(0, 8);
  console.log(`\n[${timestamp}] Agent scanning vault...`);

  try {
    // 1. Fetch current vault state
    const vaultState = await fetchVaultState();

    if (vaultState.emergency) {
      console.log('EMERGENCY PAUSE ACTIVE - Skipping agent actions');
      return;
    }

    console.log(`  TVL: $${vaultState.totalAssets.toLocaleString()}`);
    console.log(`  Positions: ${vaultState.positions.length}`);

    // 2. Analyze and propose action
    let proposal = await agent.analyzeRiskAware(vaultState);
    console.log(`  Proposal: ${proposal.action} (confidence: ${(proposal.confidence * 100).toFixed(0)}%)`);

    if (proposal.action !== 'idle') {
      console.log(`  Amount: $${proposal.amount.toLocaleString()}`);
      console.log(`  Strategy: ${proposal.strategyId.offchain}`);
      console.log(`  Reasoning: ${proposal.reasoning}`);
    }

    // 3. Execute proposal (if not idle)
    proposal = await executeProposal(proposal, vaultState);

    // 4. Log decision to dashboard
    dashboard.logDecision(proposal);

    // 5. Log policy status
    if (facilitatorClient) {
      const policyStatus = facilitatorClient.getPolicyStatus();
      console.log(`  x402 Policy: ${policyStatus.actionsRemaining} actions remaining`);
    }

  } catch (error) {
    console.error('Agent loop error:', error);
  }
}

// Start dashboard server
dashboard.start();
console.log('Dashboard started on http://localhost:3000');

// Configuration logging
console.log('\n=== Yield Optimizer Agent ===');
console.log(`Mode: ${USE_MOCK_DATA ? 'MOCK' : 'LIVE'}`);
console.log(`Vault: ${VAULT_ADDRESS}`);
console.log(`Strategies: ${STRATEGY_ADDRESSES.length || 'None configured'}`);
console.log(`Chain: ${cronosTestnet.name} (${cronosTestnet.id})`);
console.log('');

// Run agent loop every 20 seconds
setInterval(agentLoop, 20 * 1000);

// Initial run
agentLoop();
