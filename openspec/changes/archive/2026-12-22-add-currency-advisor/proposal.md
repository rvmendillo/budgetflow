# Proposal

## Why

The user earns in pesos and already keeps USDT/USDC on Binance as part of the emergency fund. They asked for a recommendation on whether to keep income in PHP, USDT or USDC based on the peso's price against the dollar and the news (BMAD story `docs/stories/currency-advisor.story.md`).

## What Changes

- Fetch the official USD/PHP daily rate history, peso-news tone and headlines, and stablecoin data (USDT price in PHP, USDC peg, optional earn rates with the user's own Binance key).
- Turn the signals into a plain-language split of the next income between PHP and a stablecoin, with a USDT-or-USDC pick, after bills and an emergency floor are covered in PHP.
- Show it as a new Money Report section with an action and as a Home card around payday. Every figure is explainable.
- Constitution principles touched: II (tests gate every change), III (privacy: requests carry no user data), V (guidance is labelled and explained). The constitution is amended to 0.2.0 to fill its TODOs.

## Capabilities

### New Capabilities
- `currency-advice`: deciding how much of the next income to hold in PHP versus a dollar stablecoin, and which stablecoin, from price, news and cost signals.

### Modified Capabilities

## Impact

- Core: new FX/news clients and an advisor engine; Money Report gains an optional input.
- App: FinanceStore fetches and caches advice for 6 hours; new Home card and Home section toggle.
- Network: api.frankfurter.dev/v1, api.gdeltproject.org, news.google.com, api.coingecko.com, api.binance.com. No new dependencies.
