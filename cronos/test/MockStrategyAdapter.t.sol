// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/adapters/MockStrategyAdapter.sol";
import "../src/StrategyAdapter.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title MockERC20
 * @notice Simple ERC20 token for testing
 */
contract MockERC20 is ERC20 {
    constructor() ERC20("Mock USDC", "mUSDC") {
        _mint(msg.sender, 1_000_000 * 10 ** 18);
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/**
 * @title MockStrategyAdapterTest
 * @notice Unit tests for MockStrategyAdapter
 */
contract MockStrategyAdapterTest is Test {
    MockStrategyAdapter public adapter;
    MockERC20 public token;

    address public vault;
    address public attacker;

    uint256 constant MAX_DEPOSIT_PER_CALL = 1000 * 10 ** 18;
    uint256 constant MAX_TOTAL_DEPOSIT = 10_000 * 10 ** 18;

    event Deposited(uint256 amount, uint256 timestamp);
    event Withdrawn(uint256 amount, uint256 timestamp);
    event AdapterDisabled(string reason, uint256 timestamp);
    event AdapterKilled(string reason, uint256 timestamp);
    event HealthStatusChanged(bool isHealthy);

    function setUp() public {
        vault = address(this); // Test contract acts as vault
        attacker = makeAddr("attacker");

        token = new MockERC20();
        adapter = new MockStrategyAdapter(
            vault,
            address(token),
            "Mock Strategy",
            MAX_DEPOSIT_PER_CALL,
            MAX_TOTAL_DEPOSIT
        );

        // Fund the adapter (simulating vault transfer)
        token.transfer(address(adapter), 50_000 * 10 ** 18);
    }

    // ============ Constructor Tests ============

    function test_constructor_setsCorrectValues() public view {
        assertEq(adapter.vault(), vault);
        assertEq(address(adapter.asset()), address(token));
        assertEq(adapter.name(), "Mock Strategy");
        assertEq(adapter.maxDepositPerCall(), MAX_DEPOSIT_PER_CALL);
        assertEq(adapter.maxTotalDeposit(), MAX_TOTAL_DEPOSIT);
        assertTrue(adapter.active());
        assertFalse(adapter.killed());
        assertFalse(adapter.forceUnhealthy());
    }

    function test_constructor_revertsOnZeroVault() public {
        vm.expectRevert("Invalid vault");
        new MockStrategyAdapter(
            address(0),
            address(token),
            "Test",
            MAX_DEPOSIT_PER_CALL,
            MAX_TOTAL_DEPOSIT
        );
    }

    function test_constructor_revertsOnZeroAsset() public {
        vm.expectRevert("Invalid asset");
        new MockStrategyAdapter(
            vault,
            address(0),
            "Test",
            MAX_DEPOSIT_PER_CALL,
            MAX_TOTAL_DEPOSIT
        );
    }

    function test_constructor_revertsOnZeroMaxDepositPerCall() public {
        vm.expectRevert("Max deposit per call must be > 0");
        new MockStrategyAdapter(
            vault,
            address(token),
            "Test",
            0,
            MAX_TOTAL_DEPOSIT
        );
    }

    function test_constructor_revertsOnZeroMaxTotalDeposit() public {
        vm.expectRevert("Max total deposit must be > 0");
        new MockStrategyAdapter(
            vault,
            address(token),
            "Test",
            MAX_DEPOSIT_PER_CALL,
            0
        );
    }

    function test_constructor_revertsIfPerCallExceedsTotal() public {
        vm.expectRevert("Per-call max cannot exceed total max");
        new MockStrategyAdapter(
            vault,
            address(token),
            "Test",
            MAX_TOTAL_DEPOSIT + 1,
            MAX_TOTAL_DEPOSIT
        );
    }

    // ============ Deposit Tests ============

    function test_deposit_success() public {
        uint256 amount = 500 * 10 ** 18;

        vm.expectEmit(true, true, true, true);
        emit Deposited(amount, block.timestamp);

        adapter.deposit(amount);

        assertEq(adapter.totalDeployed(), amount);
    }

    function test_deposit_multipleDeposits() public {
        uint256 amount = 500 * 10 ** 18;

        adapter.deposit(amount);
        adapter.deposit(amount);

        assertEq(adapter.totalDeployed(), amount * 2);
    }

    function test_deposit_revertsOnZeroAmount() public {
        vm.expectRevert(StrategyAdapter.Adapter__ZeroAmount.selector);
        adapter.deposit(0);
    }

    function test_deposit_revertsWhenNotVault() public {
        vm.prank(attacker);
        vm.expectRevert(StrategyAdapter.Adapter__OnlyVault.selector);
        adapter.deposit(100 * 10 ** 18);
    }

    function test_deposit_revertsWhenExceedsMaxPerCall() public {
        uint256 tooMuch = MAX_DEPOSIT_PER_CALL + 1;

        vm.expectRevert(
            abi.encodeWithSelector(
                MockStrategyAdapter.MockAdapter__ExceedsMaxDepositPerCall.selector,
                tooMuch,
                MAX_DEPOSIT_PER_CALL
            )
        );
        adapter.deposit(tooMuch);
    }

    function test_deposit_revertsWhenExceedsMaxTotal() public {
        // Deposit up to max total (10 * 1000 = 10000)
        for (uint256 i = 0; i < 10; i++) {
            adapter.deposit(MAX_DEPOSIT_PER_CALL);
        }

        // Now at max total, even a small deposit should fail
        uint256 smallDeposit = 1; // 1 wei

        vm.expectRevert(
            abi.encodeWithSelector(
                MockStrategyAdapter.MockAdapter__ExceedsMaxTotalDeposit.selector,
                adapter.totalDeployed() + smallDeposit,
                MAX_TOTAL_DEPOSIT
            )
        );
        adapter.deposit(smallDeposit);
    }

    function test_deposit_revertsWhenDisabled() public {
        adapter.disable("Test disable");

        vm.expectRevert(StrategyAdapter.Adapter__AdapterDisabled.selector);
        adapter.deposit(100 * 10 ** 18);
    }

    function test_deposit_revertsWhenKilled() public {
        adapter.kill("Test kill");

        vm.expectRevert(StrategyAdapter.Adapter__AdapterKilled.selector);
        adapter.deposit(100 * 10 ** 18);
    }

    // ============ Withdraw Tests ============

    function test_withdraw_success() public {
        uint256 depositAmount = 500 * 10 ** 18;
        uint256 withdrawAmount = 200 * 10 ** 18;

        adapter.deposit(depositAmount);

        uint256 vaultBalanceBefore = token.balanceOf(vault);

        adapter.withdraw(withdrawAmount);

        assertEq(adapter.totalDeployed(), depositAmount - withdrawAmount);
        assertEq(token.balanceOf(vault), vaultBalanceBefore + withdrawAmount);
    }

    function test_withdraw_fullAmount() public {
        uint256 amount = 500 * 10 ** 18;

        adapter.deposit(amount);
        adapter.withdraw(amount);

        assertEq(adapter.totalDeployed(), 0);
    }

    function test_withdraw_revertsOnZeroAmount() public {
        adapter.deposit(500 * 10 ** 18);

        vm.expectRevert(StrategyAdapter.Adapter__ZeroAmount.selector);
        adapter.withdraw(0);
    }

    function test_withdraw_revertsWhenNotVault() public {
        adapter.deposit(500 * 10 ** 18);

        vm.prank(attacker);
        vm.expectRevert(StrategyAdapter.Adapter__OnlyVault.selector);
        adapter.withdraw(100 * 10 ** 18);
    }

    function test_withdraw_revertsWhenInsufficientDeployed() public {
        uint256 depositAmount = 500 * 10 ** 18;
        uint256 withdrawAmount = 600 * 10 ** 18;

        adapter.deposit(depositAmount);

        vm.expectRevert(
            abi.encodeWithSelector(
                MockStrategyAdapter.MockAdapter__InsufficientDeployed.selector,
                withdrawAmount,
                depositAmount
            )
        );
        adapter.withdraw(withdrawAmount);
    }

    function test_withdraw_worksWhenDisabled() public {
        uint256 amount = 500 * 10 ** 18;
        adapter.deposit(amount);
        adapter.disable("Emergency");

        // Withdrawals should still work when disabled
        adapter.withdraw(amount);
        assertEq(adapter.totalDeployed(), 0);
    }

    function test_withdraw_worksWhenKilled() public {
        uint256 amount = 500 * 10 ** 18;
        adapter.deposit(amount);
        adapter.kill("Protocol exploited");

        // Withdrawals should still work when killed (need to get funds out)
        adapter.withdraw(amount);
        assertEq(adapter.totalDeployed(), 0);
    }

    // ============ Health Check Tests ============

    function test_healthCheck_returnsTrueWhenHealthy() public view {
        assertTrue(adapter.healthCheck());
    }

    function test_healthCheck_returnsFalseWhenForceUnhealthy() public {
        adapter.setForceUnhealthy(true);
        assertFalse(adapter.healthCheck());
    }

    function test_healthCheck_returnsFalseWhenDisabled() public {
        adapter.disable("Test");
        assertFalse(adapter.healthCheck());
    }

    function test_healthCheck_returnsFalseWhenKilled() public {
        adapter.kill("Test");
        // When killed, active is also set to false, so healthCheck returns false
        assertFalse(adapter.healthCheck());
    }

    // ============ Disable/Enable Tests ============

    function test_disable_success() public {
        vm.expectEmit(true, true, true, true);
        emit AdapterDisabled("Protocol deprecated", block.timestamp);

        adapter.disable("Protocol deprecated");

        assertFalse(adapter.active());
    }

    function test_disable_revertsWhenNotVault() public {
        vm.prank(attacker);
        vm.expectRevert(StrategyAdapter.Adapter__OnlyVault.selector);
        adapter.disable("Malicious disable");
    }

    function test_enable_success() public {
        adapter.disable("Temporary issue");
        assertFalse(adapter.active());

        adapter.enable();
        assertTrue(adapter.active());
    }

    function test_enable_revertsWhenKilled() public {
        adapter.kill("Permanent");

        vm.expectRevert(StrategyAdapter.Adapter__AdapterKilled.selector);
        adapter.enable();
    }

    function test_enable_revertsWhenNotVault() public {
        adapter.disable("Test");

        vm.prank(attacker);
        vm.expectRevert(StrategyAdapter.Adapter__OnlyVault.selector);
        adapter.enable();
    }

    // ============ Kill Switch Tests ============

    function test_kill_success() public {
        vm.expectEmit(true, true, true, true);
        emit AdapterKilled("Protocol exploited", block.timestamp);

        adapter.kill("Protocol exploited");

        assertTrue(adapter.killed());
        assertFalse(adapter.active());
    }

    function test_kill_revertsWhenNotVault() public {
        vm.prank(attacker);
        vm.expectRevert(StrategyAdapter.Adapter__OnlyVault.selector);
        adapter.kill("Malicious kill");
    }

    function test_kill_preventsDepositsForever() public {
        adapter.kill("Protocol change");

        // Even after some time passes
        vm.warp(block.timestamp + 365 days);

        vm.expectRevert(StrategyAdapter.Adapter__AdapterKilled.selector);
        adapter.deposit(100 * 10 ** 18);
    }

    // ============ View Function Tests ============

    function test_totalDeployed_tracksCorrectly() public {
        assertEq(adapter.totalDeployed(), 0);

        adapter.deposit(100 * 10 ** 18);
        assertEq(adapter.totalDeployed(), 100 * 10 ** 18);

        adapter.deposit(200 * 10 ** 18);
        assertEq(adapter.totalDeployed(), 300 * 10 ** 18);

        adapter.withdraw(50 * 10 ** 18);
        assertEq(adapter.totalDeployed(), 250 * 10 ** 18);
    }

    function test_remainingCapacity_calculatesCorrectly() public {
        assertEq(adapter.remainingCapacity(), MAX_TOTAL_DEPOSIT);

        adapter.deposit(1000 * 10 ** 18);
        assertEq(adapter.remainingCapacity(), MAX_TOTAL_DEPOSIT - 1000 * 10 ** 18);
    }

    function test_remainingCapacity_returnsZeroWhenFull() public {
        // Fill to max
        for (uint256 i = 0; i < 10; i++) {
            adapter.deposit(MAX_DEPOSIT_PER_CALL);
        }

        assertEq(adapter.remainingCapacity(), 0);
    }

    function test_idleBalance_returnsTokenBalance() public view {
        assertEq(adapter.idleBalance(), 50_000 * 10 ** 18);
    }

    // ============ Admin Function Tests ============

    function test_setMaxDepositPerCall_success() public {
        uint256 newMax = 2000 * 10 ** 18;
        adapter.setMaxDepositPerCall(newMax);
        assertEq(adapter.maxDepositPerCall(), newMax);
    }

    function test_setMaxDepositPerCall_revertsOnZero() public {
        vm.expectRevert("Max must be > 0");
        adapter.setMaxDepositPerCall(0);
    }

    function test_setMaxDepositPerCall_revertsWhenNotVault() public {
        vm.prank(attacker);
        vm.expectRevert(StrategyAdapter.Adapter__OnlyVault.selector);
        adapter.setMaxDepositPerCall(2000 * 10 ** 18);
    }

    function test_setMaxTotalDeposit_success() public {
        uint256 newMax = 20_000 * 10 ** 18;
        adapter.setMaxTotalDeposit(newMax);
        assertEq(adapter.maxTotalDeposit(), newMax);
    }

    function test_setMaxTotalDeposit_revertsOnZero() public {
        vm.expectRevert("Max must be > 0");
        adapter.setMaxTotalDeposit(0);
    }

    function test_setMaxTotalDeposit_revertsWhenNotVault() public {
        vm.prank(attacker);
        vm.expectRevert(StrategyAdapter.Adapter__OnlyVault.selector);
        adapter.setMaxTotalDeposit(20_000 * 10 ** 18);
    }

    // ============ Fuzz Tests ============

    function testFuzz_deposit_withinLimits(uint256 amount) public {
        // Bound amount to valid range
        amount = bound(amount, 1, MAX_DEPOSIT_PER_CALL);

        adapter.deposit(amount);
        assertEq(adapter.totalDeployed(), amount);
    }

    function testFuzz_withdraw_cannotExceedDeployed(uint256 depositAmount, uint256 withdrawAmount) public {
        depositAmount = bound(depositAmount, 1, MAX_DEPOSIT_PER_CALL);
        withdrawAmount = bound(withdrawAmount, 1, depositAmount);

        adapter.deposit(depositAmount);
        adapter.withdraw(withdrawAmount);

        assertEq(adapter.totalDeployed(), depositAmount - withdrawAmount);
    }

    function testFuzz_totalDeployed_neverNegative(uint256 depositAmount, uint256 withdrawAmount) public {
        depositAmount = bound(depositAmount, 1, MAX_DEPOSIT_PER_CALL);

        adapter.deposit(depositAmount);

        if (withdrawAmount > depositAmount) {
            vm.expectRevert();
            adapter.withdraw(withdrawAmount);
        } else if (withdrawAmount > 0) {
            adapter.withdraw(withdrawAmount);
            assertTrue(adapter.totalDeployed() >= 0);
        }
    }
}
