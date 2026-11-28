import XCTest
@testable import BudgetFlowCore

final class ConsensusTests: XCTestCase {
    func testPriorWeightsAreInverseMSE() {
        let w = Consensus.priorWeights(mse: [1, 4, .infinity])
        XCTAssertEqual(w[0], 0.8, accuracy: 1e-12)
        XCTAssertEqual(w[1], 0.2, accuracy: 1e-12)
        XCTAssertEqual(w[2], 0)
        XCTAssertEqual(Consensus.priorWeights(mse: [.infinity, .infinity]), [0.5, 0.5])
    }

    func testOutlierModelIsRejectedAndIterationConverges() {
        let values: [Double] = [10, 11, 9, 10.5, 100]
        let prior = Array(repeating: 0.2, count: 5)
        let r = Consensus.iterate(values: values, prior: prior, minimumScale: 0)
        XCTAssertTrue(r.converged)
        XCTAssertEqual(r.iterations.last!.weights[4], 0, accuracy: 1e-12)
        XCTAssertEqual(r.finalConsensus, 10.125, accuracy: 0.2)
        XCTAssertEqual(r.iterations[0].consensus, 10.5, accuracy: 1e-9) // starts at the weighted median
        XCTAssertEqual(r.iterations.last!.weights.reduce(0, +), 1, accuracy: 1e-12)
        XCTAssertEqual(r.spread, 91)
        XCTAssertEqual(r.agreement, 0.8, accuracy: 1e-12)
    }

    func testAgreeingModelsKeepPriorWeights() {
        let r = Consensus.iterate(values: [100, 100, 100], prior: [0.5, 0.3, 0.2], minimumScale: 10)
        XCTAssertTrue(r.converged)
        XCTAssertEqual(r.finalConsensus, 100, accuracy: 1e-9)
        XCTAssertEqual(r.iterations.last!.weights[0], 0.5, accuracy: 1e-12)
    }
}

final class ModelTests: XCTestCase {
    func flatContext(net: [Double], firstDay: Int = 20_000, streams: [RecurringStream] = []) -> ModelContext {
        ModelContext(origin: firstDay + net.count - 1, firstDay: firstDay, net: net,
                     resIncome: net.map { max(0, $0) }, resExpense: net.map { max(0, -$0) },
                     other: Array(repeating: 0, count: net.count), recurringDaily: Array(repeating: 0, count: net.count),
                     longNet: net, longFirstDay: firstDay, streams: streams)
    }

    func testHuberIsRobust() {
        var g = SeededGenerator(seed: 11)
        var xs = (0..<99).map { _ in -700 + 100 * (g.nextUnit() - 0.5) }
        xs.append(-70_000) // one-off spike week
        let h = HuberDriftModel.huber(xs)
        XCTAssertEqual(h.mu, -700, accuracy: 15)
        XCTAssertLessThan(Stats.mean(xs), -1300)
        XCTAssertGreaterThan(h.iterations, 1)
        // Degenerate scale: a majority of identical values → that value.
        XCTAssertEqual(HuberDriftModel.huber([0, 0, 0, -50, -5000]).mu, 0)
    }

    func testConstantSeriesEveryModelForecastsTheConstant() {
        let ctx = flatContext(net: Array(repeating: -250, count: 400))
        for m in ModelCatalog.all {
            guard let r = m.run(ctx, horizon: 30) else { return XCTFail("\(m.id) produced no forecast") }
            XCTAssertEqual(r.daily.count, 30, m.id)
            for v in r.daily { XCTAssertEqual(v, -250, accuracy: 1e-6, m.id) }
        }
    }

    func testHoltRecoversLinearTrend() {
        // Weekly totals growing by 70/week → daily net rising 10/day per week.
        let net = (0..<364).map { Double($0 / 7) * 10 }
        let ctx = flatContext(net: net)
        let r = HoltDampedWeeklyModel().run(ctx, horizon: 7)!
        XCTAssertEqual(r.daily[0] * 7, (51 * 70 + 70), accuracy: 70)
    }

    func testWeekdayProfileSeesWeeklyPattern() {
        // Spend 1,000 every Saturday, nothing else.
        let first = CivilDate(year: 2025, month: 1, day: 1).dayNumber
        let net = (0..<364).map { CivilDate.weekday(ofDayNumber: first + $0) == 7 ? -1000.0 : 0 }
        let ctx = flatContext(net: net, firstDay: first)
        let r = WeekdayProfileModel().run(ctx, horizon: 14)!
        for k in 0..<14 {
            let wd = CivilDate.weekday(ofDayNumber: ctx.origin + 1 + k)
            XCTAssertEqual(r.daily[k], wd == 7 ? -1000 : 0, accuracy: 1e-9)
        }
    }

    func testSeasonalNaiveNeedsAYear() {
        XCTAssertNil(SeasonalNaiveModel().run(flatContext(net: Array(repeating: 1, count: 300)), horizon: 30))
        XCTAssertNotNil(SeasonalNaiveModel().run(flatContext(net: Array(repeating: 1, count: 400)), horizon: 30))
    }

    func testScheduleUsesStreamDatesAndPeaks() {
        let stream = RecurringStream(id: "s", title: "Pay", category: "Income", direction: 1, cadence: .monthly(anchorDay: 24),
                                     typicalAmount: 20_000, amountMAD: 0, recentAmounts: [20_000], occurrenceDays: [],
                                     transactionIDs: [], hitRate: 1, lastDay: CivilDate(year: 2026, month: 10, day: 23).dayNumber,
                                     isActive: true, weekendShift: .previousBusinessDay, annualPeaks: [11: 60_000], confidence: 1)
        let origin = CivilDate(year: 2026, month: 10, day: 31).dayNumber
        let s = Schedule.expected([stream], origin: origin, horizon: 61)
        let nov24 = CivilDate(year: 2026, month: 11, day: 24).dayNumber - origin - 1
        let dec24 = CivilDate(year: 2026, month: 12, day: 24).dayNumber - origin - 1
        XCTAssertEqual(s.income[nov24], 60_000)
        XCTAssertEqual(s.income[dec24], 20_000)
        XCTAssertEqual(s.net.reduce(0, +), 80_000)
    }
}

final class InterestTests: XCTestCase {
    func testDailyCompoundingMatchesClosedForm() {
        let cfg = InterestConfig(periods: [InterestRatePeriod(start: CivilDate(year: 2026, month: 1, day: 1), annualRatePercent: 3.5)])
        let origin = CivilDate(year: 2026, month: 1, day: 31).dayNumber
        let p = InterestEngine.project(config: cfg, accountID: "a", accountName: "Savings", startBalance: 100_000, dailyDrift: 0,
                                       origin: origin, horizon: 30)
        let r = 0.035 / 365 * 0.8
        let expected = 100_000 * pow(1 + r, 30) - 100_000
        XCTAssertEqual(p.totalNet, expected, accuracy: 1e-6)
        XCTAssertEqual(p.totalTax, p.totalGross * 0.2, accuracy: 1e-9)
        XCTAssertEqual(p.schedule.reduce(0) { $0 + $1.credited }, expected, accuracy: 1e-6)
        XCTAssertEqual(p.schedule[0].gross, 100_000 * 0.035 / 365, accuracy: 1e-9)
    }

    func testRateChangesOnTheDayAndCapsApply() {
        let start = CivilDate(year: 2026, month: 3, day: 1)
        let boost = CivilDate(year: 2026, month: 3, day: 16)
        let cfg = InterestConfig(periods: [
            InterestRatePeriod(start: start, annualRatePercent: 3.5),
            InterestRatePeriod(start: boost, annualRatePercent: 15, capAmount: 100_000, rateAboveCapPercent: 3.5)
        ], withholdingTaxPercent: 20)
        let p = InterestEngine.project(config: cfg, accountID: "a", accountName: "Boosted", startBalance: 150_000, dailyDrift: 0,
                                       origin: start.dayNumber - 1, horizon: 31)
        XCTAssertEqual(p.schedule[14].annualRatePercent, 3.5)   // Mar 15
        XCTAssertEqual(p.schedule[15].annualRatePercent, 15)    // Mar 16
        let before = p.schedule[14]
        XCTAssertEqual(before.gross, before.balance * 0.035 / 365, accuracy: 1e-9)
        let after = p.schedule[15]
        XCTAssertEqual(after.gross, (100_000 * 0.15 + (after.balance - 100_000) * 0.035) / 365, accuracy: 1e-9)
    }

    func testMonthlyCreditingPaysAtMonthEnd() {
        let cfg = InterestConfig(periods: [InterestRatePeriod(start: CivilDate(year: 2026, month: 1, day: 1), annualRatePercent: 6)],
                                 crediting: .monthly, withholdingTaxPercent: 0)
        let origin = CivilDate(year: 2026, month: 3, day: 31).dayNumber
        let p = InterestEngine.project(config: cfg, accountID: "a", accountName: "TD", startBalance: 365_000, dailyDrift: 0,
                                       origin: origin, horizon: 45)
        // April: 30 days × 60/day credited on Apr 30; May accrues but is not yet credited by May 15.
        XCTAssertEqual(p.schedule[29].credited, 30 * 60, accuracy: 1e-9)
        XCTAssertEqual(p.schedule.filter { $0.credited > 0 }.count, 1)
        XCTAssertEqual(p.schedule[30].balance, 365_000 + 1800, accuracy: 1e-9)
        XCTAssertEqual(p.totalNet, 1800 + 15 * (366_800 * 0.06 / 365), accuracy: 1e-6)
    }

    func testRealizedRatesFromRecordedCredits() {
        let clock = DayClock(timeZone: TimeZone(identifier: "UTC")!)
        var account = FinanceAccount(id: "sav", name: "Savings", kind: .savings, currency: "PHP")
        account.interest = InterestConfig(periods: [InterestRatePeriod(start: CivilDate(year: 2026, month: 1, day: 1), annualRatePercent: 4)])
        let d0 = CivilDate(year: 2026, month: 1, day: 1).dayNumber
        var txns = [LedgerTransaction(id: "dep", accountID: "sav", date: clock.noon(d0), amount: 100_000, currency: "PHP", refAmount: 100_000,
                                      category: "Income", source: .manual)]
        let dailyNet = 100_000 * 0.04 / 365 * 0.8
        txns.append(LedgerTransaction(id: "i1", accountID: "sav", date: clock.noon(d0 + 1), amount: Decimal(dailyNet).rounded(scale: 4),
                                      currency: "PHP", refAmount: Decimal(dailyNet).rounded(scale: 4), category: "Interests, dividends", source: .bank))
        let rates = InterestEngine.realizedRates(account: account, transactions: txns, clock: clock, referenceCurrency: "PHP")
        XCTAssertEqual(rates.count, 1)
        XCTAssertEqual(rates[0].annualRatePercent, 4, accuracy: 0.001)
    }
}

final class MonteCarloTests: XCTestCase {
    func context(_ values: [Double]) -> ModelContext {
        let first = CivilDate(year: 2025, month: 1, day: 1).dayNumber
        return ModelContext(origin: first + values.count - 1, firstDay: first, net: values,
                            resIncome: values.map { max(0, $0) }, resExpense: values.map { max(0, -$0) },
                            other: Array(repeating: 0, count: values.count), recurringDaily: Array(repeating: 0, count: values.count),
                            longNet: values, longFirstDay: first, streams: [])
    }

    func input(_ ctx: ModelContext, horizon: Int, seed: UInt64 = 1) -> MonteCarloSimulator.Input {
        .init(context: ctx, horizon: horizon, startBalance: 1000, deterministic: Array(repeating: 0, count: horizon), spendingChange: 0,
              seed: seed, batch: 250, maxPaths: 10_000, minPaths: 1000, tolerance: 0.005, checkpoints: Array(1...horizon), fixedPaths: nil)
    }

    func testDeterministicSeriesCollapses() {
        let out = MonteCarloSimulator.run(input(context(Array(repeating: -10, count: 200)), horizon: 30))
        XCTAssertEqual(out.p10.last!, 700, accuracy: 1e-9)
        XCTAssertEqual(out.p90.last!, 700, accuracy: 1e-9)
        XCTAssertTrue(out.report.converged)
        XCTAssertEqual(out.report.probabilityBelowZero, 0)
    }

    func testReproducibleAndConverges() {
        var g = SeededGenerator(seed: 9)
        let values = (0..<300).map { _ in -100 + 80 * (g.nextUnit() - 0.5) }
        let a = MonteCarloSimulator.run(input(context(values), horizon: 60, seed: 5))
        let b = MonteCarloSimulator.run(input(context(values), horizon: 60, seed: 5))
        XCTAssertEqual(a.endBalances, b.endBalances)
        XCTAssertTrue(a.report.converged)
        XCTAssertGreaterThanOrEqual(a.report.paths, 1000)
        XCTAssertLessThanOrEqual(a.report.batches.suffix(3).map(\.relativeChange).max()!, 0.005)
        // Mean daily net ≈ −100 → mean end ≈ 1000 − 6000.
        XCTAssertEqual(Stats.mean(a.endBalances), -5000, accuracy: 300)
        XCTAssertGreaterThan(a.p90.last!, a.p10.last!)
        XCTAssertEqual(a.report.probabilityBelowZero, 1, accuracy: 0.01)
        XCTAssertEqual(a.report.histogramCounts.reduce(0, +), a.report.paths)
    }
}

final class ForecastEngineTests: XCTestCase {
    func snapshot(_ w: SyntheticWallet = .make()) throws -> LedgerSnapshot {
        let r = try WalletCSVImporter.importText(w.csv(), options: WalletImportOptions(timeZone: SyntheticWallet.timeZone))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(r, into: &snap, importID: "t")
        return snap
    }

    func fastRequest(horizon: Int = 60, origin: Int? = nil) -> ForecastRequest {
        ForecastRequest(scope: .netWorth, horizonDays: horizon, lookbackDays: 365, origin: origin, backtestFolds: 4, backtestStep: 30,
                        monteCarloBatch: 250, monteCarloMaxPaths: 6000)
    }

    func testEndToEndStructure() throws {
        let snap = try snapshot()
        let now = SyntheticWallet.instant(SyntheticWallet.lastDay, 23, 0)
        let f = try XCTUnwrap(ForecastEngine.run(snapshot: snap, request: fastRequest(), now: now))
        XCTAssertEqual(f.points.count, 60)
        XCTAssertEqual(f.origin, SyntheticWallet.lastDay.dayNumber)
        let balances = LedgerMerger.referenceBalances(snap)
        XCTAssertEqual(f.startBalance, balances.values.reduce(0, +), accuracy: 0.01)
        XCTAssertEqual(f.models.map(\.finalWeight).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(f.models.map(\.priorWeight).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(f.consensus.converged)
        XCTAssertTrue(f.monteCarlo.converged)
        XCTAssertTrue(f.points.allSatisfy { $0.lower <= $0.center + 1e-9 && $0.center <= $0.upper + 1e-9 })
        XCTAssertTrue(f.points.allSatisfy { $0.center.isFinite && $0.lower.isFinite && $0.upper.isFinite })
        XCTAssertEqual(f.history.last?.balance ?? .nan, f.startBalance, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(f.calibration.folds, 3)
        XCTAssertTrue(f.models.contains { $0.id == "weekday" })
        XCTAssertFalse(f.steps.isEmpty)
        XCTAssertFalse(f.streams.isEmpty)
        // Salary paydays appear as scheduled jumps.
        let jan9 = CivilDate(year: 2026, month: 1, day: 9).dayNumber
        XCTAssertEqual(f.points.first { $0.day == jan9 }!.scheduled, 23_000, accuracy: 1e-6)
    }

    func testNoLookAhead() throws {
        var w = SyntheticWallet.make()
        let origin = CivilDate(year: 2025, month: 10, day: 31).dayNumber
        let base = ForecastEngine.run(snapshot: try snapshot(w), request: fastRequest(origin: origin))!
        // A huge expense after the origin must not change anything computed at the origin.
        w.records.append(.init(account: "Wallet Main", category: "Shopping", currency: "PHP", amount: -500_000, ref: -500_000, note: "future",
                               date: SyntheticWallet.instant(CivilDate(year: 2025, month: 12, day: 20), 10, 0), transfer: false, labels: []))
        let again = ForecastEngine.run(snapshot: try snapshot(w), request: fastRequest(origin: origin))!
        XCTAssertEqual(base.startBalance, again.startBalance, accuracy: 1e-9)
        XCTAssertEqual(base.points.map(\.center), again.points.map(\.center))
        XCTAssertEqual(base.models.map(\.mae), again.models.map(\.mae))
    }

    func testOutOfSampleAccuracyOnSyntheticData() throws {
        let snap = try snapshot()
        let origin = CivilDate(year: 2025, month: 9, day: 30).dayNumber
        let f = ForecastEngine.run(snapshot: snap, request: fastRequest(horizon: 60, origin: origin))!
        let clock = DayClock(timeZone: SyntheticWallet.timeZone)
        let flows = DailyFlows.build(transactions: snap.transactions, accountIDs: nil, clock: clock)
        let actualEnd = f.startBalance + (1...60).reduce(0.0) { $0 + flows.net(flows.index(of: origin + $1)!) }
        let error = abs(f.points.last!.center - actualEnd)
        // The synthetic ledger has quarterly 10k one-sided transfers that no model can time exactly;
        // the 60-day forecast must still land within 12k of reality (≈ 7% of two months' turnover).
        XCTAssertLessThan(error, 12_000, "center \(f.points.last!.center) actual \(actualEnd)")
        XCTAssertTrue(actualEnd >= f.points.last!.lower && actualEnd <= f.points.last!.upper)
        // The best model should beat the naive 90-day average in backtests.
        let best = f.models.compactMap { $0.mae.isFinite ? $0.mae : nil }.min()!
        let naive = f.models.first { $0.id == ModelCatalog.benchmarkID }!.mae
        XCTAssertLessThanOrEqual(best, naive)
    }

    func testScenarioPlannedPaymentsInterestAndGoals() throws {
        var snap = try snapshot()
        let origin = SyntheticWallet.lastDay.dayNumber
        let base = ForecastEngine.run(snapshot: snap, request: fastRequest())!

        // 10% less spending raises the end balance by ~10% of expected spending.
        var req = fastRequest()
        req.scenario.spendingChange = -0.1
        let frugal = ForecastEngine.run(snapshot: snap, request: req)!
        let gain = frugal.points.last!.center - base.points.last!.center
        XCTAssertEqual(gain, 0.1 * base.expectedExpense, accuracy: 0.02 * base.expectedExpense)

        // A planned bill appears exactly on its day.
        let bill = PlannedPayment(name: "Insurance", amount: -12_000, category: "Insurances",
                                  start: CivilDate(dayNumber: origin + 20), recurrence: .once)
        snap.plannedPayments = [bill]
        let withBill = ForecastEngine.run(snapshot: snap, request: fastRequest())!
        XCTAssertEqual(withBill.points.last!.center - base.points.last!.center, -12_000, accuracy: 1e-6)
        XCTAssertEqual(withBill.points[19].scheduled - base.points[19].scheduled, -12_000, accuracy: 1e-6)

        // Interest on City Bank adds accrued interest to the path.
        snap.plannedPayments = []
        let bankIdx = snap.accounts.firstIndex { $0.name == "City Bank" }!
        snap.accounts[bankIdx].interest = InterestConfig(periods: [InterestRatePeriod(start: CivilDate(year: 2025, month: 1, day: 1), annualRatePercent: 5)])
        let withInterest = ForecastEngine.run(snapshot: snap, request: fastRequest())!
        let proj = try XCTUnwrap(withInterest.interest.first)
        XCTAssertGreaterThan(proj.totalNet, 0)
        XCTAssertEqual(withInterest.points.last!.center - base.points.last!.center, proj.schedule.reduce(0) { $0 + $1.credited }, accuracy: 1)

        // Goals.
        snap.accounts[bankIdx].interest = nil
        let reachable = base.startBalance + 0.5 * (base.points.last!.center - base.startBalance)
        snap.goals = [SavingsGoal(name: "Emergency fund", target: Decimal(reachable), targetDate: CivilDate(dayNumber: origin + 59))]
        let g = ForecastEngine.run(snapshot: snap, request: fastRequest())!.goals[0]
        XCTAssertNotNil(g.expectedDay)
        XCTAssertGreaterThan(g.probabilityByTargetDate ?? 0, 0.5)
    }

    func testSavingsRateProjectionIsSane() throws {
        let f = ForecastEngine.run(snapshot: try snapshot(), request: fastRequest())!
        XCTAssertEqual(f.savingsRate.count, 60)
        for p in f.savingsRate.suffix(30) {
            let sr = try XCTUnwrap(p.rolling30)
            XCTAssertTrue(sr > -1 && sr < 1)
        }
    }
}
