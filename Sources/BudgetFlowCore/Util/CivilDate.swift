import Foundation

/// A calendar date without time or time zone. `dayNumber` counts days since 1970-01-01,
/// using Howard Hinnant's civil-date algorithms (proleptic Gregorian calendar).
public struct CivilDate: Hashable, Codable, Comparable, CustomStringConvertible, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(dayNumber: Int) {
        let (y, m, d) = CivilDate.civilFromDays(dayNumber)
        self.init(year: y, month: m, day: d)
    }

    /// Parses `YYYY-MM-DD`.
    public init?(iso: String) {
        let parts = iso.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), d >= 1, d <= CivilDate.daysInMonth(year: y, month: m) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public var dayNumber: Int { CivilDate.daysFromCivil(year, month, day) }

    /// 1 = Sunday ... 7 = Saturday (matches `Calendar.component(.weekday:)`).
    public var weekday: Int { CivilDate.weekday(ofDayNumber: dayNumber) }

    public var isWeekend: Bool { weekday == 1 || weekday == 7 }

    public var iso: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var description: String { iso }

    /// `YYYY-MM` key used for monthly aggregates.
    public var monthKey: String { String(format: "%04d-%02d", year, month) }

    /// Months since year 0 — handy for month arithmetic.
    public var monthIndex: Int { year * 12 + (month - 1) }

    public func adding(days: Int) -> CivilDate { CivilDate(dayNumber: dayNumber + days) }

    /// Adds months, clamping the day to the target month's length (Jan 31 + 1 month = Feb 28/29).
    public func adding(months: Int) -> CivilDate {
        let index = monthIndex + months
        let y = Int(floor(Double(index) / 12.0))
        let m = index - y * 12 + 1
        return CivilDate(year: y, month: m, day: min(day, CivilDate.daysInMonth(year: y, month: m)))
    }

    public static func < (lhs: CivilDate, rhs: CivilDate) -> Bool { lhs.dayNumber < rhs.dayNumber }

    public static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 30
        }
    }

    public static func weekday(ofDayNumber z: Int) -> Int {
        // 1970-01-01 was a Thursday.
        (((z + 4) % 7) + 7) % 7 + 1
    }

    public static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = month > 2 ? month - 3 : month + 9
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    public static func civilFromDays(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }
}

/// Converts instants to local calendar days in one time zone (DST-safe, via `Calendar`).
public struct DayClock: Sendable {
    public let timeZone: TimeZone
    private let calendar: Calendar

    public init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        self.calendar = cal
    }

    public func civil(for date: Date) -> CivilDate {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return CivilDate(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    public func dayNumber(for date: Date) -> Int { civil(for: date).dayNumber }

    /// Local midnight at the start of `dayNumber`.
    public func startOfDay(_ dayNumber: Int) -> Date {
        let c = CivilDate(dayNumber: dayNumber)
        var comps = DateComponents()
        comps.year = c.year; comps.month = c.month; comps.day = c.day
        comps.hour = 0; comps.minute = 0; comps.second = 0
        return calendar.date(from: comps) ?? Date(timeIntervalSince1970: TimeInterval(dayNumber) * 86_400)
    }

    /// A representative instant (local noon) for a calendar day; avoids DST edge cases.
    public func noon(_ dayNumber: Int) -> Date {
        let c = CivilDate(dayNumber: dayNumber)
        var comps = DateComponents()
        comps.year = c.year; comps.month = c.month; comps.day = c.day
        comps.hour = 12
        return calendar.date(from: comps) ?? Date(timeIntervalSince1970: TimeInterval(dayNumber) * 86_400 + 43_200)
    }

    public func today(now: Date = Date()) -> Int { dayNumber(for: now) }
}
