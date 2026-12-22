---
id: 1
type: story
title: "The app tells me how to split my next pay between PHP and a stablecoin"
parent: ""
covers: [REQ-01, REQ-02, REQ-03, REQ-04, REQ-05, REQ-06, REQ-07, REQ-08]
okrs: []
invariants: [INV-1, INV-2]
context: [.specify/memory/constitution.md, openspec/changes/add-currency-advisor/design.md, specs/001-currency-advisor/spec.md]
after: []
refined: true
hitl: false
risk: medium
---

# Where to keep your next pay: PHP, USDT or USDC

## Description

A Filipino earner sees, around payday, how much of the next income to keep in pesos and how much to hold in a dollar stablecoin, and which one, with every reason in plain words.

## Requirements

- **REQ-01 — Price trend:** WHEN advice is built, the advisor shall read at least 90 days of official USD/PHP daily rates.
- **REQ-02 — News mood:** WHEN advice is built, the advisor shall compare the last 7 days of peso-news tone with its 90-day average.
- **REQ-03 — Bills first:** The advisor shall keep the next 30 days of bills and usual spending in PHP, net of existing peso cash, before any stablecoin share.
- **REQ-04 — Caps:** The advisor shall cap the stablecoin share at 50% of the income and total stablecoins at 40% of ready cash.
- **REQ-05 — Switch cost:** IF the cost of converting exceeds the expected gain, THEN the advisor shall recommend no dollar tilt.
- **REQ-06 — Coin pick:** The advisor shall pick USDT or USDC by earn rate, peg gap and premium, choosing USDC on a tie.
- **REQ-07 — Missing data:** IF a source fails, THEN the advisor shall still give advice with lower confidence and name the missing source.
- **REQ-08 — Placement:** The app shall show the advice as a Money Report section with an action and as a Home card.

## Invariants & Boundaries

- Binding invariants: `INV-1` (requests carry only public search words and currency codes, never ledger data; the user's own Binance key goes only to Binance, as in crypto sync), `INV-2` (advice is labelled "Guidance only, not financial advice.")
- Must not change: existing Money Report sections, the emergency-fund rule that counts stablecoins, the crypto forecast.

## Verification

| Case / ID | Input / Condition | Expected Observable Output | Check Method |
| --- | --- | --- | --- |
| REQ-01/02 | Weakening peso, negative news | Stablecoin share above 20% of the remainder, confidence medium or high | `CurrencyAdvisorTests` |
| REQ-01/02 | Strengthening peso, positive news | Stablecoin share 0–10% | `CurrencyAdvisorTests` |
| REQ-03 | Bills equal to the income and no spare peso cash | Everything stays in PHP | `CurrencyAdvisorTests` |
| REQ-04 | Very bearish peso, large stablecoin holdings | Caps hold | `CurrencyAdvisorTests` |
| REQ-05 | 5% premium | Tilt is zero | `CurrencyAdvisorTests` |
| REQ-06 | Equal data / higher USDT APY | USDC / USDT | `CurrencyAdvisorTests` |
| REQ-07 | No news | Advice with a lower confidence and a note | `CurrencyAdvisorTests` |
| REQ-08 | Sample data with `-fxFixture` | Home shows `currencyAdvice`; Report has the section | UI test, `MoneyReportTests` |

Verify: Launch the app with sample data, open Home after payday and read the split, then tap a signal to see its explanation.

## References

- constitution — .specify/memory/constitution.md, principles II, III, V
- change — openspec/changes/add-currency-advisor/
- feature — specs/001-currency-advisor/

## Dev Agent Record

- Engine `Core/Sources/BudgetFlowCore/Analytics/CurrencyAdvisor.swift`; sources `Bank/FXNews.swift` (Frankfurter `api.frankfurter.dev/v1`, GDELT timeline tone, Google News RSS, CoinGecko USDT/PHP, Binance USDCUSDT, optional Simple Earn with the saved key).
- App: `FinanceStore` caches inputs 6 h (`fx.inputs.v1`) and rebuilds advice when the report or data change; `CurrencyAdviceCard` on Home (toggle in Customize Home); Report section "Where to keep your money".
- Decision: the card shows whenever advice exists, not only around payday, so it is always findable.
- Decision: a high switching cost means no stablecoin buy at all (share 0), not only no tilt.
- Review fixes (bmad-code-review quick): 90-day gate, news baseline excludes the recent week, cost block, coin reason text, earn-rate failures named, refresh failure note, disclaimer in the report, PHP-only guard, advice cached in the store, UI check for the report section.
- Tests: `CurrencyAdvisorTests` (13); full Core suite 146 passed, 3 skipped.

## QA Results

See `docs/qa/gates/currency-advisor.yml`.
