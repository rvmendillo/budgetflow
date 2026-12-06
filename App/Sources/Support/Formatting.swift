import Foundation
import BudgetFlowCore

enum Fmt {
    /// Explicitly typed so chart axes don't see an ambiguous `.percent`.
    static let percentAxis: FloatingPointFormatStyle<Double>.Percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))

    static func money(_ value: Double, code: String, decimals: Int = 0) -> String {
        guard value.isFinite else { return "—" }
        return value.formatted(.currency(code: code).precision(.fractionLength(decimals)))
    }

    static func moneyCents(_ value: Double, code: String) -> String { money(value, code: code, decimals: 2) }

    static func signedMoney(_ value: Double, code: String) -> String {
        guard value.isFinite else { return "—" }
        let s = money(abs(value), code: code)
        return value > 0.005 ? "+\(s)" : (value < -0.005 ? "−\(s)" : s)
    }

    static func currencySymbol(_ code: String) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code
        return f.currencySymbol ?? code
    }

    /// ₱358K, ₱1.24M — for chart axes and tight spaces.
    /// 1.2K, 3.4M without a currency — for chart axes.
    static func compact(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    static func compact(_ value: Double, code: String) -> String {
        guard value.isFinite else { return "—" }
        let sign = value < 0 ? "−" : ""
        let a = abs(value)
        let symbol = currencySymbol(code)
        switch a {
        case 1_000_000_000...: return "\(sign)\(symbol)\(number(a / 1_000_000_000, decimals: 2))B"
        case 1_000_000...: return "\(sign)\(symbol)\(number(a / 1_000_000, decimals: 2))M"
        case 10_000...: return "\(sign)\(symbol)\(number(a / 1000, decimals: 0))K"
        case 1000...: return "\(sign)\(symbol)\(number(a / 1000, decimals: 1))K"
        default: return "\(sign)\(symbol)\(number(a, decimals: 0))"
        }
    }

    static func percent(_ value: Double?, decimals: Int = 0) -> String {
        guard let value, value.isFinite else { return "—" }
        return value.formatted(.percent.precision(.fractionLength(decimals)))
    }

    static func number(_ value: Double, decimals: Int = 0) -> String {
        guard value.isFinite else { return "—" }
        return value.formatted(.number.precision(.fractionLength(decimals)))
    }

    static func day(_ dayNumber: Int, style: Date.FormatStyle = .dateTime.month(.abbreviated).day().year()) -> String {
        DayClock(timeZone: .current).noon(dayNumber).formatted(style)
    }

    static func shortDay(_ dayNumber: Int) -> String {
        day(dayNumber, style: .dateTime.month(.abbreviated).day())
    }

    static func calcValue(_ v: CalcValue, code: String) -> String {
        switch v.unit {
        case .money: return moneyCents(v.value, code: code)
        case .percent: return percent(v.value, decimals: 1)
        case .days: return "\(number(v.value)) d"
        case .count: return number(v.value)
        case .ratio: return number(v.value, decimals: 3)
        case .plain: return abs(v.value) >= 1000 ? number(v.value) : number(v.value, decimals: 4)
        }
    }

    static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
}

extension Int {
    /// Day number → local noon Date for charts.
    var chartDate: Date { DayClock(timeZone: .current).noon(self) }
}
