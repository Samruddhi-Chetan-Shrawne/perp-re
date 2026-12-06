"use client";

import { useReadContracts } from "wagmi";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { insuranceVault, poolShare } from "@/lib/contracts";
import { fmtUsdc } from "@/lib/format";
import { useAllPolicies } from "@/lib/policies";

function Stat({ title, value, note }: { title: string; value: string; note: string }) {
  return (
    <Card>
      <CardHeader>
        <CardDescription>{title}</CardDescription>
        <CardTitle className="text-2xl tabular-nums">{value}</CardTitle>
      </CardHeader>
      <CardContent className="text-xs text-muted-foreground">{note}</CardContent>
    </Card>
  );
}

export function PoolStats() {
  const { data } = useReadContracts({
    contracts: [
      { ...insuranceVault, functionName: "totalAssets" },
      { ...insuranceVault, functionName: "pool" },
      { ...insuranceVault, functionName: "outstandingExposure" },
      { ...poolShare, functionName: "totalSupply" },
    ],
  });
  const [totalAssets, freeCapital, exposure, supply] = (data ?? []).map((r) =>
    r.status === "success" ? (r.result as bigint) : undefined,
  );
  const { policies, isLoading } = useAllPolicies();
  const active = policies.filter((p) => !p.settled).length;

  return (
    <div className="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4">
      <Stat title="Pool size (USDC)" value={fmtUsdc(totalAssets)} note={`Free capital ${fmtUsdc(freeCapital)}`} />
      <Stat title="Outstanding coverage (USDC)" value={fmtUsdc(exposure)} note="Sum of reserved maximum payouts" />
      <Stat
        title="Active policies"
        value={isLoading ? "-" : String(active)}
        note={isLoading ? "Loading" : `${policies.length} written in total`}
      />
      <Stat title="Shares outstanding (preRe)" value={fmtUsdc(supply)} note="Underwriter pool shares" />
    </div>
  );
}
