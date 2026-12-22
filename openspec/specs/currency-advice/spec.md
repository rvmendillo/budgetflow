# currency-advice Specification

## Purpose

Tell the user how to split their next income between Philippine pesos and a dollar stablecoin, and which stablecoin to use, in plain words with the evidence.

## Requirements

### Requirement: Signals from price and news
The system SHALL base the advice on the official USD/PHP rate trend over 90 days, its 30-day change, and the tone of peso news over the last 7 days against the last 90 days.

#### Scenario: Weakening peso with bad news
- **WHEN** USD/PHP has risen steadily for 90 days and recent peso news is more negative than usual
- **THEN** the stablecoin share of the money left after bills is above 20% and confidence is at least medium

#### Scenario: Strengthening peso with good news
- **WHEN** USD/PHP has fallen and recent peso news is more positive than usual
- **THEN** the stablecoin share is at most 10%

### Requirement: Bills and safety first
The system SHALL keep the next 30 days of bills and usual spending in PHP, counting peso cash already held, and SHALL cap stablecoins at 50% of the income and 40% of ready cash.

#### Scenario: Pay only covers bills
- **WHEN** the next 30 days of bills and spending are at least the expected income and there is no spare peso cash
- **THEN** the whole income is advised to stay in PHP

#### Scenario: Caps
- **WHEN** every signal favours the dollar and the user already holds many stablecoins
- **THEN** the advised stablecoin amount keeps total stablecoins at or below 40% of ready cash

### Requirement: Cost of switching
The system SHALL NOT recommend a dollar tilt when the premium and fees of converting exceed the expected gain.

#### Scenario: High premium
- **WHEN** USDT costs 5% more in PHP than the official rate
- **THEN** the dollar tilt is zero and no stablecoin buy is advised

### Requirement: Choosing the stablecoin
The system SHALL choose between USDT and USDC by earn rate, distance from the 1-dollar peg, and premium, and SHALL choose USDC when they are equal.

#### Scenario: Tie
- **WHEN** both coins have the same data
- **THEN** USDC is chosen and the reason is shown

#### Scenario: Better USDT earn rate
- **WHEN** USDT earns clearly more and both hold their peg
- **THEN** USDT is chosen

### Requirement: Resilience and privacy
The system SHALL still give advice when a source fails, with lower confidence and a note, and SHALL send only public search words and currency codes to outside services, except the user's own Binance key sent only to Binance.

#### Scenario: News unavailable
- **WHEN** the news sources fail
- **THEN** advice is shown with lower confidence and a note that news was not available

### Requirement: Plain language
The system SHALL label the advice as guidance, not financial advice, and SHALL explain every number it shows.

#### Scenario: Explain
- **WHEN** the user taps a signal
- **THEN** a sheet explains what it means, how it was worked out, what is good, and where the user stands
