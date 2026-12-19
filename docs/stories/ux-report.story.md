# Story: Professional UI and plain-language Money Report (0.31.0)

## Status
Done

## Story
As a BudgetFlow user without a finance background, I want a clean, professional app and a monthly
report that tells me, in plain words, what my money did, why, and what to do next, so that I can act
without having to read charts.

## Acceptance criteria
1. The app uses bundled Montserrat (SIL OFL 1.1): Light for large text and body, Medium for headlines,
   Regular for small text. All sizes scale with Dynamic Type. Navigation bars, segmented controls and
   tab labels use it too.
2. Surfaces are clean: near-white canvas and white cards in light mode, deep ink in dark mode, 1 pt
   hairline borders and a soft shadow. Navy and teal stay as accents. The home hero is a white card
   with a large light number and a thin teal rule instead of a loud gradient.
3. Insights opens on a new **Report** segment with a period menu (this month, last month, last 3
   months), a one-sentence verdict, three headline figures, up to five ranked actions with peso
   amounts, and collapsible sections.
4. The report draws every conclusion the data supports across nine areas: big picture, income,
   spending, bills and subscriptions, safety net, debt, goals and budgets, the future, and data
   quality. Every finding states its evidence ("Why we say this") and how sure we are.
5. Every figure in the report, the home hero and the health score can be tapped to open a sheet that
   explains what it means, how it was worked out with the user's own numbers, what is good, and
   where the user stands.
6. A quiet ledger produces no warnings. Text uses short sentences and no jargon.
7. Home shows a report teaser that opens the report. The report can be shared as text.

## Tasks
- [x] Fonts: static Light/Regular/Medium/SemiBold instances from the variable Google Fonts TTF, OFL
      licence, `UIAppFonts` in the app and widget.
- [x] `Shared/Typography.swift` (`BFFont`) and a sweep of all `.font(.textStyle)` calls.
- [x] Theme: `canvas`, `surface`, `hairline`; restyled `BFCard`; new `StatTile`, `DeltaChip`; quieter hero.
- [x] Core `NumberGlossary` + `ExplainedNumber` + `PlainFormat`.
- [x] Core `MoneyReportEngine` with the nine rule sections and ranked actions.
- [x] `MoneyReportView`, `ExplainSheet`, `.explainable(_:)`, `ReportTeaser`, `FinanceStore.moneyReport`.
- [x] Tests: `MoneyReportTests` (9) and the UI test for Report and the explain sheet.

## Dev Agent Record
- Rules only fire on evidence: payday spike needs at least 3 paydays and +30% per-day spending in the
  3 days after; creep needs 3 rising complete months and +10%; small buys need a count threshold and
  at least 8% of spending; price rises need 3 payments and +5% and at least 20.
- Actions are ranked by monthly impact times confidence (1, 0.7, 0.4) and capped at five.
- The forecast is passed in as a small `ForecastBrief` so the engine stays independent of the
  forecast types and is easy to test.
- Readability is tested: average words per sentence in `plain` text ≤ 20, no sentence over 30 words,
  and a banned-jargon list.
- Files: `Core/.../Analytics/MoneyReport.swift`, `Analytics/NumberGlossary.swift`,
  `App/Sources/Views/MoneyReportView.swift`, `Views/ExplainSheet.swift`, `Shared/Typography.swift`,
  `App/Sources/Brand/Theme.swift`, `Views/HomeView.swift`, `Views/InsightsView.swift`,
  `Store/FinanceStore.swift`, `BudgetFlowApp.swift`, `App/Resources/Fonts/*`.

## QA Results
See `docs/qa/gates/ux-report.yml`.
