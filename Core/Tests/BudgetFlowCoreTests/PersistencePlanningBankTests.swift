import XCTest
@testable import BudgetFlowCore

final class PersistenceTests: XCTestCase {
    func testRoundTripAndBackupRecovery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bf-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SnapshotStore(directory: dir)
        XCTAssertEqual(try store.load().transactions.count, 0)

        let r = try WalletCSVImporter.importText(SyntheticWallet.make().csv(), options: WalletImportOptions(timeZone: SyntheticWallet.timeZone))
        var snap = LedgerSnapshot()
        _ = LedgerMerger.mergeImport(r, into: &snap, importID: "x")
        snap.budgets = [Budget(name: "Food", categories: ["Food & Drinks"], limit: 15_000, cycleStartDay: 9)]
        snap.goals = [SavingsGoal(name: "Trip", target: 50_000, targetDate: CivilDate(year: 2026, month: 6, day: 1))]
        snap.plannedPayments = [PlannedPayment(name: "Insurance", amount: -12_000, start: CivilDate(year: 2026, month: 1, day: 15), recurrence: .yearly)]
        snap.settings.forecastScope = .custom(["a", "b"])
        snap.accounts[0].interest = InterestConfig(periods: [InterestRatePeriod(start: CivilDate(year: 2026, month: 1, day: 1), annualRatePercent: 3.5)])
        try store.save(snap)
        let loaded = try store.load()
        XCTAssertEqual(loaded, snap)

        // Second save keeps a backup; a corrupted main file falls back to it.
        try store.save(snap)
        try Data("{garbage".utf8).write(to: store.url)
        XCTAssertEqual(try store.load(), snap)

        // A file from a newer app version is refused, not misread.
        var json = try JSONSerialization.jsonObject(with: SnapshotStore.encode(snap)) as! [String: Any]
        json["schemaVersion"] = 99
        XCTAssertThrowsError(try SnapshotStore.decode(JSONSerialization.data(withJSONObject: json)))
    }
}

final class PlanningTests: XCTestCase {
    func testBudgetPeriodsAndStatus() throws {
        let b = Budget(name: "Food", categories: ["Food & Drinks"], limit: 10_000, cycleStartDay: 9)
        let d = CivilDate(year: 2026, month: 11, day: 5).dayNumber
        let r = b.periodRange(containing: d)
        XCTAssertEqual(CivilDate(dayNumber: r.lowerBound), CivilDate(year: 2026, month: 10, day: 9))
        XCTAssertEqual(CivilDate(dayNumber: r.upperBound), CivilDate(year: 2026, month: 11, day: 8))
        let w = Budget(name: "W", limit: 1, period: .weekly)
        let wr = w.periodRange(containing: CivilDate(year: 2026, month: 11, day: 28).dayNumber) // Saturday
        XCTAssertEqual(CivilDate(dayNumber: wr.lowerBound), CivilDate(year: 2026, month: 11, day: 23)) // Monday
        XCTAssertEqual(wr.count, 7)

        let r2 = try WalletCSVImporter.importText(SyntheticWallet.make().csv(), options: WalletImportOptions(timeZone: SyntheticWallet.timeZone))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(r2, into: &snap, importID: "x")
        let food = Budget(name: "Food", categories: ["Food & Drinks"], limit: 20_000)
        let today = CivilDate(year: 2025, month: 12, day: 15).dayNumber
        let s = PlanningEngine.budgetStatus(food, snapshot: snap, today: today)
        let clock = DayClock(timeZone: SyntheticWallet.timeZone)
        let expected = snap.transactions.filter {
            let day = clock.dayNumber(for: $0.date)
            return $0.flowClass == .expense && $0.parentCategory == "Food & Drinks" && day >= CivilDate(year: 2025, month: 12, day: 1).dayNumber && day <= today
        }.reduce(0.0) { $0 - $1.refValue }
        XCTAssertEqual(s.spent, expected, accuracy: 0.001)
        XCTAssertEqual(s.elapsedDays, 15)
        XCTAssertEqual(s.totalDays, 31)
        XCTAssertEqual(s.paceProjection, expected / 15 * 31, accuracy: 0.001)
        XCTAssertGreaterThan(s.historyProjection, s.spent)
        XCTAssertFalse(PlanningEngine.suggestedBudgets(snapshot: snap, today: today).isEmpty)
    }

    func testPlannedPaymentOccurrences() {
        let p = PlannedPayment(name: "Rent", amount: -8000, start: CivilDate(year: 2026, month: 1, day: 31), recurrence: .monthly(interval: 1))
        let days = p.occurrences(from: CivilDate(year: 2026, month: 1, day: 1).dayNumber, to: CivilDate(year: 2026, month: 4, day: 30).dayNumber)
        XCTAssertEqual(days.map { CivilDate(dayNumber: $0).iso }, ["2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30"])
        let weekly = PlannedPayment(name: "W", amount: -1, start: CivilDate(year: 2026, month: 1, day: 1), recurrence: .weekly(interval: 2))
        XCTAssertEqual(weekly.occurrences(from: CivilDate(year: 2026, month: 1, day: 10).dayNumber, to: CivilDate(year: 2026, month: 2, day: 1).dayNumber)
            .map { CivilDate(dayNumber: $0).iso }, ["2026-01-15", "2026-01-29"])
        var once = PlannedPayment(name: "O", amount: 1, start: CivilDate(year: 2026, month: 3, day: 3), recurrence: .once)
        XCTAssertEqual(once.occurrences(from: 0, to: 100_000).count, 1)
        once.isActive = false
        XCTAssertTrue(once.occurrences(from: 0, to: 100_000).isEmpty)
    }
}

final class BankSyncTests: XCTestCase {
    func response(_ txns: [SyncedTransaction], balance: String = "15234.50") -> SyncResponse {
        SyncResponse(linkID: "lnk1", status: "active", institutionName: "Metrobank",
                     accounts: [SyncedAccount(id: "acc-1", name: "Metrobank Savings", kind: "savings", currency: "PHP", balance: balance,
                                              availableBalance: nil, balanceAsOf: "2026-11-27T10:00:00Z", mask: "1234")],
                     transactions: txns, syncedAt: "2026-11-27T10:00:00Z", warnings: nil)
    }

    func tx(_ id: String, _ date: String, _ amount: String, _ desc: String, pending: Bool = false) -> SyncedTransaction {
        SyncedTransaction(id: id, accountID: "acc-1", date: date, amount: amount, currency: "PHP", description: desc, merchant: nil,
                          category: nil, pending: pending, balanceAfter: nil)
    }

    func testMergeCreatesAccountDedupesAndReconciles() {
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        var link = BankLink(id: "lnk1", provider: "brankas", institutionName: "Metrobank", status: "pending", createdAt: Date())
        let first = BankSyncMerger.merge(response([
            tx("t1", "2026-11-20", "-1500.00", "MERALCO BILLS PAYMENT"),
            tx("t2", "2026-11-24T05:00:00Z", "20043.14", "PAYROLL CREDIT"),
            tx("t3", "2026-11-25", "-250.00", "GRAB FOOD", pending: true),
            tx("t4", "2026-11-26", "12.34", "INTEREST EARNED")
        ]), link: &link, into: &snap)
        XCTAssertEqual(first.accountsCreated, 1)
        XCTAssertEqual(first.inserted, 4)
        XCTAssertEqual(first.balancesUpdated, 1)
        let account = snap.accounts[0]
        XCTAssertEqual(account.name, "Metrobank Savings ••1234")
        XCTAssertEqual(account.kind, .savings)
        XCTAssertEqual(LedgerMerger.balances(snap)[account.id], Decimal(string: "15234.50")!)
        XCTAssertEqual(snap.transactions.first { $0.note == "PAYROLL CREDIT" }?.category, "Wage, invoices")
        XCTAssertEqual(snap.transactions.first { $0.note == "INTEREST EARNED" }?.category, "Interests, dividends")
        XCTAssertEqual(snap.transactions.first { $0.note == "MERALCO BILLS PAYMENT" }?.category, "Energy, utilities")
        XCTAssertEqual(snap.bankLinks.count, 1)

        // Re-sync: same ids are updated not duplicated; the pending GrabFood posts under a new id.
        let second = BankSyncMerger.merge(response([
            tx("t1", "2026-11-20", "-1500.00", "MERALCO BILLS PAYMENT"),
            tx("t3-posted", "2026-11-26", "-250.00", "GRAB FOOD")
        ], balance: "15000.00"), link: &link, into: &snap)
        XCTAssertEqual(second.inserted, 0)
        XCTAssertEqual(second.pendingReplaced, 1)
        XCTAssertEqual(snap.transactions.count, 4)
        XCTAssertFalse(snap.transactions.contains { $0.isPending })
        XCTAssertEqual(LedgerMerger.balances(snap)[account.id], 15_000)
    }

    func testBankRecordMatchingACSVRecordIsNotDoubleCounted() throws {
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        snap.accounts = [FinanceAccount(id: "metro", name: "Metrobank", kind: .bank, currency: "PHP")]
        let clock = DayClock(timeZone: TimeZone(identifier: "Asia/Manila")!)
        snap.transactions = [LedgerTransaction(id: "csv1", accountID: "metro", date: clock.noon(CivilDate(year: 2026, month: 11, day: 19).dayNumber),
                                               amount: -1500, currency: "PHP", refAmount: -1500, category: "Energy, utilities", source: .walletCSV)]
        var link = BankLink(id: "lnk1", provider: "brankas", institutionName: "Metrobank", status: "pending", createdAt: Date(),
                            accountMap: ["acc-1": "metro"])
        let s = BankSyncMerger.merge(response([tx("t1", "2026-11-20", "-1500.00", "MERALCO")]), link: &link, into: &snap)
        XCTAssertEqual(s.duplicatesSkipped, 1)
        XCTAssertEqual(s.inserted, 0)
        XCTAssertEqual(snap.transactions.count, 1)
        XCTAssertEqual(snap.transactions[0].externalID, "brankas:t1")
        // The next sync recognises it immediately.
        let again = BankSyncMerger.merge(response([tx("t1", "2026-11-20", "-1500.00", "MERALCO")]), link: &link, into: &snap)
        XCTAssertEqual(again.inserted + again.duplicatesSkipped, 0)
        XCTAssertEqual(snap.transactions.count, 1)
    }

    func testCategorizer() {
        XCTAssertEqual(BankCategorizer.categorize(description: "INSTAPAY TRANSFER TO MAYA", providerCategory: nil, amount: -500).isTransfer, true)
        XCTAssertEqual(BankCategorizer.categorize(description: "Something", providerCategory: nil, amount: 10).category, "Income")
        XCTAssertEqual(BankCategorizer.categorize(description: "Something", providerCategory: nil, amount: -10).category, "Others")
        XCTAssertEqual(BankCategorizer.categorize(description: "INTEREST ADJ", providerCategory: nil, amount: -10).category, "Others")
    }

    func testWireFormatDecodes() throws {
        let json = """
        {"linkID":"l","status":"active","institutionName":"BPI","syncedAt":"2026-11-27T10:00:00Z",
         "accounts":[{"id":"a","name":"Savings","kind":"savings","currency":"PHP","balance":"100.00","mask":"9999"}],
         "transactions":[{"id":"t","accountID":"a","date":"2026-11-26","amount":"-12.50","currency":"PHP","description":"X","pending":false}]}
        """
        let r = try JSONDecoder().decode(SyncResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.accounts[0].accountKind, .savings)
        XCTAssertEqual(r.transactions[0].amount, "-12.50")
        XCTAssertNil(r.warnings)
    }
}

final class SampleWalletTests: XCTestCase {
    func testSampleImportsAndForecasts() throws {
        let tz = TimeZone(identifier: "Asia/Manila")!
        let last = CivilDate(year: 2026, month: 11, day: 27)
        let csv = SampleWallet.csv(endingOn: last, timeZone: tz)
        XCTAssertEqual(csv, SampleWallet.csv(endingOn: last, timeZone: tz), "deterministic")
        let r = try WalletCSVImporter.importText(csv, options: WalletImportOptions(timeZone: tz))
        XCTAssertEqual(r.skipped.count, 0)
        XCTAssertGreaterThan(r.records.count, 700)
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        let m = LedgerMerger.mergeImport(r, into: &snap, importID: "sample")
        XCTAssertEqual(Set(m.newAccounts), ["Everyday Wallet", "Cash", "Savings Bank", "Rewards Card"])
        let clock = DayClock(timeZone: tz)
        XCTAssertEqual(clock.civil(for: r.lastDate!), last)
        SampleWallet.applySampleOpeningBalances(&snap)
        for a in snap.accounts where !a.kind.isLiability {
            // The running balance never dips below zero once the sample opening balance is applied.
            var running = a.openingBalance
            var lowest = running
            for t in snap.transactions.filter({ $0.accountID == a.id }).sorted(by: { $0.date < $1.date }) {
                running += t.amount
                lowest = min(lowest, running)
            }
            XCTAssertGreaterThanOrEqual(lowest, 0, a.name)
            XCTAssertEqual(LedgerMerger.balances(snap)[a.id], running, a.name)
        }
        let report = AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: clock.noon(last.dayNumber))
        XCTAssertGreaterThan(report.last30SavingsRate ?? -1, 0, "sample saves money")
        let f = try XCTUnwrap(ForecastEngine.run(snapshot: snap, request: ForecastRequest(scope: .netWorth, horizonDays: 90)))
        XCTAssertTrue(f.consensus.converged)
        XCTAssertGreaterThanOrEqual(f.streams.count, 3)
        XCTAssertTrue(f.streams.contains { $0.category == "Rent" })
    }
}
