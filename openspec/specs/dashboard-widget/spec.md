# dashboard-widget Specification

## Purpose

Puts the landscape dashboard on the Home Screen as a widget, using the same figures as the app and keeping the data on the device.

## Requirements

### Requirement: Dashboard widget
The system SHALL offer a home-screen widget that shows the landscape dashboard's main figures, sized to the widget.

#### Scenario: Medium
- **WHEN** the medium Dashboard widget is shown
- **THEN** it shows net worth with liquid cash, health score, last 30 days and savings rate

#### Scenario: Large
- **WHEN** the large Dashboard widget is shown
- **THEN** it also shows the balance forecast, up to 3 budgets, the next 3 scheduled items with liquid cash afterwards, and the pay split when available

### Requirement: Same numbers as the app
The widget figures SHALL come from the same report, review, forecast and budgets as the landscape dashboard.

#### Scenario: Matches report
- **WHEN** the digest is built
- **THEN** net worth, liquid cash and health score equal the report and review values

### Requirement: Stays on device
The dashboard digest SHALL NOT be added to the remote widget feed or the Shortcuts and Pyto files.

#### Scenario: Remote feed
- **WHEN** widgets are published
- **THEN** the remote feed and integration files carry elements only
