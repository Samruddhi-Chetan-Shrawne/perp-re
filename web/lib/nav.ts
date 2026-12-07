"use client";

import { useQuery } from "@tanstack/react-query";
import { usePublicClient } from "wagmi";
import { INSURED_VAULTS, navOracle } from "./contracts";

export type Obs = { timestamp: bigint; nav: bigint };

/** Every stored oracle observation per listed vault (keyed by vault key, oldest first), from NavSet events. */
export function useNavHistory() {
  const client = usePublicClient();
  return useQuery({
    queryKey: ["nav-history"],
    enabled: !!client,
    queryFn: async () => {
      const out: Record<string, Obs[]> = {};
      for (const v of INSURED_VAULTS) {
        const logs = await client!.getContractEvents({
          ...navOracle,
          eventName: "NavSet",
          args: { vault: v.address },
          fromBlock: BigInt(0),
        });
        // Writing an existing timestamp overwrites it on-chain, so keep the last event per timestamp.
        const byTs = new Map<string, Obs>();
        for (const l of logs) {
          const a = l.args as { timestamp: bigint; nav: bigint };
          byTs.set(a.timestamp.toString(), { timestamp: a.timestamp, nav: a.nav });
        }
        out[v.key] = [...byTs.values()];
      }
      return out;
    },
  });
}
