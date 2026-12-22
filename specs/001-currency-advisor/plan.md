# Implementation Plan: Currency advisor

**Spec**: `spec.md` · **Change**: `openspec/changes/add-currency-advisor/`

## Technical Context
Swift 6 Core package (Linux-testable) + SwiftUI app (iOS 17). No new dependencies. Network: Frankfurter, GDELT, Google News RSS, CoinGecko, Binance.

## Constitution Check
- I Spec before code: story + OpenSpec change + this feature. PASS
- II Tests gate: new `CurrencyAdvisorTests`; full Core and server suites; CI. PASS
- III Privacy: only query words and currency codes leave the device; Binance key stays in the Keychain. PASS
- IV Review: `bmad-code-review`. PASS
- V Project: Core stays platform-neutral; guidance labelled and explained. PASS

## Structure
- `Core/Sources/BudgetFlowCore/Bank/FXNews.swift`: clients and parsers.
- `Core/Sources/BudgetFlowCore/Analytics/CurrencyAdvisor.swift`: engine.
- `Core/Sources/BudgetFlowCore/Analytics/MoneyReport.swift`, `NumberGlossary.swift`: integration.
- `App/Sources/Store/FinanceStore.swift`, `App/Sources/Views/CurrencyAdviceCard.swift`, `Views/HomeView.swift`.

Design decisions: see `openspec/changes/add-currency-advisor/design.md`.
