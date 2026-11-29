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
    uint256 internal constant PREMIUM = 1_000 * USDC; // 13% of notional / yr, inside [1%, 25%]

    MockUSDC internal usdc;
    MockNavOracle internal oracle;
    InsuranceVault internal iv;

    address internal feeRecipient = makeAddr("fee");
    address internal alice = makeAddr("alice"); // junior
    address internal bob = makeAddr("bob"); // senior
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

    function _depositJunior(address who, uint256 amount) internal returns (uint256) {
        vm.prank(who);
        return iv.depositJunior(amount);
    }

    function _depositSenior(address who, uint256 amount) internal returns (uint256) {
        vm.prank(who);
        return iv.depositSenior(amount);
    }

    function _buy(uint256 notional, uint256 premium) internal returns (uint256) {
        vm.prank(carol);
        return iv.buyPolicy(hlVault, notional, premium);
    }

    function _fundDefault() internal {
        _depositJunior(alice, 200_000 * USDC);
        _depositSenior(bob, 800_000 * USDC);
    }

    /// @dev NAV goes 1.0 at start -> navEnd at period end; returns the payout.
    function _settleWithEndNav(uint256 id, uint256 navEnd) internal returns (uint256) {
        oracle.setNav(hlVault, t0 + iv.PERIOD_LENGTH(), navEnd);
        vm.warp(t0 + iv.PERIOD_LENGTH() + 1);
        return iv.settlePolicy(id);
    }

    // ---------------------------------------------------------------- deposits

    function testDepositJunior_mintsSharesProRata() public {
        uint256 s1 = _depositJunior(alice, 100_000 * USDC);
        assertEq(s1, 100_000 * USDC, "first deposit 1:1");
        assertEq(iv.juniorShares().balanceOf(alice), s1);

        _buy(NOTIONAL, PREMIUM); // credits 630 USDC to junior
        uint256 pool = iv.juniorPool();
        assertEq(pool, 100_630 * USDC);

        uint256 supply = iv.juniorShares().totalSupply();
        uint256 s2 = _depositJunior(bob, 50_000 * USDC);
        assertEq(s2, Math.mulDiv(50_000 * USDC, supply + 1, pool + 1));
        assertApproxEqAbs(s2, Math.mulDiv(50_000 * USDC, supply, pool), 1, "pro-rata to pool");
        assertLt(s2, 50_000 * USDC, "shares priced above 1 after premium");
        assertEq(iv.juniorPool(), pool + 50_000 * USDC);

        // Each holder's claim matches what they put in (bob) or earned (alice), to rounding.
        assertApproxEqAbs(iv.previewWithdrawJunior(s2), 50_000 * USDC, 2);
        assertApproxEqAbs(iv.previewWithdrawJunior(s1), 100_630 * USDC, 2);
    }

    function testDepositSenior_mintsSharesProRata() public {
        uint256 s1 = _depositSenior(bob, 400_000 * USDC);
        assertEq(s1, 400_000 * USDC);
        assertEq(iv.seniorShares().balanceOf(bob), s1);

        _buy(NOTIONAL, PREMIUM); // credits 270 USDC to senior
        uint256 pool = iv.seniorPool();
        assertEq(pool, 400_270 * USDC);

        uint256 supply = iv.seniorShares().totalSupply();
        uint256 s2 = _depositSenior(alice, 100_000 * USDC);
        assertEq(s2, Math.mulDiv(100_000 * USDC, supply + 1, pool + 1));
        assertApproxEqAbs(s2, Math.mulDiv(100_000 * USDC, supply, pool), 1);
        assertApproxEqAbs(iv.previewWithdrawSenior(s2), 100_000 * USDC, 2);
    }

    function testShareTokenMetadata() public view {
        assertEq(iv.juniorShares().name(), "perp-re junior");
        assertEq(iv.juniorShares().symbol(), "preJ");
        assertEq(iv.seniorShares().name(), "perp-re senior");
        assertEq(iv.seniorShares().symbol(), "preS");
        assertEq(iv.juniorShares().decimals(), 6);
    }

    // ---------------------------------------------------------------- buyPolicy

    function testBuyPolicy_splitsFeeAndPremium() public {
        _fundDefault();
        uint256 carolBefore = usdc.balanceOf(carol);
        uint256 id = _buy(NOTIONAL, PREMIUM);

        assertEq(id, 0);
        assertEq(iv.nextPolicyId(), 1);
        assertEq(usdc.balanceOf(feeRecipient), 100 * USDC, "10% fee");
        assertEq(iv.juniorPool(), 200_000 * USDC + 630 * USDC, "70% of net to junior");
        assertEq(iv.seniorPool(), 800_000 * USDC + 270 * USDC, "30% of net to senior");
        assertEq(carolBefore - usdc.balanceOf(carol), PREMIUM);
        assertEq(usdc.balanceOf(address(iv)), iv.juniorPool() + iv.seniorPool());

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

        // Full 15% max payout reserved against junior, which has room.
        assertEq(iv.outstandingJuniorExposure(), 15_000 * USDC);
        assertEq(iv.outstandingSeniorExposure(), 0);
    }

    function testBuyPolicy_revertsBelowMinPremium() public {
        _fundDefault();
        (uint256 minP,) = iv.premiumBounds(NOTIONAL);
        assertEq(minP, 76_923_077); // ceil(100k * 1% / 13) in 6-decimal units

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
        _depositJunior(alice, 1_000 * USDC);
        _depositSenior(bob, 1_000 * USDC);
        vm.prank(carol);
        vm.expectRevert();
        iv.buyPolicy(hlVault, NOTIONAL, PREMIUM); // needs 15k, pools hold ~2.9k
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
        uint256 carolBefore = usdc.balanceOf(carol);
        uint256 payout = _settleWithEndNav(id, 0.95e18); // 5% drawdown
        assertEq(payout, 0);
        assertEq(usdc.balanceOf(carol), carolBefore);
        assertEq(iv.outstandingJuniorExposure(), 0);
        (,,,,,, bool settled,) = iv.policies(id);
        assertTrue(settled);
    }

    function testSettle_inLayer_partialPayout() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        uint256 jBefore = iv.juniorPool();
        uint256 sBefore = iv.seniorPool();
        uint256 carolBefore = usdc.balanceOf(carol);

        uint256 payout = _settleWithEndNav(id, 0.85e18); // 15% drawdown
        assertEq(payout, NOTIONAL * 500 / 10_000, "5% of notional");
        assertEq(usdc.balanceOf(carol) - carolBefore, payout);
        assertEq(jBefore - iv.juniorPool(), payout, "junior pays first");
        assertEq(iv.seniorPool(), sBefore);
    }

    function testSettle_atLimit_maxPayout() public {
        _fundDefault();
        uint256 id = _buy(NOTIONAL, PREMIUM);
        uint256 payout = _settleWithEndNav(id, 0.75e18); // 25% drawdown
        assertEq(payout, NOTIONAL * 1500 / 10_000, "15% of notional");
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

    function testSettle_depletesJunior_fallsToSenior() public {
        _depositJunior(alice, 10_000 * USDC);
        _depositSenior(bob, 800_000 * USDC);
        uint256 id = _buy(NOTIONAL, PREMIUM);

        uint256 jPool = iv.juniorPool(); // 10,630
        assertEq(jPool, 10_630 * USDC);
        assertEq(iv.outstandingJuniorExposure(), jPool, "all junior reserved");
        assertEq(iv.outstandingSeniorExposure(), 15_000 * USDC - jPool, "remainder on senior");

        uint256 sBefore = iv.seniorPool();
        uint256 carolBefore = usdc.balanceOf(carol);

        oracle.setNav(hlVault, t0 + 28 days, 0.75e18); // 25% drawdown -> 15k
        vm.warp(t0 + 28 days + 1);
        vm.expectEmit(true, true, false, true, address(iv));
        emit InsuranceVault.Payout(id, carol, jPool, 15_000 * USDC - jPool);
        uint256 payout = iv.settlePolicy(id);

        assertEq(payout, 15_000 * USDC);
        assertEq(iv.juniorPool(), 0, "junior wiped");
        assertEq(sBefore - iv.seniorPool(), 15_000 * USDC - jPool, "senior covers the rest");
        assertEq(usdc.balanceOf(carol) - carolBefore, payout);
        assertEq(iv.outstandingJuniorExposure(), 0);
        assertEq(iv.outstandingSeniorExposure(), 0);

        // Junior tranche still accepts new capital after a wipeout.
        uint256 s = _depositJunior(bob, 1_000 * USDC);
        assertGt(s, 0);
        assertApproxEqAbs(iv.previewWithdrawJunior(s), 1_000 * USDC, 1);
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

    function testWithdrawJunior_revertsWhenBackingOutstandingExposure() public {
        uint256 shares = _depositJunior(alice, 200_000 * USDC);
        _depositSenior(bob, 800_000 * USDC);
        _buy(NOTIONAL, PREMIUM);

        uint256 pool = iv.juniorPool();
        uint256 exposure = iv.outstandingJuniorExposure();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.ExposureBacked.selector, 0, exposure));
        iv.withdrawJunior(shares);

        // Withdrawing down to exactly the exposure is allowed.
        uint256 free = pool - exposure;
        uint256 partialShares = Math.mulDiv(free, shares, pool);
        vm.prank(alice);
        uint256 out = iv.withdrawJunior(partialShares);
        assertLe(out, free);
        assertGe(iv.juniorPool(), exposure);
    }

    function testWithdrawJunior_succeedsAfterSettlement() public {
        uint256 shares = _depositJunior(alice, 200_000 * USDC);
        _depositSenior(bob, 800_000 * USDC);
        uint256 id = _buy(NOTIONAL, PREMIUM);

        vm.prank(alice);
        vm.expectRevert();
        iv.withdrawJunior(shares);

        _settleWithEndNav(id, 0.95e18); // no payout
        uint256 before = usdc.balanceOf(alice);
        vm.prank(alice);
        uint256 out = iv.withdrawJunior(shares);
        assertEq(out, 200_630 * USDC, "principal plus junior premium");
        assertEq(usdc.balanceOf(alice) - before, out);
        assertEq(iv.juniorPool(), 0);
        assertEq(iv.juniorShares().totalSupply(), 0);
    }

    function testWithdrawSenior_revertsWhenBackingOutstandingExposure() public {
        _depositJunior(alice, 10_000 * USDC);
        uint256 shares = _depositSenior(bob, 800_000 * USDC);
        _buy(NOTIONAL, PREMIUM);
        uint256 exposure = iv.outstandingSeniorExposure();
        assertGt(exposure, 0);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(InsuranceVault.ExposureBacked.selector, 0, exposure));
        iv.withdrawSenior(shares);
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
        _depositJunior(alice, 2_000_000 * USDC);
        (uint256 minP,) = iv.premiumBounds(notional);
        uint256 id = _buy(notional, minP);

        uint256 payout = _settleWithEndNav(id, navEnd);
        uint256 dd = navEnd >= NAV_ONE ? 0 : (NAV_ONE - navEnd) * 10_000 / NAV_ONE;
        uint256 lossBps = dd <= 1000 ? 0 : Math.min(dd - 1000, 1500);
        assertEq(payout, notional * lossBps / 10_000);
        assertLe(payout, notional * 1500 / 10_000);
    }
}
