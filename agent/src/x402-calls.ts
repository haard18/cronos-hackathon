import 'dotenv/config';
import { createPublicClient, http, encodeFunctionData, parseAbi } from 'viem';
import { walletClient, account, cronosTestnet } from './wallet';
import type { RiskAwareProposal } from './types';
import { X402Policy } from './x402-policy';
import { createPermit, type X402Permit, VAULT_FUNCTIONS } from './x402-permit';

/**
 * Vault ABI for interacting with the yield optimizer vault
 */
const VAULT_ABI = parseAbi([
  'function requestDeploy(address strategy, uint256 amount) external',
  'function requestWithdraw(address strategy, uint256 amount) external',
  'function emergencyExit(address strategy) external',
  'function canDeploy(address strategy, uint256 amount) external view returns (bool, string)',
  'function totalValueLocked() external view returns (uint256)',
  'function idleBalance() external view returns (uint256)',
  'function strategyAllocations(address strategy) external view returns (uint256)',
  'function strategyWhitelist(address strategy) external view returns (bool)',
  'function emergencyPause() external view returns (bool)',
]);

/**
 * x402 Facilitator configuration
 */
const FACILITATOR_CONFIG = {
  // Cronos x402 Facilitator endpoint (production)
  endpoint: process.env.X402_FACILITATOR_URL || 'https://x402-facilitator.cronos.org',

  // Timeout for facilitator requests
  timeout: 30000,

  // Retry configuration
  maxRetries: 3,
  retryDelay: 1000,
};

/**
 * Result of an x402 call execution
 */
export interface X402ExecutionResult {
  success: boolean;
  txHash?: `0x${string}`;
  error?: string;
  gasUsed?: bigint;
  blockNumber?: bigint;
  permitUsed: X402Permit;
}

/**
 * x402 Facilitator Client
 *
 * Handles interaction with the Cronos x402 Facilitator for executing
 * vault operations with proper authorization.
 */
export class X402FacilitatorClient {
  private policy: X402Policy;
  private publicClient;
  private vaultAddress: `0x${string}`;
  private strategyAddresses: `0x${string}`[];

  constructor(
    vaultAddress: `0x${string}`,
    strategyAddresses: `0x${string}`[]
  ) {
    this.policy = new X402Policy();
    this.vaultAddress = vaultAddress;
    this.strategyAddresses = strategyAddresses;
    this.publicClient = createPublicClient({
      chain: cronosTestnet,
      transport: http(process.env.CRONOS_RPC || 'https://evm-t3.cronos.org'),
    });
  }

  /**
   * Execute a proposal via the x402 Facilitator
   */
  async executeProposal(proposal: RiskAwareProposal): Promise<X402ExecutionResult> {
    // Step 1: Check policy limits
    const vaultTvl = await this.getVaultTVL();
    const policyCheck = this.policy.canExecute(proposal, Number(vaultTvl) / 1e6);

    if (!policyCheck.allowed) {
      return {
        success: false,
        error: `Policy rejection: ${policyCheck.reason}`,
        permitUsed: {} as X402Permit,
      };
    }

    // Step 2: Create signed permit
    const permit = await createPermit(
      proposal,
      this.vaultAddress,
      this.strategyAddresses
    );

    // Step 3: Pre-validate on-chain
    const canExecute = await this.preValidate(proposal);
    if (!canExecute.valid) {
      return {
        success: false,
        error: `Pre-validation failed: ${canExecute.reason}`,
        permitUsed: permit,
      };
    }

    // Step 4: Execute via facilitator or direct
    try {
      const result = await this.executeViaFacilitator(proposal, permit);
      if (result.success) {
        this.policy.recordAction();
      }
      return result;
    } catch (error) {
      // Fallback to direct execution if facilitator fails
      console.log('Facilitator unavailable, executing directly...');
      return this.executeDirectly(proposal, permit);
    }
  }

  /**
   * Execute via x402 Facilitator (gasless)
   */
  private async executeViaFacilitator(
    proposal: RiskAwareProposal,
    permit: X402Permit
  ): Promise<X402ExecutionResult> {
    const calldata = this.encodeVaultCall(proposal);

    const requestBody = {
      chainId: cronosTestnet.id,
      to: this.vaultAddress,
      data: calldata,
      permit: {
        agent: permit.agent,
        nonce: permit.nonce.toString(),
        maxAmount: permit.maxAmountPerAction.toString(),
        expiry: permit.expiry.toString(),
        signature: permit.signature,
      },
    };

    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), FACILITATOR_CONFIG.timeout);

    try {
      const response = await fetch(`${FACILITATOR_CONFIG.endpoint}/execute`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(requestBody),
        signal: controller.signal,
      });

      clearTimeout(timeoutId);

      if (!response.ok) {
        const error = await response.json();
        throw new Error(error.message || 'Facilitator execution failed');
      }

      const result = await response.json();

      return {
        success: true,
        txHash: result.txHash as `0x${string}`,
        gasUsed: BigInt(result.gasUsed || 0),
        blockNumber: BigInt(result.blockNumber || 0),
        permitUsed: permit,
      };
    } catch (error) {
      clearTimeout(timeoutId);
      throw error;
    }
  }

  /**
   * Execute directly (pays own gas)
   */
  private async executeDirectly(
    proposal: RiskAwareProposal,
    permit: X402Permit
  ): Promise<X402ExecutionResult> {
    const calldata = this.encodeVaultCall(proposal);

    try {
      const txHash = await walletClient.sendTransaction({
        to: this.vaultAddress,
        data: calldata,
        account,
      });

      // Wait for confirmation
      const receipt = await this.publicClient.waitForTransactionReceipt({
        hash: txHash,
      });

      this.policy.recordAction();

      return {
        success: receipt.status === 'success',
        txHash,
        gasUsed: receipt.gasUsed,
        blockNumber: receipt.blockNumber,
        permitUsed: permit,
      };
    } catch (error) {
      return {
        success: false,
        error: error instanceof Error ? error.message : 'Direct execution failed',
        permitUsed: permit,
      };
    }
  }

  /**
   * Encode vault function call
   */
  private encodeVaultCall(proposal: RiskAwareProposal): `0x${string}` {
    const amountInUnits = BigInt(Math.floor(proposal.amount * 1e6));

    switch (proposal.action) {
      case 'deploy':
        return encodeFunctionData({
          abi: VAULT_ABI,
          functionName: 'requestDeploy',
          args: [proposal.strategyId.onchain as `0x${string}`, amountInUnits],
        });

      case 'withdraw':
        return encodeFunctionData({
          abi: VAULT_ABI,
          functionName: 'requestWithdraw',
          args: [proposal.strategyId.onchain as `0x${string}`, amountInUnits],
        });

      default:
        throw new Error(`Unknown action: ${proposal.action}`);
    }
  }

  /**
   * Pre-validate proposal on-chain
   */
  private async preValidate(
    proposal: RiskAwareProposal
  ): Promise<{ valid: boolean; reason?: string }> {
    try {
      // Check if vault is paused
      const isPaused = await this.publicClient.readContract({
        address: this.vaultAddress,
        abi: VAULT_ABI,
        functionName: 'emergencyPause',
      });

      if (isPaused) {
        return { valid: false, reason: 'Vault is paused' };
      }

      // Check if strategy is whitelisted
      const isWhitelisted = await this.publicClient.readContract({
        address: this.vaultAddress,
        abi: VAULT_ABI,
        functionName: 'strategyWhitelist',
        args: [proposal.strategyId.onchain as `0x${string}`],
      });

      if (!isWhitelisted) {
        return { valid: false, reason: 'Strategy not whitelisted' };
      }

      if (proposal.action === 'deploy') {
        const amountInUnits = BigInt(Math.floor(proposal.amount * 1e6));
        const [canDeploy, reason] = await this.publicClient.readContract({
          address: this.vaultAddress,
          abi: VAULT_ABI,
          functionName: 'canDeploy',
          args: [proposal.strategyId.onchain as `0x${string}`, amountInUnits],
        });

        if (!canDeploy) {
          return { valid: false, reason: reason || 'Cannot deploy' };
        }
      }

      return { valid: true };
    } catch (error) {
      // If we can't validate, assume valid and let on-chain checks handle it
      console.warn('Pre-validation failed, proceeding anyway:', error);
      return { valid: true };
    }
  }

  /**
   * Get vault TVL
   */
  async getVaultTVL(): Promise<bigint> {
    try {
      return await this.publicClient.readContract({
        address: this.vaultAddress,
        abi: VAULT_ABI,
        functionName: 'totalValueLocked',
      });
    } catch {
      return BigInt(0);
    }
  }

  /**
   * Get vault idle balance
   */
  async getIdleBalance(): Promise<bigint> {
    try {
      return await this.publicClient.readContract({
        address: this.vaultAddress,
        abi: VAULT_ABI,
        functionName: 'idleBalance',
      });
    } catch {
      return BigInt(0);
    }
  }

  /**
   * Get strategy allocation
   */
  async getStrategyAllocation(strategyAddress: `0x${string}`): Promise<bigint> {
    try {
      return await this.publicClient.readContract({
        address: this.vaultAddress,
        abi: VAULT_ABI,
        functionName: 'strategyAllocations',
        args: [strategyAddress],
      });
    } catch {
      return BigInt(0);
    }
  }

  /**
   * Get policy status
   */
  getPolicyStatus() {
    return {
      actionsRemaining: this.policy.actionsRemaining(),
      cooldownEndsAt: this.policy.cooldownEndsAt(),
    };
  }
}

/**
 * Legacy function for backwards compatibility
 */
export async function prepareX402Call(proposal: RiskAwareProposal, vaultTvl: number) {
  const policy = new X402Policy();
  const policyCheck = policy.canExecute(proposal, vaultTvl);

  if (!policyCheck.allowed) {
    throw new Error(`x402 REFUSAL: ${policyCheck.reason}`);
  }

  const vaultAddress = process.env.VAULT_ADDRESS as `0x${string}` || '0x0000000000000000000000000000000000000000';
  const permit = await createPermit(proposal, vaultAddress, [proposal.strategyId.onchain as `0x${string}`]);

  policy.recordAction();

  return {
    to: vaultAddress,
    data: encodeFunctionData({
      abi: VAULT_ABI,
      functionName: proposal.action === 'deploy' ? 'requestDeploy' : 'requestWithdraw',
      args: [
        proposal.strategyId.onchain as `0x${string}`,
        BigInt(Math.floor(proposal.amount * 1e6)),
      ],
    }),
    value: BigInt(0),
    gasLimit: BigInt(500000),
    permit: {
      agent: permit.agent,
      maxAmount: permit.maxAmountPerAction,
      nonce: permit.nonce,
      expiry: permit.expiry,
      signature: permit.signature,
    },
  };
}
