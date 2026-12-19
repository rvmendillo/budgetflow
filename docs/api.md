# BudgetFlow API

A REST API over the BudgetFlow engine: 13 forecasting models (statistical and machine learning) backtested on your
data and converged by a robust consensus, plus cash-flow analytics and a crypto portfolio forecast.

- **Base URL:** your server, e.g. `https://api.example.com`
- **Spec:** `GET /v1/openapi.json` (OpenAPI 3.1). **Browsable docs:** `GET /docs`.
- **Auth:** `Authorization: Bearer bf_live_<id>_<secret>`. Create keys in the app (More › Developer API) or with
  `POST /v1/keys` using a license token. The server's admin token works as the owner's unlimited key.
- **Errors:** `{"error": {"code": "…", "message": "…", "request_id": "req_…"}}`. Include `request_id` in support requests.
- **Retries:** send `Idempotency-Key: <unique>` on POSTs. A repeat within 24 h returns the stored response
  with `Idempotent-Replayed: true` and doesn't use quota.
- **Limits:** per-key requests per minute and monthly calls depend on the plan. `429` responses carry `Retry-After`.
  `X-Usage-Month` reports calls used this month. Bodies are capped at 1 MB (about 100 000 transactions).

## Forecast

```bash
curl -s https://api.example.com/v1/forecast \
  -H "Authorization: Bearer $BF_KEY" -H "Content-Type: application/json" -H "Idempotency-Key: $(uuidgen)" \
  -d '{
        "currency": "PHP", "time_zone": "Asia/Manila",
        "accounts": [{"id": "main", "kind": "bank", "balance": 50000}],
        "transactions": [
          {"date": "2025-03-15", "amount": 25000, "category": "Salary"},
          {"date": "2025-03-16", "amount": -820.5, "category": "Food", "payee": "Grocer"}
        ],
        "horizon_days": 90, "scope": "net_worth"
      }'
```

| Field | Notes |
|---|---|
| `transactions[].amount` | Signed: + inflow, − outflow. |
| `transactions[].account` | Defaults to `main`. Unknown ids create bank accounts. |
| `transactions[].transfer` | `true` for moves between your accounts (they cancel within scope). |
| `accounts[].balance` | Today's balance. Sets the opening balance so the history ends at it. |
| `scope` | `net_worth`, `everyday` (no investments/crypto) or `liquid`. |
| `horizon_days` | 7–730. Forecasts need roughly 4+ months of history to be reliable. |

The response has `points` (daily `expected`, `low`, `high`), `end` (with `probability_below_zero`), every model's
`weight` and `backtest_mae`, the `consensus` (converged, iterations, agreement) and `warnings`.

## Analytics

`POST /v1/analytics` takes the same ledger. It returns net worth, liquid money, debt, the last 30 days (income,
expense, savings rate, spending change), runway, monthly totals, top categories and detected recurring income and bills.

## Crypto forecast

`POST /v1/crypto/forecast` with `holdings` (`asset`, `quantity`), `closes` (daily USDT closes per asset, oldest
first; you fetch them, e.g. from Binance klines), `usdt_rate` (your currency per USDT), `horizon_days` and
`trend` (`none` or `historical`). The response has p10/p50/p90 per day, per-coin risk stats and the chance of a loss.

## Extending BudgetFlow

The API is the extension surface: build importers, dashboards, alerts or other apps on top of it. Versioning: the
`/v1` contract only gains fields. Breaking changes will ship under `/v2`, and `/v1` will keep working.
