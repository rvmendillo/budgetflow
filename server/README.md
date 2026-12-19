# BudgetFlow companion server

Real bank, card and e-wallet connections need an aggregator account (API keys) that must never ship inside
an iOS app. This small server holds those keys, runs the provider's consent flow, stores provider tokens
encrypted (AES-256-GCM), and hands BudgetFlow normalized accounts, balances and transactions.

Zero dependencies — Node.js 20+.

## Providers

| Provider | Coverage | What you need |
|---|---|---|
| **Brankas Statement** | PH banks (BDO, BPI, Metrobank, UnionBank, PNB, RCBC, LANDBANK) and GCash | Brankas API key (`x-api-key`) |
| **Finverse** | Banks, wallets and cards in PH, HK, SG, ID, MY, VN | Client ID + secret; register `PUBLIC_BASE_URL/v1/callback/finverse` as a redirect URI |
| **Salt Edge** (AIS API v6) | Banks and cards in 50+ countries | App ID + Secret; an RSA private key once your client is Live |
| **Demo** | Fake bank | Nothing — set `DEMO_PROVIDER=1` |

Credentials and OTPs are entered on the provider's own pages (Brankas Tap, Finverse Link, Salt Edge Widget),
never in BudgetFlow or on this server.

## Run

```sh
cp .env.example .env          # fill in BUDGETFLOW_TOKEN, BUDGETFLOW_ENCRYPTION_KEY, PUBLIC_BASE_URL, provider keys
npm start                     # or, from the repo root: docker build -f server/Dockerfile -t budgetflow-server . && docker run -p 8787:8787 -v bf-data:/data --env-file server/.env budgetflow-server
npm test
```

`PUBLIC_BASE_URL` must be reachable from your phone's browser and, for production providers, be HTTPS
(any reverse proxy or tunnel works). In BudgetFlow open **More → Bank & card connections**, enter the
server URL and the token, then **Connect**.

## API (used by the app)

All `/v1` routes except callbacks need `Authorization: Bearer $BUDGETFLOW_TOKEN`.

| Method | Path | Purpose |
|---|---|---|
| GET | `/v1/health` | Version and configured providers |
| GET | `/v1/providers/:id/institutions` | Banks offered by a provider |
| POST | `/v1/links` | `{provider, institutionID?, appRedirect: "budgetflow://bank-callback", fromDate?}` → `{linkID, authURL}` |
| GET/DELETE | `/v1/links/:id` | Status / remove (revokes upstream where the API allows) |
| POST | `/v1/links/:id/sync` | Normalized `{accounts, transactions}` (amounts are signed decimal strings; card debt is negative) |
| POST | `/v1/links/:id/refresh` | New consent/retrieval URL (Brankas statements are one-time retrievals) |
| GET/POST | `/v1/callback/:provider` | Provider redirect target → returns the browser to `budgetflow://bank-callback` |

## Notes

- Brankas Statement retrieves a statement once per consent; use **Reconnect** in the app for newer data.
- Finverse does not document the sign of `amount.value`; BudgetFlow uses `transaction_type` when present and
  otherwise treats negative values as money out. If your institution reports the opposite, set `FINVERSE_FLIP_SIGN=1`.
- Back up `DATA_DIR` together with `BUDGETFLOW_ENCRYPTION_KEY`; without the key the stored tokens cannot be read.

## Widget feed

The app can publish its dashboard here (`PUT /v1/widget`, server token) so widget apps can read it while the iPhone app is closed.
Reading uses a random read-only key in the URL, no token:

- `GET /widget/<key>/dashboard` — everything
- `GET /widget/<key>/elements` — id, title, text
- `GET /widget/<key>/value/<id or title>` — `{title, text, short, value, change, changeText, updated}`
- Add JSON keys to the path to get a plain value: `/widget/<key>/value/Net%20worth/text` → `₱467,307`, `/elements/<title>/points/0/value`, `/dashboard/updated`

`POST /v1/widget/rotate` issues a new key (the old URL stops working); `DELETE /v1/widget` removes the feed.
Anyone with the URL can read those numbers, so serve the server over HTTPS and share the URL only with your widget apps.

## Platform: public API and selling

The same server hosts the commercial platform. See [docs/api.md](../docs/api.md) for the REST API and
[docs/selling.md](../docs/selling.md) for Stripe, licenses and distribution. Highlights:

- `POST /v1/forecast`, `/v1/analytics` and `/v1/crypto/forecast` run the Swift engine (`bfengine`).
- API keys (`bf_live_…`, stored hashed) with scopes, per-plan rate limits and monthly quotas.
- Stripe Checkout and webhooks issue Ed25519-signed licenses that the app verifies offline.
- `/healthz`, `/readyz`, `/docs` and `/v1/openapi.json`.
- SQLite in `DATA_DIR/platform.sqlite` (built into Node ≥ 22.5). Back up `DATA_DIR`.
