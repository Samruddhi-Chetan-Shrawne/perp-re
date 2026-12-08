// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {InsuranceVault} from "../src/InsuranceVault.sol";
import {MockNavOracle} from "../src/MockNavOracle.sol";
import {MockUSDC} from "../src/MockUSDC.sol";

contract InsuranceVaultTest is Test {
    uint256 internal constant USDC = 1e6;
    uint256 internal constant NAV_ONE = 1e18;
    uint256 internal constant NOTIONAL = 100_000 * USDC;
    uint256 internal constant PREMIUM = 1_000 * USDC; // 13% of notional / yr, inside [3%, 25%]
    uint256 internal constant FEE = 100 * USDC; // 10% of PREMIUM
    uint256 internal constant NET = 900 * USDC; // 90% of PREMIUM, to the pool
    uint256 internal constant MAX_PAYOUT = 15_000 * USDC; // 15% of NOTIONAL, reserved per policy

    MockUSDC internal usdc;
    MockNavOracle internal oracle;
    InsuranceVault internal iv;

    address internal feeRecipient = makeAddr("fee");
    address internal alice = makeAddr("alice"); // underwriter
    address internal bob = makeAddr("bob"); // underwriter
    address internal carol = makeAddr("carol"); // policy buyer
    address internal hlVault = makeAddr("hlVault");

    uint256 internal t0;

    function setUp() public {
        vm.warp(1_750_000_000);
        t0 = block.timestamp;
        usdc = new MockUSDC();
        oracle = new MockNavOracle(address(this));
        iv = new InsuranceVault(usdc, oracle, feeRecipient, address(this));
        oracle.setNav(hlVault, t0, NAV_ONE);

        address[3] memory users = [alice, bob, carol];
        for (uint256 i; i < users.length; ++i) {
            usdc.mint(users[i], 10_000_000 * USDC);
            vm.prank(users[i]);
            usdc.approve(address(iv), type(uint256).max);
        }
    }

    // ---------------------------------------------------------------- helpers

    function _deposit(address who, uint256 amount) internal returns (uint256) {
        vm.prank(who);
        return iv.deposit(amount);
    }

    function _buy(uint256 notional, uint256 premium) internal returns (uint256) {
        vm.prank(carol);
        return iv.buyPolicy(hlVault, notional, premium);
    }

    function _fundDefault() internal {
        _deposit(alice, 1_000_000 * USDC);
    }

    /// @dev NAV goes 1.0 at start -> navEnd at period end; returns the payout.
    function _settleWithEndNav(uint256 id, uint256 navEnd) internal returns (uint256) {
        oracle.setNav(hlVault, t0 + iv.PERIOD_LENGTH(), navEnd);
        vm.warp(t0 + iv.PERIOD_LENGTH() + 1);
        return iv.settlePolicy(id);
    }

    // ---------------------------------------------------------------- deposits

    function testDeposit_mintsSharesProRata() public {
        uint256 s1 = _deposit(alice, 100_000 * USDC);
        assertEq(s1, 100_000 * USDC, "first deposit 1:1");
        assertEq(iv.shares().balanceOf(alice), s1);
        assertEq(iv.pool(), 100_000 * USDC);

        _buy(NOTIONAL, PREMIUM); // +900 net premium, 15k moved to reservation
        uint256 assets = iv.totalAssets();
        assertEq(assets, 100_900 * USDC);

        uint256 supply = iv.shares().totalSupply();
        uint256 s2 = _deposit(bob, 50_000 * USDC);
        assertEq(s2, Math.mulDiv(50_000 * USDC, supply + 1, assets + 1));
        assertApproxEqAbs(s2, Math.mulDiv(50_000 * USDC, supply, assets), 1, "pro-rata to total assets");
        assertLt(s2, 50_000 * USDC, "shares priced above 1 after premium");
        assertEq(iv.totalAssets(), assets + 50_000 * USDC);

        // Each holder's claim matches what they put in (bob) or earned (alice), to rounding.
        assertApproxEqAbs(iv.previewWithdraw(s2), 50_000 * USDC, 2);
        assertApproxEqAbs(iv.previewWithdraw(s1), 100_900 * USDC, 2);
    }

    /// @dev Shares must be priced on pool + reservations, not on free capital alone; otherwise a deposit made
    ///      while a policy is live would buy in cheap and dilute existing underwriters.
    function testDeposit_duringLivePolicy_pricedOnTotalAssets() public {
        uint256 sA = _deposit(alice, 100_000 * USDC);
        uint256 id = _buy(NOTIONAL, PREMIUM);
        assertEq(iv.pool(), 85_900 * USDC, "free capital excludes the reservation");

        uint256 sB = _deposit(bob, 100_000 * USDC);
        assertLt(sB, sA, "bob buys at the post-premium share price");

        _settleWithEndNav(id, 0.95e18); // no payout; reservation returns to the pool
        assertApproxEqAbs(iv.previewWithdraw(sB), 100_000 * USDC, 2, "bob gets back what he put in");
        assertApproxEqAbs(iv.previewWithdraw(sA), 100_900 * USDC, 2, "alice keeps the premium");
    }

    function testDeposit_afterPoolWipedOut() public {
        _deposit(alice, 14_100 * USDC); // + 900 net premium = exactly one max payout
        uint256 id = _buy(NOTIONAL, PREMIUM);
        assertEq(iv.pool(), 0);
        assertEq(iv.outstandingExposure(), MAX_PAYOUT);

        assertEq(_settleWithEndNav(id, 0.75e18), MAX_PAYOUT);
        assertEq(iv.totalAssets(), 0, "pool wiped out");
        assertGt(iv.shares().totalSupply(), 0, "old shares still outstanding");

        // The +1 offset keeps the pool open to new capital at a fair price.
        uint256 s = _deposit(bob, 1_000 * USDC);
        assertGt(s, 0);
        assertApproxEqAbs(iv.previewWithdraw(s), 1_000 * USDC, 1);
    }

    function testShareTokenMetadata() public view {
        assertEq(iv.shares().name(), "perp-re share");
        assertEq(iv.shares().symbol(), "preRe");
        assertEq(iv.shares().decimals(), 6);
        assertEq(iv.shares().vault(), address(iv));
    }

    function testOracleObservations_returnsHistoryWithOverwrite() public {
        oracle.setNav(hlVault, t0 + 1 days, 0.9e18);
        oracle.setNav(hlVault, t0 + 1 days, 0.95e18); // same timestamp overwrites
        MockNavOracle.Observation[] memory obs = oracle.observations(hlVault);
        assertEq(obs.length, 2);
        assertEq(obs[0].timestamp, t0);
        assertEq(obs[0].nav, NAV_ONE);
        assertEq(obs[1].timestamp, t0 + 1 days);
        assertEq(obs[1].nav, 0.95e18);
        assertEq(oracle.observations(makeAddr("unknown")).length, 0);
    }

    // ---------------------------------------------------------------- buyPolicy

    function testBuyPolicy_splitsFeeAndPremium() public {
        _fundDefault();
        uint256 carolBefore = usdc.balanceOf(carol);

        vm.expectEmit(true, true, true, true, address(iv));
        emit InsuranceVault.PolicyBought(0, carol, hlVault, NOTIONAL, PREMIUM, t0 + 28 days, FEE, NET);
        uint256 id = _buy(NOTIONAL, PREMIUM);

        assertEq(id, 0);
        assertEq(iv.nextPolicyId(), 1);
        assertEq(usdc.balanceOf(feeRecipient), FEE, "10% to protocol");
        assertEq(iv.totalAssets(), 1_000_000 * USDC + NET, "90% to pool");
        assertEq(carolBefore - usdc.balanceOf(carol), PREMIUM);

        // The maximum payout moves from free capital into the policy's reservation.
        assertEq(iv.reservations(id), MAX_PAYOUT);
        assertEq(iv.outstandingExposure(), MAX_PAYOUT);
        assertEq(iv.pool(), 1_000_000 * USDC + NET - MAX_PAYOUT);
        assertEq(usdc.balanceOf(address(iv)), iv.pool() + iv.outstandingExposure());

        (
            address holder,
            address vault,
            uint256 notional,
            uint256 periodStart,
            uint256 periodEnd,
            uint256 premium,
            bool settled,
            uint256 peakAtStart
        ) = iv.policies(id);
        assertEq(holder, carol);
        assertEq(vault, hlVault);
        assertEq(notional, NOTIONAL);
        assertEq(periodStart, t0);
        assertEq(periodEnd, t0 + 28 days);
        assertEq(premium, PREMIUM);
        assertFalse(settled);
        assertEq(peakAtStart, NAV_ONE);
    }

    function testBuyPolicy_revertsBelowMinPremium() public {
        _fundDefault();
        (uint256 minP,) = iv.premiumBounds(NOTIONAL);
        assertEq(minP, 230_769_231); // ceil(100k * 3% / 13) in 6-decimal units

        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.PremiumBelowMinimum.selector, minP - 1, minP));
        iv.buyPolicy(hlVault, NOTIONAL, minP - 1);

        _buy(NOTIONAL, minP); // boundary accepted
    }

    function testBuyPolicy_revertsAboveMaxPremium() public {
        _fundDefault();
        (, uint256 maxP) = iv.premiumBounds(NOTIONAL);
        assertEq(maxP, 1_923_076_923); // floor(100k * 25% / 13)

        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.PremiumAboveMaximum.selector, maxP + 1, maxP));
        iv.buyPolicy(hlVault, NOTIONAL, maxP + 1);

        _buy(NOTIONAL, maxP); // boundary accepted
    }

    function testBuyPolicy_revertsWithoutCapacity() public {
        _deposit(alice, 1_000 * USDC);
        vm.prank(carol);
        // needs 15k; free capital is 1,000 deposited + 900 net premium
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.InsufficientCapacity.selector, MAX_PAYOUT, 1_900 * USDC));
        iv.buyPolicy(hlVault, NOTIONAL, PREMIUM);
    }

    function testBuyPolicy_revertsWithoutNav() public {
        _fundDefault();
        vm.prank(carol);
        vm.expectRevert();
        iv.buyPolicy(makeAddr("unknownVault"), NOTIONAL, PREMIUM);
    }

    // ---------------------------------------------------------------- settlement

    function testSettle_belowAttachment_noPayout() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        uint256 poolBefore = iv.pool();
        uint256 carolBefore = usdc.balanceOf(carol);

        uint256 payout = _settleWithEndNav(id, 0.95e18); // 5% drawdown
        assertEq(payout, 0);
        assertEq(usdc.balanceOf(carol), carolBefore);
        assertEq(iv.outstandingExposure(), 0);
        assertEq(iv.pool(), poolBefore + MAX_PAYOUT, "whole reservation returns to the pool");
        (,,,,,, bool settled,) = iv.policies(id);
        assertTrue(settled);
    }

    function testSettle_inLayer_partialPayout() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        uint256 poolBefore = iv.pool();
        uint256 assetsBefore = iv.totalAssets();
        uint256 carolBefore = usdc.balanceOf(carol);

        oracle.setNav(hlVault, t0 + 28 days, 0.85e18); // 15% drawdown
        vm.warp(t0 + 28 days + 1);
        vm.expectEmit(true, true, false, true, address(iv));
        emit InsuranceVault.Payout(id, carol, 5_000 * USDC);
        uint256 payout = iv.settlePolicy(id);

        assertEq(payout, NOTIONAL * 500 / 10_000, "5% of notional");
        assertEq(usdc.balanceOf(carol) - carolBefore, payout);
        assertEq(iv.pool(), poolBefore + MAX_PAYOUT - payout, "unused reservation returns to the pool");
        assertEq(assetsBefore - iv.totalAssets(), payout, "pool bears exactly the payout");
        assertEq(iv.outstandingExposure(), 0);
    }

    function testSettle_atLimit_maxPayout() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        uint256 poolBefore = iv.pool();
        uint256 payout = _settleWithEndNav(id, 0.75e18); // 25% drawdown
        assertEq(payout, NOTIONAL * 1500 / 10_000, "15% of notional");
        assertEq(iv.pool(), poolBefore, "reservation fully used");
    }

    function testSettle_aboveLimit_cappedPayout() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        uint256 payout = _settleWithEndNav(id, 0.6e18); // 40% drawdown
        assertEq(payout, NOTIONAL * 1500 / 10_000, "capped at 15% of notional");
    }

    function testSettle_usesIntraPeriodPeak() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        oracle.setNav(hlVault, t0 + 14 days, 1.2e18);
        // End at 1.02: 15% below the 1.2 peak, although 2% above the start NAV.
        uint256 payout = _settleWithEndNav(id, 1.02e18);
        assertEq(payout, NOTIONAL * 500 / 10_000);
    }

    function testSettle_ignoresPrePeriodPeak() public {
        oracle.setNav(hlVault, t0 + 1 days, 0.8e18); // vault already 20% off its prior peak
        vm.warp(t0 + 1 days);
        _fundDefault();
        vm.prank(carol);
        uint256 id = iv.buyPolicy(hlVault, NOTIONAL, PREMIUM);
        oracle.setNav(hlVault, t0 + 1 days + 28 days, 0.76e18); // 5% within the period
        vm.warp(t0 + 1 days + 28 days + 1);
        assertEq(iv.settlePolicy(id), 0);
    }

    function testSettle_revertsBeforePeriodEnd() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        vm.warp(t0 + 28 days);
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.PeriodNotEnded.selector, id, t0 + 28 days));
        iv.settlePolicy(id);
    }

    function testSettle_revertsTwice() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        _settleWithEndNav(id, 0.85e18);
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.AlreadySettled.selector, id));
        iv.settlePolicy(id);
    }

    function testSettle_revertsUnknownPolicy() public {
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.UnknownPolicy.selector, 7));
        iv.settlePolicy(7);
    }

    // ---------------------------------------------------------------- withdrawals

    function testWithdraw_revertsWhenUncoveringActivePolicies() public {
        uint256 shares = _deposit(alice, 200_000 * USDC);
        _buy(NOTIONAL, PREMIUM);

        uint256 pool = iv.pool();
        uint256 total = iv.totalAssets();
        uint256 exposure = iv.outstandingExposure();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.ExposureBacked.selector, 0, exposure));
        iv.withdraw(shares);

        // Withdrawing down to exactly the reserved capital is allowed.
        uint256 partialShares = Math.mulDiv(pool, shares, total);
        vm.prank(alice);
        uint256 out = iv.withdraw(partialShares);
        assertLe(out, pool);
        assertGe(iv.totalAssets(), exposure);
        assertEq(iv.outstandingExposure(), exposure, "reservation untouched");
    }

    function testWithdraw_succeedsAfterSettlement() public {
        uint256 shares = _deposit(alice, 200_000 * USDC);
        uint256 id = _buy(NOTIONAL, PREMIUM);

        vm.prank(alice);
        vm.expectRevert();
        iv.withdraw(shares);

        _settleWithEndNav(id, 0.95e18); // no payout
        uint256 before = usdc.balanceOf(alice);
        vm.prank(alice);
        uint256 out = iv.withdraw(shares);
        assertEq(out, 200_900 * USDC, "principal plus net premium");
        assertEq(usdc.balanceOf(alice) - before, out);
        assertEq(iv.pool(), 0);
        assertEq(iv.shares().totalSupply(), 0);
    }

    // ---------------------------------------------------------------- admin

    function testAdmin_onlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        iv.setProtocolFeeRecipient(alice);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        iv.setOracle(oracle);

        iv.setProtocolFeeRecipient(bob);
        assertEq(iv.protocolFeeRecipient(), bob);
    }

    function testAdmin_twoStepOwnership() public {
        iv.transferOwnership(alice);
        assertEq(iv.owner(), address(this));
        vm.prank(alice);
        iv.acceptOwnership();
        assertEq(iv.owner(), alice);
    }

    // ---------------------------------------------------------------- fuzz

    function testFuzz_settlePayoutMatchesLayer(uint256 navEnd, uint256 notional) public {
        navEnd = bound(navEnd, 1, 2e18);
        notional = bound(notional, 1_000 * USDC, 1_000_000 * USDC);
        _deposit(alice, 2_000_000 * USDC);
        (uint256 minP,) = iv.premiumBounds(notional);
        uint256 id = _buy(notional, minP);
        uint256 assetsBefore = iv.totalAssets();

        uint256 payout = _settleWithEndNav(id, navEnd);
        uint256 dd = navEnd >= NAV_ONE ? 0 : (NAV_ONE - navEnd) * 10_000 / NAV_ONE;
        uint256 lossBps = dd <= 1000 ? 0 : Math.min(dd - 1000, 1500);
        assertEq(payout, notional * lossBps / 10_000);
        assertLe(payout, notional * 1500 / 10_000);
        assertEq(assetsBefore - iv.totalAssets(), payout);
        assertEq(iv.outstandingExposure(), 0);
    }
}
