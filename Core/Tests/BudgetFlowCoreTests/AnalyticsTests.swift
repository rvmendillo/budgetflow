import XCTest
@testable import BudgetFlowCore

final class AnalyticsTests: XCTestCase {
    func syntheticSnapshot() throws -> (LedgerSnapshot, SyntheticWallet) {
        let w = SyntheticWallet.make()
        let r = try WalletCSVImporter.importText(w.csv(), options: WalletImportOptions(timeZone: SyntheticWallet.timeZone))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(r, into: &snap, importID: "t")
        return (snap, w)
    }

    func testDailyFlowsDecomposeBalanceChangesExactly() throws {
        let (snap, w) = try syntheticSnapshot()
        let clock = DayClock(timeZone: SyntheticWallet.timeZone)
        let all = DailyFlows.build(transactions: snap.transactions, accountIDs: nil, clock: clock)
        XCTAssertEqual(all.firstDay, SyntheticWallet.firstDay.dayNumber)
        XCTAssertEqual(all.lastDay, SyntheticWallet.lastDay.dayNumber)
        XCTAssertEqual(Stats.sum(all.netSeries), w.totalRef.doubleValue, accuracy: 0.001)
        XCTAssertEqual(Stats.sum(all.income), w.regularIncome.doubleValue, accuracy: 0.001)
        XCTAssertEqual(Stats.sum(all.expense), w.regularExpense.doubleValue, accuracy: 0.001)
        // Internal pairs cancel; only the 4 one-sided transfers of 10,000 remain.
        XCTAssertEqual(Stats.sum(all.transfer), 40_000, accuracy: 0.001)

        // Scope without the card: card payments now leave the scope, card spending is outside it.
        let cardID = snap.accounts.first { $0.name == "Card Gold" }!.id
        let noCard = Set(snap.accounts.map(\.id)).subtracting([cardID])
        let flows = DailyFlows.build(transactions: snap.transactions, accountIDs: noCard, clock: clock)
        XCTAssertEqual(Stats.sum(flows.transfer), 40_000 - 12 * 3000, accuracy: 0.001)
        let cardSpend = w.records.filter { $0.account == "Card Gold" && !$0.transfer }.reduce(0.0) { $0 - $1.ref.doubleValue }
        XCTAssertEqual(Stats.sum(flows.expense), w.regularExpense.doubleValue - cardSpend, accuracy: 0.001)

        let mid = flows.slice(from: SyntheticWallet.firstDay.dayNumber + 10, to: SyntheticWallet.firstDay.dayNumber + 19)
        XCTAssertEqual(mid.count, 10)
        XCTAssertEqual(mid.firstDay, SyntheticWallet.firstDay.dayNumber + 10)
        XCTAssertEqual(flows.slice(from: 0, to: 10).count, 0)
    }

    func testSavingsRateWindowsByHand() {
        // Spending 10/day; pay of 3000 on day 0 and 1500 on day 45 (each spread over its next 30 days).
        var f = DailyFlows(firstDay: 100, count: 120)
        for i in 0..<120 { f.expense[i] = 10 }
        f.income[0] = 3000
        f.income[45] = 1500
        let accrued = AnalyticsEngine.accruedIncome(f.income)
        XCTAssertEqual(accrued[0], 100); XCTAssertEqual(accrued[29], 100); XCTAssertEqual(accrued[30], 0)
        XCTAssertEqual(accrued[45], 50); XCTAssertEqual(accrued[74], 50); XCTAssertEqual(accrued[75], 0)
        let s = AnalyticsEngine.savingsRateSeries(f)
        XCTAssertEqual(s.count, 120)
        XCTAssertNil(s[57].rolling30)                                   // needs 29 days before the window
        XCTAssertEqual(s[74].rolling30!, (1500 - 300) / 1500.0, accuracy: 1e-12)
        XCTAssertNil(s[34].rolling7)
        XCTAssertEqual(s[50].rolling7!, (300 - 70) / 300.0, accuracy: 1e-12)  // days 44…50: 0 + 6 × 50
        XCTAssertEqual(s[118].rolling90!, (1600 - 900) / 1600.0, accuracy: 1e-12) // days 29…118: 100 + 30 × 50
        XCTAssertNil(s[119].rolling30)                                  // no pay accrued in days 90…119
        XCTAssertEqual(s[60].raw30!, (1500 - 300) / 1500.0, accuracy: 1e-12)  // plain window 31…60
        XCTAssertEqual(s[60].dailyNet, -10)
        XCTAssertNil(s[57].ewma)
        XCTAssertNotNil(s[60].ewma)
        // The 30-day series is the same function the forecast uses.
        let direct = AnalyticsEngine.paySmoothedRates(income: f.income, expense: f.expense)
        for i in 0..<120 { XCTAssertEqual(direct[i], s[i].rolling30, "\(i)") }
    }

    func testPaySmoothedRateByHand() {
        var f = DailyFlows(firstDay: 100, count: 70)
        for i in 0..<70 { f.expense[i] = 10 }
        f.income[10] = 3000
        f.income[50] = 600
        let s = AnalyticsEngine.paySmoothedRates(income: f.income, expense: f.expense)
        XCTAssertNil(s[57])
        // Day 60: income on day 10 is 50 days old → weight min(51, 9)/30; day 50 is 10 days old → weight 11/30.
        let accrued = 3000.0 * 9 / 30 + 600.0 * 11 / 30
        XCTAssertEqual(s[60]!, (accrued - 300) / accrued, accuracy: 1e-12)
        // A single income spread over its following 30 days adds up to the full amount.
        let weights = (0...58).map { Double(min($0 + 1, 59 - $0)) / 30 }
        XCTAssertEqual(weights.reduce(0, +), 30, accuracy: 1e-12)
    }

    func testPaySmoothedRateDoesNotJumpWithPaydayTiming() {
        // Semi-monthly pay on the 15th and the last day of each month, steady spending: 20% saved.
        let first = CivilDate(year: 2025, month: 1, day: 1).dayNumber
        var f = DailyFlows(firstDay: first, count: 365)
        for i in 0..<365 {
            let c = CivilDate(dayNumber: first + i)
            f.expense[i] = 800
            if c.day == 15 || c.day == CivilDate.daysInMonth(year: c.year, month: c.month) { f.income[i] = 365.0 * 800 / 24 / 0.8 }
        }
        let s = AnalyticsEngine.savingsRateSeries(f).dropFirst(120)
        let raw = s.compactMap(\.raw30), smooth = s.compactMap(\.rolling30)
        XCTAssertGreaterThan(raw.max()! - raw.min()!, 0.5, "raw 30-day windows swing with payday count")
        XCTAssertLessThan(smooth.max()! - smooth.min()!, 0.08, "pay-smoothed rate stays near 20%")
        XCTAssertEqual(Stats.mean(smooth), 0.2, accuracy: 0.02)
        let momentum = s.compactMap(\.ewma), ninety = s.compactMap(\.rolling90)
        XCTAssertLessThan(momentum.max()! - momentum.min()!, 0.1)
        XCTAssertLessThan(ninety.max()! - ninety.min()!, 0.05)
    }

    func testRecurringDetectionOnSyntheticLedger() throws {
        let (snap, _) = try syntheticSnapshot()
        let clock = DayClock(timeZone: SyntheticWallet.timeZone)
        let events = RecurringDetector.events(from: snap.transactions, clock: clock, accountIDs: nil)
        let asOf = SyntheticWallet.lastDay.dayNumber
        let streams = RecurringDetector.detect(events, asOf: asOf)
        func find(_ cat: String, _ anchor: Int) -> RecurringStream? {
            streams.first { $0.category == cat && $0.cadence == .monthly(anchorDay: anchor) }
        }
        let pay9 = try XCTUnwrap(find("Income", 9))
        let pay24 = try XCTUnwrap(find("Income", 24))
        let rent = try XCTUnwrap(find("Rent", 5))
        let internet = try XCTUnwrap(find("Internet", 15))
        XCTAssertEqual(pay9.typicalAmount, 23_000)
        XCTAssertEqual(pay24.typicalAmount, 20_000)
        XCTAssertEqual(pay9.direction, 1)
        XCTAssertEqual(rent.direction, -1)
        XCTAssertEqual(rent.typicalAmount, 8000)
        XCTAssertEqual(internet.typicalAmount, 1699)
        XCTAssertEqual(pay9.weekendShift, .previousBusinessDay)
        XCTAssertEqual(pay24.weekendShift, .previousBusinessDay)
        XCTAssertEqual(rent.weekendShift, .none)
        XCTAssertEqual(pay9.hitRate, 1)
        XCTAssertEqual(pay9.occurrenceDays.count, 12)
        XCTAssertTrue(pay9.isActive)
        let groceries = try XCTUnwrap(streams.first { $0.category == "Groceries" })
        XCTAssertEqual(groceries.cadence, .weekly(weekday: 7))
        // Everyday spending must not be mistaken for bills.
        XCTAssertFalse(streams.contains { $0.category == "Restaurant, fast-food" || $0.category == "Food & Drinks" || $0.category == "Transportation" })
        XCTAssertEqual(streams.count, 5, streams.map { "\($0.category) \($0.cadence.title)" }.joined(separator: ", "))

        // Next paydays apply the weekend rule: 2026-01-09 Fri, 2026-05-09 Sat → Fri 8th, 2026-08-09 Sun → Fri 7th.
        let next = pay9.nextOccurrences(after: asOf, through: CivilDate(year: 2026, month: 8, day: 31).dayNumber).map { CivilDate(dayNumber: $0).iso }
        XCTAssertEqual(next, ["2026-01-09", "2026-02-09", "2026-03-09", "2026-04-09", "2026-05-08", "2026-06-09", "2026-07-09", "2026-08-07"])
        let nextRent = rent.nextOccurrences(after: asOf, through: CivilDate(year: 2026, month: 2, day: 28).dayNumber).map { CivilDate(dayNumber: $0).iso }
        XCTAssertEqual(nextRent, ["2026-01-05", "2026-02-05"])
        XCTAssertEqual(groceries.nextOccurrences(after: asOf, through: asOf + 14).map { CivilDate(dayNumber: $0).weekday }, [7, 7])
        XCTAssertEqual(pay9.monthlyEquivalent, 23_000, accuracy: 1e-9)
    }

    func testNoLookAheadInDetection() throws {
        let (snap, _) = try syntheticSnapshot()
        let clock = DayClock(timeZone: SyntheticWallet.timeZone)
        let events = RecurringDetector.events(from: snap.transactions, clock: clock, accountIDs: nil)
        let asOf = CivilDate(year: 2025, month: 6, day: 30).dayNumber
        let streams = RecurringDetector.detect(events, asOf: asOf)
        for s in streams {
            XCTAssertTrue(s.occurrenceDays.allSatisfy { $0 <= asOf })
            XCTAssertLessThanOrEqual(s.lastDay, asOf)
        }
        XCTAssertNotNil(streams.first { $0.category == "Income" && $0.cadence == .monthly(anchorDay: 24) })
    }

    func testAnnualPeakIsLearned() {
        // Pay on the 24th: 20,000 normally, 60,000 every November (13th-month pay), for 2 years.
        var events: [FlowEvent] = []
        var c = CivilDate(year: 2024, month: 1, day: 24)
        while c <= CivilDate(year: 2025, month: 12, day: 24) {
            events.append(FlowEvent(id: c.iso, day: c.dayNumber, amount: c.month == 11 ? 60_000 : 20_000, category: "Income"))
            c = c.adding(months: 1)
        }
        let s = RecurringDetector.detect(events, asOf: CivilDate(year: 2025, month: 12, day: 31).dayNumber,
                                         options: { var o = RecurringDetector.Options(); o.lookbackDays = 800; return o }())
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].typicalAmount, 20_000)
        XCTAssertEqual(s[0].annualPeaks[11], 60_000)
        XCTAssertEqual(s[0].expectedAmount(month: 11), 60_000)
        XCTAssertEqual(s[0].expectedAmount(month: 10), 20_000)
    }

    func testReportAndCategories() throws {
        let (snap, w) = try syntheticSnapshot()
        let now = SyntheticWallet.instant(SyntheticWallet.lastDay.adding(days: 2), 12, 0)
        let r = AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: now)
        XCTAssertEqual(r.months.count, 12)
        XCTAssertEqual(r.dataAgeDays, 2)
        XCTAssertEqual(r.months.reduce(0) { $0 + $1.income }, w.regularIncome.doubleValue, accuracy: 0.001)
        XCTAssertEqual(r.months.reduce(0) { $0 + $1.expense }, w.regularExpense.doubleValue, accuracy: 0.001)
        XCTAssertEqual(r.months[0].income, 43_000, accuracy: 0.001)
        XCTAssertEqual(r.months[0].savingsRate!, (r.months[0].income - r.months[0].expense) / r.months[0].income, accuracy: 1e-12)
        let shares = r.categoriesLast30.reduce(0) { $0 + $1.share }
        XCTAssertEqual(shares, 1, accuracy: 1e-9)
        XCTAssertTrue(r.categoriesLast30.contains { $0.group == "Food & Drinks" })
        XCTAssertTrue(r.categoriesLast30.contains { $0.group == "Housing" })
        XCTAssertEqual(r.recurringIncomeShare!, 1, accuracy: 0.0001) // all income is salary
        XCTAssertEqual(r.incomeVariability!, 0, accuracy: 1e-9)
        XCTAssertNotNil(r.runway.days)
        XCTAssertEqual(r.weekdayExpense.count, 7)
        // Saturday includes groceries → the most expensive weekday.
        XCTAssertEqual(r.weekdayExpense.firstIndex(of: r.weekdayExpense.max()!), 6)
    }

    func testLargeExpenseDetection() {
        let clock = DayClock(timeZone: TimeZone(identifier: "UTC")!)
        var txns: [LedgerTransaction] = []
        let base = CivilDate(year: 2026, month: 1, day: 1)
        for i in 0..<60 {
            let day = base.adding(days: i * 5)
            txns.append(LedgerTransaction(id: "f\(i)", accountID: "a", date: clock.noon(day.dayNumber), amount: -Decimal(200 + i % 7),
                                          currency: "PHP", refAmount: -Decimal(200 + i % 7), category: "Restaurant, fast-food", source: .manual))
        }
        let asOf = base.adding(days: 300).dayNumber
        txns.append(LedgerTransaction(id: "big", accountID: "a", date: clock.noon(asOf - 3), amount: -4500, currency: "PHP",
                                      refAmount: -4500, category: "Restaurant, fast-food", source: .manual))
        let flagged = AnalyticsEngine.largeExpenses(txns, clock: clock, asOf: asOf)
        XCTAssertEqual(flagged.map(\.transactionID), ["big"])
        XCTAssertEqual(flagged[0].group, "Food & Drinks")
    }
}
