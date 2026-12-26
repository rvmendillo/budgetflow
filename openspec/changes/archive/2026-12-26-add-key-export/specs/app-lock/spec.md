# Spec Delta

## ADDED Requirements

### Requirement: Viewing saved keys
The system SHALL show saved API keys only after a fresh Face ID or passcode check, and SHALL hide them when the app leaves the foreground or locks.

#### Scenario: Show keys
- **WHEN** the user taps "Show saved keys" and the check succeeds
- **THEN** each saved key is listed masked, with Reveal, Copy and Share all

#### Scenario: App goes to the background
- **WHEN** the key sheet is open and the app leaves the foreground
- **THEN** the sheet closes and the values are dropped
