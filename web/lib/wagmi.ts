import { connectorsForWallets } from "@rainbow-me/rainbowkit";
import { injectedWallet } from "@rainbow-me/rainbowkit/wallets";
import { createConfig, http } from "wagmi";
import { anvil } from "wagmi/chains";

const rpcUrl = process.env.NEXT_PUBLIC_RPC_URL;
if (!rpcUrl) throw new Error("Missing environment variable NEXT_PUBLIC_RPC_URL (see web/.env.local)");

const chainId = Number(process.env.NEXT_PUBLIC_CHAIN_ID ?? anvil.id);
if (chainId !== anvil.id) throw new Error(`NEXT_PUBLIC_CHAIN_ID is ${chainId}; this build targets anvil (${anvil.id})`);

/** Local anvil, with the RPC URL taken from the environment. */
export const localChain = { ...anvil, rpcUrls: { default: { http: [rpcUrl] } } } as const;

// Injected wallets only (MetaMask extension etc.). WalletConnect-based wallets would need a
// WalletConnect Cloud project id, which a local anvil demo does not have.
const connectors = connectorsForWallets([{ groupName: "Browser wallet", wallets: [injectedWallet] }], {
  appName: "Perp-Re",
  projectId: process.env.NEXT_PUBLIC_WALLETCONNECT_PROJECT_ID ?? "unused-local",
});

export const wagmiConfig = createConfig({
  chains: [localChain],
  connectors,
  transports: { [localChain.id]: http(rpcUrl) },
  ssr: true,
});
