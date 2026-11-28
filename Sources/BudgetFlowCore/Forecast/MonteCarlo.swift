import Foundation

/// Block-bootstrap Monte Carlo of future balances.
///
/// Each path: residual history resampled in 7-day blocks whose first weekday matches the target week
/// (keeps weekday rhythm; blocks drawn with recency weights), recurring streams scheduled with their
/// historical hit rate and amounts, plus deterministic flows (planned payments, scenario, interest).
/// Paths are added in batches until the end-balance mean and P10/P50/P90 stop moving (relative to the band
/// width) for three consecutive batches — the convergence trace is reported.
public enum MonteCarloSimulator {
    public struct Input: Sendable {
        public var context: ModelContext
        public var horizon: Int
        public var startBalance: Double
        /// Deterministic daily additions (length = horizon).
        public var deterministic: [Double]
        public var spendingChange: Double
        public var seed: UInt64
        public var batch: Int
        public var maxPaths: Int
        public var minPaths: Int
        public var tolerance: Double
        public var blockLength: Int = 7
        public var recencyHalfLife: Double = 180
        /// Day offsets (1-based, ≤ horizon) at which to keep the balance of every path.
        public var checkpoints: [Int]
        /// Fixed number of paths (no convergence loop) — used for backtest calibration.
        public var fixedPaths: Int?
    }

    public struct Output: Sendable {
        public var report: MonteCarloReport
        public var checkpoints: [Int]
        public var p10: [Double]
        public var p50: [Double]
        public var p90: [Double]
        /// Probability of having touched ≤ 0 by each checkpoint.
        public var belowZeroByCheckpoint: [Double]
        public var endBalances: [Double]
    }

    struct Stream {
        var days: [Int]          // 0-based horizon offsets
        var amounts: [[Double]]  // candidate magnitudes per occurrence
        var probability: Double
        var direction: Double
    }

    public static func run(_ input: Input) -> Output {
        let ctx = input.context
        let n = ctx.count
        let h = input.horizon
        let block = max(1, input.blockLength)
        let checkpoints = input.checkpoints.filter { $0 >= 1 && $0 <= h }.sorted()

        // Weekday-aligned block starts with recency weights.
        var startsByWeekday: [[Int]] = Array(repeating: [], count: 7)
        var weightsByWeekday: [[Double]] = Array(repeating: [], count: 7)
        let lambda = log(2.0) / input.recencyHalfLife
        if n >= block {
            for i in 0...(n - block) {
                let w = CivilDate.weekday(ofDayNumber: ctx.firstDay + i) - 1
                startsByWeekday[w].append(i)
                weightsByWeekday[w].append(exp(-lambda * Double(n - 1 - i)))
            }
        }
        let samplers = weightsByWeekday.map { WeightedSampler(weights: $0) }

        // Streams.
        var streams: [Stream] = []
        for s in ctx.streams where s.isActive {
            let occ = s.nextOccurrences(after: ctx.origin, through: ctx.origin + h)
            guard !occ.isEmpty else { continue }
            let regular = s.recentAmounts.filter { $0 <= s.typicalAmount * 1.4 }
            let pool = regular.isEmpty ? [s.typicalAmount] : regular
            streams.append(Stream(days: occ.map { $0 - ctx.origin - 1 },
                                  amounts: occ.map { d in
                                      let m = CivilDate(dayNumber: d).month
                                      if let peak = s.annualPeaks[m] { return [peak] }
                                      return pool
                                  },
                                  probability: Schedule.occurrenceProbability(s), direction: Double(s.direction)))
        }

        var rng = SeededGenerator(seed: input.seed)
        var endBalances: [Double] = []
        var savingsRates: [Double] = []
        var atCheckpoint: [[Double]] = Array(repeating: [], count: checkpoints.count)
        var firstBelowZero: [Int] = [] // 0 = never, else 1-based day
        var batches: [MonteCarloBatch] = []
        var stable = 0
        var converged = false
        var previous: (Double, Double, Double, Double)?
        let target = input.fixedPaths ?? input.maxPaths
        let batchSize = input.fixedPaths ?? input.batch
        let scale = 1 + input.spendingChange
        var income = Array(repeating: 0.0, count: h)
        var expense = Array(repeating: 0.0, count: h)
        var other = Array(repeating: 0.0, count: h)

        while endBalances.count < target {
            let thisBatch = min(batchSize, target - endBalances.count)
            for _ in 0..<thisBatch {
                // Residual blocks.
                var k = 0
                while k < h {
                    let w = CivilDate.weekday(ofDayNumber: ctx.origin + 1 + k) - 1
                    if startsByWeekday[w].isEmpty || n < block {
                        for j in k..<min(h, k + block) { income[j] = 0; expense[j] = 0; other[j] = 0 }
                    } else {
                        let start = startsByWeekday[w][samplers[w].sample(&rng)]
                        for j in 0..<block where k + j < h {
                            income[k + j] = ctx.resIncome[start + j]
                            expense[k + j] = ctx.resExpense[start + j]
                            other[k + j] = ctx.other[start + j]
                        }
                    }
                    k += block
                }
                // Recurring occurrences.
                for s in streams {
                    for (i, d) in s.days.enumerated() {
                        if s.probability < 1 && rng.nextUnit() >= s.probability { continue }
                        let pool = s.amounts[i]
                        let amount = pool.count == 1 ? pool[0] : pool[rng.nextInt(pool.count)]
                        if s.direction > 0 { income[d] += amount } else { expense[d] += amount }
                    }
                }
                var balance = input.startBalance
                var touched = 0
                var cp = 0
                var totalIncome = 0.0, totalExpense = 0.0
                for d in 0..<h {
                    let spend = expense[d] * scale
                    balance += income[d] - spend + other[d] + input.deterministic[d]
                    totalIncome += income[d]
                    totalExpense += spend
                    if touched == 0 && balance <= 0 { touched = d + 1 }
                    while cp < checkpoints.count && checkpoints[cp] == d + 1 {
                        atCheckpoint[cp].append(balance)
                        cp += 1
                    }
                }
                endBalances.append(balance)
                firstBelowZero.append(touched)
                if totalIncome > 0 { savingsRates.append((totalIncome - totalExpense) / totalIncome) }
            }
            if input.fixedPaths != nil { break }
            let sorted = endBalances.sorted()
            let stats = (Stats.mean(endBalances), Stats.quantileSorted(sorted, 0.1), Stats.quantileSorted(sorted, 0.5), Stats.quantileSorted(sorted, 0.9))
            var change = Double.infinity
            if let p = previous {
                let width = max(1, stats.3 - stats.1)
                change = max(abs(stats.0 - p.0), abs(stats.1 - p.1), abs(stats.2 - p.2), abs(stats.3 - p.3)) / width
            }
            batches.append(MonteCarloBatch(paths: endBalances.count, mean: stats.0, p10: stats.1, p50: stats.2, p90: stats.3,
                                           relativeChange: change))
            previous = stats
            stable = change <= input.tolerance ? stable + 1 : 0
            if stable >= 3 && endBalances.count >= input.minPaths {
                converged = true
                break
            }
        }

        var p10: [Double] = [], p50: [Double] = [], p90: [Double] = [], below: [Double] = []
        let total = Double(max(1, endBalances.count))
        for (i, c) in checkpoints.enumerated() {
            let s = atCheckpoint[i].sorted()
            p10.append(Stats.quantileSorted(s, 0.1))
            p50.append(Stats.quantileSorted(s, 0.5))
            p90.append(Stats.quantileSorted(s, 0.9))
            below.append(Double(firstBelowZero.filter { $0 > 0 && $0 <= c }.count) / total)
        }
        let sortedEnd = endBalances.sorted()
        let lo = Stats.quantileSorted(sortedEnd, 0.01), hi = Stats.quantileSorted(sortedEnd, 0.99)
        let bins = 24
        var edges: [Double] = [], counts = Array(repeating: 0, count: bins)
        let width = max(1e-9, (hi - lo) / Double(bins))
        for b in 0..<bins { edges.append(lo + Double(b) * width) }
        for v in endBalances {
            let b = min(bins - 1, max(0, Int((v - lo) / width)))
            counts[b] += 1
        }
        let sr = savingsRates.sorted()
        let report = MonteCarloReport(batches: batches, converged: converged || input.fixedPaths != nil, paths: endBalances.count,
                                      blockLength: block, tolerance: input.tolerance,
                                      probabilityBelowZero: Double(firstBelowZero.filter { $0 > 0 }.count) / total,
                                      histogramEdges: edges, histogramCounts: counts,
                                      savingsRateP10: sr.isEmpty ? nil : Stats.quantileSorted(sr, 0.1),
                                      savingsRateP50: sr.isEmpty ? nil : Stats.quantileSorted(sr, 0.5),
                                      savingsRateP90: sr.isEmpty ? nil : Stats.quantileSorted(sr, 0.9))
        return Output(report: report, checkpoints: checkpoints, p10: p10, p50: p50, p90: p90,
                      belowZeroByCheckpoint: below, endBalances: endBalances)
    }
}
