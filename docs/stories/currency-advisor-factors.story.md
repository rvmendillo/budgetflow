---
id: 2
type: story
title: "The pay split weighs more factors and follows my risk style"
parent: ""
covers: [REQ-01, REQ-02, REQ-03, REQ-04, REQ-05, REQ-06, REQ-07]
okrs: []
invariants: [INV-1, INV-2]
context: [docs/stories/currency-advisor.story.md, openspec/specs/currency-advice/spec.md, openspec/changes/extend-currency-advice/design.md]
after: [1]
refined: true
hitl: false
risk: medium
---

# More factors and a risk style for the pay split

## Description

When the peso weakens, a user who wants it can move most of the money left after bills into a stablecoin, and sees every factor and step behind the split.

## Requirements

- **REQ-01 — Style:** The advisor shall apply the user's style (Careful, Balanced or Aggressive) to the share, caps and peso floor.
- **REQ-02 — Aggressive lean:** WHEN the peso weakens with bad news under Aggressive, the advisor shall put at least 50% of the leftover into a stablecoin.
- **REQ-03 — Inflation and rates:** The advisor shall raise the dollar share when Philippine inflation exceeds US inflation or the real peso yield is lower.
- **REQ-04 — Season:** The advisor shall lower the dollar share when past years show the peso usually firms in the coming month.
- **REQ-05 — Swings:** WHEN swings are unusually high, the advisor shall shrink the dollar amount without changing its direction.
- **REQ-06 — Dollar spending:** The advisor shall put the user's monthly dollar spending into a stablecoin first, within the caps.
- **REQ-07 — Steps:** The app shall show the split steps and each factor's direction and weight; the steps shall add up to the pay.

## Invariants & Boundaries

- Binding invariants: `INV-1` (only country codes, indicator ids, currency codes and public search words leave the device; the user's Binance key goes only to Binance), `INV-2` (labelled as guidance).
- Must not change: bills first in pesos; no buy when the cost beats the gain.

## Verification

| Case / ID | Input / Condition | Expected Observable Output | Check Method |
| --- | --- | --- | --- |
| REQ-01/02 | Weak peso, bad news, Aggressive vs Careful | ≥ 50% vs ≤ 30% of leftover | `CurrencyAdvisorTests` |
| REQ-03 | PH inflation 6% vs US 2% | Higher share than equal inflation | `CurrencyAdvisorTests` |
| REQ-04 | Seasonal history firm vs weak | Lower vs higher share | `CurrencyAdvisorTests` |
| REQ-05 | Swings 3× normal | Smaller amount, same direction | `CurrencyAdvisorTests` |
| REQ-06 | ₱3,000/month USD spending | ≥ ₱3,000 to stablecoin | `CurrencyAdvisorTests` |
| REQ-07 | Any advice | Steps add up to the pay | `CurrencyAdvisorTests`, UI test |

Verify: set the style to Aggressive in More > Crypto and read the Home card steps.

## Dev Agent Record

- Built: `CurrencyRiskStyle`, factors (inflation, real rate gap, season, swings, dollar spending, horizon, round trip), allocation steps; World Bank and 10-year ECB history in `FXNewsClient`; style and policy rates in More > Crypto; card shows steps and "What we looked at".
- Tests: 8 new `CurrencyAdvisorTests` cases (21 in the file).
- Review: `docs/qa/gates/currency-advisor-factors.yml`.

## QA Results

See `docs/qa/gates/currency-advisor-factors.yml`.
