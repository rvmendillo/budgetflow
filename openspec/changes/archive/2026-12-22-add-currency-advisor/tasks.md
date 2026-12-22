# Tasks

## 1. Process

- [x] 1.1 Fill the constitution TODOs (test gate, project principles) and bump to 0.2.0
- [x] 1.2 Write the BMAD story `docs/stories/currency-advisor.story.md`
- [x] 1.3 Write the Spec Kit feature `specs/001-currency-advisor/` (spec, plan, tasks)

## 2. Core

- [x] 2.1 FX and news clients with parsers for Frankfurter, GDELT tone and Google News RSS
- [x] 2.2 Stablecoin inputs: USDT price in PHP, USDC peg, optional Simple Earn rates
- [x] 2.3 `CurrencyAdvisor` signals, tilt, allocation, caps, coin pick, confidence
- [x] 2.4 Glossary entries for every new figure
- [x] 2.5 Money Report section and action from the advice
- [x] 2.6 Tests for every scenario in the spec delta, plus parsers and plain-language checks

## 3. App

- [x] 3.1 FinanceStore fetch with 6-hour cache and a `-fxFixture` launch argument for UI tests
- [x] 3.2 Home card with split bar, coin pick, explainable signals, headlines and disclaimer; Home section toggle
- [x] 3.3 UI test for the Home card

## 4. Docs and gate

- [x] 4.1 CHANGELOG entry and README note
- [x] 4.2 Version 0.32.0 (42)
- [x] 4.3 Core tests, server tests and CI pass; `bmad-code-review` gate written to `docs/qa/gates/currency-advisor.yml`
