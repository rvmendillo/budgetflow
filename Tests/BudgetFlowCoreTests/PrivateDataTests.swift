import XCTest
@testable import BudgetFlowCore

/// Optional checks against a real Wallet export that never leaves the developer's machine.
/// Put the export at `Tests/Fixtures/private/wallet_records.csv` plus an `expected.json` computed by an
/// independent script (see scripts/expected_from_csv.py). Both paths are git-ignored; without them these
/// tests are skipped.
final class PrivateDataTests: XCTestCase {
    struct Expected: Decodable {
        let rowCount: Int
        let totalRef: Double
        let regularIncome: Double
        let regularExpense: Double
        let transferLegs: Int
        let pairs: Int
        let externalLegs: Int
        let accounts: [String: Double]
        let firstDayLocal: String
        let lastDayLocal: String
        let distinctDays: Int
        let dayNet: [String: Double]
        let referenceCurrency: String
        let fxWarnings: Int
    }

    static var fixtureDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["BUDGETFLOW_PRIVATE_FIXTURES"] {
            return URL(fileURLWithPath: env)
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/private")
    }

    func load() throws -> (Data, Expected) {
        let dir = PrivateDataTests.fixtureDirectory
        let csv = dir.appendingPathComponent("wallet_records.csv")
        let exp = dir.appendingPathComponent("expected.json")
        guard FileManager.default.fileExists(atPath: csv.path), FileManager.default.fileExists(atPath: exp.path) else {
            throw XCTSkip("No private Wallet export in \(dir.path)")
        }
        return (try Data(contentsOf: csv), try JSONDecoder().decode(Expected.self, from: Data(contentsOf: exp)))
    }

    func testRealExportMatchesIndependentComputation() throws {
        let (data, expected) = try load()
        let tz = TimeZone(identifier: "Asia/Manila")!
        let result = try WalletCSVImporter.importFile(data: data, options: WalletImportOptions(timeZone: tz))
        XCTAssertEqual(result.records.count, expected.rowCount)
        XCTAssertEqual(result.skipped.count, 0)
        XCTAssertEqual(result.referenceCurrency, expected.referenceCurrency)
        XCTAssertEqual(result.records.filter(\.fxWarning).count, expected.fxWarnings)
        XCTAssertEqual(result.records.reduce(0.0) { $0 + $1.refAmount.doubleValue }, expected.totalRef, accuracy: 0.005)

        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        let merge = LedgerMerger.mergeImport(result, into: &snap, importID: "private")
        XCTAssertEqual(merge.inserted, expected.rowCount)
        XCTAssertEqual(snap.transactions.count, expected.rowCount)

        let regular = snap.transactions.filter { $0.flowClass == .income || $0.flowClass == .expense }
        XCTAssertEqual(regular.filter { $0.refAmount > 0 }.reduce(0.0) { $0 + $1.refValue }, expected.regularIncome, accuracy: 0.005)
        XCTAssertEqual(regular.filter { $0.refAmount < 0 }.reduce(0.0) { $0 - $1.refValue }, expected.regularExpense, accuracy: 0.005)
        let transfers = snap.transactions.filter(\.isTransfer)
        XCTAssertEqual(transfers.count, expected.transferLegs)
        XCTAssertEqual(Set(transfers.compactMap(\.transferPairID)).count, expected.pairs)
        XCTAssertEqual(transfers.filter { $0.transferPairID == nil }.count, expected.externalLegs)

        let native = LedgerMerger.balances(snap)
        for (name, value) in expected.accounts {
            let account = try XCTUnwrap(snap.accounts.first { $0.name == name }, name)
            XCTAssertEqual(native[account.id]!.doubleValue, value, accuracy: 0.005, name)
        }

        let clock = DayClock(timeZone: tz)
        let days = Set(snap.transactions.map { clock.dayNumber(for: $0.date) })
        XCTAssertEqual(days.count, expected.distinctDays)
        XCTAssertEqual(CivilDate(dayNumber: days.min()!).iso, expected.firstDayLocal)
        XCTAssertEqual(CivilDate(dayNumber: days.max()!).iso, expected.lastDayLocal)
        var net: [String: Double] = [:]
        for t in snap.transactions { net[CivilDate(dayNumber: clock.dayNumber(for: t.date)).iso, default: 0] += t.refValue }
        for (day, value) in expected.dayNet {
            XCTAssertEqual(net[day] ?? .nan, value, accuracy: 0.005, day)
        }

        // Re-import is a no-op.
        let again = LedgerMerger.mergeImport(result, into: &snap, importID: "private-2")
        XCTAssertEqual(again.inserted, 0)
        XCTAssertEqual(again.removed, 0)
        XCTAssertEqual(again.updated, 0)
    }
}

extension PrivateDataTests {
    static var scope: ForecastScope {
        switch ProcessInfo.processInfo.environment["BUDGETFLOW_SCOPE"] {
        case "everyday": return .everyday
        case "liquid": return .liquid
        default: return .netWorth
        }
    }

    /// Loads the private export into a snapshot (skips when absent).
    func privateSnapshot() throws -> LedgerSnapshot {
        let (data, _) = try load()
        let result = try WalletCSVImporter.importFile(data: data, options: WalletImportOptions(timeZone: TimeZone(identifier: "Asia/Manila")!))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(result, into: &snap, importID: "private")
        return snap
    }

    func testRealInsightsAreSane() throws {
        let snap = try privateSnapshot()
        let report = AnalyticsEngine.report(snapshot: snap, scope: .everyday, now: Date(timeIntervalSince1970: 1_795_800_000))
        XCTAssertFalse(report.months.isEmpty)
        XCTAssertFalse(report.recurring.isEmpty)
        if ProcessInfo.processInfo.environment["BUDGETFLOW_VERBOSE"] != nil {
            for s in report.recurring {
                print("STREAM", s.direction, s.category, s.cadence.title, String(format: "%.2f", s.typicalAmount), "hit", String(format: "%.2f", s.hitRate),
                      "active", s.isActive, "shift", s.weekendShift, "peaks", s.annualPeaks, "n", s.occurrenceDays.count,
                      "last", CivilDate(dayNumber: s.lastDay).iso)
            }
            for m in report.months.suffix(6) { print("MONTH", m.month.monthKey, Int(m.income), Int(m.expense), m.savingsRate.map { String(format: "%.3f", $0) } ?? "-") }
            print("LARGE", report.largeExpenses.prefix(5).map { "\(CivilDate(dayNumber: $0.day).iso) \($0.category) \($0.amount)" })
            print("RUNWAY", report.runway, "SR30", report.last30SavingsRate ?? .nan, "recShare", report.recurringIncomeShare ?? .nan)
        }
    }
}

extension PrivateDataTests {
    func testRealForecastRunsAndIsCalibrated() throws {
        let snap = try privateSnapshot()
        let verbose = ProcessInfo.processInfo.environment["BUDGETFLOW_VERBOSE"] != nil
        for horizon in [30, 90, 365] {
            let started = Date()
            let f = try XCTUnwrap(ForecastEngine.run(snapshot: snap, request: ForecastRequest(scope: PrivateDataTests.scope, horizonDays: horizon),
                                                     now: Date(timeIntervalSince1970: 1_795_800_000)))
            let elapsed = Date().timeIntervalSince(started)
            XCTAssertEqual(f.points.count, horizon)
            XCTAssertTrue(f.consensus.converged)
            XCTAssertTrue(f.points.allSatisfy { $0.center.isFinite && $0.lower <= $0.center && $0.center <= $0.upper })
            XCTAssertEqual(f.models.map(\.finalWeight).reduce(0, +), 1, accuracy: 1e-9)
            if verbose {
                print("=== horizon \(horizon) in \(String(format: "%.2f", elapsed))s origin \(CivilDate(dayNumber: f.origin).iso) B0 \(Int(f.startBalance))")
                for m in f.models {
                    print("MODEL", m.id.padding(toLength: 8, withPad: " ", startingAt: 0), "MAE", Int(m.mae.isFinite ? m.mae : -1),
                          "bias", Int(m.bias.isFinite ? m.bias : 0), "skill", m.skill.map { String(format: "%.2f", $0) } ?? "-",
                          "w0", String(format: "%.3f", m.priorWeight), "w", String(format: "%.3f", m.finalWeight), "total", Int(m.horizonTotal))
                }
                print("CONSENSUS iters", f.consensus.iterations.count - 1, "scale", Int(f.consensus.scale), "c", Int(f.consensus.finalConsensus),
                      "agree", String(format: "%.2f", f.consensus.agreement))
                print("MC paths", f.monteCarlo.paths, "converged", f.monteCarlo.converged, "P(<0)", f.monteCarlo.probabilityBelowZero)
                print("CAL folds", f.calibration.folds, "raw", f.calibration.rawCoverage ?? -1, "kappa", f.calibration.scale, "cal", f.calibration.calibratedCoverage ?? -1)
                print("END center", Int(f.points.last!.center), "band", Int(f.points.last!.lower), Int(f.points.last!.upper), "income", Int(f.expectedIncome), "expense", Int(f.expectedExpense))
                print("WARN", f.warnings)
            }
        }
    }

    /// Hold out the last 90 days, forecast them, and compare with what actually happened.
    func testRealHoldoutAccuracy() throws {
        let snap = try privateSnapshot()
        let clock = DayClock(timeZone: TimeZone(identifier: "Asia/Manila")!)
        let ids = ScopeResolver.accountIDs(PrivateDataTests.scope, in: snap)
        let flows = DailyFlows.build(transactions: snap.transactions.filter { ids.contains($0.accountID) }, accountIDs: nil, clock: clock)
        for h in [30, 60, 90] {
            let origin = flows.lastDay - h
            let f = try XCTUnwrap(ForecastEngine.run(snapshot: snap, request: ForecastRequest(scope: PrivateDataTests.scope, horizonDays: h, origin: origin)))
            var actual = f.startBalance
            for d in (origin + 1)...(origin + h) { if let j = flows.index(of: d) { actual += flows.net(j) } }
            let p = f.points.last!
            if ProcessInfo.processInfo.environment["BUDGETFLOW_VERBOSE"] != nil {
                let naive = f.models.first { $0.id == "recent" }!.horizonTotal + f.startBalance
                let bias = f.steps.first { $0.title.hasPrefix("5b") }!.values
                print("HOLDOUT bias", bias.map { "\($0.label)=\(Int($0.value * 1000) / 1000)" })
                print("HOLDOUT h=\(h) origin \(CivilDate(dayNumber: origin).iso) actual \(Int(actual)) center \(Int(p.center)) [\(Int(p.lower)), \(Int(p.upper))] err \(Int(p.center - actual)) naive err \(Int(naive - actual))")
            }
            XCTAssertTrue(p.center.isFinite)
        }
    }
}

extension PrivateDataTests {
    func testDebugHoldoutOrigin() throws {
        guard ProcessInfo.processInfo.environment["BUDGETFLOW_DEBUG_ORIGIN"] != nil else { throw XCTSkip("debug only") }
        let snap = try privateSnapshot()
        let clock = DayClock(timeZone: TimeZone(identifier: "Asia/Manila")!)
        let ids = ScopeResolver.accountIDs(PrivateDataTests.scope, in: snap)
        let flows = DailyFlows.build(transactions: snap.transactions.filter { ids.contains($0.accountID) }, accountIDs: nil, clock: clock)
        let origin = flows.lastDay - 90
        let f = try XCTUnwrap(ForecastEngine.run(snapshot: snap, request: ForecastRequest(scope: PrivateDataTests.scope, horizonDays: 90, origin: origin)))
        print("B0", Int(f.startBalance))
        for s in f.steps { print("STEP", s.title, s.values.map { "\($0.label)=\(String(format: "%.1f", $0.value))" }.joined(separator: " | ")) }
        // Trailing-year and next-90 actual decomposition.
        let past = flows.slice(from: origin - 364, to: origin)
        let next = flows.slice(from: origin + 1, to: origin + 90)
        print("PAST365 income", Int(Stats.sum(past.income)), "expense", Int(Stats.sum(past.expense)), "transfer", Int(Stats.sum(past.transfer)), "adj", Int(Stats.sum(past.adjustment)))
        print("NEXT90 income", Int(Stats.sum(next.income)), "expense", Int(Stats.sum(next.expense)), "transfer", Int(Stats.sum(next.transfer)), "adj", Int(Stats.sum(next.adjustment)))
        for s in f.streams { print("STREAM", s.title, s.cadence.title, Int(s.typicalAmount), s.direction) }
    }
}
