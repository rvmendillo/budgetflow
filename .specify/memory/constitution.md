# budgetflow Constitution

## Core Principles

### I. Spec before code
Every change starts as a BMAD story, then an OpenSpec change checked against this constitution. Larger features also get a Spec Kit feature folder (`specs/<n>-<name>/`).

### II. Tests gate every change
A change ships only when the project's tests pass. New behaviour comes with tests.
Test gate: Core `cd Core && swift test -c release -Xswiftc -enable-testing` (Linux and CI), server `cd server && LOG_REQUESTS=0 node --test test/*.test.js`, and the CI workflow `.github/workflows/ios.yml` (UI tests and IPA build) must all pass. Every new engine rule has a synthetic-data test; network parsers are tested on inline fixtures, never live calls.

### III. Privacy
User data stays on the device unless the user chooses to share it. No personal details in logs, commits or third-party requests. Secrets never enter the repository or CI logs.

### IV. Code review
Code review uses BMAD only (`bmad-code-review`).

### V. Project principles
- iOS 17+ app (SwiftUI), widget and Core package. Core stays platform-neutral so it builds and tests on Linux.
- Network sources used for advice must be free, keyless or use the user's own key from the Keychain; requests carry only public query words and currency codes.
- Financial guidance is labelled as guidance, explains every number in plain words and shows its confidence.
- Fonts and assets need an open licence that is shipped with the app (e.g. SIL OFL).

## Governance
This constitution overrides other practice. Amendments need a version bump and a note in the change that made them.

**Version**: 0.2.0 | **Ratified**: 2026-12-22 | **Last Amended**: 2026-12-22


_Amendment 0.2.0 (add-currency-advisor): filled the test gate and project principles._
