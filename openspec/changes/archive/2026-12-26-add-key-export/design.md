# Design

- `Keychain.revealAll(reason:)` runs its own `LAContext` check every time, even if keys are already unlocked, then reads each exportable account with that context.
- `SavedKeysSection` (Settings) and `SavedKeysView` (sheet). Values live only in view state and are dropped on close.
- Copy uses `UIPasteboard` with `localOnly` and a 60-second expiry. Share uses `ShareLink` with a warning footer.
- No logging, no network, no widget or API exposure.
