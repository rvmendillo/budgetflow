import XCTest
@testable import BudgetFlowCore

final class MLModelsTests: XCTestCase {
    let first = CivilDate(year: 2024, month: 1, day: 1).dayNumber
    let ml: [ForecastModel] = [RidgeModel(), GradientBoostingModel(), RandomForestModel(), KNNAnalogModel(), MLPModel()]

    func context(_ values: [Double]) -> ModelContext {
        ModelContext(origin: first + values.count - 1, firstDay: first, net: values,
                     resIncome: values.map { max(0, $0) }, resExpense: values.map { max(0, -$0) },
                     other: Array(repeating: 0, count: values.count), recurringDaily: Array(repeating: 0, count: values.count),
                     longNet: values, longFirstDay: first, streams: [])
    }

    /// Weekday spending + paydays on the 15th and the last day of the month + noise.
    func patterned(_ days: Int, seed: UInt64 = 1) -> [Double] {
        var g = SeededGenerator(seed: seed)
        return (0..<days).map { i in
            let c = CivilDate(dayNumber: first + i)
            let next = CivilDate(dayNumber: first + i + 1)
            var v = c.weekday == 7 ? -900.0 : (c.weekday == 1 ? -600 : -200)
            if c.day == 15 || next.day == 1 { v += 6000 }
            return v + 100 * (g.nextUnit() - 0.5)
        }
    }

    func testMLModelsBeatRecentMeanOnPatternedSeries() {
        let all = patterned(460)
        let train = Array(all.prefix(400)), test = Array(all.suffix(60))
        let ctx = context(train)
        let baseline = RecentMeanModel().run(ctx, horizon: 60)!.daily
        let baseMAE = Stats.mean(zip(baseline, test).map { abs($0 - $1) })
        for m in ml {
            let r = try! XCTUnwrap(m.run(ctx, horizon: 60), m.id)
            XCTAssertEqual(r.daily.count, 60)
            let mae = Stats.mean(zip(r.daily, test).map { abs($0 - $1) })
            XCTAssertLessThan(mae, baseMAE, "\(m.id) MAE \(mae) vs baseline \(baseMAE)")
        }
    }

    func testPureNoiseStaysNearMean() {
        var g = SeededGenerator(seed: 9)
        let xs = (0..<365).map { _ in -300 + 200 * (g.nextUnit() - 0.5) }
        let ctx = context(xs)
        for m in ml {
            let r = m.run(ctx, horizon: 30)!
            XCTAssertTrue(r.daily.allSatisfy(\.isFinite), m.id)
            XCTAssertEqual(Stats.mean(r.daily), -300, accuracy: 60, m.id)
            XCTAssertLessThan(r.daily.map { abs($0 + 300) }.max()!, 200, m.id)
        }
    }

    func testDeterministic() {
        let ctx = context(patterned(300))
        for m in ml { XCTAssertEqual(m.run(ctx, horizon: 30)!.daily, m.run(ctx, horizon: 30)!.daily, m.id) }
    }

    func testTooLittleHistoryReturnsNil() {
        let ctx = context(patterned(60))
        for m in ml { XCTAssertNil(m.run(ctx, horizon: 10), m.id) }
    }

    func testStackedWeightsNonNegativeAndNormalized() {
        // Column 0 tracks the truth, column 1 is anti-correlated noise.
        var g = SeededGenerator(seed: 4)
        let truth = (0..<40).map { Double($0) * 10 }
        let rows = truth.map { [$0 + (g.nextUnit() - 0.5), 400 - $0] }
        let w = Consensus.stackedWeights(predictions: rows, actual: truth)
        XCTAssertEqual(w.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(w.allSatisfy { $0 >= 0 })
        XCTAssertGreaterThan(w[0], 0.9)
    }

    func testRidgeSolverMatchesExactFit() {
        let x = (0..<50).map { i in [Double(i % 7), Double(i % 5)] }
        let y = x.map { 3 + 2 * $0[0] - $0[1] }
        let f = RidgeModel.fit(x, y, Array(repeating: 1, count: 50), alpha: 0)!
        XCTAssertEqual(f.b0, 3, accuracy: 1e-6)
        XCTAssertEqual(f.beta[0], 2, accuracy: 1e-6)
        XCTAssertEqual(f.beta[1], -1, accuracy: 1e-6)
    }
}

final class MLEngineTests: XCTestCase {
    func testEngineIncludesMLAndConverges() throws {
        let r = try WalletCSVImporter.importText(SyntheticWallet.make().csv(), options: WalletImportOptions(timeZone: SyntheticWallet.timeZone))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(r, into: &snap, importID: "t")
        let req = ForecastRequest(scope: .netWorth, horizonDays: 90, lookbackDays: 365, backtestFolds: 8, backtestStep: 30)
        let start = Date()
        let f = try XCTUnwrap(ForecastEngine.run(snapshot: snap, request: req, now: SyntheticWallet.instant(SyntheticWallet.lastDay, 23, 0)))
        let elapsed = Date().timeIntervalSince(start)
        print("Forecast with ML models: \(elapsed) s")
        #if !DEBUG
        // AC4: optimized builds (as shipped) finish one forecast with every model in under 2 s (3× slack on shared CI).
        XCTAssertLessThan(elapsed, 2.0 * (ProcessInfo.processInfo.environment["CI"] == nil ? 1 : 3))
        #endif
        let mlReports = f.models.filter { $0.family == Families.ml }
        XCTAssertEqual(mlReports.count, 5)
        XCTAssertTrue(mlReports.allSatisfy { $0.horizonTotal.isFinite })
        XCTAssertTrue(f.consensus.converged)
        XCTAssertEqual(f.models.map(\.priorWeight).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(f.steps.contains { $0.title.hasPrefix("4b") })
    }
}
