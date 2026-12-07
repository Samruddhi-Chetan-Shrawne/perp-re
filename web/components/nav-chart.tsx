"use client";

import { formatUnits } from "viem";
import { CartesianGrid, Line, LineChart, ReferenceLine, ResponsiveContainer, Tooltip, XAxis, YAxis } from "recharts";
import type { Obs } from "@/lib/nav";

const WINDOW_SECONDS = 32 * 86_400;
const dayLabel = (ts: number) =>
  new Date(ts * 1000).toLocaleDateString("en-US", { month: "short", day: "numeric", timeZone: "UTC" });

/** Line chart of the last 32 days of oracle NAV, with `peak` drawn as a dashed horizontal line. */
export function NavChart({ obs, peak }: { obs: Obs[]; peak: bigint | undefined }) {
  if (obs.length === 0) return <p className="text-sm text-muted-foreground">No NAV observations yet.</p>;
  const last = Number(obs[obs.length - 1].timestamp);
  const data = obs
    .filter((o) => Number(o.timestamp) >= last - WINDOW_SECONDS)
    .map((o) => ({ t: Number(o.timestamp), nav: Number(formatUnits(o.nav, 18)) }));
  const peakNum = peak === undefined ? undefined : Number(formatUnits(peak, 18));

  return (
    <div>
      <div className="h-[200px] w-full">
        <ResponsiveContainer width="100%" height="100%">
          <LineChart data={data} margin={{ top: 8, right: 12, bottom: 0, left: 0 }}>
            <CartesianGrid strokeDasharray="2 4" stroke="var(--border)" vertical={false} />
            <XAxis
              dataKey="t"
              type="number"
              domain={["dataMin", "dataMax"]}
              tickFormatter={dayLabel}
              tick={{ fontSize: 11, fill: "var(--muted-foreground)" }}
              stroke="var(--border)"
            />
            <YAxis
              domain={["auto", "auto"]}
              width={52}
              tickFormatter={(v: number) => v.toFixed(3)}
              tick={{ fontSize: 11, fill: "var(--muted-foreground)" }}
              stroke="var(--border)"
            />
            <Tooltip
              labelFormatter={(t) => dayLabel(Number(t))}
              formatter={(v) => [Number(v).toFixed(6), "NAV"]}
              contentStyle={{ background: "var(--popover)", border: "1px solid var(--border)", fontSize: 12 }}
            />
            {peakNum !== undefined && (
              <ReferenceLine y={peakNum} stroke="var(--muted-foreground)" strokeDasharray="4 4" ifOverflow="extendDomain" />
            )}
            <Line type="linear" dataKey="nav" stroke="var(--foreground)" strokeWidth={2} dot={false} isAnimationActive={false} />
          </LineChart>
        </ResponsiveContainer>
      </div>
      <p className="mt-2 text-xs text-muted-foreground">
        NAV since {dayLabel(data[0].t)}. Peak shown as dashed line.
      </p>
    </div>
  );
}
