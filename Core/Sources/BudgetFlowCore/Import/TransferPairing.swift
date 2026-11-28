import Foundation

/// Links the two legs of transfers between tracked accounts so analytics can exclude them,
/// and leaves one-sided transfers (to/from untracked money) marked as external.
public enum TransferPairing {
    public struct Options: Sendable {
        /// Legs recorded separately (not by Wallet's transfer feature) may be minutes apart.
        public var maxSecondsApart: TimeInterval = 15 * 60
        /// Allowed relative difference in reference amounts (fees, FX spreads).
        public var maxRelativeDifference: Double = 0.02
        public init() {}
    }

    /// Returns a copy of `transactions` with `transferPairID` recomputed for every transfer leg.
    public static func pair(_ transactions: [LedgerTransaction], options: Options = Options()) -> [LedgerTransaction] {
        var result = transactions
        let transferIdx = result.indices.filter { result[$0].isTransfer && !result[$0].isAdjustment }
        for i in transferIdx { result[i].transferPairID = nil }

        let outs = transferIdx.filter { result[$0].refAmount < 0 }
        let ins = transferIdx.filter { result[$0].refAmount > 0 }
        var usedIn = Set<Int>()
        var usedOut = Set<Int>()

        struct Candidate { let out: Int; let inn: Int; let exact: Bool; let relDiff: Double; let seconds: Double }
        var candidates: [Candidate] = []
        // Bucket incoming legs by minute to keep matching near-linear.
        var inByMinute: [Int64: [Int]] = [:]
        for i in ins {
            let minute = Int64(floor(result[i].date.timeIntervalSince1970 / 60))
            inByMinute[minute, default: []].append(i)
        }
        let window = Int64(ceil(options.maxSecondsApart / 60))
        for o in outs {
            let out = result[o]
            let minute = Int64(floor(out.date.timeIntervalSince1970 / 60))
            let outAbs = abs(out.refValue)
            for m in (minute - window)...(minute + window) {
                for i in inByMinute[m] ?? [] {
                    let inn = result[i]
                    guard inn.accountID != out.accountID else { continue }
                    let seconds = abs(inn.date.timeIntervalSince(out.date))
                    guard seconds <= options.maxSecondsApart else { continue }
                    let inAbs = abs(inn.refValue)
                    let denom = max(outAbs, inAbs)
                    let relDiff = denom > 0 ? abs(outAbs - inAbs) / denom : 0
                    let exact = seconds < 0.001
                    // Wallet's own transfers share one timestamp; amounts can differ only by FX.
                    if exact || relDiff <= options.maxRelativeDifference {
                        candidates.append(Candidate(out: o, inn: i, exact: exact, relDiff: relDiff, seconds: seconds))
                    }
                }
            }
        }
        // Best matches first: same instant, then closest amounts, then closest times.
        candidates.sort { a, b in
            if a.exact != b.exact { return a.exact }
            if a.relDiff != b.relDiff { return a.relDiff < b.relDiff }
            if a.seconds != b.seconds { return a.seconds < b.seconds }
            return (result[a.out].id, result[a.inn].id) < (result[b.out].id, result[b.inn].id)
        }
        for c in candidates where !usedOut.contains(c.out) && !usedIn.contains(c.inn) {
            usedOut.insert(c.out)
            usedIn.insert(c.inn)
            let pairID = "pair-" + String(SHA256Digest.hex(string: result[c.out].id + "|" + result[c.inn].id).prefix(16))
            result[c.out].transferPairID = pairID
            result[c.inn].transferPairID = pairID
        }
        return result
    }
}
