import Foundation

public struct BudgetStatus: Identifiable, Hashable, Sendable {
    public var id: String { budget.id }
    public var budget: Budget
    public var periodStart: Int
    public var periodEnd: Int
    public var spent: Double
    public var limit: Double
    public var elapsedDays: Int
    public var totalDays: Int
    /// Spent so far extrapolated at the current pace.
    public var paceProjection: Double
    /// Spent so far + typical daily spending (prior 90 days) for the remaining days.
    public var historyProjection: Double
    /// Average of the two projections.
    public var projected: Double
    public var remaining: Double { limit - spent }
    public var remainingDays: Int { max(0, totalDays - elapsedDays) }
    public var dailyAllowance: Double? { remainingDays > 0 ? max(0, remaining) / Double(remainingDays) : nil }
    public var usage: Double { limit > 0 ? spent / limit : 0 }
    public var projectedUsage: Double { limit > 0 ? projected / limit : 0 }
}

public enum PlanningEngine {
    public static func budgetStatus(_ budget: Budget, snapshot: LedgerSnapshot, today: Int) -> BudgetStatus {
        let clock = DayClock(timeZone: snapshot.settings.timeZone)
        let range = budget.periodRange(containing: today)
        var spent = 0.0
        var priorSpend = 0.0
        let priorFrom = range.lowerBound - 90, priorTo = range.lowerBound - 1
        for t in snapshot.transactions where budget.covers(t) {
            let d = clock.dayNumber(for: t.date)
            if d >= range.lowerBound && d <= min(today, range.upperBound) { spent += -t.refValue }
            if d >= priorFrom && d <= priorTo { priorSpend += -t.refValue }
        }
        let total = range.upperBound - range.lowerBound + 1
        let elapsed = max(1, min(total, today - range.lowerBound + 1))
        let pace = spent / Double(elapsed) * Double(total)
        let history = spent + priorSpend / 90 * Double(total - elapsed)
        return BudgetStatus(budget: budget, periodStart: range.lowerBound, periodEnd: range.upperBound, spent: spent,
                            limit: budget.limit.doubleValue, elapsedDays: elapsed, totalDays: total,
                            paceProjection: pace, historyProjection: history, projected: (pace + history) / 2)
    }

    /// Suggested monthly limits per category group: the median of the last 6 complete months.
    public static func suggestedBudgets(snapshot: LedgerSnapshot, today: Int) -> [(group: String, monthly: Double)] {
        let clock = DayClock(timeZone: snapshot.settings.timeZone)
        let now = CivilDate(dayNumber: today)
        let thisMonth = CivilDate(year: now.year, month: now.month, day: 1)
        var byGroupMonth: [String: [Int: Double]] = [:]
        for t in snapshot.transactions where t.flowClass == .expense {
            let c = clock.civil(for: t.date)
            let m = CivilDate(year: c.year, month: c.month, day: 1)
            let offset = thisMonth.monthIndex - m.monthIndex
            guard offset >= 1 && offset <= 6 else { continue }
            byGroupMonth[t.parentCategory, default: [:]][offset, default: 0] += -t.refValue
        }
        return byGroupMonth.map { group, months in
            let values = (1...6).map { months[$0] ?? 0 }
            return (group, Stats.median(values))
        }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
    }
}
