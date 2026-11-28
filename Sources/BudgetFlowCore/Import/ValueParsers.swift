import Foundation

public enum SlashDateOrder: String, Codable, Sendable {
    case monthFirst
    case dayFirst
}

/// Fast, locale-independent parsers for the date and number formats found in finance exports.
public enum ValueParsers {
    // MARK: Dates

    public struct DateParts: Equatable, Sendable {
        public var year: Int, month: Int, day: Int
        public var hour = 0, minute = 0, second = 0
        public var nanosecond = 0
        /// Seconds east of UTC when the string carried an offset or "Z".
        public var utcOffsetSeconds: Int?
    }

    /// Returns the two leading numbers of a slash/dot date, used to decide day-first vs month-first.
    public static func leadingPair(_ s: String) -> (Int, Int)? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        let sep: Character
        if trimmed.contains("/") { sep = "/" } else if trimmed.contains(".") { sep = "." } else { return nil }
        let datePart = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
        let comps = datePart.split(separator: sep)
        guard comps.count == 3, comps[2].count == 4, let a = Int(comps[0]), let b = Int(comps[1]) else { return nil }
        return (a, b)
    }

    public static func parseDateParts(_ raw: String, slashOrder: SlashDateOrder = .monthFirst) -> DateParts? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 8 else { return nil }
        let scalars = Array(s.unicodeScalars)
        var idx = 0

        func readInt(maxDigits: Int) -> (value: Int, digits: Int)? {
            var v = 0, n = 0
            while idx < scalars.count, n < maxDigits, let d = digit(scalars[idx]) {
                v = v * 10 + d; n += 1; idx += 1
            }
            return n == 0 ? nil : (v, n)
        }
        func peek() -> Unicode.Scalar? { idx < scalars.count ? scalars[idx] : nil }
        func consume(_ c: Unicode.Scalar) -> Bool {
            if peek() == c { idx += 1; return true }
            return false
        }

        var parts: DateParts
        guard let first = readInt(maxDigits: 4) else { return nil }
        if first.digits == 4 {
            // ISO-like: YYYY-MM-DD or YYYY/MM/DD
            let sep = peek()
            guard sep == "-" || sep == "/" || sep == "." else { return nil }
            idx += 1
            guard let m = readInt(maxDigits: 2), let sep2 = peek(), sep2 == sep else { return nil }
            idx += 1
            guard let d = readInt(maxDigits: 2) else { return nil }
            parts = DateParts(year: first.value, month: m.value, day: d.value)
        } else {
            let sep = peek()
            guard sep == "/" || sep == "." || sep == "-" else { return nil }
            idx += 1
            guard let second = readInt(maxDigits: 2), peek() == sep else { return nil }
            idx += 1
            guard let y = readInt(maxDigits: 4), y.digits == 4 else { return nil }
            if sep == "." || slashOrder == .dayFirst {
                parts = DateParts(year: y.value, month: second.value, day: first.value)
            } else {
                parts = DateParts(year: y.value, month: first.value, day: second.value)
            }
        }
        guard (1...12).contains(parts.month), parts.day >= 1,
              parts.day <= CivilDate.daysInMonth(year: parts.year, month: parts.month) else { return nil }

        // Optional time.
        if consume("T") || consume(" ") {
            while consume(" ") {}
            if let h = readInt(maxDigits: 2) {
                guard consume(":"), let mi = readInt(maxDigits: 2) else { return nil }
                parts.hour = h.value
                parts.minute = mi.value
                if consume(":"), let sec = readInt(maxDigits: 2) {
                    parts.second = sec.value
                    if consume(".") || consume(",") {
                        var frac = 0, digits = 0
                        while let d = peek().flatMap(digit) {
                            if digits < 9 { frac = frac * 10 + d; digits += 1 }
                            idx += 1
                        }
                        while digits < 9 { frac *= 10; digits += 1 }
                        parts.nanosecond = frac
                    }
                }
                while consume(" ") {}
                // 12-hour clock suffix.
                if let c = peek(), c == "A" || c == "a" || c == "P" || c == "p" {
                    let isPM = c == "P" || c == "p"
                    idx += 1
                    _ = consume("M") || consume("m")
                    guard (1...12).contains(parts.hour) else { return nil }
                    if isPM && parts.hour < 12 { parts.hour += 12 }
                    if !isPM && parts.hour == 12 { parts.hour = 0 }
                }
                guard parts.hour < 24, parts.minute < 60, parts.second < 61 else { return nil }
            }
        }
        // Optional zone: Z, +HH:MM, +HHMM, +HH
        while consume(" ") {}
        if consume("Z") || consume("z") {
            parts.utcOffsetSeconds = 0
        } else if let c = peek(), c == "+" || c == "-" {
            idx += 1
            guard let oh = readInt(maxDigits: 2) else { return nil }
            var om = 0
            if consume(":") {
                guard let v = readInt(maxDigits: 2) else { return nil }
                om = v.value
            } else if let v = readInt(maxDigits: 2) {
                om = v.value
            }
            let sign = c == "-" ? -1 : 1
            parts.utcOffsetSeconds = sign * (oh.value * 3600 + om * 60)
        } else if s.hasSuffix(" UTC") || s.hasSuffix(" GMT") {
            parts.utcOffsetSeconds = 0
            idx = scalars.count
        }
        guard idx == scalars.count else { return nil }
        return parts
    }

    public static func makeDate(_ p: DateParts, timeZone: TimeZone) -> Date? {
        if let offset = p.utcOffsetSeconds {
            let days = CivilDate.daysFromCivil(p.year, p.month, p.day)
            let seconds = Double(days) * 86_400 + Double(p.hour * 3600 + p.minute * 60 + p.second) - Double(offset)
            return Date(timeIntervalSince1970: seconds + Double(p.nanosecond) / 1e9)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var comps = DateComponents()
        comps.year = p.year; comps.month = p.month; comps.day = p.day
        comps.hour = p.hour; comps.minute = p.minute; comps.second = p.second
        guard let base = cal.date(from: comps) else { return nil }
        return base.addingTimeInterval(Double(p.nanosecond) / 1e9)
    }

    public static func parseDate(_ s: String, timeZone: TimeZone, slashOrder: SlashDateOrder = .monthFirst) -> Date? {
        guard let p = parseDateParts(s, slashOrder: slashOrder) else { return nil }
        return makeDate(p, timeZone: timeZone)
    }

    // MARK: Numbers

    /// Parses amounts such as `858.25`, `-1,234.50`, `1.234,50`, `(45.00)`, `₱ 1,000`, `PHP 12.5`.
    public static func parseDecimal(_ raw: String) -> Decimal? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast())
        }
        // Keep digits, separators and signs only.
        var kept = ""
        for ch in s.unicodeScalars {
            if digit(ch) != nil || ch == "." || ch == "," || ch == "-" || ch == "+" {
                kept.unicodeScalars.append(ch)
            } else if ch == "\u{2212}" { // unicode minus
                kept.append("-")
            }
        }
        if kept.hasSuffix("-") { negative.toggle(); kept.removeLast() }
        if kept.hasPrefix("-") { negative.toggle(); kept.removeFirst() } else if kept.hasPrefix("+") { kept.removeFirst() }
        guard !kept.isEmpty, !kept.contains("-"), !kept.contains("+") else { return nil }

        let lastDot = kept.lastIndex(of: ".")
        let lastComma = kept.lastIndex(of: ",")
        var normalized: String
        switch (lastDot, lastComma) {
        case let (dot?, comma?):
            if dot > comma { // 1,234.56
                normalized = kept.replacingOccurrences(of: ",", with: "")
            } else { // 1.234,56
                normalized = kept.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            }
        case (nil, let comma?):
            let commas = kept.filter { $0 == "," }.count
            let decimals = kept.distance(from: comma, to: kept.endIndex) - 1
            if commas == 1 && decimals != 3 {
                normalized = kept.replacingOccurrences(of: ",", with: ".")
            } else {
                normalized = kept.replacingOccurrences(of: ",", with: "")
            }
        case (let dot?, nil):
            let dots = kept.filter { $0 == "." }.count
            if dots > 1 {
                // 1.234.567 — thousands separators only.
                normalized = kept.replacingOccurrences(of: ".", with: "")
            } else {
                _ = dot
                normalized = kept
            }
        default:
            normalized = kept
        }
        guard !normalized.isEmpty, normalized != "." else { return nil }
        guard var value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        if negative { value = -value }
        return value
    }

    public static func parseBool(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "yes", "y", "1", "t": return true
        case "false", "no", "n", "0", "f", "": return false
        default: return nil
        }
    }

    @inline(__always) static func digit(_ c: Unicode.Scalar) -> Int? {
        let v = c.value
        return (48...57).contains(v) ? Int(v - 48) : nil
    }
}
