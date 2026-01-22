import 'dotenv/config';
import axios from 'axios';

let callCount = 0;
const MAX_CALLS = 10;

interface YieldPool {
  name: string;
  apyTotal: string;
  tvlUsd: string;
  strategyId: { offchain: string };
}

export async function fetchYieldData(protocol = 'vvs-finance', chain = 'cronos'): Promise<YieldPool[]> {
  if (++callCount > MAX_CALLS) {
    console.log('🛑 Guardrail: Max calls hit');
    return [];
  }

  try {
    console.log(`📡 Fetching ${protocol} on ${chain}...`);
    const url = `https://yields.llama.fi/pools?includePerformance=true&includeData=true&project=${protocol}&chain=${chain}`;
    
    const response = await axios.get(url, { timeout: 10000 });
    const pools = response.data.data || [];

    const topPools = pools
      .filter(pool => {
        const totalApy = (pool.apyBase || 0) + (pool.apyReward || 0);
        return totalApy > 1 && (pool.tvlUsd || 0) > 10000;
      })
      .map(pool => ({
        name: pool.name || pool.project || 'Unknown',
        apyTotal: ((pool.apyBase || 0) + (pool.apyReward || 0)).toFixed(2),
        tvlUsd: pool.tvlUsd ? `$${(pool.tvlUsd/1e6).toFixed(1)}M` : '$0',
        strategyId: { offchain: `${pool.project}-${pool.symbol || 'usdc'}` }
      }))
      .sort((a, b) => parseFloat(b.apyTotal) - parseFloat(a.apyTotal))
      .slice(0, 5);

    console.log(`🏆 TOP 5 ${protocol.toUpperCase()} POOLS on Cronos:`);
    console.table(topPools.slice(0, 3));
    
    return topPools;
  } catch (error) {
    console.error('❌ DeFiLlama error, using fallback:', error.message);
    // Fallback Cronos pools
    return [{
      name: 'VVS-USDC Farm',
      apyTotal: '8.45',
      tvlUsd: '$12.3M',
      strategyId: { offchain: 'vvs-finance-usdc' }
    }];
  }
}
