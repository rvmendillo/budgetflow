import Foundation

// Machine-learning residual learners. Each predicts the non-recurring daily residual from calendar
// features (known for any future day), then adds the recurring schedule — the same structure as the
// statistical structural models, so all of them can be backtested and converged together.

extension Families {
    static let ml = "Machine learning · residual learner"
}

/// Training data shared by the ML models: standardized calendar features, residual target and recency weights.
public struct MLData: Sendable {
    public static let featureNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "sin(day of month)", "cos(day of month)",
                                      "Days to month end", "First 3 days", "Last 3 days", "Mid-month (15±1)", "sin(month)", "cos(month)"]
    public var x: [[Double]]
    public var y: [Double]
    public var w: [Double]
    /// Standardized features for days origin+1 … origin+horizon.
    public var future: [[Double]]
    public var scheduled: [Double]
    public var p: Int { MLData.featureNames.count }
    public var n: Int { y.count }

    public static let minimumDays = 90

    /// Raw calendar features of a day.
    public static func features(day: Int) -> [Double] {
        let c = CivilDate(dayNumber: day)
        let first = CivilDate(year: c.year, month: c.month, day: 1).dayNumber
        let next = c.month == 12 ? CivilDate(year: c.year + 1, month: 1, day: 1).dayNumber : CivilDate(year: c.year, month: c.month + 1, day: 1).dayNumber
        let dim = Double(next - first), dom = Double(c.day)
        var f = [Double](repeating: 0, count: 7)
        f[c.weekday - 1] = 1
        let a = 2 * Double.pi * (dom - 1) / dim, m = 2 * Double.pi * Double(c.month - 1) / 12
        f += [sin(a), cos(a), (dim - dom) / 30, dom <= 3 ? 1 : 0, dim - dom < 3 ? 1 : 0, abs(dom - 15) <= 1 ? 1 : 0, sin(m), cos(m)]
        return f
    }

    public init?(_ ctx: ModelContext, horizon: Int, halfLife: Double = 120, maxDays: Int = 365) {
        let r = ctx.residual
        guard r.count >= MLData.minimumDays else { return nil }
        let start = max(0, r.count - maxDays)
        var raw = (start..<r.count).map { MLData.features(day: ctx.day($0)) }
        var fut = (0..<horizon).map { MLData.features(day: ctx.origin + 1 + $0) }
        let p = raw[0].count
        for j in 0..<p {
            let col = raw.map { $0[j] }
            let mu = Stats.mean(col), sd = Stats.standardDeviation(col)
            let s = sd > 1e-9 ? sd : 1
            for i in raw.indices { raw[i][j] = (raw[i][j] - mu) / s }
            for i in fut.indices { fut[i][j] = (fut[i][j] - mu) / s }
        }
        let n = r.count - start
        x = raw
        y = Array(r[start...])
        w = (0..<n).map { pow(0.5, Double(n - 1 - $0) / halfLife) }
        future = fut
        scheduled = Schedule.expected(ctx.streams, origin: ctx.origin, horizon: horizon).net
    }

    func output(_ residual: [Double], _ params: [CalcValue]) -> ModelRun {
        ModelRun(daily: zip(scheduled, residual).map { $0 + $1 },
                 parameters: params + [CalcValue("Training days", Double(n), .days),
                                       CalcValue("Predicted residual over horizon", Stats.sum(residual), .money),
                                       CalcValue("Scheduled recurring over horizon", Stats.sum(scheduled), .money)])
    }
}

// MARK: - Linear algebra

enum LinAlg {
    /// Solves A·x = b for a small symmetric positive-definite A (Gaussian elimination with partial pivoting).
    static func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a, v = b
        let n = b.count
        for c in 0..<n {
            guard let piv = (c..<n).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }), abs(m[piv][c]) > 1e-12 else { return nil }
            m.swapAt(c, piv); v.swapAt(c, piv)
            for r in (c + 1)..<max(c + 1, n) {
                let f = m[r][c] / m[c][c]
                if f == 0 { continue }
                for k in c..<n { m[r][k] -= f * m[c][k] }
                v[r] -= f * v[c]
            }
        }
        var out = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = v[r]
            for k in (r + 1)..<max(r + 1, n) { s -= m[r][k] * out[k] }
            out[r] = s / m[r][r]
        }
        return out
    }

    /// Non-negative least squares min ‖A·x − b‖² + ε‖x‖², x ≥ 0, by cyclic coordinate descent.
    static func nnls(_ a: [[Double]], _ b: [Double], ridge: Double = 1e-6, sweeps: Int = 1000) -> [Double] {
        guard let m = a.first?.count, m > 0 else { return [] }
        var g = Array(repeating: Array(repeating: 0.0, count: m), count: m)
        var c = Array(repeating: 0.0, count: m)
        for (row, t) in zip(a, b) {
            for i in 0..<m {
                c[i] += row[i] * t
                for j in 0..<m { g[i][j] += row[i] * row[j] }
            }
        }
        let scale = max(1e-12, (0..<m).map { g[$0][$0] }.max() ?? 1)
        for i in 0..<m { g[i][i] += ridge * scale }
        var x = Array(repeating: 1.0 / Double(m), count: m)
        for _ in 0..<sweeps {
            var change = 0.0
            for j in 0..<m where g[j][j] > 0 {
                var s = c[j]
                for k in 0..<m where k != j { s -= g[j][k] * x[k] }
                let nx = max(0, s / g[j][j])
                change = max(change, abs(nx - x[j]))
                x[j] = nx
            }
            if change < 1e-12 { break }
        }
        return x
    }
}

// MARK: - Regression tree (histogram CART)

/// Feature values bucketed into ≤ `maxBins` quantile bins, so each split scan is O(rows + bins).
struct BinnedFeatures {
    var edges: [[Double]]
    var bins: [[UInt8]] // [feature][row]

    init(_ x: [[Double]], maxBins: Int = 16) {
        let p = x.first?.count ?? 0
        edges = []
        bins = []
        for j in 0..<p {
            let col = x.map { $0[j] }
            let sorted = col.sorted()
            var e: [Double] = []
            for q in 1..<maxBins {
                let v = Stats.quantileSorted(sorted, Double(q) / Double(maxBins))
                if e.last.map({ v > $0 + 1e-12 }) ?? true, v < (sorted.last ?? v) { e.append(v) }
            }
            edges.append(e)
            bins.append(col.map { v in UInt8(e.firstIndex(where: { v <= $0 }) ?? e.count) })
        }
    }
}

struct RegressionTree: Sendable {
    // Flat node arrays: feature < 0 marks a leaf.
    var feature: [Int] = []
    var threshold: [Double] = []
    var left: [Int] = []
    var right: [Int] = []
    var value: [Double] = []

    func predict(_ x: [Double]) -> Double {
        var i = 0
        while feature[i] >= 0 { i = x[feature[i]] <= threshold[i] ? left[i] : right[i] }
        return value[i]
    }

    /// Weighted least-squares tree on target `g` with row weights `w` (zero weight = not in sample).
    static func fit(_ data: BinnedFeatures, g: [Double], w: [Double], maxDepth: Int, minLeaf: Int = 5,
                    featuresPerSplit: Int? = nil, rng: inout SeededGenerator) -> RegressionTree {
        var t = RegressionTree()
        let p = data.edges.count
        func leafValue(_ rows: [Int]) -> Double {
            var sw = 0.0, sg = 0.0
            for i in rows { sw += w[i]; sg += w[i] * g[i] }
            return sw > 0 ? sg / sw : 0
        }
        func build(_ rows: [Int], depth: Int) -> Int {
            let id = t.feature.count
            t.feature.append(-1); t.threshold.append(0); t.left.append(-1); t.right.append(-1); t.value.append(leafValue(rows))
            guard depth < maxDepth, rows.count >= 2 * minLeaf else { return id }
            var feats = Array(0..<p)
            if let k = featuresPerSplit, k < p {
                for i in 0..<k { feats.swapAt(i, i + rng.nextInt(p - i)) }
                feats = Array(feats.prefix(k))
            }
            var totalW = 0.0, totalG = 0.0
            for i in rows { totalW += w[i]; totalG += w[i] * g[i] }
            guard totalW > 0 else { return id }
            let base = totalG * totalG / totalW
            var best = (gain: 1e-12, f: -1, b: -1)
            for f in feats {
                let nb = data.edges[f].count + 1
                guard nb > 1 else { continue }
                var hw = [Double](repeating: 0, count: nb), hg = hw, hc = [Int](repeating: 0, count: nb)
                for i in rows {
                    let b = Int(data.bins[f][i])
                    hw[b] += w[i]; hg[b] += w[i] * g[i]; hc[b] += 1
                }
                var lw = 0.0, lg = 0.0, lc = 0
                for b in 0..<(nb - 1) {
                    lw += hw[b]; lg += hg[b]; lc += hc[b]
                    let rw = totalW - lw, rc = rows.count - lc
                    guard lc >= minLeaf, rc >= minLeaf, lw > 0, rw > 0 else { continue }
                    let rg = totalG - lg
                    let gain = lg * lg / lw + rg * rg / rw - base
                    if gain > best.gain { best = (gain, f, b) }
                }
            }
            guard best.f >= 0 else { return id }
            let l = rows.filter { Int(data.bins[best.f][$0]) <= best.b }
            let r = rows.filter { Int(data.bins[best.f][$0]) > best.b }
            t.feature[id] = best.f
            t.threshold[id] = data.edges[best.f][best.b]
            let li = build(l, depth: depth + 1)
            let ri = build(r, depth: depth + 1)
            t.left[id] = li; t.right[id] = ri
            return id
        }
        _ = build(Array(0..<g.count), depth: 0)
        return t
    }
}

// MARK: - Models

/// ML1 — ridge regression on calendar features; λ chosen on a 60-day holdout.
public struct RidgeModel: ForecastModel {
    public init() {}
    public var id: String { "ml-ridge" }
    public var name: String { "Ridge regression" }
    public var family: String { Families.ml }
    public var formula: String { "β = argmin Σ λᵢ(rᵢ − β₀ − xᵢᵀβ)² + α‖β‖²; ŷ(d) = scheduled(d) + β₀ + x(d)ᵀβ, α ∈ {0.1, 1, 10} by holdout" }

    static func fit(_ x: [[Double]], _ y: [Double], _ w: [Double], alpha: Double) -> (b0: Double, beta: [Double])? {
        let p = x.first?.count ?? 0
        let sw = w.reduce(0, +)
        guard sw > 0, p > 0 else { return nil }
        let xm = (0..<p).map { j in zip(x, w).reduce(0) { $0 + $1.0[j] * $1.1 } / sw }
        let ym = zip(y, w).reduce(0) { $0 + $1.0 * $1.1 } / sw
        var a = Array(repeating: Array(repeating: 0.0, count: p), count: p), b = Array(repeating: 0.0, count: p)
        for i in x.indices {
            let xc = (0..<p).map { x[i][$0] - xm[$0] }, yc = y[i] - ym
            for j in 0..<p {
                b[j] += w[i] * xc[j] * yc
                for k in 0..<p { a[j][k] += w[i] * xc[j] * xc[k] }
            }
        }
        for j in 0..<p { a[j][j] += alpha * sw }
        guard let beta = LinAlg.solve(a, b) else { return nil }
        return (ym - zip(xm, beta).reduce(0) { $0 + $1.0 * $1.1 }, beta)
    }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard let d = MLData(ctx, horizon: horizon) else { return nil }
        let split = d.n - 60
        var bestAlpha = 1.0, bestErr = Double.infinity
        for alpha in [0.1, 1, 10] {
            guard let f = RidgeModel.fit(Array(d.x[..<split]), Array(d.y[..<split]), Array(d.w[..<split]), alpha: alpha) else { continue }
            let err = (split..<d.n).reduce(0.0) { acc, i in acc + abs(d.y[i] - f.b0 - zip(d.x[i], f.beta).reduce(0) { $0 + $1.0 * $1.1 }) }
            if err < bestErr { bestErr = err; bestAlpha = alpha }
        }
        guard let f = RidgeModel.fit(d.x, d.y, d.w, alpha: bestAlpha) else { return nil }
        let pred = d.future.map { row in f.b0 + zip(row, f.beta).reduce(0) { $0 + $1.0 * $1.1 } }
        let top = f.beta.indices.sorted { abs(f.beta[$0]) > abs(f.beta[$1]) }.prefix(4)
        return d.output(pred, [CalcValue("Penalty α", bestAlpha, .plain), CalcValue("Intercept β₀", f.b0, .money)]
                        + top.map { CalcValue("β · \(MLData.featureNames[$0])", f.beta[$0], .money) })
    }
}

/// ML2 — gradient-boosted regression trees with Huber loss (robust to one-off spikes).
public struct GradientBoostingModel: ForecastModel {
    public var rounds = 150, depth = 3, learningRate = 0.05, subsample = 0.8
    public init() {}
    public var id: String { "ml-gbm" }
    public var name: String { "Gradient boosting" }
    public var family: String { Families.ml }
    public var formula: String { "F₀ = weighted mean; Fₘ = Fₘ₋₁ + η·treeₘ(clip(r − Fₘ₋₁, δₘ)), δₘ = 90th pct |r − Fₘ₋₁|; \(rounds) rounds, depth \(depth), η = \(learningRate)" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard let d = MLData(ctx, horizon: horizon) else { return nil }
        let bins = BinnedFeatures(d.x)
        var rng = SeededGenerator(seed: 11)
        let f0 = Stats.weightedMean(d.y, weights: d.w)
        var fit = [Double](repeating: f0, count: d.n)
        var pred = [Double](repeating: f0, count: horizon)
        for _ in 0..<rounds {
            let res = zip(d.y, fit).map { $0 - $1 }
            let delta = max(1e-9, Stats.quantile(res.map(abs), 0.9))
            let g = res.map { max(-delta, min(delta, $0)) }
            let w = d.w.map { rng.nextUnit() < subsample ? $0 : 0 }
            let tree = RegressionTree.fit(bins, g: g, w: w, maxDepth: depth, rng: &rng)
            for i in 0..<d.n { fit[i] += learningRate * tree.predict(d.x[i]) }
            for k in 0..<horizon { pred[k] += learningRate * tree.predict(d.future[k]) }
        }
        let mae = Stats.weightedMean(zip(d.y, fit).map { abs($0 - $1) }, weights: d.w)
        return d.output(pred, [CalcValue("Rounds", Double(rounds), .count), CalcValue("Tree depth", Double(depth), .count),
                               CalcValue("Learning rate η", learningRate, .ratio), CalcValue("Training MAE / day", mae, .money)])
    }
}

/// ML3 — random forest: bagged trees with random feature subsets.
public struct RandomForestModel: ForecastModel {
    public var trees = 60, depth = 5
    public init() {}
    public var id: String { "ml-forest" }
    public var name: String { "Random forest" }
    public var family: String { Families.ml }
    public var formula: String { "ŷ(d) = scheduled(d) + (1/T)·Σₜ treeₜ(x(d)); bootstrap rows, √p features per split, T = \(trees), depth \(depth)" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard let d = MLData(ctx, horizon: horizon) else { return nil }
        let bins = BinnedFeatures(d.x)
        var rng = SeededGenerator(seed: 23)
        let mtry = max(1, Int(Double(d.p).squareRoot().rounded()))
        var pred = [Double](repeating: 0, count: horizon)
        var oobSum = [Double](repeating: 0, count: d.n), oobCount = [Int](repeating: 0, count: d.n)
        for _ in 0..<trees {
            var counts = [Double](repeating: 0, count: d.n)
            for _ in 0..<d.n { counts[rng.nextInt(d.n)] += 1 }
            let w = zip(d.w, counts).map { $0 * $1 }
            let tree = RegressionTree.fit(bins, g: d.y, w: w, maxDepth: depth, featuresPerSplit: mtry, rng: &rng)
            for k in 0..<horizon { pred[k] += tree.predict(d.future[k]) / Double(trees) }
            for i in 0..<d.n where counts[i] == 0 { oobSum[i] += tree.predict(d.x[i]); oobCount[i] += 1 }
        }
        let oob = (0..<d.n).filter { oobCount[$0] > 0 }.map { abs(d.y[$0] - oobSum[$0] / Double(oobCount[$0])) }
        return d.output(pred, [CalcValue("Trees", Double(trees), .count), CalcValue("Max depth", Double(depth), .count),
                               CalcValue("Features per split", Double(mtry), .count), CalcValue("Out-of-bag MAE / day", Stats.mean(oob), .money)])
    }
}

/// ML4 — k-nearest-neighbour regression: each future day borrows the residuals of the k past days that looked
/// most like it on the calendar (same weekday, similar day of month, payday markers), favouring recent ones.
public struct KNNAnalogModel: ForecastModel {
    public var k = 10
    public init() {}
    public var id: String { "ml-knn" }
    public var name: String { "Nearest-neighbour days" }
    public var family: String { Families.ml }
    public var formula: String { "ŷ(d) = scheduled(d) + Σⱼ wⱼ·rⱼ / Σⱼ wⱼ over the k = \(k) training days nearest to x(d), wⱼ = λⱼ / (‖x(d) − xⱼ‖ + ε)" }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard let d = MLData(ctx, horizon: horizon), d.n >= k else { return nil }
        var nearest: [Double] = []
        let pred = d.future.map { q -> Double in
            let dist = d.x.map { row in zip(row, q).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot() }
            let idx = dist.indices.sorted { dist[$0] < dist[$1] }.prefix(k)
            nearest.append(dist[idx.first!])
            var s = 0.0, ws = 0.0
            for i in idx {
                let wt = d.w[i] / (dist[i] + 0.1)
                s += wt * d.y[i]; ws += wt
            }
            return ws > 0 ? s / ws : 0
        }
        return d.output(pred, [CalcValue("Neighbours k", Double(k), .count),
                               CalcValue("Mean nearest distance", Stats.mean(nearest), .plain)])
    }
}

/// ML5 — one-hidden-layer neural network (tanh), Adam, L2; epochs chosen by early stopping on the last 20%.
public struct MLPModel: ForecastModel {
    public var hidden = 16, maxEpochs = 300, learningRate = 0.01, l2 = 1e-3
    public init() {}
    public var id: String { "ml-mlp" }
    public var name: String { "Neural network (MLP)" }
    public var family: String { Families.ml }
    public var formula: String { "ŷ = scheduled + σ_y·(v·tanh(W·x + b) + c) + μ_y; Adam, weighted MSE + \(l2)·‖θ‖², \(hidden) hidden units, epochs by early stopping" }

    struct Net {
        var w: [[Double]], b: [Double], v: [Double], c: Double
        func predict(_ x: [Double]) -> Double {
            var out = c
            for h in w.indices { out += v[h] * tanh(zip(w[h], x).reduce(b[h]) { $0 + $1.0 * $1.1 }) }
            return out
        }
    }

    func train(_ x: [[Double]], _ y: [Double], _ wt: [Double], epochs: Int, validation: ([[Double]], [Double])? = nil) -> (Net, Int) {
        let p = x.first?.count ?? 0
        var rng = SeededGenerator(seed: 5)
        let s = 1 / Double(p).squareRoot()
        var net = Net(w: (0..<hidden).map { _ in (0..<p).map { _ in (rng.nextUnit() * 2 - 1) * s } },
                      b: [Double](repeating: 0, count: hidden), v: (0..<hidden).map { _ in (rng.nextUnit() * 2 - 1) * 0.1 }, c: 0)
        // Flattened parameter view for Adam.
        let count = hidden * p + hidden + hidden + 1
        var m = [Double](repeating: 0, count: count), vv = m
        let b1 = 0.9, b2 = 0.999
        let sw = max(1e-12, wt.reduce(0, +))
        var best = (loss: Double.infinity, epoch: 0, net: net)
        for e in 1...max(1, epochs) {
            var grad = [Double](repeating: 0, count: count)
            for i in x.indices where wt[i] > 0 {
                let pre = (0..<hidden).map { h in zip(net.w[h], x[i]).reduce(net.b[h]) { $0 + $1.0 * $1.1 } }
                let act = pre.map(tanh)
                let out = zip(net.v, act).reduce(net.c) { $0 + $1.0 * $1.1 }
                let err = 2 * wt[i] * (out - y[i]) / sw
                var o = 0
                for h in 0..<hidden {
                    let dh = err * net.v[h] * (1 - act[h] * act[h])
                    for j in 0..<p { grad[o + j] += dh * x[i][j] }
                    o += p
                }
                for h in 0..<hidden { grad[hidden * p + h] += err * net.v[h] * (1 - act[h] * act[h]) }
                for h in 0..<hidden { grad[hidden * p + hidden + h] += err * act[h] }
                grad[count - 1] += err
            }
            var o = 0
            func step(_ value: inout Double, _ idx: Int, decay: Bool) {
                let g = grad[idx] + (decay ? 2 * l2 * value : 0)
                m[idx] = b1 * m[idx] + (1 - b1) * g
                vv[idx] = b2 * vv[idx] + (1 - b2) * g * g
                let mh = m[idx] / (1 - pow(b1, Double(e))), vh = vv[idx] / (1 - pow(b2, Double(e)))
                value -= learningRate * mh / (vh.squareRoot() + 1e-8)
            }
            for h in 0..<hidden { for j in 0..<p { step(&net.w[h][j], o + j, decay: true) }; o += p }
            for h in 0..<hidden { step(&net.b[h], hidden * p + h, decay: false) }
            for h in 0..<hidden { step(&net.v[h], hidden * p + hidden + h, decay: true) }
            step(&net.c, count - 1, decay: false)
            if let (vx, vy) = validation {
                let loss = zip(vx, vy).reduce(0.0) { $0 + pow(net.predict($1.0) - $1.1, 2) } / Double(max(1, vy.count))
                if loss < best.loss { best = (loss, e, net) }
            }
        }
        return validation == nil ? (net, epochs) : (best.net, best.epoch)
    }

    public func run(_ ctx: ModelContext, horizon: Int) -> ModelRun? {
        guard let d = MLData(ctx, horizon: horizon) else { return nil }
        let mu = Stats.weightedMean(d.y, weights: d.w)
        let sd = max(1e-9, Stats.standardDeviation(d.y))
        let ys = d.y.map { ($0 - mu) / sd }
        let split = Int(Double(d.n) * 0.8)
        let (_, epochs) = train(Array(d.x[..<split]), Array(ys[..<split]), Array(d.w[..<split]), epochs: maxEpochs,
                                validation: (Array(d.x[split...]), Array(ys[split...])))
        let (net, _) = train(d.x, ys, d.w, epochs: max(10, epochs))
        let pred = d.future.map { mu + sd * net.predict($0) }
        return d.output(pred, [CalcValue("Hidden units", Double(hidden), .count), CalcValue("Epochs (early stopping)", Double(max(10, epochs)), .count),
                               CalcValue("L2 penalty", l2, .plain)])
    }
}
