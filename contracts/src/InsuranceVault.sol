// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {INavOracle} from "./INavOracle.sol";

/// @title TrancheShare
/// @notice Share token for one tranche of an InsuranceVault. Only the vault can mint and burn.
/// @dev Uses the underlying token's decimals so the first deposit mints shares 1:1.
contract TrancheShare is ERC20 {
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
/// @notice Two-tranche USDC pool selling 28-day drawdown cover on Hyperliquid vaults.
///         Cover is a 10%-25% layer: drawdown below 10% pays nothing, each point of drawdown
///         between 10% and 25% pays 1% of notional, the payout is capped at 15% of notional.
/// @dev Parameters come from pricing/README.md and pricing/notebooks/03_layer_pricing.ipynb.
///      Solvency: every policy reserves its maximum payout at purchase, first against junior's free
///      capital, the rest against senior's. Settlement pays from those reserves (junior first), so
///      juniorPool >= outstandingJuniorExposure and seniorPool >= outstandingSeniorExposure always hold.
///      Pools are internal accounting; USDC sent directly to this contract is not credited to anyone.
contract InsuranceVault is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ------------------------------------------------------------------
    // Pricing parameters (pricing/README.md, notebook 03 config cell)
    // ------------------------------------------------------------------

    uint256 public constant BPS = 10_000;
    /// @notice Layer attachment: 10% drawdown (ATTACH = 0.10).
    uint256 public constant ATTACHMENT_BPS = 1000;
    /// @notice Layer exhaustion: 25% drawdown (EXHAUST = 0.25).
    uint256 public constant LIMIT_BPS = 2500;
    /// @notice Maximum payout per period, fraction of notional (LIMIT = 0.15).
    uint256 public constant MAX_PAYOUT_BPS = LIMIT_BPS - ATTACHMENT_BPS;
    /// @notice Protocol share of gross premium (PROTOCOL_FEE = 0.10).
    uint256 public constant PROTOCOL_FEE_BPS = 1000;
    /// @notice Junior share of the pool's net premium (JUNIOR_PREMIUM_SHARE = 0.70).
    uint256 public constant JUNIOR_PREMIUM_BPS = 7000;
    /// @notice Premium floor, fraction of notional PER YEAR (MIN_PREMIUM_RATE = 0.01).
    uint256 public constant MIN_PREMIUM_BPS = 100;
    /// @notice Premium cap (decline threshold), fraction of notional PER YEAR (MAX_PREMIUM_RATE = 0.25).
    uint256 public constant MAX_PREMIUM_BPS = 2500;
    /// @notice Policy period = drawdown window (WINDOW_DAYS = 28).
    uint256 public constant PERIOD_LENGTH = 28 days;
    /// @notice 28-day periods per year (PERIODS_PER_YEAR = 13); converts the annual premium bounds to per period.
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

    /// @notice Maximum payout of a live policy reserved against each tranche.
    struct Reservation {
        uint256 junior;
        uint256 senior;
    }

    IERC20 public immutable usdc;
    TrancheShare public immutable juniorShares;
    TrancheShare public immutable seniorShares;

    INavOracle public oracle;
    address public protocolFeeRecipient;

    uint256 public juniorPool;
    uint256 public seniorPool;
    uint256 public outstandingJuniorExposure;
    uint256 public outstandingSeniorExposure;

    mapping(uint256 => Policy) public policies;
    mapping(uint256 => Reservation) public reservations;
    uint256 public nextPolicyId;

    // ------------------------------------------------------------------
    // Events and errors
    // ------------------------------------------------------------------

    enum Tranche {
        Junior,
        Senior
    }

    event Deposit(address indexed account, Tranche indexed tranche, uint256 assets, uint256 shares);
    event Withdraw(address indexed account, Tranche indexed tranche, uint256 assets, uint256 shares);
    event PolicyBought(
        uint256 indexed policyId,
        address indexed holder,
        address indexed vault,
        uint256 notional,
        uint256 premium,
        uint256 periodEnd,
        uint256 protocolFee,
        uint256 juniorPremium,
        uint256 seniorPremium
    );
    event PolicySettled(
        uint256 indexed policyId, uint256 peakNav, uint256 navAtEnd, uint256 drawdownBps, uint256 payout
    );
    event Payout(uint256 indexed policyId, address indexed holder, uint256 juniorPaid, uint256 seniorPaid);
    event OracleUpdated(address indexed oracle);
    event ProtocolFeeRecipientUpdated(address indexed recipient);

    error ZeroAmount();
    error ZeroAddress();
    error ZeroShares();
    error PremiumBelowMinimum(uint256 premium, uint256 minimum);
    error PremiumAboveMaximum(uint256 premium, uint256 maximum);
    error InsufficientCapacity(uint256 required, uint256 available);
    error ExposureBacked(uint256 poolAfter, uint256 exposure);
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
        uint8 dec = ERC20(address(usdc_)).decimals();
        juniorShares = new TrancheShare("perp-re junior", "preJ", dec);
        seniorShares = new TrancheShare("perp-re senior", "preS", dec);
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

    /// @notice Deposit USDC into the junior (first-loss) tranche.
    /// @param amount USDC amount; caller must have approved this contract.
    /// @return shares preJ minted.
    function depositJunior(uint256 amount) external nonReentrant returns (uint256 shares) {
        shares = _previewDeposit(amount, juniorShares.totalSupply(), juniorPool);
        juniorPool += amount;
        emit Deposit(msg.sender, Tranche.Junior, amount, shares);
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        juniorShares.mint(msg.sender, shares);
    }

    /// @notice Deposit USDC into the senior tranche.
    /// @param amount USDC amount; caller must have approved this contract.
    /// @return shares preS minted.
    function depositSenior(uint256 amount) external nonReentrant returns (uint256 shares) {
        shares = _previewDeposit(amount, seniorShares.totalSupply(), seniorPool);
        seniorPool += amount;
        emit Deposit(msg.sender, Tranche.Senior, amount, shares);
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        seniorShares.mint(msg.sender, shares);
    }

    /// @notice Burn preJ for a pro-rata share of juniorPool.
    /// @dev Reverts if the remaining juniorPool would not cover outstandingJuniorExposure.
    /// @param shares preJ to burn.
    /// @return assets USDC paid out.
    function withdrawJunior(uint256 shares) external nonReentrant returns (uint256 assets) {
        assets = _previewWithdraw(shares, juniorShares.totalSupply(), juniorPool);
        uint256 poolAfter = juniorPool - assets;
        if (poolAfter < outstandingJuniorExposure) revert ExposureBacked(poolAfter, outstandingJuniorExposure);
        juniorPool = poolAfter;
        emit Withdraw(msg.sender, Tranche.Junior, assets, shares);
        juniorShares.burn(msg.sender, shares);
        usdc.safeTransfer(msg.sender, assets);
    }

    /// @notice Burn preS for a pro-rata share of seniorPool.
    /// @dev Reverts if the remaining seniorPool would not cover outstandingSeniorExposure.
    /// @param shares preS to burn.
    /// @return assets USDC paid out.
    function withdrawSenior(uint256 shares) external nonReentrant returns (uint256 assets) {
        assets = _previewWithdraw(shares, seniorShares.totalSupply(), seniorPool);
        uint256 poolAfter = seniorPool - assets;
        if (poolAfter < outstandingSeniorExposure) revert ExposureBacked(poolAfter, outstandingSeniorExposure);
        seniorPool = poolAfter;
        emit Withdraw(msg.sender, Tranche.Senior, assets, shares);
        seniorShares.burn(msg.sender, shares);
        usdc.safeTransfer(msg.sender, assets);
    }

    // ------------------------------------------------------------------
    // Policies
    // ------------------------------------------------------------------

    /// @notice Buy one 28-day period of 10%-25% drawdown cover on `vault`, starting now.
    /// @dev Premium bounds are annual rates applied per period:
    ///      notional * MIN_PREMIUM_BPS / (BPS * 13) <= premium <= notional * MAX_PREMIUM_BPS / (BPS * 13).
    ///      Reverts if the pools cannot reserve the full maximum payout.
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

        (uint256 fee, uint256 juniorPremium, uint256 seniorPremium) = _creditPremium(premium);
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

        emit PolicyBought(policyId, msg.sender, vault, notional, premium, periodEnd, fee, juniorPremium, seniorPremium);

        usdc.safeTransferFrom(msg.sender, address(this), premium);
        if (fee > 0) usdc.safeTransfer(protocolFeeRecipient, fee);
    }

    /// @notice Settle a policy after its period ends. Anyone may call; any payout goes to the holder.
    /// @dev drawdown = (peak - navAtEnd) / peak, with peak = max(peakAtStart, oracle peak over the period).
    ///      layerLoss = clamp(drawdown - ATTACHMENT_BPS, 0, MAX_PAYOUT_BPS); payout = notional * layerLoss.
    ///      Paid from the policy's junior reservation first, then its senior reservation.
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

        Reservation memory r = reservations[policyId];
        uint256 juniorPaid = Math.min(payout, r.junior);
        uint256 seniorPaid = payout - juniorPaid; // <= r.senior since payout <= r.junior + r.senior
        outstandingJuniorExposure -= r.junior;
        outstandingSeniorExposure -= r.senior;
        juniorPool -= juniorPaid;
        seniorPool -= seniorPaid;

        emit PolicySettled(policyId, peak, navEnd, ddBps, payout);
        if (payout > 0) {
            emit Payout(policyId, p.holder, juniorPaid, seniorPaid);
            usdc.safeTransfer(p.holder, payout);
        }
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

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

    /// @notice preJ that a junior deposit of `amount` would mint now.
    /// @param amount USDC amount.
    /// @return Shares.
    function previewDepositJunior(uint256 amount) external view returns (uint256) {
        return _previewDeposit(amount, juniorShares.totalSupply(), juniorPool);
    }

    /// @notice preS that a senior deposit of `amount` would mint now.
    /// @param amount USDC amount.
    /// @return Shares.
    function previewDepositSenior(uint256 amount) external view returns (uint256) {
        return _previewDeposit(amount, seniorShares.totalSupply(), seniorPool);
    }

    /// @notice USDC that burning `shares` preJ would pay now (ignores the exposure check).
    /// @param shares preJ amount.
    /// @return Assets.
    function previewWithdrawJunior(uint256 shares) external view returns (uint256) {
        return _previewWithdraw(shares, juniorShares.totalSupply(), juniorPool);
    }

    /// @notice USDC that burning `shares` preS would pay now (ignores the exposure check).
    /// @param shares preS amount.
    /// @return Assets.
    function previewWithdrawSenior(uint256 shares) external view returns (uint256) {
        return _previewWithdraw(shares, seniorShares.totalSupply(), seniorPool);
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

    /// @dev Splits the premium: PROTOCOL_FEE_BPS to the recipient, JUNIOR_PREMIUM_BPS of the rest to junior,
    ///      the remainder to senior. Credits the pools; the fee transfer happens in buyPolicy.
    function _creditPremium(uint256 premium)
        private
        returns (uint256 fee, uint256 juniorPremium, uint256 seniorPremium)
    {
        fee = premium * PROTOCOL_FEE_BPS / BPS;
        uint256 net = premium - fee;
        juniorPremium = net * JUNIOR_PREMIUM_BPS / BPS;
        seniorPremium = net - juniorPremium;
        juniorPool += juniorPremium;
        seniorPool += seniorPremium;
    }

    /// @dev Reserves the policy's maximum payout against junior's free capital first, then senior's.
    function _reserve(uint256 policyId, uint256 notional) private {
        uint256 maxPayout = notional * MAX_PAYOUT_BPS / BPS;
        uint256 juniorFree = juniorPool - outstandingJuniorExposure;
        uint256 juniorReserve = Math.min(maxPayout, juniorFree);
        uint256 seniorReserve = maxPayout - juniorReserve;
        uint256 seniorFree = seniorPool - outstandingSeniorExposure;
        if (seniorReserve > seniorFree) revert InsufficientCapacity(maxPayout, juniorFree + seniorFree);
        outstandingJuniorExposure += juniorReserve;
        outstandingSeniorExposure += seniorReserve;
        reservations[policyId] = Reservation(juniorReserve, seniorReserve);
    }

    /// @dev shares = amount * (supply + 1) / (pool + 1), rounded down. The +1 offsets make the first deposit
    ///      1:1 and keep deposits possible after a tranche has been wiped out (pool == 0, supply > 0), where
    ///      a plain supply / pool ratio would divide by zero. Otherwise this equals supply / pool to within
    ///      one share unit.
    function _previewDeposit(uint256 amount, uint256 supply, uint256 pool) private pure returns (uint256 shares) {
        if (amount == 0) revert ZeroAmount();
        shares = Math.mulDiv(amount, supply + 1, pool + 1);
        if (shares == 0) revert ZeroShares();
    }

    /// @dev assets = shares * pool / supply, rounded down.
    function _previewWithdraw(uint256 shares, uint256 supply, uint256 pool) private pure returns (uint256) {
        if (shares == 0) revert ZeroAmount();
        return Math.mulDiv(shares, pool, supply);
    }
}
