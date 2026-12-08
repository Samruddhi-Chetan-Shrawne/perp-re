// Copies the ABIs the app uses from the Foundry build output (contracts/out) into lib/abi, so the web build
// does not need contracts/out (which is gitignored and absent on Vercel). Run after `forge build`: npm run abis
import { readFileSync, writeFileSync } from "node:fs";

const ARTIFACTS = {
  InsuranceVault: "InsuranceVault.sol/InsuranceVault.json",
  PoolShare: "InsuranceVault.sol/PoolShare.json",
  MockNavOracle: "MockNavOracle.sol/MockNavOracle.json",
  MockUSDC: "MockUSDC.sol/MockUSDC.json",
};

for (const [name, path] of Object.entries(ARTIFACTS)) {
  const { abi } = JSON.parse(readFileSync(new URL(`../../contracts/out/${path}`, import.meta.url), "utf8"));
  writeFileSync(new URL(`../lib/abi/${name}.json`, import.meta.url), JSON.stringify(abi, null, 2) + "\n");
  console.log(`lib/abi/${name}.json`);
}
