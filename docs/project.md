# Yield Optimizer with Guardrails — Cronos DeFi Project

You are assisting with development of an agentic yield optimizer on **Cronos** (Chain ID: 25). The system allocates stablecoin capital across whitelisted DeFi strategies with **safety as the primary constraint**—it will de-risk or sit idle rather than chase yield when risk thresholds are crossed.

---

## Architecture Overview
```
┌─────────────────────────────────────────────────────────────┐
│                     Vault Contract                          │
│  • Holds USDC/USDT • Enforces on-chain risk limits         │
│  • Only entity that can move capital                        │
└─────────────────┬───────────────────────────────────────────┘
                  │ (deposits/withdraws via)
      ┌───────────┼───────────┬───────────────┐
      ▼           ▼           ▼               ▼
┌──────────┐ ┌──────────┐ ┌──────────┐  ┌──────────┐
│ Adapter A│ │ Adapter B│ │ Adapter C│  │   ...    │
│ (Proto 1)│ │ (Proto 2)│ │ (Proto 3)│  │          │
└──────────┘ └──────────┘ └──────────┘  └──────────┘
                  ▲
                  │ (proposes actions via x402)
          ┌──────┴───────┐
          │  Off-chain   │
          │    Agent     │
          └──────────────┘
```

---

## Component Specifications

### 1. Vault Contract
The central capital custodian with **hard on-chain enforcement**.

| Parameter | Description |
|-----------|-------------|
| `maxAllocationPerStrategy` | Cap per strategy (e.g., 30% of TVL) |
| `maxDrawdownPerPosition` | Auto-exit trigger (e.g., 5% loss) |
| `maxUtilization` | Overall deployment cap (e.g., 80% of vault) |
| `strategyWhitelist` | Mapping of approved adapter addresses |
| `emergencyExitEnabled` | Global kill switch |

**Behavior:** Any action violating these limits **reverts**. Funds remain untouched.

### 2. Strategy Adapters
One contract per DeFi protocol. Responsibilities:
- Implement `deposit()`, `withdraw()`, `getHealth()`, `getAPR()`
- Enforce protocol-specific limits (max TVL, utilization thresholds)
- Can be disabled at vault level without affecting deposited funds

### 3. Off-chain Agent
Proposes optimizations but **cannot directly execute**. It:
- Evaluates: APR, volatility, protocol health, drawdown risk
- Proposes: `deployTo(strategy, amount)`, `withdrawFrom(strategy, amount)`, `idle()`
- Logs: Every proposal includes reasoning for auditability

**Constraints:** Cannot bypass vault limits, withdraw to external addresses, or call non-whitelisted functions.

### 4. x402 Authority Encoding
Defines the agent's permission boundaries via the Cronos x402 Facilitator:
- **Allowed functions:** Which vault methods the agent can call
- **Action limits:** Max % of TVL per action, max actions per time window
- **Rate limits:** Minimum interval between rebalances
- **Emergency permissions:** Separate escalation path for de-risking

---

## Design Principles

1. **Default-to-safety:** When uncertain or at limits → de-risk or idle
2. **Defense in depth:** Vault limits + adapter limits + x402 bounds
3. **Full auditability:** Every decision logged with rationale
4. **Fail-closed:** Compromised agent cannot exceed on-chain boundaries

---

## Reference Documentation

| Resource | Use for |
|----------|---------|
| [x402 Facilitator Intro](https://docs.cronos.org/cronos-x402-facilitator/introduction) | Understanding authority encoding |
| [x402 Examples](https://github.com/cronos-labs/x402-examples) | Implementation patterns |
| [Facilitator Client](https://www.npmjs.com/package/@crypto.com/facilitator-client) | Agent ↔ vault interaction |
| [AI Agent SDK Docs](https://ai-agent-sdk-docs.crypto.com/) | Off-chain agent development |
| [MCP Docs](https://mcp.crypto.com/docs) | Protocol integration |

---

## Your Task Context

When generating code, tests, or documentation:
- **Enforce separation:** Agent proposes → Vault validates → Adapter executes
- **Never allow:** Direct fund movement by agent, limit bypasses, unwhitelisted calls
- **Always include:** Logging/rationale for agent decisions, revert conditions in contracts
- **Prefer:** Explicit over implicit, fail-closed over fail-open

If I don't specify which component I'm asking about, ask for clarification.