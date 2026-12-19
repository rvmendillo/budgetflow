import Foundation

/// Orchestrates the forecast:
/// decomposition → 7 models → rolling-origin backtests → Bates–Granger weights → robust consensus
/// (iterated to convergence) → Monte Carlo (batched to convergence) → conformal band calibration →
/// interest accrual, planned payments, scenario → goals and savings-rate projection, with every step explained.
public enum ForecastEngine {
    struct Inputs {
        let clock: DayClock
        let flows: DailyFlows
        let events: [FlowEvent]
        let amountByID: [String: (day: Int, amount: Double)]
        let interestModeled: Bool
    }

    // MARK: - Context

    static func context(_ inputs: Inputs, origin: Int, lookback: Int) -> ModelContext? {
        let flows = inputs.flows
        guard origin >= flows.firstDay, origin <= flows.lastDay else { return nil }
        let start = max(flows.firstDay, origin - lookback + 1)
        let n = origin - start + 1
        guard n >= 14 else { return nil }
        let streams = RecurringDetector.detect(inputs.events, asOf: origin)
        var recInc = Array(repeating: 0.0, count: n), recExp = Array(repeating: 0.0, count: n)
        // Only active streams are scheduled, so only their past occurrences leave the residual; a stream that
        // looks lapsed keeps contributing its historical average through the residual models.
        for s in streams where s.isActive {
            for id in s.transactionIDs {
                guard let e = inputs.amountByID[id] else { continue }
                let i = e.day - start
                guard i >= 0 && i < n else { continue }
                if e.amount > 0 { recInc[i] += e.amount } else { recExp[i] += -e.amount }
            }
        }
        var net = [Double](), resIncome = [Double](), resExpense = [Double](), other = [Double](), recurring = [Double]()
        net.reserveCapacity(n); resIncome.reserveCapacity(n); resExpense.reserveCapacity(n); other.reserveCapacity(n)
        for i in 0..<n {
            let j = start - flows.firstDay + i
            let interest = inputs.interestModeled ? flows.interest[j] : 0
            let inc = flows.income[j] - interest
            net.append(inc - flows.expense[j] + flows.transfer[j])
            resIncome.append(max(0, inc - recInc[i]))
            resExpense.append(max(0, flows.expense[j] - recExp[i]))
            other.append(flows.transfer[j])
            recurring.append(recInc[i] - recExp[i])
        }
        var longNet: [Double] = []
        longNet.reserveCapacity(origin - flows.firstDay + 1)
        for j in 0...(origin - flows.firstDay) {
            let interest = inputs.interestModeled ? flows.interest[j] : 0
            longNet.append(flows.income[j] - interest - flows.expense[j] + flows.transfer[j])
        }
        return ModelContext(origin: origin, firstDay: start, net: net, resIncome: resIncome, resExpense: resExpense,
                            other: other, recurringDaily: recurring, longNet: longNet, longFirstDay: flows.firstDay,
                            streams: streams.filter(\.isActive))
    }

    static func actualNet(_ inputs: Inputs, from: Int, count: Int) -> [Double] {
        (0..<count).map { k in
            guard let j = inputs.flows.index(of: from + k) else { return 0 }
            let interest = inputs.interestModeled ? inputs.flows.interest[j] : 0
            return inputs.flows.income[j] - interest - inputs.flows.expense[j] + inputs.flows.transfer[j]
        }
    }

    static func checkpoints(horizon: Int) -> [Int] {
        var cps = [7, 14, 30, 60, 90, 180, 365].filter { $0 < horizon }
        cps.append(horizon)
        return cps
    }

    static func cumulative(_ xs: [Double]) -> [Double] {
        var out: [Double] = []
        out.reserveCapacity(xs.count)
        var s = 0.0
        for x in xs { s += x; out.append(s) }
        return out
    }

    // MARK: - Run

    public static func run(snapshot: LedgerSnapshot, request: ForecastRequest, now: Date = Date(),
                           models: [ForecastModel] = ModelCatalog.all) -> ForecastResult? {
        let clock = DayClock(timeZone: snapshot.settings.timeZone)
        let scopeIDs = ScopeResolver.accountIDs(request.scope, in: snapshot)
        let scopeAccounts = snapshot.accounts.filter { scopeIDs.contains($0.id) }
        let interestAccounts = Set(scopeAccounts.filter { $0.interest != nil }.map(\.id))
        let scoped = snapshot.transactions.filter { scopeIDs.contains($0.accountID) }
        guard !scoped.isEmpty else { return nil }
        let flows = DailyFlows.build(transactions: scoped, accountIDs: nil, clock: clock, interestAccounts: interestAccounts)
        guard !flows.isEmpty else { return nil }
        let origin = min(max(request.origin ?? flows.lastDay, flows.firstDay), flows.lastDay)
        let horizon = request.horizonDays
        var warnings: [String] = []
        var steps: [CalcStep] = []

        let events = RecurringDetector.events(from: scoped, clock: clock, accountIDs: nil)
        var amountByID: [String: (day: Int, amount: Double)] = [:]
        for e in events { amountByID[e.id] = (e.day, e.amount) }
        let inputs = Inputs(clock: clock, flows: flows, events: events, amountByID: amountByID, interestModeled: !interestAccounts.isEmpty)
        guard var ctx = context(inputs, origin: origin, lookback: request.lookbackDays) else { return nil }

        // Planned payments replace detected streams that describe the same flow.
        let planned = request.scenario.includePlannedPayments ? snapshot.plannedPayments.filter {
            $0.isActive && ($0.accountID == nil || scopeIDs.contains($0.accountID!))
        } : []
        if !planned.isEmpty {
            let filtered = ctx.streams.filter { s in
                !planned.contains { p in
                    let amount = abs(p.amount.doubleValue)
                    return (p.amount > 0 ? 1 : -1) == s.direction
                        && CategoryTaxonomy.normalize(p.category) == CategoryTaxonomy.normalize(s.category)
                        && abs(amount - s.typicalAmount) <= 0.2 * max(amount, s.typicalAmount)
                }
            }
            ctx = ModelContext(origin: ctx.origin, firstDay: ctx.firstDay, net: ctx.net, resIncome: ctx.resIncome,
                               resExpense: ctx.resExpense, other: ctx.other, recurringDaily: ctx.recurringDaily,
                               longNet: ctx.longNet, longFirstDay: ctx.longFirstDay, streams: filtered)
        }

        // Start balance: balances at the end of the origin day.
        let endOfOrigin = clock.startOfDay(origin + 1).addingTimeInterval(-0.001)
        let refBalances = LedgerMerger.referenceBalances(snapshot, asOf: endOfOrigin)
        let startBalance = scopeAccounts.reduce(0) { $0 + (refBalances[$1.id] ?? 0) }
        let today = clock.today(now: now)
        let dataAge = max(0, today - origin)
        if dataAge > 3 { warnings.append("Latest record is \(dataAge) days old; the forecast starts from \(CivilDate(dayNumber: origin).iso). Import a newer export or sync your bank.") }
        if ctx.count < 120 { warnings.append("Limited history: \(ctx.count) days. Forecasts firm up after 4+ months of records.") }
        let unreconciled = scopeAccounts.filter { a in !a.kind.isLiability && a.reconciliation == nil && (refBalances[a.id] ?? 0) < -0.005 }
        if !unreconciled.isEmpty {
            warnings.append("\(unreconciled.map(\.name).joined(separator: ", ")) show a negative balance from records alone — set their real balance in Accounts so the starting point is right.")
        }

        steps.append(CalcStep(title: "1 · Data window",
                              formula: "Training days = [origin − \(request.lookbackDays) + 1, origin]; flows in \(snapshot.settings.referenceCurrency)",
                              values: [CalcValue("Training days", Double(ctx.count), .days), CalcValue("Accounts in scope", Double(scopeAccounts.count), .count),
                                       CalcValue("Start balance B₀", startBalance, .money), CalcValue("Data age", Double(dataAge), .days)],
                              note: "Internal transfers between accounts in scope cancel out; transfers leaving or entering the scope count as flows. Balance adjustments are excluded from training."))

        // Decomposition summary.
        let recurringMonthly = ctx.streams.reduce(0) { $0 + $1.monthlyEquivalent }
        steps.append(CalcStep(title: "2 · Decomposition",
                              formula: "yₜ = recurringₜ + residualₜ, residualₜ = (income − recurring income) − (expense − recurring bills) + transfers",
                              values: [CalcValue("Active recurring streams", Double(ctx.streams.count), .count),
                                       CalcValue("Recurring net / month", recurringMonthly, .money),
                                       CalcValue("Mean daily residual", Stats.mean(ctx.residual), .money),
                                       CalcValue("Mean daily total net", Stats.mean(ctx.net), .money)],
                              note: ctx.streams.prefix(6).map { "\($0.direction > 0 ? "+" : "−")\($0.title) \($0.cadence.title): \(String(format: "%.2f", $0.typicalAmount))" }.joined(separator: " · ")))

        // Full-horizon model runs.
        var runs: [(ForecastModel, ModelRun)] = []
        for m in models { if let r = m.run(ctx, horizon: horizon) { runs.append((m, r)) } }
        guard !runs.isEmpty else { return nil }

        // Rolling-origin backtests.
        let hb = min(horizon, 90)
        let cps = checkpoints(horizon: hb)
        var foldOrigins: [Int] = []
        for k in 0..<request.backtestFolds {
            let o = origin - hb - k * request.backtestStep
            if o - 120 < flows.firstDay { break }
            foldOrigins.append(o)
        }
        var folds: [String: [BacktestFold]] = [:]
        var foldContexts: [Int: ModelContext] = [:]
        var foldPredictions: [Int: [String: [Double]]] = [:]
        var foldActuals: [Int: [Double]] = [:]
        for o in foldOrigins {
            guard let fctx = context(inputs, origin: o, lookback: request.lookbackDays) else { continue }
            foldContexts[o] = fctx
            let actual = cumulative(actualNet(inputs, from: o + 1, count: hb))
            foldActuals[o] = actual
            for (m, _) in runs {
                guard let r = m.run(fctx, horizon: hb) else { continue }
                let pred = cumulative(r.daily)
                foldPredictions[o, default: [:]][m.id] = pred
                let a = cps.map { actual[$0 - 1] }, p = cps.map { pred[$0 - 1] }
                let score = zip(a, p).map { abs($0 - $1) }.reduce(0, +) / Double(cps.count)
                folds[m.id, default: []].append(BacktestFold(origin: o, horizon: hb, checkpoints: cps, actual: a, predicted: p, score: score))
            }
        }
        let usableFolds = foldContexts.count
        if usableFolds < 3 {
            warnings.append("Backtest needs at least \(120 + hb + 2 * request.backtestStep) days of history; models are weighted equally.")
        }

        // Metrics and prior weights. Recent folds count more (half-life of 4 folds) so the weights
        // follow the models that have been right lately.
        func foldWeights(_ f: [BacktestFold]) -> [Double] {
            f.map { fold in pow(0.5, Double((foldOrigins.firstIndex(of: fold.origin) ?? 0)) / 4) }
        }
        let benchmarkMAE = folds[ModelCatalog.benchmarkID].map { Stats.mean($0.map(\.score)) }
        var mse: [Double] = []
        var reports: [ModelReport] = []
        for (m, r) in runs {
            let f = folds[m.id] ?? []
            let mae = f.isEmpty ? Double.nan : Stats.mean(f.map(\.score))
            let rmse = f.isEmpty ? Double.nan : (Stats.mean(f.map { $0.endError * $0.endError })).squareRoot()
            let bias = f.isEmpty ? Double.nan : Stats.mean(f.map(\.endError))
            mse.append(f.count >= max(1, usableFolds / 2) ? Stats.weightedMean(f.map { $0.score * $0.score }, weights: foldWeights(f)) : .infinity)
            let skill = (benchmarkMAE.flatMap { b in b > 0 && mae.isFinite ? 1 - mae / b : nil })
            reports.append(ModelReport(id: m.id, name: m.name, family: m.family, formula: m.formula, parameters: r.parameters,
                                       folds: f, mae: mae, rmse: rmse, bias: bias, skill: skill, priorWeight: 0, finalWeight: 0,
                                       horizonTotal: Stats.sum(r.daily), daily: r.daily))
        }
        let bgPrior = usableFolds >= 3 ? Consensus.priorWeights(mse: mse) : Array(repeating: 1 / Double(runs.count), count: runs.count)
        // Stacking: NNLS weights over models that have a backtest at every fold, blended 50/50 with Bates–Granger.
        let stackIDs = runs.map(\.0.id)
        let completeFolds = foldOrigins.filter { o in stackIDs.allSatisfy { foldPredictions[o]?[$0] != nil } && foldActuals[o] != nil }
        var stacked: [Double]? = nil
        if completeFolds.count >= 4 {
            var rows: [[Double]] = [], target: [Double] = []
            for o in completeFolds {
                for c in cps {
                    rows.append(stackIDs.map { foldPredictions[o]![$0]![c - 1] })
                    target.append(foldActuals[o]![c - 1])
                }
            }
            stacked = Consensus.stackedWeights(predictions: rows, actual: target)
        }
        let prior: [Double] = stacked.map { st in
            let mix = zip(bgPrior, st).map { 0.5 * $0 + 0.5 * $1 }
            let t = mix.reduce(0, +)
            return t > 0 ? mix.map { $0 / t } : bgPrior
        } ?? bgPrior
        let typicalRMSE = Stats.median(reports.compactMap { $0.rmse.isFinite ? $0.rmse : nil })
        let horizonScale = typicalRMSE.isFinite ? 0.5 * typicalRMSE * (Double(horizon) / Double(hb)).squareRoot() : 0
        let consensus = Consensus.iterate(values: reports.map(\.horizonTotal), prior: prior, minimumScale: horizonScale)
        let finalWeights = consensus.iterations.last?.weights ?? prior
        for i in reports.indices {
            reports[i].priorWeight = prior[i]
            reports[i].finalWeight = finalWeights[i]
        }

        steps.append(CalcStep(title: "3 · Backtests",
                              formula: "For \(usableFolds) past origins: train on data ≤ origin, forecast \(hb) days, score = mean |Ĉ(h) − C(h)| at h ∈ \(cps)",
                              values: reports.map { CalcValue("MAE · \($0.name)", $0.mae, .money) },
                              note: "C(h) is the cumulative net after h days. Skill compares each model with the 90-day average."))
        steps.append(CalcStep(title: "4 · Prior weights (Bates–Granger)",
                              formula: "wₘ = (1/MSEₘ) / Σⱼ (1/MSEⱼ), MSEₘ = Σₖ 0.5^(k/4)·scoreₘₖ² / Σₖ 0.5^(k/4) (k = 0 is the latest fold)",
                              values: reports.map { CalcValue("w₀ · \($0.name)", $0.priorWeight, .percent) }))
        steps.append(CalcStep(title: "4b · Stacked weights (NNLS)",
                              formula: "s = argmin ‖P·s − a‖², s ≥ 0, Σs = 1 over \(completeFolds.count) folds × \(cps.count) checkpoints; w₀ = ½·w_BG + ½·s",
                              values: stacked.map { st in zip(reports, st).map { CalcValue("s · \($0.0.name)", $0.1, .percent) } } ?? [],
                              note: stacked == nil ? "Needs 4 complete backtest folds; Bates–Granger weights used alone." : "Stacking rewards models whose errors cancel others' errors, not only low-error models."))
        steps.append(CalcStep(title: "5 · Robust consensus (converged in \(consensus.iterations.count - 1) iterations)",
                              formula: "c = Σ wₘFₘ; uₘ = (Fₘ − c)/(\(String(format: "%.3f", consensus.tuning))·s); wₘ ← w₀ₘ·(1 − uₘ²)²·[|uₘ| < 1]; repeat until Δc ≤ 1e-9",
                              values: [CalcValue("Robust scale s", consensus.scale, .money), CalcValue("Consensus Σ over horizon", consensus.finalConsensus, .money),
                                       CalcValue("Model spread (max − min)", consensus.spread, .money), CalcValue("Agreement", consensus.agreement, .percent)]
                                + reports.map { CalcValue("w · \($0.name)", $0.finalWeight, .percent) },
                              note: consensus.converged ? "Weights and consensus stopped changing." : "Stopped at the iteration limit."))

        // Combined daily path of the models.
        var combined = Array(repeating: 0.0, count: horizon)
        for (i, (_, r)) in runs.enumerated() {
            for k in 0..<horizon { combined[k] += finalWeights[i] * r.daily[k] }
        }

        // Consensus backtest: the combined forecast at each fold, and its error.
        var foldCenter: [Int: Double] = [:]
        var consensusErrors: [Double] = []
        var consensusErrorWeights: [Double] = []
        for (k, o) in foldOrigins.enumerated() {
            guard let preds = foldPredictions[o], let actual = foldActuals[o]?.last else { continue }
            var c = 0.0, wsum = 0.0
            for (i, (m, _)) in runs.enumerated() {
                if let p = preds[m.id]?.last { c += finalWeights[i] * p; wsum += finalWeights[i] }
            }
            guard wsum > 0 else { continue }
            c /= wsum
            foldCenter[o] = c
            consensusErrors.append(c - actual)
            consensusErrorWeights.append(pow(0.5, Double(k) / 4))
        }

        // Bias correction, shrunk by its own evidence: λ = t² / (1 + t²) with t = b̄ / (s/√K).
        // A consistent bias (large |t|) is mostly removed; a noisy one barely moves the forecast.
        var lambda = 0.0, meanBias = 0.0, tStat = 0.0
        if consensusErrors.count >= 4 {
            meanBias = Stats.weightedMean(consensusErrors, weights: consensusErrorWeights)
            let se = Stats.standardDeviation(consensusErrors) / Double(consensusErrors.count).squareRoot()
            tStat = se > 0 ? meanBias / se : 0
            lambda = tStat * tStat / (1 + tStat * tStat)
        }
        let biasPerDay = -lambda * meanBias / Double(hb)
        for k in 0..<horizon { combined[k] += biasPerDay }
        steps.append(CalcStep(title: "5b · Bias correction",
                              formula: "b̄ = recency-weighted mean of (consensus − actual) at \(hb) d over \(consensusErrors.count) folds; t = b̄/(s/√K); λ = t²/(1+t²); adjustment = −λ·b̄·h/\(hb)",
                              values: [CalcValue("Mean backtest bias b̄", meanBias, .money), CalcValue("t-statistic", tStat, .plain),
                                       CalcValue("Shrinkage λ", lambda, .ratio), CalcValue("Adjustment per day", biasPerDay, .money),
                                       CalcValue("Adjustment over horizon", biasPerDay * Double(horizon), .money)],
                              note: meanBias < 0 ? "Past forecasts ran low (you have been saving more than history implied); the forecast is nudged up."
                                  : (meanBias > 0 ? "Past forecasts ran high; the forecast is nudged down." : "No systematic bias detected.")))

        // Expected income/expense (structural point decomposition) for scenario & savings-rate projection.
        let sched = Schedule.expected(ctx.streams, origin: origin, horizon: horizon)
        let incomeProfile = WeekdayProfileModel.profile(ctx.resIncome, firstDay: ctx.firstDay, halfLife: 90)
        let expenseProfile = WeekdayProfileModel.profile(ctx.resExpense, firstDay: ctx.firstDay, halfLife: 90)
        var expectedIncomeDaily = [Double](), expectedExpenseDaily = [Double]()
        for k in 0..<horizon {
            let w = CivilDate.weekday(ofDayNumber: origin + 1 + k) - 1
            expectedIncomeDaily.append(sched.income[k] + incomeProfile[w])
            expectedExpenseDaily.append(sched.expense[k] + expenseProfile[w])
        }

        // The spending scenario scales modelled spending (recurring bills + variable), not planned payments.
        let scenarioBaseExpense = expectedExpenseDaily

        // Deterministic additions: planned payments, scenario, interest.
        var deterministic = Array(repeating: 0.0, count: horizon)
        var plannedTotal = 0.0
        for p in planned {
            for d in p.occurrences(from: origin + 1, to: origin + horizon) {
                let v = p.amount.doubleValue
                deterministic[d - origin - 1] += v
                plannedTotal += v
                if v > 0 { expectedIncomeDaily[d - origin - 1] += v } else { expectedExpenseDaily[d - origin - 1] += -v }
            }
        }
        let extraPerDay = request.scenario.extraMonthlyNet * 12 / 365
        for k in 0..<horizon { deterministic[k] += extraPerDay }

        let nativeBalances = LedgerMerger.balances(snapshot, asOf: endOfOrigin)
        var interestProjections: [InterestProjection] = []
        for a in scopeAccounts {
            guard let cfg = a.interest else { continue }
            let accountFlows = DailyFlows.build(transactions: scoped, accountIDs: [a.id], clock: clock, from: origin - 89, to: origin,
                                                interestAccounts: [a.id])
            let drift = accountFlows.isEmpty ? 0 : Stats.mean((0..<accountFlows.count).map {
                accountFlows.net($0) - accountFlows.interest[$0] - accountFlows.adjustment[$0]
            })
            let rate = LedgerMerger.referenceRate(for: a, transactions: scoped.filter { $0.accountID == a.id },
                                                  referenceCurrency: snapshot.settings.referenceCurrency)
            let proj = InterestEngine.project(config: cfg, accountID: a.id, accountName: a.name,
                                              startBalance: (nativeBalances[a.id] ?? 0).doubleValue, dailyDrift: drift / max(rate, 1e-9),
                                              origin: origin, horizon: horizon)
            interestProjections.append(proj)
            for (k, d) in proj.schedule.enumerated() where k < horizon {
                deterministic[k] += d.credited * rate
                expectedIncomeDaily[k] += d.credited * rate
            }
        }

        // Scenario: spending change applies to expected expenses.
        let s = request.scenario.spendingChange
        var center = combined
        for k in 0..<horizon { center[k] += deterministic[k] - s * scenarioBaseExpense[k] }

        // Monte Carlo (final).
        let cpDays: [Int] = horizon <= 120 ? Array(1...horizon) : {
            var c = Array(stride(from: 1, through: horizon, by: max(1, horizon / 90)))
            if c.last != horizon { c.append(horizon) }
            return c
        }()
        let mc = MonteCarloSimulator.run(.init(context: ctx, horizon: horizon, startBalance: startBalance, deterministic: deterministic,
                                               spendingChange: s, seed: request.seed, batch: request.monteCarloBatch,
                                               maxPaths: request.monteCarloMaxPaths, minPaths: 4 * request.monteCarloBatch,
                                               tolerance: request.monteCarloTolerance, checkpoints: cpDays, fixedPaths: nil))
        steps.append(CalcStep(title: "6 · Monte Carlo (\(mc.report.paths) paths, \(mc.report.converged ? "converged" : "path cap reached"))",
                              formula: "Residual days resampled in weekday-aligned 7-day blocks (recency half-life 180 d) + recurring streams with their hit rates; batches of \(request.monteCarloBatch) until mean, P10, P50, P90 move < \(String(format: "%.1f", request.monteCarloTolerance * 100))% of the P10–P90 width three times",
                              values: [CalcValue("Paths", Double(mc.report.paths), .count),
                                       CalcValue("End P10", mc.p10.last ?? 0, .money), CalcValue("End P50", mc.p50.last ?? 0, .money),
                                       CalcValue("End P90", mc.p90.last ?? 0, .money),
                                       CalcValue("P(balance ≤ 0 within horizon)", mc.report.probabilityBelowZero, .percent)]))

        // Conformal calibration of the band on backtest folds.
        var ratios: [Double] = []
        var rawHits = 0
        for (fi, o) in foldOrigins.enumerated() {
            guard let fctx = foldContexts[o], let actual = foldActuals[o]?.last, let center = foldCenter[o] else { continue }
            let c = center - lambda * meanBias
            let fmc = MonteCarloSimulator.run(.init(context: fctx, horizon: hb, startBalance: 0, deterministic: Array(repeating: 0, count: hb),
                                                    spendingChange: 0, seed: request.seed &+ UInt64(fi + 1), batch: 600, maxPaths: 600,
                                                    minPaths: 600, tolerance: 1, checkpoints: [hb], fixedPaths: 600))
            guard let q10 = fmc.p10.last, let q50 = fmc.p50.last, let q90 = fmc.p90.last else { continue }
            let lowerWidth = max(1e-6, q50 - q10), upperWidth = max(1e-6, q90 - q50)
            let r = actual >= c ? (actual - c) / upperWidth : (c - actual) / lowerWidth
            ratios.append(r)
            if r <= 1 { rawHits += 1 }
        }
        var kappa = 1.0
        var calibratedCoverage: Double?
        if ratios.count >= 3 {
            let sorted = ratios.sorted()
            let rank = min(sorted.count, Int(ceil(Double(sorted.count + 1) * request.bandCoverage)))
            kappa = min(3, max(0.8, sorted[rank - 1]))
            calibratedCoverage = Double(ratios.filter { $0 <= kappa }.count) / Double(ratios.count)
        }
        let calibration = CalibrationReport(folds: ratios.count, nominal: request.bandCoverage,
                                            rawCoverage: ratios.isEmpty ? nil : Double(rawHits) / Double(ratios.count),
                                            scale: kappa, calibratedCoverage: calibratedCoverage)
        steps.append(CalcStep(title: "7 · Band calibration (split conformal)",
                              formula: "rₖ = |actual − consensus| / half-width of the raw P10–P90 band; κ = ⌈(K+1)·\(Int(request.bandCoverage * 100))%⌉-th smallest rₖ, clipped to [0.8, 3]; band = consensus ± κ·(MC offsets)",
                              values: [CalcValue("Folds K", Double(ratios.count), .count), CalcValue("Raw coverage", calibration.rawCoverage ?? .nan, .percent),
                                       CalcValue("κ", kappa, .ratio), CalcValue("Calibrated coverage", calibratedCoverage ?? .nan, .percent)],
                              note: ratios.count >= 3 ? "Coverage measured on held-out backtest periods." : "Too few backtests to calibrate; showing the raw Monte Carlo band."))

        // Points.
        let centerCumulative = cumulative(center)
        var points: [ForecastPoint] = []
        points.reserveCapacity(horizon)
        func interpolate(_ values: [Double], at k: Int) -> Double {
            guard let idx = mc.checkpoints.firstIndex(where: { $0 >= k }) else { return values.last ?? 0 }
            if mc.checkpoints[idx] == k || idx == 0 { return values[idx] }
            let k0 = mc.checkpoints[idx - 1], k1 = mc.checkpoints[idx]
            let t = Double(k - k0) / Double(k1 - k0)
            return values[idx - 1] + t * (values[idx] - values[idx - 1])
        }
        for k in 1...horizon {
            let c = startBalance + centerCumulative[k - 1]
            let p10 = interpolate(mc.p10, at: k), p50 = interpolate(mc.p50, at: k), p90 = interpolate(mc.p90, at: k)
            points.append(ForecastPoint(day: origin + k, center: c, lower: c - kappa * max(0, p50 - p10), upper: c + kappa * max(0, p90 - p50),
                                        rawP10: p10, rawP50: p50, rawP90: p90,
                                        probabilityBelowZero: interpolate(mc.belowZeroByCheckpoint, at: k),
                                        scheduled: sched.net[k - 1] + deterministic[k - 1]))
        }

        // History (balance anchored at B₀ and walked back with recorded flows).
        var history: [BalancePoint] = []
        var b = startBalance
        let histStart = max(flows.firstDay, origin - 179)
        var d = origin
        while d >= histStart {
            history.append(BalancePoint(day: d, balance: b))
            if let j = flows.index(of: d) { b -= flows.net(j) }
            d -= 1
        }
        history.reverse()

        // Goals.
        var goals: [GoalProjection] = []
        for g in snapshot.goals {
            let target = g.target.doubleValue
            let scopeOnly = g.accountIDs.isEmpty || Set(g.accountIDs) == scopeIDs
            let current = g.accountIDs.isEmpty ? startBalance : g.accountIDs.reduce(0) { $0 + (refBalances[$1] ?? 0) }
            var expected: Int?, conservative: Int?, probability: Double?, required: Double?
            if current >= target {
                expected = origin; conservative = origin
            } else if scopeOnly {
                expected = points.first { $0.center >= target }?.day
                conservative = points.first { $0.lower >= target }?.day
            } else {
                // Goals on other accounts: their balance plus the share of the forecast's daily drift they hold.
                let share = startBalance != 0 ? max(0, min(1, current / startBalance)) : 0
                let drift = (points.last.map { $0.center - startBalance } ?? 0) / Double(horizon) * share
                if drift > 0 { expected = origin + Int(ceil((target - current) / drift)) }
            }
            if let td = g.targetDate?.dayNumber {
                if td > origin && td <= origin + horizon, scopeOnly {
                    let p = points[td - origin - 1]
                    let width = max(1e-9, p.upper - p.lower)
                    // Approximate P(balance ≥ target) from the calibrated band (P10/P90 → normal approx).
                    let sigma = width / (2 * 1.2816)
                    let z = (p.center - target) / max(1e-9, sigma)
                    probability = 0.5 * (1 + erf(z / 2.0.squareRoot()))
                    if p.center < target {
                        let months = max(1, Double(td - origin) / 30.44)
                        required = (target - p.center) / months
                    }
                } else if td <= origin {
                    probability = current >= target ? 1 : 0
                }
            }
            goals.append(GoalProjection(goalID: g.id, name: g.name, target: target, current: current, expectedDay: expected,
                                        conservativeDay: conservative, probabilityByTargetDate: probability, requiredExtraPerMonth: required))
        }

        // Savings-rate projection: rolling 30-day rate across the history/forecast boundary.
        var srPoints: [SavingsRateForecastPoint] = []
        // Series that straddle history (last 58 days) and the forecast, so windows near today mix both.
        var incomeSeries = (0..<58).map { k -> Double in inputs.flows.index(of: origin - 57 + k).map { inputs.flows.income[$0] } ?? 0 }
        var expenseSeries = (0..<58).map { k -> Double in inputs.flows.index(of: origin - 57 + k).map { inputs.flows.expense[$0] } ?? 0 }
        var futureExpense: [Double] = []
        for k in 0..<horizon {
            let e = expectedExpenseDaily[k] * (1 + s)
            futureExpense.append(e)
            incomeSeries.append(expectedIncomeDaily[k] + max(0, extraPerDay))
            expenseSeries.append(e + max(0, -extraPerDay))
        }
        let smoothedFuture = AnalyticsEngine.paySmoothedRates(income: incomeSeries, expense: expenseSeries)
        var prefixIncome = [0.0], prefixExpense = [0.0]
        for i in incomeSeries.indices {
            prefixIncome.append(prefixIncome[i] + incomeSeries[i])
            prefixExpense.append(prefixExpense[i] + expenseSeries[i])
        }
        for k in 0..<horizon {
            let i = 58 + k
            let inc30 = prefixIncome[i + 1] - prefixIncome[i - 29], exp30 = prefixExpense[i + 1] - prefixExpense[i - 29]
            srPoints.append(SavingsRateForecastPoint(day: origin + 1 + k, isForecast: true, rolling30: smoothedFuture[i],
                                                     raw30: inc30 > 0 ? (inc30 - exp30) / inc30 : nil,
                                                     expectedIncome: expectedIncomeDaily[k], expectedExpense: futureExpense[k]))
        }

        if !interestProjections.isEmpty {
            steps.append(CalcStep(title: "8 · Interest (daily accrual, rate per day)",
                                  formula: "grossₜ = max(0, Bₜ₋₁)·rate(t)/basis (cap tiers if set); netₜ = grossₜ·(1 − tax); credited daily or at month end",
                                  values: interestProjections.flatMap { p in
                                      [CalcValue("\(p.accountName) gross", p.totalGross, .money), CalcValue("\(p.accountName) tax", p.totalTax, .money),
                                       CalcValue("\(p.accountName) net", p.totalNet, .money), CalcValue("\(p.accountName) net APY", p.effectiveNetAPY, .percent)]
                                  }))
        }
        let expectedIncome = expectedIncomeDaily.reduce(0, +)
        let expectedExpense = expectedExpenseDaily.reduce(0, +) * (1 + s)
        steps.append(CalcStep(title: "9 · Result",
                              formula: "B(t) = B₀ + Σ (consensus model path + planned + scenario + interest)",
                              values: [CalcValue("B₀", startBalance, .money), CalcValue("Expected income", expectedIncome, .money),
                                       CalcValue("Expected spending", expectedExpense, .money), CalcValue("Planned payments", plannedTotal, .money),
                                       CalcValue("End balance (center)", points.last?.center ?? startBalance, .money),
                                       CalcValue("End band low", points.last?.lower ?? startBalance, .money),
                                       CalcValue("End band high", points.last?.upper ?? startBalance, .money)]))

        return ForecastResult(request: request, origin: origin, startBalance: startBalance, historyDays: ctx.count, dataAgeDays: dataAge,
                              history: history, points: points, models: reports, consensus: consensus, monteCarlo: mc.report,
                              calibration: calibration, interest: interestProjections, streams: ctx.streams, goals: goals,
                              savingsRate: srPoints, steps: steps, warnings: warnings,
                              expectedIncome: expectedIncome, expectedExpense: expectedExpense)
    }
}
