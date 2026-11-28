import Foundation

public enum CSVImportError: Error, Equatable, LocalizedError, Sendable {
    case parse(CSVParseError)
    case missingDateColumn
    case missingAmountColumn
    case noValidRows(skipped: Int, firstReason: String?)

    public var errorDescription: String? {
        switch self {
        case .parse(let e): return e.errorDescription
        case .missingDateColumn: return "No date column was detected. BudgetFlow reads Wallet/BudgetBakers exports and CSVs with a date column."
        case .missingAmountColumn: return "No amount column was detected."
        case .noValidRows(let skipped, let reason):
            if let reason { return "No valid transaction rows were found (\(skipped) skipped: \(reason))." }
            return "No valid transaction rows were found."
        }
    }
}

public enum FXRepairPolicy: String, Codable, Sendable {
    /// Keep Wallet's reference amounts as exported (matches Wallet's own statistics).
    case keep
    /// Replace outlier reference amounts with amount × median rate of that currency.
    case useMedianRate
}

public struct WalletImportOptions: Sendable {
    public var timeZone: TimeZone
    /// Reference currency; inferred from the file when nil.
    public var referenceCurrency: String?
    public var defaultCurrency: String
    public var fxRepair: FXRepairPolicy
    public var slashDateOrder: SlashDateOrder?

    public init(timeZone: TimeZone = .current, referenceCurrency: String? = nil, defaultCurrency: String = "PHP",
                fxRepair: FXRepairPolicy = .keep, slashDateOrder: SlashDateOrder? = nil) {
        self.timeZone = timeZone
        self.referenceCurrency = referenceCurrency
        self.defaultCurrency = defaultCurrency
        self.fxRepair = fxRepair
        self.slashDateOrder = slashDateOrder
    }
}

/// One parsed CSV row, before it is merged into the ledger.
public struct ImportedRecord: Hashable, Sendable {
    public var line: Int
    public var accountName: String
    public var category: String
    public var currency: String
    /// Signed amount in `currency`.
    public var amount: Decimal
    /// Signed amount in the reference currency.
    public var refAmount: Decimal
    public var paymentType: String
    public var note: String
    public var payee: String
    public var labels: [String]
    public var date: Date
    public var isTransfer: Bool
    public var isAdjustment: Bool
    public var fxWarning: Bool
    /// Stable identity used for de-duplication across re-imports (see `WalletCSVImporter.identity`).
    public var identity: String

    public var isIncome: Bool { amount > 0 }
}

public struct SkippedRow: Hashable, Sendable {
    public var line: Int
    public var reason: String
}

public struct WalletImportResult: Sendable {
    public var records: [ImportedRecord]
    public var skipped: [SkippedRow]
    public var warnings: [String]
    public var columns: [String: String]
    public var delimiter: Character
    public var encoding: String
    public var referenceCurrency: String
    public var formatName: String
    public var rowCount: Int

    public var firstDate: Date? { records.map(\.date).min() }
    public var lastDate: Date? { records.map(\.date).max() }
}

/// Reads Wallet by BudgetBakers exports (web: `;`-separated `account;category;currency;amount;
/// ref_currency_amount;type;payment_type;note;date;transfer;payee;labels`; mobile: comma-separated
/// with extra columns) and generic bank CSVs with recognizable headers.
public enum WalletCSVImporter {
    enum Field: String, CaseIterable {
        case date, time, amount, refAmount, currency, type, account, category, customCategory
        case paymentType, note, transfer, payee, labels, debit, credit
    }

    static let aliases: [Field: [String]] = [
        .date: ["date", "recorddate", "transactiondate", "datetime", "bookingdate", "posteddate", "postingdate",
                "valuedate", "dateandtime", "timestamp", "madeon"],
        .time: ["time", "transactiontime", "postingtime"],
        .amount: ["amount", "transactionamount", "value", "sum", "amountphp"],
        .refAmount: ["refcurrencyamount", "referenceamount", "amountinbasecurrency", "baseamount", "refamount"],
        .currency: ["currency", "currencycode", "ccy", "curr"],
        .type: ["type", "recordtype", "transactiontype", "kind", "incomeexpense", "direction"],
        .account: ["account", "accountname", "wallet", "accounttitle"],
        .category: ["category", "categoryname", "subcategory"],
        .customCategory: ["customcategory"],
        .paymentType: ["paymenttype", "paymentmethod", "payment"],
        .note: ["note", "notes", "memo", "description", "comment", "details", "narrative", "particulars"],
        .transfer: ["transfer", "istransfer"],
        .payee: ["payee", "merchant", "counterparty", "payer", "beneficiary"],
        .labels: ["labels", "tags", "label"],
        .debit: ["debit", "withdrawal", "withdrawals", "moneyout", "paidout"],
        .credit: ["credit", "deposit", "deposits", "moneyin", "paidin"]
    ]

    static func normalizeHeader(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func mapColumns(_ header: [String]) -> [Field: Int] {
        var map: [Field: Int] = [:]
        let normalized = header.map(normalizeHeader)
        for field in Field.allCases {
            guard let names = aliases[field] else { continue }
            for name in names {
                if let i = normalized.firstIndex(of: name), !map.values.contains(i) {
                    map[field] = i
                    break
                }
            }
        }
        return map
    }

    public static func importFile(data: Data, options: WalletImportOptions = WalletImportOptions()) throws -> WalletImportResult {
        let table: CSVTable
        do { table = try CSVParser.parse(data: data) } catch let e as CSVParseError { throw CSVImportError.parse(e) }
        return try importTable(table, options: options)
    }

    public static func importText(_ text: String, options: WalletImportOptions = WalletImportOptions()) throws -> WalletImportResult {
        let table: CSVTable
        do { table = try CSVParser.parse(text: text) } catch let e as CSVParseError { throw CSVImportError.parse(e) }
        return try importTable(table, options: options)
    }

    public static func importTable(_ table: CSVTable, options: WalletImportOptions) throws -> WalletImportResult {
        let cols = mapColumns(table.header)
        guard let dateCol = cols[.date] else { throw CSVImportError.missingDateColumn }
        let hasAmount = cols[.amount] != nil || (cols[.debit] != nil || cols[.credit] != nil)
        guard hasAmount else { throw CSVImportError.missingAmountColumn }

        let isWallet = cols[.refAmount] != nil && cols[.account] != nil && cols[.category] != nil && cols[.type] != nil
        let formatName = isWallet ? "Wallet by BudgetBakers" : "Generic CSV"

        func value(_ row: [String], _ field: Field) -> String {
            guard let i = cols[field], i < row.count else { return "" }
            return row[i]
        }

        // Day/month order for slash dates: decide once for the whole file.
        var slashOrder = options.slashDateOrder ?? .monthFirst
        if options.slashDateOrder == nil {
            var dayFirstEvidence = false, monthFirstEvidence = false
            for row in table.rows.prefix(5000) {
                if let (a, b) = ValueParsers.leadingPair(value(row, .date)) {
                    if a > 12 { dayFirstEvidence = true }
                    if b > 12 { monthFirstEvidence = true }
                }
            }
            if dayFirstEvidence && !monthFirstEvidence { slashOrder = .dayFirst }
        }

        // Pass 1: parse rows.
        struct Raw {
            var line: Int, account: String, category: String, currency: String
            var amount: Decimal, ref: Decimal?, paymentType: String, note: String, payee: String
            var labels: [String], date: Date, isTransfer: Bool, isAdjustment: Bool
        }
        var raws: [Raw] = []
        var skipped: [SkippedRow] = []
        raws.reserveCapacity(table.rows.count)

        for (rowIndex, row) in table.rows.enumerated() {
            let line = rowIndex < table.lineNumbers.count ? table.lineNumbers[rowIndex] : rowIndex + 2
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }

            var dateString = value(row, .date)
            let timeString = value(row, .time)
            if !timeString.isEmpty && !dateString.contains(":") { dateString += " " + timeString }
            guard !dateString.trimmingCharacters(in: .whitespaces).isEmpty else {
                skipped.append(SkippedRow(line: line, reason: "missing date")); continue
            }
            guard let date = ValueParsers.parseDate(dateString, timeZone: options.timeZone, slashOrder: slashOrder) else {
                skipped.append(SkippedRow(line: line, reason: "unreadable date “\(dateString)”")); continue
            }

            // Amount: either one signed/unsigned amount column, or debit/credit columns.
            var magnitude: Decimal
            var signFromAmount: Int = 0
            let amountString = value(row, .amount)
            if cols[.amount] != nil, !amountString.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let a = ValueParsers.parseDecimal(amountString) else {
                    skipped.append(SkippedRow(line: line, reason: "unreadable amount “\(amountString)”")); continue
                }
                magnitude = a.magnitudeValue
                signFromAmount = a < 0 ? -1 : (a > 0 ? 1 : 0)
            } else {
                let debit = ValueParsers.parseDecimal(value(row, .debit))?.magnitudeValue ?? 0
                let credit = ValueParsers.parseDecimal(value(row, .credit))?.magnitudeValue ?? 0
                if debit == 0 && credit == 0 {
                    skipped.append(SkippedRow(line: line, reason: "missing amount")); continue
                }
                magnitude = credit - debit
                signFromAmount = magnitude < 0 ? -1 : 1
                magnitude = magnitude.magnitudeValue
            }

            // Direction: explicit type wins; otherwise the amount's sign.
            let typeString = value(row, .type).lowercased().trimmingCharacters(in: .whitespaces)
            var sign: Int
            switch typeString {
            case "income", "revenue", "credit", "cr", "in", "deposit", "inflow", "+":
                sign = 1
            case "expense", "expenses", "expenditure", "debit", "dr", "out", "withdrawal", "outflow", "-":
                sign = -1
            default:
                sign = signFromAmount == 0 ? -1 : signFromAmount
            }

            var ref: Decimal? = nil
            let refString = value(row, .refAmount)
            if !refString.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let r = ValueParsers.parseDecimal(refString) else {
                    skipped.append(SkippedRow(line: line, reason: "unreadable ref_currency_amount “\(refString)”")); continue
                }
                ref = r.magnitudeValue * Decimal(sign)
            }

            let currency = value(row, .currency).trimmingCharacters(in: .whitespaces).uppercased()
            var category = value(row, .category).trimmingCharacters(in: .whitespacesAndNewlines)
            let custom = value(row, .customCategory).trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty { category = custom }
            let note = value(row, .note)
            let account = value(row, .account).trimmingCharacters(in: .whitespacesAndNewlines)
            let transfer = ValueParsers.parseBool(value(row, .transfer)) ?? false
            let isAdjustment = note.lowercased().contains("balance adjustment") || category.lowercased().contains("balance adjustment")

            raws.append(Raw(line: line,
                            account: account.isEmpty ? "Imported account" : account,
                            category: category.isEmpty ? "Others" : category,
                            currency: currency.isEmpty ? (options.referenceCurrency ?? options.defaultCurrency) : currency,
                            amount: magnitude * Decimal(sign),
                            ref: ref,
                            paymentType: value(row, .paymentType).trimmingCharacters(in: .whitespaces),
                            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                            payee: value(row, .payee).trimmingCharacters(in: .whitespacesAndNewlines),
                            labels: splitLabels(value(row, .labels)),
                            date: date,
                            isTransfer: transfer || CategoryTaxonomy.parent(of: category, isIncome: sign > 0) == CategoryTaxonomy.transferGroup && cols[.transfer] == nil,
                            isAdjustment: isAdjustment))
        }

        guard !raws.isEmpty else {
            throw CSVImportError.noValidRows(skipped: skipped.count, firstReason: skipped.first.map { "line \($0.line): \($0.reason)" })
        }

        // Reference currency: the currency whose amount always equals its ref amount.
        let referenceCurrency = options.referenceCurrency ?? inferReferenceCurrency(raws.map { ($0.currency, $0.amount, $0.ref) }) ?? options.defaultCurrency

        // FX sanity check: implied rate ref/amount per currency vs its median.
        var ratesByCurrency: [String: [Double]] = [:]
        for r in raws where r.currency != referenceCurrency {
            guard let ref = r.ref, r.amount != 0 else { continue }
            let rate = (ref / r.amount).doubleValue
            if rate > 0 { ratesByCurrency[r.currency, default: []].append(rate) }
        }
        let medianRate = ratesByCurrency.mapValues { Stats.median($0) }

        var warnings: [String] = []
        var records: [ImportedRecord] = []
        records.reserveCapacity(raws.count)
        var occurrence: [String: Int] = [:]
        var fxOutliers = 0
        var missingRef = 0

        for r in raws {
            var refAmount: Decimal
            var fxWarning = false
            if let ref = r.ref {
                refAmount = ref
                if r.currency != referenceCurrency, r.amount != 0, let m = medianRate[r.currency], m > 0 {
                    let rate = (ref / r.amount).doubleValue
                    if rate <= 0 || rate / m > 3 || m / rate > 3 {
                        fxWarning = true
                        fxOutliers += 1
                        if options.fxRepair == .useMedianRate {
                            refAmount = (r.amount * Decimal(m)).rounded(scale: 2)
                        }
                    }
                }
            } else if r.currency == referenceCurrency {
                refAmount = r.amount
            } else {
                refAmount = r.amount
                missingRef += 1
            }

            let base = identityBase(account: r.account, date: r.date, amount: r.amount, currency: r.currency)
            let n = occurrence[base, default: 0]
            occurrence[base] = n + 1
            records.append(ImportedRecord(line: r.line, accountName: r.account, category: r.category, currency: r.currency,
                                          amount: r.amount, refAmount: refAmount, paymentType: r.paymentType, note: r.note,
                                          payee: r.payee, labels: r.labels, date: r.date, isTransfer: r.isTransfer,
                                          isAdjustment: r.isAdjustment, fxWarning: fxWarning,
                                          identity: "\(base)#\(n)"))
        }

        if fxOutliers > 0 {
            let action = options.fxRepair == .useMedianRate ? "converted with the typical rate" : "kept as exported"
            warnings.append("\(fxOutliers) record(s) have an exchange rate far from that currency's typical rate (\(action)).")
        }
        if missingRef > 0 {
            warnings.append("\(missingRef) foreign-currency record(s) had no reference amount and were counted 1:1 in \(referenceCurrency).")
        }
        if !skipped.isEmpty {
            warnings.append("\(skipped.count) row(s) skipped.")
        }
        let columns = Dictionary(uniqueKeysWithValues: cols.map { ($0.key.rawValue, table.header[$0.value]) })
        _ = dateCol
        return WalletImportResult(records: records, skipped: skipped, warnings: warnings, columns: columns,
                                  delimiter: table.delimiter, encoding: table.encodingName,
                                  referenceCurrency: referenceCurrency, formatName: formatName, rowCount: table.rows.count)
    }

    static func splitLabels(_ raw: String) -> [String] {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return [] }
        let parts: [Substring] = s.contains("|") ? s.split(separator: "|") : s.split(separator: ",")
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func inferReferenceCurrency(_ rows: [(String, Decimal, Decimal?)]) -> String? {
        var total: [String: Int] = [:]
        var equal: [String: Int] = [:]
        for (cur, amount, ref) in rows {
            total[cur, default: 0] += 1
            if let ref, ref == amount { equal[cur, default: 0] += 1 }
        }
        let candidates = total.filter { cur, n in (equal[cur] ?? 0) == n }
        return candidates.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
            ?? total.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
    }

    /// Identity = account + instant (ms) + signed amount + currency. Category, note, payee and labels are
    /// deliberately excluded so editing them in Wallet updates the record on re-import instead of duplicating it.
    static func identityBase(account: String, date: Date, amount: Decimal, currency: String) -> String {
        let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let amountString = NSDecimalNumber(decimal: amount.rounded(scale: 4)).stringValue
        let key = "\(account.lowercased())|\(ms)|\(amountString)|\(currency.uppercased())"
        return "w-" + String(SHA256Digest.hex(string: key).prefix(24))
    }
}
