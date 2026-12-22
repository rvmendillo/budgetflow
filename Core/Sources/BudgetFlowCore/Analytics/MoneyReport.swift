import Foundation

/// "Your Money Report": every conclusion the data supports, written in plain words with its evidence.
public struct MoneyReport: Sendable {
    public enum Tone: Int, Comparable, Sendable, Codable {
        case good = 0, neutral = 1, watch = 2, alert = 3
        public static func < (a: Tone, b: Tone) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Confidence: String, Sendable, Codable {
        case high, medium, low
        public var phrase: String {
            switch self {
            case .high: return "We are sure about this."
            case .medium: return "This is likely, but check it."
            case .low: return "Early sign. We need more data to be sure."
            }
        }
    }

    public struct Finding: Identifiable, Sendable {
        public var id: String
        public var tone: Tone
        public var title: String
        /// The conclusion in plain words.
        public var plain: String
        /// The evidence behind it.
        public var because: String
        public var confidence: Confidence
        public var numbers: [ExplainedNumber]
    }

    public struct Section: Identifiable, Sendable {
        public var id: String
        public var title: String
        public var symbol: String
        public var findings: [Finding]
        public var tone: Tone { findings.map(\.tone).max() ?? .neutral }
    }

    public struct Action: Identifiable, Sendable {
        public var id: String
        public var title: String
        public var detail: String
        /// Money effect per month (positive = more kept).
        public var monthlyImpact: Double
        public var confidence: Confidence
        var rank: Double { monthlyImpact * (confidence == .high ? 1 : confidence == .medium ? 0.7 : 0.4) }
    }

    public var periodTitle: String
    public var verdict: String
    public var tone: Tone
    public var score: Double?
    public var headline: [ExplainedNumber]
    public var sections: [Section]
    public var actions: [Action]

    public var allFindings: [Finding] { sections.flatMap(\.findings) }

    /// The whole report as text, for sharing.
    public func shareText() -> String {
        var out = ["BudgetFlow · Your money report · \(periodTitle)", "", verdict, ""]
        if !actions.isEmpty {
            out.append("Top things to do:")
            for (i, a) in actions.enumerated() { out.append("\(i + 1). \(a.title): \(a.detail)") }
            out.append("")
        }
        for s in sections {
            out.append(s.title.uppercased())
            for f in s.findings { out.append("• \(f.title). \(f.plain)") }
            out.append("")
        }
        return out.joined(separator: "\n")
    }
}

/// Short forecast facts the report needs (keeps the engine independent of the forecast types).
public struct ForecastBrief: Sendable {
    public var horizonDays: Int
    public var expectedEnd: Double
    public var lowEnd: Double
    public var highEnd: Double
    public var lowestExpected: Double
    public var lowestDay: Int
    public var chanceBelowZero: Double
    public var cryptoLow: Double?
    public var cryptoHigh: Double?

    public init(horizonDays: Int, expectedEnd: Double, lowEnd: Double, highEnd: Double, lowestExpected: Double,
                lowestDay: Int, chanceBelowZero: Double, cryptoLow: Double? = nil, cryptoHigh: Double? = nil) {
        self.horizonDays = horizonDays; self.expectedEnd = expectedEnd; self.lowEnd = lowEnd; self.highEnd = highEnd
        self.lowestExpected = lowestExpected; self.lowestDay = lowestDay; self.chanceBelowZero = chanceBelowZero
        self.cryptoLow = cryptoLow; self.cryptoHigh = cryptoHigh
    }
}

public enum MoneyReportEngine {
    public enum Period: String, CaseIterable, Sendable {
        case thisMonth, lastMonth, last3Months
        public var title: String {
            switch self {
            case .thisMonth: return "This month"
            case .lastMonth: return "Last month"
            case .last3Months: return "Last 3 months"
            }
        }
    }

    struct Flow { let day: Int; let amount: Double; let category: String; let payee: String }

    public static func build(snapshot: LedgerSnapshot, report: InsightReport, review: FinancialReview?,
                             budgets: [BudgetStatus], forecast: ForecastBrief?, period: Period = .thisMonth,
                             today: Int, currency: CurrencyAdvice? = nil) -> MoneyReport {
        let sym = PlainFormat.symbol(for: snapshot.settings.referenceCurrency)
        func m(_ x: Double) -> String { PlainFormat.money(x, symbol: sym) }
        func pct(_ x: Double) -> String { PlainFormat.percent(x) }
        let clock = DayClock(timeZone: snapshot.settings.timeZone)

        // Period window.
        let todayDate = CivilDate(dayNumber: today)
        let monthStart = CivilDate(year: todayDate.year, month: todayDate.month, day: 1)
        let (from, to): (Int, Int) = {
            switch period {
            case .thisMonth: return (monthStart.dayNumber, today)
            case .lastMonth: let s = monthStart.adding(months: -1); return (s.dayNumber, monthStart.dayNumber - 1)
            case .last3Months: return (monthStart.adding(months: -3).dayNumber, monthStart.dayNumber - 1)
            }
        }()
        let days = max(1, to - from + 1)
        let monthsInPeriod = period == .last3Months ? 3.0 : period == .thisMonth ? Double(days) / 30.44 : 1.0

        // Flows (no transfers).
        var expenses: [Flow] = [], incomes: [Flow] = []
        for t in snapshot.transactions where !t.isTransfer {
            let d = clock.dayNumber(for: t.date)
            let a = NSDecimalNumber(decimal: t.refAmount).doubleValue
            let f = Flow(day: d, amount: abs(a), category: t.category, payee: t.payee.isEmpty ? t.note : t.payee)
            if a < 0 { expenses.append(f) } else if a > 0 { incomes.append(f) }
        }
        let inP = { (f: Flow) in f.day >= from && f.day <= to }
        let pIncome = incomes.filter(inP).reduce(0) { $0 + $1.amount }
        let pExpense = expenses.filter(inP).reduce(0) { $0 + $1.amount }
        let pSaved = pIncome - pExpense

        let complete = report.months.filter { $0.month.dayNumber < monthStart.dayNumber && $0.coveredDays >= 25 }
        let last3 = Array(complete.suffix(3)), last12 = Array(complete.suffix(12))
        let avgIn3 = last3.isEmpty ? 0 : Stats.mean(last3.map(\.income))
        let avgOut3 = last3.isEmpty ? 0 : Stats.mean(last3.map(\.expense))
        let avgOut12 = last12.isEmpty ? 0 : Stats.mean(last12.map(\.expense))
        let monthlyExpense = review?.averageMonthlyExpense ?? (avgOut3 > 0 ? avgOut3 : report.last30Expense)
        let monthlyIncome = review?.averageMonthlyIncome ?? (avgIn3 > 0 ? avgIn3 : report.last30Income)

        var sections: [MoneyReport.Section] = []
        var actions: [MoneyReport.Action] = []
        let range = period == .thisMonth ? "so far this month (\(days) days)" : period == .lastMonth ? "last month" : "over the last 3 months"

        // ---------- Headline numbers ----------
        let headline: [ExplainedNumber] = [
            NumberGlossary.explain("income", value: pIncome, display: m(pIncome),
                                   how: "We added up every money-in record \(range), leaving out moves between your own accounts.",
                                   status: monthlyIncome > 0 ? "Your usual month brings in about \(m(monthlyIncome))." : "We don't have a usual month yet."),
            NumberGlossary.explain("spending", value: pExpense, display: m(pExpense),
                                   how: "We added up every money-out record \(range), leaving out moves between your own accounts.",
                                   status: monthlyExpense > 0 ? "Your usual month costs about \(m(monthlyExpense))." : "We don't have a usual month yet."),
            NumberGlossary.explain("saved", value: pSaved, display: m(pSaved),
                                   how: "\(m(pIncome)) in − \(m(pExpense)) out = \(m(pSaved)).",
                                   status: pSaved >= 0 ? "You kept money. Good." : "You spent more than came in."),
        ]

        // ---------- 1. Big picture ----------
        var big: [MoneyReport.Finding] = []
        if pIncome > 0 || pExpense > 0 {
            let rate = pIncome > 0 ? pSaved / pIncome : -1
            let tone: MoneyReport.Tone = pSaved < 0 ? .alert : rate >= 0.2 ? .good : rate >= 0.05 ? .neutral : .watch
            let plain = pSaved >= 0
                ? "You kept \(m(pSaved)) \(range). That is \(pct(max(0, rate))) of what came in."
                : "You spent \(m(-pSaved)) more than you earned \(range)."
            big.append(.init(id: "big.kept", tone: tone, title: pSaved >= 0 ? "You kept money" : "You spent more than you earned",
                             plain: plain, because: "Money in was \(m(pIncome)). Money out was \(m(pExpense)).",
                             confidence: period == .thisMonth && days < 10 ? .low : .high,
                             numbers: [NumberGlossary.explain("savingsRate", value: rate, display: pIncome > 0 ? pct(rate) : "—",
                                                              how: "(\(m(pIncome)) − \(m(pExpense))) ÷ \(m(pIncome)).",
                                                              status: rate >= 0.2 ? "Great." : rate >= 0.1 ? "Good start." : rate >= 0 ? "Low. Aim for 10% first." : "Below zero.")]))
        }
        if avgOut3 > 0 && period != .last3Months {
            let pace = pExpense / max(monthsInPeriod, 0.2)
            let diff = (pace - avgOut3) / avgOut3
            if abs(diff) >= 0.1 && days >= 7 {
                big.append(.init(id: "big.pace", tone: diff > 0 ? .watch : .good,
                                 title: diff > 0 ? "Spending faster than usual" : "Spending slower than usual",
                                 plain: "At this pace you will spend about \(m(pace)) this month. Your usual is \(m(avgOut3)).",
                                 because: "We compared your daily spending \(range) with the average of your last \(last3.count) full months.",
                                 confidence: days >= 15 ? .high : .medium, numbers: []))
            }
        }
        if avgOut12 > 0 && avgOut3 > 0 {
            let d = (avgOut3 - avgOut12) / avgOut12
            if abs(d) >= 0.08 {
                big.append(.init(id: "big.year", tone: d > 0 ? .watch : .good,
                                 title: d > 0 ? "Recent months cost more than your yearly average" : "Recent months cost less than your yearly average",
                                 plain: "Your last 3 months averaged \(m(avgOut3)). Your 12-month average is \(m(avgOut12)).",
                                 because: "That is \(pct(abs(d))) \(d > 0 ? "higher" : "lower") than normal for you.",
                                 confidence: last12.count >= 9 ? .high : .medium, numbers: []))
            }
        }
        if !big.isEmpty { sections.append(.init(id: "big", title: "The big picture", symbol: "chart.pie", findings: big)) }

        // ---------- 2. Income ----------
        var inc: [MoneyReport.Finding] = []
        if let cv = report.incomeVariability, monthlyIncome > 0 {
            let steady = cv < 0.25
            inc.append(.init(id: "inc.steady", tone: steady ? .good : cv < 0.5 ? .neutral : .watch,
                             title: steady ? "Your income is steady" : "Your income goes up and down",
                             plain: steady ? "You can plan on about \(m(monthlyIncome)) a month."
                                           : "Some months bring much more than others. Plan with your lower months, not your best ones.",
                             because: "Your monthly income usually moves about \(pct(cv)) away from its average.",
                             confidence: complete.count >= 4 ? .high : .medium, numbers: []))
        }
        if let share = report.recurringIncomeShare, share >= 0.8 {
            inc.append(.init(id: "inc.single", tone: .neutral, title: "Most of your money comes from one regular source",
                             plain: "\(pct(share)) of your income is a regular payment, like a salary. If it stopped, your safety cash is your backup.",
                             because: "We found income that repeats on a schedule.", confidence: .medium, numbers: []))
        }
        let pays = report.recurring.filter { $0.direction > 0 }
        for s in pays where s.lastDay + Int(s.cadence.approximateDays * 1.3) < today && s.lastDay > today - 120 {
            inc.append(.init(id: "inc.late.\(s.id)", tone: .watch, title: "\(s.title) looks late",
                             plain: "It usually arrives every \(Int(s.cadence.approximateDays.rounded())) days. The last one was \(today - s.lastDay) days ago.",
                             because: "We track when your regular income normally lands.", confidence: .medium, numbers: []))
        }
        if monthlyIncome > 0 {
            let extra = incomes.filter(inP).filter { $0.amount >= monthlyIncome * 0.15 }
                .filter { f in !pays.contains { abs($0.typicalAmount - f.amount) / max($0.typicalAmount, 1) < 0.2 } }
            if let big1 = extra.max(by: { $0.amount < $1.amount }) {
                inc.append(.init(id: "inc.extra", tone: .good, title: "Extra income this period",
                                 plain: "You got \(m(big1.amount)) that is not part of your usual pay\(big1.category.isEmpty ? "" : " (\(big1.category))"). Saving part of it is an easy win.",
                                 because: "It is bigger than 15% of a usual month and does not match a regular payment.",
                                 confidence: .medium, numbers: []))
                actions.append(.init(id: "act.extra", title: "Save half of the extra \(m(big1.amount))",
                                     detail: "Move \(m(big1.amount / 2)) to savings now, before it blends into daily spending.",
                                     monthlyImpact: big1.amount / 2 / max(1, monthsInPeriod), confidence: .medium))
            }
        }
        if !inc.isEmpty { sections.append(.init(id: "income", title: "Money coming in", symbol: "arrow.down.circle", findings: inc)) }

        // ---------- 3. Spending ----------
        var sp: [MoneyReport.Finding] = []
        let pExp = expenses.filter(inP)
        var byCat: [String: Double] = [:]
        for f in pExp { byCat[f.category.isEmpty ? "Other" : f.category, default: 0] += f.amount }
        let top = byCat.sorted { $0.value > $1.value }.prefix(3)
        if pExpense > 0, !top.isEmpty {
            let list = top.map { "\($0.key) \(m($0.value)) (\(pct($0.value / pExpense)))" }.joined(separator: ", ")
            sp.append(.init(id: "sp.top", tone: .neutral, title: "Where your money went",
                            plain: "Your biggest costs were \(list).",
                            because: "We grouped \(pExp.count) spending records by category.", confidence: .high, numbers: []))
        }
        // Movers vs the 3-month average per category.
        if !last3.isEmpty {
            let lo = monthStart.adding(months: -3).dayNumber, hi = monthStart.dayNumber - 1
            var hist: [String: Double] = [:]
            for f in expenses where f.day >= lo && f.day <= hi { hist[f.category.isEmpty ? "Other" : f.category, default: 0] += f.amount / 3 }
            let moves = byCat.compactMap { k, v -> (String, Double, Double)? in
                let base = (hist[k] ?? 0) * monthsInPeriod
                return v - base > max(500, monthlyExpense * 0.03) && base > 0 ? (k, v, base) : nil
            }.sorted { $0.1 - $0.2 > $1.1 - $1.2 }
            if let mv = moves.first {
                sp.append(.init(id: "sp.mover", tone: .watch, title: "\(mv.0) went up",
                                plain: "You spent \(m(mv.1)) on \(mv.0). Normally it is about \(m(mv.2)) for the same time.",
                                because: "That is \(m(mv.1 - mv.2)) more than your average of the last 3 months.",
                                confidence: days >= 10 ? .high : .medium, numbers: []))
                actions.append(.init(id: "act.mover", title: "Bring \(mv.0) back to normal",
                                     detail: "Aim for \(m(mv.2 / monthsInPeriod)) a month. That frees about \(m((mv.1 - mv.2) / monthsInPeriod)).",
                                     monthlyImpact: (mv.1 - mv.2) / monthsInPeriod, confidence: .medium))
            }
        }
        // 50/30/20.
        if let s = review?.split, s.income > 0 {
            let n = s.needs / s.income, w = s.wants / s.income, k = max(0, s.saved) / s.income
            let tone: MoneyReport.Tone = n > 0.6 || w > 0.4 ? .watch : .good
            sp.append(.init(id: "sp.503020", tone: tone, title: "Needs, wants and savings",
                            plain: "Of each \(sym)100 you earn, about \(sym)\(Int((n * 100).rounded())) goes to needs, \(sym)\(Int((w * 100).rounded())) to wants and \(sym)\(Int((k * 100).rounded())) is kept.",
                            because: "A common guide is 50 for needs, 30 for wants and 20 kept. Based on your last \(s.months) months.",
                            confidence: s.unclassified / s.income > 0.2 ? .low : .medium,
                            numbers: [NumberGlossary.explain("needs", value: n, display: pct(n), how: "\(m(s.needs)) needs ÷ \(m(s.income)) income.", status: n <= 0.5 ? "On target." : "Above the 50% guide."),
                                      NumberGlossary.explain("wants", value: w, display: pct(w), how: "\(m(s.wants)) wants ÷ \(m(s.income)) income.", status: w <= 0.3 ? "On target." : "Above the 30% guide.")]))
            if w > 0.3 {
                let cut = (w - 0.3) * s.income / Double(max(1, s.months))
                actions.append(.init(id: "act.wants", title: "Trim wants by \(m(cut)) a month",
                                     detail: "That brings wants to 30% of income, the common guide.", monthlyImpact: cut, confidence: .medium))
            }
        }
        // Payday-week pattern.
        if monthlyIncome > 0 {
            let paydays = Set(incomes.filter { $0.amount >= monthlyIncome * 0.3 && $0.day > today - 180 }.map(\.day))
            if paydays.count >= 3 {
                let recent = expenses.filter { $0.day > today - 180 && $0.day <= today }
                var after = 0.0, afterDays = 0, other = 0.0, otherDays = 0
                var daily: [Int: Double] = [:]
                for f in recent { daily[f.day, default: 0] += f.amount }
                for d in (today - 179)...today {
                    let near = paydays.contains { d >= $0 && d <= $0 + 2 }
                    if near { after += daily[d] ?? 0; afterDays += 1 } else { other += daily[d] ?? 0; otherDays += 1 }
                }
                if afterDays > 0, otherDays > 0, other > 0 {
                    let ratio = (after / Double(afterDays)) / (other / Double(otherDays)) - 1
                    if ratio >= 0.3 {
                        sp.append(.init(id: "sp.payday", tone: .watch, title: "You spend more right after payday",
                                        plain: "In the 3 days after money comes in, you spend \(pct(ratio)) more per day than on other days.",
                                        because: "We looked at \(paydays.count) paydays in the last 6 months.",
                                        confidence: paydays.count >= 5 ? .high : .medium, numbers: []))
                        let move = monthlyIncome * 0.1
                        actions.append(.init(id: "act.payday", title: "Save \(m(move)) on payday",
                                             detail: "Move it to savings the moment pay lands. What you don't see, you don't spend.",
                                             monthlyImpact: move, confidence: .high))
                    }
                }
            }
        }
        // Small frequent purchases.
        if pExpense > 0 {
            let small = pExp.filter { $0.amount <= max(300, monthlyExpense * 0.01) }
            let total = small.reduce(0) { $0 + $1.amount }
            if small.count >= Int(8 * monthsInPeriod) && total / pExpense >= 0.08 {
                sp.append(.init(id: "sp.small", tone: .watch, title: "Small buys add up",
                                plain: "You made \(small.count) small purchases worth \(m(total)) in total. That is \(pct(total / pExpense)) of your spending.",
                                because: "Each was \(m(max(300, monthlyExpense * 0.01))) or less, averaging \(m(total / Double(small.count))).",
                                confidence: .high, numbers: []))
                actions.append(.init(id: "act.small", title: "Cut small buys by a quarter",
                                     detail: "Skipping 1 in 4 saves about \(m(total / 4 / max(monthsInPeriod, 0.5))) a month.",
                                     monthlyImpact: total / 4 / max(monthsInPeriod, 0.5), confidence: .medium))
            }
        }
        // Large one-offs.
        if let big1 = report.largeExpenses.filter({ $0.day >= from && $0.day <= to }).max(by: { $0.amount < $1.amount }) {
            sp.append(.init(id: "sp.large", tone: .neutral, title: "One big expense",
                            plain: "\(m(big1.amount)) on \(big1.category) on \(CivilDate(dayNumber: big1.day).iso). It is much bigger than your usual \(m(big1.typical)).",
                            because: "Unusual one-off costs can make a month look worse than your habits really are.",
                            confidence: .high, numbers: []))
        }
        // Spending creep.
        if last3.count == 3 {
            let e = last3.map(\.expense)
            if e[0] < e[1] && e[1] < e[2] && (e[2] - e[0]) / max(e[0], 1) >= 0.1 {
                sp.append(.init(id: "sp.creep", tone: .watch, title: "Spending has crept up 3 months in a row",
                                plain: "It went from \(m(e[0])) to \(m(e[1])) to \(m(e[2])).",
                                because: "Each month cost more than the one before. Small rises are easy to miss.",
                                confidence: .high, numbers: []))
            }
        }
        if !sp.isEmpty { sections.append(.init(id: "spending", title: "Money going out", symbol: "arrow.up.circle", findings: sp)) }

        // ---------- 4. Bills & subscriptions ----------
        var bills: [MoneyReport.Finding] = []
        let outStreams = report.recurring.filter { $0.direction < 0 && $0.lastDay > today - 75 }
        let billMonthly = outStreams.reduce(0.0) { $0 + $1.typicalAmount * 30.44 / $1.cadence.approximateDays }
        if billMonthly > 0 {
            let share = monthlyIncome > 0 ? billMonthly / monthlyIncome : 0
            bills.append(.init(id: "bills.total", tone: share > 0.5 ? .watch : .neutral, title: "Your regular bills",
                               plain: "You have \(outStreams.count) regular payments costing about \(m(billMonthly)) a month\(monthlyIncome > 0 ? ", or \(pct(share)) of your income" : "").",
                               because: "We found payments that repeat on a schedule.", confidence: .high,
                               numbers: [NumberGlossary.explain("bills", value: billMonthly, display: m(billMonthly),
                                                                how: "Sum of each regular payment, turned into a monthly amount.",
                                                                status: share > 0.5 ? "High. Bills leave little room." : "Fine.")]))
        }
        for s in outStreams {
            guard let last = s.recentAmounts.last, s.recentAmounts.count >= 3 else { continue }
            let before = Stats.median(Array(s.recentAmounts.dropLast()))
            if before > 0, last > before * 1.05, last - before >= 20 {
                bills.append(.init(id: "bills.up.\(s.id)", tone: .watch, title: "\(s.title) costs more now",
                                   plain: "It went from \(m(before)) to \(m(last)).",
                                   because: "Your last payment is \(pct(last / before - 1)) above the usual amount.",
                                   confidence: .high, numbers: []))
                actions.append(.init(id: "act.up.\(s.id)", title: "Check the new price of \(s.title)",
                                     detail: "Ask for the old rate or switch plans. The rise costs \(m((last - before) * 30.44 / s.cadence.approximateDays)) a month.",
                                     monthlyImpact: (last - before) * 30.44 / s.cadence.approximateDays, confidence: .medium))
            }
        }
        let newSubs = outStreams.filter { ($0.occurrenceDays.first ?? 0) > today - 70 }
        for s in newSubs.prefix(3) {
            bills.append(.init(id: "bills.new.\(s.id)", tone: .neutral, title: "New regular payment: \(s.title)",
                               plain: "It started recently and costs about \(m(s.typicalAmount)) each time.",
                               because: "The first payment was on \(CivilDate(dayNumber: s.occurrenceDays.first ?? today).iso).",
                               confidence: .medium, numbers: []))
        }
        if let r = review, !r.subscriptions.isEmpty {
            let cheapest = r.subscriptions.min { $0.typicalAmount < $1.typicalAmount }!
            bills.append(.init(id: "bills.subs", tone: .neutral, title: "Subscriptions",
                               plain: "You pay for \(r.subscriptions.count) subscriptions, about \(m(r.subscriptionsMonthly)) a month. Cancel any you did not use this month.",
                               because: "Smallest is \(cheapest.title) at \(m(cheapest.typicalAmount)).", confidence: .high, numbers: []))
            if r.subscriptions.count >= 3 {
                actions.append(.init(id: "act.subs", title: "Review your \(r.subscriptions.count) subscriptions",
                                     detail: "Cancelling just one saves about \(m(r.subscriptionsMonthly / Double(r.subscriptions.count))) a month.",
                                     monthlyImpact: r.subscriptionsMonthly / Double(r.subscriptions.count), confidence: .medium))
            }
        }
        if let r = review, !r.upcoming.isEmpty {
            let outs = r.upcoming.filter { $0.amount < 0 }.reduce(0) { $0 - $1.amount }
            if outs > 0 {
                bills.append(.init(id: "bills.upcoming", tone: r.liquidAfterUpcoming < 0 ? .alert : .neutral, title: "Coming up in 30 days",
                                   plain: "\(m(outs)) in bills are due. After them you would have about \(m(r.liquidAfterUpcoming)) ready cash.",
                                   because: "From your planned payments and regular bills.", confidence: .high, numbers: []))
            }
        }
        if !bills.isEmpty { sections.append(.init(id: "bills", title: "Bills & subscriptions", symbol: "calendar", findings: bills)) }

        // ---------- 5. Safety net ----------
        var safe: [MoneyReport.Finding] = []
        if monthlyExpense > 0 {
            let months = report.liquid / monthlyExpense
            let tone: MoneyReport.Tone = months >= 6 ? .good : months >= 3 ? .neutral : months >= 1 ? .watch : .alert
            let crypto = AnalyticsEngine.liquidCryptoDetail(snapshot).value
            safe.append(.init(id: "safe.ef", tone: tone, title: months >= 3 ? "Your safety cash is solid" : "Your safety cash is thin",
                              plain: "Your ready cash of \(m(report.liquid)) would cover \(PlainFormat.months(months)) of spending if your income stopped.",
                              because: "Ready cash \(m(report.liquid)) ÷ usual monthly spending \(m(monthlyExpense))."
                                  + (crypto > 0 ? " This includes \(m(crypto)) in stablecoins." : ""),
                              confidence: .high,
                              numbers: [NumberGlossary.explain("emergency", value: months, display: String(format: "%.1f mo", months),
                                                               how: "\(m(report.liquid)) ÷ \(m(monthlyExpense)) a month.",
                                                               status: months >= 6 ? "Very safe." : months >= 3 ? "Safe." : "Below the 3-month goal.")]))
            if months < 3 {
                let gap = 3 * monthlyExpense - report.liquid
                let per = gap / 12
                actions.append(.init(id: "act.ef", title: "Build safety cash: \(m(per)) a month",
                                     detail: "Saving that for 12 months gets you to 3 months of spending (\(m(3 * monthlyExpense))).",
                                     monthlyImpact: per, confidence: .high))
            }
        }
        if let f = forecast {
            if f.chanceBelowZero >= 0.05 {
                safe.append(.init(id: "safe.zero", tone: f.chanceBelowZero >= 0.25 ? .alert : .watch, title: "Risk of running out",
                                  plain: "In \(pct(f.chanceBelowZero)) of our simulations, your cash dropped below zero within \(f.horizonDays) days.",
                                  because: "We replayed your past habits many times with random but realistic changes.",
                                  confidence: .medium, numbers: [NumberGlossary.explain("belowZero", value: f.chanceBelowZero, display: pct(f.chanceBelowZero), how: "Simulated futures that went below zero ÷ all simulated futures.", status: "Above the 5% comfort level.")]))
            }
            if f.lowestExpected < report.liquid * 0.5 {
                safe.append(.init(id: "safe.low", tone: f.lowestExpected < 0 ? .alert : .watch, title: "Tightest day ahead",
                                  plain: "Your cash is expected to be lowest around \(CivilDate(dayNumber: f.lowestDay).iso), at about \(m(f.lowestExpected)).",
                                  because: "That is where bills bunch up before income arrives.", confidence: .medium, numbers: []))
            }
        }
        if !safe.isEmpty { sections.append(.init(id: "safety", title: "Safety net", symbol: "shield", findings: safe)) }

        // ---------- 6. Debt ----------
        var debt: [MoneyReport.Finding] = []
        if report.debt > 0 {
            let ratio = monthlyIncome > 0 ? report.debt / (monthlyIncome * 12) : 0
            debt.append(.init(id: "debt.total", tone: ratio > 0.3 ? .watch : .neutral, title: "What you owe",
                              plain: "Your cards and loans total \(m(report.debt))\(monthlyIncome > 0 ? ", about \(PlainFormat.months(report.debt / monthlyIncome)) of income" : "").",
                              because: "From the balances of your credit card and loan accounts.", confidence: .high,
                              numbers: monthlyIncome > 0 ? [NumberGlossary.explain("debtRatio", value: ratio, display: pct(ratio), how: "\(m(report.debt)) ÷ (\(m(monthlyIncome)) × 12).", status: ratio > 0.3 ? "Above the 30% guide." : "Within the guide.")] : []))
            let pSavedMonthly = pSaved / max(monthsInPeriod, 0.5)
            if pSavedMonthly > 0 {
                let mo = report.debt / pSavedMonthly
                debt.append(.init(id: "debt.payoff", tone: .neutral, title: "Time to be debt-free",
                                  plain: "If you put everything you keep each month toward it, you could clear it in \(PlainFormat.months(mo)).",
                                  because: "\(m(report.debt)) ÷ \(m(pSavedMonthly)) kept a month. Interest would make it a bit longer.",
                                  confidence: .low, numbers: []))
            }
            let interest = expenses.filter { inP($0) && $0.category.lowercased().contains("interest") }.reduce(0) { $0 + $1.amount }
            if interest > 0 {
                debt.append(.init(id: "debt.interest", tone: .watch, title: "Interest you paid",
                                  plain: "You paid \(m(interest)) in interest \(range). That money bought nothing.",
                                  because: "From records in interest categories.", confidence: .high, numbers: []))
                actions.append(.init(id: "act.interest", title: "Pay cards in full",
                                     detail: "Clearing the full balance each month avoids about \(m(interest / max(monthsInPeriod, 0.5))) of interest.",
                                     monthlyImpact: interest / max(monthsInPeriod, 0.5), confidence: .high))
            }
        }
        let personal = snapshot.debts ?? []
        let owedToYou = personal.filter { $0.direction == .lent }.reduce(0) { $0 + NSDecimalNumber(decimal: $1.remaining).doubleValue }
        let youOwe = personal.filter { $0.direction == .borrowed }.reduce(0) { $0 + NSDecimalNumber(decimal: $1.remaining).doubleValue }
        if owedToYou > 0 || youOwe > 0 {
            debt.append(.init(id: "debt.people", tone: youOwe > owedToYou ? .watch : .neutral, title: "Money between you and others",
                              plain: "People owe you \(m(owedToYou)). You owe others \(m(youOwe)).",
                              because: "From your Debts list.", confidence: .high, numbers: []))
        }
        if !debt.isEmpty { sections.append(.init(id: "debt", title: "Debt", symbol: "creditcard", findings: debt)) }

        // ---------- 7. Goals & budgets ----------
        var plan: [MoneyReport.Finding] = []
        let over = budgets.filter { $0.limit > 0 && $0.projected > $0.limit }
        let fine = budgets.filter { $0.limit > 0 && $0.projected <= $0.limit }
        for b in over.prefix(4) {
            let daily = b.remainingDays > 0 ? max(0, b.remaining) / Double(b.remainingDays) : 0
            plan.append(.init(id: "plan.b.\(b.id)", tone: b.spent > b.limit ? .alert : .watch, title: "\(b.budget.name) budget may run over",
                              plain: b.spent > b.limit ? "You are already \(m(b.spent - b.limit)) over the \(m(b.limit)) limit."
                                                       : "At this pace you will spend \(m(b.projected)) of \(m(b.limit)). Keep it to \(m(daily)) a day to stay inside.",
                              because: "Spent \(m(b.spent)) after \(b.elapsedDays) of \(b.totalDays) days.", confidence: b.elapsedDays >= 7 ? .high : .medium, numbers: []))
        }
        if !fine.isEmpty && over.isEmpty {
            plan.append(.init(id: "plan.b.ok", tone: .good, title: "All budgets on track",
                              plain: "Your \(fine.count) budget\(fine.count == 1 ? " is" : "s are") on pace to stay inside the limit.",
                              because: "We projected each budget to the end of its period.", confidence: .high, numbers: []))
        }
        let bal = LedgerMerger.referenceBalances(snapshot)
        for g in snapshot.goals {
            let target = NSDecimalNumber(decimal: g.target).doubleValue
            guard target > 0 else { continue }
            let saved = g.accountIDs.reduce(0.0) { $0 + (bal[$1] ?? 0) }
            let left = max(0, target - saved)
            if left == 0 {
                plan.append(.init(id: "plan.g.\(g.id)", tone: .good, title: "\(g.name): reached", plain: "You saved the full \(m(target)).", because: "The linked accounts hold \(m(saved)).", confidence: .high, numbers: []))
            } else if let td = g.targetDate {
                let monthsLeft = max(1, Double(td.dayNumber - today) / 30.44)
                let need = left / monthsLeft
                let can = max(0, pSaved / max(monthsInPeriod, 0.5))
                plan.append(.init(id: "plan.g.\(g.id)", tone: need <= can ? .good : .watch, title: "\(g.name): \(need <= can ? "on track" : "behind")",
                                  plain: "You need \(m(left)) more by \(td.iso). That is \(m(need)) a month.",
                                  because: "You have \(m(saved)) of \(m(target)). You keep about \(m(can)) a month now.",
                                  confidence: .medium, numbers: []))
                if need > can {
                    actions.append(.init(id: "act.g.\(g.id)", title: "Put \(m(need)) a month into \(g.name)",
                                         detail: "That reaches \(m(target)) by \(td.iso).", monthlyImpact: min(need, monthlyIncome * 0.2), confidence: .medium))
                }
            } else {
                plan.append(.init(id: "plan.g.\(g.id)", tone: .neutral, title: "\(g.name): \(pct(saved / target)) done",
                                  plain: "You have \(m(saved)) of \(m(target)). Add a target date to see the monthly amount you need.",
                                  because: "From the accounts linked to this goal.", confidence: .high, numbers: []))
            }
        }
        if !plan.isEmpty { sections.append(.init(id: "plan", title: "Goals & budgets", symbol: "target", findings: plan)) }

        // ---------- 7b. Where to keep your money ----------
        if let c = currency {
            sections.append(.init(id: "currency", title: "Where to keep your money", symbol: "dollarsign.arrow.circlepath", findings: c.findings))
            if c.stableAmount > 0 {
                actions.append(.init(id: "act.fx", title: "Put \(m(c.stableAmount)) of your next pay into \(c.coin.rawValue)",
                                     detail: "Keep \(m(c.phpAmount)) in pesos for bills and safety cash. \(CurrencyAdvice.disclaimer)",
                                     monthlyImpact: c.expectedMonthlyProtection, confidence: c.confidence))
            }
        }

        // ---------- 8. Future ----------
        var fut: [MoneyReport.Finding] = []
        if let f = forecast {
            let change = f.expectedEnd - report.liquid
            fut.append(.init(id: "fut.forecast", tone: change >= 0 ? .good : .watch, title: change >= 0 ? "Your cash should grow" : "Your cash may shrink",
                             plain: "In \(f.horizonDays) days we expect about \(m(f.expectedEnd)). Most likely between \(m(f.lowEnd)) and \(m(f.highEnd)).",
                             because: "Several forecasting methods were tested on your past data, and the best ones were combined.",
                             confidence: .medium,
                             numbers: [NumberGlossary.explain("forecast", value: f.expectedEnd, display: m(f.expectedEnd), how: "Combined forecast of your liquid balance \(f.horizonDays) days ahead.", status: change >= 0 ? "Rising." : "Falling."),
                                       NumberGlossary.explain("forecastRange", value: f.highEnd - f.lowEnd, display: "\(m(f.lowEnd)) – \(m(f.highEnd))", how: "The 10th and 90th percentile of simulated futures.", status: "Your likely range.")]))
            if let lo = f.cryptoLow, let hi = f.cryptoHigh {
                fut.append(.init(id: "fut.crypto", tone: .neutral, title: "Crypto could swing a lot",
                                 plain: "Your crypto could be worth anywhere from \(m(lo)) to \(m(hi)). Don't count on it for bills.",
                                 because: "Based on how prices moved in the past.", confidence: .low, numbers: []))
            }
        }
        if monthlyIncome > 0 {
            let keepMonthly = monthlyIncome - monthlyExpense
            fut.append(.init(id: "fut.year", tone: keepMonthly >= 0 ? .good : .alert, title: "If nothing changes",
                             plain: keepMonthly >= 0 ? "In 12 months you would have about \(m(report.liquid + keepMonthly * 12)) ready cash, \(m(keepMonthly * 12)) more than today."
                                                     : "In 12 months your ready cash would fall by about \(m(-keepMonthly * 12)).",
                             because: "Usual income \(m(monthlyIncome)) − usual spending \(m(monthlyExpense)) = \(m(keepMonthly)) a month.",
                             confidence: .low, numbers: []))
        }
        if !fut.isEmpty { sections.append(.init(id: "future", title: "Looking ahead", symbol: "sparkles", findings: fut)) }

        // ---------- 9. Data quality ----------
        var dq: [MoneyReport.Finding] = []
        if report.dataAgeDays > 7 {
            dq.append(.init(id: "dq.stale", tone: .watch, title: "Your data is \(report.dataAgeDays) days old",
                            plain: "Sync or import your latest records so this report is accurate.",
                            because: "The newest record is from \(report.dataAgeDays) days ago.", confidence: .high, numbers: []))
        }
        if pExpense > 0 {
            let unsorted = pExp.filter { isUnsorted($0.category, snapshot.settings) }
                .reduce(0) { $0 + $1.amount } / pExpense
            if unsorted > 0.1 {
                dq.append(.init(id: "dq.unsorted", tone: .watch, title: "Some spending has no category",
                                plain: "\(pct(unsorted)) of spending is unsorted. Adding categories makes this report sharper.",
                                because: "Those records have no clear category.", confidence: .high,
                                numbers: [NumberGlossary.explain("uncategorized", value: unsorted, display: pct(unsorted), how: "Unsorted spending ÷ all spending \(range).", status: "Above the 5% goal.")]))
            }
        }
        let noBalance = snapshot.accounts.filter { $0.openingBalance == 0 && $0.reconciliation == nil && $0.kind != .crypto }.count
        if noBalance > 0 && snapshot.accounts.count > 0 {
            dq.append(.init(id: "dq.balances", tone: .neutral, title: "\(noBalance) account\(noBalance == 1 ? " has" : "s have") no starting balance",
                            plain: "Balances for \(noBalance == 1 ? "it" : "them") may be off. Set a starting balance in Accounts.",
                            because: "CSV exports don't include starting balances.", confidence: .medium, numbers: []))
        }
        if !dq.isEmpty { sections.append(.init(id: "data", title: "About your data", symbol: "checkmark.seal", findings: dq)) }

        // ---------- Verdict ----------
        let all = sections.flatMap(\.findings)
        let alerts = all.filter { $0.tone == .alert }.count, watches = all.filter { $0.tone == .watch }.count
        let tone: MoneyReport.Tone = alerts > 0 ? .alert : watches >= 3 ? .watch : watches > 0 ? .neutral : .good
        let verdict: String
        if all.isEmpty {
            verdict = "Not enough records yet. Import or sync a few weeks of data to get your report."
        } else {
            let lead = pSaved >= 0 ? "You kept \(m(pSaved)) \(range)." : "You spent \(m(-pSaved)) more than you earned \(range)."
            let tail: String = switch tone {
            case .good: "Things look healthy. Keep it up."
            case .neutral: "Mostly fine, with \(watches) thing\(watches == 1 ? "" : "s") to watch."
            case .watch: "\(watches) things need a look."
            case .alert: "\(alerts) thing\(alerts == 1 ? " needs" : "s need") attention soon."
            }
            verdict = lead + " " + tail
        }
        // Keep one action per id, best ranked first, at most 5.
        var seen = Set<String>()
        let ranked = actions.filter { $0.monthlyImpact > 0 }.sorted { $0.rank > $1.rank }.filter { seen.insert($0.id).inserted }

        return MoneyReport(periodTitle: period.title, verdict: verdict, tone: tone, score: review?.score,
                           headline: headline, sections: sections, actions: Array(ranked.prefix(5)))
    }

    /// Wallet's fixed "unknown"/"uncategorized" category IDs (identical in every Wallet account).
    static let walletUnknownIDs: Set<String> = ["5c5c32c8-0082-8000-8000-000000000000", "5c5c32c9-0082-8000-8000-000000000000",
                                                "5c5c4e23-00c8-8000-8000-000000000000"]

    /// Uses Wallet's fixed category IDs when synced; falls back to the category name.
    static func isUnsorted(_ category: String, _ settings: LedgerSettings) -> Bool {
        if let id = settings.walletCategoryIDs?[category] { return walletUnknownIDs.contains(id) }
        let c = category.lowercased()
        return c.isEmpty || c.contains("unknown") || c.contains("uncategor") || c == "other"
    }
}
