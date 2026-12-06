"use client";

import { useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { toast } from "sonner";
import { BaseError, ContractFunctionRevertedError, type TransactionReceipt } from "viem";
import { useBlock, useConfig } from "wagmi";
import { waitForTransactionReceipt, writeContract, type WriteContractParameters } from "wagmi/actions";

/** Human-readable reason from a viem/wagmi error, including decoded custom errors. */
export function errorMessage(err: unknown): string {
  if (err instanceof BaseError) {
    const revert = err.walk((e) => e instanceof ContractFunctionRevertedError);
    if (revert instanceof ContractFunctionRevertedError && revert.data?.errorName) {
      const args = (revert.data.args ?? []).map(String).join(", ");
      return `${revert.data.errorName}(${args})`;
    }
    return err.shortMessage;
  }
  return err instanceof Error ? err.message : String(err);
}

/**
 * Sends contract writes one after another, waiting for each receipt. `pending` holds the label of the
 * step in flight (for button loading states). Failures raise an error toast and return undefined.
 * All cached reads are refetched after the sequence ends, whether it succeeded or not.
 */
export function useTxRunner() {
  const config = useConfig();
  const queryClient = useQueryClient();
  const [pending, setPending] = useState<string | null>(null);

  async function run(
    steps: { label: string; request: WriteContractParameters }[],
  ): Promise<TransactionReceipt[] | undefined> {
    const receipts: TransactionReceipt[] = [];
    try {
      for (const step of steps) {
        setPending(step.label);
        const hash = await writeContract(config, step.request);
        const receipt = await waitForTransactionReceipt(config, { hash });
        if (receipt.status !== "success") throw new Error(`${step.label}: transaction reverted`);
        receipts.push(receipt);
      }
      return receipts;
    } catch (err) {
      toast.error("Transaction failed", { description: errorMessage(err) });
      return undefined;
    } finally {
      setPending(null);
      await queryClient.invalidateQueries();
    }
  }

  return { run, pending, busy: pending !== null };
}

/** Latest block timestamp (chain time, which can differ from wall-clock time on anvil). */
export function useChainTime(): bigint | undefined {
  const { data } = useBlock({ watch: true });
  return data?.timestamp;
}
