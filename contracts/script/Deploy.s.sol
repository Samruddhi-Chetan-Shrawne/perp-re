// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockNavOracle} from "../src/MockNavOracle.sol";
import {InsuranceVault} from "../src/InsuranceVault.sol";

/// @title Deploy
/// @notice Deploys MockUSDC, MockNavOracle and InsuranceVault, mints demo balances and seeds the oracle with
///         daily NAV for HLP, PF1, Growi HF and Elsewhere. Runs on local anvil or a testnet (e.g. Sepolia).
/// @dev Seed files come from `pricing/src/export_oracle_seed.py` (daily Modified Dietz index, 1e18).
///      Run from contracts/: forge script script/Deploy.s.sol --rpc-url anvil --broadcast
///      On anvil (31337) the deployer key defaults to anvil account 0 and Carol is anvil account 2.
///      On any other chain PRIVATE_KEY is required, the public anvil keys are refused, and Carol is the deployer.
contract Deploy is Script {
    /// @dev anvil default account 0 (publicly known key; never use off a local chain).
    uint256 internal constant ANVIL_KEY_0 = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    /// @dev "Carol", the demo policyholder on anvil: anvil default account 2, so the demo can sign as her.
    address internal constant ANVIL_CAROL = 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC;
    uint256 internal constant ANVIL_CHAIN_ID = 31337;

    uint256 internal constant DEPLOYER_MINT = 10_000_000e6;
    uint256 internal constant CAROL_MINT = 1_000_000e6;

    string[4] internal SEEDS = ["hlp", "pf1", "growi-hf", "elsewhere"];

    function run() external {
        bool local = block.chainid == ANVIL_CHAIN_ID;
        uint256 key = local ? vm.envOr("PRIVATE_KEY", ANVIL_KEY_0) : vm.envUint("PRIVATE_KEY");
        require(local || key != ANVIL_KEY_0, "Deploy: public anvil key on a non-local chain");
        address deployer = vm.addr(key);
        address carol = local ? ANVIL_CAROL : deployer;
        uint256 startBlock = block.number;

        vm.startBroadcast(key);
        MockUSDC usdc = new MockUSDC();
        MockNavOracle oracle = new MockNavOracle(deployer);
        InsuranceVault vault = new InsuranceVault(IERC20(address(usdc)), oracle, deployer, deployer);
        usdc.mint(deployer, DEPLOYER_MINT);
        usdc.mint(carol, CAROL_MINT);

        address[4] memory seeded;
        for (uint256 s = 0; s < SEEDS.length; ++s) {
            seeded[s] = _seed(oracle, SEEDS[s]);
        }
        vm.stopBroadcast();

        console2.log(local ? "# ---- web/.env.local (anvil) ----" : "# ---- web env (testnet) ----");
        console2.log(string.concat("NEXT_PUBLIC_CHAIN_ID=", vm.toString(block.chainid)));
        string memory rpc = local ? vm.rpcUrl("anvil") : block.chainid == 11155111 ? vm.rpcUrl("sepolia") : "<rpc url>";
        console2.log(string.concat("NEXT_PUBLIC_RPC_URL=", rpc));
        console2.log(string.concat("NEXT_PUBLIC_DEPLOY_BLOCK=", vm.toString(startBlock)));
        console2.log(string.concat("NEXT_PUBLIC_USDC_ADDRESS=", vm.toString(address(usdc))));
        console2.log(string.concat("NEXT_PUBLIC_NAV_ORACLE_ADDRESS=", vm.toString(address(oracle))));
        console2.log(string.concat("NEXT_PUBLIC_INSURANCE_VAULT_ADDRESS=", vm.toString(address(vault))));
        console2.log(string.concat("NEXT_PUBLIC_POOL_SHARE_ADDRESS=", vm.toString(address(vault.shares()))));
        console2.log(string.concat("NEXT_PUBLIC_HLP_VAULT=", vm.toString(seeded[0])));
        console2.log(string.concat("NEXT_PUBLIC_PF1_VAULT=", vm.toString(seeded[1])));
        console2.log(string.concat("NEXT_PUBLIC_GROWI_HF_VAULT=", vm.toString(seeded[2])));
        console2.log(string.concat("NEXT_PUBLIC_ELSEWHERE_VAULT=", vm.toString(seeded[3])));
        console2.log(string.concat("NEXT_PUBLIC_DEPLOYER=", vm.toString(deployer)));
        console2.log(string.concat("NEXT_PUBLIC_CAROL=", vm.toString(carol)));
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
