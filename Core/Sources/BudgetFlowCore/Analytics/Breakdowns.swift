import Foundation

/// Spending splits the Wallet app offers: by nature (must / need / want), by payee and by label.
public struct BreakdownRow: Hashable, Identifiable, Sendable {
    public var id: String { key }
    public var key: String
    public var spent: Double
    public var income: Double
    public var count: Int
    public var share: Double
}

public enum Breakdowns {
    public static let natures = ["must", "need", "want"]

    public static func natureTitle(_ n: String) -> String {
        switch n {
        case "must": return "Must have"
        case "need": return "Need"
        case "want": return "Want"
        default: return "Not set"
        }
    }

    static func rows(_ ts: [LedgerTransaction], key: (LedgerTransaction) -> [String]) -> [BreakdownRow] {
        var acc: [String: (Double, Double, Int)] = [:]
        for t in ts where t.flowClass == .expense || t.flowClass == .income {
            for k in key(t) {
                var v = acc[k] ?? (0, 0, 0)
                if t.refValue < 0 { v.0 += -t.refValue } else { v.1 += t.refValue }
                v.2 += 1
                acc[k] = v
            }
        }
        let total = acc.values.reduce(0) { $0 + $1.0 }
        return acc.map { BreakdownRow(key: $0.key, spent: $0.value.0, income: $0.value.1, count: $0.value.2,
                                      share: total > 0 ? $0.value.0 / total : 0) }
            .sorted { $0.spent == $1.spent ? $0.key < $1.key : $0.spent > $1.spent }
    }

    static func inRange(_ ts: [LedgerTransaction], from: Date, to: Date) -> [LedgerTransaction] {
        ts.filter { $0.date >= from && $0.date < to }
    }

    /// Expense split by Wallet's category nature. Categories without one fall under "none".
    public static func byNature(_ ts: [LedgerTransaction], nature: [String: String], from: Date, to: Date) -> [BreakdownRow] {
        rows(inRange(ts, from: from, to: to).filter { $0.flowClass == .expense }) { t in
            [nature[t.category] ?? nature[t.parentCategory] ?? "none"]
        }
    }

    /// Expense by payee/merchant; payees are trimmed and case-folded so "Grab" and "GRAB " merge.
    public static func byPayee(_ ts: [LedgerTransaction], from: Date, to: Date, limit: Int = 25) -> [BreakdownRow] {
        var display: [String: String] = [:]
        let r = rows(inRange(ts, from: from, to: to).filter { $0.flowClass == .expense }) { t in
            let p = t.payee.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { return [] }
            let k = p.lowercased()
            if display[k] == nil { display[k] = p }
            return [k]
        }
        return r.prefix(limit).map { var x = $0; x.key = display[x.key] ?? x.key; return x }
    }

    /// Expense and income per label; a record with two labels counts toward both.
    public static func byLabel(_ ts: [LedgerTransaction], from: Date, to: Date) -> [BreakdownRow] {
        rows(inRange(ts, from: from, to: to)) { $0.labels }
    }
}
