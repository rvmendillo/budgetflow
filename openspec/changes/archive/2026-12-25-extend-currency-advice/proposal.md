# Proposal

## Why

The user asked "why when peso weaker you still allocate more to peso?" and "do you consider other factors?" (BMAD story `docs/stories/currency-advisor-factors.story.md`). The 0.32 advice caps the dollar share at 50% of the leftover and uses only price, news and switching cost.

## What Changes

- Add factors: inflation gap (World Bank), real interest-rate gap (policy rates the user enters), seasonality of USD/PHP by calendar month (10 years of ECB rates), swings, the user's own dollar spending (hedged first), horizon and an estimated round-trip cost.
- Add a risk style (Careful, Balanced, Aggressive) that sets the base share, lean range, maximum share, caps and the peso safety floor. Balanced now allows up to 60% of the leftover; Aggressive up to 80%.
- Show the allocation steps and a "What we looked at" list with each factor's direction and weight.
- Constitution principles touched: II (tests), III (privacy: only country codes and indicator ids are sent), V (guidance labelled and explained).

## Capabilities

### New Capabilities

### Modified Capabilities
- `currency-advice`: more factors, a user risk style, and visible allocation steps.

## Impact

- Core: `CurrencyAdvisor`, `FXNewsClient` (World Bank, longer ECB history), `LedgerSettings` (risk style, policy rates).
- App: Home card steps and factors, settings for the style and rates. Cache key moves to v2.
- Network: adds api.worldbank.org.
