import 'dotenv/config';
import { createPublicClient, http, parseAbi } from 'viem';
import { cronosTestnet } from './wallet';
import type { HealthMetrics } from './types';

/**
 * Strategy Adapter ABI for health queries
 */
const ADAPTER_ABI = parseAbi([
  'function healthCheck() external view returns (bool)',
  'function totalDeployed() external view returns (uint256)',
  'function name() external view returns (string)',
  'function active() external view returns (bool)',
  'function killed() external view returns (bool)',
]);

/**
 * VVS Finance specific ABIs for pool health
 */
const VVS_PAIR_ABI = parseAbi([
  'function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast)',
  'function token0() external view returns (address)',
  'function token1() external view returns (address)',
  'function totalSupply() external view returns (uint256)',
]);

/**
 * Create a public client for reading contract state
 */
const publicClient = createPublicClient({
  chain: cronosTestnet,
  transport: http(process.env.CRONOS_RPC || 'https://evm-t3.cronos.org'),
});

/**
 * Adapter health status
 */
export interface AdapterHealthStatus {
  address: `0x${string}`;
  name: string;
  isHealthy: boolean;
  isActive: boolean;
  isKilled: boolean;
  totalDeployed: bigint;
  metrics: HealthMetrics;
  lastChecked: number;
}

/**
 * Query health metrics for a strategy adapter
 *
 * @param adapterAddress The adapter contract address
 * @returns Health metrics for the adapter
 */
export async function queryAdapterHealth(
  adapterAddress: `0x${string}`
): Promise<HealthMetrics> {
  try {
    // Get basic adapter health
    const [isHealthy, isActive, isKilled] = await Promise.all([
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'healthCheck',
      }),
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'active',
      }),
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'killed',
      }),
    ]);

    // Calculate metrics based on adapter state
    // In production, these would come from protocol-specific queries
    const utilizationRate = isActive && !isKilled ? 50 : 100; // Estimate
    const liquidityScore = isHealthy ? 80 : 20;
    const drawdownRisk = isKilled ? 100 : isActive ? 5 : 20;

    return {
      utilizationRate,
      liquidityScore,
      drawdownRisk,
    };
  } catch (error) {
    console.error(`Failed to query adapter health for ${adapterAddress}:`, error);
    // Return conservative metrics on error
    return {
      utilizationRate: 100, // Assume fully utilized (unsafe)
      liquidityScore: 0,    // Assume no liquidity
      drawdownRisk: 50,     // Assume moderate risk
    };
  }
}

/**
 * Get full health status for an adapter
 */
export async function getAdapterHealthStatus(
  adapterAddress: `0x${string}`
): Promise<AdapterHealthStatus> {
  try {
    const [isHealthy, isActive, isKilled, totalDeployed, name] = await Promise.all([
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'healthCheck',
      }),
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'active',
      }),
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'killed',
      }),
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'totalDeployed',
      }),
      publicClient.readContract({
        address: adapterAddress,
        abi: ADAPTER_ABI,
        functionName: 'name',
      }).catch(() => 'Unknown'),
    ]);

    const metrics = await queryAdapterHealth(adapterAddress);

    return {
      address: adapterAddress,
      name: name as string,
      isHealthy: isHealthy as boolean,
      isActive: isActive as boolean,
      isKilled: isKilled as boolean,
      totalDeployed: totalDeployed as bigint,
      metrics,
      lastChecked: Date.now(),
    };
  } catch (error) {
    console.error(`Failed to get adapter health status for ${adapterAddress}:`, error);
    return {
      address: adapterAddress,
      name: 'Unknown',
      isHealthy: false,
      isActive: false,
      isKilled: true,
      totalDeployed: BigInt(0),
      metrics: {
        utilizationRate: 100,
        liquidityScore: 0,
        drawdownRisk: 100,
      },
      lastChecked: Date.now(),
    };
  }
}

/**
 * Query VVS Finance pool health (specific to VVS adapter)
 */
export async function queryVVSPoolHealth(
  pairAddress: `0x${string}`,
  usdcAddress: `0x${string}`
): Promise<{
  healthy: boolean;
  usdcReserve: bigint;
  pairedReserve: bigint;
  totalSupply: bigint;
  utilizationEstimate: number;
}> {
  try {
    const [reserves, totalSupply, token0] = await Promise.all([
      publicClient.readContract({
        address: pairAddress,
        abi: VVS_PAIR_ABI,
        functionName: 'getReserves',
      }),
      publicClient.readContract({
        address: pairAddress,
        abi: VVS_PAIR_ABI,
        functionName: 'totalSupply',
      }),
      publicClient.readContract({
        address: pairAddress,
        abi: VVS_PAIR_ABI,
        functionName: 'token0',
      }),
    ]);

    const [reserve0, reserve1] = reserves as [bigint, bigint, number];
    const isToken0Usdc = (token0 as string).toLowerCase() === usdcAddress.toLowerCase();

    const usdcReserve = isToken0Usdc ? reserve0 : reserve1;
    const pairedReserve = isToken0Usdc ? reserve1 : reserve0;

    // Check pool health:
    // - Has reasonable liquidity (>$10k in USDC)
    // - Reserves are not empty
    const minLiquidity = BigInt(10_000 * 1e6); // $10k USDC
    const healthy = usdcReserve > minLiquidity && pairedReserve > BigInt(0);

    // Estimate utilization (simplified)
    const utilizationEstimate = healthy ? 30 : 100;

    return {
      healthy,
      usdcReserve,
      pairedReserve,
      totalSupply: totalSupply as bigint,
      utilizationEstimate,
    };
  } catch (error) {
    console.error(`Failed to query VVS pool health for ${pairAddress}:`, error);
    return {
      healthy: false,
      usdcReserve: BigInt(0),
      pairedReserve: BigInt(0),
      totalSupply: BigInt(0),
      utilizationEstimate: 100,
    };
  }
}

/**
 * Query health for all configured adapters
 */
export async function queryAllAdaptersHealth(
  adapterAddresses: `0x${string}`[]
): Promise<Map<string, AdapterHealthStatus>> {
  const results = new Map<string, AdapterHealthStatus>();

  const healthPromises = adapterAddresses.map(async (address) => {
    const status = await getAdapterHealthStatus(address);
    return { address, status };
  });

  const healthResults = await Promise.all(healthPromises);

  for (const { address, status } of healthResults) {
    results.set(address, status);
  }

  return results;
}

/**
 * Compute aggregate health score across all adapters
 */
export function computeAggregateHealthScore(
  healthStatuses: AdapterHealthStatus[]
): {
  score: number;          // 0-100
  healthyCount: number;
  totalCount: number;
  recommendation: 'deploy' | 'hold' | 'withdraw';
} {
  const totalCount = healthStatuses.length;
  const healthyCount = healthStatuses.filter(s => s.isHealthy && s.isActive && !s.isKilled).length;

  // Calculate weighted score
  let totalScore = 0;
  for (const status of healthStatuses) {
    const adapterScore =
      (status.isHealthy ? 40 : 0) +
      (status.isActive ? 30 : 0) +
      (!status.isKilled ? 30 : 0);
    totalScore += adapterScore;
  }

  const score = totalCount > 0 ? Math.round(totalScore / totalCount) : 0;

  // Determine recommendation
  let recommendation: 'deploy' | 'hold' | 'withdraw';
  if (score >= 80 && healthyCount === totalCount) {
    recommendation = 'deploy';
  } else if (score >= 50) {
    recommendation = 'hold';
  } else {
    recommendation = 'withdraw';
  }

  return {
    score,
    healthyCount,
    totalCount,
    recommendation,
  };
}

/**
 * Risk thresholds for decision making
 */
export const RISK_THRESHOLDS = {
  maxUtilization: 95,       // Withdraw if > 95%
  minLiquidityScore: 30,    // Block deposits if < 30
  maxDrawdownRisk: 10,      // Withdraw if > 10%
  emergencyDrawdownRisk: 25, // Emergency exit if > 25%
} as const;

/**
 * Check if adapter metrics indicate risk
 */
export function isAdapterRisky(metrics: HealthMetrics): {
  risky: boolean;
  reasons: string[];
} {
  const reasons: string[] = [];

  if (metrics.utilizationRate > RISK_THRESHOLDS.maxUtilization) {
    reasons.push(`High utilization: ${metrics.utilizationRate}%`);
  }

  if (metrics.liquidityScore < RISK_THRESHOLDS.minLiquidityScore) {
    reasons.push(`Low liquidity score: ${metrics.liquidityScore}`);
  }

  if (metrics.drawdownRisk > RISK_THRESHOLDS.maxDrawdownRisk) {
    reasons.push(`Elevated drawdown risk: ${metrics.drawdownRisk}%`);
  }

  return {
    risky: reasons.length > 0,
    reasons,
  };
}
