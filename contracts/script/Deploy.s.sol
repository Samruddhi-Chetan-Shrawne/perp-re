// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockNavOracle} from "../src/MockNavOracle.sol";
import {InsuranceVault} from "../src/InsuranceVault.sol";

/// @title Deploy
/// @notice LOCAL ANVIL ONLY. Deploys MockUSDC, MockNavOracle and InsuranceVault, mints demo balances and
///         seeds the oracle with daily NAV for HLP, PF1 and Growi HF, plus a synthetic flat 1.0 for Elsewhere.
/// @dev Seed files come from `pricing/src/export_oracle_seed.py` (daily Modified Dietz index, 1e18).
///      Run from contracts/: forge script script/Deploy.s.sol --rpc-url anvil --broadcast
///      The deployer key defaults to anvil account 0; override with PRIVATE_KEY.
contract Deploy is Script {
    /// @dev anvil default account 0 (publicly known key; never use off a local chain).
    uint256 internal constant ANVIL_KEY_0 = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    /// @dev "Carol", the demo policyholder: anvil default account 2, so the demo can sign as her.
    address internal constant CAROL = 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC;

    uint256 internal constant DEPLOYER_MINT = 10_000_000e6;
    uint256 internal constant CAROL_MINT = 1_000_000e6;

    string[4] internal SEEDS = ["hlp", "pf1", "growi-hf", "elsewhere"];

    function run() external {
        require(block.chainid == 31337, "Deploy: local anvil only");
        uint256 key = vm.envOr("PRIVATE_KEY", ANVIL_KEY_0);
        address deployer = vm.addr(key);

        vm.startBroadcast(key);
        MockUSDC usdc = new MockUSDC();
        MockNavOracle oracle = new MockNavOracle(deployer);
        InsuranceVault vault = new InsuranceVault(IERC20(address(usdc)), oracle, deployer, deployer);
        usdc.mint(deployer, DEPLOYER_MINT);
        usdc.mint(CAROL, CAROL_MINT);

        address[4] memory seeded;
        for (uint256 s = 0; s < SEEDS.length; ++s) {
            seeded[s] = _seed(oracle, SEEDS[s]);
        }
        vm.stopBroadcast();

        console2.log("# ---- web/.env.local (anvil) ----");
        console2.log("NEXT_PUBLIC_CHAIN_ID=31337");
        console2.log("NEXT_PUBLIC_RPC_URL=http://127.0.0.1:8545");
        console2.log(string.concat("NEXT_PUBLIC_USDC_ADDRESS=", vm.toString(address(usdc))));
        console2.log(string.concat("NEXT_PUBLIC_NAV_ORACLE_ADDRESS=", vm.toString(address(oracle))));
        console2.log(string.concat("NEXT_PUBLIC_INSURANCE_VAULT_ADDRESS=", vm.toString(address(vault))));
        console2.log(string.concat("NEXT_PUBLIC_POOL_SHARE_ADDRESS=", vm.toString(address(vault.shares()))));
        console2.log(string.concat("NEXT_PUBLIC_HLP_VAULT=", vm.toString(seeded[0])));
        console2.log(string.concat("NEXT_PUBLIC_PF1_VAULT=", vm.toString(seeded[1])));
        console2.log(string.concat("NEXT_PUBLIC_GROWI_HF_VAULT=", vm.toString(seeded[2])));
        console2.log(string.concat("NEXT_PUBLIC_ELSEWHERE_VAULT=", vm.toString(seeded[3])));
        console2.log(string.concat("NEXT_PUBLIC_DEPLOYER=", vm.toString(deployer)));
        console2.log(string.concat("NEXT_PUBLIC_CAROL=", vm.toString(CAROL)));
    }

    /// @dev Writes every observation in script/seed/<slug>.json to the oracle; returns the vault address.
    function _seed(MockNavOracle oracle, string memory slug) internal returns (address v) {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/script/seed/", slug, ".json"));
        v = vm.parseJsonAddress(json, ".vault");
        uint256[] memory ts = vm.parseJsonUintArray(json, ".timestamps");
        uint256[] memory navs = vm.parseJsonUintArray(json, ".navs");
        require(ts.length == navs.length && ts.length > 0, "Deploy: bad seed file");
        for (uint256 i = 0; i < ts.length; ++i) {
            oracle.setNav(v, ts[i], navs[i]);
        }
    }
}
