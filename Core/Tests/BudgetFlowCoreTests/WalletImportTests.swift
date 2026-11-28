import XCTest
@testable import BudgetFlowCore

final class WalletImportTests: XCTestCase {
    let options = WalletImportOptions(timeZone: SyntheticWallet.timeZone)

    func importSynthetic(_ w: SyntheticWallet = .make(), lineEnding: String = "\n") throws -> WalletImportResult {
        try WalletCSVImporter.importText(w.csv(lineEnding: lineEnding), options: options)
    }

    func testParsesEveryRecordExactly() throws {
        let w = SyntheticWallet.make()
        let r = try importSynthetic(w)
        XCTAssertEqual(r.formatName, "Wallet by BudgetBakers")
        XCTAssertEqual(r.delimiter, ";")
        XCTAssertEqual(r.records.count, w.records.count)
        XCTAssertEqual(r.skipped.count, 0)
        XCTAssertEqual(r.referenceCurrency, "PHP")
        XCTAssertEqual(r.records.reduce(Decimal(0)) { $0 + $1.refAmount }, w.totalRef)
        // Record-by-record equality (order preserved).
        for (a, b) in zip(r.records, w.records) {
            XCTAssertEqual(a.accountName, b.account)
            XCTAssertEqual(a.amount, b.amount)
            XCTAssertEqual(a.refAmount, b.ref)
            XCTAssertEqual(a.category, b.category)
            XCTAssertEqual(a.note, b.note)
            XCTAssertEqual(a.labels, b.labels)
            XCTAssertEqual(a.isTransfer, b.transfer)
            XCTAssertEqual(a.date.timeIntervalSince1970, b.date.timeIntervalSince1970, accuracy: 0.0005)
        }
        XCTAssertEqual(Set(r.records.map(\.identity)).count, r.records.count, "identities must be unique")
    }

    func testCRLFExportIsIdentical() throws {
        let a = try importSynthetic(lineEnding: "\n")
        let b = try importSynthetic(lineEnding: "\r\n")
        XCTAssertEqual(a.records, b.records)
    }

    func testFlagsOutlierExchangeRate() throws {
        let r = try importSynthetic()
        let flagged = r.records.filter(\.fxWarning)
        XCTAssertEqual(flagged.count, 1)
        XCTAssertEqual(flagged.first?.note, "rate typo")
        XCTAssertTrue(r.warnings.contains { $0.contains("exchange rate") })

        var repair = options
        repair.fxRepair = .useMedianRate
        let fixed = try WalletCSVImporter.importText(SyntheticWallet.make().csv(), options: repair)
        let rec = fixed.records.first { $0.note == "rate typo" }!
        XCTAssertEqual(rec.refAmount, Decimal(-11_200)) // 200 USD × 56
    }

    func testMergeIsIdempotentAndPairsTransfers() throws {
        let r = try importSynthetic()
        var snap = LedgerSnapshot()
        let first = LedgerMerger.mergeImport(r, into: &snap, importID: "a")
        XCTAssertEqual(first.inserted, r.records.count)
        XCTAssertEqual(Set(first.newAccounts), ["Wallet Main", "Cash", "City Bank", "Card Gold", "Travel Cash"])
        XCTAssertEqual(snap.account(id: snap.accounts.first { $0.name == "Travel Cash" }!.id)?.currency, "USD")
        XCTAssertEqual(snap.accounts.first { $0.name == "Card Gold" }?.kind, .creditCard)
        XCTAssertEqual(snap.accounts.first { $0.name == "City Bank" }?.kind, .bank)
        XCTAssertEqual(snap.accounts.first { $0.name == "Cash" }?.kind, .cash)

        let second = LedgerMerger.mergeImport(r, into: &snap, importID: "b")
        XCTAssertEqual(second.inserted, 0)
        XCTAssertEqual(second.updated, 0)
        XCTAssertEqual(second.removed, 0)
        XCTAssertEqual(second.unchanged, r.records.count)
        XCTAssertEqual(snap.transactions.count, r.records.count)

        let transfers = snap.transactions.filter(\.isTransfer)
        XCTAssertEqual(transfers.count, 52)
        XCTAssertEqual(transfers.filter { $0.flowClass == .internalTransfer }.count, 48)
        XCTAssertEqual(transfers.filter { $0.flowClass == .externalTransfer }.count, 4)
        XCTAssertTrue(transfers.filter { $0.flowClass == .externalTransfer }.allSatisfy { $0.note == "From untracked savings" })
        // Every pair joins two different accounts with opposite signs.
        let pairs = Dictionary(grouping: transfers.filter { $0.transferPairID != nil }, by: { $0.transferPairID! })
        XCTAssertEqual(pairs.count, 24)
        for (_, legs) in pairs {
            XCTAssertEqual(legs.count, 2)
            XCTAssertNotEqual(legs[0].accountID, legs[1].accountID)
            XCTAssertEqual(legs[0].refAmount + legs[1].refAmount, 0)
        }
    }

    func testEditsUpdateAndDeletionsSync() throws {
        var w = SyntheticWallet.make()
        var snap = LedgerSnapshot()
        _ = LedgerMerger.mergeImport(try importSynthetic(w), into: &snap, importID: "a")
        let total = snap.transactions.count

        // Edit a category (same identity) and change an amount (new identity) in "Wallet".
        let catIndex = w.records.firstIndex { $0.category == "Internet" }!
        w.records[catIndex].category = "Telephony, mobile phone"
        let amtIndex = w.records.firstIndex { $0.category == "Groceries" }!
        w.records[amtIndex].amount -= 1
        w.records[amtIndex].ref -= 1
        // Delete one record.
        let removed = w.records.remove(at: w.records.firstIndex { $0.category == "Rent" }!)

        let s = LedgerMerger.mergeImport(try importSynthetic(w), into: &snap, importID: "b")
        XCTAssertEqual(s.updated, 1)
        XCTAssertEqual(s.inserted, 1)
        XCTAssertEqual(s.removed, 2) // the deleted rent + the old version of the edited grocery
        XCTAssertEqual(snap.transactions.count, total - 1)
        XCTAssertFalse(snap.transactions.contains { $0.note == removed.note && $0.date == removed.date })
        XCTAssertEqual(snap.transactions.filter { $0.category == "Telephony, mobile phone" }.count, 1)
    }

    func testPartialExportDoesNotDeleteOutsideItsRange() throws {
        let full = SyntheticWallet.make()
        var snap = LedgerSnapshot()
        _ = LedgerMerger.mergeImport(try importSynthetic(full), into: &snap, importID: "a")
        var december = full
        december.records = full.records.filter { SyntheticWallet.isoFormatter.string(from: $0.date) >= "2025-12-01" }
        let s = LedgerMerger.mergeImport(try importSynthetic(december), into: &snap, importID: "b")
        XCTAssertEqual(s.removed, 0)
        XCTAssertEqual(s.inserted, 0)
        XCTAssertEqual(snap.transactions.count, full.records.count)
    }

    func testBalancesAndReconciliation() throws {
        var snap = LedgerSnapshot()
        let w = SyntheticWallet.make()
        _ = LedgerMerger.mergeImport(try importSynthetic(w), into: &snap, importID: "a")
        let balances = LedgerMerger.balances(snap)
        let mainID = snap.accounts.first { $0.name == "Wallet Main" }!.id
        let expectedMain = w.records.filter { $0.account == "Wallet Main" }.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(balances[mainID], expectedMain)

        // Reconcile: the user says the account held 50,000 at the end.
        let idx = snap.accounts.firstIndex { $0.id == mainID }!
        let end = w.records.map(\.date).max()!
        snap.accounts[idx].reconciliation = Reconciliation(balance: 50_000, asOf: end, source: .manual)
        XCTAssertEqual(LedgerMerger.balances(snap)[mainID], 50_000)
        // A record added after the reconciliation moves the balance.
        snap.transactions.append(LedgerTransaction(id: "m1", accountID: mainID, date: end.addingTimeInterval(60), amount: -100,
                                                   currency: "PHP", refAmount: -100, category: "Others", source: .manual))
        XCTAssertEqual(LedgerMerger.balances(snap)[mainID], 49_900)

        // USD account converts with its median rate (56), ignoring the flagged record's rate.
        let usdID = snap.accounts.first { $0.name == "Travel Cash" }!.id
        let usdNative = LedgerMerger.balances(snap)[usdID]!
        XCTAssertEqual(usdNative, Decimal(string: "-393.75")!)
        XCTAssertEqual(LedgerMerger.referenceBalances(snap)[usdID]!, -393.75 * 56, accuracy: 0.001)

        // Cash dips below zero (no opening balance in the export): suggest one.
        let cash = snap.accounts.first { $0.name == "Cash" }!
        let suggested = LedgerMerger.suggestedOpening(for: cash, transactions: snap.transactions, referenceCurrency: "PHP")!
        let cashTotal = w.records.filter { $0.account == "Cash" }.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(suggested, -cashTotal) // only expenses → the minimum is the final balance
    }

    func testGenericBankCSVWithDebitCreditColumns() throws {
        let csv = """
        Posting Date,Description,Debit,Credit,Balance
        11/03/2026,ATM WITHDRAWAL,"2,000.00",,10000.00
        11/05/2026,PAYROLL,,"24,850.50",34850.50
        13/05/2026,Bad row,abc,,0
        """
        let r = try WalletCSVImporter.importText(csv, options: WalletImportOptions(timeZone: SyntheticWallet.timeZone, defaultCurrency: "PHP"))
        XCTAssertEqual(r.formatName, "Generic CSV")
        XCTAssertEqual(r.records.count, 2)
        XCTAssertEqual(r.records[0].amount, Decimal(-2000))
        XCTAssertEqual(r.records[1].amount, Decimal(string: "24850.50")!)
        XCTAssertEqual(r.records[0].note, "ATM WITHDRAWAL")
        XCTAssertEqual(r.skipped.count, 1)
        // Day-first evidence ("13/05/2026") flips the whole file to dd/MM.
        let clock = DayClock(timeZone: SyntheticWallet.timeZone)
        XCTAssertEqual(clock.civil(for: r.records[0].date), CivilDate(year: 2026, month: 3, day: 11))
    }

    func testMobileExportWithSignedAmounts() throws {
        let csv = """
        account,category,currency,amount,ref_currency_amount,type,payment_type,payment_type_local,note,date,gps_latitude,gps_longitude,gps_accuracy_in_meters,warranty_in_month,transfer,payee,labels,envelope_id,custom_category
        E-Wallet,Groceries,PHP,-642.75,-642.75,Expenses,CASH,Cash,,2026-11-25 15:21:09,,,,0,false,,,1000,
        E-Wallet,Income,PHP,1000,1000,Income,CASH,Cash,,2026-11-25 19:00:00,,,,0,false,,,5000,Side gig
        """
        let r = try WalletCSVImporter.importText(csv, options: WalletImportOptions(timeZone: SyntheticWallet.timeZone))
        XCTAssertEqual(r.records.count, 2)
        XCTAssertEqual(r.records[0].amount, Decimal(string: "-642.75")!)
        XCTAssertEqual(r.records[0].refAmount, Decimal(string: "-642.75")!)
        XCTAssertEqual(r.records[1].category, "Side gig") // custom_category overrides
        XCTAssertEqual(r.records[1].amount, 1000)
    }

    func testMissingColumnsAndEmptyFiles() {
        XCTAssertThrowsError(try WalletCSVImporter.importText("account;amount\nMaya;1\n")) { e in
            XCTAssertEqual(e as? CSVImportError, .missingDateColumn)
        }
        XCTAssertThrowsError(try WalletCSVImporter.importText("account;date\nMaya;2026-01-01\n")) { e in
            XCTAssertEqual(e as? CSVImportError, .missingAmountColumn)
        }
        XCTAssertThrowsError(try WalletCSVImporter.importText("date;amount\nnope;1\n")) { e in
            guard case .noValidRows(let skipped, _)? = e as? CSVImportError else { return XCTFail("\(e)") }
            XCTAssertEqual(skipped, 1)
        }
    }

    func testArchiveKeepsLocalCopyAndPipelineWritesReceipt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bf-archive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try ImportArchive(directory: dir)
        let source = dir.appendingPathComponent("..").appendingPathComponent("wallet_records \(UUID().uuidString).csv").standardizedFileURL
        let data = Data(SyntheticWallet.make().csv().utf8)
        try data.write(to: source)
        let stored = try archive.store(contentsOf: source)
        try FileManager.default.removeItem(at: source) // the original disappears…
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.url.path)) // …the local copy stays
        XCTAssertEqual(stored.sha256, SHA256Digest.hex(data))
        XCTAssertTrue(stored.storedFileName.hasSuffix(".csv"))
        XCTAssertFalse(stored.storedFileName.contains(" "))

        var snap = LedgerSnapshot()
        let result = try ImportPipeline.preview(stored, options: options)
        let outcome = ImportPipeline.commit(stored, result: result, into: &snap)
        XCTAssertEqual(outcome.receipt.inserted, result.records.count)
        XCTAssertEqual(snap.imports.count, 1)
        XCTAssertTrue(archive.exists(outcome.receipt))
        XCTAssertEqual(try Data(contentsOf: archive.url(forStoredFileName: outcome.receipt.storedFileName)), data)
        XCTAssertThrowsError(try archive.store(data: Data(), originalFileName: "empty.csv"))
    }
}
