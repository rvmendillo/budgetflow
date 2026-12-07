import XCTest
@testable import BudgetFlowCore

final class DashboardTests: XCTestCase {
    func sample() throws -> (LedgerSnapshot, InsightReport, Date) {
        let tz = TimeZone(identifier: "Asia/Manila")!
        let last = CivilDate(year: 2026, month: 11, day: 27)
        let r = try WalletCSVImporter.importText(SampleWallet.csv(endingOn: last, timeZone: tz), options: WalletImportOptions(timeZone: tz))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(r, into: &snap, importID: "sample")
        SampleWallet.applySampleOpeningBalances(&snap)
        let now = DayClock(timeZone: tz).noon(last.dayNumber)
        return (snap, AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: now), now)
    }

    func testRanges() {
        let snap = LedgerSnapshot()
        let clock = DayClock(timeZone: TimeZone(identifier: "UTC")!)
        let today = CivilDate(year: 2026, month: 3, day: 18).dayNumber // Wednesday
        let (m, pm) = ElementEngine.range(.thisMonth, today: today, snapshot: snap, clock: clock)
        XCTAssertEqual(CivilDate(dayNumber: m.lowerBound), CivilDate(year: 2026, month: 3, day: 1))
        XCTAssertEqual(CivilDate(dayNumber: pm.lowerBound), CivilDate(year: 2026, month: 2, day: 1))
        XCTAssertEqual(pm.count, m.count)
        let (w, _) = ElementEngine.range(.thisWeek, today: today, snapshot: snap, clock: clock)
        XCTAssertEqual(CivilDate(dayNumber: w.lowerBound), CivilDate(year: 2026, month: 3, day: 16))
        let (lm, _) = ElementEngine.range(.lastMonth, today: today, snapshot: snap, clock: clock)
        XCTAssertEqual(lm.count, 28)
        let (l7, p7) = ElementEngine.range(.last7, today: today, snapshot: snap, clock: clock)
        XCTAssertEqual(l7.count, 7)
        XCTAssertEqual(p7.upperBound, l7.lowerBound - 1)
    }

    func testMetricsMatchReport() throws {
        let (snap, report, now) = try sample()
        let nw = ElementEngine.evaluate(ElementEngine.builtIns[0], snapshot: snap, report: report, now: now)
        XCTAssertEqual(nw.value!, report.netWorth, accuracy: 1e-6)
        let spend30 = DashboardElement(title: "s", source: .query(Query(measure: .spending, period: .last30)))
        let r = ElementEngine.evaluate(spend30, snapshot: snap, report: report, now: now)
        let metric = ElementEngine.evaluate(DashboardElement(title: "m", source: .metric(.spending30)), snapshot: snap, report: report, now: now)
        XCTAssertEqual(r.value!, metric.value!, accuracy: 1)
    }

    func testGroupingSumsToTotal() throws {
        let (snap, report, now) = try sample()
        let e = DashboardElement(title: "c", source: .query(Query(measure: .spending, period: .last90, groupBy: .category)), style: .bars, limit: 3)
        let r = ElementEngine.evaluate(e, snapshot: snap, report: report, now: now)
        XCTAssertLessThanOrEqual(r.points.count, 4)
        XCTAssertEqual(r.points.reduce(0) { $0 + $1.value }, r.value!, accuracy: 1e-6)
        XCTAssertNotNil(r.previous)

        let daily = DashboardElement(title: "d", source: .query(Query(measure: .spending, period: .last30, groupBy: .day)), style: .line, limit: 30)
        let dr = ElementEngine.evaluate(daily, snapshot: snap, report: report, now: now)
        XCTAssertEqual(dr.points.count, 30)
        XCTAssertEqual(dr.points.reduce(0) { $0 + $1.value }, dr.value!, accuracy: 1e-6)

        let wd = DashboardElement(title: "w", source: .query(Query(measure: .count, period: .last90, groupBy: .weekday)), limit: 7)
        let wr = ElementEngine.evaluate(wd, snapshot: snap, report: report, now: now)
        XCTAssertEqual(wr.points.map(\.label), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
    }

    func testFiltersAndLayoutRoundTrip() throws {
        let (snap, report, now) = try sample()
        let cat = report.categoriesLast30.first!.group
        let e = DashboardElement(title: "f", source: .query(Query(measure: .spending, period: .last30, categories: [cat])))
        let v = ElementEngine.evaluate(e, snapshot: snap, report: report, now: now).value!
        XCTAssertEqual(v, report.categoriesLast30.first!.total, accuracy: 1)

        var s = snap.settings
        s.dashboardElements = [e]
        s.dashboardLayout = [e.id, "builtin-networth", "missing"]
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(LedgerSettings.self, from: data)
        XCTAssertEqual(ElementEngine.layout(back).map(\.id), [e.id, "builtin-networth"])
        let payload = WidgetPayload(currency: "PHP", updated: now,
                                    elements: ElementEngine.snapshotAll([e], snapshot: snap, report: report, extras: .init(), now: now))
        XCTAssertEqual(try JSONDecoder().decode(WidgetPayload.self, from: JSONEncoder().encode(payload)).elements.first?.element, e)
    }
}
