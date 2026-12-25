import Foundation

// MARK: - Accounts

public enum AccountKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case cash
    case bank
    case eWallet
    case savings
    case creditCard
    case loan
    case investment
    case crypto
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cash: return "Cash"
        case .bank: return "Bank account"
        case .eWallet: return "E-wallet"
        case .savings: return "Savings"
        case .creditCard: return "Credit card / BNPL"
        case .loan: return "Loan"
        case .investment: return "Investment"
        case .crypto: return "Crypto"
        case .other: return "Other"
        }
    }

    /// SF Symbol name used by the app.
    public var symbolName: String {
        switch self {
        case .cash: return "banknote"
        case .bank: return "building.columns"
        case .eWallet: return "iphone.gen3"
        case .savings: return "leaf"
        case .creditCard: return "creditcard"
        case .loan: return "doc.text"
        case .investment: return "chart.line.uptrend.xyaxis"
        case .crypto: return "bitcoinsign.circle"
        case .other: return "wallet.pass"
        }
    }

    public var isLiability: Bool { self == .creditCard || self == .loan }
    public var isInvestment: Bool { self == .investment || self == .crypto }
    public var isLiquid: Bool { self == .cash || self == .bank || self == .eWallet || self == .savings }

    /// Best-effort default from an account's name. Users can change it in Accounts.
    public static func infer(fromName name: String) -> AccountKind {
        let n = name.lowercased()
        func has(_ tokens: [String]) -> Bool { tokens.contains { n.contains($0) } }
        if has(["paylater", "pay later", "billease", "atome", "home credit", "credit card", "maya black",
                "maya credit", "visa", "mastercard", "amex", "jcb", "credit line", "card"]) || n.hasSuffix(" cc") {
            return .creditCard
        }
        if has(["loan", "mortgage", "lending"]) { return .loan }
        if has(["binance", "coins.ph", "crypto", "bitcoin", "pdax", "bybit", "okx", "kucoin"]) { return .crypto }
        if has(["stock", "invest", "uitf", "mp2", "broker", "col financial", "gstocks"]) { return .investment }
        if has(["saving", "time deposit"]) { return .savings }
        // Brand e-wallets first: "GCash" contains "cash".
        if has(["gcash", "maya", "shopeepay", "grabpay", "paypal", "shopback"]) { return .eWallet }
        if has(["cash", "petty"]) { return .cash }
        if has(["bank", "bpi", "bdo", "metrobank", "unionbank", "landbank", "pnb", "rcbc",
                "chinabank", "eastwest", "seabank", "maribank", "gotyme", "tonik", "cimb", "ofbank"]) {
            return .bank
        }
        if has(["e-wallet", "ewallet", "wallet"]) { return .eWallet }
        return .other
    }
}

public enum ReconciliationSource: String, Codable, Sendable {
    case manual
    case bank
}

/// A known balance at a point in time. Everything else is derived from records around it.
public struct Reconciliation: Codable, Hashable, Sendable {
    public var balance: Decimal
    public var asOf: Date
    public var source: ReconciliationSource

    public init(balance: Decimal, asOf: Date, source: ReconciliationSource) {
        self.balance = balance
        self.asOf = asOf
        self.source = source
    }
}

/// One interest-rate regime. Rates can change on any day (promos, boosts, rate cuts).
public struct InterestRatePeriod: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var start: CivilDate
    /// Gross annual rate in percent, e.g. 3.5 for 3.5% p.a.
    public var annualRatePercent: Double
    /// Optional balance cap for `annualRatePercent`; the part above uses `rateAboveCapPercent`.
    public var capAmount: Double?
    public var rateAboveCapPercent: Double?

    public init(id: String = UUID().uuidString, start: CivilDate, annualRatePercent: Double,
                capAmount: Double? = nil, rateAboveCapPercent: Double? = nil) {
        self.id = id
        self.start = start
        self.annualRatePercent = annualRatePercent
        self.capAmount = capAmount
        self.rateAboveCapPercent = rateAboveCapPercent
    }
}

public enum InterestCrediting: String, Codable, CaseIterable, Sendable {
    case daily
    case monthly
}

public struct InterestConfig: Codable, Hashable, Sendable {
    public var periods: [InterestRatePeriod]
    public var crediting: InterestCrediting
    /// Final withholding tax on interest, in percent (20% in the Philippines).
    public var withholdingTaxPercent: Double
    /// Day-count basis (365 for PH deposits, 360 for some products).
    public var dayCountBasis: Double

    public init(periods: [InterestRatePeriod], crediting: InterestCrediting = .daily,
                withholdingTaxPercent: Double = 20, dayCountBasis: Double = 365) {
        self.periods = periods.sorted { $0.start < $1.start }
        self.crediting = crediting
        self.withholdingTaxPercent = withholdingTaxPercent
        self.dayCountBasis = dayCountBasis
    }

    /// The regime in force on `day` (latest period whose start is on or before `day`).
    public func period(on day: CivilDate) -> InterestRatePeriod? {
        var current: InterestRatePeriod?
        for p in periods.sorted(by: { $0.start < $1.start }) where p.start <= day {
            current = p
        }
        return current
    }

    /// Gross interest for one day on `balance` (negative balances earn nothing).
    public func grossDailyInterest(balance: Double, on day: CivilDate) -> Double {
        guard balance > 0, let p = period(on: day), dayCountBasis > 0 else { return 0 }
        if let cap = p.capAmount, cap >= 0, balance > cap {
            let above = p.rateAboveCapPercent ?? p.annualRatePercent
            return (cap * p.annualRatePercent + (balance - cap) * above) / 100 / dayCountBasis
        }
        return balance * p.annualRatePercent / 100 / dayCountBasis
    }

    public func netDailyInterest(balance: Double, on day: CivilDate) -> Double {
        grossDailyInterest(balance: balance, on: day) * (1 - withholdingTaxPercent / 100)
    }
}

public struct FinanceAccount: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: AccountKind
    public var currency: String
    /// Balance before the first recorded transaction (native currency). Wallet CSV exports do not
    /// include initial balances, so this stays 0 until the user reconciles or a bank sync reports one.
    public var openingBalance: Decimal
    public var reconciliation: Reconciliation?
    public var interest: InterestConfig?
    public var bankLinkID: String?
    public var bankAccountID: String?
    public var creditLimit: Decimal?
    public var isArchived: Bool
    public var colorHex: String?
    /// Reference-currency units per unit of this account's currency, as Wallet converts it (latest synced record).
    public var referenceRateOverride: Double?

    public init(id: String, name: String, kind: AccountKind, currency: String,
                openingBalance: Decimal = 0, reconciliation: Reconciliation? = nil,
                interest: InterestConfig? = nil, bankLinkID: String? = nil, bankAccountID: String? = nil,
                creditLimit: Decimal? = nil, isArchived: Bool = false, colorHex: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.currency = currency
        self.openingBalance = openingBalance
        self.reconciliation = reconciliation
        self.interest = interest
        self.bankLinkID = bankLinkID
        self.bankAccountID = bankAccountID
        self.creditLimit = creditLimit
        self.isArchived = isArchived
        self.colorHex = colorHex
    }

    public static func makeID(name: String) -> String {
        let slug = name.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
        let compact = String(slug).split(separator: "-").joined(separator: "-")
        let hash = String(SHA256Digest.hex(string: name.lowercased()).prefix(8))
        return "acct-\(compact.isEmpty ? "account" : compact)-\(hash)"
    }
}

// MARK: - Transactions

public enum TransactionSource: String, Codable, Sendable {
    case walletCSV
    case genericCSV
    case bank
    case manual
}

public enum CashFlowClass: String, Codable, Sendable {
    case income
    case expense
    /// Transfer whose opposite leg is in another tracked account.
    case internalTransfer
    /// One-sided transfer to/from money not tracked in BudgetFlow.
    case externalTransfer
    /// Balance correction; affects balances only.
    case adjustment
}

public struct LedgerTransaction: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var accountID: String
    public var date: Date
    /// Signed amount in the record's own currency (+ inflow, − outflow).
    public var amount: Decimal
    public var currency: String
    /// Signed amount in the reference (analysis) currency.
    public var refAmount: Decimal
    public var category: String
    public var note: String
    public var payee: String
    public var paymentType: String
    public var labels: [String]
    public var isTransfer: Bool
    public var transferPairID: String?
    public var isAdjustment: Bool
    public var isPending: Bool
    public var source: TransactionSource
    public var importID: String?
    public var externalID: String?
    /// The exchange rate implied by amount/refAmount is far from this currency's typical rate.
    public var fxWarning: Bool

    public init(id: String, accountID: String, date: Date, amount: Decimal, currency: String,
                refAmount: Decimal, category: String, note: String = "", payee: String = "",
                paymentType: String = "", labels: [String] = [], isTransfer: Bool = false,
                transferPairID: String? = nil, isAdjustment: Bool = false, isPending: Bool = false,
                source: TransactionSource, importID: String? = nil, externalID: String? = nil,
                fxWarning: Bool = false) {
        self.id = id
        self.accountID = accountID
        self.date = date
        self.amount = amount
        self.currency = currency
        self.refAmount = refAmount
        self.category = category
        self.note = note
        self.payee = payee
        self.paymentType = paymentType
        self.labels = labels
        self.isTransfer = isTransfer
        self.transferPairID = transferPairID
        self.isAdjustment = isAdjustment
        self.isPending = isPending
        self.source = source
        self.importID = importID
        self.externalID = externalID
        self.fxWarning = fxWarning
    }

    public var flowClass: CashFlowClass {
        if isAdjustment { return .adjustment }
        if isTransfer { return transferPairID == nil ? .externalTransfer : .internalTransfer }
        return refAmount >= 0 ? .income : .expense
    }

    public var refValue: Double { refAmount.doubleValue }
    public var nativeValue: Double { amount.doubleValue }

    /// Group used for analytics (e.g. "Food & Drinks" for "Restaurant, fast-food").
    public var parentCategory: String {
        CategoryTaxonomy.parent(of: category, isIncome: refAmount > 0)
    }

    /// Text used by search.
    public var searchText: String {
        [category, parentCategory, note, payee, paymentType, labels.joined(separator: " ")]
            .joined(separator: " ").lowercased()
    }
}

// MARK: - Imports

public struct ImportReceipt: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var originalFileName: String
    public var storedFileName: String
    public var sha256: String
    public var byteCount: Int
    public var importedAt: Date
    public var formatName: String
    public var delimiter: String
    public var rowCount: Int
    public var inserted: Int
    public var updated: Int
    public var removed: Int
    public var unchanged: Int
    public var skipped: Int
    public var warnings: [String]
    public var firstRecord: Date?
    public var lastRecord: Date?

    public init(id: String, originalFileName: String, storedFileName: String, sha256: String, byteCount: Int,
                importedAt: Date, formatName: String, delimiter: String, rowCount: Int, inserted: Int,
                updated: Int, removed: Int, unchanged: Int, skipped: Int, warnings: [String],
                firstRecord: Date?, lastRecord: Date?) {
        self.id = id
        self.originalFileName = originalFileName
        self.storedFileName = storedFileName
        self.sha256 = sha256
        self.byteCount = byteCount
        self.importedAt = importedAt
        self.formatName = formatName
        self.delimiter = delimiter
        self.rowCount = rowCount
        self.inserted = inserted
        self.updated = updated
        self.removed = removed
        self.unchanged = unchanged
        self.skipped = skipped
        self.warnings = warnings
        self.firstRecord = firstRecord
        self.lastRecord = lastRecord
    }
}

// MARK: - Settings & snapshot

public enum ForecastScope: Codable, Hashable, Sendable {
    /// Every account.
    case netWorth
    /// Everything except investments and crypto (default).
    case everyday
    /// Cash, bank, e-wallet and savings only.
    case liquid
    case custom([String])

    public var title: String {
        switch self {
        case .netWorth: return "Net worth"
        case .everyday: return "Everyday money"
        case .liquid: return "Liquid cash"
        case .custom: return "Selected accounts"
        }
    }

    public func includes(_ account: FinanceAccount) -> Bool {
        if account.isArchived { return false }
        switch self {
        case .netWorth: return true
        case .everyday: return !account.kind.isInvestment
        case .liquid: return account.kind.isLiquid
        case .custom(let ids): return ids.contains(account.id)
        }
    }
}

public struct LedgerSettings: Codable, Hashable, Sendable {
    public var referenceCurrency: String
    /// IANA identifier; nil means the device time zone.
    public var timeZoneID: String?
    public var forecastScope: ForecastScope
    public var forecastHorizonDays: Int
    public var lookbackDays: Int
    public var serverURL: String?
    /// Account whose balance is the live market value of `cryptoHoldings` (e.g. "Binance").
    public var cryptoAccountID: String?
    public var cryptoHoldings: [CryptoHolding]?
    /// Reference-currency value of 1 USDT at the last crypto sync; prices stablecoins for the emergency fund.
    public var cryptoUSDTRate: Double?
    /// Binance's own total (reference currency) at the last crypto sync.
    public var cryptoValueTotal: Double?
    /// Coins in the crypto account counted as liquid money (emergency fund). nil = the default stablecoins.
    public var liquidCryptoAssets: [String]?
    public var cryptoValuedAt: Date?
    /// Wallet category name → spending nature ("must", "need", "want").
    public var categoryNature: [String: String]?
    /// Wallet label name → hex color.
    public var labelColors: [String: String]?
    /// Scopes the Wallet token holds (e.g. "records.create"); decides whether writes go back to Wallet.
    public var walletScopes: [String]?
    /// Wallet category name → id, for writing records back.
    public var walletCategoryIDs: [String: String]?
    /// Wallet label name → id.
    public var walletLabelIDs: [String: String]?
    /// Deletes made in BudgetFlow that Wallet hasn't confirmed yet (offline, timeouts). Retried on every sync,
    /// and the items stay hidden meanwhile so a sync doesn't bring them back.
    public var pendingWalletDeletes: [PendingWalletDelete]?
    /// Wallet goals the user hid (Wallet's API can't delete goals).
    public var hiddenWalletGoals: [String]?
    /// Custom dashboard elements the user built.
    public var dashboardElements: [DashboardElement]?
    /// Order of elements shown on Home (built-in and custom ids). nil = default layout.
    public var dashboardLayout: [String]?
    /// Optional Home sections the user turned on ("accounts", "review", "month", "forecast", "budgets"). nil = default (minimal).
    public var homeSections: [String]?
    /// Pay-split style for the PHP / stablecoin advice: "careful", "balanced" (default) or "aggressive".
    public var currencyRiskStyle: String?
    /// Central-bank policy rates in percent a year, typed in by the user (no free live source), and when.
    public var policyRatePH: Double?
    public var policyRateUS: Double?
    public var policyRatesDate: Date?

    public init(referenceCurrency: String = "PHP", timeZoneID: String? = nil, forecastScope: ForecastScope = .netWorth,
                forecastHorizonDays: Int = 90, lookbackDays: Int = 365, serverURL: String? = nil) {
        self.referenceCurrency = referenceCurrency
        self.timeZoneID = timeZoneID
        self.forecastScope = forecastScope
        self.forecastHorizonDays = forecastHorizonDays
        self.lookbackDays = lookbackDays
        self.serverURL = serverURL
    }

    public var timeZone: TimeZone {
        if let id = timeZoneID, let tz = TimeZone(identifier: id) { return tz }
        return .current
    }
}

public struct LedgerSnapshot: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var accounts: [FinanceAccount]
    public var transactions: [LedgerTransaction]
    public var imports: [ImportReceipt]
    public var budgets: [Budget]
    public var goals: [SavingsGoal]
    public var plannedPayments: [PlannedPayment]
    public var bankLinks: [BankLink]
    public var settings: LedgerSettings
    // Optional so ledgers saved by older versions still load.
    public var debts: [Debt]?
    public var shoppingLists: [ShoppingList]?
    public var recordRules: [RecordRule]?

    public init(accounts: [FinanceAccount] = [], transactions: [LedgerTransaction] = [],
                imports: [ImportReceipt] = [], budgets: [Budget] = [], goals: [SavingsGoal] = [],
                plannedPayments: [PlannedPayment] = [], bankLinks: [BankLink] = [],
                settings: LedgerSettings = LedgerSettings()) {
        self.schemaVersion = LedgerSnapshot.currentSchemaVersion
        self.accounts = accounts
        self.transactions = transactions
        self.imports = imports
        self.budgets = budgets
        self.goals = goals
        self.plannedPayments = plannedPayments
        self.bankLinks = bankLinks
        self.settings = settings
    }

    public func account(id: String) -> FinanceAccount? { accounts.first { $0.id == id } }

    public func accountIndex(named name: String) -> Int? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        return accounts.firstIndex { $0.name.lowercased() == key }
    }
}


public struct PendingWalletDelete: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Wallet document type: records, accounts, budgets, standing-orders, labels.
    public var documentType: String
    public var ids: [String]
    /// For labels: records to strip the label from before deleting it.
    public var labelRecordIDs: [String]?
    public var createdAt: Date
    public var attempts: Int

    public init(id: String = UUID().uuidString, documentType: String, ids: [String], labelRecordIDs: [String]? = nil,
                createdAt: Date = Date(), attempts: Int = 0) {
        self.id = id
        self.documentType = documentType
        self.ids = ids
        self.labelRecordIDs = labelRecordIDs
        self.createdAt = createdAt
        self.attempts = attempts
    }
}

extension LedgerSettings {
    /// Wallet ids of a type that are waiting to be deleted.
    public func pendingDeleteIDs(_ documentType: String) -> Set<String> {
        Set((pendingWalletDeletes ?? []).filter { $0.documentType == documentType }.flatMap(\.ids))
    }
}
