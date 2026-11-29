// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title MockUSDC
/// @notice TESTING ONLY. 6-decimal ERC20 with an unrestricted public mint.
contract MockUSDC is ERC20 {
    constructor() ERC20("Mock USDC", "USDC") {}

    /// @notice Mint `amount` to `to`. Anyone may call.
    /// @param to Recipient.
    /// @param amount Amount in 6-decimal units.
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @notice Token decimals (6, as USDC).
    /// @return Always 6.
    function decimals() public pure override returns (uint8) {
        return 6;
    }
}
