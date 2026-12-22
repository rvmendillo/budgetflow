# BudgetFlow

*Money, in motion.* An iOS budgeting app that imports your **Wallet by BudgetBakers** export, analyses your cash
flow day by day and forecasts where your money is heading — with every calculation shown.

## Features

- **Import that just works** — pick a CSV (iCloud Drive, Google Drive, Downloads…), share it to BudgetFlow from
  Files/Mail/Wallet, AirDrop it, or drop it into *Files › On My iPhone › BudgetFlow › Drop CSV here*. BudgetFlow
  first saves a private **local copy** (also visible under *Imported copies*), then previews and merges it.
  Re-importing is idempotent; newer exports add new records, apply edits and remove records deleted in Wallet.
  Handles Wallet web (`;`) and mobile (`,`) exports, generic bank CSVs (debit/credit columns), UTF-8/16 and
  Windows-1252, quoted fields, and flags suspicious exchange rates.
- **Analysis** — monthly cash flow, spending by category (Wallet's category tree), a **daily savings-rate series**
  (rolling 7/30/90-day + momentum), detected recurring income and bills (with weekend rules and yearly peaks such as
  13th-month pay), unusual expenses, weekday rhythm, runway and income stability.
- **Forecasting** — eight models, rolling-origin backtests, Bates–Granger weights, an iterated robust consensus
  that converges, shrunk bias correction, a Monte Carlo run until its statistics converge, and conformally
  calibrated ranges. Scenarios (spend less/more, extra monthly cash), planned payments, goals with ETAs and a
  savings-rate projection. See [docs/FORECASTING.md](docs/FORECASTING.md).
- **Interest with daily-changing rates** — per-account rate schedules (promos, boosts, caps, rate cuts),
  withholding tax, daily or monthly crediting; realized rates recovered from credited interest.
- **Real bank, card and e-wallet connections** through your own [companion server](server/README.md)
  (Brankas Statement, Finverse, Salt Edge, or a demo bank). Live balances become reconciliations, so forecasts
  start from real numbers; synced records are de-duplicated against your CSV records.
- **Budgets, goals, planned payments**, manual records, JSON backup/restore. Data stays on the device.

## Install the IPA

Each CI run builds an unsigned `BudgetFlow.ipa` (artifact *BudgetFlow-ipa*). Install it with your usual sideloading
tool (AltStore, SideStore, Sideloadly, …), which signs it with your Apple ID. Bundle id: `com.example.BudgetFlow`.

## Import your Wallet data

1. Wallet web app → **Records** → filter (optional) → **Export** → CSV (or export from the Wallet app).
2. On the iPhone: BudgetFlow → **Import Wallet CSV** (or share the file to BudgetFlow).
3. Review the preview → **Import**.
4. In **More › Accounts & balances**, set each account's current balance once — Wallet exports don't include
   starting balances. Connected banks do this automatically.

## Develop

```sh
swift test --package-path Core            # 70+ core tests (Linux or macOS)
(cd server && npm test)                   # companion server tests
brew install xcodegen && xcodegen generate
open BudgetFlow.xcodeproj                 # iOS 17+, Xcode 16+
```

`.github/workflows/ios.yml` runs the core and server tests, the simulator UI test (imports sample data and visits
every screen, saving screenshots) and builds the unsigned IPA.

To test against your own export without committing it, put it at `Core/Tests/Fixtures/private/wallet_records.csv`
(git-ignored) with an `expected.json` from `scripts/expected_from_csv.py`.

## Notes

BudgetFlow is an independent app, not affiliated with BudgetBakers or any bank. It reads Wallet's documented CSV
export format; it contains no BudgetBakers code or assets. Forecasts are estimates, not financial advice.

## Where to keep your next pay

BudgetFlow suggests how much of your next pay to keep in pesos and how much to hold in USDT or USDC. It uses the official USD/PHP rate (ECB via Frankfurter), the tone of peso news (GDELT), headlines (Google News) and stablecoin prices. Only currency codes and public search words are sent. Guidance only, not financial advice.
