# Design

## Context
See proposal.md. Engine and sources live in Core and must stay Linux-testable.

## Goals / Non-Goals
**Goals:** more factors with clear weights; a user-chosen style; steps that explain the split.
**Non-Goals:** live central-bank feeds (no free, current, keyless source was found: World Bank lending rates stop in 2019); trading.

## Decisions
- **Inflation:** World Bank `FP.CPI.TOTL.ZG` for PHL and USA, latest year. z = (PH − US − 1) ÷ 2, clamped ±2; positive favours dollars.
- **Rate gap:** policy rates entered by the user in settings (optional). Real gap = (PH rate − PH inflation) − (US rate − US inflation); z = −gap ÷ 2. A higher real peso yield favours pesos.
- **Season:** mean log change of USD/PHP for the next 30 days starting at the same calendar day, over the last 10 years of ECB rates, divided by the usual 30-day swing.
- **Weights:** trend 0.30, momentum 0.15, news 0.20, inflation 0.10, rate gap 0.10, season 0.15. Tilt = clamp(raw, −1, 1).
- **Styles:** Careful base 10%, range ±20, max 30%, caps 50% pay / 40% cash, floor 1.5 months; Balanced 20%, ±40, 60%, 50% / 40%, 1 month; Aggressive 30%, ±50, 80%, 70% / 60%, 0.5 month.
- **Swings:** ratio = 30-day swing ÷ 1-year median 30-day swing; if > 1.3, the stable amount is multiplied by max(0.6, 1 ÷ ratio).
- **Dollar spending:** non-PHP expense records over the last 90 days ÷ 3, hedged first.
- **Round trip:** 2 × |premium| + 0.4% fees. Horizon: if peso cash covers under 1 month, the cost counts double.

## Risks / Trade-offs
- Annual inflation is slow-moving: low weight.
- Seasonality is weak and can break: low weight, shown with its history.
- Policy rates go stale if the user does not update them: the card shows the date entered.
