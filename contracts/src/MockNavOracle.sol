// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {INavOracle} from "./INavOracle.sol";

/// @title MockNavOracle
/// @notice TESTNET ONLY. Admin-fed NAV observations for insured vaults.
/// @dev In production this is replaced by an adapter that reads vault equity from the Hyperliquid
///      L1 read precompiles on HyperEVM. Nothing here is trust-minimised: the owner can write any value.
///      Observations per vault are kept in strictly increasing timestamp order; getNav returns the
///      latest observation at or before the query time (step function), getPeakNav scans the range.
contract MockNavOracle is INavOracle, Ownable2Step {
    struct Observation {
        uint64 timestamp;
        uint192 nav;
    }

    mapping(address vault => Observation[]) private _obs;

    event NavSet(address indexed vault, uint256 indexed timestamp, uint256 nav);

    error NonIncreasingTimestamp(uint256 last, uint256 given);
    error NoObservation(address vault, uint256 timestamp);
    error ValueOutOfRange();

    /// @param initialOwner Admin allowed to write observations.
    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice Record a NAV observation. Writing the latest timestamp again overwrites it.
    /// @param vault Insured vault address.
    /// @param timestamp Unix seconds; must be >= the vault's latest observation.
    /// @param value NAV in 1e18 fixed point.
    function setNav(address vault, uint256 timestamp, uint256 value) external onlyOwner {
        if (timestamp > type(uint64).max || value > type(uint192).max) revert ValueOutOfRange();
        Observation[] storage o = _obs[vault];
        uint256 n = o.length;
        if (n > 0) {
            uint256 last = o[n - 1].timestamp;
            if (timestamp < last) revert NonIncreasingTimestamp(last, timestamp);
            if (timestamp == last) {
                // forge-lint: disable-next-line(unsafe-typecast)
                o[n - 1].nav = uint192(value);
                emit NavSet(vault, timestamp, value);
                return;
            }
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        o.push(Observation(uint64(timestamp), uint192(value)));
        emit NavSet(vault, timestamp, value);
    }

    /// @inheritdoc INavOracle
    /// @dev Reverts if the vault has no observation at or before `timestamp`.
    function getNav(address vault, uint256 timestamp) external view returns (uint256 nav) {
        Observation[] storage o = _obs[vault];
        for (uint256 i = o.length; i > 0; --i) {
            if (o[i - 1].timestamp <= timestamp) return o[i - 1].nav;
        }
        revert NoObservation(vault, timestamp);
    }

    /// @inheritdoc INavOracle
    function getPeakNav(address vault, uint256 fromTs, uint256 toTs) external view returns (uint256 peak) {
        Observation[] storage o = _obs[vault];
        uint256 n = o.length;
        for (uint256 i = 0; i < n; ++i) {
            uint256 t = o[i].timestamp;
            if (t > toTs) break;
            if (t >= fromTs && o[i].nav > peak) peak = o[i].nav;
        }
    }

    /// @notice Number of stored observations for `vault`.
    /// @param vault Insured vault address.
    /// @return count Observation count.
    function observationCount(address vault) external view returns (uint256 count) {
        return _obs[vault].length;
    }

    /// @notice Every stored observation for `vault`, oldest first (for front ends; avoids event-log queries).
    /// @param vault Insured vault address.
    /// @return obs Observations in increasing timestamp order.
    function observations(address vault) external view returns (Observation[] memory obs) {
        return _obs[vault];
    }
}
