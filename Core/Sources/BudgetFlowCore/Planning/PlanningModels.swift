import Foundation

public enum BudgetPeriod: String, Codable, CaseIterable, Sendable {
    case weekly
    case monthly
    case yearly

    public var title: String {
        switch self {
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .yearly: return "Yearly"
        }
    }
}

public struct Budget: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Category groups or leaf categories this budget covers. Empty = all expenses.
    public var categories: [String]
    /// Accounts this budget covers. Empty = all accounts.
    public var accountIDs: [String]
    /// Spending limit in the reference currency (positive).
    public var limit: Decimal
    public var period: BudgetPeriod
    /// First day of the monthly cycle (1...28), e.g. 9 to follow a payday.
    public var cycleStartDay: Int
    /// Set for budgets mirrored from Wallet; those are refreshed on every sync.
    public var walletID: String?
    /// Wallet's own figure for the current period (spent, limit), as shown in the Wallet app.
    public var walletSpent: Decimal?

    public init(id: String = UUID().uuidString, name: String, categories: [String] = [], accountIDs: [String] = [],
                limit: Decimal, period: BudgetPeriod = .monthly, cycleStartDay: Int = 1) {
        self.id = id
        self.name = name
        self.categories = categories
        self.accountIDs = accountIDs
        self.limit = limit
        self.period = period
        self.cycleStartDay = min(max(cycleStartDay, 1), 28)
    }

    public func covers(_ t: LedgerTransaction) -> Bool {
        guard t.flowClass == .expense else { return false }
        if !accountIDs.isEmpty && !accountIDs.contains(t.accountID) { return false }
        if categories.isEmpty { return true }
        let leaf = CategoryTaxonomy.normalize(t.category)
        let group = CategoryTaxonomy.normalize(t.parentCategory)
        return categories.contains { c in
            let n = CategoryTaxonomy.normalize(c)
            return n == leaf || n == group
        }
    }

    /// The budget period containing `day` as [start, end] day numbers.
    public func periodRange(containing day: Int) -> ClosedRange<Int> {
        let c = CivilDate(dayNumber: day)
        switch period {
        case .weekly:
            // Weeks start on Monday.
            let offset = (c.weekday + 5) % 7
            let start = day - offset
            return start...(start + 6)
        case .monthly:
            var start = CivilDate(year: c.year, month: c.month, day: cycleStartDay)
            if c.day < cycleStartDay { start = start.adding(months: -1) }
            let next = start.adding(months: 1)
            return start.dayNumber...(next.dayNumber - 1)
        case .yearly:
            let start = CivilDate(year: c.year, month: 1, day: 1).dayNumber
            let end = CivilDate(year: c.year, month: 12, day: 31).dayNumber
            return start...end
        }
    }
}

public struct SavingsGoal: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Target amount in the reference currency.
    public var target: Decimal
    public var targetDate: CivilDate?
    /// Accounts whose combined balance counts toward the goal. Empty = the forecast scope.
    public var accountIDs: [String]
    public var walletID: String?
    /// Wallet goal state: active, paused, reached.
    public var walletState: String?

    public init(id: String = UUID().uuidString, name: String, target: Decimal, targetDate: CivilDate? = nil,
                accountIDs: [String] = []) {
        self.id = id
        self.name = name
        self.target = target
        self.targetDate = targetDate
        self.accountIDs = accountIDs
    }
}

public enum Recurrence: Codable, Hashable, Sendable {
    case once
    case weekly(interval: Int)
    /// Same day of month every `interval` months (clamped to month length).
    case monthly(interval: Int)
    case yearly

    public var title: String {
        switch self {
        case .once: return "Once"
        case .weekly(let n): return n == 1 ? "Weekly" : "Every \(n) weeks"
        case .monthly(let n): return n == 1 ? "Monthly" : "Every \(n) months"
        case .yearly: return "Yearly"
        }
    }
}

/// A known future income or bill ("planned payment") that the forecast schedules exactly.
public struct PlannedPayment: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Signed amount in the reference currency (+ income, − expense).
    public var amount: Decimal
    public var category: String
    public var accountID: String?
    public var start: CivilDate
    public var end: CivilDate?
    public var recurrence: Recurrence
    public var isActive: Bool
    public var walletID: String?

    public init(id: String = UUID().uuidString, name: String, amount: Decimal, category: String = "Others",
                accountID: String? = nil, start: CivilDate, end: CivilDate? = nil, recurrence: Recurrence = .monthly(interval: 1),
                isActive: Bool = true) {
        self.id = id
        self.name = name
        self.amount = amount
        self.category = category
        self.accountID = accountID
        self.start = start
        self.end = end
        self.recurrence = recurrence
        self.isActive = isActive
    }

    /// Occurrence days within [from, to] (inclusive day numbers).
    public func occurrences(from: Int, to: Int) -> [Int] {
        guard isActive, from <= to else { return [] }
        var out: [Int] = []
        let endDay = min(to, end?.dayNumber ?? Int.max)
        switch recurrence {
        case .once:
            let d = start.dayNumber
            if d >= from && d <= endDay { out.append(d) }
        case .weekly(let interval):
            let step = 7 * max(1, interval)
            var d = start.dayNumber
            if d < from {
                let k = (from - d + step - 1) / step
                d += k * step
            }
            while d <= endDay { out.append(d); d += step }
        case .monthly(let interval):
            let step = max(1, interval)
            var k = 0
            while true {
                let date = start.adding(months: k * step)
                let d = date.dayNumber
                if d > endDay { break }
                if d >= from { out.append(d) }
                k += 1
                if k > 2400 { break }
            }
        case .yearly:
            var k = 0
            while true {
                let date = start.adding(months: 12 * k)
                let d = date.dayNumber
                if d > endDay { break }
                if d >= from { out.append(d) }
                k += 1
                if k > 200 { break }
            }
        }
        return out
    }
}
