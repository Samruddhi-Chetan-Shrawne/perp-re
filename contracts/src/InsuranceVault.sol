// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {INavOracle} from "./INavOracle.sol";

/// @title PoolShare
/// @notice Share token of an InsuranceVault's underwriting pool. Only the vault can mint and burn.
/// @dev Uses the underlying token's decimals so the first deposit mints shares 1:1.
contract PoolShare is ERC20 {
    address public immutable vault;
    uint8 private immutable _decimals;

    error OnlyVault();

    /// @param name_ Token name.
    /// @param symbol_ Token symbol.
    /// @param decimals_ Decimals, matching the underlying.
    constructor(string memory name_, string memory symbol_, uint8 decimals_) ERC20(name_, symbol_) {
        vault = msg.sender;
        _decimals = decimals_;
    }

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    /// @notice Mint shares. Vault only.
    /// @param to Recipient.
    /// @param amount Share amount.
    function mint(address to, uint256 amount) external onlyVault {
        _mint(to, amount);
    }

    /// @notice Burn shares. Vault only.
    /// @param from Holder.
    /// @param amount Share amount.
    function burn(address from, uint256 amount) external onlyVault {
        _burn(from, amount);
    }

    /// @notice Share token decimals.
    /// @return Decimals of the underlying.
    function decimals() public view override returns (uint8) {
        return _decimals;
    }
}

/// @title InsuranceVault
/// @notice Single-pool USDC underwriter selling 28-day drawdown cover on Hyperliquid vaults.
///         Cover is a 10%-25% layer: drawdown below 10% pays nothing, each point of drawdown
///         between 10% and 25% pays 1% of notional, the payout is capped at 15% of notional.
/// @dev Pricing parameters come from pricing/notebooks/06_tiered_pricing.ipynb (Tier A).
///      Capital accounting: `pool` is free capital. Buying a policy moves its maximum payout from `pool` into
///      `outstandingExposure`; settlement pays the holder from that reservation and returns the rest to `pool`.
///      So the contract's USDC balance == pool + outstandingExposure, and a written policy is always fully backed.
///      Shares are priced on totalAssets() = pool + outstandingExposure; withdrawals are limited to `pool`.
///      USDC sent directly to this contract is not credited to anyone.
contract InsuranceVault is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ------------------------------------------------------------------
    // Pricing parameters
    // ------------------------------------------------------------------

    uint256 public constant BPS = 10_000;
    /// @notice Layer attachment: 10% drawdown.
    uint256 public constant ATTACHMENT_BPS = 1000;
    /// @notice Layer exhaustion: 25% drawdown.
    uint256 public constant LIMIT_BPS = 2500;
    /// @notice Maximum payout per period, fraction of notional (15%).
    uint256 public constant MAX_PAYOUT_BPS = LIMIT_BPS - ATTACHMENT_BPS;
    /// @notice Protocol share of gross premium (10%); the other 90% goes to the pool.
    uint256 public constant PROTOCOL_FEE_BPS = 1000;
    /// @notice Premium floor, fraction of notional PER YEAR (3%).
    uint256 public constant MIN_PREMIUM_BPS = 300;
    /// @notice Premium cap (decline threshold), fraction of notional PER YEAR (25%).
    uint256 public constant MAX_PREMIUM_BPS = 2500;
    /// @notice Policy period = drawdown window (28 days).
    uint256 public constant PERIOD_LENGTH = 28 days;
    /// @notice 28-day periods per year; converts the annual premium bounds to per period.
    uint256 public constant PERIODS_PER_YEAR = 13;

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    struct Policy {
        address holder;
        address vault;
        uint256 notional;
        uint256 periodStart;
        uint256 periodEnd;
        uint256 premium;
        bool settled;
        uint256 peakAtStart;
    }

    IERC20 public immutable usdc;
    PoolShare public immutable shares;

    INavOracle public oracle;
    address public protocolFeeRecipient;

    /// @notice Free capital: deposits and net premiums not reserved against a live policy.
    uint256 public pool;
    /// @notice Sum of the reservations of unsettled policies (each = its maximum payout).
    uint256 public outstandingExposure;

    mapping(uint256 => Policy) public policies;
    /// @notice Capital reserved for each policy at purchase; released at settlement.
    mapping(uint256 => uint256) public reservations;
    uint256 public nextPolicyId;

    // ------------------------------------------------------------------
    // Events and errors
    // ------------------------------------------------------------------

    event Deposit(address indexed account, uint256 assets, uint256 shares);
    event Withdraw(address indexed account, uint256 assets, uint256 shares);
    event PolicyBought(
        uint256 indexed policyId,
        address indexed holder,
        address indexed vault,
        uint256 notional,
        uint256 premium,
        uint256 periodEnd,
        uint256 protocolFee,
        uint256 poolPremium
    );
    event PolicySettled(
        uint256 indexed policyId, uint256 peakNav, uint256 navAtEnd, uint256 drawdownBps, uint256 payout
    );
    event Payout(uint256 indexed policyId, address indexed holder, uint256 amount);
    event OracleUpdated(address indexed oracle);
    event ProtocolFeeRecipientUpdated(address indexed recipient);

    error ZeroAmount();
    error ZeroAddress();
    error ZeroShares();
    error PremiumBelowMinimum(uint256 premium, uint256 minimum);
    error PremiumAboveMaximum(uint256 premium, uint256 maximum);
    error InsufficientCapacity(uint256 required, uint256 available);
    error ExposureBacked(uint256 assetsAfter, uint256 exposure);
    error InvalidNav();
    error UnknownPolicy(uint256 policyId);
    error AlreadySettled(uint256 policyId);
    error PeriodNotEnded(uint256 policyId, uint256 periodEnd);

    // ------------------------------------------------------------------
    // Construction and admin
    // ------------------------------------------------------------------

    /// @param usdc_ USDC token (6 decimals on HyperEVM).
    /// @param oracle_ NAV oracle.
    /// @param feeRecipient_ Receives PROTOCOL_FEE_BPS of every premium.
    /// @param owner_ Admin for oracle and fee recipient changes.
    constructor(IERC20 usdc_, INavOracle oracle_, address feeRecipient_, address owner_) Ownable(owner_) {
        if (address(usdc_) == address(0) || address(oracle_) == address(0) || feeRecipient_ == address(0)) {
            revert ZeroAddress();
        }
        usdc = usdc_;
        oracle = oracle_;
        protocolFeeRecipient = feeRecipient_;
        shares = new PoolShare("perp-re share", "preRe", ERC20(address(usdc_)).decimals());
    }

    /// @notice Replace the NAV oracle. Applies to settlement of policies already written.
    /// @dev Trust assumption: admin can change the oracle for policies already written. In production this would be timelocked or oracle would be locked per-policy at purchase.
    /// @param oracle_ New oracle.
    function setOracle(INavOracle oracle_) external onlyOwner {
        if (address(oracle_) == address(0)) revert ZeroAddress();
        oracle = oracle_;
        emit OracleUpdated(address(oracle_));
    }

    /// @notice Replace the protocol fee recipient.
    /// @param recipient New recipient.
    function setProtocolFeeRecipient(address recipient) external onlyOwner {
        if (recipient == address(0)) revert ZeroAddress();
        protocolFeeRecipient = recipient;
        emit ProtocolFeeRecipientUpdated(recipient);
    }

    // ------------------------------------------------------------------
    // Underwriter capital
    // ------------------------------------------------------------------

    /// @notice Deposit USDC into the underwriting pool.
    /// @param amount USDC amount; caller must have approved this contract.
    /// @return minted preRe minted, priced on totalAssets().
    function deposit(uint256 amount) external nonReentrant returns (uint256 minted) {
        minted = _previewDeposit(amount, shares.totalSupply(), totalAssets());
        pool += amount;
        emit Deposit(msg.sender, amount, minted);
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        shares.mint(msg.sender, minted);
    }

    /// @notice Burn preRe for a pro-rata share of totalAssets().
    /// @dev Reverts if the payment exceeds free capital, i.e. if the remaining assets would not cover
    ///      outstandingExposure.
    /// @param shareAmount preRe to burn.
    /// @return assets USDC paid out.
    function withdraw(uint256 shareAmount) external nonReentrant returns (uint256 assets) {
        uint256 total = totalAssets();
        assets = _previewWithdraw(shareAmount, shares.totalSupply(), total);
        if (assets > pool) revert ExposureBacked(total - assets, outstandingExposure);
        pool -= assets;
        emit Withdraw(msg.sender, assets, shareAmount);
        shares.burn(msg.sender, shareAmount);
        usdc.safeTransfer(msg.sender, assets);
    }

    // ------------------------------------------------------------------
    // Policies
    // ------------------------------------------------------------------

    /// @notice Buy one 28-day period of 10%-25% drawdown cover on `vault`, starting now.
    /// @dev Premium bounds are annual rates applied per period:
    ///      notional * MIN_PREMIUM_BPS / (BPS * 13) <= premium <= notional * MAX_PREMIUM_BPS / (BPS * 13).
    ///      Reverts if free capital (including this premium's pool share) cannot reserve the full maximum payout.
    /// @param vault Insured Hyperliquid vault.
    /// @param notional Covered amount in USDC units.
    /// @param premium USDC premium for the period; caller must have approved this contract.
    /// @return policyId Id of the new policy.
    function buyPolicy(address vault, uint256 notional, uint256 premium)
        external
        nonReentrant
        returns (uint256 policyId)
    {
        if (vault == address(0)) revert ZeroAddress();
        if (notional == 0) revert ZeroAmount();
        _checkPremium(notional, premium);

        uint256 navStart = oracle.getNav(vault, block.timestamp);
        if (navStart == 0) revert InvalidNav();

        uint256 fee = premium * PROTOCOL_FEE_BPS / BPS;
        uint256 poolPremium = premium - fee;
        pool += poolPremium;

        policyId = nextPolicyId++;
        _reserve(policyId, notional);

        uint256 periodEnd = block.timestamp + PERIOD_LENGTH;
        policies[policyId] = Policy({
            holder: msg.sender,
            vault: vault,
            notional: notional,
            periodStart: block.timestamp,
            periodEnd: periodEnd,
            premium: premium,
            settled: false,
            peakAtStart: navStart
        });

        emit PolicyBought(policyId, msg.sender, vault, notional, premium, periodEnd, fee, poolPremium);

        usdc.safeTransferFrom(msg.sender, address(this), premium);
        if (fee > 0) usdc.safeTransfer(protocolFeeRecipient, fee);
    }

    /// @notice Settle a policy after its period ends. Anyone may call; any payout goes to the holder.
    /// @dev drawdown = (peak - navAtEnd) / peak, with peak = max(peakAtStart, oracle peak over the period).
    ///      layerLoss = clamp(drawdown - ATTACHMENT_BPS, 0, MAX_PAYOUT_BPS); payout = notional * layerLoss.
    ///      The payout comes from the policy's reservation; the unused remainder returns to the pool.
    /// @param policyId Policy to settle.
    /// @return payout USDC paid to the holder.
    function settlePolicy(uint256 policyId) external nonReentrant returns (uint256 payout) {
        Policy storage p = policies[policyId];
        if (p.holder == address(0)) revert UnknownPolicy(policyId);
        if (p.settled) revert AlreadySettled(policyId);
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp <= p.periodEnd) revert PeriodNotEnded(policyId, p.periodEnd);
        p.settled = true;

        uint256 navEnd = oracle.getNav(p.vault, p.periodEnd);
        uint256 peak = Math.max(p.peakAtStart, oracle.getPeakNav(p.vault, p.periodStart, p.periodEnd));
        uint256 ddBps = navEnd >= peak ? 0 : (peak - navEnd) * BPS / peak;
        payout = p.notional * layerLossBps(ddBps) / BPS;

        uint256 reserved = reservations[policyId]; // == notional * MAX_PAYOUT_BPS / BPS >= payout
        outstandingExposure -= reserved;
        pool += reserved - payout;

        emit PolicySettled(policyId, peak, navEnd, ddBps, payout);
        if (payout > 0) {
            emit Payout(policyId, p.holder, payout);
            usdc.safeTransfer(p.holder, payout);
        }
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Underwriters' total claim: free capital plus capital reserved against live policies.
    /// @return pool + outstandingExposure.
    function totalAssets() public view returns (uint256) {
        return pool + outstandingExposure;
    }

    /// @notice Layer loss for a drawdown: min(max(dd - ATTACHMENT_BPS, 0), MAX_PAYOUT_BPS).
    /// @param drawdownBps Drawdown in basis points.
    /// @return Layer loss in basis points of notional.
    function layerLossBps(uint256 drawdownBps) public pure returns (uint256) {
        if (drawdownBps <= ATTACHMENT_BPS) return 0;
        return Math.min(drawdownBps - ATTACHMENT_BPS, MAX_PAYOUT_BPS);
    }

    /// @notice Per-period premium bounds for a notional.
    /// @param notional Covered amount in USDC units.
    /// @return minPremium Smallest accepted premium.
    /// @return maxPremium Largest accepted premium.
    function premiumBounds(uint256 notional) external pure returns (uint256 minPremium, uint256 maxPremium) {
        minPremium = Math.ceilDiv(notional * MIN_PREMIUM_BPS, PERIODS_PER_YEAR * BPS);
        maxPremium = notional * MAX_PREMIUM_BPS / (PERIODS_PER_YEAR * BPS);
    }

    /// @notice preRe that a deposit of `amount` would mint now.
    /// @param amount USDC amount.
    /// @return Shares.
    function previewDeposit(uint256 amount) external view returns (uint256) {
        return _previewDeposit(amount, shares.totalSupply(), totalAssets());
    }

    /// @notice USDC that burning `shareAmount` preRe would pay now (ignores the free-capital check).
    /// @param shareAmount preRe amount.
    /// @return Assets.
    function previewWithdraw(uint256 shareAmount) external view returns (uint256) {
        return _previewWithdraw(shareAmount, shares.totalSupply(), totalAssets());
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    /// @dev premium * 13 / notional must lie within the annual bounds; compared without division rounding.
    function _checkPremium(uint256 notional, uint256 premium) private pure {
        uint256 annualised = premium * PERIODS_PER_YEAR * BPS;
        if (annualised < notional * MIN_PREMIUM_BPS) {
            revert PremiumBelowMinimum(premium, Math.ceilDiv(notional * MIN_PREMIUM_BPS, PERIODS_PER_YEAR * BPS));
        }
        if (annualised > notional * MAX_PREMIUM_BPS) {
            revert PremiumAboveMaximum(premium, notional * MAX_PREMIUM_BPS / (PERIODS_PER_YEAR * BPS));
        }
    }

    /// @dev Moves the policy's maximum payout from free capital into its reservation.
    function _reserve(uint256 policyId, uint256 notional) private {
        uint256 maxPayout = notional * MAX_PAYOUT_BPS / BPS;
        if (maxPayout > pool) revert InsufficientCapacity(maxPayout, pool);
        pool -= maxPayout;
        outstandingExposure += maxPayout;
        reservations[policyId] = maxPayout;
    }

    /// @dev shares = amount * (supply + 1) / (assets + 1), rounded down. The +1 offsets make the first deposit
    ///      1:1 and keep deposits possible after the pool has been wiped out (assets == 0, supply > 0), where
    ///      a plain supply / assets ratio would divide by zero. Otherwise this equals supply / assets to within
    ///      one share unit.
    function _previewDeposit(uint256 amount, uint256 supply, uint256 assets) private pure returns (uint256 minted) {
        if (amount == 0) revert ZeroAmount();
        minted = Math.mulDiv(amount, supply + 1, assets + 1);
        if (minted == 0) revert ZeroShares();
    }

    /// @dev assets = shares * totalAssets / supply, rounded down.
    function _previewWithdraw(uint256 shareAmount, uint256 supply, uint256 assets) private pure returns (uint256) {
        if (shareAmount == 0) revert ZeroAmount();
        return Math.mulDiv(shareAmount, assets, supply);
    }
}
