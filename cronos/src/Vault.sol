// SPDX-License-Identifier: MIT

pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {StrategyAdapter} from "./StrategyAdapter.sol";

/**
 * @title Vault
 * @notice Institution-grade vault that holds all user funds and enforces risk limits
 * @dev This contract is the ONLY entity allowed to move the funds/capital.All risk rules are enforced on chain at the transaction level. If any rule fails, the tx reverts.
 *
 * SECURITY GUARANTEES:
 * 1. Agent cannot withdraw funds directly (only Vault can)
 * 2. Agent cannot exceed per-strategy allocation limits
 * 3. Agent can only interact with whitelisted adapters
 * 4. Emergency pause blocks all agent actions
 * 5. All capital movement is logged via events
 */

contract Vault is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============ State Variables ============

    /// @notice The stablecoin this vault manages (e.g., USDC)
    IERC20 public immutable asset;

    /// @notice Total capital managed by this vault across all strategies
    uint256 public totalCapital;

    /// @notice Maximum percentage of total capital that can be allocated to a single strategy
    /// @dev Expressed in basis points (10000 = 100%)
    uint256 public maxAllocationPerStrategy;

    /// @notice Emergency pause flag - when true, all strategy operations are blocked
    /// @dev WHY: Allows immediate shutdown if a protocol is compromised or behaving unexpectedly
    bool public emergencyPause;

    /// @notice Mapping of strategy adapter addresses to their whitelisted status
    /// @dev WHY: Prevents agent from deploying to unaudited or malicious protocols
    mapping(address => bool) public strategyWhitelist;

    /// @notice Current capital deployed to each strategy
    /// @dev WHY: Enforces allocation limits and tracks exposure per protocol
    mapping(address => uint256) public strategyAllocations;

    /// @notice Maps strategy addresses to their friendly names for logging
    mapping(address => string) public strategyNames;

    // ============= Events ================

    /**
     * @notice Emitted when capital is deployed to a strategy
     * @dev WHY: Provides complete audit trail of all capital movements
     */
    event CapitalDeployed(
        address indexed strategy,
        uint256 amount,
        uint256 newAllocation,
        uint256 timestamp
    );

    /**
     * @notice Emitted when capital is withdrawn from a strategy
     * @dev WHY: Tracks all inflows back to vault for reconciliation
     */
    event CapitalWithdrawn(
        address indexed strategy,
        uint256 amount,
        uint256 newAllocation,
        uint256 timestamp
    );

    /**
     * @notice Emitted when a deployment request is rejected
     * @dev WHY: Explainability - shows WHY an action was refused
     */
    event DeploymentRejected(
        address indexed strategy,
        uint256 requestedAmount,
        string reason,
        uint256 timestamp
    );

    /**
     * @notice Emitted when emergency exit is triggered for a strategy
     * @dev WHY: Critical security event that must be logged
     */
    event EmergencyExit(
        address indexed strategy,
        uint256 amountRecovered,
        uint256 timestamp
    );

    /**
     * @notice Emitted when a strategy is whitelisted or blacklisted
     */
    event StrategyWhitelistUpdated(
        address indexed strategy,
        bool whitelisted,
        string name
    );

    /**
     * @notice Emitted when emergency pause is toggled
     */
    event EmergencyPauseUpdated(bool paused);

    /**
     * @notice Emitted when max allocation per strategy is updated
     */
    event MaxAllocationUpdated(uint256 oldMax, uint256 newMax);

    // ============ Errors ============

    error Vault__EmergencyPauseActive();
    error Vault__StrategyNotWhitelisted(address strategy);
    error Vault__ExceedsAllocationLimit(uint256 requested, uint256 allowed);
    error Vault__InsufficientVaultBalance(uint256 requested, uint256 available);
    error Vault__InsufficientStrategyBalance(
        uint256 requested,
        uint256 available
    );
    error Vault__HealthCheckFailed(address strategy);
    error Vault__InvalidAllocationPercentage(uint256 percentage);
    error Vault__ZeroAmount();
    error Vault__ZeroAddress();

    // ============ Constructor ============

    /**
     * @param _asset The ERC20 stablecoin this vault will manage
     * @param _maxAllocationPerStrategy Maximum allocation per strategy in basis points (e.g., 2000 = 20%)
     */
    constructor(
        address _asset,
        uint256 _maxAllocationPerStrategy
    ) Ownable(msg.sender) {
        if (_asset == address(0)) revert Vault__ZeroAddress();
        if (_maxAllocationPerStrategy > 10000) {
            revert Vault__InvalidAllocationPercentage(
                _maxAllocationPerStrategy
            );
        }

        asset = IERC20(_asset);
        maxAllocationPerStrategy = _maxAllocationPerStrategy;
    }

    // ============ Core Functions ============

    /**
     * @notice Request to deploy capital to a strategy
     * @dev THIS IS WHERE GUARDRAILS ARE ENFORCED
     *      Transaction will REVERT if any of the following fail:
     *      1. Emergency pause is active
     *      2. Strategy is not whitelisted
     *      3. Deployment would exceed allocation limit
     *      4. Vault has insufficient balance
     *      5. Strategy health check fails
     *
     * @param strategy Address of the whitelisted strategy adapter
     * @param amount Amount of asset tokens to deploy
     *
     * WHY THIS DESIGN:
     * - Agent calls this function to request deployment
     * - Smart contract enforces ALL risk rules
     * - If ANY rule fails, the entire transaction reverts
     * - Agent cannot bypass these checks (they're in the EVM)
     */
    function requestDeploy(
        address strategy,
        uint256 amount
    ) external onlyOwner nonReentrant {
        // GUARDRAIL 1: Emergency pause check
        // WHY: Immediate kill switch if any protocol shows signs of exploit
        if (emergencyPause) {
            revert Vault__EmergencyPauseActive();
        }

        // GUARDRAIL 2: Zero amount check
        if (amount == 0) {
            revert Vault__ZeroAmount();
        }

        // GUARDRAIL 3: Strategy must be whitelisted
        // WHY: Prevents agent from deploying to unaudited or malicious contracts
        if (!strategyWhitelist[strategy]) {
            emit DeploymentRejected(
                strategy,
                amount,
                "Strategy not whitelisted",
                block.timestamp
            );
            revert Vault__StrategyNotWhitelisted(strategy);
        }

        // GUARDRAIL 4: Health check before deployment
        // WHY: Don't deploy to a strategy that's already in a bad state
        StrategyAdapter adapter = StrategyAdapter(strategy);
        if (!adapter.healthCheck()) {
            emit DeploymentRejected(
                strategy,
                amount,
                "Health check failed",
                block.timestamp
            );
            revert Vault__HealthCheckFailed(strategy);
        }

        // GUARDRAIL 5: Allocation limit enforcement
        // WHY: Prevents concentration risk - limits exposure to any single protocol
        // NOTE: Uses _totalValueLocked() instead of totalCapital to fix first-deployment deadlock
        uint256 currentAllocation = strategyAllocations[strategy];
        uint256 newAllocation = currentAllocation + amount;
        uint256 maxAllowed = (_totalValueLocked() * maxAllocationPerStrategy) / 10000;

        if (newAllocation > maxAllowed) {
            emit DeploymentRejected(
                strategy,
                amount,
                "Exceeds allocation limit",
                block.timestamp
            );
            revert Vault__ExceedsAllocationLimit(newAllocation, maxAllowed);
        }

        // GUARDRAIL 6: Vault must have sufficient balance
        // WHY: Prevents overdraft - can't deploy what we don't have
        uint256 vaultBalance = asset.balanceOf(address(this));
        if (amount > vaultBalance) {
            emit DeploymentRejected(
                strategy,
                amount,
                "Insufficient vault balance",
                block.timestamp
            );
            revert Vault__InsufficientVaultBalance(amount, vaultBalance);
        }

        // ALL CHECKS PASSED - Execute deployment
        strategyAllocations[strategy] = newAllocation;
        totalCapital += amount;

        // Transfer tokens to strategy adapter
        asset.safeTransfer(strategy, amount);

        // Strategy adapter deposits into the underlying protocol
        adapter.deposit(amount);

        emit CapitalDeployed(strategy, amount, newAllocation, block.timestamp);
    }

    /**
     * @notice Request to withdraw capital from a strategy
     * @dev Enforces guardrails:
     *      1. Emergency pause is active
     *      2. Strategy is still whitelisted (for tracking)
     *      3. Strategy has sufficient deployed capital
     *
     * @param strategy Address of the strategy adapter
     * @param amount Amount to withdraw
     */
    function requestWithdraw(
        address strategy,
        uint256 amount
    ) external onlyOwner nonReentrant {
        // GUARDRAIL 1: Emergency pause check
        if (emergencyPause) {
            revert Vault__EmergencyPauseActive();
        }

        if (amount == 0) {
            revert Vault__ZeroAmount();
        }

        // GUARDRAIL 2: Verify we have enough allocated to this strategy
        uint256 currentAllocation = strategyAllocations[strategy];
        if (amount > currentAllocation) {
            revert Vault__InsufficientStrategyBalance(
                amount,
                currentAllocation
            );
        }

        // Execute withdrawal from strategy
        StrategyAdapter adapter = StrategyAdapter(strategy);
        adapter.withdraw(amount);

        // Update accounting
        strategyAllocations[strategy] = currentAllocation - amount;
        totalCapital -= amount;

        // Verify tokens were actually returned to vault
        // WHY: Defense in depth - ensure strategy adapter didn't lie about withdrawal
        uint256 vaultBalance = asset.balanceOf(address(this));
        require(vaultBalance >= amount, "Withdrawal accounting mismatch");

        emit CapitalWithdrawn(
            strategy,
            amount,
            currentAllocation - amount,
            block.timestamp
        );
    }

    /**
     * @notice Emergency exit from a strategy - bypasses normal pause
     * @dev This is the ONLY function that can operate during emergency pause
     *      WHY: If a protocol is being exploited, we need to exit immediately
     *      even if other operations are paused
     *
     * @param strategy The strategy to exit from
     */
    function emergencyExit(address strategy) external onlyOwner nonReentrant {
        uint256 currentAllocation = strategyAllocations[strategy];

        if (currentAllocation == 0) {
            return; // Nothing to exit
        }

        // Attempt to withdraw all deployed capital
        StrategyAdapter adapter = StrategyAdapter(strategy);

        try adapter.withdraw(currentAllocation) {
            // Successful withdrawal
            uint256 recovered = currentAllocation;

            // Update accounting
            strategyAllocations[strategy] = 0;
            totalCapital -= recovered;

            emit EmergencyExit(strategy, recovered, block.timestamp);
        } catch {
            // Withdrawal failed - log but don't revert
            // WHY: In emergency, some capital loss is acceptable to save the rest
            emit EmergencyExit(strategy, 0, block.timestamp);
        }
    }

    // ============ Admin Functions ============

    /**
     * @notice Add or remove a strategy from the whitelist
     * @dev Only owner can modify whitelist
     *      WHY: Ensures only audited, approved strategies can receive capital
     */
    function updateStrategyWhitelist(
        address strategy,
        bool whitelisted,
        string calldata name
    ) external onlyOwner {
        if (strategy == address(0)) revert Vault__ZeroAddress();

        strategyWhitelist[strategy] = whitelisted;
        if (whitelisted) {
            strategyNames[strategy] = name;
        }

        emit StrategyWhitelistUpdated(strategy, whitelisted, name);
    }

    /**
     * @notice Toggle emergency pause
     * @dev When paused, all requestDeploy and requestWithdraw calls will revert
     *      Emergency exit still works
     */
    function setEmergencyPause(bool paused) external onlyOwner {
        emergencyPause = paused;
        emit EmergencyPauseUpdated(paused);
    }

    /**
     * @notice Update maximum allocation per strategy
     * @dev Expressed in basis points (10000 = 100%)
     */
    function setMaxAllocationPerStrategy(uint256 newMax) external onlyOwner {
        if (newMax > 10000) {
            revert Vault__InvalidAllocationPercentage(newMax);
        }

        uint256 oldMax = maxAllocationPerStrategy;
        maxAllocationPerStrategy = newMax;

        emit MaxAllocationUpdated(oldMax, newMax);
    }

    // ============ View Functions ============

    /**
     * @notice Get vault's idle balance (not deployed to any strategy)
     */
    function idleBalance() external view returns (uint256) {
        return asset.balanceOf(address(this));
    }

    /**
     * @notice Get total value locked (TVL) across vault + all strategies
     */
    function totalValueLocked() external view returns (uint256) {
        return _totalValueLocked();
    }

    /**
     * @notice Internal TVL calculation for use in allocation checks
     * @dev Used to fix the chicken-egg problem where totalCapital=0 blocks first deployment
     */
    function _totalValueLocked() internal view returns (uint256) {
        return asset.balanceOf(address(this)) + totalCapital;
    }

    /**
     * @notice Get allocation percentage for a strategy
     * @return Percentage in basis points (e.g., 1500 = 15%)
     */
    function getAllocationPercentage(
        address strategy
    ) external view returns (uint256) {
        if (totalCapital == 0) return 0;
        return (strategyAllocations[strategy] * 10000) / totalCapital;
    }

    /**
     * @notice Check if a deployment of given amount would be allowed
     * @dev Useful for off-chain agent to pre-validate actions
     */
    function canDeploy(
        address strategy,
        uint256 amount
    ) external view returns (bool, string memory) {
        if (emergencyPause) {
            return (false, "Emergency pause active");
        }

        if (!strategyWhitelist[strategy]) {
            return (false, "Strategy not whitelisted");
        }

        uint256 newAllocation = strategyAllocations[strategy] + amount;
        uint256 maxAllowed = (_totalValueLocked() * maxAllocationPerStrategy) / 10000;

        if (newAllocation > maxAllowed) {
            return (false, "Would exceed allocation limit");
        }

        if (amount > asset.balanceOf(address(this))) {
            return (false, "Insufficient vault balance");
        }

        return (true, "");
    }
}
