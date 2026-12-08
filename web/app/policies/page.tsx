"use client";

import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { parseEventLogs } from "viem";
import { useAccount, usePublicClient } from "wagmi";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { insuranceVault, vaultName } from "@/lib/contracts";
import { fmtNav, fmtTime, fmtUsdc } from "@/lib/format";
import { useChainTime, useTxRunner } from "@/lib/hooks";
import { getEventsSinceDeploy } from "@/lib/logs";
import { useAllPolicies } from "@/lib/policies";

type Settlement = { policyId: bigint; peakNav: bigint; navAtEnd: bigint; drawdownBps: bigint; payout: bigint };

export default function PoliciesPage() {
  const { address } = useAccount();
  const client = usePublicClient();
  const now = useChainTime();
  const { policies, isLoading } = useAllPolicies();
  const { run, busy } = useTxRunner();
  const [settlingId, setSettlingId] = useState<bigint | null>(null);
  const [result, setResult] = useState<Settlement | null>(null);

  // Settlement outcomes for already-settled policies, from PolicySettled events.
  const { data: settlements } = useQuery({
    queryKey: ["policy-settlements"],
    enabled: !!client,
    queryFn: async () => {
      const logs = await getEventsSinceDeploy(client!, { ...insuranceVault, eventName: "PolicySettled" });
      return new Map(
        logs.map((l) => {
          const a = l.args as unknown as Settlement;
          return [a.policyId.toString(), a];
        }),
      );
    },
  });

  const mine = address ? policies.filter((p) => p.holder.toLowerCase() === address.toLowerCase()) : [];

  async function settle(id: bigint) {
    setSettlingId(id);
    const receipts = await run([
      { label: "Settling", request: { ...insuranceVault, functionName: "settlePolicy", args: [id] } },
    ]);
    setSettlingId(null);
    if (!receipts) return;
    const [ev] = parseEventLogs({ abi: insuranceVault.abi, logs: receipts[0].logs, eventName: "PolicySettled" });
    if (ev) setResult(ev.args as unknown as Settlement);
  }

  return (
    <Card>
      <CardHeader>
        <CardTitle>My policies</CardTitle>
        <CardDescription>
          A policy can be settled by anyone once its period has ended; any payout goes to the holder. Chain time:{" "}
          {fmtTime(now)}
        </CardDescription>
      </CardHeader>
      <CardContent>
        {!address ? (
          <p className="text-sm text-muted-foreground">Connect a wallet to see your policies.</p>
        ) : isLoading ? (
          <p className="text-sm text-muted-foreground">Loading policies...</p>
        ) : mine.length === 0 ? (
          <p className="text-sm text-muted-foreground">No policies for this wallet yet.</p>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Policy ID</TableHead>
                <TableHead>Vault</TableHead>
                <TableHead className="text-right">Notional (USDC)</TableHead>
                <TableHead>Period start</TableHead>
                <TableHead>Period end</TableHead>
                <TableHead className="text-right">Premium paid (USDC)</TableHead>
                <TableHead>Status</TableHead>
                <TableHead>Action</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {mine.map((p) => {
                const expired = now !== undefined && now > p.periodEnd;
                const s = settlements?.get(p.id.toString());
                return (
                  <TableRow key={p.id.toString()}>
                    <TableCell>{p.id.toString()}</TableCell>
                    <TableCell>{vaultName(p.vault)}</TableCell>
                    <TableCell className="text-right tabular-nums">{fmtUsdc(p.notional)}</TableCell>
                    <TableCell>{fmtTime(p.periodStart)}</TableCell>
                    <TableCell>{fmtTime(p.periodEnd)}</TableCell>
                    <TableCell className="text-right tabular-nums">{fmtUsdc(p.premium)}</TableCell>
                    <TableCell>
                      {p.settled ? `settled${s ? `, paid ${fmtUsdc(s.payout)}` : ""}` : expired ? "active (period ended)" : "active"}
                    </TableCell>
                    <TableCell>
                      {!p.settled && expired && (
                        <Button size="sm" disabled={busy} onClick={() => settle(p.id)}>
                          {settlingId === p.id ? "Settling" : "Settle"}
                        </Button>
                      )}
                    </TableCell>
                  </TableRow>
                );
              })}
            </TableBody>
          </Table>
        )}
      </CardContent>

      <Dialog open={result !== null} onOpenChange={(open) => !open && setResult(null)}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Policy {result?.policyId.toString()} settled</DialogTitle>
            <DialogDescription>
              {result && result.payout > BigInt(0)
                ? "The payout has been sent to the policyholder."
                : "The drawdown did not reach the 10% attachment, so nothing was paid."}
            </DialogDescription>
          </DialogHeader>
          {result && (
            <div className="space-y-1 text-sm">
              <div className="flex justify-between"><span className="text-muted-foreground">Payout (USDC)</span><span className="tabular-nums">{fmtUsdc(result.payout)}</span></div>
              <div className="flex justify-between"><span className="text-muted-foreground">Drawdown</span><span className="tabular-nums">{(Number(result.drawdownBps) / 100).toFixed(2)}%</span></div>
              <div className="flex justify-between"><span className="text-muted-foreground">Peak NAV</span><span className="tabular-nums">{fmtNav(result.peakNav)}</span></div>
              <div className="flex justify-between"><span className="text-muted-foreground">NAV at period end</span><span className="tabular-nums">{fmtNav(result.navAtEnd)}</span></div>
            </div>
          )}
          <DialogFooter>
            <Button onClick={() => setResult(null)}>Close</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </Card>
  );
}
