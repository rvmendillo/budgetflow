import Foundation

public struct MergeSummary: Equatable, Sendable {
    public var inserted = 0
    public var updated = 0
    public var unchanged = 0
    /// Records from earlier Wallet imports that are no longer in the export (deleted or edited in Wallet).
    public var removed = 0
    public var newAccounts: [String] = []
    public init() {}
}

public enum LedgerMerger {
    /// Merges a Wallet/CSV import into the ledger.
    ///
    /// Re-importing the same export is idempotent. Re-importing a newer export adds new records,
    /// applies edits to category/note/payee/labels, and — when `syncDeletions` is on — removes earlier
    /// imported records inside the new file's date range (for the same accounts) that Wallet no longer
    /// exports, so edits of amount/date do not leave stale duplicates behind.
    public static func mergeImport(_ result: WalletImportResult, into snapshot: inout LedgerSnapshot,
                                   importID: String, source: TransactionSource = .walletCSV,
                                   syncDeletions: Bool = true) -> MergeSummary {
        var summary = MergeSummary()
        if snapshot.transactions.isEmpty && snapshot.imports.isEmpty {
            snapshot.settings.referenceCurrency = result.referenceCurrency
        }

        // Accounts.
        var currencyVotes: [String: [String: Int]] = [:]
        for r in result.records { currencyVotes[r.accountName, default: [:]][r.currency, default: 0] += 1 }
        var accountIDByName: [String: String] = [:]
        for name in Set(result.records.map(\.accountName)).sorted() {
            if let idx = snapshot.accountIndex(named: name) {
                accountIDByName[name] = snapshot.accounts[idx].id
            } else {
                let votes = currencyVotes[name] ?? [:]
                let currency = votes.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key ?? result.referenceCurrency
                var id = FinanceAccount.makeID(name: name)
                while snapshot.accounts.contains(where: { $0.id == id }) { id += "-1" }
                snapshot.accounts.append(FinanceAccount(id: id, name: name, kind: AccountKind.infer(fromName: name), currency: currency))
                accountIDByName[name] = id
                summary.newAccounts.append(name)
            }
        }

        var indexByID: [String: Int] = [:]
        for (i, t) in snapshot.transactions.enumerated() { indexByID[t.id] = i }
        var seenIDs = Set<String>()

        for r in result.records {
            guard let accountID = accountIDByName[r.accountName] else { continue }
            let id = r.identity
            seenIDs.insert(id)
            if let i = indexByID[id] {
                var t = snapshot.transactions[i]
                let before = t
                t.category = r.category
                t.note = r.note
                t.payee = r.payee
                t.paymentType = r.paymentType
                t.labels = r.labels
                t.isTransfer = r.isTransfer
                t.isAdjustment = r.isAdjustment
                t.refAmount = r.refAmount
                t.fxWarning = r.fxWarning
                if t != before {
                    snapshot.transactions[i] = t
                    summary.updated += 1
                } else {
                    summary.unchanged += 1
                }
            } else {
                let t = LedgerTransaction(id: id, accountID: accountID, date: r.date, amount: r.amount, currency: r.currency,
                                          refAmount: r.refAmount, category: r.category, note: r.note, payee: r.payee,
                                          paymentType: r.paymentType, labels: r.labels, isTransfer: r.isTransfer,
                                          isAdjustment: r.isAdjustment, source: source, importID: importID,
                                          fxWarning: r.fxWarning)
                indexByID[id] = snapshot.transactions.count
                snapshot.transactions.append(t)
                summary.inserted += 1
            }
        }

        if syncDeletions, let first = result.firstDate, let last = result.lastDate {
            let accounts = Set(accountIDByName.values)
            let before = snapshot.transactions.count
            snapshot.transactions.removeAll { t in
                t.source == source && accounts.contains(t.accountID) && t.date >= first && t.date <= last && !seenIDs.contains(t.id)
            }
            summary.removed = before - snapshot.transactions.count
        }

        snapshot.transactions = TransferPairing.pair(snapshot.transactions)
        snapshot.transactions.sort { a, b in a.date == b.date ? a.id < b.id : a.date > b.date }
        return summary
    }

    // MARK: - Balances

    /// Reference-currency units per one unit of the account's own currency, from the median rate implied
    /// by the account's records in its own currency (1 for accounts in the reference currency).
    public static func referenceRate(for account: FinanceAccount, transactions: [LedgerTransaction], referenceCurrency: String) -> Double {
        if account.currency == referenceCurrency { return 1 }
        if let r = account.referenceRateOverride, r > 0 { return r }
        var rates: [Double] = []
        for t in transactions where t.accountID == account.id && t.currency == account.currency && t.amount != 0 && !t.fxWarning {
            let r = (t.refAmount / t.amount).doubleValue
            if r > 0 { rates.append(r) }
        }
        return rates.isEmpty ? 1 : Stats.median(rates)
    }

    /// Amount of `t` in the account's currency. Records in another currency are converted through their
    /// reference amount using the account's reference rate.
    public static func nativeAmount(_ t: LedgerTransaction, account: FinanceAccount, referenceRate: Double) -> Decimal {
        if t.currency == account.currency { return t.amount }
        if referenceRate > 0 { return (t.refAmount / Decimal(referenceRate)).rounded(scale: 2) }
        return t.amount
    }

    /// Effective opening balance (native currency) so that the reconciliation, if any, holds.
    public static func effectiveOpening(for account: FinanceAccount, transactions: [LedgerTransaction], referenceRate: Double) -> Decimal {
        guard let rec = account.reconciliation else { return account.openingBalance }
        var sumBefore = Decimal(0)
        for t in transactions where t.accountID == account.id && t.date <= rec.asOf {
            sumBefore += nativeAmount(t, account: account, referenceRate: referenceRate)
        }
        return rec.balance - sumBefore
    }

    /// Balance per account in native currency at `asOf` (default: including every record).
    public static func balances(_ snapshot: LedgerSnapshot, asOf: Date? = nil) -> [String: Decimal] {
        var result: [String: Decimal] = [:]
        var byAccount: [String: [LedgerTransaction]] = [:]
        for t in snapshot.transactions { byAccount[t.accountID, default: []].append(t) }
        for account in snapshot.accounts {
            let txns = byAccount[account.id] ?? []
            let rate = referenceRate(for: account, transactions: txns, referenceCurrency: snapshot.settings.referenceCurrency)
            var balance = effectiveOpening(for: account, transactions: txns, referenceRate: rate)
            for t in txns {
                if let asOf, t.date > asOf { continue }
                balance += nativeAmount(t, account: account, referenceRate: rate)
            }
            result[account.id] = balance
        }
        return result
    }

    /// Reference-currency value of each account's balance.
    public static func referenceBalances(_ snapshot: LedgerSnapshot, asOf: Date? = nil) -> [String: Double] {
        let native = balances(snapshot, asOf: asOf)
        var byAccount: [String: [LedgerTransaction]] = [:]
        for t in snapshot.transactions { byAccount[t.accountID, default: []].append(t) }
        var out: [String: Double] = [:]
        for a in snapshot.accounts {
            let rate = referenceRate(for: a, transactions: byAccount[a.id] ?? [], referenceCurrency: snapshot.settings.referenceCurrency)
            out[a.id] = (native[a.id] ?? 0).doubleValue * rate
        }
        return out
    }

    /// Suggested opening balance for asset accounts whose recorded history dips below zero:
    /// the smallest opening balance that keeps the running balance non-negative.
    public static func suggestedOpening(for account: FinanceAccount, transactions: [LedgerTransaction], referenceCurrency: String) -> Decimal? {
        guard !account.kind.isLiability else { return nil }
        let txns = transactions.filter { $0.accountID == account.id }.sorted { $0.date < $1.date }
        let rate = referenceRate(for: account, transactions: txns, referenceCurrency: referenceCurrency)
        var running = Decimal(0)
        var minimum = Decimal(0)
        for t in txns {
            running += nativeAmount(t, account: account, referenceRate: rate)
            if running < minimum { minimum = running }
        }
        return minimum < 0 ? -minimum : nil
    }
}
