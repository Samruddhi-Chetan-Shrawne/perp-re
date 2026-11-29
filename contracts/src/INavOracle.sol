// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title INavOracle
/// @notice Source of per-share NAV observations for insured Hyperliquid vaults.
/// @dev All NAV values are 1e18 fixed point. All timestamps are unix seconds.
interface INavOracle {
    /// @notice NAV of `vault` in force at `timestamp`.
    /// @param vault The insured vault address.
    /// @param timestamp Unix seconds.
    /// @return nav NAV in 1e18 fixed point.
    function getNav(address vault, uint256 timestamp) external view returns (uint256 nav);

    /// @notice Highest NAV of `vault` observed in the closed interval [fromTs, toTs].
    /// @param vault The insured vault address.
    /// @param fromTs Interval start, unix seconds (inclusive).
    /// @param toTs Interval end, unix seconds (inclusive).
    /// @return peak Peak NAV in 1e18 fixed point; 0 if no observation falls in the interval.
    function getPeakNav(address vault, uint256 fromTs, uint256 toTs) external view returns (uint256 peak);
}
