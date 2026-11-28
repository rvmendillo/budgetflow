import Foundation
@testable import BudgetFlowCore

/// Deterministic, fully synthetic Wallet-format export used by the public test-suite.
/// It mimics the structure of real exports (semi-monthly pay, rent, daily food, transfers between
/// accounts, one-sided transfers, foreign-currency records with one bad exchange rate, tricky quoting)
/// without containing anyone's real data. Every record is also returned in structured form so tests can
/// compare importer output against ground truth.
struct SyntheticWallet {
    struct Rec {
        var account: String
        var category: String
        var currency: String
        var amount: Decimal      // signed, record currency
        var ref: Decimal         // signed, PHP
        var note: String
        var date: Date
        var transfer: Bool
        var labels: [String]
        var paymentType = "Cash"
        var payee = ""
    }

    static let timeZone = TimeZone(identifier: "Asia/Manila")!
    static let firstDay = CivilDate(year: 2025, month: 1, day: 1)
    static let lastDay = CivilDate(year: 2025, month: 12, day: 31)

    var records: [Rec] = []

    static func instant(_ day: CivilDate, _ hour: Int, _ minute: Int, _ second: Int = 0, ms: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute, second: second)
        return cal.date(from: comps)!.addingTimeInterval(Double(ms) / 1000)
    }

    /// Previous business day when `day` falls on a weekend (how many PH employers pay).
    static func payday(_ day: CivilDate) -> CivilDate {
        switch day.weekday {
        case 7: return day.adding(days: -1)
        case 1: return day.adding(days: -2)
        default: return day
        }
    }

    static func make(seed: UInt64 = 42) -> SyntheticWallet {
        var w = SyntheticWallet()
        var rng = SeededGenerator(seed: seed)
        func money(_ lo: Int, _ hi: Int) -> Decimal {
            // cents precision
            let cents = lo * 100 + rng.nextInt((hi - lo) * 100 + 1)
            return Decimal(cents) / 100
        }
        var day = firstDay
        while day <= lastDay {
            let wd = day.weekday
            // Food & drinks, twice a day.
            w.records.append(Rec(account: "Wallet Main", category: "Restaurant, fast-food", currency: "PHP",
                                 amount: -money(120, 380), ref: 0, note: "", date: instant(day, 12, 15, 0, ms: 101), transfer: false, labels: []))
            w.records.append(Rec(account: "Cash", category: "Food & Drinks", currency: "PHP",
                                 amount: -money(40, 160), ref: 0, note: "", date: instant(day, 19, 5, 30, ms: 202), transfer: false, labels: []))
            // Commute on weekdays.
            if wd >= 2 && wd <= 6 {
                w.records.append(Rec(account: "Wallet Main", category: "Transportation", currency: "PHP",
                                     amount: -Decimal(string: "120.00")!, ref: 0, note: "", date: instant(day, 8, 0), transfer: false, labels: []))
            }
            // Weekly groceries on Saturday.
            if wd == 7 {
                w.records.append(Rec(account: "Wallet Main", category: "Groceries", currency: "PHP",
                                     amount: -money(1800, 3200), ref: 0, note: "Weekly market; \"suki\" stall", date: instant(day, 10, 30), transfer: false, labels: ["Family"]))
            }
            day = day.adding(days: 1)
        }
        for month in 1...12 {
            let m9 = payday(CivilDate(year: 2025, month: month, day: 9))
            let m24 = payday(CivilDate(year: 2025, month: month, day: 24))
            w.records.append(Rec(account: "Wallet Main", category: "Income", currency: "PHP", amount: Decimal(string: "23000.00")!,
                                 ref: 0, note: "", date: instant(m9, 13, 0), transfer: false, labels: [], paymentType: "Transfer"))
            w.records.append(Rec(account: "Wallet Main", category: "Income", currency: "PHP", amount: Decimal(string: "20000.00")!,
                                 ref: 0, note: "", date: instant(m24, 13, 0), transfer: false, labels: [], paymentType: "Transfer"))
            w.records.append(Rec(account: "Wallet Main", category: "Rent", currency: "PHP", amount: -Decimal(8000),
                                 ref: 0, note: "Rent, unit 4B", date: instant(CivilDate(year: 2025, month: month, day: 5), 9, 0), transfer: false, labels: []))
            w.records.append(Rec(account: "Wallet Main", category: "Internet", currency: "PHP", amount: -Decimal(string: "1699.00")!,
                                 ref: 0, note: "", date: instant(CivilDate(year: 2025, month: month, day: 15), 9, 30), transfer: false, labels: []))
            // Internal transfer recorded with Wallet's transfer feature (same instant on both legs).
            let t10 = instant(CivilDate(year: 2025, month: month, day: 10), 18, 0, 0, ms: 555)
            w.records.append(Rec(account: "Wallet Main", category: "Transfer, withdraw", currency: "PHP", amount: -Decimal(5000),
                                 ref: 0, note: "", date: t10, transfer: true, labels: []))
            w.records.append(Rec(account: "City Bank", category: "Transfer, withdraw", currency: "PHP", amount: Decimal(5000),
                                 ref: 0, note: "", date: t10, transfer: true, labels: []))
            // Card spending and its payment (legs entered separately, 2 minutes apart).
            for k in 0..<3 {
                w.records.append(Rec(account: "Card Gold", category: "Restaurant, fast-food", currency: "PHP", amount: -Decimal(1000),
                                     ref: 0, note: "", date: instant(CivilDate(year: 2025, month: month, day: 3 + 7 * k), 20, 0), transfer: false, labels: [], paymentType: "Credit card"))
            }
            w.records.append(Rec(account: "Wallet Main", category: "Transfer, withdraw", currency: "PHP", amount: -Decimal(3000),
                                 ref: 0, note: "", date: instant(CivilDate(year: 2025, month: month, day: 20), 7, 0), transfer: true, labels: []))
            w.records.append(Rec(account: "Card Gold", category: "Transfer, withdraw", currency: "PHP", amount: Decimal(3000),
                                 ref: 0, note: "", date: instant(CivilDate(year: 2025, month: month, day: 20), 7, 2), transfer: true, labels: []))
            // Quarterly one-sided transfer in from an untracked account.
            if month % 3 == 0 {
                w.records.append(Rec(account: "Wallet Main", category: "Transfer, withdraw", currency: "PHP", amount: Decimal(10000),
                                     ref: 0, note: "From untracked savings", date: instant(CivilDate(year: 2025, month: month, day: 27), 11, 0), transfer: true, labels: []))
            }
        }
        // A trip in USD: ref amounts at 56 PHP/USD, except one record with a nonsense rate.
        let trip = CivilDate(year: 2025, month: 7, day: 14)
        let usd: [(String, String)] = [("Restaurant, fast-food", "25.50"), ("Holiday, trips, hotels", "120.00"), ("Shopping", "40.00"), ("Public transport", "8.25")]
        for (i, (cat, amt)) in usd.enumerated() {
            let a = -Decimal(string: amt)!
            w.records.append(Rec(account: "Travel Cash", category: cat, currency: "USD", amount: a, ref: (a * 56).rounded(scale: 2),
                                 note: i == 0 ? "Café “Señor” — line1\nline2" : "", date: instant(trip, 10 + i, 0), transfer: false, labels: ["Trip"]))
        }
        w.records.append(Rec(account: "Travel Cash", category: "Public transport", currency: "USD", amount: -Decimal(200),
                             ref: -Decimal(string: "3.57")!, note: "rate typo", date: instant(trip, 16, 0), transfer: false, labels: ["Trip"]))
        // Fill PHP ref amounts.
        for i in w.records.indices where w.records[i].currency == "PHP" { w.records[i].ref = w.records[i].amount }
        w.records.sort { $0.date > $1.date } // Wallet exports newest first
        return w
    }

    static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    static func field(_ s: String) -> String {
        if s.contains(";") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    func csv(lineEnding: String = "\n") -> String {
        var out = "account;category;currency;amount;ref_currency_amount;type;payment_type;note;date;transfer;payee;labels" + lineEnding
        for r in records {
            let type = r.amount >= 0 ? "Income" : "Expense"
            let amount = NSDecimalNumber(decimal: r.amount.magnitudeValue).stringValue
            let ref = NSDecimalNumber(decimal: r.ref.magnitudeValue).stringValue
            let cols = [r.account, r.category, r.currency, amount, ref, type, r.paymentType, r.note,
                        SyntheticWallet.isoFormatter.string(from: r.date), r.transfer ? "true" : "false", r.payee,
                        r.labels.joined(separator: "|")]
            out += cols.map(SyntheticWallet.field).joined(separator: ";") + lineEnding
        }
        return out
    }

    var totalRef: Decimal { records.reduce(Decimal(0)) { $0 + $1.ref } }
    var regularIncome: Decimal { records.filter { !$0.transfer && $0.ref > 0 }.reduce(Decimal(0)) { $0 + $1.ref } }
    var regularExpense: Decimal { records.filter { !$0.transfer && $0.ref < 0 }.reduce(Decimal(0)) { $0 - $1.ref } }
}
