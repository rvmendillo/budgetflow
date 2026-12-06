import Foundation

/// One scored part of the financial health score. Every number is shown with the formula that made it.
public struct HealthComponent: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public var key: String
    public var title: String
    /// Measured value, formatted by the UI according to `unit`.
    public var value: Double
    public var unit: Unit
    /// 0...1
    public var score: Double
    public var weight: Double
    public var formula: String
    public var target: String

    public enum Unit: String, Sendable { case percent, months, ratio }
}

public struct Insight: Identifiable, Hashable, Sendable {
    public enum Severity: Int, Comparable, Sendable {
        case good = 0, info = 1, warning = 2, alert = 3
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }
    public var id: String { title }
    public var severity: Severity
    public var title: String
    public var detail: String
}

public struct CategoryMove: Identifiable, Hashable, Sendable {
    public var id: String { group }
    public var group: String
    public var current: Double
    public var previous: Double
    public var delta: Double { current - previous }
}

public struct UpcomingItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var day: Int
    public var name: String
    /// Signed reference-currency amount.
    public var amount: Double
    public var source: String
}

/// Needs / wants / savings split of average monthly income (the 50/30/20 guideline).
public struct IncomeSplit: Hashable, Sendable {
    public var months: Int
    public var income: Double
    public var needs: Double
    public var wants: Double
    public var unclassified: Double
    public var saved: Double { income - needs - wants - unclassified }
    public func share(_ v: Double) -> Double? { income > 0 ? v / income : nil }
}

public struct FinancialReview: Sendable {
    public var score: Double
    public var grade: String
    public var components: [HealthComponent]
    public var split: IncomeSplit?
    public var movers: [CategoryMove]
    public var upcoming: [UpcomingItem]
    public var upcomingNet: Double
    public var liquidAfterUpcoming: Double
    public var subscriptions: [RecurringStream]
    public var subscriptionsMonthly: Double
    public var debtsNet: Double
    public var averageMonthlyIncome: Double
    public var averageMonthlyExpense: Double
    public var insights: [Insight]
}

public enum ReviewEngine {
    /// Linear ramp: 0 at `zero`, 1 at `one` (works in either direction), clamped.
    public static func ramp(_ x: Double, zero: Double, one: Double) -> Double {
        guard one != zero else { return x >= one ? 1 : 0 }
        return min(1, max(0, (x - zero) / (one - zero)))
    }

    public static func grade(_ score: Double) -> String {
        switch score {
        case 85...: return "Excellent"
        case 70..<85: return "Good"
        case 55..<70: return "Fair"
        case 40..<55: return "Needs attention"
        default: return "At risk"
        }
    }

    public static func review(snapshot: LedgerSnapshot, report: InsightReport, budgets: [BudgetStatus], today: Int,
                              now: Date = Date()) -> FinancialReview {
        let clock = DayClock(timeZone: snapshot.settings.timeZone)
        // Last three complete months (fall back to whatever complete months exist).
        let complete = report.months.filter { m in
            m.coveredDays >= CivilDate.daysInMonth(year: m.month.year, month: m.month.month) - 1
                && CivilDate(year: m.month.year, month: m.month.month, day: 1).adding(months: 1).dayNumber <= today
        }
        let recent = Array(complete.suffix(3))
        let avgIncome = recent.isEmpty ? report.last30Income : Stats.mean(recent.map(\.income))
        let avgExpense = recent.isEmpty ? report.last30Expense : Stats.mean(recent.map(\.expense))
        var components: [HealthComponent] = []

        // 1. Savings rate over the window (total saved ÷ total earned, so a bonus month doesn't dominate).
        let totIn = recent.reduce(0) { $0 + $1.income }, totOut = recent.reduce(0) { $0 + $1.expense }
        if totIn > 0 {
            let rate = (totIn - totOut) / totIn
            components.append(HealthComponent(key: "savings", title: "Savings rate", value: rate, unit: .percent,
                                              score: ramp(rate, zero: 0, one: 0.2), weight: 25,
                                              formula: "(income − spending) ÷ income over the last \(recent.count) complete months",
                                              target: "20% or more scores full marks; 0% or less scores zero"))
        }
        // 2. Emergency fund.
        if avgExpense > 0 {
            let months = report.liquid / avgExpense
            components.append(HealthComponent(key: "emergency", title: "Emergency fund", value: months, unit: .months,
                                              score: ramp(months, zero: 0, one: 6), weight: 20,
                                              formula: "cash, bank, e-wallet and savings ÷ average monthly spending",
                                              target: "6 months of spending scores full marks"))
        }
        // 3. Budget adherence.
        let active = budgets.filter { $0.limit > 0 }
        if !active.isEmpty {
            let onTrack = Double(active.filter { $0.projected <= $0.limit }.count) / Double(active.count)
            components.append(HealthComponent(key: "budgets", title: "Budgets on track", value: onTrack, unit: .percent,
                                              score: onTrack, weight: 15,
                                              formula: "budgets whose projected period total stays within the limit ÷ all budgets",
                                              target: "every budget on track scores full marks"))
        }
        // 4. Debt load: card/loan balances plus money you owe people, against a year of income.
        let owedPeople = snapshot.debtList.filter { $0.direction == .borrowed }.reduce(0.0) { $0 + $1.remaining.doubleValue }
        if avgIncome > 0 {
            let ratio = (report.debt + owedPeople) / (avgIncome * 12)
            components.append(HealthComponent(key: "debt", title: "Debt load", value: ratio, unit: .ratio,
                                              score: ramp(ratio, zero: 0.5, one: 0), weight: 15,
                                              formula: "(card and loan balances + money you owe people) ÷ 12 months of income",
                                              target: "no debt scores full marks; half a year's income or more scores zero"))
        }
        // 5. Spending trend.
        if let change = report.spendingChange {
            components.append(HealthComponent(key: "trend", title: "Spending trend", value: change, unit: .percent,
                                              score: ramp(change, zero: 0.25, one: -0.10), weight: 10,
                                              formula: "last 30 days' spending ÷ the 30 days before − 1",
                                              target: "10% lower scores full marks; 25% higher scores zero"))
        }
        // 6. Income stability.
        if let cv = report.incomeVariability {
            components.append(HealthComponent(key: "stability", title: "Income stability", value: cv, unit: .ratio,
                                              score: ramp(cv, zero: 0.6, one: 0.1), weight: 15,
                                              formula: "standard deviation ÷ mean of monthly income (last 12 complete months)",
                                              target: "variation of 0.1 or less scores full marks; 0.6 or more scores zero"))
        }
        let wsum = components.reduce(0) { $0 + $1.weight }
        let score = wsum > 0 ? 100 * components.reduce(0) { $0 + $1.score * $1.weight } / wsum : 0

        // 50/30/20 split from Wallet's category natures over the same months.
        var split: IncomeSplit?
        if let nature = snapshot.settings.categoryNature, !nature.isEmpty, let first = recent.first, let last = recent.last {
            let from = clock.startOfDay(CivilDate(year: first.month.year, month: first.month.month, day: 1).dayNumber)
            let to = clock.startOfDay(CivilDate(year: last.month.year, month: last.month.month, day: 1).adding(months: 1).dayNumber)
            let rows = Breakdowns.byNature(snapshot.transactions, nature: nature, from: from, to: to)
            let n = Double(recent.count)
            func total(_ keys: Set<String>) -> Double { rows.filter { keys.contains($0.key) }.reduce(0) { $0 + $1.spent } / n }
            split = IncomeSplit(months: recent.count, income: avgIncome, needs: total(["must", "need"]), wants: total(["want"]),
                                unclassified: total(["none"]))
        }

        // Category movers: this month so far vs the same days last month.
        let movers = report.categoriesThisMonth.map { CategoryMove(group: $0.group, current: $0.total, previous: $0.previousTotal) }
            .filter { abs($0.delta) >= 1 }
            .sorted { abs($0.delta) > abs($1.delta) }
            .prefix(6)

        // Next 30 days: planned payments plus active monthly recurring flows not already planned.
        var upcoming: [UpcomingItem] = []
        for p in snapshot.plannedPayments {
            for d in p.occurrences(from: today + 1, to: today + 30) {
                upcoming.append(UpcomingItem(id: "\(p.id)-\(d)", day: d, name: p.name, amount: p.amount.doubleValue,
                                             source: p.walletID != nil ? "Wallet planned payment" : "Planned payment"))
            }
        }
        let plannedNames = Set(snapshot.plannedPayments.map { $0.name.lowercased() })
        for s in report.recurring where s.isActive && s.confidence >= 0.5 && !plannedNames.contains(s.title.lowercased()) {
            var next = s.lastDay + Int(s.cadence.approximateDays.rounded())
            while next <= today { next += Int(s.cadence.approximateDays.rounded()) }
            if next <= today + 30 {
                let month = CivilDate(dayNumber: next).month
                upcoming.append(UpcomingItem(id: "\(s.id)-\(next)", day: next, name: s.title,
                                             amount: Double(s.direction) * s.expectedAmount(month: month), source: "Detected recurring"))
            }
        }
        upcoming.sort { $0.day == $1.day ? $0.amount < $1.amount : $0.day < $1.day }
        let upcomingNet = upcoming.reduce(0) { $0 + $1.amount }

        let subs = report.recurring.filter { $0.isActive && $0.direction < 0 }.sorted { abs($0.monthlyEquivalent) > abs($1.monthlyEquivalent) }
        let subsMonthly = subs.reduce(0) { $0 + abs($1.monthlyEquivalent) }
        let debtsNet = snapshot.debtList.reduce(0.0) { $0 + $1.signedRemaining.doubleValue }

        // Synthesis: plain-language findings, worst first.
        var insights: [Insight] = []
        func add(_ s: Insight.Severity, _ t: String, _ d: String) { insights.append(Insight(severity: s, title: t, detail: d)) }
        if let c = components.first(where: { $0.key == "savings" }) {
            if c.value < 0 { add(.alert, "Spending more than you earn", "Over the last \(recent.count) months spending exceeded income by \(pct(-c.value)) of income.") }
            else if c.value < 0.1 { add(.warning, "Thin savings margin", "You keep \(pct(c.value)) of income. Raising it to 20% would add \(money(avgIncome * (0.2 - c.value))) a month.") }
            else { add(.good, "Healthy savings rate", "You keep \(pct(c.value)) of income on average.") }
        }
        if let c = components.first(where: { $0.key == "emergency" }) {
            if c.value < 1 { add(.alert, "Less than a month of cash", "Liquid money covers \(String(format: "%.1f", c.value)) months of spending; 3–6 months is the usual cushion.") }
            else if c.value < 3 { add(.warning, "Emergency fund below 3 months", "Liquid money covers \(String(format: "%.1f", c.value)) months. Reaching 3 months needs \(money(max(0, 3 * avgExpense - report.liquid))) more.") }
            else { add(.good, "Solid emergency fund", "Liquid money covers \(String(format: "%.1f", c.value)) months of spending.") }
        }
        for b in active where b.projected > b.limit {
            add(.warning, "\(b.budget.name) budget heading over",
                "Projected \(money(b.projected)) against a \(money(b.limit)) limit (\(money(b.spent)) spent with \(b.remainingDays) days left).")
        }
        if let ch = report.spendingChange, ch > 0.15 {
            let top = movers.first { $0.delta > 0 }
            add(.warning, "Spending up \(pct(ch))", "Last 30 days vs the 30 before." + (top.map { " Biggest rise: \($0.group) (+\(money($0.delta)))." } ?? ""))
        } else if let ch = report.spendingChange, ch < -0.10 {
            add(.good, "Spending down \(pct(-ch))", "Last 30 days vs the 30 before.")
        }
        if let s = split, s.income > 0 {
            if let w = s.share(s.wants), w > 0.30 { add(.info, "Wants take \(pct(w)) of income", "The 50/30/20 guideline suggests about 30%; trimming to it frees \(money(s.wants - 0.3 * s.income)) a month.") }
            if let n = s.share(s.needs), n > 0.50 { add(.info, "Needs take \(pct(n)) of income", "Above the 50% guideline — fixed costs leave little room to save.") }
        }
        if upcomingNet < 0 && report.liquid + upcomingNet < avgExpense * 0.5 {
            add(.alert, "Tight next 30 days", "Known bills of \(money(-upcomingNet)) would leave \(money(report.liquid + upcomingNet)) in liquid accounts.")
        }
        let overdue = snapshot.debtList.filter { $0.isOverdue(now: now) }
        if !overdue.isEmpty {
            add(.warning, "\(overdue.count) overdue debt\(overdue.count == 1 ? "" : "s")", overdue.map { "\($0.person) (\(money($0.remaining.doubleValue)))" }.joined(separator: ", "))
        }
        if subsMonthly > 0 && avgIncome > 0 && subsMonthly / avgIncome > 0.25 {
            add(.info, "Recurring bills take \(pct(subsMonthly / avgIncome)) of income", "\(subs.count) active recurring payments total \(money(subsMonthly)) a month.")
        }
        if let cv = report.incomeVariability, cv > 0.35 {
            add(.info, "Irregular income", "Monthly income varies by \(pct(cv)) on average; a larger cash buffer helps smooth lean months.")
        }
        if report.dataAgeDays > 7 { add(.info, "Data is \(report.dataAgeDays) days old", "Sync Wallet or import a newer export for an up-to-date review.") }
        insights.sort { $0.severity > $1.severity }

        return FinancialReview(score: score, grade: grade(score), components: components, split: split, movers: Array(movers),
                               upcoming: upcoming, upcomingNet: upcomingNet, liquidAfterUpcoming: report.liquid + upcomingNet,
                               subscriptions: subs, subscriptionsMonthly: subsMonthly, debtsNet: debtsNet,
                               averageMonthlyIncome: avgIncome, averageMonthlyExpense: avgExpense, insights: insights)
    }

    static func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func money(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v))"
    }
}
