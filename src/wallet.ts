import 'dotenv/config';
import { createWalletClient, http, defineChain } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';

export const cronosTestnet = defineChain({
  id: 338,
  name: 'Cronos Testnet',
  network: 'cronos-testnet',
  nativeCurrency: { decimals: 18, name: 'testCRO', symbol: 'TCRO' },
  rpcUrls: {
    default: { http: ['https://evm-t3.cronos.org'] },
    public: { http: ['https://evm-t3.cronos.org'] },
  },
  blockExplorers: {
    default: { name: 'Cronoscan', url: 'https://testnet.cronoscan.com' },
  },
  testnet: true,
});

export const account = privateKeyToAccount(`0x${process.env.PRIVATE_KEY}`);
export const walletClient = createWalletClient({
  account,
  chain: cronosTestnet,
  transport: http(process.env.CRONOS_RPC || 'https://evm-t3.cronos.org'),
});
