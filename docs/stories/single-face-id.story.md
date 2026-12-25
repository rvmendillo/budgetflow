---
id: 3
type: story
title: "Face ID asks once"
parent: ""
covers: [REQ-01, REQ-02]
okrs: []
invariants: [INV-3]
context: [openspec/changes/fix-double-face-id/design.md]
after: [2]
refined: true
hitl: false
risk: low
---

# Face ID asks once

## Description

Opening BudgetFlow asks for Face ID once, and that check also unlocks saved keys.

## Requirements

- **REQ-01 — One prompt:** WHEN the app opens locked, the app shall show one Face ID or passcode prompt.
- **REQ-02 — Shared check:** WHEN several features need saved keys at once, they shall share one prompt.

## Invariants & Boundaries

- `INV-3`: saved keys are never readable before a successful check (or the app password, for synced keys).

## Verification

| Case / ID | Input / Condition | Expected Observable Output | Check Method |
| --- | --- | --- | --- |
| REQ-01 | Cold launch, lock on, Wallet linked | One prompt, then sync | Manual on device |
| REQ-02 | Lock off, Face ID key mode, launch | One prompt | Manual on device |

## Dev Agent Record

- Built: `Keychain.authenticate` single-flight, `appLockHolds`, `AppLock.onUnlocked`, single launch trigger.

## QA Results

See `docs/qa/gates/single-face-id.yml`.
