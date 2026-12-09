import Foundation

public struct MonthlySummary: Identifiable, Hashable, Sendable {
    public var id: String { month.monthKey }
    public var month: CivilDate
    public var income: Double
    public var expense: Double
    public var transfers: Double
    public var net: Double { income - expense }
    /// (income − expense) / income; nil without income.
    public var savingsRate: Double? { income > 0 ? (income - expense) / income : nil }
    /// Days of this month covered by the data (the latest month may be partial).
    public var coveredDays: Int
}

public struct CategoryLeaf: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var total: Double
    public var count: Int
}

public struct CategorySlice: Identifiable, Hashable, Sendable {
    public var id: String { group }
    public var group: String
    public var total: Double
    public var share: Double
    public var count: Int
    public var leaves: [CategoryLeaf]
    public var previousTotal: Double
    public var change: Double? { previousTotal > 0 ? (total - previousTotal) / previousTotal : nil }
}

/// Savings rate for one day, (income − spending) ÷ income over windows ending that day.
///
/// Income is *pay-smoothed*: every income is spread evenly over the 30 days after it arrives. A plain window can
/// hold one, two or three paydays depending on the calendar, which makes a daily rate jump by ±50 points for no
/// real reason; with smoothing the rate moves only when spending or pay actually change.
public struct SavingsRatePoint: Identifiable, Hashable, Sendable {
    public var id: Int { day }
    public var day: Int
    public var dailyNet: Double
    public var rolling7: Double?
    public var rolling30: Double?
    public var rolling90: Double?
    /// Exponentially weighted (half-life 30 days) pay-smoothed income and spending → rate.
    public var ewma: Double?
    /// Plain 30-day window without smoothing, for reference.
    public var raw30: Double?
}

public struct LargeExpense: Identifiable, Hashable, Sendable {
    public var id: String { transactionID }
    public var transactionID: String
    public var day: Int
    public var amount: Double
    public var category: String
    public var group: String
    public var typical: Double
    public var modifiedZ: Double
}

public struct Runway: Hashable, Sendable {
    public var liquidBalance: Double
    public var averageDailyExpense: Double
    public var days: Double?
}

public struct InsightReport: Sendable {
    public var firstDay: Int
    public var lastDay: Int
    public var dataAgeDays: Int
    public var coveredDays: Int
    public var months: [MonthlySummary]
    public var categoriesLast30: [CategorySlice]
    public var categoriesThisMonth: [CategorySlice]
    public var savingsRate: [SavingsRatePoint]
    public var largeExpenses: [LargeExpense]
    public var runway: Runway
    /// Average expense by weekday (index 0 = Sunday) over the last 180 days.
    public var weekdayExpense: [Double]
    public var recurring: [RecurringStream]
    public var last30Income: Double
    public var last30Expense: Double
    public var previous30Expense: Double
    public var spendingChange: Double? { previous30Expense > 0 ? (last30Expense - previous30Expense) / previous30Expense : nil }
    public var last30SavingsRate: Double? { last30Income > 0 ? (last30Income - last30Expense) / last30Income : nil }
    /// Coefficient of variation of the last 12 complete months' income.
    public var incomeVariability: Double?
    public var recurringIncomeShare: Double?
    public var netWorth: Double
    public var liquid: Double
    public var debt: Double
}

public enum AnalyticsEngine {
    /// Default coins counted as cash-like: USD stablecoins.
    public static let defaultLiquidCrypto: Set<String> = ["USDT", "USDC"]

    public struct LiquidCrypto: Sendable {
        public var value: Double
        /// Coin → quantity counted.
        public var coins: [String: Double]
        /// Why nothing is counted, when value is 0.
        public var reason: String?
    }

    /// Stablecoins held on the exchange count as liquid money (emergency fund, runway).
    /// Capped at the exchange's own last total so a stale holding list can't overstate it.
    public static func liquidCryptoDetail(_ snapshot: LedgerSnapshot) -> LiquidCrypto {
        let s = snapshot.settings
        func none(_ why: String) -> LiquidCrypto { LiquidCrypto(value: 0, coins: [:], reason: why) }
        guard let id = s.cryptoAccountID, let account = snapshot.accounts.first(where: { $0.id == id }) else {
            return none("No crypto account chosen yet.")
        }
        if account.isArchived { return none("The crypto account is archived.") }
        if account.kind.isLiquid { return none("\(account.name) is already counted in full as a liquid account.") }
        guard let rate = s.cryptoUSDTRate, rate > 0 else { return none("Waiting for the next crypto sync.") }
        let assets = Set((s.liquidCryptoAssets ?? Array(defaultLiquidCrypto)).map { $0.uppercased() })
        var coins: [String: Double] = [:]
        for h in s.cryptoHoldings ?? [] where assets.contains(h.asset.uppercased()) { coins[h.asset.uppercased(), default: 0] += h.quantity }
        let qty = coins.values.reduce(0, +)
        guard qty > 0 else { return none("No \(assets.sorted().joined(separator: "/")) found in the last crypto sync.") }
        var value = qty * rate
        if let total = s.cryptoValueTotal, total > 0 { value = min(value, total) }
        return LiquidCrypto(value: value, coins: coins, reason: nil)
    }

    public static func liquidCrypto(_ snapshot: LedgerSnapshot) -> Double { liquidCryptoDetail(snapshot).value }

    public static func report(snapshot: LedgerSnapshot, scope: ForecastScope? = nil, now: Date = Date()) -> InsightReport {
        let clock = DayClock(timeZone: snapshot.settings.timeZone)
        let ids = ScopeResolver.accountIDs(scope ?? snapshot.settings.forecastScope, in: snapshot)
        let flows = DailyFlows.build(transactions: snapshot.transactions, accountIDs: ids, clock: clock)
        let today = clock.today(now: now)
        let refBalances = LedgerMerger.referenceBalances(snapshot)
        var netWorth = 0.0, liquid = 0.0, debt = 0.0
        for a in snapshot.accounts where !a.isArchived {
            let b = refBalances[a.id] ?? 0
            netWorth += b
            if a.kind.isLiquid { liquid += max(0, b) }
            if a.kind.isLiability && b < 0 { debt += -b }
        }
        liquid += liquidCrypto(snapshot)
        guard !flows.isEmpty else {
            return InsightReport(firstDay: today, lastDay: today, dataAgeDays: 0, coveredDays: 0, months: [], categoriesLast30: [],
                                 categoriesThisMonth: [], savingsRate: [], largeExpenses: [],
                                 runway: Runway(liquidBalance: liquid, averageDailyExpense: 0, days: nil),
                                 weekdayExpense: Array(repeating: 0, count: 7), recurring: [], last30Income: 0, last30Expense: 0,
                                 previous30Expense: 0, incomeVariability: nil, recurringIncomeShare: nil,
                                 netWorth: netWorth, liquid: liquid, debt: debt)
        }
        let last = flows.lastDay
        let scoped = snapshot.transactions.filter { ids.contains($0.accountID) }
        let events = RecurringDetector.events(from: scoped, clock: clock, accountIDs: nil)
        let recurring = RecurringDetector.detect(events, asOf: last)

        let recent30 = flows.slice(from: last - 29, to: last)
        let prev30 = flows.slice(from: last - 59, to: last - 30)
        let monthsList = monthly(flows)
        let lastMonth = CivilDate(dayNumber: last)
        let monthStart = CivilDate(year: lastMonth.year, month: lastMonth.month, day: 1).dayNumber

        let avgDaily = Stats.mean(flows.slice(from: last - 89, to: last).expense)
        let runway = Runway(liquidBalance: liquid, averageDailyExpense: avgDaily, days: avgDaily > 0 ? liquid / avgDaily : nil)

        var weekday = Array(repeating: 0.0, count: 7)
        var weekdayCount = Array(repeating: 0, count: 7)
        let w = flows.slice(from: last - 179, to: last)
        for i in 0..<w.count {
            let wd = CivilDate.weekday(ofDayNumber: w.firstDay + i) - 1
            weekday[wd] += w.expense[i]
            weekdayCount[wd] += 1
        }
        for i in 0..<7 where weekdayCount[i] > 0 { weekday[i] /= Double(weekdayCount[i]) }

        // Income variability over complete months.
        let complete = monthsList.filter { $0.coveredDays == CivilDate.daysInMonth(year: $0.month.year, month: $0.month.month) }.suffix(12)
        let incomes = complete.map(\.income)
        let variability = incomes.count >= 3 && Stats.mean(incomes) > 0 ? Stats.standardDeviation(incomes) / Stats.mean(incomes) : nil
        let recurringIncome = recurring.filter { $0.direction > 0 && $0.isActive }.reduce(0) { $0 + $1.monthlyEquivalent }
        let avgIncome = incomes.isEmpty ? 0 : Stats.mean(incomes)

        return InsightReport(
            firstDay: flows.firstDay, lastDay: last, dataAgeDays: max(0, today - last),
            coveredDays: Set(scoped.map { clock.dayNumber(for: $0.date) }).count,
            months: monthsList,
            categoriesLast30: categories(scoped, clock: clock, from: last - 29, to: last, previousFrom: last - 59, previousTo: last - 30),
            categoriesThisMonth: categories(scoped, clock: clock, from: monthStart, to: last,
                                            previousFrom: CivilDate(dayNumber: monthStart).adding(months: -1).dayNumber,
                                            previousTo: CivilDate(dayNumber: monthStart).adding(months: -1).dayNumber + (last - monthStart)),
            savingsRate: savingsRateSeries(flows),
            largeExpenses: largeExpenses(scoped, clock: clock, asOf: last),
            runway: runway, weekdayExpense: weekday, recurring: recurring,
            last30Income: Stats.sum(recent30.income), last30Expense: Stats.sum(recent30.expense),
            previous30Expense: Stats.sum(prev30.expense),
            incomeVariability: variability,
            recurringIncomeShare: avgIncome > 0 ? min(1, recurringIncome / avgIncome) : nil,
            netWorth: netWorth, liquid: liquid, debt: debt)
    }

    public static func monthly(_ flows: DailyFlows) -> [MonthlySummary] {
        var out: [String: MonthlySummary] = [:]
        for i in 0..<flows.count {
            let c = CivilDate(dayNumber: flows.firstDay + i)
            let key = c.monthKey
            var m = out[key] ?? MonthlySummary(month: CivilDate(year: c.year, month: c.month, day: 1), income: 0, expense: 0, transfers: 0, coveredDays: 0)
            m.income += flows.income[i]
            m.expense += flows.expense[i]
            m.transfers += flows.transfer[i]
            m.coveredDays += 1
            out[key] = m
        }
        return out.values.sorted { $0.month < $1.month }
    }

    public static func categories(_ txns: [LedgerTransaction], clock: DayClock, from: Int, to: Int,
                                  previousFrom: Int, previousTo: Int) -> [CategorySlice] {
        var current: [String: (Double, Int, [String: (Double, Int)])] = [:]
        var previous: [String: Double] = [:]
        for t in txns where t.flowClass == .expense {
            let d = clock.dayNumber(for: t.date)
            let v = -t.refValue
            if d >= from && d <= to {
                var entry = current[t.parentCategory] ?? (0, 0, [:])
                entry.0 += v
                entry.1 += 1
                var leaf = entry.2[t.category] ?? (0, 0)
                leaf.0 += v; leaf.1 += 1
                entry.2[t.category] = leaf
                current[t.parentCategory] = entry
            } else if d >= previousFrom && d <= previousTo {
                previous[t.parentCategory, default: 0] += v
            }
        }
        let total = current.values.reduce(0) { $0 + $1.0 }
        return current.map { group, e in
            CategorySlice(group: group, total: e.0, share: total > 0 ? e.0 / total : 0, count: e.1,
                          leaves: e.2.map { CategoryLeaf(name: $0.key, total: $0.value.0, count: $0.value.1) }.sorted { $0.total > $1.total },
                          previousTotal: previous[group] ?? 0)
        }.sorted { $0.total > $1.total }
    }

    /// Daily savings rate: rolling 7/30/90-day windows and an exponentially weighted rate (half-life 30 days).
    public static func savingsRateSeries(_ flows: DailyFlows, halfLife: Double = 30) -> [SavingsRatePoint] {
        let n = flows.count
        guard n > 0 else { return [] }
        var prefixIncome = [0.0], prefixExpense = [0.0]
        prefixIncome.reserveCapacity(n + 1); prefixExpense.reserveCapacity(n + 1)
        for i in 0..<n {
            prefixIncome.append(prefixIncome[i] + flows.income[i])
            prefixExpense.append(prefixExpense[i] + flows.expense[i])
        }
        func rawWindow(_ i: Int, _ w: Int) -> Double? {
            guard i + 1 >= w else { return nil }
            let inc = prefixIncome[i + 1] - prefixIncome[i + 1 - w]
            let exp = prefixExpense[i + 1] - prefixExpense[i + 1 - w]
            return inc > 0 ? (inc - exp) / inc : nil
        }
        let accrued = accruedIncome(flows.income)
        var prefixAccrued = [0.0]
        prefixAccrued.reserveCapacity(n + 1)
        for i in 0..<n { prefixAccrued.append(prefixAccrued[i] + accrued[i]) }
        // A window is reported once the 29 days before it exist, so pay received just before the window is included.
        func window(_ i: Int, _ w: Int) -> Double? {
            guard i >= w - 1 + 29 else { return nil }
            let inc = prefixAccrued[i + 1] - prefixAccrued[i + 1 - w]
            let exp = prefixExpense[i + 1] - prefixExpense[i + 1 - w]
            return inc > 0 ? (inc - exp) / inc : nil
        }
        let alpha = 1 - pow(0.5, 1 / halfLife)
        var ei = 0.0, ee = 0.0
        var out: [SavingsRatePoint] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            if i == 0 { ei = accrued[0]; ee = flows.expense[0] } else {
                ei = alpha * accrued[i] + (1 - alpha) * ei
                ee = alpha * flows.expense[i] + (1 - alpha) * ee
            }
            out.append(SavingsRatePoint(day: flows.firstDay + i, dailyNet: flows.income[i] - flows.expense[i],
                                        rolling7: window(i, 7), rolling30: window(i, 30), rolling90: window(i, 90),
                                        ewma: ei > 1e-9 && i >= 58 ? (ei - ee) / ei : nil, raw30: rawWindow(i, 30)))
        }
        return out
    }

    /// Each income spread evenly over the 30 days starting the day it arrives: accrued(d) = Σₖ₌₀…₂₉ income(d − k)/30.
    public static func accruedIncome(_ income: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: income.count)
        var running = 0.0
        for i in income.indices {
            running += income[i]
            if i >= 30 { running -= income[i - 30] }
            out[i] = running / 30
        }
        return out
    }

    /// Pay-smoothed 30-day savings rate for each day (nil until 59 days exist):
    /// Σ_{last 30 days} accrued income vs Σ_{last 30 days} spending. Equivalent to weighting income of age k by
    /// min(k + 1, 59 − k)/30 for k = 0…58.
    public static func paySmoothedRates(income: [Double], expense: [Double]) -> [Double?] {
        let n = min(income.count, expense.count)
        var out = [Double?](repeating: nil, count: n)
        guard n >= 59 else { return out }
        let accrued = accruedIncome(Array(income.prefix(n)))
        var pa = [0.0], pe = [0.0]
        for i in 0..<n { pa.append(pa[i] + accrued[i]); pe.append(pe[i] + expense[i]) }
        for i in 58..<n {
            let inc = pa[i + 1] - pa[i - 29], spent = pe[i + 1] - pe[i - 29]
            out[i] = inc > 0 ? (inc - spent) / inc : nil
        }
        return out
    }

    /// Expenses in the last 90 days that are far above what is typical for their category group over the
    /// last year (modified z-score > 3.5 and at least 3× the group's median).
    public static func largeExpenses(_ txns: [LedgerTransaction], clock: DayClock, asOf: Int) -> [LargeExpense] {
        let year = txns.filter { t in
            guard t.flowClass == .expense else { return false }
            let d = clock.dayNumber(for: t.date)
            return d <= asOf && d > asOf - 365
        }
        guard !year.isEmpty else { return [] }
        let all = year.map { -$0.refValue }
        let allMedian = Stats.median(all), allMAD = Stats.mad(all)
        let byGroup = Dictionary(grouping: year, by: \.parentCategory)
        var stats: [String: (Double, Double)] = [:]
        for (g, ts) in byGroup {
            let xs = ts.map { -$0.refValue }
            stats[g] = xs.count >= 8 ? (Stats.median(xs), Stats.mad(xs)) : (allMedian, allMAD)
        }
        var out: [LargeExpense] = []
        for t in year {
            let d = clock.dayNumber(for: t.date)
            guard d > asOf - 90 else { continue }
            let (m, mad) = stats[t.parentCategory] ?? (allMedian, allMAD)
            let v = -t.refValue
            let z = Stats.modifiedZ(v, median: m, mad: mad)
            if z > 3.5 && v >= 3 * m {
                out.append(LargeExpense(transactionID: t.id, day: d, amount: v, category: t.category, group: t.parentCategory,
                                        typical: m, modifiedZ: z.isFinite ? z : 99))
            }
        }
        return out.sorted { $0.amount > $1.amount }
    }
}
