# Design

## Context
Widgets read `WidgetPayload` from the App Group or shared keychain.

## Goals / Non-Goals
**Goals:** one glance at the landscape dashboard. **Non-Goals:** interactive widgets, iPad extra-large (app is iPhone-only).

## Decisions
- `DashboardDigest` in Core: forecast sampled to 40 points (a third history), lists capped (4 categories, 6 months, 5 upcoming, 4 budgets, 3 insights).
- Optional field on `WidgetPayload` so old payloads decode.
- Republish after report, forecast and advice changes.

## Risks / Trade-offs
- Keychain item size grows by a few KB: well within limits.
