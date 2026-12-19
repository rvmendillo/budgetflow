import XCTest
@testable import BudgetFlowCore

final class MoneyReportTests: XCTestCase {
    let tz = TimeZone(identifier: "Asia/Manila")!
    lazy var clock = DayClock(timeZone: tz)
    let today = CivilDate(year: 2026, month: 11, day: 20).dayNumber

    /// Builder for hand-made ledgers. Day offsets are relative to `today`.
    struct Ledger {
        var snap = LedgerSnapshot()
        var n = 0
        let clock: DayClock
        let today: Int
        init(clock: DayClock, today: Int) {
            self.clock = clock; self.today = today
            snap.settings.timeZoneID = "Asia/Manila"
            snap.accounts = [FinanceAccount(id: "bank", name: "Bank", kind: .bank, currency: "PHP", openingBalance: 50_000)]
        }
        mutating func add(_ day: Int, _ amount: Double, _ category: String, payee: String = "") {
            n += 1
            let d = Decimal(amount)
            snap.transactions.append(LedgerTransaction(id: "t\(n)", accountID: "bank", date: clock.noon(day), amount: d, currency: "PHP",
                                                       refAmount: d, category: category, payee: payee, source: .manual))
        }
        /// 12 months of salary on the 15th and 30th plus steady daily spending.
        mutating func baseline(salary: Double = 30_000, daily: Double = 1_200, rng: inout SplitMix) {
            for d in (today - 365)...today {
                let c = CivilDate(dayNumber: d)
                if c.day == 15 || c.day == 30 { add(d, salary, "Salary", payee: "Employer") }
                add(d, -(daily * (0.9 + 0.2 * rng.next())), "Groceries")
            }
        }
        func report(budgets: [BudgetStatus] = [], forecast: ForecastBrief? = nil, period: MoneyReportEngine.Period = .thisMonth) -> MoneyReport {
            let now = clock.noon(today)
            let r = AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: now)
            let rev = ReviewEngine.review(snapshot: snap, report: r, budgets: budgets, today: today, now: now)
            return MoneyReportEngine.build(snapshot: snap, report: r, review: rev, budgets: budgets, forecast: forecast, period: period, today: today)
        }
    }

    struct SplitMix {
        var s: UInt64
        mutating func next() -> Double {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }

    func ids(_ r: MoneyReport) -> Set<String> { Set(r.allFindings.map(\.id)) }

    func testQuietLedgerHasNoSpuriousWarnings() {
        var rng = SplitMix(s: 1)
        var l = Ledger(clock: clock, today: today)
        l.baseline(rng: &rng)
        let r = l.report()
        let f = ids(r)
        for bad in ["sp.payday", "sp.creep", "sp.small", "big.pace", "dq.stale", "dq.unsorted", "safe.zero"] {
            XCTAssertFalse(f.contains(bad), "\(bad) fired on a quiet ledger")
        }
        XCTAssertTrue(f.contains("big.kept"))
        XCTAssertTrue(f.contains("inc.steady"))
        XCTAssertEqual(r.headline.count, 3)
    }

    func testPaydaySpikeDetected() {
        var rng = SplitMix(s: 2)
        var l = Ledger(clock: clock, today: today)
        l.baseline(rng: &rng)
        for d in (today - 180)...today where [15, 30].contains(CivilDate(dayNumber: d).day) {
            for k in 0...2 { l.add(d + k, -2_500, "Shopping") }
        }
        let r = l.report()
        XCTAssertTrue(ids(r).contains("sp.payday"))
        XCTAssertTrue(r.actions.contains { $0.id == "act.payday" })
    }

    func testSubscriptionPriceRise() {
        var rng = SplitMix(s: 3)
        var l = Ledger(clock: clock, today: today)
        l.baseline(rng: &rng)
        for i in 0..<8 {
            let day = CivilDate(dayNumber: today).adding(months: -7 + i)
            l.add(CivilDate(year: day.year, month: day.month, day: 5).dayNumber, i == 7 ? -649 : -549, "Streaming", payee: "StreamCo")
        }
        let r = l.report()
        XCTAssertTrue(r.allFindings.contains { $0.id.hasPrefix("bills.up.") }, "\(ids(r))")
    }

    func testSpendingCreepAndThinSafetyNet() {
        var rng = SplitMix(s: 4)
        var l = Ledger(clock: clock, today: today)
        l.snap.accounts[0].openingBalance = -500_000
        l.baseline(rng: &rng)
        let start = CivilDate(dayNumber: today)
        for (k, extra) in [(-3, 3_000.0), (-2, 9_000.0), (-1, 16_000.0)] {
            let m = start.adding(months: k)
            for d in 0..<10 { l.add(CivilDate(year: m.year, month: m.month, day: 2 + d).dayNumber, -extra / 10, "Dining") }
        }
        let r = l.report()
        XCTAssertTrue(ids(r).contains("sp.creep"), "\(ids(r))")
        let ef = r.allFindings.first { $0.id == "safe.ef" }
        XCTAssertEqual(ef?.tone, .alert)
        XCTAssertTrue(r.actions.contains { $0.id == "act.ef" })
    }

    func testGoalsBudgetsStaleAndForecast() {
        var rng = SplitMix(s: 5)
        var l = Ledger(clock: clock, today: today)
        l.baseline(rng: &rng)
        l.snap.goals = [SavingsGoal(name: "Trip", target: 10_000_000, targetDate: CivilDate(dayNumber: today + 200), accountIDs: ["bank"])]
        l.snap.budgets = [Budget(name: "Food", categories: ["Groceries"], limit: 1_000)]
        let st = l.snap.budgets.map { PlanningEngine.budgetStatus($0, snapshot: l.snap, today: today) }
        let fc = ForecastBrief(horizonDays: 90, expectedEnd: -2_000, lowEnd: -40_000, highEnd: 30_000, lowestExpected: -5_000,
                               lowestDay: today + 40, chanceBelowZero: 0.4)
        let r = l.report(budgets: st, forecast: fc)
        let f = ids(r)
        XCTAssertTrue(f.contains("plan.g.\(l.snap.goals[0].id)"))
        XCTAssertTrue(f.contains { $0.hasPrefix("plan.b.") && $0 != "plan.b.ok" })
        XCTAssertTrue(f.contains("safe.zero"))
        XCTAssertTrue(f.contains("fut.forecast"))
        XCTAssertEqual(r.tone, .alert)

        // Stale data.
        var s = Ledger(clock: clock, today: today)
        s.add(today - 40, 30_000, "Salary"); s.add(today - 39, -500, "Food")
        XCTAssertTrue(ids(s.report()).contains("dq.stale"))
    }

    func testActionsRankedAndCapped() {
        var rng = SplitMix(s: 6)
        var l = Ledger(clock: clock, today: today)
        l.snap.accounts[0].openingBalance = -400_000
        l.baseline(rng: &rng)
        for d in (today - 180)...today where [15, 30].contains(CivilDate(dayNumber: d).day) { l.add(d + 1, -6_000, "Shopping") }
        for d in (today - 60)...today { for _ in 0..<2 { l.add(d, -150, "Coffee") } }
        let r = l.report()
        XCTAssertLessThanOrEqual(r.actions.count, 5)
        XCTAssertGreaterThanOrEqual(r.actions.count, 2)
        let ranks = r.actions.map(\.rank)
        XCTAssertEqual(ranks, ranks.sorted(by: >))
        XCTAssertTrue(r.actions.allSatisfy { $0.monthlyImpact > 0 })
    }

    func testSampleWalletReadableAndExplained() throws {
        let last = CivilDate(year: 2026, month: 11, day: 27)
        let imp = try WalletCSVImporter.importText(SampleWallet.csv(endingOn: last, timeZone: tz), options: WalletImportOptions(timeZone: tz))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(imp, into: &snap, importID: "sample")
        SampleWallet.applySampleOpeningBalances(&snap)
        let now = clock.noon(last.dayNumber)
        let rep = AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: now)
        let rev = ReviewEngine.review(snapshot: snap, report: rep, budgets: [], today: last.dayNumber, now: now)
        for p in MoneyReportEngine.Period.allCases {
            let r = MoneyReportEngine.build(snapshot: snap, report: rep, review: rev, budgets: [], forecast: nil, period: p, today: last.dayNumber)
            XCTAssertGreaterThanOrEqual(r.sections.count, 4, "\(p)")
            XCTAssertFalse(r.verdict.isEmpty)
            XCTAssertTrue(r.shareText().contains(r.verdict))
            let banned = ["coefficient", "volatility", "variance", "percentile", "regression", "stochastic", "median"]
            for f in r.allFindings {
                for text in [f.plain, f.because, f.title] {
                    for sentence in text.split(whereSeparator: { ".!?".contains($0) }) {
                        let words = sentence.split(separator: " ").count
                        XCTAssertLessThanOrEqual(words, 30, "long sentence in \(f.id): \(sentence)")
                    }
                    for b in banned { XCTAssertFalse(text.lowercased().contains(b), "jargon '\(b)' in \(f.id)") }
                }
                let words = f.plain.split(separator: " ").count
                let sentences = max(1, f.plain.split(whereSeparator: { ".!?".contains($0) }).count)
                XCTAssertLessThanOrEqual(Double(words) / Double(sentences), 20, f.id)
            }
            for n in r.headline + r.allFindings.flatMap(\.numbers) {
                XCTAssertFalse(n.meaning.isEmpty); XCTAssertFalse(n.howCalculated.isEmpty)
                XCTAssertFalse(n.goodRange.isEmpty); XCTAssertFalse(n.yourStatus.isEmpty)
            }
        }
    }

    func testEmptyLedger() {
        let l = Ledger(clock: clock, today: today)
        let r = l.report()
        XCTAssertTrue(r.verdict.contains("Not enough"))
        XCTAssertTrue(r.actions.isEmpty)
    }

    func testPlainFormat() {
        XCTAssertEqual(PlainFormat.money(12_345, symbol: "₱"), "₱12,300")
        XCTAssertEqual(PlainFormat.money(-1_234, symbol: "₱"), "−₱1,230")
        XCTAssertEqual(PlainFormat.money(349, symbol: "₱"), "₱349")
        XCTAssertEqual(PlainFormat.months(0.5), "about 2 weeks")
        XCTAssertEqual(PlainFormat.months(2.4), "about 2.5 months")
        XCTAssertEqual(PlainFormat.months(3), "about 3 months")
        XCTAssertEqual(PlainFormat.percent(0.183), "18%")
        XCTAssertNotNil(NumberGlossary.entries["netWorth"])
    }
}

final class MoneyReportGapTests: XCTestCase {
    func testUnsortedUsesWalletIDs() {
        var st = LedgerSettings()
        st.walletCategoryIDs = ["Misc": "5c5c4e23-00c8-8000-8000-000000000000", "Other": "abc"]
        XCTAssertTrue(MoneyReportEngine.isUnsorted("Misc", st), "fixed Wallet id wins over the name")
        XCTAssertFalse(MoneyReportEngine.isUnsorted("Other", st), "a real Wallet category named Other is sorted")
        XCTAssertTrue(MoneyReportEngine.isUnsorted("", LedgerSettings()))
        XCTAssertFalse(MoneyReportEngine.isUnsorted("Groceries", LedgerSettings()))
    }

    func testGoalUsesReferenceCurrency() {
        let tz = TimeZone(identifier: "Asia/Manila")!
        let clock = DayClock(timeZone: tz)
        let today = CivilDate(year: 2026, month: 11, day: 20).dayNumber
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        var usd = FinanceAccount(id: "usd", name: "USD", kind: .savings, currency: "USD", openingBalance: 100)
        usd.referenceRateOverride = 58
        snap.accounts = [usd]
        snap.transactions = [LedgerTransaction(id: "x", accountID: "usd", date: clock.noon(today - 5), amount: -1, currency: "USD",
                                               refAmount: -58, category: "Food", source: .manual)]
        snap.goals = [SavingsGoal(name: "Fund", target: 5_800, accountIDs: ["usd"])]
        let now = clock.noon(today)
        let r = AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: now)
        let m = MoneyReportEngine.build(snapshot: snap, report: r, review: nil, budgets: [], forecast: nil, today: today)
        let g = m.allFindings.first { $0.id == "plan.g.\(snap.goals[0].id)" }
        XCTAssertNotNil(g)
        XCTAssertTrue(g!.plain.contains("₱5,740 of ₱5,800"), g!.plain)
    }
}
