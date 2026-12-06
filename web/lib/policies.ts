"use client";

import type { Address } from "viem";
import { useReadContract, useReadContracts } from "wagmi";
import { insuranceVault } from "./contracts";

export type Policy = {
  id: bigint;
  holder: Address;
  vault: Address;
  notional: bigint;
  periodStart: bigint;
  periodEnd: bigint;
  premium: bigint;
  settled: boolean;
  peakAtStart: bigint;
};

type PolicyTuple = [Address, Address, bigint, bigint, bigint, bigint, boolean, bigint];

/** Every policy ever written, read from the public `policies` mapping (ids 0 .. nextPolicyId - 1). */
export function useAllPolicies() {
  const { data: next } = useReadContract({ ...insuranceVault, functionName: "nextPolicyId" });
  const count = Number((next as bigint | undefined) ?? BigInt(0));
  const ids = Array.from({ length: count }, (_, i) => BigInt(i));
  const { data, isPending } = useReadContracts({
    contracts: ids.map((id) => ({ ...insuranceVault, functionName: "policies", args: [id] })),
    query: { enabled: count > 0 },
  });
  const policies: Policy[] = (data ?? []).flatMap((r, i) => {
    if (r.status !== "success") return [];
    const [holder, vault, notional, periodStart, periodEnd, premium, settled, peakAtStart] = r.result as PolicyTuple;
    return [{ id: ids[i], holder, vault, notional, periodStart, periodEnd, premium, settled, peakAtStart }];
  });
  return { policies, isLoading: next === undefined || (count > 0 && isPending) };
}
