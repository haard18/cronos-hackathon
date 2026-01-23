// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {Vault} from "../src/Vault.sol";
import {MockStrategyAdapter} from "../src/adapters/MockStrategyAdapter.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title MockUSDC
 * @notice Simple ERC20 for testnet deployment
 */
contract MockUSDC is ERC20 {
    constructor() ERC20("Mock USDC", "USDC") {
        _mint(msg.sender, 10_000_000 * 10 ** 6); // 10M USDC
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/**
 * @title DeployYieldOptimizer
 * @notice Deployment script for the Yield Optimizer system on Cronos testnet
 *
 * @dev Usage:
 *   forge script script/Deploy.s.sol:DeployYieldOptimizer --rpc-url $CRONOS_RPC --broadcast --verify
 *
 *   Environment variables:
 *   - PRIVATE_KEY: Deployer's private key
 *   - CRONOS_RPC: Cronos testnet RPC URL
 */
contract DeployYieldOptimizer is Script {
    // Configuration
    uint256 constant MAX_ALLOCATION_PER_STRATEGY = 3000; // 30% max per strategy
    uint256 constant INITIAL_VAULT_FUNDING = 100_000 * 10 ** 6; // 100k USDC

    // Adapter limits
    uint256 constant MOCK_MAX_DEPOSIT_PER_CALL = 50_000 * 10 ** 6; // 50k per call
    uint256 constant MOCK_MAX_TOTAL_DEPOSIT = 500_000 * 10 ** 6; // 500k total

    // Deployed contracts
    MockUSDC public usdc;
    Vault public vault;
    MockStrategyAdapter public aaveAdapter;
    MockStrategyAdapter public vvsAdapter;
    MockStrategyAdapter public tectonicAdapter;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);

        console.log("=== Yield Optimizer Deployment ===");
        console.log("Deployer:", deployer);
        console.log("Chain ID:", block.chainid);
        console.log("");

        vm.startBroadcast(deployerPrivateKey);

        // Step 1: Deploy MockUSDC (or use existing on mainnet)
        usdc = new MockUSDC();
        console.log("1. MockUSDC deployed at:", address(usdc));
        console.log("   Initial supply:", usdc.balanceOf(deployer) / 10 ** 6, "USDC");

        // Step 2: Deploy Vault with 30% max allocation per strategy
        vault = new Vault(address(usdc), MAX_ALLOCATION_PER_STRATEGY);
        console.log("2. Vault deployed at:", address(vault));
        console.log("   Max allocation per strategy:", MAX_ALLOCATION_PER_STRATEGY / 100, "%");

        // Step 3: Deploy Mock Adapters (Aave, VVS, Tectonic simulations)
        aaveAdapter = new MockStrategyAdapter(
            address(vault),
            address(usdc),
            "Aave V3",
            MOCK_MAX_DEPOSIT_PER_CALL,
            MOCK_MAX_TOTAL_DEPOSIT
        );
        console.log("3. Aave Mock Adapter deployed at:", address(aaveAdapter));

        vvsAdapter = new MockStrategyAdapter(
            address(vault),
            address(usdc),
            "VVS Finance",
            MOCK_MAX_DEPOSIT_PER_CALL,
            MOCK_MAX_TOTAL_DEPOSIT
        );
        console.log("4. VVS Mock Adapter deployed at:", address(vvsAdapter));

        tectonicAdapter = new MockStrategyAdapter(
            address(vault),
            address(usdc),
            "Tectonic",
            MOCK_MAX_DEPOSIT_PER_CALL,
            MOCK_MAX_TOTAL_DEPOSIT
        );
        console.log("5. Tectonic Mock Adapter deployed at:", address(tectonicAdapter));

        // Step 4: Whitelist all adapters in Vault
        vault.updateStrategyWhitelist(address(aaveAdapter), true, "Aave V3");
        vault.updateStrategyWhitelist(address(vvsAdapter), true, "VVS Finance");
        vault.updateStrategyWhitelist(address(tectonicAdapter), true, "Tectonic");
        console.log("6. All adapters whitelisted in Vault");

        // Step 5: Fund vault with initial capital
        usdc.transfer(address(vault), INITIAL_VAULT_FUNDING);
        console.log("7. Vault funded with:", INITIAL_VAULT_FUNDING / 10 ** 6, "USDC");

        vm.stopBroadcast();

        // Output deployment summary for .env file
        console.log("");
        console.log("=== Deployment Complete ===");
        console.log("");
        console.log("Add to agent/.env:");
        console.log("---");
        console.log("USDC_ADDRESS=", address(usdc));
        console.log("VAULT_ADDRESS=", address(vault));
        console.log("AAVE_ADAPTER=", address(aaveAdapter));
        console.log("VVS_ADAPTER=", address(vvsAdapter));
        console.log("TECTONIC_ADAPTER=", address(tectonicAdapter));
        console.log("---");
    }
}

/**
 * @title DeployVVSAdapter
 * @notice Separate script to deploy real VVS Finance adapter
 * @dev Run after initial deployment when VVS adapter is ready
 */
contract DeployVVSAdapter is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address vaultAddress = vm.envAddress("VAULT_ADDRESS");
        address usdcAddress = vm.envAddress("USDC_ADDRESS");

        console.log("=== VVS Finance Adapter Deployment ===");
        console.log("Vault:", vaultAddress);

        vm.startBroadcast(deployerPrivateKey);

        // Deploy real VVS adapter (placeholder - will be implemented)
        // VVSFinanceAdapter vvsAdapter = new VVSFinanceAdapter(vaultAddress, usdcAddress, VVS_ROUTER);

        // For now, deploy another mock
        MockStrategyAdapter vvsAdapter = new MockStrategyAdapter(
            vaultAddress,
            usdcAddress,
            "VVS Finance Real",
            50_000 * 10 ** 6,
            500_000 * 10 ** 6
        );

        console.log("VVS Adapter deployed at:", address(vvsAdapter));

        // Whitelist in vault
        Vault vault = Vault(vaultAddress);
        vault.updateStrategyWhitelist(address(vvsAdapter), true, "VVS Finance");
        console.log("VVS Adapter whitelisted");

        vm.stopBroadcast();
    }
}
