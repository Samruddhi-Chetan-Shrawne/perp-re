"""Fetch recent daily NAV history for the narrowed vault universe, in append mode.

The info API's finest multi-week history is the "month" portfolio entry (~31 days, several
points per day); "week" covers the last ~7 days at ~3h cadence. Both are reduced to one
observation per UTC day (the last one), merged, and appended to any history already on disk.
The API cannot return older daily data, so the on-disk history only grows if this script is
run at least once a month.

Outputs:
  pricing/data/daily_nav/<slug>.csv   date, account_value, cumulative_pnl (cumulative since inception)
  pricing/data/daily_nav/_runs.csv    run_timestamp, vault_slug, observations_added
"""

from datetime import datetime, timezone

import pandas as pd

from fetch_hlp import DATA_DIR, fetch_vault_details, history_to_series
from narrow_universe import NARROW_VAULTS

DAILY_DIR = DATA_DIR / "daily_nav"
RUNS_FILE = DAILY_DIR / "_runs.csv"


def rebase_pnl(entry: dict, reference: dict, label: str) -> list:
    """Shift an entry's pnlHistory onto the reference entry's baseline.

    Each portfolio entry reports PnL cumulative from its own window start ("month" starts at 0
    on its first day), while "allTime" is cumulative from inception. On timestamps the two share,
    the difference is a single constant; adding it puts every stored value on the inception
    basis, so daily files and long_nav files agree and runs can be appended consistently.
    """
    ref = {t: float(v) for t, v in reference["pnlHistory"]}
    own = {t: float(v) for t, v in entry["pnlHistory"]}
    common = sorted(set(ref) & set(own))
    if not common:
        raise ValueError(f"{label}: no timestamp shared with allTime; cannot rebase PnL")
    offsets = [ref[t] - own[t] for t in common]
    if max(offsets) - min(offsets) > 1e-3:
        raise ValueError(f"{label}: PnL offset to allTime is not constant ({min(offsets)}..{max(offsets)})")
    return [[t, own[t] + offsets[0]] for t, _ in entry["pnlHistory"]]


def daily_frame(entry: dict, pnl_history: list) -> pd.DataFrame:
    """Last observation per UTC day, as account_value / cumulative_pnl."""
    av = history_to_series(entry["accountValueHistory"], "account_value")
    pnl = history_to_series(pnl_history, "cumulative_pnl")
    return pd.concat([av, pnl], axis=1, join="inner")


def fetch_daily(address: str) -> pd.DataFrame:
    portfolio = dict(fetch_vault_details(address)["portfolio"])
    for key in ("month", "week", "allTime"):
        if key not in portfolio:
            raise ValueError(f"{address}: no '{key}' portfolio entry. Entries: {list(portfolio)}")
    month, week = (daily_frame(portfolio[k], rebase_pnl(portfolio[k], portfolio["allTime"], f"{address} {k}"))
                   for k in ("month", "week"))
    # "week" is denser over the last 7 days; on shared dates its last point is at least as late
    df = pd.concat([month, week])
    df = df[~df.index.duplicated(keep="last")].sort_index()
    return df[df["account_value"] > 0]


def main() -> None:
    DAILY_DIR.mkdir(parents=True, exist_ok=True)
    run_ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    runs = []
    for slug, name, address in NARROW_VAULTS:
        new = fetch_daily(address)
        path = DAILY_DIR / f"{slug}.csv"
        if path.exists():
            old = pd.read_csv(path, parse_dates=["date"], index_col="date")
            added = len(new.index.difference(old.index))
            # on a shared date the fresh fetch wins (e.g. a partial day completed since the last run)
            merged = pd.concat([old, new])
            merged = merged[~merged.index.duplicated(keep="last")].sort_index()
        else:
            added, merged = len(new), new
        merged.rename_axis("date").to_csv(path, date_format="%Y-%m-%d")
        runs.append({"run_timestamp": run_ts, "vault_slug": slug, "observations_added": added})
        print(f"{name:16s} on disk: {len(merged):4d} obs  {merged.index.min().date()} -> "
              f"{merged.index.max().date()}  latest: {merged.index.max().date()}  added this run: {added}")

    runs = pd.DataFrame(runs)
    runs.to_csv(RUNS_FILE, mode="a", header=not RUNS_FILE.exists(), index=False)
    print(f"\n{len(runs)} vaults; run logged to {RUNS_FILE.relative_to(DATA_DIR.parent)}")


if __name__ == "__main__":
    main()
