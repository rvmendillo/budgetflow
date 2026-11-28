import Foundation

/// Small, dependency-free statistics toolkit used by analytics and forecasting.
public enum Stats {
    public static func sum(_ xs: [Double]) -> Double {
        // Kahan summation keeps long daily series exact to the cent.
        var s = 0.0, c = 0.0
        for x in xs {
            let y = x - c
            let t = s + y
            c = (t - s) - y
            s = t
        }
        return s
    }

    public static func mean(_ xs: [Double]) -> Double {
        xs.isEmpty ? 0 : sum(xs) / Double(xs.count)
    }

    /// Sample variance (n - 1). Zero for fewer than two values.
    public static func variance(_ xs: [Double]) -> Double {
        guard xs.count > 1 else { return 0 }
        let m = mean(xs)
        var acc = 0.0
        for x in xs { acc += (x - m) * (x - m) }
        return acc / Double(xs.count - 1)
    }

    public static func standardDeviation(_ xs: [Double]) -> Double { variance(xs).squareRoot() }

    /// Linear-interpolation quantile (R type 7 / NumPy default). `q` in [0, 1].
    public static func quantile(_ xs: [Double], _ q: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let sorted = xs.sorted()
        return quantileSorted(sorted, q)
    }

    public static func quantileSorted(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let clamped = min(max(q, 0), 1)
        let h = Double(sorted.count - 1) * clamped
        let lo = Int(floor(h))
        let hi = min(lo + 1, sorted.count - 1)
        return sorted[lo] + (h - Double(lo)) * (sorted[hi] - sorted[lo])
    }

    public static func median(_ xs: [Double]) -> Double { quantile(xs, 0.5) }

    /// Median absolute deviation (unscaled).
    public static func mad(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let m = median(xs)
        return median(xs.map { abs($0 - m) })
    }

    /// Iglewicz–Hoaglin modified z-score: 0.6745 (x - median) / MAD.
    public static func modifiedZ(_ x: Double, median m: Double, mad: Double) -> Double {
        guard mad > 0 else { return x == m ? 0 : (x > m ? .infinity : -.infinity) }
        return 0.6745 * (x - m) / mad
    }

    public static func weightedMean(_ xs: [Double], weights: [Double]) -> Double {
        precondition(xs.count == weights.count)
        var num = 0.0, den = 0.0
        for i in xs.indices { num += xs[i] * weights[i]; den += weights[i] }
        return den > 0 ? num / den : 0
    }

    /// Exponential recency weights: weight = 0.5^(age / halfLife); age 0 is the newest value.
    public static func halfLifeWeights(count: Int, halfLife: Double) -> [Double] {
        guard count > 0 else { return [] }
        let lambda = halfLife > 0 ? log(2.0) / halfLife : 0
        return (0..<count).map { i in exp(-lambda * Double(count - 1 - i)) }
    }

    /// Clips values to the [lowerQ, upperQ] quantiles.
    public static func winsorize(_ xs: [Double], lower: Double, upper: Double) -> [Double] {
        guard xs.count > 2 else { return xs }
        let sorted = xs.sorted()
        let lo = quantileSorted(sorted, lower)
        let hi = quantileSorted(sorted, upper)
        return xs.map { min(max($0, lo), hi) }
    }

    public struct LinearFit: Equatable, Sendable {
        public let slope: Double
        public let intercept: Double
        public let rSquared: Double
        public let slopeStandardError: Double
        public func value(at x: Double) -> Double { intercept + slope * x }
    }

    /// Ordinary least squares y = a + b x.
    public static func linearFit(x: [Double], y: [Double]) -> LinearFit {
        precondition(x.count == y.count)
        let n = Double(x.count)
        guard x.count >= 2 else {
            return LinearFit(slope: 0, intercept: y.first ?? 0, rSquared: 0, slopeStandardError: 0)
        }
        let mx = mean(x), my = mean(y)
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for i in x.indices {
            sxx += (x[i] - mx) * (x[i] - mx)
            sxy += (x[i] - mx) * (y[i] - my)
            syy += (y[i] - my) * (y[i] - my)
        }
        guard sxx > 0 else {
            return LinearFit(slope: 0, intercept: my, rSquared: 0, slopeStandardError: 0)
        }
        let b = sxy / sxx
        let a = my - b * mx
        var sse = 0.0
        for i in x.indices {
            let r = y[i] - (a + b * x[i])
            sse += r * r
        }
        let r2 = syy > 0 ? max(0, 1 - sse / syy) : 0
        let se = x.count > 2 ? (sse / (n - 2) / sxx).squareRoot() : 0
        return LinearFit(slope: b, intercept: a, rSquared: r2, slopeStandardError: se)
    }

    /// Lag-k autocorrelation (biased estimator).
    public static func autocorrelation(_ xs: [Double], lag: Int) -> Double {
        guard xs.count > lag + 1, lag > 0 else { return 0 }
        let m = mean(xs)
        var num = 0.0, den = 0.0
        for i in xs.indices {
            den += (xs[i] - m) * (xs[i] - m)
            if i >= lag { num += (xs[i] - m) * (xs[i - lag] - m) }
        }
        return den > 0 ? num / den : 0
    }

    /// Circular distance between two days of the month (1...31) on a 30.44-day cycle.
    public static func dayOfMonthDistance(_ a: Int, _ b: Int) -> Int {
        let d = abs(a - b)
        return min(d, 31 - d)
    }
}

/// Deterministic, seedable PRNG (SplitMix64). Monte Carlo runs are reproducible for a seed.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    public mutating func nextUnit() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    public mutating func nextInt(_ upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(next() % UInt64(upperBound))
    }
}

/// Alias-free weighted sampler over a fixed set of weights (inverse CDF with binary search).
public struct WeightedSampler: Sendable {
    private let cumulative: [Double]

    public init(weights: [Double]) {
        var acc = 0.0
        var cum: [Double] = []
        cum.reserveCapacity(weights.count)
        for w in weights {
            acc += max(0, w)
            cum.append(acc)
        }
        if acc <= 0 { cum = (1...max(1, weights.count)).map(Double.init) }
        cumulative = cum
    }

    public var isEmpty: Bool { cumulative.isEmpty }

    public func sample(_ rng: inout SeededGenerator) -> Int {
        guard let total = cumulative.last, total > 0 else { return 0 }
        let u = rng.nextUnit() * total
        var lo = 0, hi = cumulative.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if cumulative[mid] > u { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}

public extension Decimal {
    var doubleValue: Double { NSDecimalNumber(decimal: self).doubleValue }

    /// Rounds half away from zero to `scale` decimal places.
    func rounded(scale: Int) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .plain)
        return result
    }

    var magnitudeValue: Decimal { self < 0 ? -self : self }
}

public extension Double {
    /// Rounds to cents (half away from zero) to keep reported figures stable.
    var roundedToCents: Double { (self * 100).rounded(.toNearestOrAwayFromZero) / 100 }
}
