import Foundation

// MARK: - Element definition

/// One tile on the dashboard or a home-screen widget. Either a ready-made metric from the
/// analysis, or a custom query over records (measure × period × grouping × filters) built in the editor.
public struct DashboardElement: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var source: Source
    public var style: Style
    /// "#RRGGBB"; nil uses the brand color.
    public var colorHex: String?
    /// Optional target: shows progress (ring) or a goal line.
    public var target: Double?
    /// Show the change against the previous period of the same length.
    public var comparePrevious: Bool
    /// Max groups/points shown in lists and bars.
    public var limit: Int

    public init(id: String = UUID().uuidString, title: String, source: Source, style: Style = .number,
                colorHex: String? = nil, target: Double? = nil, comparePrevious: Bool = true, limit: Int = 5) {
        self.id = id
        self.title = title
        self.source = source
        self.style = style
        self.colorHex = colorHex
        self.target = target
        self.comparePrevious = comparePrevious
        self.limit = limit
    }

    public var isBuiltIn: Bool { id.hasPrefix("builtin-") }

    public enum Source: Codable, Hashable, Sendable {
        case metric(Metric)
        case query(Query)
    }

    public enum Style: String, Codable, CaseIterable, Identifiable, Sendable {
        case number, bars, line, ring, list
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .number: return "Number"
            case .bars: return "Bars"
            case .line: return "Line"
            case .ring: return "Progress ring"
            case .list: return "List"
            }
        }
    }
}

/// Ready-made values from the analysis.
public enum Metric: String, Codable, CaseIterable, Identifiable, Sendable {
    case netWorth, liquid, debt, income30, spending30, net30, savingsRate30, spendingChange, runwayDays
    case spendingThisMonth, incomeThisMonth, budgetsLeft, upcoming30, subscriptionsMonthly
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .netWorth: return "Net worth"
        case .liquid: return "Liquid money"
        case .debt: return "Card & loan balances"
        case .income30: return "Income, last 30 days"
        case .spending30: return "Spending, last 30 days"
        case .net30: return "Net, last 30 days"
        case .savingsRate30: return "Savings rate, last 30 days"
        case .spendingChange: return "Spending vs prior 30 days"
        case .runwayDays: return "Runway (days)"
        case .spendingThisMonth: return "Spending this month"
        case .incomeThisMonth: return "Income this month"
        case .budgetsLeft: return "Budgets left this month"
        case .upcoming30: return "Planned, next 30 days"
        case .subscriptionsMonthly: return "Subscriptions per month"
        }
    }
}

/// A custom query over records.
public struct Query: Codable, Hashable, Sendable {
    public var measure: Measure
    public var period: Period
    public var groupBy: Grouping
    public var categories: [String]
    public var accounts: [String]
    public var labels: [String]
    public var payeeContains: String
    public var noteContains: String
    public var minAmount: Double?
    public var maxAmount: Double?

    public init(measure: Measure = .spending, period: Period = .thisMonth, groupBy: Grouping = .none,
                categories: [String] = [], accounts: [String] = [], labels: [String] = [],
                payeeContains: String = "", noteContains: String = "", minAmount: Double? = nil, maxAmount: Double? = nil) {
        self.measure = measure
        self.period = period
        self.groupBy = groupBy
        self.categories = categories
        self.accounts = accounts
        self.labels = labels
        self.payeeContains = payeeContains
        self.noteContains = noteContains
        self.minAmount = minAmount
        self.maxAmount = maxAmount
    }

    public enum Measure: String, Codable, CaseIterable, Identifiable, Sendable {
        case spending, income, net, count, average, largest
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .spending: return "Total spending"
            case .income: return "Total income"
            case .net: return "Net (income − spending)"
            case .count: return "Number of records"
            case .average: return "Average spend per record"
            case .largest: return "Largest expense"
            }
        }
        public var isMoney: Bool { self != .count }
    }

    public enum Period: String, Codable, CaseIterable, Identifiable, Sendable {
        case today, last7, thisWeek, thisMonth, lastMonth, last30, last90, thisYear, last12Months, allTime
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .today: return "Today"
            case .last7: return "Last 7 days"
            case .thisWeek: return "This week"
            case .thisMonth: return "This month"
            case .lastMonth: return "Last month"
            case .last30: return "Last 30 days"
            case .last90: return "Last 90 days"
            case .thisYear: return "This year"
            case .last12Months: return "Last 12 months"
            case .allTime: return "All time"
            }
        }
    }

    public enum Grouping: String, Codable, CaseIterable, Identifiable, Sendable {
        case none, category, subcategory, payee, label, account, day, week, month, weekday
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .none: return "Nothing (one value)"
            case .category: return "Category"
            case .subcategory: return "Subcategory"
            case .payee: return "Payee"
            case .label: return "Label"
            case .account: return "Account"
            case .day: return "Day"
            case .week: return "Week"
            case .month: return "Month"
            case .weekday: return "Day of week"
            }
        }
        /// Time groupings keep chronological order; others sort by size.
        public var isTime: Bool { [.day, .week, .month, .weekday].contains(self) }
    }
}

// MARK: - Result

public struct ElementPoint: Codable, Hashable, Identifiable, Sendable {
    public var id: String { label }
    public var label: String
    public var value: Double
    public init(label: String, value: Double) { self.label = label; self.value = value }
}

public enum ElementUnit: String, Codable, Sendable { case money, percent, count, days }

/// The evaluated value of an element; what the dashboard and widgets draw.
public struct ElementResult: Codable, Hashable, Sendable {
    public var value: Double?
    public var previous: Double?
    public var unit: ElementUnit
    public var points: [ElementPoint]
    public var caption: String

    public init(value: Double?, previous: Double? = nil, unit: ElementUnit, points: [ElementPoint] = [], caption: String = "") {
        self.value = value
        self.previous = previous
        self.unit = unit
        self.points = points
        self.caption = caption
    }

    /// Relative change against the previous period, when both exist.
    public var change: Double? {
        guard let value, let previous, previous != 0 else { return nil }
        return (value - previous) / abs(previous)
    }

    /// 0…1 toward the element's target.
    public func progress(target: Double?) -> Double? {
        guard let target, target != 0, let value else { return nil }
        return max(0, min(1, value / target))
    }
}

/// A rendered element as stored for widgets (they can't run the analysis themselves).
public struct ElementSnapshot: Codable, Hashable, Identifiable, Sendable {
    public var id: String { element.id }
    public var element: DashboardElement
    public var result: ElementResult
    public init(element: DashboardElement, result: ElementResult) { self.element = element; self.result = result }
}

public struct WidgetPayload: Codable, Sendable {
    public var currency: String
    public var updated: Date
    public var elements: [ElementSnapshot]
    /// The landscape dashboard in short form, for the "Dashboard" widget. nil in older payloads.
    public var dashboard: DashboardDigest?
    public init(currency: String, updated: Date, elements: [ElementSnapshot], dashboard: DashboardDigest? = nil) {
        self.currency = currency
        self.updated = updated
        self.elements = elements
        self.dashboard = dashboard
    }
}
