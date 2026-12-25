# Design

## Context
`AppLock` and `Keychain.ensureUnlocked` each created their own `LAContext`.

## Goals / Non-Goals
**Goals:** one prompt. **Non-Goals:** changing lock delays or storage modes.

## Decisions
- `Keychain.authenticate(reason:)` keeps one in-flight task; callers await it.
- `Keychain.appLockHolds` mirrors `AppLock.isLocked`; `ensureUnlocked` returns false instead of prompting while it is set.
- `AppLock.onUnlocked` reruns the launch syncs.

## Risks / Trade-offs
- Syncs skipped while locked run only after unlock: intended.
