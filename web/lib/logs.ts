import type { PublicClient } from "viem";

// Public RPCs cap eth_getLogs ranges (publicnode Sepolia: 50,000 blocks), so event reads are split into windows
// starting at the deployment block. On anvil the deploy block is 0 and one window covers everything.
// publicnode also load-balances across nodes, some of which intermittently answer "pruned history unavailable",
// so each window is retried a few times before the error surfaces.
const DEPLOY_BLOCK = BigInt(process.env.NEXT_PUBLIC_DEPLOY_BLOCK ?? "0");
const WINDOW = BigInt(50_000);
const ATTEMPTS = 4;

type EventsArgs = Parameters<PublicClient["getContractEvents"]>[0];

/** getContractEvents from NEXT_PUBLIC_DEPLOY_BLOCK to the latest block, in RPC-sized windows, oldest first. */
export async function getEventsSinceDeploy(
  client: PublicClient,
  args: Omit<EventsArgs, "fromBlock" | "toBlock">,
): Promise<{ args: unknown }[]> {
  const latest = await client.getBlockNumber();
  const out: { args: unknown }[] = [];
  for (let from = DEPLOY_BLOCK; from <= latest; from += WINDOW) {
    const to = from + WINDOW - BigInt(1) < latest ? from + WINDOW - BigInt(1) : latest;
    const req = { ...args, fromBlock: from, toBlock: to } as EventsArgs;
    for (let attempt = 1; ; attempt++) {
      try {
        out.push(...((await client.getContractEvents(req)) as { args: unknown }[]));
        break;
      } catch (e) {
        if (attempt >= ATTEMPTS) throw e;
        await new Promise((r) => setTimeout(r, 500 * attempt));
      }
    }
  }
  return out;
}
