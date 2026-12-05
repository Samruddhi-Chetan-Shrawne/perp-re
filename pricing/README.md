# perp-re pricing: single-layer MVP

## Product

Perp-Re lets Hyperliquid vault depositors buy parametric drawdown insurance on their specific vault exposure. The smart contract pays a predefined share of the drawdown when the covered vault's NAV drops by more than 10% over a 28-day window. Pricing is empirical, derived from each vault's observed loss history.

Terms used below:
- **NAV:** net asset value per unit of a vault, built as an index from the vault's history.
- **Drawdown:** the percentage fall from the highest NAV inside a 28-day window to the NAV at its end.
- **Layer loss:** the payout as a fraction of notional, $\min(\max(\text{drawdown} - 10\%, 0), 15\%)$.
- **Loss ratio:** payouts divided by the premium credited to the pool.

## Final knobs

| Knob | Value | Why |
|---|---|---|
| Chain | HyperEVM | Hyperliquid's EVM chain is where the vaults' depositors and USDC already are. |
| Capital structure | Single underwriting pool | All premiums go into one pool and all payouts come out of it. Each policy's maximum payout is reserved from free capital when it is written, so a written policy is always fully backed. |
| Coverage layer | 10-25% (attachment 10%, limit 25%, max payout 15% of notional) | 10% sits above routine volatility (HLP's largest 28-day drawdown is 5.9%), and capping at 25% keeps each policy's liability known when it is written. |
| Policy duration | 28 days | Notebook 05's window sweep: 14 days misses two-period declines on biweekly vaults, and 56 days halves the sample for about 1 point of extra tail. |
| Premium floor | 3% of notional per year | Most vaults have never reached 10%, so the data prices them at zero. The floor is the minimum charge for risk not yet observed. |
| Premium cap | 25% of notional per year | A vault whose premium would exceed the cap is declined. Above it, cover is a prepaid transfer of expected losses that only buyers who expect a loss would take. |
| Load | 2.5x on expected loss | One combined margin for survivorship (only surviving vaults are in the sample), estimation error and adverse selection. It is a judgment, not an estimate. |
| Protocol fee | 10% of premium | The other 90% is credited to the pool. The fee is applied as a gross-up, so premium = loaded rate / 0.9. |
| Observation source | Modified Dietz flow-adjusted NAV index from the Hyperliquid `vaultDetails` API | Account value moves with deposits and withdrawals. Each period's return is PnL divided by starting value plus half of net flows, so flows do not appear as gains or losses. |

Premium formula: $\text{rate} = \max\left(13 \cdot \overline{L} \cdot 2.5 / 0.9,\ 3\%\right)$ of notional per year, where $\overline{L}$ is the mean 28-day layer loss and 13 is the number of 28-day periods per year.

## Vault universe

The universe is HLP plus the five publicly depositable open vaults that cleared the premium cap in the earlier 27-vault screen (notebooks 02-03). Data runs to 2026-12-04. TVL is total value locked, the vault's account value on that date.

| Vault | History from | Native sampling | TVL (USD m) |
|---|---|---|---|
| HLP | 2023-05-10 | biweekly | 156.96 |
| PF1 | 2025-06-18 | weekly | 0.44 |
| 69 Jump Street | 2025-01-22 | weekly | 0.19 |
| Elsewhere | 2024-07-10 | biweekly | 0.91 |
| +convexity | 2025-08-27 | weekly | 1.73 |
| Growi HF | 2024-07-10 | biweekly | 8.55 |

The API sets the sampling by vault age. Weekly series show somewhat larger drawdowns than biweekly series for the same risk, so cross-vault comparisons carry that bias.

## Results

Premium and trigger frequency (notebook 06) come from each vault's full history. Trigger frequency is the share of 28-day windows with layer loss > 0.

| Vault | Premium (annual % of notional) | Trigger frequency |
|---|---|---|
| HLP | 3.00% (floor) | 0.0% |
| PF1 | 3.00% (floor; data alone gives 1.89%) | 2.7% |
| 69 Jump Street | 3.00% (floor) | 0.0% |
| Elsewhere | declined (data gives 97.5%) | 24.3% |
| +convexity | 3.00% (floor; data alone gives 2.58%) | 4.5% |
| Growi HF | 7.00% | 7.4% |

**Backtest (notebook 07).**

*Setup:*
- A \$10M pool writes one \$100K policy per eligible vault in each of 40 periods of 28 days, ending between Dec 2023 and 2026-12-04.
- Each premium uses only the history available when its period starts.
- A vault becomes eligible after 182 days of history.

*Results:*
- **Loss ratio:** 50% (\$12,825 of payouts on \$25,532 of pool premium).
- **Pool return:** +0.04% per year. Maximum drawdown 0.08%.
- **Written and declined:** 105 policy-periods written and 22 declined.
- **Vaults offered:** 5 of 6. Elsewhere was declined in 22 of its 24 eligible periods. It was written twice in early 2025 (at 23.7% and 20.7%) before its price crossed the cap.

Every price rests on thin data, meaning fewer than 20 independent triggering windows per vault.

## Findings

- **HLP's parent NAV has not crossed the 10% attachment in this history.** Its largest 28-day drawdown is 5.9%, so it prices at the floor. Its backstop risk lives at the sub-vault level and is not captured by this instrument.
- **The three writable vaults with observed tails (PF1, +convexity, Growi HF) are priced from their own data.** Growi HF's 7.00% is set by its losses. For PF1 and +convexity the data-implied rate (1.89%, 2.58%) is below the floor, so the floor sets the price.
- **Elsewhere is declined because its honest premium exceeds the retail-rational cap.** That premium is 97.5% of notional per year against a 25% cap, driven by a multi-month collapse (April-July 2025).
- **The 10-25% layer produces a 50% loss ratio across observed history.** This is preliminary evidence of underwriting profitability. It rests on four payouts, and \$9.0K of the \$12.8K paid is from the final period (PF1 and Growi HF), whose last observation is a partial day.

## Notebooks

| Notebook | Purpose |
|---|---|
| `01_nav_distribution` | HLP Modified Dietz NAV index and its drawdown distribution. |
| `04_narrow_universe` | The six-vault universe at daily and native resolution: indices, TVL, volatility. |
| `05_window_sweep` | Drawdown distributions at 7/14/28/56 days; selects the 28-day window. |
| `06_tiered_pricing` | Per-vault premium table with thin-data flags and the Elsewhere decline check. |
| `07_tiered_backtest` | Expanding-window backtest of the single pool. |

`02_vault_universe` and `03_layer_pricing` are deprecated. They are retained to document the broader 27-vault screen.

## Limitations and future work

- **Deeper cover:** layers attaching at 20% or more need scenario-based pricing, which is not built here. The history holds almost no losses that deep.
- **HLP protocol risk:** losses at the protocol level need event-based cover, not NAV-drawdown cover. That is a separate product line.
- **Oracle:** the MVP oracle is a mock (`MockNavOracle`). Production needs historical NAV posted by a keeper or read from a HyperEVM precompile.
- **Premium enforcement:** pricing is computed off-chain in the MVP. The contract only checks that a premium lies between the floor and the cap. Production needs signed quotes that the contract verifies.
