# Story: Machine-learning forecast models with converged consensus

## Status
Ready for Done (QA gate: CONCERNS, non-blocking)

## Story
**As a** BudgetFlow user,
**I want** the forecast to include machine-learning models alongside the statistical ones, with all results converged into one consensus,
**so that** the projection captures calendar patterns (weekday, paydays, month-end, seasonality) that simple averages miss.

## Acceptance Criteria
1. **AC1:** Five ML models run as `ForecastModel`s in a new family "Machine learning · residual learner": ridge regression, gradient-boosted trees (Huber loss), random forest, k-nearest-neighbour analog and a small neural net (MLP).
2. **AC2:** The ML models are backtested on the same rolling origins as the other models. A stacked (non-negative least squares) weight is blended with the Bates–Granger prior, and the Tukey consensus converges. The stacked weights appear as a calculation step.
3. **AC3:** Results are deterministic: the same data gives the same forecast.
4. **AC4:** One forecast with all models runs in under 2 s on the Linux test machine.
5. **AC5:** The app shows the ML models and their weights in "How this was calculated", grouped under the ML family.
6. **AC6:** Unit tests cover each acceptance criterion. The models beat the 90-day average on a patterned series and stay near the mean on pure noise.

## Tasks / Subtasks
- [x] T1 Feature builder `MLFeatures` (calendar features, z-scoring, recency weights) (AC1)
- [x] T2 `RegressionTree` (weighted CART, quantile splits) (AC1)
- [x] T3 Models: Ridge, GBM, RandomForest, KNN analog, MLP (AC1, AC3)
- [x] T4 Register the models in `ModelCatalog.all` (AC1, AC2)
- [x] T5 NNLS stacking in `Consensus` plus the engine step "4b · Stacked weights" (AC2)
- [x] T6 Tests in `MLModelsTests` (AC2–AC4, AC6)
- [x] T7 Check the app family grouping in `CalculationView` (AC5)
- [x] T8 Bump the version to 0.29.0 (38)

## Dev Notes
- `ForecastModel` protocol and `ModelContext`: `Core/Sources/BudgetFlowCore/Forecast/ForecastModels.swift`.
- Structural pattern: `Schedule.expected(ctx.streams, …).net` plus a predicted residual (`ctx.residual`).
- Engine: `ForecastEngine.run` computes the prior with `Consensus.priorWeights` and then calls `Consensus.iterate`. Fold predictions live in `foldPredictions[origin][modelID]` (cumulative) and `foldActuals`.
- Randomness only through `SeededGenerator` (`Util/Stats.swift`).
- Features are calendar-only and known for any future day. Recency is handled by sample weights (half-life 120 days), not lagged values. This avoids a train/forecast mismatch in direct multi-step forecasting.

## Dev Agent Record
### Debug Log
- KNN as first designed (matching the last 4 weekly residual sums, aligned on weekday) lost to the 90-day mean on the patterned test: daily MAE 745 vs 710. Weekday alignment shifted the paydays. Replaced it with kNN regression in calendar-feature space ("Nearest-neighbour days"), which now passes.
- A full forecast with all 13 models took 0.46 s in a release build and 31 s in a debug build. The debug cost is the unoptimized closures in the MLP and tree loops.

### Completion Notes
- All five ML models predict the residual from calendar-only features and add the recurring schedule. This makes direct multi-step forecasts with no lagged inputs, so there is no train/forecast leakage.
- Stacking: NNLS over (fold × checkpoint) cumulative predictions, used when ≥ 4 complete folds exist, blended 50/50 with Bates–Granger, then the Tukey consensus.
- `CalculationView` groups models by family and shows each family's total weight.
- CI runs Core tests as `-c release -Xswiftc -enable-testing`. The timing assertion is release-only.

### File List
- Added `Core/Sources/BudgetFlowCore/Forecast/MLModels.swift`
- Added `Core/Tests/BudgetFlowCoreTests/MLModelsTests.swift`
- Modified `Core/Sources/BudgetFlowCore/Forecast/ForecastModels.swift` (catalog)
- Modified `Core/Sources/BudgetFlowCore/Forecast/Consensus.swift` (`stackedWeights`)
- Modified `Core/Sources/BudgetFlowCore/Forecast/ForecastEngine.swift` (stacking + step 4b)
- Modified `App/Sources/Views/CalculationView.swift` (family grouping)
- Modified `.github/workflows/*.yml` (release-mode Core tests)
- Modified `project.yml` (0.29.0 / 38)

### Change Log
| Date | Version | Change |
|---|---|---|
| 2026-12-19 | 0.29.0 | ML models, NNLS stacking, family grouping |

## QA Results
**Reviewer:** QA (BMAD review pass) · **Gate:** CONCERNS — see `docs/qa/gates/ml-forecast.yml`

### Requirements traceability
| AC | Covered by |
|---|---|
| AC1 | `MLModelsTests.testMLModelsBeatRecentMeanOnPatternedSeries`, `testTooLittleHistoryReturnsNil`, `MLEngineTests` (5 ML reports) |
| AC2 | `MLEngineTests` (consensus converged, priors sum to 1, step 4b), `testStackedWeightsNonNegativeAndNormalized` |
| AC3 | `testDeterministic` |
| AC4 | `MLEngineTests` timing (release only): 0.46 s locally |
| AC5 | `CalculationView` family sections. Manual check only, no UI test. |
| AC6 | `testPureNoiseStaysNearMean`, `testRidgeSolverMatchesExactFit`, plus the above |

### Findings
| # | Severity | Finding | Resolution |
|---|---|---|---|
| 1 | High | The debug build is about 70× slower (31 s per forecast). Debug-mode Core tests took 12 min. | Fixed: CI tests in release. Shipped IPA is Release. |
| 2 | High | The weekly-pattern KNN lost to the baseline: payday misalignment. | Fixed: calendar-feature kNN. |
| 3 | Medium | NNLS stacking fits 13 weights on 16–32 correlated rows, so it can overfit and concentrate weight. | Accepted: 50/50 blend with Bates–Granger and the Tukey stage limit the impact. Follow-up: shrink stacking toward uniform as the model count grows. |
| 4 | Low | The debug simulator build (UI tests) computes the forecast in about 30 s in the background. | Accepted: work is detached and the UI shows a progress card. |
| 5 | Low | Calendar-only features can't react to regime changes (new job, new rent) except through recency weights (half-life 120 d). | Accepted: the statistical drift models cover level shifts, and the consensus weighs them. |
| 6 | Low | Stacking uses cumulative values at the checkpoints, so later checkpoints dominate the fit. | Accepted: matches the horizon-total target of the consensus. |

### Security / data
No network access, no persistence and no new inputs. All computation stays on-device.
