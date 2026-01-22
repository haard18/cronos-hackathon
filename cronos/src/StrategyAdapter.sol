// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/**
 * @title StrategyAdapter
 * @notice Abstract base contract for all DeFi protocol adapters
 * @dev Each adapter connects to EXACTLY ONE DeFi protocol and implements the standard interface
 *
 * DESIGN PHILOSOPHY:
 * 1. Each adapter is a translation layer between the Vault and a specific protocol
 * 2. Adapters have NO access control - they trust the Vault completely
 *    WHY: Vault is the only entity that can send tokens to adapters
 * 3. Adapters must be stateless regarding capital - they just execute actions
 * 4. Health checks are mandatory - adapters must know when their protocol is unsafe
 *
 * SECURITY MODEL:
 * - Vault owns all capital
 * - Adapter receives tokens only when Vault calls deposit()
 * - Adapter can only withdraw what Vault requests
 * - Adapter cannot move funds independently
 *
 * This prevents a compromised agent from:
 * - Withdrawing funds (agent doesn't call adapter.withdraw, Vault does)
 * - Deploying to unsafe protocols (Vault checks whitelist + health)
 * - Exceeding limits (Vault enforces allocation caps)
 */
abstract contract StrategyAdapter {
    using SafeERC20 for IERC20;

    // ============ State Variables ============

    /// @notice The Vault that owns this adapter
    address public immutable vault;

    /// @notice The asset this adapter manages (e.g., USDC)
    IERC20 public immutable asset;

    /// @notice Human-readable name of the strategy
    string public name;

    /// @notice Is this adapter currently active?
    /// @dev WHY: Allows graceful deprecation without removing from whitelist
    bool public active;

    /// @notice Permanent kill switch - cannot be undone
    /// @dev WHY: If a protocol changes incompatibly or is exploited, permanently disable
    bool public killed;

    // ============ Events ============

    event Deposited(uint256 amount, uint256 timestamp);
    event Withdrawn(uint256 amount, uint256 timestamp);
    event AdapterDisabled(string reason, uint256 timestamp);
    event AdapterKilled(string reason, uint256 timestamp);

    // ============ Errors ============

    error Adapter__OnlyVault();
    error Adapter__AdapterDisabled();
    error Adapter__AdapterKilled();
    error Adapter__ZeroAmount();
    error Adapter__WithdrawalFailed(uint256 requested, uint256 received);

    // ============ Modifiers ============

    /**
     * @notice Ensures only the Vault can call protected functions
     * @dev WHY: Prevents anyone (including a compromised agent) from directly
     *      manipulating the adapter. All capital movement MUST go through Vault.
     */
    modifier onlyVault() {
        if (msg.sender != vault) {
            revert Adapter__OnlyVault();
        }
        _;
    }

    /**
     * @notice Ensures adapter hasn't been disabled
     */
    modifier whenActive() {
        if (!active) {
            revert Adapter__AdapterDisabled();
        }
        _;
    }

    /**
     * @notice Ensures adapter hasn't been permanently killed
     * @dev WHY: Kill switch is irreversible - use for protocol incompatibility or exploit
     */
    modifier whenNotKilled() {
        if (killed) {
            revert Adapter__AdapterKilled();
        }
        _;
    }

    // ============ Constructor ============

    /**
     * @param _vault Address of the Vault that owns this adapter
     * @param _asset The ERC20 token this adapter manages
     * @param _name Human-readable name of this strategy
     */
    constructor(address _vault, address _asset, string memory _name) {
        require(_vault != address(0), "Invalid vault");
        require(_asset != address(0), "Invalid asset");

        vault = _vault;
        asset = IERC20(_asset);
        name = _name;
        active = true;
    }

    // ============ External Functions (Called by Vault) ============

    /**
     * @notice Deposit tokens into the underlying DeFi protocol
     * @dev Only callable by Vault. Adapter receives tokens and deploys them.
     *
     * FLOW:
     * 1. Vault calls adapter.deposit(amount)
     * 2. Vault has already transferred tokens to this adapter
     * 3. Adapter takes those tokens and deposits into underlying protocol
     *
     * @param amount Amount of tokens to deposit
     */
    function deposit(uint256 amount) external virtual onlyVault whenNotKilled whenActive {
        if (amount == 0) {
            revert Adapter__ZeroAmount();
        }

        // Call the protocol-specific deposit implementation
        _deposit(amount);

        emit Deposited(amount, block.timestamp);
    }

    /**
     * @notice Withdraw tokens from the underlying DeFi protocol
     * @dev Only callable by Vault. Adapter pulls from protocol and sends to Vault.
     *
     * FLOW:
     * 1. Vault calls adapter.withdraw(amount)
     * 2. Adapter withdraws from underlying protocol
     * 3. Adapter transfers tokens back to Vault
     * 4. Vault verifies it received the tokens
     *
     * @param amount Amount of tokens to withdraw
     */
    function withdraw(uint256 amount) external virtual onlyVault {
        if (amount == 0) {
            revert Adapter__ZeroAmount();
        }

        uint256 balanceBefore = asset.balanceOf(address(this));

        // Call the protocol-specific withdrawal implementation
        _withdraw(amount);

        uint256 balanceAfter = asset.balanceOf(address(this));
        uint256 received = balanceAfter - balanceBefore;

        // Verify we got what we asked for (within reasonable bounds)
        // WHY: Some protocols may have slippage or fees
        if (received < amount) {
            // This is a soft check - we got less than expected
            // In production, you might want to make this configurable
            emit Withdrawn(received, block.timestamp);
        } else {
            emit Withdrawn(amount, block.timestamp);
        }

        // Transfer tokens back to Vault
        asset.safeTransfer(vault, received);
    }

    /**
     * @notice Check if the strategy is currently healthy
     * @dev This is called BEFORE deployment to ensure we're not putting funds into a bad state
     *
     * Examples of unhealthy states:
     * - Lending pool utilization > 95% (can't withdraw)
     * - Protocol is paused
     * - Oracle price is stale
     * - Collateralization ratio too low
     *
     * @return bool True if strategy is healthy, false otherwise
     */
    function healthCheck() external view virtual returns (bool);

    /**
     * @notice Get total amount deployed in the underlying protocol
     * @dev Used by Vault for accounting and risk calculations
     * @return Total tokens deployed
     */
    function totalDeployed() external view virtual returns (uint256);

    // ============ Admin Functions ============

    /**
     * @notice Disable this adapter (can only be called by Vault owner through Vault)
     * @dev WHY: Allows graceful shutdown if a protocol is deprecated or shows issues
     *      This is reversible - use kill() for permanent shutdown
     */
    function disable(string calldata reason) external onlyVault {
        active = false;
        emit AdapterDisabled(reason, block.timestamp);
    }

    /**
     * @notice Permanently kill this adapter - CANNOT BE UNDONE
     * @dev WHY: If a protocol changes incompatibly (e.g., breaking upgrade) or is
     *      exploited, permanently disable to prevent any future deposits
     *
     *      WHEN TO USE:
     *      - Protocol has been exploited
     *      - Protocol made breaking changes
     *      - Protocol is being deprecated with no migration path
     *
     * @param reason Human-readable reason for killing the adapter
     */
    function kill(string calldata reason) external onlyVault {
        killed = true;
        active = false;
        emit AdapterKilled(reason, block.timestamp);
    }

    /**
     * @notice Re-enable a disabled adapter
     * @dev WHY: Allows recovery from temporary issues
     *      NOTE: Cannot re-enable a killed adapter
     */
    function enable() external onlyVault whenNotKilled {
        active = true;
    }

    // ============ Internal Functions (Implemented by child contracts) ============

    /**
     * @notice Protocol-specific deposit logic
     * @dev Must be implemented by child contracts
     *      Child is responsible for:
     *      1. Approving the protocol to spend tokens
     *      2. Calling the protocol's deposit function
     *      3. Handling any protocol-specific logic
     */
    function _deposit(uint256 amount) internal virtual;

    /**
     * @notice Protocol-specific withdrawal logic
     * @dev Must be implemented by child contracts
     *      Child is responsible for:
     *      1. Calling the protocol's withdraw function
     *      2. Handling any protocol-specific logic
     *      3. Ensuring tokens are in this adapter (ready to send to Vault)
     */
    function _withdraw(uint256 amount) internal virtual;

    // ============ View Helpers ============

    /**
     * @notice Get current balance held by this adapter (not deployed)
     */
    function idleBalance() public view returns (uint256) {
        return asset.balanceOf(address(this));
    }
}
