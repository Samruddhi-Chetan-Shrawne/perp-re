"""Shared return and drawdown construction for vault NAV series.

Same logic as notebook 02 (Modified Dietz returns with two guards, 14-day grid,
window-local drawdowns), factored out so later notebooks import one definition.
"""

from pathlib import Path

import numpy as np
import pandas as pd

DATA_DIR = Path(__file__).resolve().parents[1] / "data"


def load_universe(data_dir: Path = DATA_DIR) -> tuple[pd.DataFrame, dict[str, pd.DataFrame]]:
    uni = pd.read_csv(data_dir / "vaults_universe.csv")
    raw = {a: pd.read_csv(data_dir / "vaults" / f"{a}.csv", parse_dates=["date"], index_col="date")
           for a in uni["address"]}
    return uni, raw


def md_returns(df: pd.DataFrame) -> pd.DataFrame:
    """Modified Dietz period returns (w = 0.5) from account_value and cumulative_pnl.

    Guards (HLP child vaults only, in practice):
      - denominator <= 0: fall back to dPnL / AV_{t-1}
      - return < -100%: floor at -100%
    """
    av_prev = df["account_value"].shift(1)
    dpnl = df["cumulative_pnl"].diff()
    flow = df["account_value"] - av_prev - dpnl
    den = av_prev + 0.5 * flow
    r = dpnl / den
    fallback = den <= 0
    r[fallback] = (dpnl / av_prev)[fallback]
    floored = r < -1
    r = r.clip(lower=-1.0)
    return pd.DataFrame({"r": r, "fallback": fallback, "floored": floored}).iloc[1:]


def to_grid(r: pd.Series, anchor: pd.Timestamp | None = None, period_days: int = 14) -> pd.Series:
    """Compound period returns into fixed buckets counted back from `anchor`.

    Bucket k covers (anchor - (k+1)*period, anchor - k*period] and is labeled by its end date.
    Buckets with no observations are absent, not zero.
    """
    anchor = r.index.max() if anchor is None else anchor
    # days before anchor in [k*period, (k+1)*period) -> bucket k, so an observation exactly
    # at anchor - k*period ends bucket k
    bucket = (anchor - r.index).days // period_days
    g = (1 + r).groupby(bucket).prod() - 1
    g.index = pd.DatetimeIndex([anchor - pd.Timedelta(days=period_days * b) for b in g.index])
    return g.sort_index()


def window_losses(r: pd.Series, days: int = 28) -> pd.Series:
    """L_t = 1 - NAV_t / max NAV over [t - days, t], with returns in (t - days, t] chained from 1."""
    out = {}
    for t in r.index:
        rw = r[(r.index > t - pd.Timedelta(days=days)) & (r.index <= t)]
        path = np.r_[1.0, np.cumprod(1 + rw.values)]
        peak = np.maximum.accumulate(path)
        out[t] = 1 - path[-1] / peak[-1] if peak[-1] > 0 else 1.0
    return pd.Series(out, dtype=float) + 0.0


def complete_window_losses(df: pd.DataFrame, days: int) -> pd.Series:
    """window_losses on Modified Dietz returns, keeping only dates whose full window lies inside the history."""
    L = window_losses(md_returns(df)["r"], days)
    return L[L.index - pd.Timedelta(days=days) >= df.index.min()]


def period_losses(r: pd.Series, anchor: pd.Timestamp, days: int = 28) -> pd.Series:
    """Peak-to-trough loss within fixed, non-overlapping periods counted back from `anchor`.

    Period k covers (anchor - (k+1)*days, anchor - k*days] and is labeled by its end date. Each
    native return is assigned to the period its observation date falls in; the path within the
    period starts at 1. A return whose observation lands just after a period boundary also spans
    part of the previous period, so boundaries are accurate only to the native cadence.
    """
    bucket = (anchor - r.index).days // days
    out = {}
    for b, rb in r.groupby(bucket):
        path = np.r_[1.0, np.cumprod(1 + rb.values)]
        peak = np.maximum.accumulate(path)
        out[anchor - pd.Timedelta(days=days * b)] = 1 - path[-1] / peak[-1] if peak[-1] > 0 else 1.0
    return (pd.Series(out, dtype=float) + 0.0).sort_index()
