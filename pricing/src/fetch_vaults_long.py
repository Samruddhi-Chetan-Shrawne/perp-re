"""Fetch the full ("allTime") NAV history for the narrowed vault universe.

The API samples allTime at a cadence that depends on vault age: weekly for younger vaults
(PF1, 69 Jump Street, +convexity), biweekly for older ones (HLP, Elsewhere, Growi HF).
The median gap is stored with each series so downstream code can label it.

Output:
  pricing/data/long_nav/<slug>.csv   date, account_value, cumulative_pnl, sampling_days_median
"""

import pandas as pd

from fetch_hlp import DATA_DIR, fetch_vault_details, history_to_series
from narrow_universe import NARROW_VAULTS

LONG_DIR = DATA_DIR / "long_nav"


def main() -> None:
    LONG_DIR.mkdir(parents=True, exist_ok=True)
    for slug, name, address in NARROW_VAULTS:
        all_time = dict(fetch_vault_details(address)["portfolio"])["allTime"]
        av = history_to_series(all_time["accountValueHistory"], "account_value")
        pnl = history_to_series(all_time["pnlHistory"], "cumulative_pnl")
        df = pd.concat([av, pnl], axis=1, join="inner")
        df = df[df["account_value"] > 0]
        cadence = int(round(df.index.to_series().diff().dt.days.median()))
        df["sampling_days_median"] = cadence
        df.rename_axis("date").to_csv(LONG_DIR / f"{slug}.csv", date_format="%Y-%m-%d")
        print(f"{name:16s} {len(df):4d} obs  {df.index.min().date()} -> {df.index.max().date()}  "
              f"native cadence {cadence} days")


if __name__ == "__main__":
    main()
