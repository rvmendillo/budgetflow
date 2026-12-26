---
id: 4
type: story
title: "View and export saved API keys"
parent: ""
covers: [REQ-01, REQ-02, REQ-03, REQ-04]
okrs: []
invariants: [INV-3]
context: [openspec/changes/add-key-export/design.md]
after: [3]
refined: true
hitl: false
risk: medium
---

# View and export saved API keys

## Description

The user can see, copy and share the API keys saved in BudgetFlow, after Face ID or the passcode.

## Requirements

- **REQ-01 — Fresh check:** WHEN the user asks to see saved keys, the app shall ask for Face ID or the passcode, even if keys are already unlocked.
- **REQ-02 — Short exposure:** WHEN the app goes to the background or locks, the key sheet shall close; while inactive, values shall be blurred.
- **REQ-03 — Copy:** WHEN the user copies a key, the copy shall stay on this device and expire after 60 seconds.
- **REQ-04 — Share:** WHEN the user shares all keys, the app shall first warn and require confirmation. Sharing is the user's choice and can send keys off the device.

## Invariants & Boundaries

- `INV-3`: saved keys are never readable before a successful check.
- Keys are never logged, sent over the network by BudgetFlow itself (only by the user through Share), or added to widgets or the local API.

## Verification

| Case / ID | Input / Condition | Expected Observable Output | Check Method |
| --- | --- | --- | --- |
| REQ-01 | Tap "Show saved keys" | Face ID prompt, then masked list | Manual on device |
| REQ-02 | Open sheet, go Home | Sheet closed on return | Manual on device |
| REQ-03 | Copy, wait 60 s, paste | Nothing pasted | Manual on device |
| REQ-04 | Share all | Warning, then share button | Manual on device |

## Dev Agent Record

- Built: `Keychain.revealAll`, `SavedKeysSection`, `SavedKeysView`, Settings row.
