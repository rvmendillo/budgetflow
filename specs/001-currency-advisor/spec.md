# Feature Specification: Currency advisor (PHP / USDT / USDC)

**Feature Branch**: `claude/spec-driven-setup` · **Created**: 2026-12-22 · **Status**: Ready
**Input**: "add recommendation whether to put income on php or usdt or usdc based on the price of php against usd news"

## User Scenarios & Testing

### User Story 1 - Split my next pay (Priority: P1)
Around payday I open Home and see how much to keep in pesos and how much to move to a stablecoin, and which one.
**Independent Test**: sample data plus fixture market data shows the Home card with amounts that add up to the income.
**Acceptance Scenarios**:
1. **Given** a weakening peso and negative news, **When** I open Home after payday, **Then** a stablecoin share above 20% of what is left after bills is shown.
2. **Given** bills that use the whole income, **When** I open Home, **Then** everything stays in PHP.

### User Story 2 - Understand why (Priority: P1)
I tap a reason and see it explained in plain words. **Acceptance**: every signal opens the explain sheet.

### User Story 3 - See it in my report (Priority: P2)
The Money Report has a "Where to keep your money" section with an action.

### Edge Cases
- No internet or a source fails: advice with lower confidence and a note.
- No income history: no card; the report says it needs income records.
- Large stablecoin holdings: caps keep stablecoins at most 40% of ready cash.

## Requirements
- **FR-001**: Use 90+ days of official USD/PHP rates. - **FR-002**: Use 7-day vs 90-day news tone.
- **FR-003**: Bills and 30 days of spending stay in PHP first. - **FR-004**: Caps 50% of income, 40% of ready cash.
- **FR-005**: No tilt when switching costs more than the expected gain. - **FR-006**: Pick USDT or USDC; USDC on a tie.
- **FR-007**: Requests carry no user data. - **FR-008**: Label as guidance; explain every number.

## Success Criteria
- **SC-001**: All spec-delta scenarios pass as automated tests.
- **SC-002**: Advice builds in under 50 ms from cached inputs.
