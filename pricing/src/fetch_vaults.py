"""Fetch NAV and PnL history for a universe of Hyperliquid vaults.

The info API has no bulk vault listing ({"type": "leaderboard"} is rejected and
{"type": "vaultSummaries"} returns []), so the universe is a fixed list of addresses:

  - HLP parent and its child vaults. Children are checked against the parent's
    relationship.childAddresses at run time.
  - Named vaults from the project seed list.
  - Fillers: the 9 largest other open vaults by TVL with at least 180 days of history,
    as of 2026-11-29.

Seed-list names were resolved to addresses with the Hyperliquid UI's vault list
(https://stats-data.hyperliquid.xyz/Mainnet/vaults), which is not used at run time.

vault_type is a manual label from each vault's description:
  backstop    liquidation backstop or a pool that absorbs liquidations (HLP, liquidators)
  mm          market making
  directional takes discretionary or systematic directional / relative-value risk

Outputs:
  pricing/data/vaults/<address>.csv   date, account_value, cumulative_pnl  (allTime history)
  pricing/data/vaults_universe.csv    one row per vault: metadata and coverage
"""

import re
import time

import pandas as pd

from fetch_hlp import DATA_DIR, HLP_VAULT, fetch_vault_details, history_to_series

VAULT_DIR = DATA_DIR / "vaults"

# (address, group, vault_type)
VAULTS = [
    # HLP parent and children
    (HLP_VAULT, "hlp", "backstop"),
    ("0x2e3d94f0562703b25c83308a05046ddaf9a8dd14", "hlp_child", "backstop"),  # HLP Liquidator (1)
    ("0xb0a55f13d22f66e6d495ac98113841b2326e9540", "hlp_child", "backstop"),  # HLP Liquidator 2
    ("0x5e177e5e39c0f4e421f5865a6d8beed8d921cb70", "hlp_child", "backstop"),  # HLP Liquidator 3
    ("0x2ed5c4484ea3ff8b57d5f2fb152a40d9f2b68308", "hlp_child", "backstop"),  # HLP Liquidator 4
    ("0x010461c14e146ac35fe42271bdc1134ee31c703a", "hlp_child", "mm"),        # HLP Strategy A
    ("0x31ca8395cf837de08b24da3f660e77761dfb974b", "hlp_child", "mm"),        # HLP Strategy B
    ("0x469f690213c467c39a23efacfd2816896009d7d8", "hlp_child", "mm"),        # HLP Strategy X
    # Named seed vaults
    ("0xa1b6d8efbcb2fb750a84dbc05649fa4968034f04", "seed", "directional"),    # PF1
    ("0x8fc7c0442e582bca195978c5a4fdec2e7c5bb0f7", "seed", "directional"),    # Elsewhere
    ("0x3005fade4c0df5e1cd187d7062da359416f0eb8e", "seed", "directional"),    # Delta_01
    ("0x5661a070eb13c7c55ac3210b2447d4bea426cbf5", "seed", "directional"),    # +convexity
    ("0xa844d7ac9fa3424c4fd38a25baa23e460ec3e802", "seed", "directional"),    # 69 Jump Street
    ("0x1e37a337ed460039d1b15bd3bc489de789768d5e", "seed", "directional"),    # Growi HF
    ("0xda51323fe9800c8365646ad5c7ade0dd17fdc167", "seed", "directional"),    # Citadel
    ("0xa6a34f0bf2ccea9a1ddf9e9a973f17c498dc5e40", "seed", "directional"),    # FC Genesis - Quantum
    ("0x73ce82fb75868af2a687e9889fcf058dd1cf8ce9", "seed", "directional"),    # Long LINK Short XRP
    ("0x5a733b25a17dc0f26b862ca9e32b439801b1a8c7", "seed", "directional"),    # Hyperliquidity Trader (HLT)
    # Fillers: largest open vaults by TVL, >= 180 days history
    ("0xd6e56265890b76413d1d527eb9b75e334c0c5b42", "filler", "directional"),  # Systemic Strategies HyperGrowth
    ("0x07fd993f0fa3a185f7207adccd29f7a87404689d", "filler", "directional"),  # Systemic Strategies L/S Grids
    ("0x654016a8c9fcf0c4cb7ed6078aba21f7f399f7b7", "filler", "directional"),  # BredoStrategy
    ("0xac26cf5f3c46b5e102048c65b977d2551b72a9c7", "filler", "directional"),  # Long HYPE & BTC | Short Garbage
    ("0x780825f3f0ad6799e304fb843387934c1fa06e70", "filler", "directional"),  # AILAB TEST ULTRA
    ("0xb1505ad1a4c7755e0eb236aa2f4327bfc3474768", "filler", "directional"),  # Bitcoin Moving Average Long/Short
    ("0x115849ce84370f25cadcf0d348510d73837e1aa5", "filler", "directional"),  # Orbit Value Strategies
    ("0xc179e03922afe8fa9533d3f896338b9fb87ce0c8", "filler", "mm"),           # drkmttr ("market making automation")
    ("0x49a648936441b22f28f069d3c088928682b277ae", "filler", "directional"),  # Black Ops
]


def ascii_name(name: str) -> str:
    """Drop non-ASCII symbols some vaults put in their names; collapse whitespace."""
    return re.sub(r"\s+", " ", name.encode("ascii", "ignore").decode()).strip()


def main() -> None:
    VAULT_DIR.mkdir(parents=True, exist_ok=True)
    rows = []
    for address, group, vault_type in VAULTS:
        data = fetch_vault_details(address)
        all_time = dict(data["portfolio"])["allTime"]

        if address == HLP_VAULT:
            children = set(data.get("relationship", {}).get("data", {}).get("childAddresses", []))
            listed = {a for a, g, _ in VAULTS if g == "hlp_child"}
            if children != listed:
                print(f"WARNING: HLP children differ from list. "
                      f"missing={sorted(children - listed)} extra={sorted(listed - children)}")

        av = history_to_series(all_time["accountValueHistory"], "account_value")
        pnl = history_to_series(all_time["pnlHistory"], "cumulative_pnl")
        df = pd.concat([av, pnl], axis=1, join="inner")
        df = df[df["account_value"] > 0]  # index is undefined on an empty account
        df.rename_axis("date").to_csv(VAULT_DIR / f"{address}.csv", date_format="%Y-%m-%d")

        gaps = df.index.to_series().diff().dt.days.dropna()
        rows.append({
            "address": address,
            "name": ascii_name(data["name"]),
            "group": group,
            "vault_type": vault_type,
            "relationship": data.get("relationship", {}).get("type"),
            "first_date": df.index.min().date(),
            "last_date": df.index.max().date(),
            "n_obs": len(df),
            "median_gap_days": gaps.median(),
            "account_value_last": df["account_value"].iloc[-1],
        })
        time.sleep(0.2)

    uni = pd.DataFrame(rows)
    uni.to_csv(DATA_DIR / "vaults_universe.csv", index=False)

    print(f"Vaults: {len(uni)}  ({uni['vault_type'].value_counts().to_dict()})")
    print(f"Overall range: {uni['first_date'].min()} -> {uni['last_date'].max()}\n")
    with pd.option_context("display.width", 160, "display.max_colwidth", 34):
        print(uni[["name", "vault_type", "first_date", "last_date", "n_obs", "median_gap_days"]]
              .to_string(index=False))


if __name__ == "__main__":
    main()
