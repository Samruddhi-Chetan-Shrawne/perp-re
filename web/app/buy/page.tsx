"use client";

import { useRouter } from "next/navigation";
import { type ReactNode, useState } from "react";
import { parseUnits } from "viem";
import { useAccount, useReadContracts } from "wagmi";
import { NavChart } from "@/components/nav-chart";
import { Term } from "@/components/term";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import {
  BPS,
  INSURED_VAULTS,
  MAX_PAYOUT_BPS,
  PERIOD_SECONDS,
  PERIODS_PER_YEAR,
  USDC_DECIMALS,
  insuranceVault,
  navOracle,
  quotePremium,
  usdc,
} from "@/lib/contracts";
import { fmtNav, fmtUsdc } from "@/lib/format";
import { useChainTime, useTxRunner } from "@/lib/hooks";
import { useNavHistory } from "@/lib/nav";

function parseUsdc(s: string): bigint | undefined {
  try {
    const v = parseUnits(s.trim(), USDC_DECIMALS);
    return v > BigInt(0) ? v : undefined;
  } catch {
    return undefined;
  }
}

/** "1.018789 (+1.9%)": NAV with its change from the oracle's first stored observation. */
function navWithChange(nav: bigint | undefined, first: bigint | undefined): string {
  if (nav === undefined) return "-";
  if (first === undefined || first === BigInt(0)) return fmtNav(nav);
  const pct = (Number(nav) / Number(first) - 1) * 100;
  const sign = pct > 0 ? "+" : pct < 0 ? "−" : "";
  return `${fmtNav(nav)} (${sign}${Math.abs(pct).toFixed(1)}%)`;
}

function Row({ k, v }: { k: ReactNode; v: string }) {
  return (
    <div className="flex justify-between gap-4 text-sm">
      <span className="text-muted-foreground">{k}</span>
      <span className="tabular-nums">{v}</span>
    </div>
  );
}

export default function BuyPage() {
  const router = useRouter();
  const { address } = useAccount();
  const now = useChainTime();
  const { run, pending, busy } = useTxRunner();
  const { data: history } = useNavHistory();
  const [vaultKey, setVaultKey] = useState(INSURED_VAULTS[0].key);
  const [notionalText, setNotionalText] = useState("100000");

  const vault = INSURED_VAULTS.find((v) => v.key === vaultKey) ?? INSURED_VAULTS[0];
  const declined = vault.annualRateBps === null;
  const notional = parseUsdc(notionalText);
  const premium =
    notional === undefined || vault.annualRateBps === null ? undefined : quotePremium(notional, vault.annualRateBps);
  const maxPayout = notional === undefined ? undefined : (notional * MAX_PAYOUT_BPS) / BPS;
  const windowStart = now === undefined ? undefined : now - BigInt(PERIOD_SECONDS);

  // NAV and 28-day peak for every listed vault, at chain time.
  const { data: navData } = useReadContracts({
    contracts: INSURED_VAULTS.flatMap((v) => [
      { ...navOracle, functionName: "getNav", args: [v.address, now ?? BigInt(0)] },
      { ...navOracle, functionName: "getPeakNav", args: [v.address, windowStart ?? BigInt(0), now ?? BigInt(0)] },
    ]),
    query: { enabled: now !== undefined },
  });
  const navOf = (i: number) => {
    const r = navData?.[i];
    return r?.status === "success" ? (r.result as bigint) : undefined;
  };
  const nav = Object.fromEntries(INSURED_VAULTS.map((v, i) => [v.key, { nav: navOf(2 * i), peak: navOf(2 * i + 1) }]));

  const { data: acct } = useReadContracts({
    contracts: [
      { ...usdc, functionName: "balanceOf", args: [address!] },
      { ...usdc, functionName: "allowance", args: [address!, insuranceVault.address] },
      { ...insuranceVault, functionName: "pool" },
    ],
    query: { enabled: !!address },
  });
  const [balance, allowance, freeCapital] = (acct ?? []).map((r) =>
    r.status === "success" ? (r.result as bigint) : undefined,
  );

  // The pool must be able to reserve the max payout (its free capital plus this premium's 90% share).
  const capacity =
    freeCapital === undefined || premium === undefined ? undefined : freeCapital + (premium * BigInt(9)) / BigInt(10);
  const overCapacity = capacity !== undefined && maxPayout !== undefined && maxPayout > capacity;
  const insufficientBalance = balance !== undefined && premium !== undefined && premium > balance;
  const selected = nav[vault.key];
  const obs = history?.[vault.key] ?? [];
  const first = obs[0]?.nav;

  async function buy() {
    if (!address || notional === undefined || premium === undefined) return;
    const steps = [];
    if ((allowance ?? BigInt(0)) < premium) {
      steps.push({
        label: "Approving USDC",
        request: { ...usdc, functionName: "approve", args: [insuranceVault.address, premium] },
      });
    }
    steps.push({
      label: "Buying policy",
      request: { ...insuranceVault, functionName: "buyPolicy", args: [vault.address, notional, premium] },
    });
    const receipts = await run(steps);
    if (receipts) router.push("/policies");
  }

  return (
    <div className="grid gap-6 lg:grid-cols-2">
      <Card>
        <CardHeader>
          <CardTitle>Buy drawdown cover</CardTitle>
          <CardDescription>
            One 28-day period starting at purchase. Pays the vault&apos;s fall beyond 10%, up to 15% of the insured
            amount.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-5">
          <div className="space-y-2">
            <Label>Vault</Label>
            <Select
              items={Object.fromEntries(INSURED_VAULTS.map((v) => [v.key, v.name]))}
              value={vaultKey}
              onValueChange={(v) => v && setVaultKey(v as string)}
            >
              <SelectTrigger className="w-full">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {INSURED_VAULTS.map((v) => (
                  <SelectItem key={v.key} value={v.key}>
                    {v.name}
                    {v.annualRateBps === null ? " (not offered)" : ""}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <div className="space-y-1 rounded-lg border p-3">
              <Row k={<>Current <Term term="nav">NAV</Term></>} v={navWithChange(selected?.nav, first)} />
              <Row k={<>Peak <Term term="nav">NAV</Term>, last 28 days</>} v={navWithChange(selected?.peak, first)} />
              <Row
                k={<><Term term="drawdown">Drawdown</Term> from peak</>}
                v={
                  selected?.nav && selected?.peak
                    ? `${((1 - Number(selected.nav) / Number(selected.peak)) * 100).toFixed(2)}%`
                    : "-"
                }
              />
              <p className="pt-1 text-xs text-muted-foreground">Change in brackets is since the first stored value.</p>
            </div>
          </div>
          <div className="space-y-2">
            <Label htmlFor="notional">Notional (USDC)</Label>
            <Input
              id="notional"
              inputMode="decimal"
              value={notionalText}
              onChange={(e) => setNotionalText(e.target.value)}
              aria-invalid={notionalText !== "" && notional === undefined}
            />
          </div>
          <Button
            className="w-full"
            size="lg"
            disabled={declined || !address || !premium || busy || overCapacity}
            onClick={buy}
          >
            {declined ? "Not offered" : (pending ?? (address ? "Buy policy" : "Connect a wallet to buy"))}
          </Button>
          {!declined && overCapacity && (
            <p className="text-sm text-destructive">
              The pool cannot reserve this policy&apos;s maximum payout ({fmtUsdc(maxPayout)} USDC against{" "}
              {fmtUsdc(capacity)} USDC of capacity). Lower the notional or add underwriting capital.
            </p>
          )}
          {!declined && insufficientBalance && (
            <p className="text-sm text-destructive">Your USDC balance is below the premium.</p>
          )}
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Quote</CardTitle>
          <CardDescription>
            Premium per 28-day period, quoted off-chain and checked on-chain against the 3% to 25% yearly band.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-2">
          <Row k="Vault" v={vault.name} />
          {declined ? (
            <p className="rounded-lg border border-destructive/40 p-3 text-sm">
              Not offered. Elsewhere crashed 77% in 2025 and remains outside our underwriting criteria. Empirical
              premium would exceed 25% of notional per year.
            </p>
          ) : (
            <>
              <Row k="Annual rate" v={`${(Number(vault.annualRateBps) / 100).toFixed(2)}% of notional`} />
              <Row
                k="Premium"
                v={
                  premium === undefined
                    ? "-"
                    : `${fmtUsdc(premium)} per 28 days (${fmtUsdc(premium * PERIODS_PER_YEAR)} per year)`
                }
              />
              <Row
                k={<><Term term="attachment">Attachment</Term> / <Term term="limit">limit</Term></>}
                v="10% / 25% drawdown"
              />
              <Row k="Maximum payout (USDC)" v={fmtUsdc(maxPayout)} />
              <Row k="Your USDC balance" v={fmtUsdc(balance)} />
              <Row k="Pool free capital (USDC)" v={fmtUsdc(freeCapital)} />
            </>
          )}
        </CardContent>
      </Card>

      <Card className="lg:col-span-2">
        <CardHeader>
          <CardTitle>
            {vault.name} <Term term="nav">NAV</Term>
          </CardTitle>
        </CardHeader>
        <CardContent>
          <NavChart obs={obs} peak={selected?.peak} />
        </CardContent>
      </Card>
    </div>
  );
}
