// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {InsuranceVault} from "../src/InsuranceVault.sol";
import {MockNavOracle} from "../src/MockNavOracle.sol";
import {MockUSDC} from "../src/MockUSDC.sol";

/// @dev Drives random sequences of deposits, withdrawals, policy purchases, NAV moves, time and settlement,
///      tracking ghost totals of every USDC flow in and out of the vault.
contract Handler is Test {
    uint256 internal constant USDC = 1e6;

    InsuranceVault public iv;
    MockUSDC public usdc;
    MockNavOracle public oracle;
    address public feeRecipient;

    address[] public actors;
    address[] public hlVaults;

    uint256 public totalDeposited;
    uint256 public totalWithdrawn;
    uint256 public totalPremiums;
    uint256 public totalProtocolFeePaid;
    uint256 public totalPaidOut;
    uint256 public policiesBought;
    uint256 public policiesSettled;

    constructor(InsuranceVault iv_, MockUSDC usdc_, MockNavOracle oracle_, address feeRecipient_) {
        iv = iv_;
        usdc = usdc_;
        oracle = oracle_;
        feeRecipient = feeRecipient_;
        for (uint256 i; i < 4; ++i) {
            address a = makeAddr(string(abi.encodePacked("actor", vm.toString(i))));
            actors.push(a);
            vm.prank(a);
            usdc.approve(address(iv), type(uint256).max);
        }
        for (uint256 i; i < 3; ++i) {
            address v = makeAddr(string(abi.encodePacked("hlVault", vm.toString(i))));
            hlVaults.push(v);
        }
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function deposit(uint256 seed, uint256 amount) external {
        amount = bound(amount, 1, 20_000_000 * USDC);
        address a = _actor(seed);
        usdc.mint(a, amount);
        vm.prank(a);
        try iv.deposit(amount) {
            totalDeposited += amount;
        } catch {}
    }

    function withdraw(uint256 seed, uint256 shares) external {
        address a = _actor(seed);
        uint256 bal = iv.shares().balanceOf(a);
        if (bal == 0) return;
        shares = bound(shares, 1, bal);
        vm.prank(a);
        try iv.withdraw(shares) returns (uint256 out) {
            totalWithdrawn += out;
        } catch {}
    }

    function buyPolicy(uint256 seed, uint256 vaultSeed, uint256 notional, uint256 premiumSeed) external {
        address a = _actor(seed);
        address v = hlVaults[vaultSeed % hlVaults.length];
        notional = bound(notional, 1_000 * USDC, 2_000_000 * USDC);
        (uint256 minP, uint256 maxP) = iv.premiumBounds(notional);
        uint256 premium = bound(premiumSeed, minP, maxP);
        usdc.mint(a, premium);
        uint256 feeBefore = usdc.balanceOf(feeRecipient);
        vm.prank(a);
        try iv.buyPolicy(v, notional, premium) {
            totalPremiums += premium;
            totalProtocolFeePaid += usdc.balanceOf(feeRecipient) - feeBefore;
            ++policiesBought;
        } catch {}
    }

    function setNav(uint256 vaultSeed, uint256 nav) external {
        nav = bound(nav, 0.3e18, 1.5e18);
        oracle.setNav(hlVaults[vaultSeed % hlVaults.length], block.timestamp, nav);
    }

    function warp(uint256 dt) external {
        dt = bound(dt, 1, 30 days);
        vm.warp(block.timestamp + dt);
    }

    function settle(uint256 idSeed) external {
        uint256 n = iv.nextPolicyId();
        if (n == 0) return;
        uint256 id = idSeed % n;
        try iv.settlePolicy(id) returns (uint256 payout) {
            totalPaidOut += payout;
            ++policiesSettled;
        } catch {}
    }
}

contract InsuranceVaultInvariantTest is Test {
    InsuranceVault internal iv;
    MockUSDC internal usdc;
    MockNavOracle internal oracle;
    Handler internal handler;

    function setUp() public {
        vm.warp(1_750_000_000);
        usdc = new MockUSDC();
        oracle = new MockNavOracle(address(this));
        address fee = makeAddr("fee");
        iv = new InsuranceVault(usdc, oracle, fee, address(this));
        handler = new Handler(iv, usdc, oracle, fee);
        oracle.transferOwnership(address(handler));
        vm.startPrank(address(handler));
        oracle.acceptOwnership();
        for (uint256 i; i < 3; ++i) {
            oracle.setNav(handler.hlVaults(i), block.timestamp, 1e18);
        }
        vm.stopPrank();
        targetContract(address(handler));
    }

    /// @dev Single-pool conservation: every USDC that came in (deposits, premiums) and has not been withdrawn
    ///      is either free in the pool, reserved against a live policy, paid to the protocol, or paid to a holder.
    function invariant_capitalConservation() public view {
        assertEq(
            iv.pool() + iv.outstandingExposure() + handler.totalProtocolFeePaid() + handler.totalPaidOut(),
            handler.totalDeposited() + handler.totalPremiums() - handler.totalWithdrawn()
        );
    }

    /// @dev The contract holds exactly the free pool plus the reservations; nothing is lost or created.
    function invariant_balanceBacksPoolAndReservations() public view {
        assertEq(usdc.balanceOf(address(iv)), iv.pool() + iv.outstandingExposure());
    }

    /// @dev outstandingExposure is the sum of open reservations, and each open policy reserves its full maximum
    ///      payout, so no written policy is ever under-backed.
    function invariant_reservationsBackOpenPolicies() public view {
        uint256 sum;
        uint256 n = iv.nextPolicyId();
        for (uint256 id; id < n; ++id) {
            (,, uint256 notional,,,, bool settled,) = iv.policies(id);
            if (settled) continue;
            uint256 r = iv.reservations(id);
            assertEq(r, notional * iv.MAX_PAYOUT_BPS() / iv.BPS());
            sum += r;
        }
        assertEq(sum, iv.outstandingExposure());
    }
}
