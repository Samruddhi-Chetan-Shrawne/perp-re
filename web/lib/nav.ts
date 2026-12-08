"use client";

import { useQuery } from "@tanstack/react-query";
import { usePublicClient } from "wagmi";
import { INSURED_VAULTS, navOracle } from "./contracts";

export type Obs = { timestamp: bigint; nav: bigint };

/** Every stored oracle observation per listed vault (keyed by vault key, oldest first), read from oracle storage. */
export function useNavHistory() {
  const client = usePublicClient();
  return useQuery({
    queryKey: ["nav-history"],
    enabled: !!client,
    queryFn: async () => {
      const rows = await Promise.all(
        INSURED_VAULTS.map((v) => client!.readContract({ ...navOracle, functionName: "observations", args: [v.address] })),
      );
      return Object.fromEntries(INSURED_VAULTS.map((v, i) => [v.key, rows[i] as Obs[]])) as Record<string, Obs[]>;
    },
  });
}
