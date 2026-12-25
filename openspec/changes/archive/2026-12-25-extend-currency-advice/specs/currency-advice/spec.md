# Spec Delta

## ADDED Requirements

### Requirement: Risk style
The system SHALL let the user choose Careful, Balanced or Aggressive, and SHALL use the style to set the base dollar share, how far signals move it, its maximum, the caps and the peso safety floor.

#### Scenario: Aggressive with a weak peso
- **WHEN** the peso is weakening, the news is worse than usual and the style is Aggressive
- **THEN** at least 50% of the money left after bills goes to a stablecoin

#### Scenario: Careful
- **WHEN** the style is Careful
- **THEN** at most 30% of the money left after bills goes to a stablecoin

### Requirement: Macro, seasonal and personal factors
The system SHALL also weigh the Philippine-minus-US inflation gap, the real interest-rate gap when policy rates are known, the usual USD/PHP move for the coming month, recent swings, the user's own dollar spending, the time until the money is needed, and the round-trip cost of converting.

#### Scenario: Higher Philippine inflation
- **WHEN** Philippine inflation is well above US inflation and everything else is equal
- **THEN** the dollar share is higher than with equal inflation

#### Scenario: Seasonally firm peso
- **WHEN** past years show the peso usually strengthens in the coming month
- **THEN** the dollar share is lower than in a month when it usually weakens

#### Scenario: High swings
- **WHEN** the rate swings much more than usual
- **THEN** the dollar amount is smaller but the direction of the advice does not change

#### Scenario: Dollar spending
- **WHEN** the user spends in dollars every month
- **THEN** that monthly amount is advised into a stablecoin first, within the caps

#### Scenario: Short horizon and costly round trip
- **WHEN** the user's peso cash covers less than a month and converting both ways costs more than the expected gain
- **THEN** no stablecoin buy is advised

### Requirement: Visible steps
The system SHALL show how the pay was split: bills, peso safety floor, dollar spending, the leftover times the share, and any cap, and the steps SHALL add up to the pay.

#### Scenario: Steps add up
- **WHEN** advice is shown
- **THEN** the peso and stablecoin amounts in the steps add up to the pay
