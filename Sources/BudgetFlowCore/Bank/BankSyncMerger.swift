import Foundation

/// Maps bank-provider descriptions to Wallet-style categories. Conservative on purpose: anything unclear stays "Others".
public enum BankCategorizer {
    static let rules: [(keywords: [String], category: String, transfer: Bool)] = [
        (["interest earned", "interest credit", "interest income", "int. credit", "interest"], "Interests, dividends", false),
        (["withholding tax", "wtax", "tax withheld"], "Taxes", false),
        (["payroll", "salary", "sweldo"], "Wage, invoices", false),
        (["own account", "fund transfer", "instapay", "pesonet", "transfer to", "transfer from", "cash in", "cash-in", "top up", "top-up"], "Transfer, withdraw", true),
        (["atm", "withdrawal"], "Transfer, withdraw", true),
        (["grab food", "foodpanda", "jollibee", "mcdonald", "starbucks", "restaurant", "cafe", "coffee"], "Restaurant, fast-food", false),
        (["supermarket", "grocery", "puregold", "sm market", "robinsons supermarket", "landers", "s&r"], "Groceries", false),
        (["grab", "angkas", "joyride", "lrt", "mrt", "beep", "taxi", "uber", "jeep"], "Transportation", false),
        (["meralco", "maynilad", "manila water", "electric", "water bill"], "Energy, utilities", false),
        (["pldt", "globe", "smart", "converge", "dito", "internet", "sky fiber"], "Internet", false),
        (["netflix", "spotify", "youtube", "disney", "apple.com", "google", "subscription"], "Books, audio, subscriptions", false),
        (["shopee", "lazada", "zalora", "amazon"], "Shopping", false),
        (["mercury drug", "watsons", "pharmacy", "drug"], "Drug-store, chemist", false),
        (["service charge", "fee", "charge"], "Charges, Fees", false)
    ]

    public static func categorize(description: String, providerCategory: String?, amount: Double) -> (category: String, isTransfer: Bool) {
        let text = (description + " " + (providerCategory ?? "")).lowercased()
        for rule in rules where rule.keywords.contains(where: { text.contains($0) }) {
            if rule.category == "Interests, dividends" && amount < 0 { continue }
            if rule.category == "Wage, invoices" && amount < 0 { continue }
            return (rule.category, rule.transfer)
        }
        return (amount > 0 ? "Income" : "Others", false)
    }
}

public struct BankMergeSummary: Equatable, Sendable {
    public var accountsCreated = 0
    public var accountsUpdated = 0
    public var inserted = 0
    public var updated = 0
    public var duplicatesSkipped = 0
    public var pendingReplaced = 0
    public var balancesUpdated = 0
    public init() {}
}

public enum BankSyncMerger {
    static func parseDate(_ s: String, clock: DayClock) -> Date? {
        if s.count == 10, let c = CivilDate(iso: s) { return clock.noon(c.dayNumber) }
        return ValueParsers.parseDate(s, timeZone: clock.timeZone)
    }

    /// Applies a sync from the companion server.
    /// - Bank accounts map through `link.accountMap`; unmapped accounts become new ledger accounts.
    /// - Transactions are keyed by provider id; a posted transaction replaces its pending twin.
    /// - A bank transaction that matches an existing CSV/manual record in the same account (same amount,
    ///   ≤ 3 days apart) is not inserted again; the record remembers the bank id instead.
    /// - Reported balances become bank reconciliations, so balances and forecasts start from live numbers.
    public static func merge(_ response: SyncResponse, link: inout BankLink, into snapshot: inout LedgerSnapshot,
                             now: Date = Date()) -> BankMergeSummary {
        var summary = BankMergeSummary()
        let clock = DayClock(timeZone: snapshot.settings.timeZone)

        for acct in response.accounts {
            if let ledgerID = link.accountMap[acct.id], let idx = snapshot.accounts.firstIndex(where: { $0.id == ledgerID }) {
                snapshot.accounts[idx].bankLinkID = link.id
                snapshot.accounts[idx].bankAccountID = acct.id
                summary.accountsUpdated += 1
            } else {
                let name = acct.mask.map { "\(acct.name) ••\($0)" } ?? acct.name
                var id = "acct-bank-" + String(SHA256Digest.hex(string: link.id + "|" + acct.id).prefix(12))
                while snapshot.accounts.contains(where: { $0.id == id }) { id += "-1" }
                snapshot.accounts.append(FinanceAccount(id: id, name: name, kind: acct.accountKind, currency: acct.currency.uppercased(),
                                                        bankLinkID: link.id, bankAccountID: acct.id))
                link.accountMap[acct.id] = id
                summary.accountsCreated += 1
            }
        }

        var indexByID: [String: Int] = [:]
        var indexByExternal: [String: Int] = [:]
        for (i, t) in snapshot.transactions.enumerated() {
            indexByID[t.id] = i
            if let e = t.externalID { indexByExternal[e] = i }
        }
        var claimed = Set<Int>()

        for tx in response.transactions {
            guard let accountID = link.accountMap[tx.accountID],
                  let account = snapshot.accounts.first(where: { $0.id == accountID }),
                  let amount = ValueParsers.parseDecimal(tx.amount), amount != 0,
                  let date = parseDate(tx.date, clock: clock) else { continue }
            let externalKey = "\(link.provider):\(tx.id)"
            let id = "bank-" + String(SHA256Digest.hex(string: link.id + "|" + tx.id).prefix(24))
            let currency = tx.currency.uppercased()
            let refAmount: Decimal = currency == snapshot.settings.referenceCurrency ? amount
                : (amount * Decimal(LedgerMerger.referenceRate(for: account, transactions: snapshot.transactions,
                                                               referenceCurrency: snapshot.settings.referenceCurrency))).rounded(scale: 2)
            let (category, isTransfer) = BankCategorizer.categorize(description: tx.description, providerCategory: tx.category,
                                                                    amount: amount.doubleValue)

            if let i = indexByID[id] ?? indexByExternal[externalKey] {
                var t = snapshot.transactions[i]
                let before = t
                t.isPending = tx.pending
                t.amount = amount
                t.refAmount = refAmount
                t.date = date
                if t.source == .bank { t.note = tx.description }
                if t != before { snapshot.transactions[i] = t; summary.updated += 1 }
                claimed.insert(i)
                continue
            }

            let day = clock.dayNumber(for: date)
            // Posted version of an earlier pending transaction (providers may change the id).
            if !tx.pending, let i = snapshot.transactions.indices.first(where: { i in
                let t = snapshot.transactions[i]
                return !claimed.contains(i) && t.source == .bank && t.isPending && t.accountID == accountID && t.amount == amount
                    && abs(clock.dayNumber(for: t.date) - day) <= 5
            }) {
                snapshot.transactions[i].isPending = false
                snapshot.transactions[i].date = date
                snapshot.transactions[i].externalID = externalKey
                snapshot.transactions[i].note = tx.description
                claimed.insert(i)
                summary.pendingReplaced += 1
                continue
            }
            // Same purchase already recorded by hand / CSV.
            if let i = snapshot.transactions.indices.first(where: { i in
                let t = snapshot.transactions[i]
                return !claimed.contains(i) && t.source != .bank && t.externalID == nil && t.accountID == accountID
                    && t.amount == amount && abs(clock.dayNumber(for: t.date) - day) <= 3
            }) {
                snapshot.transactions[i].externalID = externalKey
                claimed.insert(i)
                summary.duplicatesSkipped += 1
                continue
            }
            let t = LedgerTransaction(id: id, accountID: accountID, date: date, amount: amount, currency: currency, refAmount: refAmount,
                                      category: category, note: tx.description, payee: tx.merchant ?? "", paymentType: "Bank sync",
                                      isTransfer: isTransfer, isPending: tx.pending, source: .bank, importID: link.id,
                                      externalID: externalKey)
            indexByID[id] = snapshot.transactions.count
            snapshot.transactions.append(t)
            claimed.insert(snapshot.transactions.count - 1)
            summary.inserted += 1
        }

        // Live balances become reconciliations.
        for acct in response.accounts {
            guard let ledgerID = link.accountMap[acct.id], let idx = snapshot.accounts.firstIndex(where: { $0.id == ledgerID }),
                  let balanceString = acct.balance, let balance = ValueParsers.parseDecimal(balanceString) else { continue }
            let asOf = acct.balanceAsOf.flatMap { parseDate($0, clock: clock) } ?? parseDate(response.syncedAt, clock: clock) ?? now
            snapshot.accounts[idx].reconciliation = Reconciliation(balance: balance, asOf: asOf, source: .bank)
            summary.balancesUpdated += 1
        }

        snapshot.transactions = TransferPairing.pair(snapshot.transactions)
        snapshot.transactions.sort { a, b in a.date == b.date ? a.id < b.id : a.date > b.date }
        link.lastSyncAt = now
        link.status = response.status
        link.lastError = nil
        if let name = response.institutionName, !name.isEmpty { link.institutionName = name }
        if let i = snapshot.bankLinks.firstIndex(where: { $0.id == link.id }) { snapshot.bankLinks[i] = link } else { snapshot.bankLinks.append(link) }
        return summary
    }
}
