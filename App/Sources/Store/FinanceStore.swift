import Foundation
import SwiftUI
import WidgetKit
import BudgetFlowCore

/// A file that has been copied into BudgetFlow and parsed, waiting for the user to confirm the import.
struct PendingImport: Identifiable, Sendable {
    let id = UUID()
    let file: StoredImportFile
    let result: WalletImportResult
    /// Original to remove from the drop folder / Inbox once handled.
    let sourceToCleanUp: URL?
}

struct Banner: Identifiable, Equatable {
    enum Kind { case success, info, error }
    let id = UUID()
    let kind: Kind
    let message: String
}

@MainActor
final class FinanceStore: ObservableObject {
    @Published private(set) var snapshot: LedgerSnapshot
    @Published private(set) var report: InsightReport?
    @Published private(set) var forecast: ForecastResult?
    @Published private(set) var forecastRunning = false
    @Published private(set) var cryptoForecast: CryptoForecastResult?
    @Published private(set) var cryptoCombined: [CryptoBandPoint] = []
    @Published private(set) var cryptoCashMedian: [CryptoBandPoint] = []
    @Published private(set) var cryptoForecastRunning = false
    @Published private(set) var cryptoForecastError: String?
    @Published var cryptoTrend: CryptoTrend = .none { didSet { runCryptoForecast() } }
    private var closesCache: (at: Date, closes: [String: [Double]])?
    private var cryptoTask: Task<Void, Never>?
    @Published var scenario = ForecastScenario() { didSet { scheduleForecast() } }
    @Published var horizonDays: Int { didSet { snapshot.settings.forecastHorizonDays = horizonDays; persist(); scheduleForecast() } }
    @Published var banner: Banner?
    @Published var pendingImport: PendingImport?
    @Published private(set) var busyMessage: String?
    @Published private(set) var loadError: String?

    let archive: ImportArchive?
    private let persistence: SnapshotStore?
    private var forecastTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    private var importQueue: [URL] = []
    private var sampleImportPending = false

    var currency: String { snapshot.settings.referenceCurrency }
    var clock: DayClock { DayClock(timeZone: snapshot.settings.timeZone) }
    var hasData: Bool { !snapshot.transactions.isEmpty }

    init(directory: URL? = nil) {
        let base = directory ?? FileAccess.applicationSupportDirectory
        var loaded = LedgerSnapshot()
        var failure: String?
        let persistence = try? SnapshotStore(directory: base)
        if let persistence {
            do { loaded = try persistence.load() } catch { failure = error.localizedDescription }
        }
        self.persistence = persistence
        self.archive = try? ImportArchive(directory: base.appendingPathComponent("Imports", isDirectory: true))
        self.snapshot = loaded
        self.horizonDays = loaded.settings.forecastHorizonDays
        self.loadError = failure
        recompute()
        NotificationCenter.default.addObserver(forName: LicenseStore.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleForecast() }
        }
    }

    // MARK: - Persistence & recomputation

    private func persist() {
        do { try persistence?.save(snapshot) } catch {
            banner = Banner(kind: .error, message: "Could not save your ledger: \(error.localizedDescription)")
        }
    }

    func mutate(_ change: (inout LedgerSnapshot) -> Void) {
        change(&snapshot)
        persist()
        recompute()
    }

    func recompute() {
        reportTask?.cancel()
        let snap = snapshot
        reportTask = Task { [weak self] in
            let report = await Task.detached(priority: .userInitiated) { AnalyticsEngine.report(snapshot: snap) }.value
            guard !Task.isCancelled else { return }
            self?.report = report
            self?.rebuildCurrencyAdvice()
            self?.publishWidgets()
        }
        scheduleForecast()
    }

    func scheduleForecast() {
        forecastTask?.cancel()
        guard hasData else { forecast = nil; return }
        let snap = snapshot
        let request = ForecastRequest(scope: snap.settings.forecastScope, horizonDays: horizonDays, lookbackDays: snap.settings.lookbackDays,
                                      scenario: scenario)
        forecastRunning = true
        forecastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000) // debounce slider drags
            guard !Task.isCancelled else { return }
            let models = LicenseStore.allowsNow(.mlForecast) ? ModelCatalog.all : ModelCatalog.statistical
            let result = await Task.detached(priority: .userInitiated) { ForecastEngine.run(snapshot: snap, request: request, models: models) }.value
            guard !Task.isCancelled else { return }
            self?.forecast = result
            self?.forecastRunning = false
            self?.publishWidgets()
        }
    }

    /// Crypto price-movement forecast plus net worth with crypto (cash from the everyday forecast).
    func runCryptoForecast(refresh: Bool = false) {
        cryptoTask?.cancel()
        let holdings = snapshot.settings.cryptoHoldings ?? []
        guard !holdings.isEmpty else { cryptoForecast = nil; cryptoCombined = []; return }
        let snap = snapshot, horizon = horizonDays, trend = cryptoTrend
        let rate = snap.settings.cryptoUSDTRate ?? 1
        let cached = (!refresh && closesCache.map { Date().timeIntervalSince($0.at) < 12 * 3600 } == true) ? closesCache?.closes : nil
        let reuse = snap.settings.forecastScope == .everyday ? forecast : nil
        let scen = scenario
        cryptoForecastRunning = true
        cryptoForecastError = nil
        cryptoTask = Task { [weak self] in
            var closes = cached ?? [:]
            var failed: [String] = []
            if cached == nil {
                let client = BinanceClient()
                for asset in Set(holdings.map { $0.asset.uppercased() }).subtracting(BinanceClient.stablecoins).sorted() {
                    do { closes[asset] = try await client.dailyCloses(asset: asset, days: 365) } catch { failed.append(asset) }
                }
                if failed.isEmpty || !closes.isEmpty { self?.closesCache = (Date(), closes) }
            }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> (CryptoForecastResult, [CryptoBandPoint], [CryptoBandPoint]) in
                let r = CryptoForecast.run(holdings: holdings, usdtRate: rate, closes: closes, horizon: horizon, trend: trend)
                let cash = reuse ?? ForecastEngine.run(snapshot: snap, request: ForecastRequest(scope: .everyday, horizonDays: horizon,
                                                                                            lookbackDays: snap.settings.lookbackDays, scenario: scen))
                guard let cash else { return (r, [], []) }
                let bands = CryptoForecast.cashBands(cash, today: cash.origin, horizon: r.horizon)
                let median = bands.enumerated().map { CryptoBandPoint(day: $0.offset, p10: $0.element.p10, p50: $0.element.p50, p90: $0.element.p90) }
                return (r, CryptoForecast.combine(cash: bands, crypto: r), median)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.cryptoForecast = result.0
            self.cryptoCombined = result.1
            self.cryptoCashMedian = result.2
            self.cryptoForecastRunning = false
            if !failed.isEmpty { self.cryptoForecastError = "Couldn't load prices for \(failed.joined(separator: ", ")); held at today's value." }
        }
    }

    var balances: [String: Double] { LedgerMerger.referenceBalances(snapshot) }
    var nativeBalances: [String: Decimal] { LedgerMerger.balances(snapshot) }

    // MARK: - Import

    /// Entry point for every external file: picker copies, "Open in"/"Copy to" URLs, AirDrop and drop-folder files.
    func beginImport(from url: URL, cleanUpSource: Bool = false) {
        guard pendingImport == nil, busyMessage == nil else {
            if !importQueue.contains(url) { importQueue.append(url) }
            return
        }
        guard let archive else { banner = Banner(kind: .error, message: "Import storage is unavailable."); return }
        busyMessage = "Copying and reading…"
        let options = WalletImportOptions(timeZone: snapshot.settings.timeZone,
                                          referenceCurrency: snapshot.transactions.isEmpty ? nil : snapshot.settings.referenceCurrency,
                                          defaultCurrency: snapshot.settings.referenceCurrency)
        Task {
            let outcome: Result<PendingImport, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let data = try FileAccess.readData(at: url)
                    let stored = try archive.store(data: data, originalFileName: url.lastPathComponent)
                    do {
                        let result = try ImportPipeline.preview(stored, options: options)
                        return .success(PendingImport(file: stored, result: result, sourceToCleanUp: cleanUpSource ? url : nil))
                    } catch {
                        try? archive.delete(storedFileName: stored.storedFileName)
                        throw error
                    }
                } catch {
                    return .failure(error)
                }
            }.value
            busyMessage = nil
            switch outcome {
            case .success(let pending):
                pendingImport = pending
            case .failure(let error):
                if cleanUpSource { removeSource(url) }
                banner = Banner(kind: .error, message: "BudgetFlow could not read “\(url.lastPathComponent)”: \(error.localizedDescription)")
                processQueue()
            }
        }
    }

    func confirmImport(fxRepair: FXRepairPolicy) {
        guard let pending = pendingImport else { return }
        var result = pending.result
        if fxRepair == .useMedianRate, result.records.contains(where: \.fxWarning) {
            var options = WalletImportOptions(timeZone: snapshot.settings.timeZone, defaultCurrency: snapshot.settings.referenceCurrency)
            options.fxRepair = .useMedianRate
            options.referenceCurrency = result.referenceCurrency
            if let repaired = try? ImportPipeline.preview(pending.file, options: options) { result = repaired }
        }
        var snap = snapshot
        let outcome = ImportPipeline.commit(pending.file, result: result, into: &snap)
        if sampleImportPending && pending.file.originalFileName == SampleWallet.fileName {
            SampleWallet.applySampleOpeningBalances(&snap)
        }
        sampleImportPending = false
        snapshot = snap
        persist()
        exportVisibleCopy(pending.file)
        if let src = pending.sourceToCleanUp { removeSource(src) }
        pendingImport = nil
        let r = outcome.receipt
        banner = Banner(kind: .success, message: "Imported \(r.rowCount) rows: \(r.inserted) new, \(r.updated) updated, \(r.removed) removed, \(r.unchanged) unchanged. Local copy saved.")
        recompute()
        processQueue()
    }

    func cancelImport() {
        guard let pending = pendingImport else { return }
        if pending.file.originalFileName == SampleWallet.fileName { sampleImportPending = false }
        if !snapshot.imports.contains(where: { $0.storedFileName == pending.file.storedFileName }) {
            try? archive?.delete(storedFileName: pending.file.storedFileName)
        }
        if let src = pending.sourceToCleanUp { removeSource(src) }
        pendingImport = nil
        processQueue()
    }

    private func processQueue() {
        guard !importQueue.isEmpty else { return }
        let next = importQueue.removeFirst()
        beginImport(from: next, cleanUpSource: FileAccess.isInsideSandbox(next))
    }

    private func removeSource(_ url: URL) {
        if FileAccess.isInsideSandbox(url) { try? FileManager.default.removeItem(at: url) }
    }

    /// Mirrors the archived copy into Documents/Imported copies so it is visible in the Files app.
    private func exportVisibleCopy(_ file: StoredImportFile) {
        let dest = FileAccess.visibleCopiesFolder.appendingPathComponent(file.storedFileName)
        if !FileManager.default.fileExists(atPath: dest.path) { try? file.data.write(to: dest, options: .atomic) }
    }

    /// Imports files dropped into "On My iPhone › BudgetFlow › Drop CSV here" or left in Inbox.
    func scanDropFolder() {
        for url in FileAccess.pendingDroppedFiles() where !importQueue.contains(url) {
            if pendingImport == nil && busyMessage == nil { beginImport(from: url, cleanUpSource: true) } else { importQueue.append(url) }
        }
    }

    func handleOpenURL(_ url: URL) {
        if url.isFileURL {
            beginImport(from: url, cleanUpSource: FileAccess.isInsideSandbox(url))
        }
        // budgetflow://bank-callback is consumed by the web authentication session.
    }

    func localCopyURL(for receipt: ImportReceipt) -> URL? {
        guard let archive, archive.exists(receipt) else { return nil }
        return archive.url(forStoredFileName: receipt.storedFileName)
    }

    func loadSampleData() {
        let csv = SampleWallet.csv(endingOn: clock.civil(for: Date()), timeZone: snapshot.settings.timeZone)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(SampleWallet.fileName)
        do {
            try Data(csv.utf8).write(to: url, options: .atomic)
            sampleImportPending = true
            beginImport(from: url, cleanUpSource: true)
        } catch {
            banner = Banner(kind: .error, message: error.localizedDescription)
        }
    }

    // MARK: - Records & accounts

    /// True when the Wallet token may create records and this account is mirrored from Wallet.
    func canSendToWallet(accountID: String) -> Bool {
        guard walletToken != nil, snapshot.settings.walletScopes?.contains("records.create") == true,
              let a = snapshot.account(id: accountID) else { return false }
        return a.bankLinkID == WalletLiveMerger.linkID && a.bankAccountID != nil
    }

    /// Creates the record in Wallet, then re-syncs so it comes back as a Wallet record.
    func addWalletRecord(accountID: String, date: Date, amount: Decimal, category: String, note: String, payee: String) async {
        guard let token = walletToken, let walletAccount = snapshot.account(id: accountID)?.bankAccountID else { return }
        do {
            let r = WalletNewRecord(accountId: walletAccount, amount: amount.doubleValue, date: date,
                                    categoryId: snapshot.settings.walletCategoryIDs?[category], note: note, counterParty: payee)
            _ = try await WalletLiveClient(token: token).createRecords([r])
            await syncWallet(silent: true)
            banner = Banner(kind: .success, message: "Saved to Wallet.")
        } catch {
            addManualTransaction(accountID: accountID, date: date, amount: amount, category: category, note: note, payee: payee)
            banner = Banner(kind: .error, message: "Kept on this device only — Wallet refused it: \(error.localizedDescription)")
        }
    }

    func addManualTransaction(accountID: String, date: Date, amount: Decimal, category: String, note: String, payee: String = "") {
        guard let account = snapshot.account(id: accountID) else { return }
        let rate = LedgerMerger.referenceRate(for: account, transactions: snapshot.transactions, referenceCurrency: currency)
        let t = LedgerTransaction(id: "man-" + UUID().uuidString, accountID: accountID, date: date, amount: amount, currency: account.currency,
                                  refAmount: (amount * Decimal(rate)).rounded(scale: 2), category: category, note: note, payee: payee,
                                  paymentType: "Manual", source: .manual)
        mutate { s in
            s.transactions.append(t)
            RecordRules.apply(s.ruleList, to: &s.transactions)
            s.transactions = TransferPairing.pair(s.transactions)
            s.transactions.sort { $0.date > $1.date }
        }
    }

    func walletCan(_ scope: String) -> Bool { walletToken != nil && snapshot.settings.walletScopes?.contains(scope) == true }

    static func walletRecordID(_ t: LedgerTransaction) -> String? {
        t.source == .bank && t.importID == WalletLiveMerger.linkID && t.id.hasPrefix("wl-") ? String(t.id.dropFirst(3)) : nil
    }

    /// Runs a Wallet write; on failure re-syncs so the ledger matches Wallet again and shows why.
    private func walletWrite(_ success: String, _ op: @escaping (WalletLiveClient) async throws -> Void) {
        guard let token = walletToken else { return }
        Task {
            do {
                try await op(WalletLiveClient(token: token))
                banner = Banner(kind: .success, message: success)
            } catch {
                banner = Banner(kind: .error, message: "Wallet didn't accept the change: \(error.localizedDescription)")
                await syncWallet(silent: true)
            }
        }
    }

    // MARK: - Wallet delete queue

    var pendingWalletDeleteCount: Int { (snapshot.settings.pendingWalletDeletes ?? []).reduce(0) { $0 + $1.ids.count } }

    /// Records the deletes, hides the items at once, then tries to send them. Failed sends stay queued and are
    /// retried on every sync, so a delete made offline still reaches Wallet.
    func queueWalletDeletes(_ items: [PendingWalletDelete]) {
        guard !items.isEmpty else { return }
        mutate { s in s.settings.pendingWalletDeletes = (s.settings.pendingWalletDeletes ?? []) + items }
        Task { await flushWalletDeletes() }
    }

    private var flushing = false

    /// Sends queued deletes in order. A refusal from Wallet (e.g. the account is still used by a budget) drops that
    /// delete and re-syncs so the item comes back; network or server errors keep it for the next try.
    func flushWalletDeletes(resyncOnRefusal: Bool = true) async {
        guard !flushing, let token = walletToken, !(snapshot.settings.pendingWalletDeletes ?? []).isEmpty else { return }
        flushing = true
        defer { flushing = false }
        let client = WalletLiveClient(token: token)
        var done = 0
        var refused: [String] = []
        while let item = snapshot.settings.pendingWalletDeletes?.first {
            do {
                if item.documentType == "labels", let recs = item.labelRecordIDs, let lid = item.ids.first, !recs.isEmpty {
                    try await client.removeLabel(lid, fromRecords: recs)
                }
                try await client.deleteAll(item.documentType, ids: item.ids)
                done += item.ids.count
                mutate { s in s.settings.pendingWalletDeletes?.removeAll { $0.id == item.id } }
            } catch let e as WalletLiveError {
                if case .rpc(let msg) = e {
                    refused.append(msg)
                    mutate { s in s.settings.pendingWalletDeletes?.removeAll { $0.id == item.id } }
                    // An account delete depends on its records' delete; drop dependants of a refused item too.
                    continue
                }
                if case .http(let code, _) = e, (400..<500).contains(code), code != 408, code != 429 {
                    refused.append(e.localizedDescription)
                    mutate { s in s.settings.pendingWalletDeletes?.removeAll { $0.id == item.id } }
                    continue
                }
                mutate { s in if let i = s.settings.pendingWalletDeletes?.firstIndex(where: { $0.id == item.id }) { s.settings.pendingWalletDeletes?[i].attempts += 1 } }
                break
            } catch {
                // Offline or timed out: keep everything queued, in order.
                mutate { s in if let i = s.settings.pendingWalletDeletes?.firstIndex(where: { $0.id == item.id }) { s.settings.pendingWalletDeletes?[i].attempts += 1 } }
                break
            }
        }
        let left = pendingWalletDeleteCount
        if !refused.isEmpty {
            banner = Banner(kind: .error, message: "Wallet refused a delete, so the item was restored: \(refused[0])")
            if resyncOnRefusal { await syncWallet(silent: true) }
        } else if left > 0 {
            banner = Banner(kind: .info, message: "Deleted here; \(left) item\(left == 1 ? "" : "s") will be deleted in Wallet when it's reachable.")
        } else if done > 0 {
            banner = Banner(kind: .success, message: "Deleted in Wallet too.")
        }
    }

    func updateTransaction(_ t: LedgerTransaction) {
        if let old = snapshot.transactions.first(where: { $0.id == t.id }), let wid = FinanceStore.walletRecordID(old), walletCan("records.update") {
            let patch = WalletRecordPatch.diff(from: old, to: t, walletID: wid, categoryIDs: snapshot.settings.walletCategoryIDs ?? [:],
                                               labelIDs: snapshot.settings.walletLabelIDs ?? [:])
            if !patch.isEmpty { walletWrite("Saved to Wallet.") { try await $0.patchRecord(patch) } }
        }
        mutate { s in
            if let i = s.transactions.firstIndex(where: { $0.id == t.id }) { s.transactions[i] = t }
            s.transactions = TransferPairing.pair(s.transactions)
        }
    }

    func deleteTransactions(ids: Set<String>) {
        var all = ids
        let chosen = snapshot.transactions.filter { ids.contains($0.id) }
        if walletCan("records.delete") {
            // Wallet deletes paired transfers only as a pair.
            for t in chosen where FinanceStore.walletRecordID(t) != nil {
                if let pair = t.transferPairID {
                    for m in snapshot.transactions where m.transferPairID == pair && FinanceStore.walletRecordID(m) != nil { all.insert(m.id) }
                }
            }
            let walletIDs = snapshot.transactions.filter { all.contains($0.id) }.compactMap(FinanceStore.walletRecordID)
            if !walletIDs.isEmpty {
                queueWalletDeletes([PendingWalletDelete(documentType: "records", ids: walletIDs)])
            }
        }
        mutate { s in s.transactions.removeAll { all.contains($0.id) } }
    }

    /// Removes an account and all its records. With `inWallet`, deletes its records and then the account in Wallet
    /// (Wallet refuses while budgets, planned payments or rules still point at it; the error says so).
    func deleteAccount(_ id: String, inWallet: Bool) {
        guard let a = snapshot.account(id: id) else { return }
        let txns = snapshot.transactions.filter { $0.accountID == id }
        if inWallet, let wid = a.bankAccountID, a.bankLinkID == WalletLiveMerger.linkID, walletCan("accounts.delete") {
            // Paired transfers must be deleted together with their other leg.
            var ids = Set(txns.compactMap(FinanceStore.walletRecordID))
            let pairs = Set(txns.compactMap(\.transferPairID))
            for m in snapshot.transactions where m.transferPairID.map(pairs.contains) == true {
                if let w = FinanceStore.walletRecordID(m) { ids.insert(w) }
            }
            // Records first: Wallet won't delete an account that still has records.
            queueWalletDeletes((ids.isEmpty ? [] : [PendingWalletDelete(documentType: "records", ids: Array(ids))])
                               + [PendingWalletDelete(documentType: "accounts", ids: [wid])])
        }
        mutate { s in
            let pairs = Set(s.transactions.filter { $0.accountID == id }.compactMap(\.transferPairID))
            s.transactions.removeAll { $0.accountID == id || (inWallet && $0.transferPairID.map(pairs.contains) == true && FinanceStore.walletRecordID($0) != nil) }
            s.accounts.removeAll { $0.id == id }
            for i in s.budgets.indices { s.budgets[i].accountIDs.removeAll { $0 == id } }
            for i in s.goals.indices { s.goals[i].accountIDs.removeAll { $0 == id } }
            for i in s.plannedPayments.indices where s.plannedPayments[i].accountID == id { s.plannedPayments[i].accountID = nil }
            if s.settings.cryptoAccountID == id { s.settings.cryptoAccountID = nil }
            for i in s.bankLinks.indices { s.bankLinks[i].accountMap = s.bankLinks[i].accountMap.filter { $0.value != id } }
        }
    }

    /// Removes a label from every record (and from Wallet, where it is then deleted).
    func deleteLabel(_ name: String) {
        if let lid = snapshot.settings.walletLabelIDs?[name], walletCan("labels.delete") {
            let recordIDs = snapshot.transactions.filter { $0.labels.contains(name) }.compactMap(FinanceStore.walletRecordID)
            queueWalletDeletes([PendingWalletDelete(documentType: "labels", ids: [lid], labelRecordIDs: recordIDs)])
        }
        mutate { s in
            for i in s.transactions.indices where s.transactions[i].labels.contains(name) { s.transactions[i].labels.removeAll { $0 == name } }
            for i in s.ruleList.indices { s.ruleList[i].addLabels.removeAll { $0 == name } }
            s.settings.labelColors?[name] = nil
            s.settings.walletLabelIDs?[name] = nil
        }
    }

    func updateAccount(_ a: FinanceAccount) {
        mutate { s in if let i = s.accounts.firstIndex(where: { $0.id == a.id }) { s.accounts[i] = a } }
    }

    func setBalance(accountID: String, balance: Decimal) {
        mutate { s in
            if let i = s.accounts.firstIndex(where: { $0.id == accountID }) {
                s.accounts[i].reconciliation = Reconciliation(balance: balance, asOf: Date(), source: .manual)
            }
        }
    }

    func setScope(_ scope: ForecastScope) {
        mutate { $0.settings.forecastScope = scope }
    }

    // MARK: - Plans

    func upsertBudget(_ b: Budget) { mutate { s in if let i = s.budgets.firstIndex(where: { $0.id == b.id }) { s.budgets[i] = b } else { s.budgets.append(b) } } }
    // MARK: - Debts, shopping lists, rules

    func upsertDebt(_ d: Debt) {
        mutate { s in if let i = s.debtList.firstIndex(where: { $0.id == d.id }) { s.debtList[i] = d } else { s.debtList.append(d) } }
    }
    func deleteDebt(_ id: String) { mutate { $0.debtList.removeAll { $0.id == id } } }

    func upsertShoppingList(_ l: ShoppingList) {
        mutate { s in if let i = s.shoppingListsAll.firstIndex(where: { $0.id == l.id }) { s.shoppingListsAll[i] = l } else { s.shoppingListsAll.append(l) } }
    }
    func deleteShoppingList(_ id: String) { mutate { $0.shoppingListsAll.removeAll { $0.id == id } } }

    func upsertRule(_ r: RecordRule) {
        mutate { s in if let i = s.ruleList.firstIndex(where: { $0.id == r.id }) { s.ruleList[i] = r } else { s.ruleList.append(r) } }
    }
    func deleteRule(_ id: String) { mutate { $0.ruleList.removeAll { $0.id == id } } }
    func moveRules(from: IndexSet, to: Int) { mutate { $0.ruleList.move(fromOffsets: from, toOffset: to) } }

    /// Runs every rule over all records now; returns how many changed.
    @discardableResult
    func runRules() -> Int {
        var n = 0
        mutate { s in n = RecordRules.apply(s.ruleList, to: &s.transactions) }
        banner = Banner(kind: .success, message: n == 0 ? "No records needed changes." : "Rules updated \(n) records.")
        return n
    }

    var allLabels: [String] {
        Array(Set(snapshot.transactions.flatMap(\.labels)).union((snapshot.settings.labelColors ?? [:]).keys)).sorted()
    }

    var canEditWalletBudgets: Bool { walletToken != nil && snapshot.settings.walletScopes?.contains("budgets.update") == true }

    /// Sends a Wallet budget's new name/limit to Wallet, then re-syncs.
    func saveWalletBudget(_ b: Budget) async {
        guard let token = walletToken, let id = b.walletID else { return }
        do {
            try await WalletLiveClient(token: token).patchBudget(id: id, name: b.name, limit: b.limit.doubleValue)
            upsertBudget(b)
            await syncWallet(silent: true)
            banner = Banner(kind: .success, message: "Budget updated in Wallet.")
        } catch {
            banner = Banner(kind: .error, message: "Wallet didn't accept the change: \(error.localizedDescription)")
        }
    }

    /// Creates the budget in Wallet (categories by Wallet name), then re-syncs to pick it up.
    func createWalletBudget(_ b: Budget) async {
        guard let token = walletToken else { return }
        let catIDs = b.categories.compactMap { snapshot.settings.walletCategoryIDs?[$0] }
        let link = snapshot.bankLinks.first { $0.id == WalletLiveMerger.linkID }?.accountMap ?? [:]
        let reverse = Dictionary(link.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        do {
            _ = try await WalletLiveClient(token: token).createBudget(name: b.name, currency: currency, period: b.period, limit: b.limit.doubleValue,
                                                                     categoryIds: catIDs, accountIds: b.accountIDs.compactMap { reverse[$0] })
            await syncWallet(silent: true)
            banner = Banner(kind: .success, message: "Budget created in Wallet.")
        } catch {
            upsertBudget(b)
            banner = Banner(kind: .error, message: "Kept on this device only — Wallet refused it: \(error.localizedDescription)")
        }
    }

    func deleteBudget(_ id: String) {
        if let wid = snapshot.budgets.first(where: { $0.id == id })?.walletID, walletCan("budgets.delete") {
            queueWalletDeletes([PendingWalletDelete(documentType: "budgets", ids: [wid])])
        }
        mutate { $0.budgets.removeAll { $0.id == id } }
    }
    func upsertGoal(_ g: SavingsGoal) { mutate { s in if let i = s.goals.firstIndex(where: { $0.id == g.id }) { s.goals[i] = g } else { s.goals.append(g) } } }
    func deleteGoal(_ id: String) {
        let wid = snapshot.goals.first { $0.id == id }?.walletID
        mutate { s in
            s.goals.removeAll { $0.id == id }
            // Wallet's API can't delete goals; remember the choice so syncs don't bring it back.
            if let wid { s.settings.hiddenWalletGoals = Array(Set((s.settings.hiddenWalletGoals ?? []) + [wid])) }
        }
    }
    func upsertPlanned(_ p: PlannedPayment) { mutate { s in if let i = s.plannedPayments.firstIndex(where: { $0.id == p.id }) { s.plannedPayments[i] = p } else { s.plannedPayments.append(p) } } }
    func deletePlanned(_ id: String) {
        if let wid = snapshot.plannedPayments.first(where: { $0.id == id })?.walletID, walletCan("standingOrders.delete") {
            queueWalletDeletes([PendingWalletDelete(documentType: "standing-orders", ids: [wid])])
        }
        mutate { $0.plannedPayments.removeAll { $0.id == id } } }

    func budgetStatuses() -> [BudgetStatus] {
        let today = clock.today()
        return snapshot.budgets.map { PlanningEngine.budgetStatus($0, snapshot: snapshot, today: today) }
    }

    /// Plain-language monthly report built from everything the app already knows.
    func moneyReport(_ period: MoneyReportEngine.Period) -> MoneyReport? {
        guard let report else { return nil }
        let today = clock.today()
        let budgets = budgetStatuses()
        let review = ReviewEngine.review(snapshot: snapshot, report: report, budgets: budgets, today: today)
        var brief: ForecastBrief?
        if let f = forecast, let end = f.end, let low = f.lowest {
            brief = ForecastBrief(horizonDays: end.day - f.origin, expectedEnd: end.center, lowEnd: end.lower, highEnd: end.upper,
                                  lowestExpected: low.center, lowestDay: low.day, chanceBelowZero: f.monteCarlo.probabilityBelowZero,
                                  cryptoLow: cryptoForecast?.end?.p10, cryptoHigh: cryptoForecast?.end?.p90)
        }
        let advice = cachedCurrencyAdvice
        return MoneyReportEngine.build(snapshot: snapshot, report: report, review: review, budgets: budgets,
                                       forecast: brief, period: period, today: today, currency: advice)
    }

    // MARK: - Where to keep the next pay (PHP / USDT / USDC)

    nonisolated static let fxCacheKey = "fx.inputs.v2"

    nonisolated static func loadFXCache() -> FXInputs? {
        if ProcessInfo.processInfo.arguments.contains("-fxFixture") { return fixtureFX() }
        guard let d = UserDefaults.standard.data(forKey: fxCacheKey) else { return nil }
        return try? JSONDecoder().decode(FXInputs.self, from: d)
    }

    /// Deterministic market data for UI tests and screenshots (no network).
    nonisolated static func fixtureFX() -> FXInputs {
        let rates = (0..<200).map { 56 * exp(0.0004 * Double($0)) }
        let tone = (0..<90).map { $0 >= 83 ? -2.5 : -1.0 + 0.1 * sin(Double($0)) }
        let x0 = FXInputs(usdPHP: rates, newsTone: tone,
                        headlines: [Headline(title: "Sample: peso weakens against the dollar", source: "Sample", link: "", date: Date())],
                        usdtPHP: rates.last! * 1.002, usdcInUSDT: 1.0)
        // Fixed sample macro inputs (no network in UI tests).
        var x = x0
        x.inflationPH = 3.5; x.inflationUS = 2.5; x.seasonalMove = -0.004; x.seasonalSwing = 0.01
        return x
    }

    func currencyAdvice() -> CurrencyAdvice? { cachedCurrencyAdvice }

    func rebuildCurrencyAdvice() {
        guard let fxInputs, let report else { cachedCurrencyAdvice = nil; return }
        let review = ReviewEngine.review(snapshot: snapshot, report: report, budgets: budgetStatuses(), today: clock.today())
        cachedCurrencyAdvice = CurrencyAdvisor.advise(fxInputs, snapshot: snapshot, report: report, review: review)
    }

    /// Advice changed outside a report rebuild (market data or style): refresh it and the widgets.
    func rebuildCurrencyAdviceAndWidgets() {
        rebuildCurrencyAdvice()
        publishWidgets()
    }

    /// Refreshes market data at most every 6 hours unless forced. Sends only currency codes and public search words.
    func refreshFX(force: Bool = false) async {
        if ProcessInfo.processInfo.arguments.contains("-fxFixture") || ProcessInfo.processInfo.arguments.contains("-uiTesting") { return }
        guard !fxLoading, snapshot.settings.referenceCurrency.uppercased() == "PHP" else { return }
        if !force, let f = fxInputs, Date().timeIntervalSince(f.fetchedAt) < 6 * 3600 { return }
        fxLoading = true
        defer { fxLoading = false }
        // Earn rates use the saved key only if the Keychain is already unlocked; this never prompts.
        let client = BinanceClient(apiKey: Keychain.get(FinanceStore.binanceKeyAccount), apiSecret: Keychain.get(FinanceStore.binanceSecretAccount))
        let fresh = await FXNewsClient(binance: client).load()
        if fresh.usdPHP.isEmpty, var old = fxInputs {
            // Keep the last good data but say the update failed.
            if !old.missing.contains("latest update") { old.missing.append("latest update") }
            fxInputs = old
            rebuildCurrencyAdviceAndWidgets()
            return
        }
        fxInputs = fresh
        rebuildCurrencyAdviceAndWidgets()
        if let d = try? JSONEncoder().encode(fresh) { UserDefaults.standard.set(d, forKey: FinanceStore.fxCacheKey) }
    }

    // MARK: - Settings & backup

    // MARK: - Dashboard elements & widgets

    var dashboardElements: [DashboardElement] { ElementEngine.allElements(snapshot.settings) }
    var dashboardLayout: [DashboardElement] { ElementEngine.layout(snapshot.settings) }

    func metricExtras() -> MetricExtras {
        guard let report else { return MetricExtras() }
        let budgets = budgetStatuses()
        let review = ReviewEngine.review(snapshot: snapshot, report: report, budgets: budgets, today: clock.today())
        return MetricExtras(review: review, budgets: budgets)
    }

    func evaluate(_ e: DashboardElement) -> ElementResult {
        ElementEngine.evaluate(e, snapshot: snapshot, report: report, extras: metricExtras())
    }

    func saveElement(_ e: DashboardElement, addToHome: Bool) {
        updateSettings { s in
            var list = s.dashboardElements ?? []
            if let i = list.firstIndex(where: { $0.id == e.id }) { list[i] = e } else { list.append(e) }
            s.dashboardElements = list
            var layout = s.dashboardLayout ?? ElementEngine.defaultLayout
            if addToHome && !layout.contains(e.id) { layout.append(e.id) }
            s.dashboardLayout = layout
        }
    }

    func deleteElement(_ id: String) {
        updateSettings { s in
            s.dashboardElements?.removeAll { $0.id == id }
            s.dashboardLayout?.removeAll { $0 == id }
        }
    }

    // MARK: Remote widget feed (companion server)

    @Published var remoteWidgetURL: String? = UserDefaults.standard.string(forKey: "widget.remoteURL")
    @Published var remoteWidgetError: String?
    var remoteWidgetEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "widget.remoteEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "widget.remoteEnabled"); objectWillChange.send()
              if newValue { publishWidgets() } else { Task { await removeRemoteWidgetFeed() } } }
    }
    private var remotePushTask: Task<Void, Never>?

    private func setRemoteURL(_ url: String?) {
        remoteWidgetURL = url
        UserDefaults.standard.set(url, forKey: "widget.remoteURL")
    }

    /// Debounced push of the flat dashboard JSON to the companion server.
    func pushRemoteWidgetFeed(_ payload: WidgetPayload) {
        guard remoteWidgetEnabled, let client = try? bankClient(), let json = try? Integrations.flatJSON(payload) else { return }
        remotePushTask?.cancel()
        remotePushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            do {
                let r = try await client.putWidgetFeed(json)
                self?.setRemoteURL(r.url); self?.remoteWidgetError = nil
            } catch {
                self?.remoteWidgetError = error.localizedDescription
            }
        }
    }

    func rotateRemoteWidgetKey() async {
        do { setRemoteURL(try await bankClient().rotateWidgetKey().url); remoteWidgetError = nil }
        catch { remoteWidgetError = error.localizedDescription }
    }

    func removeRemoteWidgetFeed() async {
        try? await bankClient().deleteWidgetFeed()
        setRemoteURL(nil)
    }

    func setLayout(_ ids: [String]) { updateSettings { $0.dashboardLayout = ids } }

    /// Writes every element's current value for the widgets, then asks WidgetKit to redraw.
    func publishWidgets() {
        let elements = ElementEngine.snapshotAll(dashboardElements, snapshot: snapshot, report: report, extras: metricExtras())
        var digest: DashboardDigest?
        if let report {
            let budgets = budgetStatuses()
            let review = ReviewEngine.review(snapshot: snapshot, report: report, budgets: budgets, today: clock.today())
            digest = DashboardDigest.build(report: report, review: review, forecast: forecast, budgets: budgets,
                                           advice: cachedCurrencyAdvice, currency: currency)
        }
        let payload = WidgetPayload(currency: currency, updated: Date(), elements: elements, dashboard: digest)
        // Pyto / Pythonista file and Shortcuts actions work with any signature.
        // Shortcuts / Pyto files and the remote feed keep the element list only, as before.
        var elementsOnly = payload; elementsOnly.dashboard = nil
        Integrations.publish(elementsOnly)
        pushRemoteWidgetFeed(elementsOnly)
        guard WidgetStore.isAvailable else { return }
        WidgetStore.save(payload)
        WidgetCenter.shared.reloadAllTimelines()
    }

    func updateSettings(_ change: (inout LedgerSettings) -> Void) {
        mutate { change(&$0.settings) }
    }

    /// Settings that only change the pay-split advice: save, then rebuild the advice right away.
    func updateCurrencySettings(_ change: (inout LedgerSettings) -> Void) {
        updateSettings(change)
        rebuildCurrencyAdvice()
    }

    func backupFileURL() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BudgetFlow-backup-\(clock.civil(for: Date()).iso).json")
        try SnapshotStore.encode(snapshot).write(to: url, options: .atomic)
        return url
    }

    func restoreBackup(from url: URL) {
        do {
            let data = try FileAccess.readData(at: url)
            let restored = try SnapshotStore.decode(data)
            snapshot = restored
            horizonDays = restored.settings.forecastHorizonDays
            persist()
            recompute()
            banner = Banner(kind: .success, message: "Restored \(restored.transactions.count) records from backup.")
        } catch {
            banner = Banner(kind: .error, message: "That file is not a BudgetFlow backup: \(error.localizedDescription)")
        }
    }

    func resetAll() {
        let settings = snapshot.settings
        snapshot = LedgerSnapshot(settings: settings)
        persist()
        recompute()
        banner = Banner(kind: .info, message: "All BudgetFlow data was removed from this device. Imported copies stay in Files › BudgetFlow.")
    }

    // MARK: - Wallet live sync

    static let walletTokenAccount = "wallet-mcp-token"
    @Published private(set) var walletSyncing = false
    @Published var walletProgress: String?

    /// Keychain first; otherwise a token baked in at build time (private builds only).
    var walletToken: String? {
        if let t = Keychain.get(FinanceStore.walletTokenAccount), !t.isEmpty { return t }
        let baked = (Bundle.main.object(forInfoDictionaryKey: "BFWalletToken") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return baked.isEmpty || baked.hasPrefix("$(") ? nil : baked
    }

    var walletLastSync: Date? { snapshot.bankLinks.first { $0.id == WalletLiveMerger.linkID }?.lastSyncAt }

    func saveWalletToken(_ token: String) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { Keychain.delete(FinanceStore.walletTokenAccount) } else { Keychain.set(t, for: FinanceStore.walletTokenAccount) }
    }

    func syncWallet(silent: Bool = false) async {
        // Locked or cancelled: skip; the app lock reruns syncs after unlock.
        guard await Keychain.ensureUnlocked(reason: "Sync with Wallet") else { return }
        guard !walletSyncing, let token = walletToken else {
            if !silent && walletToken == nil { banner = Banner(kind: .error, message: WalletLiveError.noToken.localizedDescription) }
            return
        }
        await flushWalletDeletes(resyncOnRefusal: false)
        walletSyncing = true
        walletProgress = "Reading accounts…"
        defer { walletSyncing = false; walletProgress = nil }
        do {
            let client = WalletLiveClient(token: token)
            let accounts = try await client.accounts()
            let records = try await client.records { done, total in
                Task { @MainActor in self.walletProgress = "Reading records \(done) of \(total)…" }
            }
            var snap = snapshot
            let s = WalletLiveMerger.merge(accounts: accounts, records: records, baseCurrency: snap.settings.referenceCurrency, into: &snap)
            walletProgress = "Reading budgets, goals and planned payments…"
            if let extras = try? await client.extras() { WalletExtrasMerger.apply(extras, into: &snap) }
            RecordRules.apply(snap.ruleList, to: &snap.transactions)
            snapshot = snap
            persist()
            recompute()
            if !silent || s.removed > 0 || s.removedAccounts > 0 {
                banner = Banner(kind: .success, message: "Wallet synced: \(s.accounts) accounts, \(s.records) records with live balances."
                                + (s.removedAccounts > 0 ? " Removed \(s.removedAccounts) account\(s.removedAccounts == 1 ? "" : "s") deleted in Wallet." : ""))
            }
        } catch {
            mutate { s in
                if let i = s.bankLinks.firstIndex(where: { $0.id == WalletLiveMerger.linkID }) { s.bankLinks[i].lastError = error.localizedDescription }
            }
            if !silent { banner = Banner(kind: .error, message: error.localizedDescription) }
        }
    }

    /// Called on launch and when the app comes to the foreground.
    func autoSyncWallet() {
        guard walletToken != nil else {
            if hasBinanceKey || !(snapshot.settings.cryptoHoldings ?? []).isEmpty { Task { await syncCrypto(silent: true) } }
            return
        }
        if let last = walletLastSync, Date().timeIntervalSince(last) < 15 * 60 { return }
        Task {
            await syncWallet(silent: true)
            await syncCrypto(silent: true)
        }
    }

    // MARK: - Crypto (Binance)

    static let binanceKeyAccount = "binance-api-key"
    static let binanceSecretAccount = "binance-api-secret"
    @Published private(set) var cryptoValuation: CryptoValuation?
    /// Market data for the PHP / USDT / USDC advice (cached 6 hours on this device).
    @Published private(set) var fxInputs: FXInputs? = FinanceStore.loadFXCache()
    @Published private(set) var fxLoading = false
    /// Advice built once per report or market-data change, not on every render.
    @Published private(set) var cachedCurrencyAdvice: CurrencyAdvice?
    @Published private(set) var cryptoSyncing = false

    var hasBinanceKey: Bool { Keychain.get(FinanceStore.binanceKeyAccount) != nil && Keychain.get(FinanceStore.binanceSecretAccount) != nil }

    func saveBinanceKeys(key: String, secret: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines), s = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty || s.isEmpty {
            Keychain.delete(FinanceStore.binanceKeyAccount); Keychain.delete(FinanceStore.binanceSecretAccount)
        } else {
            Keychain.set(k, for: FinanceStore.binanceKeyAccount); Keychain.set(s, for: FinanceStore.binanceSecretAccount)
        }
    }

    var cryptoAccountID: String? {
        snapshot.settings.cryptoAccountID
            ?? snapshot.accounts.first { $0.name.lowercased().contains("binance") }?.id
            ?? snapshot.accounts.first { $0.kind == .crypto }?.id
    }

    func setManualHoldings(_ holdings: [CryptoHolding]) {
        mutate { $0.settings.cryptoHoldings = holdings }
    }

    /// Reads Binance balances (if a key is saved), prices everything live and sets the crypto account's value.
    func syncCrypto(silent: Bool = false) async {
        guard await Keychain.ensureUnlocked(reason: "Refresh crypto prices") else { return }
        guard !cryptoSyncing, let accountID = cryptoAccountID else {
            if !silent && cryptoAccountID == nil { banner = Banner(kind: .error, message: "Add or choose the account that holds your crypto first.") }
            return
        }
        cryptoSyncing = true
        defer { cryptoSyncing = false }
        do {
            let client = BinanceClient(apiKey: Keychain.get(FinanceStore.binanceKeyAccount), apiSecret: Keychain.get(FinanceStore.binanceSecretAccount))
            let manual = (snapshot.settings.cryptoHoldings ?? []).filter { !$0.fromExchange }
            let fromExchange = try await client.allBalances()
            let holdings = fromExchange + manual
            guard !holdings.isEmpty else {
                if !silent { banner = Banner(kind: .info, message: "No coins yet: save a read-only Binance API key or add holdings by hand.") }
                return
            }
            let prices = try await client.pricesUSDT(holdings.map(\.asset))
            let rate = try await client.usdtRate(fiat: currency)
            var valuation = BinanceClient.value(holdings, prices: prices, usdtRate: rate)
            if !fromExchange.isEmpty, let wallets = try? await client.walletBalancesUSDT() {
                let manualValue = BinanceClient.value(manual, prices: prices, usdtRate: rate).total
                valuation = BinanceClient.withWallets(valuation, walletsUSDT: wallets, manualValue: manualValue)
            }
            var snap = snapshot
            BinanceClient.apply(valuation, holdings: holdings, accountID: accountID, into: &snap)
            snapshot = snap
            cryptoValuation = valuation
            persist()
            recompute()
            if !silent { banner = Banner(kind: .success, message: "Crypto valued at \(Fmt.money(valuation.total, code: currency)) (\(valuation.lines.count) coins).") }
        } catch {
            if !silent { banner = Banner(kind: .error, message: "Crypto update failed: \(error.localizedDescription)") }
        }
    }

    // MARK: - Bank connections

    var serverURL: String {
        get { snapshot.settings.serverURL ?? "" }
    }

    func saveServer(url: String, token: String?) {
        updateSettings { $0.serverURL = url.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let token, !token.isEmpty { Keychain.set(token, for: BankClient.tokenAccount) }
    }

    func bankClient() throws -> BankClient {
        try BankClient(baseURLString: snapshot.settings.serverURL, token: Keychain.get(BankClient.tokenAccount))
    }

    func applySync(_ response: SyncResponse, provider: String) -> BankMergeSummary {
        var link = snapshot.bankLinks.first { $0.id == response.linkID }
            ?? BankLink(id: response.linkID, provider: provider, institutionName: response.institutionName ?? provider, status: response.status, createdAt: Date())
        var snap = snapshot
        let summary = BankSyncMerger.merge(response, link: &link, into: &snap)
        snapshot = snap
        persist()
        recompute()
        return summary
    }

    func recordLinkError(linkID: String, message: String) {
        mutate { s in
            if let i = s.bankLinks.firstIndex(where: { $0.id == linkID }) { s.bankLinks[i].lastError = message }
        }
    }

    func removeLink(_ linkID: String, deleteRecords: Bool) {
        mutate { s in
            s.bankLinks.removeAll { $0.id == linkID }
            for i in s.accounts.indices where s.accounts[i].bankLinkID == linkID {
                s.accounts[i].bankLinkID = nil
                s.accounts[i].bankAccountID = nil
            }
            if deleteRecords { s.transactions.removeAll { $0.source == .bank && $0.importID == linkID } }
        }
    }

    func remap(linkID: String, providerAccountID: String, to ledgerAccountID: String) {
        mutate { s in
            guard let li = s.bankLinks.firstIndex(where: { $0.id == linkID }) else { return }
            let old = s.bankLinks[li].accountMap[providerAccountID]
            s.bankLinks[li].accountMap[providerAccountID] = ledgerAccountID
            if let old, old != ledgerAccountID {
                for i in s.transactions.indices where s.transactions[i].accountID == old && s.transactions[i].source == .bank && s.transactions[i].importID == linkID {
                    s.transactions[i].accountID = ledgerAccountID
                }
                if let ai = s.accounts.firstIndex(where: { $0.id == ledgerAccountID }) {
                    s.accounts[ai].bankLinkID = linkID
                    s.accounts[ai].bankAccountID = providerAccountID
                }
                // Drop the now-empty placeholder account created for this provider account.
                if !s.transactions.contains(where: { $0.accountID == old }), let oi = s.accounts.firstIndex(where: { $0.id == old }), s.accounts[oi].bankLinkID == linkID {
                    s.accounts.remove(at: oi)
                }
            }
        }
    }
}
