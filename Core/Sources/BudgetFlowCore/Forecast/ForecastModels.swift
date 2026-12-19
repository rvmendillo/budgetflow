import Foundation

/// Everything a model may know at a forecast origin. Built only from data on or before `origin`.
public struct ModelContext: Sendable {
    public let origin: Int
    /// First day of the training window.
    public let firstDay: Int
    /// Total daily net (income − expense + transfers), excluding balance adjustments and modelled interest.
    public let net: [Double]
    /// Non-recurring parts.
    public let resIncome: [Double]
    public let resExpense: [Double]
    public let other: [Double]
    /// Signed amounts of matched recurring occurrences per day.
    public let recurringDaily: [Double]
    /// Entire available history of `net` up to the origin (for seasonal models).
    public let longNet: [Double]
    public let longFirstDay: Int
    /// Active streams to schedule in the future.
    public let streams: [RecurringStream]

    public var count: Int { net.count }
    public var residual: [Double] { (0..<count).map { resIncome[$0] - resExpense[$0] + other[$0] } }
    public func day(_ i: Int) -> Int { firstDay + i }
}

public struct ScheduledFlows: Sendable {
    public var net: [Double]
    public var income: [Double]
    public var expense: [Double]
}

public enum Schedule {
    /// Probability used for a stream's expected occurrence. Streams seen in ≥ 90% of cycles are treated as certain:
    /// the misses are usually recording gaps, not skipped paydays.
    public static func occurrenceProbability(_ s: RecurringStream) -> Double {
        s.hitRate >= 0.9 ? 1 : max(0, min(1, s.hitRate))
    }

    /// Expected recurring flows for days origin+1 … origin+horizon.
    public static func expected(_ streams: [RecurringStream], origin: Int, horizon: Int) -> ScheduledFlows {
        var out = ScheduledFlows(net: Array(repeating: 0, count: horizon), income: Array(repeating: 0, count: horizon),
                                 expense: Array(repeating: 0, count: horizon))
        for s in streams where s.isActive {
            let p = occurrenceProbability(s)
            for d in s.nextOccurrences(after: origin, through: origin + horizon) {
                let k = d - origin - 1
                guard k >= 0 && k < horizon else { continue }
                let amount = s.expectedAmount(month: CivilDate(dayNumber: d).month) * p
                if s.direction > 0 { out.income[k] += amount; out.net[k] += amount } else { out.expense[k] += amount; out.net[k] -= amount }
            }
        }
        return out
    }
}

public struct ModelRun: Sendable {
    public var daily: [Double]
    public var parameters: [CalcValue]
}

public protocol ForecastModel: Sendable {
    var id: String { get }
    var name: String { get }
    var family: String { get }
    var formula: String { get }
    func run(_ ctx: ModelContext, horizon: Int) -> ModelRun?
}

enum Families {
    static let structural = "Structural · recurring schedule + residual"
    static let direct = "Direct · total daily net"
}

/// M1 — recurring schedule + weekday residual profile with exponential recency weights.
public struct WeekdayProfileModel: ForecastModel {
    public var halfLife: Double = 90
    public init(halfLife: Double = 90) { self.halfLife = halfLife }
    public var id: String { "weekday" }
    public var name: String { "Recurring + weekday profile" }
    public var family: String { Families.structural }
    public var formula: String { "r̂(w) = Σ λᵢ·rᵢ / Σ λᵢ over days with weekday w, λᵢ = 0.5^(ageᵢ/h); ŷ(d) = scheduled(d) + r̂(weekday(d))" }

    public static func profile(_ values: [Double], firstDay: Int, halfLife: Double) -> [Double] {
        var num = Array(repeating: 0.0, count: 7), den = Array(repeating: 0.0, count: 7)
        let n = values.count
        let lambda = log(2.0) / halfLife
        for i in 0..<n {
            let w = CivilDate.weekday(ofDayNumber: firstDay + i) - 1
            let weight = exp(-lambda * Double(n - 1 - i))
            num[w] += weight * values[i]
            den[w] += weight
        }
        let overall = Stats.mean(values)
        return (0..<7).map { den[$0] > 0 ? num[$0] / den[$0] : overall }
    }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard ctx.count >= 28 else { return nil }
        let prof = WeekdayProfileModel.profile(ctx.residual, firstDay: ctx.firstDay, halfLife: halfLife)
        let sched = Schedule.expected(ctx.streams, origin: ctx.origin, horizon: horizon)
        var daily = sched.net
        for k in 0..<horizon {
            daily[k] += prof[CivilDate.weekday(ofDayNumber: ctx.origin + 1 + k) - 1]
        }
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        var params = [CalcValue("Half-life h", halfLife, .days)]
        params += (0..<7).map { CalcValue("r̂(\(names[$0]))", prof[$0], .money) }
        params.append(CalcValue("Scheduled recurring over horizon", Stats.sum(sched.net), .money))
        return ModelRun(daily: daily, parameters: params)
    }
}

/// M2 — recurring schedule + Huber M-estimate of weekly residual sums (robust to one-off spikes).
/// Weekly sums are used because daily residuals are often zero, which would collapse the MAD scale.
public struct HuberDriftModel: ForecastModel {
    public var weeks: Int = 26
    public init(weeks: Int = 26) { self.weeks = weeks }
    public var id: String { "huber" }
    public var name: String { "Recurring + robust drift" }
    public var family: String { Families.structural }
    public var formula: String { "μ_w = argmin Σ ρ_k(Rⱼ − μ) over weekly residual sums Rⱼ, Huber ρ with k = 1.345·σ̂, σ̂ = 1.4826·MAD (IRLS); ŷ(d) = scheduled(d) + μ_w/7" }

    /// Huber location by iteratively reweighted least squares. With a zero MAD (most values identical)
    /// the robust location is that common value, the median.
    public static func huber(_ xs: [Double]) -> (mu: Double, sigma: Double, k: Double, iterations: Int) {
        guard !xs.isEmpty else { return (0, 0, 0, 0) }
        var mu = Stats.median(xs)
        let sigma = 1.4826 * Stats.mad(xs)
        if sigma <= 1e-9 { return (mu, 0, 0, 0) }
        let k = 1.345 * sigma
        var iterations = 0
        for it in 1...200 {
            iterations = it
            var num = 0.0, den = 0.0
            for x in xs {
                let r = abs(x - mu)
                let w = r <= k ? 1 : k / r
                num += w * x
                den += w
            }
            let next = num / den
            let done = abs(next - mu) <= 1e-9 * max(1, abs(mu))
            mu = next
            if done { break }
        }
        return (mu, sigma, k, iterations)
    }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        let available = min(weeks, ctx.count / 7)
        guard available >= 4 else { return nil }
        let residual = ctx.residual
        let start = residual.count - available * 7
        let sums = (0..<available).map { w in Stats.sum(Array(residual[(start + w * 7)..<(start + w * 7 + 7)])) }
        let h = HuberDriftModel.huber(sums)
        let perDay = h.mu / 7
        let sched = Schedule.expected(ctx.streams, origin: ctx.origin, horizon: horizon)
        return ModelRun(daily: sched.net.map { $0 + perDay },
                        parameters: [CalcValue("Weeks used", Double(available), .count), CalcValue("Median weekly residual", Stats.median(sums), .money),
                                     CalcValue("σ̂ = 1.4826·MAD", h.sigma, .money), CalcValue("Huber k", h.k, .money),
                                     CalcValue("μ_w (robust weekly drift)", h.mu, .money), CalcValue("Drift per day μ_w/7", perDay, .money),
                                     CalcValue("IRLS iterations", Double(h.iterations), .count),
                                     CalcValue("Scheduled recurring over horizon", Stats.sum(sched.net), .money)])
    }
}

/// M3 — recurring schedule + day-of-month residual profile, shrunk toward the overall mean.
public struct DayOfMonthModel: ForecastModel {
    public var shrinkage: Double = 6
    public init(shrinkage: Double = 6) { self.shrinkage = shrinkage }
    public var id: String { "dom" }
    public var name: String { "Recurring + day-of-month profile" }
    public var family: String { Families.structural }
    public var formula: String { "r̂(m) = (nₘ·r̄ₘ + κ·r̄)/(nₘ + κ) for day-of-month m, κ = 6; ŷ(d) = scheduled(d) + r̂(dom(d))" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard ctx.count >= 90 else { return nil }
        let r = ctx.residual
        let overall = Stats.mean(r)
        var sum = Array(repeating: 0.0, count: 32), n = Array(repeating: 0.0, count: 32)
        for i in 0..<r.count {
            let m = CivilDate(dayNumber: ctx.day(i)).day
            sum[m] += r[i]; n[m] += 1
        }
        let profile = (0..<32).map { m in (sum[m] + shrinkage * overall) / (n[m] + shrinkage) }
        let sched = Schedule.expected(ctx.streams, origin: ctx.origin, horizon: horizon)
        var daily = sched.net
        for k in 0..<horizon { daily[k] += profile[CivilDate(dayNumber: ctx.origin + 1 + k).day] }
        let early = Stats.mean(Array(profile[1...10])), mid = Stats.mean(Array(profile[11...20])), late = Stats.mean(Array(profile[21...31]))
        return ModelRun(daily: daily, parameters: [CalcValue("Shrinkage κ", shrinkage, .plain), CalcValue("Overall mean r̄", overall, .money),
                                                   CalcValue("r̂ days 1–10 (avg)", early, .money), CalcValue("r̂ days 11–20 (avg)", mid, .money),
                                                   CalcValue("r̂ days 21–31 (avg)", late, .money),
                                                   CalcValue("Scheduled recurring over horizon", Stats.sum(sched.net), .money)])
    }
}

/// M4 — Holt's damped-trend exponential smoothing on weekly net, parameters by grid-searched SSE.
public struct HoltDampedWeeklyModel: ForecastModel {
    public init() {}
    public var id: String { "holt" }
    public var name: String { "Holt damped trend (weekly)" }
    public var family: String { Families.direct }
    public var formula: String { "ℓₜ = α·yₜ + (1−α)(ℓₜ₋₁ + φ·bₜ₋₁); bₜ = β(ℓₜ − ℓₜ₋₁) + (1−β)·φ·bₜ₋₁; ŷₜ₊ₕ = ℓₜ + (φ + … + φʰ)·bₜ" }

    struct Fit { var alpha, beta, phi, level, trend, sse: Double }

    static func fit(_ y: [Double]) -> Fit? {
        guard y.count >= 8 else { return nil }
        var best: Fit?
        for alpha in [0.05, 0.1, 0.2, 0.3, 0.5] {
            for beta in [0.01, 0.05, 0.1, 0.2] {
                for phi in [0.8, 0.9, 0.98] {
                    var level = y[0]
                    var trend = (Stats.mean(Array(y[1..<min(5, y.count)])) - y[0]) / 2.5
                    var sse = 0.0
                    for t in 1..<y.count {
                        let predicted = level + phi * trend
                        let e = y[t] - predicted
                        sse += e * e
                        let newLevel = alpha * y[t] + (1 - alpha) * (level + phi * trend)
                        trend = beta * (newLevel - level) + (1 - beta) * phi * trend
                        level = newLevel
                    }
                    if best == nil || sse < best!.sse {
                        best = Fit(alpha: alpha, beta: beta, phi: phi, level: level, trend: trend, sse: sse)
                    }
                }
            }
        }
        return best
    }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        let weeks = min(52, ctx.count / 7)
        guard weeks >= 8 else { return nil }
        let start = ctx.count - weeks * 7
        let y = (0..<weeks).map { w in Stats.sum(Array(ctx.net[(start + w * 7)..<(start + w * 7 + 7)])) }
        guard let f = HoltDampedWeeklyModel.fit(y) else { return nil }
        var daily: [Double] = []
        daily.reserveCapacity(horizon)
        var damp = 0.0, power = 1.0
        var weekForecast = 0.0
        for k in 0..<horizon {
            if k % 7 == 0 {
                power *= f.phi
                damp += power
                weekForecast = f.level + damp * f.trend
            }
            daily.append(weekForecast / 7)
        }
        return ModelRun(daily: daily, parameters: [CalcValue("Weeks used", Double(weeks), .count), CalcValue("α", f.alpha), CalcValue("β", f.beta),
                                                   CalcValue("φ", f.phi), CalcValue("Level ℓ (per week)", f.level, .money),
                                                   CalcValue("Trend b (per week)", f.trend, .money), CalcValue("One-step SSE", f.sse, .plain)])
    }
}

/// M5 — seasonal naive: the same calendar days one year earlier, smoothed with a 7-day moving average.
public struct SeasonalNaiveModel: ForecastModel {
    public init() {}
    public var id: String { "seasonal" }
    public var name: String { "Same period last year" }
    public var family: String { Families.direct }
    public var formula: String { "ŷ(d) = MA₇(y)(d − 364), 52 weeks back so weekdays line up" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        let lag = 364
        // Need y[d − 364 ± 3] for every future day d.
        let firstNeeded = ctx.origin + 1 - lag - 3
        let lastNeeded = ctx.origin + horizon - lag + 3
        guard firstNeeded >= ctx.longFirstDay, lastNeeded <= ctx.origin else { return nil }
        var daily: [Double] = []
        for k in 0..<horizon {
            let center = ctx.origin + 1 + k - lag - ctx.longFirstDay
            daily.append(Stats.mean(Array(ctx.longNet[(center - 3)...(center + 3)])))
        }
        return ModelRun(daily: daily, parameters: [CalcValue("Lag", Double(lag), .days),
                                                   CalcValue("Same-period total last year", Stats.sum(daily), .money)])
    }
}

/// M6 — naive benchmark: the mean daily net of the last 90 days.
public struct RecentMeanModel: ForecastModel {
    public var window: Int = 90
    public init(window: Int = 90) { self.window = window }
    public var id: String { "recent" }
    public var name: String { "Recent average (90 days)" }
    public var family: String { Families.direct }
    public var formula: String { "ŷ(d) = (1/90)·Σ y over the last 90 days" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard ctx.count >= 30 else { return nil }
        let xs = Array(ctx.net.suffix(window))
        let mu = Stats.mean(xs)
        return ModelRun(daily: Array(repeating: mu, count: horizon),
                        parameters: [CalcValue("Window", Double(xs.count), .days), CalcValue("Mean daily net", mu, .money)])
    }
}

/// M7 — least-squares trend of the cumulative balance over the last 180 days.
public struct CumulativeTrendModel: ForecastModel {
    public var window: Int = 180
    public init(window: Int = 180) { self.window = window }
    public var id: String { "ols" }
    public var name: String { "Balance trend (OLS)" }
    public var family: String { Families.direct }
    public var formula: String { "S(t) = a + b·t fitted by least squares to the cumulative net S; ŷ(d) = b" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard ctx.count >= 60 else { return nil }
        let xs = Array(ctx.net.suffix(window))
        var cumulative: [Double] = []
        var s = 0.0
        for x in xs { s += x; cumulative.append(s) }
        let fit = Stats.linearFit(x: (0..<xs.count).map(Double.init), y: cumulative)
        return ModelRun(daily: Array(repeating: fit.slope, count: horizon),
                        parameters: [CalcValue("Window", Double(xs.count), .days), CalcValue("Slope b (per day)", fit.slope, .money),
                                     CalcValue("Std. error of b", fit.slopeStandardError, .money), CalcValue("R²", fit.rSquared, .ratio)])
    }
}

/// M8 — recurring schedule + fast-adapting exponentially weighted residual drift.
public struct EWMADriftModel: ForecastModel {
    public var halfLife: Double = 30
    public init(halfLife: Double = 30) { self.halfLife = halfLife }
    public var id: String { "ewma" }
    public var name: String { "Recurring + adaptive drift (EWMA)" }
    public var family: String { Families.structural }
    public var formula: String { "μₜ = α·rₜ + (1 − α)·μₜ₋₁, α = 1 − 0.5^(1/h), h = 30 d; ŷ(d) = scheduled(d) + μ" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard ctx.count >= 60 else { return nil }
        let r = ctx.residual
        let alpha = 1 - pow(0.5, 1 / halfLife)
        var mu = Stats.mean(Array(r.prefix(30)))
        for x in r.dropFirst(30) { mu = alpha * x + (1 - alpha) * mu }
        let sched = Schedule.expected(ctx.streams, origin: ctx.origin, horizon: horizon)
        return ModelRun(daily: sched.net.map { $0 + mu },
                        parameters: [CalcValue("Half-life h", halfLife, .days), CalcValue("α", alpha), CalcValue("μ (drift/day)", mu, .money),
                                     CalcValue("Scheduled recurring over horizon", Stats.sum(sched.net), .money)])
    }
}

public enum ModelCatalog {
    public static let all: [ForecastModel] = [
        WeekdayProfileModel(), HuberDriftModel(), DayOfMonthModel(), EWMADriftModel(), HoltDampedWeeklyModel(),
        SeasonalNaiveModel(), RecentMeanModel(), CumulativeTrendModel(),
        RidgeModel(), GradientBoostingModel(), RandomForestModel(), KNNAnalogModel(), MLPModel()
    ]
    public static let benchmarkID = "recent"
    /// Statistical models only (the free tier); the ML learners need Pro.
    public static var statistical: [ForecastModel] { all.filter { $0.family != Families.ml } }
}
