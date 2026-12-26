# Proposal

## Why

The user asked for their saved API keys (story `docs/stories/key-export.story.md`). The keys live only in the iPhone Keychain, so the app itself must show them.

## What Changes

- Settings gains "Show saved keys". It always asks for Face ID or the passcode first.
- A sheet lists each saved key masked, with Reveal, Copy (this device only, expires in 60 seconds) and Share all.
- The sheet closes when the app leaves the foreground or locks.
- Constitution principles touched: III (privacy: keys leave the device only when the user shares them after a fresh check).

## Capabilities

### Modified Capabilities
- `app-lock`: viewing saved keys requires a fresh check.
