import XCTest
@testable import BudgetFlowCore

final class WalletLiveTests: XCTestCase {
    let accountsJSON = """
    [{"id":"a1","name":"Maya","accountType":"SavingAccount","currencyCode":"PHP","balance":{"currentBalance":1500.5,"currencyCode":"PHP"}},
     {"id":"a2","name":"Card","accountType":"CreditCard","currencyCode":"PHP","balance":{"currentBalance":-300,"creditLimit":10000}},
     {"id":"a3","name":"Binance","accountType":"Investment","isInvestmentAccount":true,"currencyCode":"USD","balance":{"currentBalance":10}}]
    """
    let recordsJSON = """
    [{"id":"r1","accountId":"a1","amount":{"currencyCode":"PHP","value":-100},"convertedAmount":{"value":-100,"currencyCode":"PHP"},
      "recordDate":"2026-11-28T03:00:00.000Z","category":{"name":"Groceries"},"labels":[{"name":"Family"}],"transfer":null,"recordState":"cleared"},
     {"id":"r2","accountId":"a1","amount":{"currencyCode":"PHP","value":-50},"recordDate":"2026-11-28T04:00:00Z","transfer":{"type":"paired","transferId":"t1"}},
     {"id":"r3","accountId":"a2","amount":{"currencyCode":"PHP","value":50},"recordDate":"2026-11-28T04:00:00Z","transfer":{"type":"paired","transferId":"t1"}},
     {"id":"r4","accountId":"a3","amount":{"currencyCode":"USD","value":2},"convertedAmount":{"value":115.5,"currencyCode":"PHP"},"recordDate":"2026-11-27T04:00:00Z","category":{"name":"Interests, dividends"}}]
    """

    func decode() throws -> ([WalletLiveAccount], [WalletLiveRecord]) {
        (try JSONDecoder().decode([WalletLiveAccount].self, from: Data(accountsJSON.utf8)),
         try JSONDecoder().decode([WalletLiveRecord].self, from: Data(recordsJSON.utf8)))
    }

    func testMergeMirrorsWalletAndReplacesCSV() throws {
        let (accounts, records) = try decode()
        var snap = LedgerSnapshot()
        // An earlier CSV import of the same account and a manual record.
        snap.accounts = [FinanceAccount(id: "csv-maya", name: "Maya", kind: .eWallet, currency: "PHP")]
        snap.transactions = [
            LedgerTransaction(id: "w-1", accountID: "csv-maya", date: Date(), amount: -100, currency: "PHP", refAmount: -100, category: "Groceries", source: .walletCSV),
            LedgerTransaction(id: "man-1", accountID: "csv-maya", date: Date(), amount: -5, currency: "PHP", refAmount: -5, category: "Others", source: .manual)
        ]
        let s = WalletLiveMerger.merge(accounts: accounts, records: records, baseCurrency: "PHP", into: &snap)
        XCTAssertEqual(s.accounts, 3)
        XCTAssertEqual(s.records, 4)
        XCTAssertEqual(s.replacedCSVRecords, 1)
        XCTAssertEqual(snap.accounts.count, 3)
        XCTAssertEqual(snap.accounts.first { $0.name == "Maya" }?.id, "csv-maya") // matched by name, kept its id
        XCTAssertEqual(snap.accounts.first { $0.name == "Card" }?.kind, .creditCard)
        XCTAssertEqual(snap.accounts.first { $0.name == "Binance" }?.kind, .crypto)
        XCTAssertFalse(snap.transactions.contains { $0.source == .walletCSV })
        XCTAssertTrue(snap.transactions.contains { $0.id == "man-1" })
        // Balances come from Wallet, not from summing records.
        let b = LedgerMerger.balances(snap)
        XCTAssertEqual(b["csv-maya"], Decimal(string: "1500.5"))
        XCTAssertEqual(b["acct-wallet-a2"], -300)
        let usd = snap.transactions.first { $0.id == "wl-r4" }!
        XCTAssertEqual(usd.amount, 2); XCTAssertEqual(usd.refAmount, Decimal(string: "115.5"))
        let pair = snap.transactions.filter { $0.transferPairID == "t1" }
        XCTAssertEqual(pair.count, 2)
        XCTAssertTrue(pair.allSatisfy { $0.flowClass == .internalTransfer })
        XCTAssertEqual(snap.transactions.first { $0.id == "wl-r1" }?.labels, ["Family"])

        // A balance the user pinned by hand survives the next sync.
        let cardIdx = snap.accounts.firstIndex { $0.name == "Card" }!
        snap.accounts[cardIdx].reconciliation = Reconciliation(balance: -999, asOf: Date(), source: .manual)

        // Re-sync after a deletion in Wallet: the record disappears, nothing duplicates.
        let again = WalletLiveMerger.merge(accounts: accounts, records: Array(records.dropFirst()), baseCurrency: "PHP", into: &snap)
        XCTAssertEqual(again.removed, 1)
        XCTAssertEqual(snap.transactions.filter { $0.source == .bank }.count, 3)
        XCTAssertEqual(LedgerMerger.balances(snap)["acct-wallet-a2"], -999)
        // USD account converts at Wallet's own rate from its latest record (115.5 / 2).
        XCTAssertEqual(LedgerMerger.referenceBalances(snap)["acct-wallet-a3"]!, 10 * 57.75, accuracy: 1e-9)
    }

    func testParsesJSONRPCAndSSE() throws {
        let plain = Data(#"{"jsonrpc":"2.0","id":1,"result":{"structuredContent":{"total":3}}}"#.utf8)
        XCTAssertEqual(try WalletLiveClient.structuredContent(from: plain)["total"] as? Int, 3)
        let sse = Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"total\\\":5}\"}]}}\n\n".utf8)
        XCTAssertEqual(try WalletLiveClient.structuredContent(from: sse)["total"] as? Int, 5)
        let err = Data(#"{"jsonrpc":"2.0","id":1,"result":{"isError":true,"content":[{"type":"text","text":"scope missing"}]}}"#.utf8)
        XCTAssertThrowsError(try WalletLiveClient.structuredContent(from: err))
    }

    /// Live check against the real Wallet account: BUDGETFLOW_WALLET_TOKEN=… swift test --filter WalletLiveTests
    func testLiveWallet() async throws {
        guard let token = ProcessInfo.processInfo.environment["BUDGETFLOW_WALLET_TOKEN"] else { throw XCTSkip("no token") }
        let client = WalletLiveClient(token: token)
        let accounts = try await client.accounts()
        let records = try await client.records()
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        let s = WalletLiveMerger.merge(accounts: accounts, records: records, baseCurrency: "PHP", into: &snap)
        let b = LedgerMerger.balances(snap)
        for a in accounts {
            let ledger = snap.accounts.first { $0.bankAccountID == a.id }!
            XCTAssertEqual(b[ledger.id]!.doubleValue, a.balance?.currentBalance ?? 0, accuracy: 0.01, a.name)
        }
        let f = try XCTUnwrap(ForecastEngine.run(snapshot: snap, request: ForecastRequest(scope: .netWorth, horizonDays: 90)))
        print("LIVE accounts", s.accounts, "records", s.records, "netWorth", Int(f.startBalance), "90d", Int(f.points.last!.center),
              "[\(Int(f.points.last!.lower)), \(Int(f.points.last!.upper))]", "warnings", f.warnings)
    }
}
