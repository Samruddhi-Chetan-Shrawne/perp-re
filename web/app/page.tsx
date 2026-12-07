import Link from "next/link";
import { PoolStats } from "@/components/pool-stats";
import { buttonVariants } from "@/components/ui/button";

export default function DashboardPage() {
  return (
    <div className="space-y-8">
      <h1 className="text-2xl font-semibold tracking-tight">
        Perp-Re: parametric drawdown insurance for Hyperliquid vault depositors
      </h1>
      <PoolStats />
      <p className="max-w-3xl text-muted-foreground">
        Perp-Re pays depositors in Hyperliquid vaults when the vault&apos;s NAV falls more than 10% from its peak
        during a 28-day policy. Payouts cover drawdowns up to 25%, capped at 15% of your insured amount.
        Underwriters fund a shared pool and earn 90% of premium flow.
      </p>
      <div className="flex gap-3">
        <Link href="/buy" className={buttonVariants({ size: "lg" })}>
          Buy cover
        </Link>
        <Link href="/underwrite" className={buttonVariants({ variant: "outline", size: "lg" })}>
          Underwrite
        </Link>
      </div>
    </div>
  );
}
