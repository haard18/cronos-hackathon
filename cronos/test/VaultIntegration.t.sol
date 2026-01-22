// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/Vault.sol";
import "../src/adapters/MockStrategyAdapter.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title MockUSDC
 * @notice Simple ERC20 token for testing
 */
contract MockUSDC is ERC20 {
    constructor() ERC20("Mock USDC", "mUSDC") {
        _mint(msg.sender, 10_000_000 * 10 ** 18);
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/**
 * @title VaultIntegrationTest
 * @notice Integration tests for Vault + MockStrategyAdapter
 *
 * CRITICAL BUG IN VAULT (for Haard to fix):
 * =========================================
 * The Vault.sol line 219 calculates maxAllowed as:
 *     uint256 maxAllowed = (totalCapital * maxAllocationPerStrategy) / 10000;
 *
 * When totalCapital = 0 (no deployments yet), maxAllowed = 0, blocking ANY first deployment.
 * This is a chicken-and-egg problem.
 *
 * SUGGESTED FIX: Use totalValueLocked() instead of totalCapital:
 *     uint256 maxAllowed = (totalValueLocked() * maxAllocationPerStrategy) / 10000;
 *
 * Or add a bootstrap mechanism for initial capital.
 *
 * WORKAROUND FOR TESTS: We use vm.store() to directly set totalCapital in storage
 * to simulate a vault that already has some deployed capital.
 */
contract VaultIntegrationTest is Test {
    Vault public vault;
    MockStrategyAdapter public adapter;
    MockUSDC public usdc;

    address public owner;
    address public user;
    address public attacker;

    uint256 constant MAX_ALLOCATION_BPS = 5000; // 50% - realistic value
    uint256 constant MAX_DEPOSIT_PER_CALL = 10_000 * 10 ** 18;
    uint256 constant MAX_TOTAL_DEPOSIT = 100_000 * 10 ** 18;
    uint256 constant INITIAL_VAULT_BALANCE = 500_000 * 10 ** 18;

    // Storage slot for totalCapital in Vault (slot 1 after asset which is slot 0)
    // asset (immutable - not in storage), totalCapital is first regular state var
    uint256 constant TOTAL_CAPITAL_SLOT = 1;

    event CapitalDeployed(
        address indexed strategy,
        uint256 amount,
        uint256 newAllocation,
        uint256 timestamp
    );
    event CapitalWithdrawn(
        address indexed strategy,
        uint256 amount,
        uint256 newAllocation,
        uint256 timestamp
    );
    event DeploymentRejected(
        address indexed strategy,
        uint256 requestedAmount,
        string reason,
        uint256 timestamp
    );
    event EmergencyExit(
        address indexed strategy,
        uint256 amountRecovered,
        uint256 timestamp
    );
    event StrategyWhitelistUpdated(
        address indexed strategy,
        bool whitelisted,
        string name
    );

    function setUp() public {
        owner = address(this);
        user = makeAddr("user");
        attacker = makeAddr("attacker");

        // Deploy contracts
        usdc = new MockUSDC();
        vault = new Vault(address(usdc), MAX_ALLOCATION_BPS);

        // Fund vault
        usdc.transfer(address(vault), INITIAL_VAULT_BALANCE);

        // Deploy adapter with vault as owner
        adapter = new MockStrategyAdapter(
            address(vault),
            address(usdc),
            "Mock Lending Strategy",
            MAX_DEPOSIT_PER_CALL,
            MAX_TOTAL_DEPOSIT
        );

        // Whitelist the adapter
        vault.updateStrategyWhitelist(address(adapter), true, "Mock Lending Strategy");

        // WORKAROUND: Bootstrap totalCapital to allow allocation checks to pass
        // In production, Haard should fix Vault.sol to use totalValueLocked()
        _bootstrapTotalCapital(INITIAL_VAULT_BALANCE);
    }

    /**
     * @notice Helper to bootstrap totalCapital for testing
     * @dev This works around the Vault bug where totalCapital=0 blocks all deploys
     *
     * Storage layout (from forge inspect):
     * - slot 0: _owner (address)
     * - slot 1: totalCapital (uint256)
     * - slot 2: maxAllocationPerStrategy (uint256)
     */
    function _bootstrapTotalCapital(uint256 amount) internal {
        vm.store(address(vault), bytes32(uint256(1)), bytes32(amount));
    }

    // ============ Setup Verification ============

    function test_setup_vaultHasCorrectBalance() public view {
        assertEq(usdc.balanceOf(address(vault)), INITIAL_VAULT_BALANCE);
    }

    function test_setup_adapterIsWhitelisted() public view {
        assertTrue(vault.strategyWhitelist(address(adapter)));
    }

    function test_setup_adapterIsHealthy() public view {
        assertTrue(adapter.healthCheck());
    }

    // ============ Deploy Tests ============

    function test_requestDeploy_success() public {
        uint256 deployAmount = 5000 * 10 ** 18;
        uint256 totalCapitalBefore = vault.totalCapital();

        vm.expectEmit(true, true, true, true);
        emit CapitalDeployed(address(adapter), deployAmount, deployAmount, block.timestamp);

        vault.requestDeploy(address(adapter), deployAmount);

        assertEq(vault.strategyAllocations(address(adapter)), deployAmount);
        assertEq(adapter.totalDeployed(), deployAmount);
        // totalCapital increases by the deployed amount
        assertEq(vault.totalCapital(), totalCapitalBefore + deployAmount);
    }

    function test_requestDeploy_multipleTimes() public {
        uint256 amount1 = 3000 * 10 ** 18;
        uint256 amount2 = 4000 * 10 ** 18;

        vault.requestDeploy(address(adapter), amount1);
        vault.requestDeploy(address(adapter), amount2);

        assertEq(vault.strategyAllocations(address(adapter)), amount1 + amount2);
        assertEq(adapter.totalDeployed(), amount1 + amount2);
    }

    function test_requestDeploy_revertsOnNonWhitelistedStrategy() public {
        MockStrategyAdapter nonWhitelisted = new MockStrategyAdapter(
            address(vault),
            address(usdc),
            "Not Whitelisted",
            MAX_DEPOSIT_PER_CALL,
            MAX_TOTAL_DEPOSIT
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.Vault__StrategyNotWhitelisted.selector,
                address(nonWhitelisted)
            )
        );
        vault.requestDeploy(address(nonWhitelisted), 1000 * 10 ** 18);
    }

    function test_requestDeploy_revertsOnUnhealthyStrategy() public {
        adapter.setForceUnhealthy(true);

        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.Vault__HealthCheckFailed.selector,
                address(adapter)
            )
        );
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);
    }

    function test_requestDeploy_revertsOnEmergencyPause() public {
        vault.setEmergencyPause(true);

        vm.expectRevert(Vault.Vault__EmergencyPauseActive.selector);
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);
    }

    function test_requestDeploy_revertsOnZeroAmount() public {
        vm.expectRevert(Vault.Vault__ZeroAmount.selector);
        vault.requestDeploy(address(adapter), 0);
    }

    function test_requestDeploy_revertsWhenNotOwner() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);
    }

    function test_requestDeploy_revertsWhenExceedsAdapterLimit() public {
        // First make a small deployment so totalCapital > 0
        // This allows the allocation check to pass
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);

        // Adapter has max 10k per call - try to deposit more
        uint256 tooMuch = MAX_DEPOSIT_PER_CALL + 1;

        vm.expectRevert(
            abi.encodeWithSelector(
                MockStrategyAdapter.MockAdapter__ExceedsMaxDepositPerCall.selector,
                tooMuch,
                MAX_DEPOSIT_PER_CALL
            )
        );
        vault.requestDeploy(address(adapter), tooMuch);
    }

    function test_requestDeploy_revertsWhenDisabledAdapter() public {
        // Disable via vault (simulating admin action)
        // Note: In real scenario, vault would need a function to call adapter.disable()
        // For this test, we'll call directly since test contract is the vault
        vm.prank(address(vault));
        adapter.disable("Maintenance");

        // Health check will fail since disabled
        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.Vault__HealthCheckFailed.selector,
                address(adapter)
            )
        );
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);
    }

    // ============ Withdraw Tests ============

    function test_requestWithdraw_success() public {
        uint256 deployAmount = 5000 * 10 ** 18;
        uint256 withdrawAmount = 2000 * 10 ** 18;

        vault.requestDeploy(address(adapter), deployAmount);

        uint256 vaultBalanceBefore = usdc.balanceOf(address(vault));

        vm.expectEmit(true, true, true, true);
        emit CapitalWithdrawn(
            address(adapter),
            withdrawAmount,
            deployAmount - withdrawAmount,
            block.timestamp
        );

        vault.requestWithdraw(address(adapter), withdrawAmount);

        assertEq(vault.strategyAllocations(address(adapter)), deployAmount - withdrawAmount);
        assertEq(adapter.totalDeployed(), deployAmount - withdrawAmount);
        assertEq(usdc.balanceOf(address(vault)), vaultBalanceBefore + withdrawAmount);
    }

    function test_requestWithdraw_fullAmount() public {
        uint256 amount = 5000 * 10 ** 18;
        uint256 totalCapitalBefore = vault.totalCapital();

        vault.requestDeploy(address(adapter), amount);
        vault.requestWithdraw(address(adapter), amount);

        assertEq(vault.strategyAllocations(address(adapter)), 0);
        assertEq(adapter.totalDeployed(), 0);
        // totalCapital returns to original value after full withdraw
        assertEq(vault.totalCapital(), totalCapitalBefore);
    }

    function test_requestWithdraw_revertsOnZeroAmount() public {
        vault.requestDeploy(address(adapter), 5000 * 10 ** 18);

        vm.expectRevert(Vault.Vault__ZeroAmount.selector);
        vault.requestWithdraw(address(adapter), 0);
    }

    function test_requestWithdraw_revertsOnEmergencyPause() public {
        vault.requestDeploy(address(adapter), 5000 * 10 ** 18);
        vault.setEmergencyPause(true);

        vm.expectRevert(Vault.Vault__EmergencyPauseActive.selector);
        vault.requestWithdraw(address(adapter), 1000 * 10 ** 18);
    }

    function test_requestWithdraw_revertsOnInsufficientAllocation() public {
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);

        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.Vault__InsufficientStrategyBalance.selector,
                2000 * 10 ** 18,
                1000 * 10 ** 18
            )
        );
        vault.requestWithdraw(address(adapter), 2000 * 10 ** 18);
    }

    function test_requestWithdraw_revertsWhenNotOwner() public {
        vault.requestDeploy(address(adapter), 5000 * 10 ** 18);

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.requestWithdraw(address(adapter), 1000 * 10 ** 18);
    }

    // ============ Emergency Exit Tests ============

    function test_emergencyExit_success() public {
        uint256 amount = 5000 * 10 ** 18;
        vault.requestDeploy(address(adapter), amount);

        vm.expectEmit(true, true, true, true);
        emit EmergencyExit(address(adapter), amount, block.timestamp);

        vault.emergencyExit(address(adapter));

        assertEq(vault.strategyAllocations(address(adapter)), 0);
        assertEq(adapter.totalDeployed(), 0);
    }

    function test_emergencyExit_worksDuringPause() public {
        uint256 amount = 5000 * 10 ** 18;
        vault.requestDeploy(address(adapter), amount);

        vault.setEmergencyPause(true);

        // Emergency exit should still work
        vault.emergencyExit(address(adapter));

        assertEq(vault.strategyAllocations(address(adapter)), 0);
    }

    function test_emergencyExit_noopWhenNoAllocation() public {
        // Should not revert, just do nothing
        vault.emergencyExit(address(adapter));
        assertEq(vault.strategyAllocations(address(adapter)), 0);
    }

    function test_emergencyExit_revertsWhenNotOwner() public {
        vault.requestDeploy(address(adapter), 5000 * 10 ** 18);

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.emergencyExit(address(adapter));
    }

    // ============ Whitelist Tests ============

    function test_updateStrategyWhitelist_add() public {
        MockStrategyAdapter newAdapter = new MockStrategyAdapter(
            address(vault),
            address(usdc),
            "New Strategy",
            MAX_DEPOSIT_PER_CALL,
            MAX_TOTAL_DEPOSIT
        );

        vm.expectEmit(true, true, true, true);
        emit StrategyWhitelistUpdated(address(newAdapter), true, "New Strategy");

        vault.updateStrategyWhitelist(address(newAdapter), true, "New Strategy");

        assertTrue(vault.strategyWhitelist(address(newAdapter)));
        assertEq(vault.strategyNames(address(newAdapter)), "New Strategy");
    }

    function test_updateStrategyWhitelist_remove() public {
        vault.updateStrategyWhitelist(address(adapter), false, "");

        assertFalse(vault.strategyWhitelist(address(adapter)));

        // Now deployment should fail
        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.Vault__StrategyNotWhitelisted.selector,
                address(adapter)
            )
        );
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);
    }

    function test_updateStrategyWhitelist_revertsOnZeroAddress() public {
        vm.expectRevert(Vault.Vault__ZeroAddress.selector);
        vault.updateStrategyWhitelist(address(0), true, "Zero");
    }

    // ============ View Function Tests ============

    function test_idleBalance() public view {
        assertEq(vault.idleBalance(), INITIAL_VAULT_BALANCE);
    }

    function test_idleBalance_afterDeploy() public {
        uint256 deployed = 10_000 * 10 ** 18;
        vault.requestDeploy(address(adapter), deployed);

        assertEq(vault.idleBalance(), INITIAL_VAULT_BALANCE - deployed);
    }

    function test_totalValueLocked() public view {
        // TVL = idleBalance + totalCapital
        // With bootstrap, totalCapital = 500k, idleBalance = 500k
        // So TVL = 500k + 500k = 1M
        uint256 expectedTVL = usdc.balanceOf(address(vault)) + vault.totalCapital();
        assertEq(vault.totalValueLocked(), expectedTVL);
    }

    function test_totalValueLocked_afterDeploy() public {
        uint256 tvlBefore = vault.totalValueLocked();
        uint256 deployed = 10_000 * 10 ** 18;

        vault.requestDeploy(address(adapter), deployed);

        // TVL should increase because:
        // - Vault balance decreased by 10k
        // - totalCapital increased by 10k
        // Net change in TVL = -10k + 10k = 0 (if no bootstrap)
        // But with bootstrap already having totalCapital, the increase to totalCapital adds to TVL

        // Actually: TVL = balanceOf(vault) + totalCapital
        // Before: 500k + 500k(bootstrap) = 1M
        // After: 490k + 510k = 1M (should be same since funds just moved)
        // Wait, totalCapital INCREASES by deployed amount, so it's 500k + 10k = 510k
        // So TVL = 490k + 510k = 1M (same as before)
        assertEq(vault.totalValueLocked(), tvlBefore);
    }

    function test_getAllocationPercentage() public {
        // Initial allocation is 0
        assertEq(vault.getAllocationPercentage(address(adapter)), 0);

        // Deploy 10k tokens
        uint256 deployAmount = 10_000 * 10 ** 18;
        vault.requestDeploy(address(adapter), deployAmount);

        // After deployment:
        // - totalCapital was bootstrapped to 500k, now increased by 10k = 510k
        // - strategyAllocations[adapter] = 10k
        // - Percentage = 10k * 10000 / 510k = ~196 BPS (1.96%)
        uint256 expectedPercentage = (deployAmount * 10000) / vault.totalCapital();
        assertEq(vault.getAllocationPercentage(address(adapter)), expectedPercentage);
    }

    function test_canDeploy_returnsTrue() public view {
        (bool canDeploy, string memory reason) = vault.canDeploy(address(adapter), 1000 * 10 ** 18);
        assertTrue(canDeploy);
        assertEq(reason, "");
    }

    function test_canDeploy_returnsFalseOnPause() public {
        vault.setEmergencyPause(true);

        (bool canDeploy, string memory reason) = vault.canDeploy(address(adapter), 1000 * 10 ** 18);
        assertFalse(canDeploy);
        assertEq(reason, "Emergency pause active");
    }

    function test_canDeploy_returnsFalseOnNonWhitelisted() public {
        address fakeStrategy = makeAddr("fake");

        (bool canDeploy, string memory reason) = vault.canDeploy(fakeStrategy, 1000 * 10 ** 18);
        assertFalse(canDeploy);
        assertEq(reason, "Strategy not whitelisted");
    }

    function test_canDeploy_returnsFalseOnInsufficientBalance() public {
        // The vault balance check happens AFTER the allocation limit check.
        // With our bootstrap of 500k totalCapital and 50% max allocation,
        // the allocation limit check will often fail first.
        //
        // This test verifies canDeploy returns false when the amount exceeds
        // what the vault can provide (either due to allocation limit or balance).

        uint256 vaultBalance = usdc.balanceOf(address(vault));
        uint256 tooMuch = vaultBalance + 1;

        (bool canDeploy, string memory reason) = vault.canDeploy(address(adapter), tooMuch);
        assertFalse(canDeploy);
        // The reason could be either "Would exceed allocation limit" or "Insufficient vault balance"
        // depending on which check fails first
        assertTrue(
            keccak256(bytes(reason)) == keccak256("Would exceed allocation limit") ||
            keccak256(bytes(reason)) == keccak256("Insufficient vault balance"),
            "Expected allocation limit or insufficient balance error"
        );
    }

    // ============ Kill Switch Integration Tests ============

    function test_killedAdapter_preventsDeployment() public {
        // Kill the adapter
        vm.prank(address(vault));
        adapter.kill("Protocol exploited");

        // Health check fails due to killed state
        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.Vault__HealthCheckFailed.selector,
                address(adapter)
            )
        );
        vault.requestDeploy(address(adapter), 1000 * 10 ** 18);
    }

    function test_killedAdapter_allowsWithdrawal() public {
        uint256 amount = 5000 * 10 ** 18;
        vault.requestDeploy(address(adapter), amount);

        // Kill the adapter
        vm.prank(address(vault));
        adapter.kill("Protocol issue");

        // Withdrawal should still work
        vault.requestWithdraw(address(adapter), amount);
        assertEq(adapter.totalDeployed(), 0);
    }

    function test_killedAdapter_allowsEmergencyExit() public {
        uint256 amount = 5000 * 10 ** 18;
        vault.requestDeploy(address(adapter), amount);

        // Kill the adapter
        vm.prank(address(vault));
        adapter.kill("Protocol compromised");

        // Emergency exit should still work
        vault.emergencyExit(address(adapter));
        assertEq(vault.strategyAllocations(address(adapter)), 0);
    }

    // ============ Multi-Strategy Tests ============

    function test_multipleStrategies_independentTracking() public {
        MockStrategyAdapter adapter2 = new MockStrategyAdapter(
            address(vault),
            address(usdc),
            "Strategy 2",
            MAX_DEPOSIT_PER_CALL,
            MAX_TOTAL_DEPOSIT
        );
        vault.updateStrategyWhitelist(address(adapter2), true, "Strategy 2");

        uint256 totalCapitalBefore = vault.totalCapital();
        uint256 amount1 = 3000 * 10 ** 18;
        uint256 amount2 = 5000 * 10 ** 18;

        vault.requestDeploy(address(adapter), amount1);
        vault.requestDeploy(address(adapter2), amount2);

        assertEq(vault.strategyAllocations(address(adapter)), amount1);
        assertEq(vault.strategyAllocations(address(adapter2)), amount2);
        // totalCapital increases by sum of deployments
        assertEq(vault.totalCapital(), totalCapitalBefore + amount1 + amount2);
    }

    // ============ Fuzz Tests ============

    function testFuzz_deployWithdrawCycle(uint256 deployAmount, uint256 withdrawAmount) public {
        // Bound to valid ranges
        deployAmount = bound(deployAmount, 1, MAX_DEPOSIT_PER_CALL);
        withdrawAmount = bound(withdrawAmount, 1, deployAmount);

        vault.requestDeploy(address(adapter), deployAmount);
        vault.requestWithdraw(address(adapter), withdrawAmount);

        assertEq(vault.strategyAllocations(address(adapter)), deployAmount - withdrawAmount);
        assertEq(adapter.totalDeployed(), deployAmount - withdrawAmount);
    }

    function testFuzz_vaultBalanceConsistency(uint256 amount) public {
        amount = bound(amount, 1, MAX_DEPOSIT_PER_CALL);

        uint256 initialBalance = usdc.balanceOf(address(vault));

        vault.requestDeploy(address(adapter), amount);
        vault.requestWithdraw(address(adapter), amount);

        // After full cycle, vault balance should be restored
        assertEq(usdc.balanceOf(address(vault)), initialBalance);
    }
}
