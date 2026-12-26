---
id: 4
type: story
title: "A home-screen widget with the whole dashboard"
parent: ""
covers: [REQ-01, REQ-02, REQ-03]
okrs: []
invariants: [INV-1]
context: [openspec/changes/add-dashboard-widget/design.md]
after: [3]
refined: true
hitl: false
risk: low
---

# Dashboard widget

## Description

The user can put the landscape dashboard on the Home Screen instead of one element.

## Requirements

- **REQ-01 — Medium:** The medium widget shall show net worth with liquid cash, health, last 30 days and savings rate.
- **REQ-02 — Large:** The large widget shall also show the forecast, budgets, the next 30 days and the pay split.
- **REQ-03 — Same numbers:** The widget shall use the same figures as the landscape dashboard.

## Invariants & Boundaries

- `INV-1`: the digest stays on the device; remote feed and integration files are unchanged.

## Verification

| Case / ID | Input / Condition | Expected Observable Output | Check Method |
| --- | --- | --- | --- |
| REQ-03 | Sample ledger | Digest equals report values; lists capped | `DashboardDigestTests` |
| REQ-01/02 | Add Medium and Large | Tiles, forecast, budgets, next items | Manual on device |
| INV-1 | Publish | Remote feed has no dashboard | Code review |

## Dev Agent Record

- Built: `DashboardDigest`, optional `WidgetPayload.dashboard`, `BudgetFlowDashboardWidget` (small, medium, large), republish after forecast and advice.
- Tests: `DashboardDigestTests` (4).

## QA Results

See `docs/qa/gates/dashboard-widget.yml`.
