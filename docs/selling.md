# Selling BudgetFlow

What's built in:

- **Plans:** Pro (monthly/yearly) unlocks the in-app Pro features. API Starter and API Scale add hosted API keys.
- **Checkout:** Stripe Checkout, opened from the app's paywall in Safari.
- **Licenses:** Ed25519-signed tokens. The app verifies them offline and refreshes them automatically.
- **API:** keys, quotas and docs on the same server.

## Before you sell: read this

1. **Signing and distribution.** Paying customers must get builds signed with *your own* Apple Developer account.
   Don't distribute to customers with a certificate that belongs to someone else (for example a shared Feather
   certificate). Apple can revoke it at any time, all installs stop launching, and it breaks Apple's terms.
   Legitimate routes:
   - TestFlight or App Store. In-app purchases inside an App Store build must use Apple's StoreKit, not Stripe.
   - Ad-hoc builds to registered devices (up to 100 per device type a year).
   - An EU alternative app marketplace.
   - An enterprise program, only for your own organization's staff.
2. **Third-party services.** Wallet by BudgetBakers and Binance features use each customer's own keys. Check
   BudgetBakers' API terms before selling, and don't use their names or logos in marketing. Market BudgetFlow as an
   independent app.
3. **Money and data.** You'll be processing payments and financial data. You need:
   - a privacy policy and terms of service;
   - a support channel;
   - a process for tax/VAT (Stripe Tax can help).

   Forecasts are estimates, not financial advice. Say so in your terms.

## Set up (test mode first)

1. **Server:** deploy `server/` with Docker from the repo root: `docker build -f server/Dockerfile .`.
   - Put it behind HTTPS.
   - Set `PUBLIC_BASE_URL`, `BUDGETFLOW_TOKEN`, `BUDGETFLOW_ENCRYPTION_KEY` and `OWNER_EMAIL`.
2. **License key:** run `cd server && npm run license:keygen`.
   - Put `LICENSE_SIGNING_KEY` and `LICENSE_KEY_ID` in the server's secret store. **Never commit them.**
   - Keep the printed public key for the app build.
3. **Stripe:**
   - Create products with recurring prices and set `STRIPE_PRICE_*`.
   - Set `STRIPE_SECRET_KEY`.
   - Add a webhook endpoint `https://<your server>/v1/billing/webhook` for these events:
     - `checkout.session.completed`
     - `invoice.paid`
     - `customer.subscription.updated`
     - `customer.subscription.deleted`
   - Set `STRIPE_WEBHOOK_SECRET`.
   - Turn on the customer portal.
4. **App build:** set build settings `BF_LICENSE_PUBLIC_KEY` (the public key), `BF_LICENSE_KEY_ID` and
   `BF_STORE_URL` (your server). In CI, pass them to `xcodebuild` from repository secrets.
   - With no public key the build is a personal build and everything is unlocked. The public repository builds this way.
5. **Test the full flow:**
   - In the app, More › Account & license › See plans → pay with a Stripe test card.
   - Tap "Open BudgetFlow to activate". Pro features unlock.
   - Create an API key in More › Developer API and call `/v1/forecast`.
   - Cancel the subscription in the portal. Access ends 7 days after the period end.

## How licensing works

- **Token:** `base64url(payload).base64url(signature)`. The payload has `sub`, `email`, `plan`, `ent`
  (entitlements: `pro`, `api`, `owner`), `iat`, `exp` and `kid`.
- **Validity:** a token is valid for at most 35 days and never more than 3 days past the paid period. The app
  refreshes it when under 10 days remain and keeps features on for a 7-day grace period after `exp`.
- **Free tier:** import, records, insights, budgets and goals, the statistical forecast, bank connections.
- **Pro:** machine-learning forecast models, crypto forecast, widgets and automations, the local API, Wallet live sync.
- **Key rotation:** add a new `LICENSE_KEY_ID`, ship an app build that knows both public keys, then switch the
  server to the new key.
