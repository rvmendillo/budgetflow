import Foundation

public enum RecurrenceCadence: Codable, Hashable, Sendable {
    case monthly(anchorDay: Int)
    case weekly(weekday: Int)
    case biweekly(weekday: Int)

    public var title: String {
        switch self {
        case .monthly(let d): return "Monthly · day \(d)"
        case .weekly(let w): return "Weekly · \(RecurrenceCadence.weekdayName(w))"
        case .biweekly(let w): return "Every 2 weeks · \(RecurrenceCadence.weekdayName(w))"
        }
    }

    public var approximateDays: Double {
        switch self {
        case .monthly: return 30.44
        case .weekly: return 7
        case .biweekly: return 14
        }
    }

    static func weekdayName(_ w: Int) -> String {
        ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][max(0, min(6, w - 1))]
    }
}

public enum WeekendShift: Int, Codable, Sendable {
    case none = 0
    case previousBusinessDay = -1
    case nextBusinessDay = 1

    public func apply(_ day: CivilDate) -> CivilDate {
        guard day.isWeekend else { return day }
        switch self {
        case .none: return day
        case .previousBusinessDay: return day.weekday == 7 ? day.adding(days: -1) : day.adding(days: -2)
        case .nextBusinessDay: return day.weekday == 7 ? day.adding(days: 2) : day.adding(days: 1)
        }
    }
}

/// A repeating income or bill inferred from history (salary, rent, internet, subscriptions…).
public struct RecurringStream: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var category: String
    /// +1 income, −1 expense.
    public var direction: Int
    public var cadence: RecurrenceCadence
    /// Typical magnitude (median of the most recent occurrences).
    public var typicalAmount: Double
    public var amountMAD: Double
    public var recentAmounts: [Double]
    public var occurrenceDays: [Int]
    public var transactionIDs: [String]
    /// Share of cycles in the observed span that actually had an occurrence.
    public var hitRate: Double
    public var lastDay: Int
    public var isActive: Bool
    public var weekendShift: WeekendShift
    /// Calendar months (1...12) where the amount is reliably different, e.g. a 13th-month bonus.
    public var annualPeaks: [Int: Double]
    public var confidence: Double

    public var signedTypical: Double { Double(direction) * typicalAmount }

    /// Expected magnitude for an occurrence in calendar month `month`.
    public func expectedAmount(month: Int) -> Double { annualPeaks[month] ?? typicalAmount }

    /// Average monthly impact (signed), counting peaks.
    public var monthlyEquivalent: Double {
        switch cadence {
        case .monthly:
            let extra = annualPeaks.values.reduce(0) { $0 + ($1 - typicalAmount) }
            return Double(direction) * (typicalAmount + extra / 12) * hitRate
        case .weekly: return Double(direction) * typicalAmount * 30.44 / 7 * hitRate
        case .biweekly: return Double(direction) * typicalAmount * 30.44 / 14 * hitRate
        }
    }

    /// Scheduled days in (after, through].
    public func nextOccurrences(after: Int, through end: Int) -> [Int] {
        guard end > after else { return [] }
        var out: [Int] = []
        switch cadence {
        case .monthly(let anchor):
            let last = CivilDate(dayNumber: lastDay)
            // Cycle month of the last occurrence (handles shifts across a month boundary).
            var cycle = CivilDate(year: last.year, month: last.month, day: 1)
            if anchor >= 25 && last.day <= 6 { cycle = cycle.adding(months: -1) }
            if anchor <= 6 && last.day >= 25 { cycle = cycle.adding(months: 1) }
            var k = 1
            while k < 600 {
                let month = cycle.adding(months: k)
                let nominal = CivilDate(year: month.year, month: month.month,
                                        day: min(anchor, CivilDate.daysInMonth(year: month.year, month: month.month)))
                let d = weekendShift.apply(nominal).dayNumber
                if d > end { break }
                if d > after { out.append(d) }
                k += 1
            }
        case .weekly, .biweekly:
            let step = cadence.approximateDays == 7 ? 7 : 14
            var d = lastDay + step
            while d <= end {
                if d > after { out.append(d) }
                d += step
            }
        }
        return out
    }
}

public struct FlowEvent: Sendable {
    public let id: String
    public let day: Int
    /// Signed reference amount.
    public let amount: Double
    public let category: String
    public let payee: String

    public init(id: String, day: Int, amount: Double, category: String, payee: String = "") {
        self.id = id
        self.day = day
        self.amount = amount
        self.category = category
        self.payee = payee
    }
}

public enum RecurringDetector {
    public struct Options: Sendable {
        public var lookbackDays = 760
        public var dayTolerance = 3
        public var minMonthlyCycles = 3
        public var minHitRate = 0.75
        public var maxExpenseDispersion = 0.35
        public var maxIncomeDispersion = 0.6
        public init() {}
    }

    public static func events(from transactions: [LedgerTransaction], clock: DayClock, accountIDs: Set<String>?) -> [FlowEvent] {
        transactions.compactMap { t in
            guard t.flowClass == .income || t.flowClass == .expense else { return nil }
            if let ids = accountIDs, !ids.contains(t.accountID) { return nil }
            return FlowEvent(id: t.id, day: clock.dayNumber(for: t.date), amount: t.refValue, category: t.category, payee: t.payee)
        }
    }

    /// Salary is often filed under either Wallet's top-level "Income" or "Wage, invoices"; treat both as one
    /// group so a payday recorded under the other category does not break the stream.
    static let salaryCategories: Set<String> = [CategoryTaxonomy.normalize("Income"), CategoryTaxonomy.normalize("Wage, invoices")]

    static func groupKey(_ e: FlowEvent) -> String {
        let dir = e.amount >= 0 ? "+" : "-"
        let payee = e.payee.lowercased().unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " }
        let words = String(payee).split(separator: " ").prefix(3).joined(separator: " ")
        var category = CategoryTaxonomy.normalize(e.category)
        if e.amount > 0 && salaryCategories.contains(category) { category = "salary" }
        return "\(dir)|\(category)|\(words)"
    }

    /// Detects streams using only events on or before `asOf` (no look-ahead; safe inside backtests).
    public static func detect(_ events: [FlowEvent], asOf: Int, options: Options = Options()) -> [RecurringStream] {
        let window = events.filter { $0.day <= asOf && $0.day > asOf - options.lookbackDays && $0.amount != 0 }
        let groups = Dictionary(grouping: window, by: groupKey)
        var streams: [RecurringStream] = []
        for key in groups.keys.sorted() {
            let evs = groups[key]!.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
            let monthly = detectMonthly(evs, asOf: asOf, options: options)
            guard let weekly = detectWeekly(evs, asOf: asOf, options: options) else {
                streams.append(contentsOf: monthly)
                continue
            }
            // A weekly habit also looks like 4–5 "monthly" clusters; semi-monthly pay looks loosely biweekly.
            // Keep monthly only when one or two monthly streams explain the group.
            let explained = monthly.reduce(0) { $0 + $1.transactionIDs.count }
            if !monthly.isEmpty && monthly.count <= 2 && Double(explained) >= 0.8 * Double(evs.count) {
                streams.append(contentsOf: monthly)
            } else {
                streams.append(weekly)
            }
        }
        return streams.sorted { abs($0.monthlyEquivalent) > abs($1.monthlyEquivalent) }
    }

    static func displayTitle(_ e: FlowEvent) -> String {
        e.payee.trimmingCharacters(in: .whitespaces).isEmpty ? e.category : e.payee
    }

    static func detectMonthly(_ evs: [FlowEvent], asOf: Int, options: Options) -> [RecurringStream] {
        guard evs.count >= options.minMonthlyCycles else { return [] }
        let direction = evs[0].amount >= 0 ? 1 : -1
        let dom = evs.map { CivilDate(dayNumber: $0.day).day }
        var remaining = Array(evs.indices)
        var out: [RecurringStream] = []
        while remaining.count >= options.minMonthlyCycles {
            // Anchor with the most events within ±tolerance (circular day-of-month distance).
            var bestAnchor = 1, bestCount = 0
            for a in 1...31 {
                let c = remaining.reduce(0) { $0 + (Stats.dayOfMonthDistance(dom[$1], a) <= options.dayTolerance ? 1 : 0) }
                if c > bestCount { bestCount = c; bestAnchor = a }
            }
            guard bestCount >= options.minMonthlyCycles else { break }
            let members = remaining.filter { Stats.dayOfMonthDistance(dom[$0], bestAnchor) <= options.dayTolerance }
            let memberSet = Set(members)
            remaining.removeAll { memberSet.contains($0) }
            if let s = evaluateMonthly(members.map { evs[$0] }, roughAnchor: bestAnchor, direction: direction, asOf: asOf, options: options) {
                out.append(s)
            }
        }
        return out
    }

    static func cycleMonthIndex(_ c: CivilDate, anchor: Int) -> Int {
        var idx = c.monthIndex
        if anchor >= 25 && c.day <= 6 { idx -= 1 }
        if anchor <= 6 && c.day >= 25 { idx += 1 }
        return idx
    }

    static func evaluateMonthly(_ members: [FlowEvent], roughAnchor: Int, direction: Int, asOf: Int, options: Options) -> RecurringStream? {
        // Anchor = most frequent day of month (ties → closest to the rough anchor).
        var dayCounts: [Int: Int] = [:]
        for e in members { dayCounts[CivilDate(dayNumber: e.day).day, default: 0] += 1 }
        let anchor = dayCounts.max { a, b in
            a.value != b.value ? a.value < b.value
                : Stats.dayOfMonthDistance(a.key, roughAnchor) > Stats.dayOfMonthDistance(b.key, roughAnchor)
        }!.key

        // One event per cycle month: the one closest to the anchor.
        var perCycle: [Int: FlowEvent] = [:]
        for e in members {
            let c = CivilDate(dayNumber: e.day)
            let cycle = cycleMonthIndex(c, anchor: anchor)
            if let existing = perCycle[cycle] {
                let dNew = Stats.dayOfMonthDistance(c.day, anchor)
                let dOld = Stats.dayOfMonthDistance(CivilDate(dayNumber: existing.day).day, anchor)
                if dNew < dOld { perCycle[cycle] = e }
            } else {
                perCycle[cycle] = e
            }
        }
        let cycles = perCycle.keys.sorted()
        let distinct = cycles.count
        guard distinct >= options.minMonthlyCycles else { return nil }
        // Many events per month on the same days → everyday spending, not a bill.
        guard Double(members.count) <= Double(distinct) * 1.25 + 0.5 else { return nil }
        let span = cycles.last! - cycles.first! + 1
        let hitRate = Double(distinct) / Double(span)
        guard hitRate >= options.minHitRate else { return nil }

        let chronological = cycles.map { perCycle[$0]! }
        let magnitudes = chronological.map { abs($0.amount) }
        let recent = Array(magnitudes.suffix(6))
        let typical = Stats.median(recent)
        guard typical > 0 else { return nil }
        let mad = Stats.mad(recent)
        let dispersion = mad / typical
        let limit = direction > 0 ? options.maxIncomeDispersion : options.maxExpenseDispersion
        guard dispersion <= limit else { return nil }

        // Weekend policy observed on cycles whose nominal date fell on a weekend.
        var shiftVotes = 0
        for (cycle, e) in perCycle {
            let y = Int(floor(Double(cycle) / 12.0)), m = cycle - y * 12 + 1
            let nominal = CivilDate(year: y, month: m, day: min(anchor, CivilDate.daysInMonth(year: y, month: m)))
            guard nominal.isWeekend else { continue }
            let offset = e.day - nominal.dayNumber
            if offset < 0 { shiftVotes -= 1 } else if offset > 0 { shiftVotes += 1 }
        }
        let shift: WeekendShift = shiftVotes < 0 ? .previousBusinessDay : (shiftVotes > 0 ? .nextBusinessDay : .none)

        // Annual peaks: the same calendar month is far above typical in at least two different years.
        var byCalendarMonth: [Int: [Double]] = [:]
        for (cycle, e) in perCycle {
            let m = cycle - Int(floor(Double(cycle) / 12.0)) * 12 + 1
            byCalendarMonth[m, default: []].append(abs(e.amount))
        }
        var peaks: [Int: Double] = [:]
        for (m, values) in byCalendarMonth where values.count >= 2 {
            if values.allSatisfy({ $0 >= typical * 1.4 }) { peaks[m] = Stats.median(values) }
        }

        let lastDay = chronological.last!.day
        let isActive = asOf - lastDay <= 45
        let confidence = max(0, min(1, hitRate * (1 - min(0.5, dispersion)) * min(1, Double(distinct) / 6)))
        let title = displayTitle(chronological.last!)
        let id = "rec-" + String(SHA256Digest.hex(string: "\(direction)|\(CategoryTaxonomy.normalize(title))|m\(anchor)").prefix(12))
        return RecurringStream(id: id, title: title, category: chronological.last!.category, direction: direction,
                               cadence: .monthly(anchorDay: anchor), typicalAmount: typical, amountMAD: mad,
                               recentAmounts: recent, occurrenceDays: chronological.map(\.day),
                               transactionIDs: chronological.map(\.id), hitRate: hitRate, lastDay: lastDay,
                               isActive: isActive, weekendShift: shift, annualPeaks: peaks, confidence: confidence)
    }

    static func detectWeekly(_ evs: [FlowEvent], asOf: Int, options: Options) -> RecurringStream? {
        // Collapse to one event per day.
        var byDay: [Int: FlowEvent] = [:]
        for e in evs { byDay[e.day] = byDay[e.day].map { abs($0.amount) >= abs(e.amount) ? $0 : e } ?? e }
        let days = byDay.keys.sorted()
        guard days.count >= 6, evs.count <= days.count + days.count / 4 else { return nil }
        let intervals = zip(days.dropFirst(), days).map { Double($0 - $1) }
        let m = Stats.median(intervals)
        let period: Double
        if m >= 6 && m <= 8 { period = 7 } else if m >= 12 && m <= 16 { period = 14 } else { return nil }
        let tolerance = period == 7 ? 1.0 : 2.0
        let regular = Double(intervals.filter { abs($0 - period) <= tolerance }.count) / Double(intervals.count)
        guard regular >= 0.75, Stats.mad(intervals) <= tolerance else { return nil }
        let direction = evs[0].amount >= 0 ? 1 : -1
        let chronological = days.map { byDay[$0]! }
        let recent = Array(chronological.suffix(8).map { abs($0.amount) })
        let typical = Stats.median(recent)
        guard typical > 0 else { return nil }
        let mad = Stats.mad(recent)
        let limit = direction > 0 ? options.maxIncomeDispersion : options.maxExpenseDispersion + 0.15
        guard mad / typical <= limit else { return nil }
        var weekdayCounts: [Int: Int] = [:]
        for d in days { weekdayCounts[CivilDate.weekday(ofDayNumber: d), default: 0] += 1 }
        let weekday = weekdayCounts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }!.key
        let lastDay = days.last!
        let isActive = Double(asOf - lastDay) <= period * 2
        let title = displayTitle(chronological.last!)
        let cadence: RecurrenceCadence = period == 7 ? .weekly(weekday: weekday) : .biweekly(weekday: weekday)
        let confidence = max(0, min(1, regular * (1 - min(0.5, mad / typical)) * min(1, Double(days.count) / 10)))
        let id = "rec-" + String(SHA256Digest.hex(string: "\(direction)|\(CategoryTaxonomy.normalize(title))|w\(Int(period))").prefix(12))
        return RecurringStream(id: id, title: title, category: chronological.last!.category, direction: direction,
                               cadence: cadence, typicalAmount: typical, amountMAD: mad, recentAmounts: recent,
                               occurrenceDays: days, transactionIDs: chronological.map(\.id), hitRate: regular,
                               lastDay: lastDay, isActive: isActive, weekendShift: .none, annualPeaks: [:],
                               confidence: confidence)
    }
}
