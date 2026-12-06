import { formatUnits } from "viem";
import { USDC_DECIMALS } from "./contracts";

const usd = new Intl.NumberFormat("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

/** 6-decimal USDC units to "1,234.56". */
export function fmtUsdc(v: bigint | undefined): string {
  return v === undefined ? "-" : usd.format(Number(formatUnits(v, USDC_DECIMALS)));
}

/** 1e18 NAV to a 6-place decimal. */
export function fmtNav(v: bigint | undefined): string {
  return v === undefined ? "-" : Number(formatUnits(v, 18)).toFixed(6);
}

/** Unix seconds to "YYYY-MM-DD HH:MM UTC". */
export function fmtTime(ts: bigint | number | undefined): string {
  if (ts === undefined) return "-";
  return new Date(Number(ts) * 1000).toISOString().slice(0, 16).replace("T", " ") + " UTC";
}

export function shortAddr(a: string): string {
  return `${a.slice(0, 6)}...${a.slice(-4)}`;
}
