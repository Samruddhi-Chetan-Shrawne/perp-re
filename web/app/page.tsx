import Link from "next/link";
import { PoolStats } from "@/components/pool-stats";
import { buttonVariants } from "@/components/ui/button";

export default function DashboardPage() {
  return (
    <div className="space-y-8">
      <h1 className="text-2xl font-semibold tracking-tight">
        Perp-Re — parametric drawdown insurance for Hyperliquid vault depositors
      </h1>
      <PoolStats />
      <p className="max-w-3xl text-muted-foreground">
        Perp-Re pays vault depositors when the vault they hold falls more than 10% from its peak within a 28-day
        policy period. The payout is the drawdown beyond 10%, capped at 15% of the covered amount, and is
        computed from the vault&apos;s NAV with no claims process. Underwriters fund a single pool that earns
        the premiums and backs every policy in full.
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
