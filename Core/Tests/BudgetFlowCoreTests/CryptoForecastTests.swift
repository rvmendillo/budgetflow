import XCTest
@testable import BudgetFlowCore

final class CryptoForecastTests: XCTestCase {
    func wave(_ n: Int, start: Double, drift: Double) -> [Double] {
        var out = [start]
        for i in 1..<n { out.append(out[i - 1] * exp(drift + (i % 2 == 0 ? 0.03 : -0.03))) }
        return out
    }

    func testStableOnlyIsFlat() {
        let r = CryptoForecast.run(holdings: [CryptoHolding(asset: "USDT", quantity: 100)], usdtRate: 56, closes: [:], horizon: 30, trend: .historical)
        XCTAssertEqual(r.today, 5600, accuracy: 1e-6)
        XCTAssertEqual(r.end!.p10, 5600, accuracy: 1e-6)
        XCTAssertEqual(r.end!.p90, 5600, accuracy: 1e-6)
        XCTAssertEqual(r.probabilityOfLoss, 0)
    }

    func testTrendVersusNoTrend() {
        let closes = ["BTC": wave(365, start: 100, drift: 0.002)]
        let h = [CryptoHolding(asset: "BTC", quantity: 1)]
        let flat = CryptoForecast.run(holdings: h, usdtRate: 1, closes: closes, horizon: 90, trend: .none)
        let up = CryptoForecast.run(holdings: h, usdtRate: 1, closes: closes, horizon: 90, trend: .historical)
        XCTAssertEqual(flat.end!.p50 / flat.today, 1, accuracy: 0.05)
        XCTAssertGreaterThan(up.end!.p50, flat.end!.p50 * 1.1)
        XCTAssertGreaterThan(flat.points[90].p90 - flat.points[90].p10, flat.points[10].p90 - flat.points[10].p10)
    }

    func testCorrelatedCoinsAddUp() {
        var rng = SeededGenerator(seed: 3)
        var a = [100.0]
        for _ in 1..<200 { a.append(a.last! * exp((rng.nextUnit() - 0.5) * 0.1)) }
        let one = CryptoForecast.run(holdings: [CryptoHolding(asset: "AAA", quantity: 2)], usdtRate: 1, closes: ["AAA": a], horizon: 30, trend: .none)
        let two = CryptoForecast.run(holdings: [CryptoHolding(asset: "AAA", quantity: 1), CryptoHolding(asset: "BBB", quantity: 1)],
                                     usdtRate: 1, closes: ["AAA": a, "BBB": a], horizon: 30, trend: .none)
        XCTAssertEqual(two.end!.p90 - two.end!.p10, one.end!.p90 - one.end!.p10, accuracy: 1e-6)
    }

    func testParseKlines() {
        let rows: [[Any]] = [[0, "1", "2", "0.5", "1.5", "9"], [1, "1", "2", "0.5", "1.75", "9"]]
        XCTAssertEqual(BinanceClient.parseKlines(rows), [1.5, 1.75])
    }

    func testCombine() {
        let closes = ["BTC": wave(200, start: 100, drift: 0)]
        let r = CryptoForecast.run(holdings: [CryptoHolding(asset: "BTC", quantity: 10)], usdtRate: 1, closes: closes, horizon: 30, trend: .none)
        let cash = Array(repeating: (p10: 900.0, p50: 1000.0, p90: 1100.0), count: 31)
        let c = CryptoForecast.combine(cash: cash, crypto: r)
        XCTAssertEqual(c[30].p50, 1000 + r.end!.p50, accuracy: 60)
        XCTAssertGreaterThanOrEqual(c[30].p90 - c[30].p10, r.end!.p90 - r.end!.p10)
        XCTAssertGreaterThanOrEqual(c[30].p90 - c[30].p10, 199)
    }
}
