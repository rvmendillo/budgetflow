import Foundation

/// Combines model forecasts in two stages:
/// 1. Bates–Granger prior weights ∝ 1 / backtest MSE (models that predicted the past better count more);
/// 2. iteratively reweighted robust consensus (Tukey biweight): models far from the weighted consensus lose
///    weight, the consensus is recomputed, and this repeats until the consensus and weights stop changing.
public enum Consensus {
    public static func priorWeights(mse: [Double]) -> [Double] {
        guard !mse.isEmpty else { return [] }
        let finite = mse.map { $0.isFinite && $0 > 0 ? $0 : .infinity }
        if finite.allSatisfy({ !$0.isFinite }) { return Array(repeating: 1 / Double(mse.count), count: mse.count) }
        let floor = (finite.filter(\.isFinite).min() ?? 1) * 1e-3
        let inv = finite.map { $0.isFinite ? 1 / max($0, floor) : 0 }
        let total = inv.reduce(0, +)
        return inv.map { $0 / total }
    }

    /// Stacked weights: non-negative least squares of past forecasts against what happened, normalized to 1.
    /// - Parameters:
    ///   - predictions: one row per (fold, checkpoint), one column per model.
    ///   - actual: the realized value for each row.
    public static func stackedWeights(predictions: [[Double]], actual: [Double]) -> [Double] {
        guard let m = predictions.first?.count, m > 0 else { return [] }
        let x = LinAlg.nnls(predictions, actual)
        let total = x.reduce(0, +)
        return total > 0 && total.isFinite ? x.map { $0 / total } : Array(repeating: 1 / Double(m), count: m)
    }

    /// - Parameters:
    ///   - values: each model's horizon total.
    ///   - prior: prior weights (sum to 1).
    ///   - minimumScale: floor for the robust scale (e.g. a fraction of backtest error), so tightly agreeing
    ///     models are not rejected for tiny differences.
    public static func iterate(values: [Double], prior: [Double], minimumScale: Double, tuning c: Double = 4.685,
                               tolerance: Double = 1e-9, maxIterations: Int = 100) -> ConsensusReport {
        precondition(values.count == prior.count)
        guard !values.isEmpty else {
            return ConsensusReport(iterations: [], converged: true, scale: 0, tuning: c, finalConsensus: 0, agreement: 0, spread: 0)
        }
        func weightedMedian(_ xs: [Double], _ ws: [Double]) -> Double {
            let order = xs.indices.sorted { xs[$0] < xs[$1] }
            let total = ws.reduce(0, +)
            var acc = 0.0
            for i in order {
                acc += ws[i]
                if acc >= total / 2 { return xs[i] }
            }
            return xs[order.last!]
        }
        let med = weightedMedian(values, prior)
        let deviations = values.map { abs($0 - med) }
        let mad = weightedMedian(deviations, prior)
        let scale = max(1.4826 * mad, minimumScale, 1e-6)

        // Start from the weighted median: starting from the mean would let one wild model drag the
        // starting point far enough that every model looks like an outlier.
        var weights = prior
        var consensus = med
        var iterations = [ConsensusIteration(iteration: 0, consensus: consensus, weights: weights, maxWeightChange: 0)]
        var converged = false
        for k in 1...maxIterations {
            var next = (0..<values.count).map { i -> Double in
                let u = (values[i] - consensus) / (c * scale)
                let psi = abs(u) < 1 ? (1 - u * u) * (1 - u * u) : 0
                return prior[i] * psi
            }
            let total = next.reduce(0, +)
            if total <= 0 { next = prior } else { next = next.map { $0 / total } }
            let newConsensus = zip(values, next).reduce(0) { $0 + $1.0 * $1.1 }
            let maxChange = zip(next, weights).map { abs($0 - $1) }.max() ?? 0
            iterations.append(ConsensusIteration(iteration: k, consensus: newConsensus, weights: next, maxWeightChange: maxChange))
            let done = abs(newConsensus - consensus) <= tolerance * max(1, abs(consensus)) && maxChange <= 1e-9
            weights = next
            consensus = newConsensus
            if done { converged = true; break }
        }
        // Share of prior weight held by models inside the consensus window (not rejected).
        let agreement = zip(values, prior).filter { abs($0.0 - consensus) < c * scale }.reduce(0) { $0 + $1.1 }
        return ConsensusReport(iterations: iterations, converged: converged, scale: scale, tuning: c,
                               finalConsensus: consensus, agreement: agreement,
                               spread: (values.max() ?? 0) - (values.min() ?? 0))
    }
}
