# Design

## Context

Core already has `BinanceClient` (prices, `usdtRate(fiat:)` via CoinGecko, signed calls with the user's read-only key), `MoneyReportEngine`, and `ExplainedNumber`/`NumberGlossary`. Core must build and test on Linux (constitution V), so parsers avoid `XMLParser` and tests use inline fixtures.

## Goals / Non-Goals

**Goals:** a deterministic, testable advisor; independent sources that fail on their own; a 6-hour cache.

**Non-Goals:** placing trades, P2P order books, forecasting the exchange rate itself, other currencies than PHP.

## Decisions

- **USD/PHP source: Frankfurter (ECB).** Free, keyless, daily history. Alternative: exchangerate.host (now needs a key); Binance (no PHP market).
- **News: GDELT timeline tone + Google News RSS.** GDELT gives a numeric daily tone that can be z-scored; RSS gives readable headlines. Alternative: a word-list sentiment score (less accurate).
- **Signal model.** z-scores: trend = 90-day log slope ÷ its daily volatility; momentum = 30-day change ÷ 30-day volatility; news = (mean tone 7d − mean 90d) ÷ sd 90d, sign flipped so worse news favours dollars. Tilt = clamp(0.4·trend + 0.2·momentum + 0.3·news, −1, 1) / scale. Expected 3-month gain = max(0, 90-day drift) × tilt; if switch cost ≥ gain, tilt = min(tilt, 0).
- **Allocation.** Income = median recurring income stream, else average monthly income. PHP-first covers 30 days of bills plus usual spending, then tops the PHP emergency floor (at least half of 3 months of spending must be in PHP). Stable share of the rest = clamp(0.2 + 0.3·tilt, 0, 0.5), then capped so stablecoins ≤ 40% of ready cash.
- **Coin pick.** score = APY − 100·|peg − 1| − premium; USDC wins ties (monthly reserve attestations); note that USDT moves more easily on Binance P2P.
- **Confidence.** high when ≥ 3 sources and trend and news agree in sign; low when price history is missing; medium otherwise.

## Risks / Trade-offs

- News tone is noisy → small weight, smoothed over 7 days, and shown with confidence.
- Sources may rate-limit → each is optional, cached 6 h.
- Advice could be read as investment advice → fixed disclaimer, caps, and bills-first rule.
