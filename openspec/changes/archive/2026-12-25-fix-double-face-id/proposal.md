# Proposal

## Why

The user reported "face id asks twice" (story `docs/stories/single-face-id.story.md`). Launch syncs asked for Face ID on their own while the app lock prompt was showing.

## What Changes

- One shared Face ID / passcode check: concurrent callers join it instead of starting another.
- While the lock screen is up, key reads never prompt by themselves; syncs run after unlock.
- Launch triggers the lock check from one place.
- Constitution principles touched: III (privacy: keys stay locked until one successful check).

## Capabilities

### New Capabilities
- `app-lock`: one check per unlock.

### Modified Capabilities

## Impact

App only: `Keychain`, `AppLock`, `BudgetFlowApp`. No Core or network change.
