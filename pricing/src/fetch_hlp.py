"""Fetch HLP vault history from the Hyperliquid info API and save it as CSVs.

Outputs (in pricing/data/):
    hlp_nav.csv        date, account_value   raw vault TVL (includes deposit/withdrawal flows)
    hlp_pnl.csv        date, cumulative_pnl  raw cumulative PnL
    hlp_nav_index.csv  date, nav_index, nav_index_naive
                       flow-adjusted NAV indices (Modified Dietz, simple), NAV_0 = 1

The API's "allTime" history is sampled roughly every 14 days.
"""

from pathlib import Path

import pandas as pd
import requests

API_URL = "https://api.hyperliquid.xyz/info"
HLP_VAULT = "0xdfc24b077bc1425ad1dea75bcb6f8158e10df303"
DATA_DIR = Path(__file__).resolve().parents[1] / "data"


def fetch_vault_details(vault: str = HLP_VAULT) -> dict:
    resp = requests.post(
        API_URL,
        json={"type": "vaultDetails", "vaultAddress": vault},
        timeout=30,
    )
    resp.raise_for_status()
    return resp.json()


def history_to_series(history: list, name: str) -> pd.Series:
    """[[timestamp_ms, value_str], ...] -> float Series indexed by UTC date.

    Several observations can share a date; keep the last one.
    """
    df = pd.DataFrame(history, columns=["ts_ms", name])
    df["date"] = pd.to_datetime(df["ts_ms"], unit="ms", utc=True).dt.tz_localize(None).dt.normalize()
    df[name] = df[name].astype(float)
    df = df.sort_values("ts_ms").drop_duplicates("date", keep="last")
    return df.set_index("date")[name]


FLOW_WEIGHT = 0.5  # Modified Dietz: net flows assumed to arrive mid-period


def build_nav_index(account_value: pd.Series, cumulative_pnl: pd.Series) -> pd.DataFrame:
    """Flow-adjusted NAV indices, both with NAV_0 = 1 at the first observation.

    pnlHistory is cumulative, so per-period PnL is dPnL_t = pnl_t - pnl_{t-1}.
    Net depositor flow is inferred as F_t = AV_t - AV_{t-1} - dPnL_t.

    nav_index        Modified Dietz:  r_t = dPnL_t / (AV_{t-1} + w * F_t),  w = 0.5
    nav_index_naive  simple:          r_t = dPnL_t / AV_{t-1}

    NAV_t = prod_{s<=t} (1 + r_s). The first observation has no prior period; it is
    the base date (NAV = 1) and contributes no return.
    """
    df = pd.concat([account_value, cumulative_pnl], axis=1, join="inner")
    av_prev = df["account_value"].shift(1)
    dpnl = df["cumulative_pnl"].diff()
    flow = df["account_value"] - av_prev - dpnl

    denom_md = av_prev + FLOW_WEIGHT * flow
    if (denom_md.iloc[1:] <= 0).any():
        bad = denom_md.iloc[1:][denom_md.iloc[1:] <= 0]
        raise ValueError(f"Non-positive Modified Dietz denominator on {list(bad.index.date)}")

    def chain(r: pd.Series) -> pd.Series:
        return pd.concat([pd.Series([1.0], index=df.index[:1]), (1.0 + r.iloc[1:]).cumprod()])

    return pd.DataFrame({
        "nav_index": chain(dpnl / denom_md),
        "nav_index_naive": chain(dpnl / av_prev),
    })


def main() -> None:
    data = fetch_vault_details()

    portfolio = data.get("portfolio")
    if not isinstance(portfolio, list):
        raise ValueError(f"Unexpected response: no 'portfolio' list. Keys: {list(data)}")
    entries = dict(portfolio)
    if "allTime" not in entries:
        raise ValueError(f"No 'allTime' entry in portfolio. Entries: {list(entries)}")
    all_time = entries["allTime"]
    for key in ("accountValueHistory", "pnlHistory"):
        if key not in all_time:
            raise ValueError(f"'allTime' missing '{key}'. Keys: {list(all_time)}")

    av = history_to_series(all_time["accountValueHistory"], "account_value")
    pnl = history_to_series(all_time["pnlHistory"], "cumulative_pnl")

    # The vault's first record is an empty account (value 0); it carries no information
    # and would make r_t undefined. Normally removed by date dedupe, but guard anyway.
    av = av[av > 0]
    pnl = pnl.loc[pnl.index.isin(av.index)]

    nav = build_nav_index(av, pnl)

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    av.rename_axis("date").to_csv(DATA_DIR / "hlp_nav.csv", date_format="%Y-%m-%d")
    pnl.rename_axis("date").to_csv(DATA_DIR / "hlp_pnl.csv", date_format="%Y-%m-%d")
    nav.rename_axis("date").to_csv(DATA_DIR / "hlp_nav_index.csv", date_format="%Y-%m-%d")

    gaps = av.index.to_series().diff().dt.days.dropna()
    print(f"Vault: {data.get('name')} ({data.get('vaultAddress')})")
    print(f"Date range:     {av.index.min().date()} -> {av.index.max().date()}")
    print(f"Observations:   {len(av)}  (median gap {gaps.median():.0f} days)")
    print(f"First NAV:      {av.iloc[0]:,.2f}")
    print(f"Last NAV:       {av.iloc[-1]:,.2f}")
    print(f"Max NAV:        {av.max():,.2f}  ({av.idxmax().date()})")
    print(f"Min NAV:        {av.min():,.2f}  ({av.idxmin().date()})")
    print(f"NAV index last: {nav['nav_index'].iloc[-1]:.4f} Modified Dietz, "
          f"{nav['nav_index_naive'].iloc[-1]:.4f} naive  (base {nav.index[0].date()} = 1)")


if __name__ == "__main__":
    main()
