"use client";

import { useState } from "react";
import { formatUnits, parseUnits } from "viem";
import { useAccount, useReadContract, useReadContracts } from "wagmi";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Term } from "@/components/term";
import { USDC_DECIMALS, insuranceVault, poolShare, usdc } from "@/lib/contracts";
import { fmtUsdc } from "@/lib/format";
import { useTxRunner } from "@/lib/hooks";

function parseAmount(s: string): bigint | undefined {
  try {
    const v = parseUnits(s.trim(), USDC_DECIMALS); // preRe uses USDC's 6 decimals
    return v > BigInt(0) ? v : undefined;
  } catch {
    return undefined;
  }
}

function Row({ k, v }: { k: React.ReactNode; v: string }) {
  return (
    <div className="flex justify-between gap-4 text-sm">
      <span className="text-muted-foreground">{k}</span>
      <span className="tabular-nums">{v}</span>
    </div>
  );
}

export default function UnderwritePage() {
  const { address } = useAccount();
  const deposit = useTxRunner();
  const withdraw = useTxRunner();
  const [depositText, setDepositText] = useState("");
  const [withdrawText, setWithdrawText] = useState("");
  const depositAmt = parseAmount(depositText);
  const withdrawShares = parseAmount(withdrawText);

  const { data: poolData } = useReadContracts({
    contracts: [
      { ...insuranceVault, functionName: "totalAssets" },
      { ...insuranceVault, functionName: "pool" },
      { ...poolShare, functionName: "totalSupply" },
    ],
  });
  const [totalAssets, freeCapital, supply] = (poolData ?? []).map((r) =>
    r.status === "success" ? (r.result as bigint) : undefined,
  );

  const { data: acct } = useReadContracts({
    contracts: [
      { ...poolShare, functionName: "balanceOf", args: [address!] },
      { ...usdc, functionName: "balanceOf", args: [address!] },
      { ...usdc, functionName: "allowance", args: [address!, insuranceVault.address] },
    ],
    query: { enabled: !!address },
  });
  const [shareBal, usdcBal, allowance] = (acct ?? []).map((r) =>
    r.status === "success" ? (r.result as bigint) : undefined,
  );

  const { data: shareValue } = useReadContract({
    ...insuranceVault,
    functionName: "previewWithdraw",
    args: [shareBal ?? BigInt(0)],
    query: { enabled: shareBal !== undefined },
  });
  const { data: depositPreview } = useReadContract({
    ...insuranceVault,
    functionName: "previewDeposit",
    args: [depositAmt ?? BigInt(0)],
    query: { enabled: depositAmt !== undefined },
  });
  const { data: withdrawPreview } = useReadContract({
    ...insuranceVault,
    functionName: "previewWithdraw",
    args: [withdrawShares ?? BigInt(0)],
    query: { enabled: withdrawShares !== undefined },
  });

  const sharePrice =
    totalAssets === undefined || supply === undefined
      ? "-"
      : supply === BigInt(0)
        ? "1.000000 (no shares yet)"
        : (Number(formatUnits(totalAssets, USDC_DECIMALS)) / Number(formatUnits(supply, USDC_DECIMALS))).toFixed(6);
  const withdrawTooLarge =
    withdrawShares !== undefined && shareBal !== undefined && withdrawShares > shareBal;
  const withdrawOverFree =
    withdrawPreview !== undefined && freeCapital !== undefined && (withdrawPreview as bigint) > freeCapital;

  async function onDeposit() {
    if (depositAmt === undefined) return;
    const steps = [];
    if ((allowance ?? BigInt(0)) < depositAmt) {
      steps.push({
        label: "Approving USDC",
        request: { ...usdc, functionName: "approve", args: [insuranceVault.address, depositAmt] },
      });
    }
    steps.push({ label: "Depositing", request: { ...insuranceVault, functionName: "deposit", args: [depositAmt] } });
    if (await deposit.run(steps)) setDepositText("");
  }

  async function onWithdraw() {
    if (withdrawShares === undefined) return;
    const ok = await withdraw.run([
      { label: "Withdrawing", request: { ...insuranceVault, functionName: "withdraw", args: [withdrawShares] } },
    ]);
    if (ok) setWithdrawText("");
  }

  return (
    <div className="grid gap-6 lg:grid-cols-2">
      <Card className="lg:col-span-2">
        <CardHeader>
          <CardTitle>Underwriting pool</CardTitle>
          <CardDescription>
            Deposits earn 90% of every premium and back every policy&apos;s maximum payout. You can withdraw any
            part of the pool that is not currently reserved against an active policy.
          </CardDescription>
        </CardHeader>
        <CardContent className="grid gap-2 sm:grid-cols-2">
          <Row k="Pool size (USDC)" v={fmtUsdc(totalAssets)} />
          <Row k="Free capital (USDC)" v={fmtUsdc(freeCapital)} />
          <Row k={<>Shares outstanding (<Term term="preRe">preRe</Term>)</>} v={fmtUsdc(supply)} />
          <Row k={<>Share price (USDC per <Term term="preRe">preRe</Term>)</>} v={sharePrice} />
          <Row k={<>Your <Term term="preRe">preRe</Term> balance</>} v={address ? fmtUsdc(shareBal) : "-"} />
          <Row k="Its current USDC value" v={address ? fmtUsdc(shareValue as bigint | undefined) : "-"} />
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Deposit</CardTitle>
          <CardDescription>Your USDC balance: {address ? fmtUsdc(usdcBal) : "-"}</CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="deposit">Amount (USDC)</Label>
            <Input id="deposit" inputMode="decimal" value={depositText} onChange={(e) => setDepositText(e.target.value)} />
          </div>
          <Row k={<>You receive (<Term term="preRe">preRe</Term>)</>} v={fmtUsdc(depositPreview as bigint | undefined)} />
          <Button
            className="w-full"
            disabled={!address || depositAmt === undefined || deposit.busy}
            onClick={onDeposit}
          >
            {deposit.pending ?? "Deposit"}
          </Button>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Withdraw</CardTitle>
          <CardDescription>
            Return <Term term="preRe">preRe</Term> for your proportional share of the pool.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="withdraw">
              <Term term="preRe">Shares (preRe)</Term>
            </Label>
            <div className="flex gap-2">
              <Input id="withdraw" inputMode="decimal" value={withdrawText} onChange={(e) => setWithdrawText(e.target.value)} />
              <Button
                variant="outline"
                disabled={!shareBal}
                onClick={() => shareBal !== undefined && setWithdrawText(formatUnits(shareBal, USDC_DECIMALS))}
              >
                Max
              </Button>
            </div>
          </div>
          <Row k="You receive (USDC)" v={fmtUsdc(withdrawPreview as bigint | undefined)} />
          {withdrawTooLarge && <p className="text-sm text-destructive">This is more than your preRe balance.</p>}
          {withdrawOverFree && (
            <p className="text-sm text-destructive">This is more than the free capital. The rest is reserved against active policies.</p>
          )}
          <Button
            className="w-full"
            variant="secondary"
            disabled={!address || withdrawShares === undefined || withdrawTooLarge || withdraw.busy}
            onClick={onWithdraw}
          >
            {withdraw.pending ?? "Withdraw"}
          </Button>
        </CardContent>
      </Card>
    </div>
  );
}
