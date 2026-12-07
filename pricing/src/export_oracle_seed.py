"""Export daily Modified Dietz NAV indices as oracle seed files for contracts/script/Deploy.s.sol.

For each seeded vault, reads pricing/data/daily_nav/<slug>.csv, keeps rows in the last LOOKBACK_DAYS
(by date, counted back from the last row), chains Modified Dietz returns into an index starting at 1.0,
and writes contracts/script/seed/<slug>.json with 1e18 fixed-point NAVs.

Elsewhere is seeded with a synthetic flat NAV of 1.0 on HLP's dates instead of its real data (demo choice:
it is a declined vault, and the demo shows no recent stress history for it). Its seed file carries
"synthetic": true.

Timestamps: each CSV row is the last observation of a UTC day, so it is stamped at 23:59:59 UTC of
that day. Stamping at 00:00 would let a query earlier that day see the day's closing value.

Usage (from the repo root): python pricing/src/export_oracle_seed.py
"""

import json
from decimal import Decimal
from pathlib import Path

import pandas as pd

from narrow_universe import NARROW_VAULTS
from vault_returns import md_returns

SEED_SLUGS = ["hlp", "pf1", "growi-hf"]
FLAT_SLUGS = ["elsewhere"]  # synthetic flat 1.0, see module docstring
LOOKBACK_DAYS = 90
ROOT = Path(__file__).resolve().parents[2]
DAILY_DIR = ROOT / "pricing" / "data" / "daily_nav"
OUT_DIR = ROOT / "contracts" / "script" / "seed"


def seed_for(slug: str, address: str) -> dict:
    df = pd.read_csv(DAILY_DIR / f"{slug}.csv", parse_dates=["date"], index_col="date").sort_index()
    df = df[df.index > df.index.max() - pd.Timedelta(days=LOOKBACK_DAYS)]
    index = pd.concat([pd.Series([1.0], index=df.index[:1]), (1 + md_returns(df)["r"]).cumprod()])
    ts = (index.index + pd.Timedelta(days=1) - pd.Timedelta(seconds=1)).tz_localize("UTC")
    return {
        "vault": address,
        "slug": slug,
        "firstDate": str(index.index[0].date()),
        "lastDate": str(index.index[-1].date()),
        "timestamps": [int(t.timestamp()) for t in ts],
        # decimal strings: exact integers, no float formatting in JSON
        "navs": [str(int(Decimal(repr(v)) * Decimal(10**18))) for v in index],
    }


def flat_seed(slug: str, address: str, like: dict) -> dict:
    """Flat NAV of exactly 1.0 on the same timestamps as `like`."""
    return {**like, "vault": address, "slug": slug, "synthetic": True, "navs": [str(10**18)] * len(like["navs"])}


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    addr = {s: a for s, _, a in NARROW_VAULTS}
    for slug in SEED_SLUGS:
        seed = seed_for(slug, addr[slug])
        (OUT_DIR / f"{slug}.json").write_text(json.dumps(seed, indent=2) + "\n")
        print(f"{slug}: {len(seed['navs'])} observations, {seed['firstDate']} to {seed['lastDate']}")
    template = seed_for(SEED_SLUGS[0], addr[SEED_SLUGS[0]])
    for slug in FLAT_SLUGS:
        seed = flat_seed(slug, addr[slug], template)
        (OUT_DIR / f"{slug}.json").write_text(json.dumps(seed, indent=2) + "\n")
        print(f"{slug}: {len(seed['navs'])} observations, flat 1.0 (synthetic), {seed['firstDate']} to {seed['lastDate']}")


if __name__ == "__main__":
    main()
