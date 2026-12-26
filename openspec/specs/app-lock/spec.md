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

### Requirement: Viewing saved keys
The system SHALL show saved API keys only after a fresh Face ID or passcode check, and SHALL hide them when the app leaves the foreground or locks.

#### Scenario: Show keys
- **WHEN** the user taps "Show saved keys" and the check succeeds
- **THEN** each saved key is listed masked, with Reveal, Copy and Share all

#### Scenario: App goes to the background
- **WHEN** the key sheet is open and the app leaves the foreground
- **THEN** the sheet closes and the values are dropped
