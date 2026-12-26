import Foundation

/// A compact copy of the landscape dashboard for the home-screen "Dashboard" widget.
/// Small enough to pass through the App Group or shared keychain.
public struct DashboardDigest: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        public var day: Int
        public var value: Double
        public var low: Double?
        public var high: Double?
        /// true for forecast, false for recorded history.
        public var ahead: Bool
        public init(day: Int, value: Double, low: Double?, high: Double?, ahead: Bool) { self.day = day; self.value = value; self.low = low; self.high = high; self.ahead = ahead }
    }
    public struct Bar: Codable, Sendable, Equatable {
        public var name: String
        public var value: Double
        public init(name: String, value: Double) { self.name = name; self.value = value }
    }
    public struct Month: Codable, Sendable, Equatable {
        public var key: String
        public var label: String
        public var income: Double
        public var expense: Double
        public init(key: String, label: String, income: Double, expense: Double) { self.key = key; self.label = label; self.income = income; self.expense = expense }
    }
    public struct Upcoming: Codable, Sendable, Equatable {
        public var day: Int
        public var name: String
        public var amount: Double
        public init(day: Int, name: String, amount: Double) { self.day = day; self.name = name; self.amount = amount }
    }
    public struct BudgetLine: Codable, Sendable, Equatable {
        public var name: String
        public var spent: Double
        public var limit: Double
        public var over: Bool
        public init(name: String, spent: Double, limit: Double, over: Bool) { self.name = name; self.spent = spent; self.limit = limit; self.over = over }
    }
    public struct Note: Codable, Sendable, Equatable {
        public var title: String
        /// 0 good, 1 info, 2 warning, 3 alert.
        public var severity: Int
        public init(title: String, severity: Int) { self.title = title; self.severity = severity }
    }

    public var netWorth: Double
    public var liquid: Double
    public var score: Int
    public var grade: String
    public var income30: Double
    public var expense30: Double
    public var savingsRate: Double?
    public var spendingChange: Double?
    public var forecast: [Point]
    public var forecastEnd: Double?
    public var forecastLow: Double?
    public var forecastHigh: Double?
    public var forecastDays: Int
    public var categories: [Bar]
    public var months: [Month]
    public var upcoming: [Upcoming]
    public var liquidAfterUpcoming: Double
    public var budgets: [BudgetLine]
    public var insights: [Note]
    public var paySplit: String?

    public init(netWorth: Double,
                liquid: Double,
                score: Int,
                grade: String,
                income30: Double,
                expense30: Double,
                savingsRate: Double?,
                spendingChange: Double?,
                forecast: [Point],
                forecastEnd: Double?,
                forecastLow: Double?,
                forecastHigh: Double?,
                forecastDays: Int,
                categories: [Bar],
                months: [Month],
                upcoming: [Upcoming],
                liquidAfterUpcoming: Double,
                budgets: [BudgetLine],
                insights: [Note],
                paySplit: String?) {
        self.netWorth = netWorth
        self.liquid = liquid
        self.score = score
        self.grade = grade
        self.income30 = income30
        self.expense30 = expense30
        self.savingsRate = savingsRate
        self.spendingChange = spendingChange
        self.forecast = forecast
        self.forecastEnd = forecastEnd
        self.forecastLow = forecastLow
        self.forecastHigh = forecastHigh
        self.forecastDays = forecastDays
        self.categories = categories
        self.months = months
        self.upcoming = upcoming
        self.liquidAfterUpcoming = liquidAfterUpcoming
        self.budgets = budgets
        self.insights = insights
        self.paySplit = paySplit
    }

    public var net30: Double { income30 - expense30 }

    public static let maxPoints = 40

    public static func build(report: InsightReport, review: FinancialReview, forecast: ForecastResult?,
                             budgets: [BudgetStatus], advice: CurrencyAdvice?, currency: String = "PHP") -> DashboardDigest {
        let sym = PlainFormat.symbol(for: currency)
        var pts: [Point] = []
        var end: ForecastPoint?
        if let f = forecast {
            end = f.end
            // About a third history, two thirds forecast, evenly sampled.
            let hist = Array(f.history.suffix(120))
            let histPick = sample(hist, count: maxPoints / 3)
            let ahead = sample(f.points, count: maxPoints - histPick.count)
            pts = histPick.map { Point(day: $0.day, value: $0.balance, low: nil, high: nil, ahead: false) }
                + ahead.map { Point(day: $0.day, value: $0.center, low: min($0.lower, $0.center), high: max($0.upper, $0.center), ahead: true) }
        }
        let monthFmt = DateFormatter()
        monthFmt.locale = Locale(identifier: "en_US_POSIX"); monthFmt.dateFormat = "MMM"; monthFmt.timeZone = TimeZone(identifier: "UTC")
        let months = report.months.suffix(6).map { m -> Month in
            let d = Date(timeIntervalSince1970: Double(m.month.dayNumber) * 86_400)
            return Month(key: m.month.monthKey, label: monthFmt.string(from: d), income: m.income, expense: m.expense)
        }
        // Same order as the landscape Budgets panel (store order).
        let lines = budgets.filter { $0.limit > 0 }
            .prefix(4)
            .map { BudgetLine(name: $0.budget.name, spent: $0.spent, limit: $0.limit, over: $0.projected > $0.limit) }
        let split: String? = advice.map { a in
            a.stableAmount > 0
                ? "Next pay: keep \(PlainFormat.money(a.phpAmount, symbol: sym)) in pesos, put \(PlainFormat.money(a.stableAmount, symbol: sym)) into \(a.coin.rawValue)"
                : "Next pay: keep in pesos"
        }
        return DashboardDigest(
            netWorth: report.netWorth, liquid: report.liquid,
            score: Int(review.score.rounded()), grade: review.grade,
            income30: report.last30Income, expense30: report.last30Expense,
            savingsRate: report.last30SavingsRate, spendingChange: report.spendingChange,
            forecast: pts, forecastEnd: end?.center, forecastLow: end?.lower, forecastHigh: end?.upper,
            forecastDays: forecast?.points.count ?? 0,
            categories: report.categoriesThisMonth.prefix(4).map { Bar(name: $0.group, value: $0.total) },
            months: Array(months),
            upcoming: review.upcoming.prefix(5).map { Upcoming(day: $0.day, name: $0.name, amount: $0.amount) },
            liquidAfterUpcoming: review.liquidAfterUpcoming,
            budgets: Array(lines),
            insights: review.insights.prefix(3).map { Note(title: $0.title, severity: $0.severity.rawValue) },
            paySplit: split)
    }

    /// Evenly spaced picks that always keep the last item.
    static func sample<T>(_ items: [T], count: Int) -> [T] {
        guard items.count > count, count > 1 else { return items }
        let step = Double(items.count - 1) / Double(count - 1)
        return (0..<count).map { items[Int((Double($0) * step).rounded())] }
    }
}
