# perp-re pricing: final policy parameters

Source: `notebooks/03_layer_pricing.ipynb` (config cell). Data: Hyperliquid info API `vaultDetails`, 27 vaults, May 2023 - Nov 2026, Modified Dietz NAV on a common 14-day grid (`src/vault_returns.py`).

| Knob | Value | Why |
|---|---|---|
| Attachment | 10% drawdown | At 5%, directional vaults attached in 4-71% of 28-day windows (notebook 02), i.e. on routine volatility rather than tail events. |
| Exhaustion / limit | 25% / 15% of notional per period | Caps per-policy liability; beyond 25% the loss is a vault failure that history cannot price. |
| Window | 28 days | Two observations at the API's biweekly sampling; shorter windows hold a single point. |
| Survivorship load | 1.5x | The sample holds only open vaults (~6,400 of ~9,500 vaults ever created are closed); judgment, not estimated. |
| Risk load | 1.3x | Assumed, not calibrated: compensates underwriting capital for variance in losses estimated from 20-100 observations per vault. |
| Adverse-selection load | 1.5x | Vaults that clear the premium cap are those whose short history understates risk (winner's curse); the previous version's written book ran a 139% loss ratio without it. |
| Protocol fee | 10% of gross premium | Architecture; applied as gross-up, premium = loaded rate / 0.9. |
| Minimum premium | 1% of notional / yr | Without a floor, 26 of 310 policy-periods were written free on vaults with no loss yet observed. |
| Maximum premium (decline) | 25% of notional / yr | Above this, cover is a prepaid transfer of expected losses that only adverse buyers take. |
| Min history | 13 grid observations (~6 months) | Minimum sample before a premium estimate is used. |
| Tranches | 20% junior / 80% senior capital | Architecture. |
| Premium split | 70% junior / 30% senior | At 50/50, junior absorbed every loss (48% of net premium) and earned less than senior. |
| Pool / notional | $10M; $100K per vault ($500K stress) | Base case per spec; stress raises max per-period payout to 75% of junior. |

## Backtest results (expanding-window premiums, Dec 2023 - Nov 2026, 40 periods of 28 days)

| Scenario | Written / declined policy-periods | Loss ratio | Pool ann. return | Junior | Senior | Pool max DD |
|---|---|---|---|---|---|---|
| Base: 20 depositable vaults, $100K | 121 / 189 | 105% | -0.00% | -0.1% | 0.0% | 0.10% |
| Stress: 20 vaults, $500K | 121 / 189 | 105% | -0.01% | -0.4% | 0.1% | 0.49% |
| Concentrated: 8-vault directional cluster, $100K | 36 / 82 | 93% | 0.00% | -0.0% | 0.0% | 0.02% |

Loss ratio = payouts / pool share of premium, written policies only. No junior wipeouts in any scenario.

Policy history (base case): 5-25% layer with no cap, no floor and a 50/50 split gave a 48% loss ratio, but 10 of 20 vaults were priced above their notional. The same layer with a 50% cap gave 139%. The final policy gives 105%.

## Reading the results

- 13 of 20 depositable vaults are declined on full history; the written book is HLP, PF1, 69 Jump Street, +convexity, FC Genesis, Growi HF, Orbit, and intermittently Systemic L/S Grids.
- Only 4 written policy-periods paid. One event (Systemic L/S Grids, period ending 2025-11-30, written at 17.8% of notional) is 75% of all payouts; excluding that vault, the base loss ratio is about 38%. Loss ratios rest on very few events.
- Premium income is $14K over three years on $10M of capital. Under these knobs the insurable universe is small: the vaults with real tail risk are priced out, and the vaults that remain rarely reach a 10% drawdown.
- Limitations: biweekly sampling hides intra-period drawdowns; survivorship and adverse-selection loads are judgments; layer-loss correlations come from short overlaps (66 of 182 cross-type pairs have a value).
