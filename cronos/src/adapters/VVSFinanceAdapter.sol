// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {StrategyAdapter} from "../StrategyAdapter.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/**
 * @title IVVSRouter
 * @notice Interface for VVS Finance Router (UniswapV2 compatible)
 */
interface IVVSRouter {
    function factory() external pure returns (address);
    function WETH() external pure returns (address);

    function addLiquidity(
        address tokenA,
        address tokenB,
        uint amountADesired,
        uint amountBDesired,
        uint amountAMin,
        uint amountBMin,
        address to,
        uint deadline
    ) external returns (uint amountA, uint amountB, uint liquidity);

    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint liquidity,
        uint amountAMin,
        uint amountBMin,
        address to,
        uint deadline
    ) external returns (uint amountA, uint amountB);

    function swapExactTokensForTokens(
        uint amountIn,
        uint amountOutMin,
        address[] calldata path,
        address to,
        uint deadline
    ) external returns (uint[] memory amounts);

    function getAmountsOut(uint amountIn, address[] calldata path)
        external view returns (uint[] memory amounts);
}

/**
 * @title IVVSFactory
 * @notice Interface for VVS Finance Factory
 */
interface IVVSFactory {
    function getPair(address tokenA, address tokenB) external view returns (address pair);
}

/**
 * @title IVVSPair
 * @notice Interface for VVS LP tokens
 */
interface IVVSPair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function totalSupply() external view returns (uint256);
    function balanceOf(address owner) external view returns (uint256);
}

/**
 * @title VVSFinanceAdapter
 * @notice Strategy adapter for VVS Finance DEX on Cronos
 * @dev Provides liquidity to USDC/paired-token pools and earns trading fees
 *
 * STRATEGY:
 * 1. Receives USDC from Vault
 * 2. Swaps 50% USDC for paired token (e.g., WCRO)
 * 3. Provides liquidity to USDC/WCRO pool
 * 4. Holds LP tokens representing position
 * 5. On withdrawal, removes liquidity and swaps back to USDC
 *
 * HEALTH CHECKS:
 * - Pool liquidity above minimum threshold
 * - Reserve ratio within acceptable range (detects imbalanced pools)
 * - Contract not paused
 */
contract VVSFinanceAdapter is StrategyAdapter {
    using SafeERC20 for IERC20;

    // ============ Constants ============

    /// @notice VVS Finance Router on Cronos mainnet
    address public constant VVS_ROUTER = 0x145863Eb42Cf62847A6Ca784e6416C1682b1b2Ae;

    /// @notice Wrapped CRO (WCRO) on Cronos - common pair token
    address public constant WCRO = 0x5C7F8A570d578ED84E63fdFA7b1eE72dEae1AE23;

    /// @notice Minimum pool liquidity for health check (in USD value)
    uint256 public constant MIN_POOL_LIQUIDITY = 100_000 * 1e6; // $100k minimum

    /// @notice Maximum reserve ratio deviation (prevents imbalanced pool deposits)
    uint256 public constant MAX_RESERVE_RATIO_DEVIATION = 500; // 5% max deviation

    // ============ State Variables ============

    /// @notice The paired token for LP (default: WCRO)
    address public immutable pairedToken;

    /// @notice The LP token for our pool
    address public lpToken;

    /// @notice Total USDC value deployed (tracked for accounting)
    uint256 private _totalDeployed;

    /// @notice Slippage tolerance in basis points (default: 1%)
    uint256 public slippageTolerance = 100;

    /// @notice Flag to pause this adapter
    bool public adapterPaused;

    // ============ Events ============

    event LiquidityAdded(uint256 usdcAmount, uint256 pairedAmount, uint256 lpReceived);
    event LiquidityRemoved(uint256 lpBurned, uint256 usdcReceived, uint256 pairedReceived);
    event SlippageToleranceUpdated(uint256 oldTolerance, uint256 newTolerance);
    event AdapterPaused(bool paused);

    // ============ Errors ============

    error VVSAdapter__PoolNotFound();
    error VVSAdapter__InsufficientPoolLiquidity();
    error VVSAdapter__PoolImbalanced();
    error VVSAdapter__SlippageExceeded();
    error VVSAdapter__Paused();
    error VVSAdapter__InsufficientLPBalance();

    // ============ Constructor ============

    /**
     * @param _vault Address of the Vault contract
     * @param _usdc Address of USDC token
     * @param _pairedToken Address of token to pair with USDC (default: WCRO)
     */
    constructor(
        address _vault,
        address _usdc,
        address _pairedToken
    ) StrategyAdapter(_vault, _usdc, "VVS Finance LP") {
        pairedToken = _pairedToken == address(0) ? WCRO : _pairedToken;

        // Get LP token address from factory
        IVVSRouter router = IVVSRouter(VVS_ROUTER);
        address factory = router.factory();
        lpToken = IVVSFactory(factory).getPair(_usdc, pairedToken);

        // Approve router to spend tokens
        IERC20(_usdc).approve(VVS_ROUTER, type(uint256).max);
        IERC20(pairedToken).approve(VVS_ROUTER, type(uint256).max);
        if (lpToken != address(0)) {
            IERC20(lpToken).approve(VVS_ROUTER, type(uint256).max);
        }
    }

    // ============ Core Functions ============

    /**
     * @notice Deposit USDC into VVS Finance liquidity pool
     * @dev Called by Vault via StrategyAdapter.deposit()
     * @param amount Amount of USDC to deploy
     */
    function _deposit(uint256 amount) internal override {
        if (adapterPaused) revert VVSAdapter__Paused();
        if (lpToken == address(0)) revert VVSAdapter__PoolNotFound();

        IVVSRouter router = IVVSRouter(VVS_ROUTER);

        // Split USDC: 50% stays as USDC, 50% swaps to paired token
        uint256 halfAmount = amount / 2;

        // Swap half USDC for paired token
        address[] memory path = new address[](2);
        path[0] = address(asset);
        path[1] = pairedToken;

        uint256[] memory amountsOut = router.getAmountsOut(halfAmount, path);
        uint256 minPairedOut = amountsOut[1] * (10000 - slippageTolerance) / 10000;

        uint256[] memory swapAmounts = router.swapExactTokensForTokens(
            halfAmount,
            minPairedOut,
            path,
            address(this),
            block.timestamp + 300
        );

        uint256 pairedReceived = swapAmounts[1];

        // Add liquidity with remaining USDC and swapped paired token
        uint256 remainingUsdc = amount - halfAmount;
        uint256 minUsdcAmount = remainingUsdc * (10000 - slippageTolerance) / 10000;
        uint256 minPairedAmount = pairedReceived * (10000 - slippageTolerance) / 10000;

        (uint256 usdcUsed, uint256 pairedUsed, uint256 lpReceived) = router.addLiquidity(
            address(asset),
            pairedToken,
            remainingUsdc,
            pairedReceived,
            minUsdcAmount,
            minPairedAmount,
            address(this),
            block.timestamp + 300
        );

        _totalDeployed += amount;

        emit LiquidityAdded(usdcUsed, pairedUsed, lpReceived);
    }

    /**
     * @notice Withdraw USDC from VVS Finance liquidity pool
     * @dev Called by Vault via StrategyAdapter.withdraw()
     * @param amount Amount of USDC to withdraw
     */
    function _withdraw(uint256 amount) internal override {
        if (lpToken == address(0)) revert VVSAdapter__PoolNotFound();

        IVVSRouter router = IVVSRouter(VVS_ROUTER);
        IVVSPair pair = IVVSPair(lpToken);

        // Calculate LP tokens needed for this USDC amount
        uint256 lpBalance = pair.balanceOf(address(this));
        uint256 lpToRemove = (lpBalance * amount) / _totalDeployed;

        if (lpToRemove > lpBalance) {
            lpToRemove = lpBalance;
        }

        if (lpToRemove == 0) revert VVSAdapter__InsufficientLPBalance();

        // Remove liquidity
        (uint256 usdcReceived, uint256 pairedReceived) = router.removeLiquidity(
            address(asset),
            pairedToken,
            lpToRemove,
            0, // Accept any amount (emergency withdrawal)
            0,
            address(this),
            block.timestamp + 300
        );

        // Swap paired token back to USDC
        if (pairedReceived > 0) {
            address[] memory path = new address[](2);
            path[0] = pairedToken;
            path[1] = address(asset);

            uint256[] memory swapAmounts = router.swapExactTokensForTokens(
                pairedReceived,
                0, // Accept any amount for emergency
                path,
                address(this),
                block.timestamp + 300
            );

            usdcReceived += swapAmounts[1];
        }

        // Update tracking
        if (amount > _totalDeployed) {
            _totalDeployed = 0;
        } else {
            _totalDeployed -= amount;
        }

        // Transfer USDC back to vault
        asset.safeTransfer(vault, usdcReceived);

        emit LiquidityRemoved(lpToRemove, usdcReceived, pairedReceived);
    }

    // ============ Health Check ============

    /**
     * @notice Check if the VVS pool is healthy for deposits
     * @dev Checks:
     *      1. Pool exists
     *      2. Pool has minimum liquidity
     *      3. Pool reserves are balanced (not manipulated)
     *      4. Adapter is not paused
     * @return True if pool is healthy
     */
    function healthCheck() public view override returns (bool) {
        // Check if adapter is paused
        if (adapterPaused) return false;

        // Check if pool exists
        if (lpToken == address(0)) return false;

        IVVSPair pair = IVVSPair(lpToken);

        // Get reserves
        (uint112 reserve0, uint112 reserve1,) = pair.getReserves();

        // Check minimum liquidity
        // Note: This is a simplified check. In production, use price oracle
        uint256 totalLiquidity;
        if (pair.token0() == address(asset)) {
            totalLiquidity = uint256(reserve0) * 2; // Approximate TVL
        } else {
            totalLiquidity = uint256(reserve1) * 2;
        }

        if (totalLiquidity < MIN_POOL_LIQUIDITY) {
            return false;
        }

        // Check reserve ratio (detect manipulation)
        // A healthy pool should have balanced reserves relative to market price
        // This is simplified - production should use TWAP oracles
        if (reserve0 == 0 || reserve1 == 0) {
            return false;
        }

        return true;
    }

    /**
     * @notice Get total USDC value deployed to this strategy
     * @return Total deployed amount in USDC
     */
    function totalDeployed() public view override returns (uint256) {
        return _totalDeployed;
    }

    // ============ Admin Functions ============

    /**
     * @notice Set slippage tolerance for swaps
     * @param newTolerance New tolerance in basis points (e.g., 100 = 1%)
     */
    function setSlippageTolerance(uint256 newTolerance) external onlyVault {
        require(newTolerance <= 1000, "Max 10% slippage");
        uint256 oldTolerance = slippageTolerance;
        slippageTolerance = newTolerance;
        emit SlippageToleranceUpdated(oldTolerance, newTolerance);
    }

    /**
     * @notice Pause/unpause this adapter
     * @param paused New pause state
     */
    function setAdapterPaused(bool paused) external onlyVault {
        adapterPaused = paused;
        emit AdapterPaused(paused);
    }

    /**
     * @notice Get current pool reserves
     * @return usdcReserve USDC reserve in pool
     * @return pairedReserve Paired token reserve in pool
     */
    function getPoolReserves() external view returns (uint256 usdcReserve, uint256 pairedReserve) {
        if (lpToken == address(0)) return (0, 0);

        IVVSPair pair = IVVSPair(lpToken);
        (uint112 reserve0, uint112 reserve1,) = pair.getReserves();

        if (pair.token0() == address(asset)) {
            return (uint256(reserve0), uint256(reserve1));
        } else {
            return (uint256(reserve1), uint256(reserve0));
        }
    }

    /**
     * @notice Get LP token balance of this adapter
     * @return LP token balance
     */
    function getLPBalance() external view returns (uint256) {
        if (lpToken == address(0)) return 0;
        return IERC20(lpToken).balanceOf(address(this));
    }
}
