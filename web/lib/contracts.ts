import type { Abi, Address } from "viem";
import { getAddress } from "viem";

// ABIs come straight from the Foundry build output (run `forge build` in contracts/ first).
import insuranceVaultArtifact from "../../contracts/out/InsuranceVault.sol/InsuranceVault.json";
import poolShareArtifact from "../../contracts/out/InsuranceVault.sol/PoolShare.json";
import mockNavOracleArtifact from "../../contracts/out/MockNavOracle.sol/MockNavOracle.json";
import mockUsdcArtifact from "../../contracts/out/MockUSDC.sol/MockUSDC.json";

export type ContractRef = { address: Address; abi: Abi };

// NEXT_PUBLIC_* values are inlined at build time only when referenced literally, so each is read by name.
function requireAddress(name: string, value: string | undefined): Address {
  if (!value) throw new Error(`Missing environment variable ${name} (see web/.env.local)`);
  return getAddress(value);
}

export const insuranceVault: ContractRef = {
  address: requireAddress("NEXT_PUBLIC_INSURANCE_VAULT_ADDRESS", process.env.NEXT_PUBLIC_INSURANCE_VAULT_ADDRESS),
  abi: insuranceVaultArtifact.abi as Abi,
};

export const poolShare: ContractRef = {
  address: requireAddress("NEXT_PUBLIC_POOL_SHARE_ADDRESS", process.env.NEXT_PUBLIC_POOL_SHARE_ADDRESS),
  abi: poolShareArtifact.abi as Abi,
};

export const navOracle: ContractRef = {
  address: requireAddress("NEXT_PUBLIC_NAV_ORACLE_ADDRESS", process.env.NEXT_PUBLIC_NAV_ORACLE_ADDRESS),
  abi: mockNavOracleArtifact.abi as Abi,
};

export const usdc: ContractRef = {
  address: requireAddress("NEXT_PUBLIC_USDC_ADDRESS", process.env.NEXT_PUBLIC_USDC_ADDRESS),
  abi: mockUsdcArtifact.abi as Abi,
};

export const DEPLOYER = requireAddress("NEXT_PUBLIC_DEPLOYER", process.env.NEXT_PUBLIC_DEPLOYER);

/** Insurable Hyperliquid vaults. `annualRateBps` is the quoted annual premium rate. */
export type InsuredVault = { key: string; name: string; address: Address; annualRateBps: bigint };

export const INSURED_VAULTS: InsuredVault[] = [
  { key: "hlp", name: "HLP", address: requireAddress("NEXT_PUBLIC_HLP_VAULT", process.env.NEXT_PUBLIC_HLP_VAULT), annualRateBps: BigInt(300) },
  { key: "pf1", name: "PF1", address: requireAddress("NEXT_PUBLIC_PF1_VAULT", process.env.NEXT_PUBLIC_PF1_VAULT), annualRateBps: BigInt(300) },
];

export function vaultName(address: Address): string {
  return INSURED_VAULTS.find((v) => v.address.toLowerCase() === address.toLowerCase())?.name ?? address;
}

// Mirrors InsuranceVault constants.
export const USDC_DECIMALS = 6;
export const BPS = BigInt(10_000);
export const PERIODS_PER_YEAR = BigInt(13);
export const MAX_PAYOUT_BPS = BigInt(1_500);
export const PERIOD_SECONDS = 28 * 24 * 60 * 60;

/**
 * Per-period premium for `notional` at an annual rate. The contract requires
 * premium * 13 * BPS >= notional * MIN_PREMIUM_BPS, so the annual rate is split over 13 periods
 * (not 365/28) and rounded up.
 */
export function quotePremium(notional: bigint, annualRateBps: bigint): bigint {
  const den = BPS * PERIODS_PER_YEAR;
  return (notional * annualRateBps + den - BigInt(1)) / den;
}
