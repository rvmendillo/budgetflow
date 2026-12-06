import XCTest
@testable import BudgetFlowCore

final class ReviewTests: XCTestCase {
    func sample() throws -> (LedgerSnapshot, InsightReport, Int, Date) {
        let tz = TimeZone(identifier: "Asia/Manila")!
        let last = CivilDate(year: 2026, month: 11, day: 27)
        let r = try WalletCSVImporter.importText(SampleWallet.csv(endingOn: last, timeZone: tz), options: WalletImportOptions(timeZone: tz))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(r, into: &snap, importID: "sample")
        SampleWallet.applySampleOpeningBalances(&snap)
        let clock = DayClock(timeZone: tz)
        let now = clock.noon(last.dayNumber)
        return (snap, AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: now), last.dayNumber, now)
    }

    func testRamp() {
        XCTAssertEqual(ReviewEngine.ramp(0.1, zero: 0, one: 0.2), 0.5, accuracy: 1e-12)
        XCTAssertEqual(ReviewEngine.ramp(-1, zero: 0, one: 0.2), 0)
        XCTAssertEqual(ReviewEngine.ramp(0.05, zero: 0.25, one: -0.10), 0.2 / 0.35, accuracy: 1e-12)
        XCTAssertEqual(ReviewEngine.grade(90), "Excellent")
        XCTAssertEqual(ReviewEngine.grade(10), "At risk")
    }

    func testSampleReviewIsConsistent() throws {
        var (snap, report, today, now) = try sample()
        snap.plannedPayments = [PlannedPayment(name: "Insurance", amount: -3000, start: CivilDate(dayNumber: today + 5), recurrence: .once)]
        snap.debts = [Debt(person: "Ana", direction: .borrowed, amount: 1000, dueDate: now.addingTimeInterval(-86_400))]
        snap.budgets = [Budget(name: "Tiny", limit: 1)]
        let statuses = snap.budgets.map { PlanningEngine.budgetStatus($0, snapshot: snap, today: today) }
        let r = ReviewEngine.review(snapshot: snap, report: report, budgets: statuses, today: today, now: now)

        XCTAssertGreaterThanOrEqual(r.score, 0)
        XCTAssertLessThanOrEqual(r.score, 100)
        let w = r.components.reduce(0) { $0 + $1.weight }
        XCTAssertEqual(r.score, 100 * r.components.reduce(0) { $0 + $1.score * $1.weight } / w, accuracy: 1e-9)
        XCTAssertTrue(r.components.allSatisfy { (0...1).contains($0.score) })
        XCTAssertNotNil(r.components.first { $0.key == "savings" })
        XCTAssertEqual(r.components.first { $0.key == "budgets" }?.value, 0, "the 1-peso budget is over")
        XCTAssertTrue(r.upcoming.contains { $0.name == "Insurance" && $0.day == today + 5 })
        XCTAssertTrue(r.upcoming.allSatisfy { $0.day > today && $0.day <= today + 30 })
        XCTAssertEqual(r.upcomingNet, r.upcoming.reduce(0) { $0 + $1.amount }, accuracy: 1e-9)
        XCTAssertEqual(r.liquidAfterUpcoming, report.liquid + r.upcomingNet, accuracy: 1e-9)
        XCTAssertEqual(r.debtsNet, -1000)
        XCTAssertTrue(r.insights.contains { $0.title.contains("overdue debt") })
        XCTAssertTrue(r.insights.contains { $0.title.contains("Tiny") })
        XCTAssertEqual(r.insights.map(\.severity), r.insights.map(\.severity).sorted(by: >), "worst first")
        XCTAssertGreaterThan(r.averageMonthlyIncome, 0)
    }

    func testSplitUsesNatures() throws {
        var (snap, report, today, now) = try sample()
        snap.settings.categoryNature = ["Rent": "must", "Groceries": "need", "Restaurant, fast-food": "want"]
        let r = ReviewEngine.review(snapshot: snap, report: report, budgets: [], today: today, now: now)
        let s = try XCTUnwrap(r.split)
        XCTAssertGreaterThan(s.needs, 0)
        XCTAssertEqual(s.saved, s.income - s.needs - s.wants - s.unclassified, accuracy: 1e-9)
        XCTAssertNil(ReviewEngine.review(snapshot: { var x = snap; x.settings.categoryNature = nil; return x }(), report: report, budgets: [], today: today, now: now).split)
    }

    func testEmptyLedger() {
        let snap = LedgerSnapshot()
        let rep = AnalyticsEngine.report(snapshot: snap)
        let r = ReviewEngine.review(snapshot: snap, report: rep, budgets: [], today: DayClock().today())
        XCTAssertEqual(r.score, 0)
        XCTAssertTrue(r.upcoming.isEmpty)
    }
}
