---
name: Complete Yield Optimizer
overview: Build a production-ready agentic yield optimizer on Cronos with on-chain risk guardrails, x402 authority encoding, and real protocol integrations. The system prioritizes safety over yield, with multi-layered defense mechanisms.
todos:
  - id: fix-vault-bug
    content: Fix critical Vault.sol allocation bug (line 219) - use totalValueLocked() instead of totalCapital
    status: pending
  - id: deploy-scripts
    content: Create Foundry deployment scripts for Vault + adapters to Cronos testnet
    status: pending
  - id: real-adapters
    content: Build production adapters for Aave V3, VVS Finance, and Tectonic protocols
    status: pending
  - id: x402-permits
    content: Implement EIP-712 x402 permit generation and signing in agent
    status: pending
  - id: x402-execution
    content: Integrate @crypto.com/facilitator-client for x402 call execution
    status: pending
  - id: adapter-health
    content: Create adapter-health.ts module to query real on-chain health metrics
    status: pending
  - id: agent-integration
    content: Replace mock data in agent.ts with real contract calls via viem
    status: pending
  - id: dashboard-upgrade
    content: Enhance dashboard UI with real-time health indicators and Chart.js visualizations
    status: pending
  - id: integration-tests
    content: Write end-to-end integration tests for agent → x402 → vault flow
    status: pending
  - id: testnet-validation
    content: Deploy to Cronos testnet and run 24-hour live validation with monitoring
    status: pending
---

# Complete Yield Optimizer Implementation Plan

## Current State Analysis

### Smart Contracts (Cronos) ✅ Strong Foundation

- **[cronos/src/Vault.sol](cronos/src/Vault.sol)**: Core vault with comprehensive guardrails (448 lines)
  - ✅ Emergency pause, allocation limits, whitelist enforcement
  - ✅ Complete event logging for auditability
  - ⚠️ **CRITICAL BUG**: Line 219 uses `totalCapital` for allocation checks, causing chicken-egg problem on first deployment (should use `totalValueLocked()`)
  - ✅ Comprehensive test coverage in [cronos/test/VaultIntegration.t.sol](cronos/test/VaultIntegration.t.sol)

- **[cronos/src/StrategyAdapter.sol](cronos/src/StrategyAdapter.sol)**: Abstract adapter base (273 lines)
  - ✅ Vault-only access control, health checks, kill switches
  - ✅ Clean separation of concerns

- **[cronos/src/adapters/MockStrategyAdapter.sol](cronos/src/adapters/MockStrategyAdapter.sol)**: Test implementation (220 lines)
  - ✅ Per-call and total deposit limits
  - ⚠️ Need real protocol adapters (Aave, VVS Finance, Tectonic)

### Off-Chain Agent (TypeScript) 🟡 Needs Integration

- **[agent/src/agent.ts](agent/src/agent.ts)**: Risk-aware decision engine (103 lines)
  - ✅ Risk evaluation logic (utilization, drawdown, liquidity)
  - ✅ De-risk proposals when thresholds exceeded
  - ⚠️ Uses mock health data, needs real adapter integration

- **[agent/src/x402-policy.ts](agent/src/x402-policy.ts)**: Off-chain policy enforcement (44 lines)
  - ✅ TVL percentage limits (5%), rate limiting (3/hour)
  - ⚠️ Not integrated with actual x402 Facilitator

- **[agent/src/x402-calls.ts](agent/src/x402-calls.ts)** & **[agent/src/x402-permit.ts](agent/src/x402-permit.ts)**: Stub implementations
  - ❌ Placeholder code, needs real x402 integration

- **[agent/src/dashboard.ts](agent/src/dashboard.ts)**: Telemetry server (72 lines)
  - ✅ Express API, JSONL logging
  - ✅ Basic web UI at [agent/public/index.html](agent/public/index.html)

---

## Architecture Flow

```mermaid
graph TB
    subgraph OffChain [Off-Chain Components]
        Agent[Risk-Aware Agent]
        X402Policy[x402 Policy Layer]
        Dashboard[Telemetry Dashboard]
    end
    
    subgraph X402Layer [x402 Facilitator]
        Facilitator[Cronos x402 Facilitator]
        PermitValidator[Permit Validator]
    end
    
    subgraph OnChain [On-Chain Components]
        Vault[Vault Contract]
        AdapterA[Aave Adapter]
        AdapterB[VVS Adapter]
        AdapterC[Tectonic Adapter]
    end
    
    subgraph Protocols [DeFi Protocols]
        Aave[Aave V3]
        VVS[VVS Finance]
        Tectonic[Tectonic]
    end
    
    Agent -->|1. Fetch vault state| Vault
    Agent -->|2. Analyze risk| X402Policy
    X402Policy -->|3. Check bounds| Facilitator
    Facilitator -->|4. Validate permit| PermitValidator
    PermitValidator -->|5. Execute if allowed| Vault
    Vault -->|6. Deploy capital| AdapterA
    Vault -->|6. Deploy capital| AdapterB
    Vault -->|6. Deploy capital| AdapterC
    AdapterA -->|7. Interact| Aave
    AdapterB -->|7. Interact| VVS
    AdapterC -->|7. Interact| Tectonic
    Agent -->|Log decisions| Dashboard
```

---

## Implementation Phases

### Phase 1: Fix Critical Bugs & Deploy Contracts

**Priority: CRITICAL**

#### 1.1 Fix Vault Allocation Bug

- **File**: [cronos/src/Vault.sol](cronos/src/Vault.sol) line 219
- **Change**: Replace `totalCapital` with `totalValueLocked()` in allocation check
- **Rationale**: Prevents first-deployment deadlock identified in tests

#### 1.2 Create Deployment Scripts

- **New file**: `cronos/script/Deploy.s.sol`
- **Deploy sequence**:

  1. Deploy MockUSDC (or use existing Cronos testnet USDC)
  2. Deploy Vault with 30% max allocation per strategy
  3. Deploy 2-3 strategy adapters (start with mocks, then real)
  4. Whitelist adapters in Vault
  5. Fund vault with initial capital

- **Output**: Contract addresses to `.env` for agent

#### 1.3 Build Real Protocol Adapters

- **New files**: 
  - `cronos/src/adapters/AaveV3Adapter.sol`
  - `cronos/src/adapters/VVSFinanceAdapter.sol`
  - `cronos/src/adapters/TectonicAdapter.sol`
- **Each adapter must**:
  - Implement `_deposit()` and `_withdraw()` for specific protocol
  - Implement `healthCheck()` with protocol-specific logic:
    - Aave: Check utilization rate < 95%, pool not paused
    - VVS: Check liquidity depth, pool TVL > threshold
    - Tectonic: Check collateral ratio, borrow utilization
  - Implement `totalDeployed()` by querying protocol balances
- **Reference**: Aave V3 docs, VVS Finance contracts on Cronos

---

### Phase 2: Integrate x402 Facilitator

**Priority: HIGH** (Core security mechanism)

#### 2.1 Install x402 Dependencies

- **File**: [agent/package.json](agent/package.json)
- **Add**: `@crypto.com/facilitator-client` (from npm)
- **Add**: `@crypto.com/ai-agent-sdk` (if needed for MCP integration)

#### 2.2 Implement x402 Permit Generation

- **File**: [agent/src/x402-permit.ts](agent/src/x402-permit.ts)
- **Replace stub with**:
  - EIP-712 typed data structure for x402 permits
  - Sign with agent's private key using viem
  - Include: agent address, vault address, allowed functions, expiry, nonce
- **Reference**: [x402 examples repo](https://github.com/cronos-labs/x402-examples)

#### 2.3 Implement x402 Call Execution

- **File**: [agent/src/x402-calls.ts](agent/src/x402-calls.ts)
- **Replace stub with**:
  - Encode `requestDeploy(address, uint256)` and `requestWithdraw(address, uint256)` calldata
  - Submit via x402 Facilitator client
  - Handle facilitator rejections (log and mark as `refused`)
  - Return transaction hash on success

#### 2.4 Update Agent to Use x402

- **File**: [agent/src/agent.ts](agent/src/agent.ts)
- **Changes**:
  - Remove mock health data (lines 91-101)
  - Add real adapter health queries via contract calls
  - Integrate x402 permit creation before proposals
- **File**: [agent/src/main.ts](agent/src/main.ts)
- **Changes**:
  - Replace mock vault state with real contract reads
  - Call x402 execution functions instead of mocks

---

### Phase 3: Real Adapter Health Integration

**Priority: HIGH** (Safety depends on accurate health data)

#### 3.1 Create Adapter Health Query Module

- **New file**: `agent/src/adapter-health.ts`
- **Functionality**:
  - Query each adapter's `healthCheck()` view function
  - Query protocol-specific metrics:
    - Aave: `getReserveData()` for utilization rate
    - VVS: Pool reserves and liquidity
    - Tectonic: Market liquidity and borrow rates
  - Calculate composite health score (0-100)
  - Return `HealthMetrics` matching [agent/src/types.ts](agent/src/types.ts)

#### 3.2 Integrate with Agent Decision Logic

- **File**: [agent/src/agent.ts](agent/src/agent.ts)
- **Replace line 86-101** with:
  ```typescript
  private async getAdapterHealth(strategyId: StrategyID): Promise<HealthMetrics> {
    return await queryAdapterHealth(strategyId.onchain);
  }
  ```

- **Add risk thresholds**:
  - Utilization > 95% → Withdraw 50%
  - Drawdown risk > 10% → Withdraw 100%
  - Liquidity score < 30 → Refuse new deposits

---

### Phase 4: Enhanced Monitoring & Dashboard

**Priority: MEDIUM** (Improves observability)

#### 4.1 Upgrade Dashboard UI

- **File**: [agent/public/index.html](agent/public/index.html)
- **Add**:
  - Real-time strategy health indicators (green/yellow/red)
  - Chart.js visualization of allocation over time
  - x402 policy status (actions remaining, cooldown timers)
  - Recent transaction links to Cronoscan

#### 4.2 Add Alerting System

- **New file**: `agent/src/alerts.ts`
- **Functionality**:
  - Webhook notifications for critical events:
    - Emergency exit triggered
    - Health check failures
    - x402 rejections
    - Vault pause activated
  - Log to separate `alerts.jsonl` file

#### 4.3 Enhance Logging

- **File**: [agent/src/logger.ts](agent/src/logger.ts)
- **Add structured logging**:
  - Separate log levels (DEBUG, INFO, WARN, ERROR)
  - Include gas costs, execution times
  - Add correlation IDs for tracing proposals → transactions

---

### Phase 5: Testing & Hardening

**Priority: HIGH** (Before mainnet)

#### 5.1 Expand Smart Contract Tests

- **File**: [cronos/test/VaultIntegration.t.sol](cronos/test/VaultIntegration.t.sol)
- **Add tests for**:
  - Real adapter interactions (fork tests against Cronos testnet)
  - Multi-strategy rebalancing scenarios
  - Emergency exit under various failure conditions
  - Reentrancy attack attempts
  - Allocation limit edge cases with fixed bug

#### 5.2 Agent Integration Tests

- **New file**: `agent/test/integration.test.ts`
- **Test scenarios**:
  - Full cycle: analyze → propose → x402 permit → execute → verify
  - Rate limit enforcement (4th action in 1 hour should fail)
  - TVL limit enforcement (6% allocation should fail)
  - Health check failure handling

#### 5.3 End-to-End Testnet Validation

- **Deploy to Cronos Testnet**
- **Run 24-hour live test**:
  - Agent makes real decisions every 5 minutes
  - Monitor for: failed transactions, incorrect accounting, stuck funds
  - Validate: all events logged, dashboard updates, x402 permits valid

---

### Phase 6: Production Readiness

**Priority: MEDIUM** (Polish & documentation)

#### 6.1 Security Audit Prep

- **Document**: All trust assumptions, privilege escalation paths
- **Create**: Threat model diagram
- **List**: Known limitations (e.g., oracle dependencies, protocol risks)

#### 6.2 Operational Runbooks

- **Create**: `docs/runbooks/`
  - Emergency shutdown procedure
  - Adapter whitelisting process
  - Agent key rotation
  - Vault parameter updates

#### 6.3 User Documentation

- **Create**: `docs/user-guide.md`
  - How to deposit/withdraw from vault
  - Understanding risk parameters
  - Reading dashboard metrics
  - Interpreting agent decisions

---

## Key Files to Modify

### Smart Contracts

1. **[cronos/src/Vault.sol](cronos/src/Vault.sol)** - Fix allocation bug (line 219)
2. **[cronos/src/adapters/](cronos/src/adapters/)** - Add real protocol adapters (3 new files)
3. **[cronos/script/Deploy.s.sol](cronos/script/Deploy.s.sol)** - Create deployment script (new file)

### Agent

4. **[agent/src/x402-permit.ts](agent/src/x402-permit.ts)** - Implement EIP-712 signing
5. **[agent/src/x402-calls.ts](agent/src/x402-calls.ts)** - Integrate facilitator client
6. **[agent/src/agent.ts](agent/src/agent.ts)** - Replace mocks with real queries
7. **[agent/src/adapter-health.ts](agent/src/adapter-health.ts)** - Create health query module (new file)
8. **[agent/src/main.ts](agent/src/main.ts)** - Connect to deployed contracts

### Infrastructure

9. **[agent/.env](agent/.env)** - Add contract addresses after deployment
10. **[agent/public/index.html](agent/public/index.html)** - Enhance dashboard UI

---

## Risk Mitigation Strategy

### Defense Layer 1: On-Chain Guardrails (Vault)

- ✅ Allocation limits (30% per strategy)
- ✅ Whitelist enforcement
- ✅ Emergency pause
- ✅ Health checks before deployment

### Defense Layer 2: x402 Authority Encoding

- 🔨 TVL percentage limits (5% per action)
- 🔨 Rate limits (3 actions/hour)
- 🔨 Function whitelist (only `requestDeploy`/`requestWithdraw`)
- 🔨 Time-bounded permits (24h expiry)

### Defense Layer 3: Agent Logic

- ✅ Risk-aware decision making
- ✅ Prefer idle over unsafe
- 🔨 Real-time health monitoring
- ✅ Full auditability (JSONL logs)

### Defense Layer 4: Adapter Isolation

- ✅ One adapter = one protocol
- ✅ Vault-only access control
- ✅ Kill switches per adapter
- 🔨 Protocol-specific health checks

**Legend**: ✅ Implemented | 🔨 Needs work | ❌ Missing

---

## Success Criteria

### Functional Requirements

- [ ] Agent successfully deploys to 3+ real protocols on Cronos testnet
- [ ] All deployments respect allocation limits (no reverts)
- [ ] Agent correctly de-risks when utilization > 95%
- [ ] Agent refuses deployment when all strategies unhealthy
- [ ] x402 permits validate and execute on-chain
- [ ] Dashboard shows real-time strategy health

### Safety Requirements

- [ ] No funds lost during 24h testnet run
- [ ] Emergency exit recovers 100% of deployed capital
- [ ] Killed adapter prevents new deposits but allows withdrawals
- [ ] Rate limits enforced (4th action in 1h fails)
- [ ] TVL limits enforced (6% allocation fails)

### Observability Requirements

- [ ] Every decision logged with reasoning
- [ ] All transactions traceable via Cronoscan links
- [ ] Dashboard updates within 5 seconds of agent action
- [ ] Alerts triggered for emergency events

---

## Estimated Complexity

- **Phase 1**: 4-6 hours (contract fixes, deployment scripts, 1-2 real adapters)
- **Phase 2**: 3-4 hours (x402 integration, EIP-712 signing)
- **Phase 3**: 2-3 hours (health query module, agent integration)
- **Phase 4**: 2-3 hours (dashboard enhancements, alerting)
- **Phase 5**: 4-6 hours (comprehensive testing)
- **Phase 6**: 2-3 hours (documentation, runbooks)

**Total**: 17-25 hours for production-ready system