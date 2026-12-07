import Foundation

/// Values the dashboard can't compute from the report alone (they come from planning/review).
public struct MetricExtras: Sendable {
    public var budgetsLeft: Double?
    public var upcomingNet: Double?
    public var subscriptionsMonthly: Double?
    public init(budgetsLeft: Double? = nil, upcomingNet: Double? = nil, subscriptionsMonthly: Double? = nil) {
        self.budgetsLeft = budgetsLeft
        self.upcomingNet = upcomingNet
        self.subscriptionsMonthly = subscriptionsMonthly
    }

    public init(review: FinancialReview, budgets: [BudgetStatus]) {
        let withLimit = budgets.filter { $0.limit > 0 }
        self.init(budgetsLeft: withLimit.isEmpty ? nil : withLimit.reduce(0) { $0 + ($1.limit - $1.spent) },
                  upcomingNet: review.upcomingNet, subscriptionsMonthly: review.subscriptionsMonthly)
    }
}

public enum ElementEngine {

    // MARK: Built-ins

    /// Ready-made elements offered on Home and as widgets.
    public static let builtIns: [DashboardElement] = [
        .init(id: "builtin-networth", title: "Net worth", source: .metric(.netWorth), style: .number),
        .init(id: "builtin-liquid", title: "Liquid money", source: .metric(.liquid), style: .number),
        .init(id: "builtin-month-spend", title: "Spent this month", source: .metric(.spendingThisMonth), style: .number),
        .init(id: "builtin-net30", title: "Last 30 days", source: .metric(.net30), style: .number),
        .init(id: "builtin-savings", title: "Savings rate", source: .metric(.savingsRate30), style: .ring, target: 0.2),
        .init(id: "builtin-budgets", title: "Budgets left", source: .metric(.budgetsLeft), style: .number),
        .init(id: "builtin-runway", title: "Runway", source: .metric(.runwayDays), style: .number),
        .init(id: "builtin-categories", title: "Top categories this month",
              source: .query(Query(measure: .spending, period: .thisMonth, groupBy: .category)), style: .bars),
        .init(id: "builtin-daily", title: "Daily spending",
              source: .query(Query(measure: .spending, period: .last30, groupBy: .day)), style: .line, limit: 30),
        .init(id: "builtin-monthly", title: "Monthly net",
              source: .query(Query(measure: .net, period: .last12Months, groupBy: .month)), style: .bars, limit: 12),
        .init(id: "builtin-payees", title: "Top payees",
              source: .query(Query(measure: .spending, period: .last30, groupBy: .payee)), style: .list),
        .init(id: "builtin-upcoming", title: "Planned, next 30 days", source: .metric(.upcoming30), style: .number),
    ]

    public static let defaultLayout = ["builtin-networth", "builtin-month-spend", "builtin-savings", "builtin-categories"]

    /// Built-ins plus the user's own, in a stable order.
    public static func allElements(_ settings: LedgerSettings) -> [DashboardElement] {
        builtIns + (settings.dashboardElements ?? [])
    }

    /// Elements on Home, in the user's order.
    public static func layout(_ settings: LedgerSettings) -> [DashboardElement] {
        let all = allElements(settings)
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (settings.dashboardLayout ?? defaultLayout).compactMap { byID[$0] }
    }

    // MARK: Evaluate

    public static func evaluate(_ e: DashboardElement, snapshot: LedgerSnapshot, report: InsightReport?,
                                extras: MetricExtras = .init(), now: Date = Date()) -> ElementResult {
        switch e.source {
        case .metric(let m): return metric(m, snapshot: snapshot, report: report, extras: extras, now: now)
        case .query(let q): return query(q, element: e, snapshot: snapshot, now: now)
        }
    }

    public static func snapshotAll(_ elements: [DashboardElement], snapshot: LedgerSnapshot, report: InsightReport?,
                                   extras: MetricExtras, now: Date = Date()) -> [ElementSnapshot] {
        elements.map { ElementSnapshot(element: $0, result: evaluate($0, snapshot: snapshot, report: report, extras: extras, now: now)) }
    }

    static func metric(_ m: Metric, snapshot: LedgerSnapshot, report: InsightReport?, extras: MetricExtras, now: Date) -> ElementResult {
        func month(_ measure: Query.Measure) -> ElementResult {
            query(Query(measure: measure, period: .thisMonth), element: nil, snapshot: snapshot, now: now)
        }
        switch m {
        case .spendingThisMonth: return month(.spending)
        case .incomeThisMonth: return month(.income)
        case .budgetsLeft: return ElementResult(value: extras.budgetsLeft, unit: .money, caption: "Across budgets with a limit")
        case .upcoming30: return ElementResult(value: extras.upcomingNet, unit: .money, caption: "Planned and recurring")
        case .subscriptionsMonthly: return ElementResult(value: extras.subscriptionsMonthly, unit: .money, caption: "Detected recurring bills")
        default: break
        }
        guard let r = report else { return ElementResult(value: nil, unit: .money, caption: "Analyzing…") }
        switch m {
        case .netWorth: return ElementResult(value: r.netWorth, unit: .money, caption: "Liquid \(Int(r.liquid.rounded()))")
        case .liquid: return ElementResult(value: r.liquid, unit: .money)
        case .debt: return ElementResult(value: -r.debt, unit: .money)
        case .income30: return ElementResult(value: r.last30Income, unit: .money)
        case .spending30: return ElementResult(value: r.last30Expense, previous: r.previous30Expense, unit: .money)
        case .net30: return ElementResult(value: r.last30Income - r.last30Expense, unit: .money, caption: "Income − spending")
        case .savingsRate30: return ElementResult(value: r.last30SavingsRate, unit: .percent, caption: "Target 20%")
        case .spendingChange: return ElementResult(value: r.spendingChange, unit: .percent, caption: "vs previous 30 days")
        case .runwayDays: return ElementResult(value: r.runway.days, unit: .days, caption: "At recent daily spending")
        default: return ElementResult(value: nil, unit: .money)
        }
    }

    // MARK: Queries

    /// Inclusive day-number range for a period, and the previous range of the same length.
    public static func range(_ p: Query.Period, today: Int, snapshot: LedgerSnapshot, clock: DayClock) -> (ClosedRange<Int>, ClosedRange<Int>) {
        let c = CivilDate(dayNumber: today)
        func back(_ n: Int) -> ClosedRange<Int> { (today - n + 1)...today }
        let current: ClosedRange<Int>
        switch p {
        case .today: current = today...today
        case .last7: current = back(7)
        case .thisWeek:
            let offset = (c.weekday + 5) % 7 // Monday = 0
            current = (today - offset)...today
        case .thisMonth: current = CivilDate(year: c.year, month: c.month, day: 1).dayNumber...today
        case .lastMonth:
            let first = CivilDate(year: c.year, month: c.month, day: 1).adding(months: -1)
            let last = CivilDate(year: first.year, month: first.month, day: CivilDate.daysInMonth(year: first.year, month: first.month))
            current = first.dayNumber...last.dayNumber
        case .last30: current = back(30)
        case .last90: current = back(90)
        case .thisYear: current = CivilDate(year: c.year, month: 1, day: 1).dayNumber...today
        case .last12Months: current = CivilDate(year: c.year, month: c.month, day: 1).adding(months: -11).dayNumber...today
        case .allTime:
            let first = snapshot.transactions.map { clock.dayNumber(for: $0.date) }.min() ?? today
            current = first...today
        }
        let len = current.upperBound - current.lowerBound + 1
        let previous: ClosedRange<Int>
        switch p {
        case .thisMonth:
            // Same days of last month.
            let start = CivilDate(dayNumber: current.lowerBound).adding(months: -1).dayNumber
            previous = start...(start + len - 1)
        default:
            previous = (current.lowerBound - len)...(current.lowerBound - 1)
        }
        return (current, previous)
    }

    static func matches(_ t: LedgerTransaction, _ q: Query) -> Bool {
        if t.isAdjustment { return false }
        if !q.categories.isEmpty && !q.categories.contains(t.parentCategory) && !q.categories.contains(t.category) { return false }
        if !q.accounts.isEmpty && !q.accounts.contains(t.accountID) { return false }
        if !q.labels.isEmpty && Set(q.labels).isDisjoint(with: t.labels) { return false }
        if !q.payeeContains.isEmpty && !t.payee.localizedCaseInsensitiveContains(q.payeeContains) { return false }
        if !q.noteContains.isEmpty && !t.note.localizedCaseInsensitiveContains(q.noteContains) { return false }
        let mag = abs(t.refValue)
        if let lo = q.minAmount, mag < lo { return false }
        if let hi = q.maxAmount, mag > hi { return false }
        switch q.measure {
        case .spending, .average, .largest: return t.flowClass == .expense
        case .income: return t.flowClass == .income
        case .net, .count: return t.flowClass == .expense || t.flowClass == .income
        }
    }

    private struct Acc {
        var spend = 0.0, income = 0.0, count = 0, largest = 0.0
        mutating func add(_ t: LedgerTransaction) {
            count += 1
            if t.flowClass == .expense { spend += -t.refValue; largest = max(largest, -t.refValue) }
            if t.flowClass == .income { income += t.refValue }
        }
        func value(_ m: Query.Measure) -> Double {
            switch m {
            case .spending: return spend
            case .income: return income
            case .net: return income - spend
            case .count: return Double(count)
            case .average: return count > 0 ? spend / Double(count) : 0
            case .largest: return largest
            }
        }
    }

    static let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func query(_ q: Query, element: DashboardElement?, snapshot: LedgerSnapshot, now: Date) -> ElementResult {
        let clock = DayClock(timeZone: snapshot.settings.timeZone)
        let today = clock.dayNumber(for: now)
        let (cur, prev) = range(q.period, today: today, snapshot: snapshot, clock: clock)
        let names = Dictionary(snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })

        var total = Acc(), before = Acc()
        var groups: [String: Acc] = [:]
        var order: [String: Int] = [:]
        for t in snapshot.transactions where matches(t, q) {
            let d = clock.dayNumber(for: t.date)
            if cur.contains(d) {
                total.add(t)
                for key in keys(t, d, q.groupBy, names) {
                    groups[key.0, default: Acc()].add(t)
                    order[key.0] = key.1
                }
            } else if prev.contains(d) {
                before.add(t)
            }
        }

        var points: [ElementPoint]
        if q.groupBy.isTime {
            // Fill empty buckets so lines and bars don't skip days/months.
            for (label, rank) in emptyBuckets(q.groupBy, cur) where groups[label] == nil {
                groups[label] = Acc(); order[label] = rank
            }
            points = groups.sorted { (order[$0.key] ?? 0) < (order[$1.key] ?? 0) }
                .map { ElementPoint(label: $0.key, value: $0.value.value(q.measure)) }
            if let limit = element?.limit, points.count > limit { points = Array(points.suffix(limit)) }
        } else if q.groupBy != .none {
            points = groups.map { ElementPoint(label: $0.key, value: $0.value.value(q.measure)) }
                .sorted { abs($0.value) > abs($1.value) }
            let limit = element?.limit ?? 5
            if points.count > limit {
                let rest = points[limit...].reduce(0) { $0 + $1.value }
                points = Array(points.prefix(limit))
                if q.measure != .largest && q.measure != .average && rest != 0 { points.append(ElementPoint(label: "Other", value: rest)) }
            }
        } else {
            points = []
        }
        let compare = element?.comparePrevious ?? true
        return ElementResult(value: total.value(q.measure),
                             previous: compare && q.period != .allTime ? before.value(q.measure) : nil,
                             unit: q.measure.isMoney ? .money : .count,
                             points: points,
                             caption: q.period.title + (total.count == 1 ? " · 1 record" : " · \(total.count) records"))
    }

    private static func keys(_ t: LedgerTransaction, _ d: Int, _ g: Query.Grouping, _ names: [String: String]) -> [(String, Int)] {
        let c = CivilDate(dayNumber: d)
        switch g {
        case .none: return []
        case .category: return [(t.parentCategory, 0)]
        case .subcategory: return [(t.category, 0)]
        case .payee:
            let p = t.payee.trimmingCharacters(in: .whitespaces)
            return p.isEmpty ? [] : [(p, 0)]
        case .label: return t.labels.map { ($0, 0) }
        case .account: return [(names[t.accountID] ?? t.accountID, 0)]
        case .day: return [(dayLabel(c), d)]
        case .week:
            let monday = d - (c.weekday + 5) % 7
            return [(dayLabel(CivilDate(dayNumber: monday)), monday)]
        case .month: return [(monthLabel(c), c.monthIndex)]
        case .weekday:
            let i = (c.weekday + 5) % 7
            return [(weekdayNames[(i + 1) % 7], i)]
        }
    }

    private static func emptyBuckets(_ g: Query.Grouping, _ r: ClosedRange<Int>) -> [(String, Int)] {
        guard r.count <= 800 else { return [] }
        var out: [(String, Int)] = []
        switch g {
        case .day: out = r.map { (dayLabel(CivilDate(dayNumber: $0)), $0) }
        case .week:
            var d = r.lowerBound - (CivilDate(dayNumber: r.lowerBound).weekday + 5) % 7
            while d <= r.upperBound { out.append((dayLabel(CivilDate(dayNumber: d)), d)); d += 7 }
        case .month:
            var c = CivilDate(dayNumber: r.lowerBound)
            c = CivilDate(year: c.year, month: c.month, day: 1)
            while c.dayNumber <= r.upperBound { out.append((monthLabel(c), c.monthIndex)); c = c.adding(months: 1) }
        case .weekday: out = (0..<7).map { (weekdayNames[($0 + 1) % 7], $0) }
        default: break
        }
        return out
    }

    private static func dayLabel(_ c: CivilDate) -> String { "\(monthNames[c.month - 1]) \(c.day)" }
    private static func monthLabel(_ c: CivilDate) -> String {
        "\(monthNames[c.month - 1]) \(String(format: "%02d", c.year % 100))"
    }
}
