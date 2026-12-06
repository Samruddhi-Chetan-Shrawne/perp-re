"use client";

import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { type Address, createTestClient, http, isAddress, parseUnits, publicActions } from "viem";
import { toast } from "sonner";
import { useAccount, usePublicClient } from "wagmi";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { DEPLOYER, INSURED_VAULTS, navOracle } from "@/lib/contracts";
import { fmtNav, fmtTime } from "@/lib/format";
import { errorMessage, useChainTime, useTxRunner } from "@/lib/hooks";
import { localChain } from "@/lib/wagmi";

const DAY = BigInt(86_400);
const CRASH_TARGET = parseUnits("0.82", 18);
const CRASH_DAYS = 14;

type Obs = { timestamp: bigint; nav: bigint };

// Anvil time control goes straight to the RPC (evm_increaseTime + evm_mine), not through the wallet.
const anvilClient = createTestClient({ mode: "anvil", chain: localChain, transport: http(localChain.rpcUrls.default.http[0]) }).extend(
  publicActions,
);

async function advanceChainTime(seconds: number): Promise<bigint> {
  const id = await anvilClient.getChainId();
  if (id !== 31337) throw new Error(`Refusing to change time on chain ${id}; only anvil (31337) is allowed`);
  await anvilClient.increaseTime({ seconds });
  await anvilClient.mine({ blocks: 1 });
  return (await anvilClient.getBlock()).timestamp;
}

export default function AdminPage() {
  const { address } = useAccount();
  if (!address || address.toLowerCase() !== DEPLOYER.toLowerCase()) {
    return (
      <Card>
        <CardHeader>
          <CardTitle>Admin</CardTitle>
          <CardDescription>This page is only available to the deployer wallet ({DEPLOYER}).</CardDescription>
        </CardHeader>
      </Card>
    );
  }
  return <AdminPanel />;
}

function AdminPanel() {
  const client = usePublicClient();
  const now = useChainTime();
  const post = useTxRunner();
  const crash = useTxRunner();
  const [vaultText, setVaultText] = useState<string>(INSURED_VAULTS[0].address);
  const [tsText, setTsText] = useState("");
  const [valueText, setValueText] = useState("");
  const queryClient = useQueryClient();
  const [advancing, setAdvancing] = useState<string | null>(null);

  async function advance(label: string, seconds: number) {
    setAdvancing(label);
    try {
      const ts = await advanceChainTime(seconds);
      toast.success(`Chain time advanced ${label}`, { description: `New block timestamp ${ts} (${fmtTime(ts)})` });
    } catch (err) {
      toast.error("Could not advance chain time", { description: errorMessage(err) });
    } finally {
      setAdvancing(null);
      await queryClient.invalidateQueries();
    }
  }

  // Full observation history per listed vault, from NavSet events (oldest first).
  const { data: history } = useQuery({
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

  let value: bigint | undefined;
  try {
    value = valueText.trim() ? parseUnits(valueText.trim(), 18) : undefined;
  } catch {
    value = undefined;
  }
  const ts = /^\d+$/.test(tsText.trim()) ? BigInt(tsText.trim()) : undefined;
  const validPost = isAddress(vaultText) && ts !== undefined && value !== undefined && value > BigInt(0);

  async function postNav() {
    if (!validPost) return;
    const ok = await post.run([
      { label: "Posting NAV", request: { ...navOracle, functionName: "setNav", args: [vaultText as Address, ts, value] } },
    ]);
    if (ok) setValueText("");
  }

  const hlp = INSURED_VAULTS.find((v) => v.key === "hlp")!;
  const hlpObs = history?.hlp ?? [];
  const hlpLast = hlpObs.at(-1);

  // Daily steps from the latest HLP NAV down to 0.82, starting the day after max(chain time, last observation).
  async function simulateCrash() {
    if (!hlpLast || now === undefined) return;
    const start = now > hlpLast.timestamp ? now : hlpLast.timestamp;
    const n = BigInt(CRASH_DAYS);
    const steps = Array.from({ length: CRASH_DAYS }, (_, i) => {
      const k = BigInt(i + 1);
      const nav = hlpLast.nav + ((CRASH_TARGET - hlpLast.nav) * k) / n;
      return {
        label: `Posting crash ${i + 1}/${CRASH_DAYS}`,
        request: { ...navOracle, functionName: "setNav", args: [hlp.address, start + k * DAY, nav] },
      };
    });
    await crash.run(steps);
  }

  return (
    <div className="grid gap-6 lg:grid-cols-2">
      <Card>
        <CardHeader>
          <CardTitle>Post a NAV value</CardTitle>
          <CardDescription>
            Timestamps must not be earlier than the vault&apos;s latest observation. Chain time: {fmtTime(now)} (
            {now?.toString() ?? "-"})
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="vault">Vault address</Label>
            <Input id="vault" value={vaultText} onChange={(e) => setVaultText(e.target.value)} />
            <div className="flex gap-2">
              {INSURED_VAULTS.map((v) => (
                <Button key={v.key} variant="outline" size="sm" onClick={() => setVaultText(v.address)}>
                  {v.name}
                </Button>
              ))}
            </div>
          </div>
          <div className="space-y-2">
            <Label htmlFor="ts">Timestamp (unix seconds)</Label>
            <div className="flex gap-2">
              <Input id="ts" inputMode="numeric" value={tsText} onChange={(e) => setTsText(e.target.value)} />
              <Button variant="outline" disabled={now === undefined} onClick={() => setTsText(now!.toString())}>
                Now
              </Button>
            </div>
          </div>
          <div className="space-y-2">
            <Label htmlFor="value">NAV (decimal, e.g. 0.95)</Label>
            <Input id="value" inputMode="decimal" value={valueText} onChange={(e) => setValueText(e.target.value)} />
          </div>
          <Button className="w-full" disabled={!validPost || post.busy} onClick={postNav}>
            {post.pending ?? "Post NAV"}
          </Button>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Chain time</CardTitle>
          <CardDescription>
            Local anvil only. Moves the chain clock forward and mines a block, e.g. to let policies reach their period
            end. Current: {fmtTime(now)}
          </CardDescription>
        </CardHeader>
        <CardContent className="flex gap-3">
          <Button variant="outline" disabled={advancing !== null} onClick={() => advance("1 day", 86_400)}>
            {advancing === "1 day" ? "Advancing" : "Advance 1 day"}
          </Button>
          <Button disabled={advancing !== null} onClick={() => advance("28 days", 2_419_200)}>
            {advancing === "28 days" ? "Advancing" : "Advance 28 days"}
          </Button>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Simulate crash</CardTitle>
          <CardDescription>
            Posts {CRASH_DAYS} daily HLP observations falling in equal steps from the latest value (
            {fmtNav(hlpLast?.nav)}) to 0.820000. Each step is a separate transaction.
          </CardDescription>
        </CardHeader>
        <CardContent>
          <Button className="w-full" variant="destructive" disabled={!hlpLast || now === undefined || crash.busy} onClick={simulateCrash}>
            {crash.pending ?? "Simulate crash"}
          </Button>
        </CardContent>
      </Card>

      {INSURED_VAULTS.map((v) => (
        <Card key={v.key}>
          <CardHeader>
            <CardTitle>{v.name}: last 5 NAV values</CardTitle>
            <CardDescription>{history ? `${history[v.key].length} observations in total` : "Loading"}</CardDescription>
          </CardHeader>
          <CardContent>
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Timestamp</TableHead>
                  <TableHead className="text-right">NAV</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(history?.[v.key] ?? [])
                  .slice(-5)
                  .reverse()
                  .map((o) => (
                    <TableRow key={o.timestamp.toString()}>
                      <TableCell>{fmtTime(o.timestamp)}</TableCell>
                      <TableCell className="text-right tabular-nums">{fmtNav(o.nav)}</TableCell>
                    </TableRow>
                  ))}
              </TableBody>
            </Table>
          </CardContent>
        </Card>
      ))}
    </div>
  );
}
