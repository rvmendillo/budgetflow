# app-lock Specification

## Purpose

Locks BudgetFlow behind Face ID, Touch ID or the passcode, asking once per unlock and unlocking saved keys with the same check.

## Requirements

### Requirement: One check per unlock
The system SHALL ask for Face ID or the passcode at most once per unlock, and that check SHALL unlock both the app and the saved keys.

#### Scenario: Cold launch with the lock on
- **WHEN** the app starts locked and Wallet or crypto sync is due
- **THEN** one prompt appears and the syncs run after it succeeds

#### Scenario: Concurrent key reads
- **WHEN** two features need saved keys at the same time
- **THEN** they share one prompt
