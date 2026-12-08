import { connectorsForWallets } from "@rainbow-me/rainbowkit";
import { injectedWallet } from "@rainbow-me/rainbowkit/wallets";
import type { Chain } from "viem";
import { createConfig, http } from "wagmi";
import { anvil, sepolia } from "wagmi/chains";

const rpcUrl = process.env.NEXT_PUBLIC_RPC_URL;
if (!rpcUrl) throw new Error("Missing environment variable NEXT_PUBLIC_RPC_URL (see web/.env.local)");

const SUPPORTED: Record<number, Chain> = {
  [anvil.id]: anvil,
  [sepolia.id]: sepolia,
};
const chainId = Number(process.env.NEXT_PUBLIC_CHAIN_ID ?? anvil.id);
const baseChain = SUPPORTED[chainId];
if (!baseChain)
  throw new Error(`NEXT_PUBLIC_CHAIN_ID is ${chainId}; supported: anvil (${anvil.id}), sepolia (${sepolia.id})`);

/** The chain this build targets (NEXT_PUBLIC_CHAIN_ID), with the RPC URL taken from the environment. */
export const appChain: Chain = {
  ...baseChain,
  rpcUrls: { default: { http: [rpcUrl] } },
};
export const isLocalChain = appChain.id === anvil.id;

// Injected wallets only (MetaMask extension etc.). WalletConnect-based wallets would need a
// WalletConnect Cloud project id, which this demo does not have.
const connectors = connectorsForWallets([{ groupName: "Browser wallet", wallets: [injectedWallet] }], {
  appName: "Perp-Re",
  projectId: process.env.NEXT_PUBLIC_WALLETCONNECT_PROJECT_ID ?? "unused-local",
});

export const wagmiConfig = createConfig({
  chains: [appChain],
  connectors,
  transports: { [appChain.id]: http(rpcUrl) },
  ssr: true,
});
