"use client";

import type { ReactNode } from "react";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";

/** One plain sentence per term. */
export const GLOSSARY = {
  nav: "The value of one unit of the vault, which moves with its trading gains and losses but not with deposits or withdrawals.",
  drawdown: "How far the vault's value has fallen from its highest point.",
  attachment: "The fall in vault value at which the policy starts to pay, here 10%.",
  limit: "The fall in vault value beyond which the payout stops growing, here 25%.",
  preRe: "Your share of the underwriting pool, which grows when the pool earns premiums and shrinks when it pays claims.",
  outstandingCoverage: "Money set aside to pay the largest possible claim on every active policy.",
} as const;

/** Inline text with a dotted underline that shows a one-sentence explanation on hover or focus. */
export function Term({ term, children }: { term: keyof typeof GLOSSARY; children: ReactNode }) {
  return (
    <Tooltip>
      <TooltipTrigger
        render={<span tabIndex={0} />}
        className="cursor-help underline decoration-dotted decoration-muted-foreground underline-offset-4"
      >
        {children}
      </TooltipTrigger>
      <TooltipContent>{GLOSSARY[term]}</TooltipContent>
    </Tooltip>
  );
}
