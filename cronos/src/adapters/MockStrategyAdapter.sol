// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../StrategyAdapter.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/**
 * @title MockStrategyAdapter
 * @notice A mock implementation of StrategyAdapter for testing purposes
 * @dev Simulates a DeFi protocol by holding balances internally and enforcing hard limits
 *
 * FEATURES:
 * 1. Holds balances internally (simulates protocol deposits)
 * 2. Enforces max deposit per call (prevents large single transactions)
 * 3. Enforces max total deposit (caps total exposure to this "protocol")
 * 4. Allows forcing unhealthy state for testing error paths
 *
 * USE CASES:
 * - Unit testing the Vault contract
 * - Integration testing the adapter pattern
 * - Demonstrating guardrail behavior without a real protocol
 */
contract MockStrategyAdapter is StrategyAdapter {
    using SafeERC20 for IERC20;

    // ============ State Variables ============

    /// @notice Simulated total amount deployed to the "protocol"
    uint256 private _totalDeployed;

    /// @notice Maximum amount allowed per single deposit call
    /// @dev WHY: Prevents large single transactions that could be risky
    uint256 public maxDepositPerCall;

    /// @notice Maximum total amount that can be deployed to this adapter
    /// @dev WHY: Caps total exposure to this strategy
    uint256 public maxTotalDeposit;

    /// @notice Flag to simulate an unhealthy protocol state
    /// @dev WHY: Allows testing of health check failure paths
    bool public forceUnhealthy;

    // ============ Errors ============

    error MockAdapter__ExceedsMaxDepositPerCall(uint256 amount, uint256 max);
    error MockAdapter__ExceedsMaxTotalDeposit(uint256 newTotal, uint256 max);
    error MockAdapter__InsufficientDeployed(
        uint256 requested,
        uint256 available
    );

    // ============ Events ============

    event MaxDepositPerCallUpdated(uint256 oldMax, uint256 newMax);
    event MaxTotalDepositUpdated(uint256 oldMax, uint256 newMax);
    event HealthStatusChanged(bool isHealthy);

    // ============ Constructor ============

    /**
     * @param _vault Address of the Vault that owns this adapter
     * @param _asset The ERC20 token this adapter manages
     * @param _name Human-readable name for this strategy
     * @param _maxDepositPerCall Maximum deposit allowed per single call
     * @param _maxTotalDeposit Maximum total deposit allowed
     */
    constructor(
        address _vault,
        address _asset,
        string memory _name,
        uint256 _maxDepositPerCall,
        uint256 _maxTotalDeposit
    ) StrategyAdapter(_vault, _asset, _name) {
        require(_maxDepositPerCall > 0, "Max deposit per call must be > 0");
        require(_maxTotalDeposit > 0, "Max total deposit must be > 0");
        require(
            _maxDepositPerCall <= _maxTotalDeposit,
            "Per-call max cannot exceed total max"
        );

        maxDepositPerCall = _maxDepositPerCall;
        maxTotalDeposit = _maxTotalDeposit;
    }

    // ============ External View Functions ============

    /**
     * @notice Check if the strategy is currently healthy
     * @dev Returns false if:
     *      1. forceUnhealthy is set (for testing)
     *      2. adapter is disabled
     * @return True if strategy is healthy and can accept deposits
     */
    function healthCheck() external view override returns (bool) {
        if (forceUnhealthy) return false;
        if (!active) return false;
        return true;
    }

    /**
     * @notice Get total amount deployed in this mock "protocol"
     * @return Total tokens deployed
     */
    function totalDeployed() external view override returns (uint256) {
        return _totalDeployed;
    }

    /**
     * @notice Get remaining deposit capacity
     * @return Amount that can still be deposited before hitting max
     */
    function remainingCapacity() external view returns (uint256) {
        if (_totalDeployed >= maxTotalDeposit) return 0;
        return maxTotalDeposit - _totalDeployed;
    }

    // ============ Internal Functions ============

    /**
     * @notice Protocol-specific deposit logic
     * @dev Enforces hard limits before accepting deposit
     *
     * SIMULATION: Tokens received from Vault are "locked" in the mock protocol.
     * We track them in _totalDeployed and move them to a separate "locked" balance
     * by transferring to address(this) (no-op, but keeps accounting clean).
     *
     * @param amount Amount to deposit
     */
    function _deposit(uint256 amount) internal override {
        // HARD LIMIT 1: Max deposit per call
        if (amount > maxDepositPerCall) {
            revert MockAdapter__ExceedsMaxDepositPerCall(
                amount,
                maxDepositPerCall
            );
        }

        // HARD LIMIT 2: Max total deposit
        uint256 newTotal = _totalDeployed + amount;
        if (newTotal > maxTotalDeposit) {
            revert MockAdapter__ExceedsMaxTotalDeposit(
                newTotal,
                maxTotalDeposit
            );
        }

        // Simulate depositing to protocol
        // Tokens are already in this contract (transferred by Vault before calling deposit)
        // In a real protocol, we'd approve and transfer to the protocol here
        _totalDeployed = newTotal;
    }

    /**
     * @notice Protocol-specific withdrawal logic - internal implementation
     * @dev This is called by the overridden withdraw() function
     * @param amount Amount to withdraw
     */
    function _withdraw(uint256 amount) internal override {
        if (amount > _totalDeployed) {
            revert MockAdapter__InsufficientDeployed(amount, _totalDeployed);
        }
        _totalDeployed -= amount;
    }

    /**
     * @notice Override withdraw to handle mock's token holding behavior
     * @dev The base class expects _withdraw() to make tokens "appear" from the protocol.
     *      In our mock, tokens never left - they've been sitting in the adapter the whole time.
     *      We override to directly transfer the requested amount back to vault.
     */
    function withdraw(uint256 amount) external override onlyVault {
        if (amount == 0) {
            revert Adapter__ZeroAmount();
        }

        // Update internal accounting
        _withdraw(amount);

        // Transfer tokens back to Vault
        // In mock, tokens are already here (never actually "deployed" anywhere)
        emit Withdrawn(amount, block.timestamp);
        asset.safeTransfer(vault, amount);
    }

    // ============ Test Helper Functions ============

    /**
     * @notice Set the health status for testing
     * @dev Only for testing - allows simulating protocol issues
     * @param _unhealthy True to force unhealthy state
     */
    function setForceUnhealthy(bool _unhealthy) external {
        forceUnhealthy = _unhealthy;
        emit HealthStatusChanged(!_unhealthy);
    }

    /**
     * @notice Update max deposit per call (admin function)
     * @param _newMax New maximum deposit per call
     */
    function setMaxDepositPerCall(uint256 _newMax) external onlyVault {
        require(_newMax > 0, "Max must be > 0");
        uint256 oldMax = maxDepositPerCall;
        maxDepositPerCall = _newMax;
        emit MaxDepositPerCallUpdated(oldMax, _newMax);
    }

    /**
     * @notice Update max total deposit (admin function)
     * @param _newMax New maximum total deposit
     */
    function setMaxTotalDeposit(uint256 _newMax) external onlyVault {
        require(_newMax > 0, "Max must be > 0");
        uint256 oldMax = maxTotalDeposit;
        maxTotalDeposit = _newMax;
        emit MaxTotalDepositUpdated(oldMax, _newMax);
    }
}
