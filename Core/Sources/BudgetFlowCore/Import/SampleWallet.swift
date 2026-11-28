import Foundation

/// Generates a realistic, entirely fictional Wallet-format export so people can explore BudgetFlow before
/// importing their own data (and so UI tests exercise the real import pipeline).
public enum SampleWallet {
    public static let fileName = "BudgetFlow-sample-wallet-export.csv"

    /// Wallet exports carry no starting balances. For the sample, give each asset account the smallest opening
    /// balance that keeps it from going negative plus a small cushion, so the demo looks like a real ledger.
    public static func applySampleOpeningBalances(_ snapshot: inout LedgerSnapshot) {
        for i in snapshot.accounts.indices where !snapshot.accounts[i].kind.isLiability && snapshot.accounts[i].reconciliation == nil {
            let a = snapshot.accounts[i]
            let need = LedgerMerger.suggestedOpening(for: a, transactions: snapshot.transactions, referenceCurrency: snapshot.settings.referenceCurrency) ?? 0
            let cushion: Decimal = a.kind == .cash ? 1_500 : 8_000
            let raw = (need + cushion).doubleValue
            snapshot.accounts[i].openingBalance = Decimal((raw / 500).rounded(.up) * 500)
        }
    }

    /// One year of records ending on `lastDay`, newest first, `;`-separated like Wallet's web export.
    public static func csv(endingOn lastDay: CivilDate, timeZone: TimeZone = .current, seed: UInt64 = 7) -> String {
        var rng = SeededGenerator(seed: seed)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        struct Row { var account, category, currency: String; var amount: Decimal; var ref: Decimal; var note: String; var date: Date; var transfer: Bool; var labels: String }
        var rows: [Row] = []
        func at(_ d: CivilDate, _ h: Int, _ m: Int, _ s: Int = 0) -> Date {
            cal.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: h, minute: m, second: s))!
        }
        func money(_ lo: Int, _ hi: Int) -> Decimal { Decimal(lo * 100 + rng.nextInt((hi - lo) * 100 + 1)) / 100 }
        func add(_ account: String, _ category: String, _ amount: Decimal, _ date: Date, note: String = "", transfer: Bool = false, labels: String = "") {
            rows.append(Row(account: account, category: category, currency: "PHP", amount: amount, ref: amount, note: note, date: date, transfer: transfer, labels: labels))
        }
        let first = lastDay.adding(days: -364)
        var d = first
        while d <= lastDay {
            add("Everyday Wallet", "Restaurant, fast-food", -money(120, 420), at(d, 12, 20))
            if rng.nextUnit() < 0.7 { add("Cash", "Food & Drinks", -money(40, 180), at(d, 18, 45)) }
            if d.weekday >= 2 && d.weekday <= 6 { add("Everyday Wallet", "Transportation", -money(90, 260), at(d, 8, 5)) }
            if d.weekday == 7 { add("Everyday Wallet", "Groceries", -money(1200, 2600), at(d, 10, 30), labels: "Household") }
            if rng.nextUnit() < 0.03 { add("Rewards Card", "Shopping", -money(800, 4500), at(d, 19, 10)) }
            if rng.nextUnit() < 0.01 { add("Rewards Card", "Electronics, accessories", -money(2000, 9000), at(d, 15, 0)) }
            if d.day == 1 { add("Savings Bank", "Interests, dividends", money(90, 140), at(d, 6, 0)) }
            d = d.adding(days: 1)
        }
        var m = CivilDate(year: first.year, month: first.month, day: 1)
        while m <= lastDay {
            func payday(_ day: Int) -> CivilDate {
                let c = CivilDate(year: m.year, month: m.month, day: min(day, CivilDate.daysInMonth(year: m.year, month: m.month)))
                return c.weekday == 7 ? c.adding(days: -1) : (c.weekday == 1 ? c.adding(days: -2) : c)
            }
            let p15 = payday(15), pEnd = payday(30)
            let bonus = m.month == 12 ? Decimal(28_000) : 0
            for (p, amt) in [(p15, Decimal(24_500)), (pEnd, Decimal(24_500) + bonus)] where p >= first && p <= lastDay {
                add("Everyday Wallet", "Wage, invoices", amt, at(p, 13, 0))
            }
            let rent = CivilDate(year: m.year, month: m.month, day: 3)
            if rent >= first && rent <= lastDay { add("Everyday Wallet", "Rent", -9_500, at(rent, 9, 0), note: "Condo rent") }
            let net = CivilDate(year: m.year, month: m.month, day: 18)
            if net >= first && net <= lastDay { add("Everyday Wallet", "Internet", -Decimal(string: "1699")!, at(net, 9, 30)) }
            let power = CivilDate(year: m.year, month: m.month, day: 22)
            if power >= first && power <= lastDay { add("Everyday Wallet", "Energy, utilities", -money(1800, 3200), at(power, 9, 45)) }
            let stream = CivilDate(year: m.year, month: m.month, day: 7)
            if stream >= first && stream <= lastDay { add("Rewards Card", "TV, Streaming", -549, at(stream, 2, 0)) }
            let save = CivilDate(year: m.year, month: m.month, day: 16)
            if save >= first && save <= lastDay {
                let t = at(save, 20, 0)
                add("Everyday Wallet", "Transfer, withdraw", -8000, t, transfer: true)
                add("Savings Bank", "Transfer, withdraw", 8000, t, transfer: true)
            }
            let card = CivilDate(year: m.year, month: m.month, day: 25)
            if card >= first && card <= lastDay {
                let t = at(card, 21, 0)
                add("Everyday Wallet", "Transfer, withdraw", -6000, t, transfer: true)
                add("Rewards Card", "Transfer, withdraw", 6000, t, transfer: true)
            }
            m = m.adding(months: 1)
        }
        rows.sort { $0.date > $1.date }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        iso.timeZone = TimeZone(identifier: "UTC")
        var out = "account;category;currency;amount;ref_currency_amount;type;payment_type;note;date;transfer;payee;labels\n"
        for r in rows {
            let type = r.amount >= 0 ? "Income" : "Expense"
            let amount = NSDecimalNumber(decimal: r.amount.magnitudeValue).stringValue
            let fields = [r.account, r.category, r.currency, amount, amount, type, "Cash", r.note, iso.string(from: r.date),
                          r.transfer ? "true" : "false", "", r.labels]
            out += fields.map { f in f.contains(";") || f.contains("\"") ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f }
                .joined(separator: ";") + "\n"
        }
        return out
    }
}
