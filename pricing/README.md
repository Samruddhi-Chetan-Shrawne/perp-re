# perp-re pricing: final design

## Product

perp-re sells parametric drawdown cover to depositors in Hyperliquid vaults. A holder picks a vault, a tier and a notional, and pays an annual premium in 28-day periods. If the vault's net asset value (NAV) falls far enough within a period, the policy pays a fixed share of notional with no claims process. The payout is a function of the observed drawdown only. All premiums go into one pool of underwriter capital, and all payouts come out of it. When a policy is written, its maximum payout is reserved from the pool's free capital (`contracts/src/InsuranceVault.sol`). Prices in this directory are estimated from each vault's own NAV history.

Terms used below:
- **Drawdown:** the percentage fall from the highest NAV inside a 28-day window to the NAV at its end.
- **Attachment:** the drawdown at which the policy starts paying.
- **Limit:** the drawdown at which the payout reaches its maximum.
- **Layer loss:** the payout as a fraction of notional, $\min(\max(\text{drawdown} - \text{attachment}, 0), \text{max payout})$.
- **Loss ratio:** payouts divided by the premium credited to the pool.

## Final knobs

| Knob | Value | Why |
|---|---|---|
| Window | 28 days | Notebook 05's window sweep: 14 days misses two-period declines on biweekly vaults, 56 days halves the sample for about 1 point of extra tail, and 28 days equals the policy period. |
| Tiers | A, B, C, selected by the holder | One layer cannot suit both a holder hedging routine losses and one hedging a collapse. |
| Attachment | A 10%, B 20%, C 30% | 10% sits above routine volatility: HLP's largest 28-day drawdown is 5.9% and 69 Jump Street's 9.5%. Higher tiers trigger less often but pay more per trigger. |
| Limit | A 25%, B 40%, C 60% | Caps per-policy liability; a loss beyond it is a vault failure that history cannot price. |
| Max payout | A 15%, B 20%, C 30% of notional | Equal to limit minus attachment, so a policy's liability is known when it is written. |
| Premium floor | 3% of notional per year | Most cells have never triggered, so the data prices them at zero. The floor is the minimum charge for unobserved risk. |
| Premium cap | 25% of notional per year | A cell whose premium would exceed the cap is declined. Above it, cover is a prepaid transfer of expected losses that only buyers who expect a loss would take. |
| Load | 2.5x expected loss | One combined loading for survivorship (only surviving vaults are in the sample), estimation error and adverse selection. It is a judgment, not an estimate. |
| Protocol fee | 10% of premium | The remaining 90% is credited to the pool. The fee is applied as a gross-up, so premium = loaded rate / 0.9. |
| NAV index | Modified Dietz, flow-adjusted | Vault account value moves with deposits and withdrawals. The return each period is PnL divided by starting value plus half of net flows, so flows do not appear as gains or losses. |

Premium formula: $\text{rate} = \max\left(13 \cdot \overline{L} \cdot 2.5 / 0.9,\ 3\%\right)$ of notional per year, where $\overline{L}$ is the mean 28-day layer loss and 13 is the number of 28-day periods per year. A cell is declined if the rate exceeds 25%.

## Vault universe

The universe is HLP plus the five publicly depositable vaults that cleared the premium cap in the earlier 27-vault screen (notebooks 02-03). Data comes from the Hyperliquid info API (`vaultDetails`, `allTime` history) and runs to 2026-12-04. TVL means total value locked, the vault's account value on that date.

| Vault | History from | Native sampling | TVL (USD m) |
|---|---|---|---|
| HLP | 2023-05-10 | biweekly | 156.96 |
| PF1 | 2025-06-18 | weekly | 0.44 |
| 69 Jump Street | 2025-01-22 | weekly | 0.19 |
| Elsewhere | 2024-07-10 | biweekly | 0.91 |
| +convexity | 2025-08-27 | weekly | 1.73 |
| Growi HF | 2024-07-10 | biweekly | 8.55 |

The API sets the sampling by vault age. Weekly series show mechanically larger drawdowns than biweekly series for the same underlying risk, so cross-vault comparisons carry that bias. About 31 days of daily data exist (notebook 04), which is too short to price a 28-day layer, so prices use the native-cadence history.

## Results

### Premium table (notebook 06)

Annual premium as % of notional, priced on each vault's full history.

| Vault | Tier A (10-25%) | Tier B (20-40%) | Tier C (30-60%) |
|---|---|---|---|
| HLP | 3.00% | 3.00% | 3.00% |
| PF1 | 3.00% | 3.00% | 3.00% |
| 69 Jump Street | 3.00% | 3.00% | 3.00% |
| Elsewhere | declined | declined | declined |
| +convexity | 3.00% | 3.00% | 3.00% |
| Growi HF | 7.00% | 3.00% | 3.00% |

Every cell is thin: each has fewer than 20 independent triggering windows. Only Growi HF Tier A is priced above the floor. Without the floor, the data alone would price PF1 Tier A at 1.89% and +convexity Tier A at 2.58%.

### Backtest (notebook 07)

Setup:
- A \$10M single pool writes one \$100K policy per eligible vault in each of 40 periods of 28 days, which end between Dec 2023 and 2026-12-04.
- Each premium is set from the history available at the start of its period (an expanding window), so no premium uses future data.
- A vault is eligible after 182 days of history.

| | Tier A | Tier B | Tier C |
|---|---|---|---|
| Written / declined policy-periods | 105 / 22 | 107 / 20 | 107 / 20 |
| Pool premium / payouts | \$25,532 / \$12,825 | \$22,223 / \$20,000 | \$22,223 / \$30,000 |
| Loss ratio | 50% | 90% | 135% |
| Pool return per year | +0.041% | +0.007% | -0.025% |
| Pool max drawdown | 0.080% | 0.194% | 0.294% |

All declines are Elsewhere. Pool returns are small because six \$100K policies use little of \$10M. They describe capacity use more than pricing quality.

## Findings

- **Tier A is the viable MVP product.** It has a 50% loss ratio from four payouts across three vaults, and it is the only tier whose prices respond to observed losses. Caveat: \$9.0K of its \$12.8K in payouts comes from the final period (PF1 and Growi HF), whose last observation is a partial day. Tier A is the layer the contract implements.
- **Tiers B and C are floor-priced catastrophe cover.** Available data cannot price them actuarially: every written B and C policy is priced at exactly the 3% floor, and each tier's entire loss experience is one event. Elsewhere was written at the floor for four periods and then paid the full \$20K (B) and \$30K (C) limits in May 2025. That one event is about 2.8 years (B) and 4.2 years (C) of the whole book's pool premium.
- **Elsewhere is declined at every tier.** Its data-implied premium is 80-97% of notional per year (B 80.3%, C 96.2%, A 97.5%), three to four times the 25% cap. Its losses come from a multi-month collapse (April-July 2025) that exhausts every layer.
- **Deep-attachment cover needs scenario-based pricing.** At 20% and 30% attachments, having observed no tail is not evidence of no tail. Offering B and C honestly needs premiums set from stress scenarios rather than history. That is future work.

## Notebooks

| Notebook | Purpose |
|---|---|
| `01_nav_distribution` | HLP Modified Dietz NAV index and its drawdown distribution. |
| `02_vault_universe` | Deprecated. 27-vault screen of pricing inputs, retained for reference. |
| `03_layer_pricing` | Deprecated. Single-layer pricing and backtest on the broad universe, retained for reference. |
| `04_narrow_universe` | The six-vault universe at daily and native resolution: indices, TVL, volatility. |
| `05_window_sweep` | Drawdown distributions at 7/14/28/56 days; selects the 28-day window. |
| `06_tiered_pricing` | 6 x 3 premium table with thin-data flags, and the Elsewhere decline check. |
| `07_tiered_backtest` | Expanding-window single-pool backtest for each tier. |

Code: `src/vault_returns.py` (returns and drawdowns), `src/fetch_vaults_long.py` and `src/fetch_vaults_daily.py` (data), `src/narrow_universe.py` (vault list).
