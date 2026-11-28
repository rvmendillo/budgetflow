# How BudgetFlow forecasts

Everything below runs on the phone (`Core/Sources/BudgetFlowCore/Forecast`) and every number is shown in the app
under **Forecast › How this was calculated**.

## 1. Data

- Records are converted to the reference currency with Wallet's own `ref_currency_amount`.
- Days are local calendar days in the chosen time zone.
- For the selected scope (net worth / everyday money / liquid cash) the daily balance change is
  `income − spending + transfers`, where transfers fully inside the scope cancel out, transfers that leave or enter
  the scope count, and balance adjustments are excluded from training.
- The start balance B₀ is each account's real balance (bank-reported or user-reconciled when available) at the end
  of the last recorded day.

## 2. Decomposition

`yₜ = recurringₜ + residualₜ`

Recurring streams (salary, rent, internet, subscriptions…) are detected from the last ~25 months using only data
available at the forecast origin:

- events are grouped by direction and category (salary filed as either "Income" or "Wage, invoices" is one group);
- monthly streams: day-of-month clusters (±3 days), one occurrence per cycle, hit rate ≥ 75 %, amount dispersion
  (MAD / median) ≤ 35 % for bills and ≤ 60 % for income;
- weekly / bi-weekly streams from interval regularity;
- weekend rule learned from history (paid the Friday before, the Monday after, or unchanged);
- yearly peaks (e.g. 13th-month pay) when the same calendar month is ≥ 1.4× typical in at least two years.

Active streams are scheduled on their exact future dates with their typical (median of recent) amount.

## 3. Models

| # | Model | Family | Formula |
|---|---|---|---|
| M1 | Recurring + weekday profile | structural | r̂(w) = Σλᵢrᵢ / Σλᵢ by weekday, λ = 0.5^(age/90) |
| M2 | Recurring + robust drift | structural | Huber M-estimate of weekly residual sums, k = 1.345σ̂ |
| M3 | Recurring + day-of-month profile | structural | (nₘr̄ₘ + κr̄)/(nₘ + κ), κ = 6 |
| M4 | Recurring + adaptive drift | structural | EWMA of the residual, half-life 30 days |
| M5 | Holt damped trend | direct | ETS(A,Ad,N) on weekly net, (α, β, φ) by grid-searched SSE |
| M6 | Same period last year | direct | 7-day mean around d − 364 |
| M7 | Recent average (benchmark) | direct | mean daily net of the last 90 days |
| M8 | Balance trend | direct | OLS slope of the cumulative balance over 180 days |

## 4. Backtests (rolling origin)

Eight past origins, 30 days apart. At each origin every model is re-fitted **using only data up to that day**
(recurring detection included) and forecasts up to 90 days. Score = mean absolute error of the cumulative net at
7, 14, 30, 60 and 90 days. Skill = 1 − MAE / MAE(M7). A no-look-ahead test (`ForecastEngineTests.testNoLookAhead`)
verifies that adding future records changes nothing computed at an origin.

## 5. Combination and convergence

1. **Prior weights (Bates–Granger):** wₘ ∝ 1 / MSEₘ, with recent folds weighted 0.5^(k/4).
2. **Robust consensus:** start at the weighted median of the models' horizon totals Fₘ; scale
   s = max(1.4826·MAD(F), ½·typical backtest RMSE·√(H/90)); iterate
   `uₘ = (Fₘ − c)/(4.685 s)`, `wₘ ← w₀ₘ(1 − uₘ²)²·[|uₘ| < 1]`, `c = Σwₘ Fₘ` until c and the weights stop changing
   (|Δc| ≤ 10⁻⁹, max |Δw| ≤ 10⁻⁹). Models that disagree with the converged consensus lose their weight.
3. **Bias correction:** b̄ = recency-weighted mean backtest error of the consensus; t = b̄ / (s/√K);
   λ = t² / (1 + t²); the forecast moves by −λ·b̄·h/90. A consistent bias is removed, a noisy one barely moves it.

## 6. Monte Carlo and the range

Residual days are resampled in weekday-aligned 7-day blocks (recent blocks favoured, half-life 180 days), recurring
streams occur with their historical hit rate and amounts, and planned payments, the scenario and interest are added.
Paths are simulated in batches of 500 until the mean and P10/P50/P90 of the end balance all move less than 0.5 % of
the P10–P90 width for three consecutive batches (min 2,000, max 20,000 paths).

The displayed range is `consensus ± κ·(Monte Carlo offsets)`. κ comes from split-conformal calibration on the
backtests: rₖ = |actual − consensus| / half-width, κ = the ⌈(K+1)·0.8⌉-th smallest rₖ, clipped to [0.8, 3].

## 7. Interest with rates that change by day

For each account with a rate schedule: `grossₜ = max(0, Bₜ₋₁)·rate(t)/basis` (with an optional balance cap and a
different rate above it), `netₜ = grossₜ·(1 − withholding tax)`, credited daily or at month end. The account
balance follows its own recent drift. Realized rates are recovered from recorded or synced interest credits as
`credit / previous balance × 365` (grossed up for tax).

## 8. Savings rate, day by day

Savings rate = (income − spending) ÷ income over windows ending on each day (7, 30 and 90 days) plus an
exponentially weighted "momentum" (half-life 30 days). Income is **pay-smoothed**: every income is spread
evenly over the 30 days after it arrives (`accrued(d) = Σₖ₌₀…₂₉ income(d − k)/30`). A plain 30-day window holds
one, two or three paydays depending on the calendar, which makes the rate swing by ±50 points for no reason;
smoothing removes that (tested: semi-monthly pay with steady spending stays within ±4 points, the plain window
swings more than 50). The forecast continues the same 30-day rate into the future with expected pay (recurring
paydays, interest) and expected spending; the Monte Carlo reports P10/P50/P90 of the savings rate over the horizon.

## Validation

- Synthetic ledger (`SyntheticWallet`): the 60-day out-of-sample forecast lands within the tested tolerance and
  inside the calibrated band; the best model beats the naive benchmark.
- Private exports can be checked locally (`Core/Tests/Fixtures/private/`, git-ignored): `PrivateDataTests` compares
  the importer with an independent computation and runs 30/60/90-day hold-outs.

Forecasts are estimates from your own history; one-off events (bonuses, gifts, large purchases) cannot be timed.
