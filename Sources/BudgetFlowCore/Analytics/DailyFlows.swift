import Foundation

/// Day-by-day cash flows of a set of accounts, in the reference currency.
///
/// For every local calendar day:
/// - `income` / `expense`: regular records (transfers and balance adjustments excluded), expense as a positive number;
/// - `transfer`: signed transfer legs inside the set — legs whose partner is outside the set, one-sided transfers,
///   and the fee/FX residue of internal pairs. Pairs fully inside the set cancel out;
/// - `adjustment`: signed balance corrections;
/// - `interest`: the part of `income` credited as interest on accounts with an interest schedule.
///
/// `net(i)` is therefore exactly the change of the set's recorded balance on day i.
public struct DailyFlows: Sendable {
    public var firstDay: Int
    public var income: [Double]
    public var expense: [Double]
    public var transfer: [Double]
    public var adjustment: [Double]
    public var interest: [Double]

    public init(firstDay: Int, count: Int) {
        self.firstDay = firstDay
        income = Array(repeating: 0, count: count)
        expense = Array(repeating: 0, count: count)
        transfer = Array(repeating: 0, count: count)
        adjustment = Array(repeating: 0, count: count)
        interest = Array(repeating: 0, count: count)
    }

    public var count: Int { income.count }
    public var lastDay: Int { firstDay + count - 1 }
    public var isEmpty: Bool { count == 0 }

    public func index(of day: Int) -> Int? {
        let i = day - firstDay
        return i >= 0 && i < count ? i : nil
    }

    public func net(_ i: Int) -> Double { income[i] - expense[i] + transfer[i] + adjustment[i] }
    public var netSeries: [Double] { (0..<count).map(net) }
    public var regularNet: [Double] { (0..<count).map { income[$0] - expense[$0] } }

    /// Days [from, to] (clamped to the available range).
    public func slice(from: Int, to: Int) -> DailyFlows {
        let lo = max(from, firstDay), hi = min(to, lastDay)
        guard lo <= hi else { return DailyFlows(firstDay: max(from, firstDay), count: 0) }
        var out = DailyFlows(firstDay: lo, count: 0)
        let a = lo - firstDay, b = hi - firstDay
        out.income = Array(income[a...b])
        out.expense = Array(expense[a...b])
        out.transfer = Array(transfer[a...b])
        out.adjustment = Array(adjustment[a...b])
        out.interest = Array(interest[a...b])
        return out
    }

    static let interestCategory = CategoryTaxonomy.normalize("Interests, dividends")

    /// Builds flows for `accountIDs` (nil = every account) over [from, to]; defaults to the data range.
    public static func build(transactions: [LedgerTransaction], accountIDs: Set<String>?, clock: DayClock,
                             from: Int? = nil, to: Int? = nil, interestAccounts: Set<String> = []) -> DailyFlows {
        let relevant = transactions.filter { accountIDs == nil || accountIDs!.contains($0.accountID) }
        guard !relevant.isEmpty || (from != nil && to != nil) else { return DailyFlows(firstDay: 0, count: 0) }
        let days = relevant.map { clock.dayNumber(for: $0.date) }
        let first = from ?? days.min() ?? 0
        let last = to ?? days.max() ?? first
        guard last >= first else { return DailyFlows(firstDay: first, count: 0) }
        var flows = DailyFlows(firstDay: first, count: last - first + 1)
        for (t, day) in zip(relevant, days) {
            let i = day - first
            guard i >= 0 && i < flows.count else { continue }
            let v = t.refValue
            switch t.flowClass {
            case .income:
                flows.income[i] += v
                if interestAccounts.contains(t.accountID) && CategoryTaxonomy.normalize(t.category) == interestCategory {
                    flows.interest[i] += v
                }
            case .expense:
                flows.expense[i] += -v
            case .internalTransfer, .externalTransfer:
                flows.transfer[i] += v
            case .adjustment:
                flows.adjustment[i] += v
            }
        }
        return flows
    }
}

/// Resolves a forecast scope to concrete account ids.
public enum ScopeResolver {
    public static func accountIDs(_ scope: ForecastScope, in snapshot: LedgerSnapshot) -> Set<String> {
        Set(snapshot.accounts.filter { scope.includes($0) }.map(\.id))
    }
}
