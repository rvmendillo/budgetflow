import XCTest
@testable import BudgetFlowCore

final class DashboardDigestTests: XCTestCase {
    let clock = DayClock(timeZone: TimeZone(identifier: "Asia/Manila")!)
    let today = CivilDate(year: 2026, month: 11, day: 20).dayNumber

    func digest() -> (DashboardDigest, InsightReport, FinancialReview) {
        var l = MoneyReportTests.Ledger(clock: clock, today: today)
        l.snap.accounts[0].openingBalance = 400_000
        var rng = MoneyReportTests.SplitMix(s: 9)
        l.baseline(salary: 30_000, daily: 800, rng: &rng)
        let s = l.snap
        let now = clock.noon(today)
        let r = AnalyticsEngine.report(snapshot: s, scope: .netWorth, now: now)
        let v = ReviewEngine.review(snapshot: s, report: r, budgets: [], today: today, now: now)
        var p = 56.0
        let rates = (0..<200).map { _ in p *= 1.0004; return p }
        let tone = (0..<90).map { $0 >= 83 ? -2.5 : -1.0 }
        let x = FXInputs(usdPHP: rates, newsTone: tone, usdtPHP: p * 1.002, usdcInUSDT: 1)
        let req = ForecastRequest(scope: .netWorth, horizonDays: 60, lookbackDays: 365, backtestFolds: 2, backtestStep: 30, monteCarloBatch: 100, monteCarloMaxPaths: 400)
        let f = ForecastEngine.run(snapshot: s, request: req, models: ModelCatalog.statistical)
        let b = Budget(name: "Food", limit: 5_000)
        var snap = s; snap.budgets = [b]
        let st = [PlanningEngine.budgetStatus(b, snapshot: snap, today: today)]
        let a = CurrencyAdvisor.advise(x, snapshot: s, report: r, review: v)
        return (DashboardDigest.build(report: r, review: v, forecast: f, budgets: st, advice: a), r, v)
    }

    func testMatchesReport() {
        let (d, r, v) = digest()
        XCTAssertEqual(d.netWorth, r.netWorth)
        XCTAssertEqual(d.liquid, r.liquid)
        XCTAssertEqual(d.score, Int(v.score.rounded()))
        XCTAssertEqual(d.net30, r.last30Income - r.last30Expense, accuracy: 0.01)
        XCTAssertNotNil(d.paySplit)
    }

    func testLimits() {
        let (d, _, _) = digest()
        XCTAssertFalse(d.forecast.isEmpty)
        XCTAssertLessThanOrEqual(d.forecast.count, DashboardDigest.maxPoints)
        XCTAssertTrue(d.forecast.contains { !$0.ahead } && d.forecast.contains { $0.ahead })
        for p in d.forecast where p.ahead {
            XCTAssertLessThanOrEqual(p.low ?? p.value, p.value + 1e-6)
            XCTAssertGreaterThanOrEqual(p.high ?? p.value, p.value - 1e-6)
        }
        XCTAssertLessThanOrEqual(d.categories.count, 4)
        XCTAssertLessThanOrEqual(d.months.count, 6)
        XCTAssertLessThanOrEqual(d.upcoming.count, 5)
        XCTAssertLessThanOrEqual(d.budgets.count, 4)
        XCTAssertLessThanOrEqual(d.insights.count, 3)
        XCTAssertEqual(d.budgets.first?.name, "Food")
    }

    func testSampleKeepsLast() {
        let s = DashboardDigest.sample(Array(0..<100), count: 10)
        XCTAssertEqual(s.count, 10)
        XCTAssertEqual(s.first, 0)
        XCTAssertEqual(s.last, 99)
    }

    func testCodableAndOldPayload() throws {
        let (d, _, _) = digest()
        let p = WidgetPayload(currency: "PHP", updated: Date(timeIntervalSince1970: 0), elements: [], dashboard: d)
        let back = try JSONDecoder().decode(WidgetPayload.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back.dashboard, d)
        let old = #"{"currency":"PHP","updated":0,"elements":[]}"#
        XCTAssertNil(try JSONDecoder().decode(WidgetPayload.self, from: Data(old.utf8)).dashboard)
        // Fits easily in a keychain item / widget payload.
        XCTAssertLessThan(try JSONEncoder().encode(d).count, 16_000)
    }
}
