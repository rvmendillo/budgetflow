# Proposal

## Why

The user asked for a home-screen widget that is "comprehensive as well not just one element", matching "the landscape view" (story `docs/stories/dashboard-widget.story.md`).

## What Changes

- New "Dashboard" widget (small, medium, large) mirroring the landscape dashboard: tiles, forecast, budgets, next 30 days and the pay split.
- `WidgetPayload` carries an optional `DashboardDigest` built in Core.
- The element widget stays.
- Constitution principles touched: II (Core tests), III (privacy: the digest stays on device; the remote feed and Shortcuts files keep elements only).

## Capabilities

### New Capabilities
- `dashboard-widget`: home-screen dashboard.

### Modified Capabilities

## Impact

Core `DashboardDigest`, `WidgetPayload`; App `publishWidgets`; Widget extension.
