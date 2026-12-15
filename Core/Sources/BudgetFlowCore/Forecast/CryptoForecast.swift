import Foundation

/// How coin prices are assumed to drift.
public enum CryptoTrend: String, CaseIterable, Identifiable, Sendable {
    /// Prices move as much as they have historically, with no built-in rise or fall.
    case none
    /// Each coin keeps its average past-year return (capped).
    case historical
    public var id: String { rawValue }
    public var title: String { self == .none ? "No trend" : "Historical trend" }
}

public struct CryptoCoinStats: Identifiable, Hashable, Sendable {
    public var id: String { asset }
    public var asset: String
    public var quantity: Double
    /// Current value in the reference currency.
    public var value: Double
    public var return30: Double?
    public var return90: Double?
    public var return365: Double?
    /// Annualized volatility of daily log returns.
    public var volatility: Double?
    /// Largest peak-to-trough fall in the history (0…1).
    public var maxDrawdown: Double?
    /// 1-month loss not exceeded in 95% of past months (as a positive fraction).
    public var monthVaR95: Double?
    public var hasHistory: Bool
}

public struct CryptoBandPoint: Identifiable, Hashable, Sendable {
    public var id: Int { day }
    /// Days from today (0 = today).
    public var day: Int
    public var p10: Double
    public var p50: Double
    public var p90: Double
    public init(day: Int, p10: Double, p50: Double, p90: Double) { self.day = day; self.p10 = p10; self.p50 = p50; self.p90 = p90 }
}

public struct CryptoForecastResult: Sendable {
    public var trend: CryptoTrend
    public var horizon: Int
    public var today: Double
    public var points: [CryptoBandPoint]
    public var coins: [CryptoCoinStats]
    /// Chance the portfolio ends below today's value.
    public var probabilityOfLoss: Double
    public var paths: Int
    public var warnings: [String]
    /// Simulated end values per path, per checkpoint day (kept for combining with cash).
    public var samples: [[Double]]
    public var end: CryptoBandPoint? { points.last }
}

public enum CryptoForecast {
    public static let pathCount = 2000
    public static let blockLength = 5
    /// Max absolute annual log drift used in historical-trend mode (≈ +150% / −60% a year).
    public static let maxAnnualDrift = log(2.5)

    /// - Parameters:
    ///   - holdings: coins and quantities (merged across wallets).
    ///   - usdtRate: reference currency per 1 USDT.
    ///   - closes: daily closes in USDT per coin, oldest first. Stablecoins don't need any.
    public static func run(holdings: [CryptoHolding], usdtRate: Double, closes: [String: [Double]],
                           horizon: Int, trend: CryptoTrend, seed: UInt64 = 42) -> CryptoForecastResult {
        let h = max(1, horizon)
        var qty: [String: Double] = [:]
        for c in holdings where c.quantity > 0 { qty[c.asset.uppercased(), default: 0] += c.quantity }

        var warnings: [String] = []
        var stable = 0.0
        var coins: [CryptoCoinStats] = []
        // Volatile coins with at least 30 days of history, aligned on their last common days.
        var series: [(asset: String, value: Double, returns: [Double])] = []
        var fixed = 0.0

        for (asset, q) in qty.sorted(by: { $0.key < $1.key }) {
            if BinanceClient.stablecoins.contains(asset) {
                let v = q * usdtRate
                stable += v
                coins.append(CryptoCoinStats(asset: asset, quantity: q, value: v, hasHistory: true))
                continue
            }
            let c = (closes[asset] ?? []).filter { $0 > 0 && $0.isFinite }
            guard let last = c.last else {
                warnings.append("\(asset): no price history, held at zero change.")
                coins.append(CryptoCoinStats(asset: asset, quantity: q, value: 0, hasHistory: false))
                continue
            }
            let value = q * last * usdtRate
            var stats = coinStats(asset: asset, quantity: q, value: value, closes: c)
            if c.count < 31 {
                warnings.append("\(asset): under 30 days of prices, held at today's price.")
                fixed += value
                stats.hasHistory = false
            } else {
                series.append((asset, value, zip(c.dropFirst(), c).map { log($0 / $1) }))
            }
            coins.append(stats)
        }

        // Align returns to the shortest history so each draw uses the same calendar days for every coin.
        let n = series.map(\.returns.count).min() ?? 0
        var aligned = series.map { Array($0.returns.suffix(n)) }
        for i in aligned.indices {
            let m = aligned[i].reduce(0, +) / Double(max(1, n))
            let drift: Double
            switch trend {
            case .none: drift = 0
            case .historical:
                let annual = max(-maxAnnualDrift, min(maxAnnualDrift, m * 365))
                drift = annual / 365
            }
            aligned[i] = aligned[i].map { $0 - m + drift }
        }

        let base = stable + fixed
        let today = base + series.reduce(0) { $0 + $1.value }
        var rng = SeededGenerator(seed: seed)
        var samples = Array(repeating: [Double](repeating: today, count: pathCount), count: h + 1)
        if n > 0 {
            for p in 0..<pathCount {
                var logs = [Double](repeating: 0, count: series.count)
                var day = 1
                while day <= h {
                    let start = rng.nextInt(max(1, n - blockLength + 1))
                    for k in 0..<blockLength where day <= h {
                        let t = min(n - 1, start + k)
                        var v = base
                        for i in series.indices {
                            logs[i] += aligned[i][t]
                            v += series[i].value * exp(logs[i])
                        }
                        samples[day][p] = v
                        day += 1
                    }
                }
            }
        }

        var points: [CryptoBandPoint] = []
        for d in 0...h {
            let s = samples[d].sorted()
            points.append(CryptoBandPoint(day: d, p10: Stats.quantileSorted(s, 0.1), p50: Stats.quantileSorted(s, 0.5), p90: Stats.quantileSorted(s, 0.9)))
        }
        let loss = today > 0 ? Double(samples[h].filter { $0 < today - 1e-9 }.count) / Double(pathCount) : 0
        coins.sort { $0.value > $1.value }
        return CryptoForecastResult(trend: trend, horizon: h, today: today, points: points, coins: coins,
                                    probabilityOfLoss: loss, paths: pathCount, warnings: warnings, samples: samples)
    }

    static func coinStats(asset: String, quantity: Double, value: Double, closes c: [Double]) -> CryptoCoinStats {
        func ret(_ days: Int) -> Double? { c.count > days ? c[c.count - 1] / c[c.count - 1 - days] - 1 : nil }
        let logs = zip(c.dropFirst(), c).map { log($0 / $1) }
        let vol = logs.count >= 10 ? Stats.standardDeviation(logs) * sqrt(365) : nil
        var peak = c.first ?? 0, dd = 0.0
        for x in c { peak = max(peak, x); if peak > 0 { dd = max(dd, 1 - x / peak) } }
        var monthly: [Double] = []
        if c.count > 31 { for i in 30..<c.count { monthly.append(c[i] / c[i - 30] - 1) } }
        let var95 = monthly.count >= 20 ? max(0, -Stats.quantile(monthly, 0.05)) : nil
        return CryptoCoinStats(asset: asset, quantity: quantity, value: value, return30: ret(30), return90: ret(90), return365: ret(364),
                               volatility: vol, maxDrawdown: c.count > 1 ? dd : nil, monthVaR95: var95, hasHistory: true)
    }

    // MARK: Combined with the cash forecast

    /// Adds crypto paths to cash draws (normal fitted to each day's cash p10/p90; independent).
    /// `cash` is indexed by days from today (0 = today); missing days repeat the last known one.
    public static func combine(cash: [(p10: Double, p50: Double, p90: Double)], crypto: CryptoForecastResult, seed: UInt64 = 7) -> [CryptoBandPoint] {
        guard !cash.isEmpty else { return crypto.points }
        var rng = SeededGenerator(seed: seed)
        var out: [CryptoBandPoint] = []
        for d in 0...crypto.horizon {
            let c = cash[min(d, cash.count - 1)]
            let sigma = max(0, (c.p90 - c.p10) / (2 * 1.2815515655))
            var sums = crypto.samples[d].map { v -> Double in
                // Box–Muller normal draw.
                let u1 = max(1e-12, rng.nextUnit()), u2 = rng.nextUnit()
                let z = sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
                return v + c.p50 + sigma * z
            }
            sums.sort()
            out.append(CryptoBandPoint(day: d, p10: Stats.quantileSorted(sums, 0.1), p50: Stats.quantileSorted(sums, 0.5), p90: Stats.quantileSorted(sums, 0.9)))
        }
        return out
    }

    /// Cash bands from an existing forecast, re-indexed to days from `today` (history before origin is flat at start).
    public static func cashBands(_ f: ForecastResult, today: Int, horizon: Int) -> [(p10: Double, p50: Double, p90: Double)] {
        let byDay = Dictionary(f.points.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [(Double, Double, Double)] = []
        var last = (f.startBalance, f.startBalance, f.startBalance)
        for d in 0...horizon {
            if let p = byDay[today + d] { last = (p.lower, p.center, p.upper) }
            out.append(last)
        }
        return out
    }
}
