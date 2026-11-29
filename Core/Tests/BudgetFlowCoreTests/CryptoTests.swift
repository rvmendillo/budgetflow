import XCTest
@testable import BudgetFlowCore

final class CryptoTests: XCTestCase {
    func testHMACVectors() {
        // RFC 4231 test case 2
        XCTAssertEqual(HMAC.sha256Hex(key: "Jefe", message: "what do ya want for nothing?"),
                       "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        // Binance API documentation example signature
        XCTAssertEqual(HMAC.sha256Hex(key: "NhqPtmdSJYdKjVHjA7PZj4Mge3R5YNiP1e3UZjInClVN65XAbvqqM6A7H5fATj0j",
                                      message: "symbol=LTCBTC&side=BUY&type=LIMIT&timeInForce=GTC&quantity=1&price=0.1&recvWindow=5000&timestamp=1499827319559"),
                       "c8db56825ae71d6d79447849e617115f4a920fa2acdcab2b053c4b2838bd6b71")
        // Key longer than the 64-byte block is hashed first (RFC 4231 test case 6).
        XCTAssertEqual(SHA256Digest.hexString(HMAC.sha256(key: [UInt8](repeating: 0xaa, count: 131),
                                                          message: Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8))),
                       "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
    }

    func testValuationAndApply() {
        let holdings = [CryptoHolding(asset: "btc", quantity: 0.01), CryptoHolding(asset: "USDT", quantity: 100), CryptoHolding(asset: "BTC", quantity: 0.01),
                        CryptoHolding(asset: "NOPE", quantity: 5)]
        let v = BinanceClient.value(holdings, prices: ["BTC": 60_000, "USDT": 1], usdtRate: 58)
        XCTAssertEqual(v.lines.first?.asset, "BTC")
        XCTAssertEqual(v.lines.first!.quantity, 0.02, accuracy: 1e-12)
        XCTAssertEqual(v.total, (0.02 * 60_000 + 100) * 58, accuracy: 1e-6)
        XCTAssertEqual(v.unpriced, ["NOPE"])

        var snap = LedgerSnapshot()
        snap.accounts = [FinanceAccount(id: "bn", name: "Binance", kind: .crypto, currency: "PHP")]
        BinanceClient.apply(v, holdings: holdings, accountID: "bn", into: &snap)
        XCTAssertEqual(LedgerMerger.balances(snap)["bn"]!.doubleValue, v.total, accuracy: 0.01)
        // A later Wallet sync must not overwrite the market value.
        let acct = try! JSONDecoder().decode([WalletLiveAccount].self, from: Data(#"[{"id":"w1","name":"Binance","accountType":"Investment","isInvestmentAccount":true,"currencyCode":"PHP","balance":{"currentBalance":1}}]"#.utf8))
        _ = WalletLiveMerger.merge(accounts: acct, records: [], baseCurrency: "PHP", into: &snap)
        XCTAssertEqual(LedgerMerger.balances(snap)["bn"]!.doubleValue, v.total, accuracy: 0.01)
    }

    func testOldSettingsStillDecode() throws {
        let json = #"{"referenceCurrency":"PHP","forecastScope":{"netWorth":{}},"forecastHorizonDays":90,"lookbackDays":365}"#
        let s = try JSONDecoder().decode(LedgerSettings.self, from: Data(json.utf8))
        XCTAssertNil(s.cryptoHoldings)
    }

    func testLivePublicPrices() async throws {
        guard ProcessInfo.processInfo.environment["BUDGETFLOW_LIVE_PRICES"] != nil else { throw XCTSkip("network") }
        let c = BinanceClient()
        let p = try await c.pricesUSDT(["BTC", "ETH", "USDT"])
        XCTAssertGreaterThan(p["BTC"] ?? 0, 1000)
        XCTAssertEqual(p["USDT"], 1)
        let r = try await c.usdtRate(fiat: "PHP")
        XCTAssertGreaterThan(r, 30)
        print("LIVE BTC", p["BTC"]!, "USDT/PHP", r)
    }
}
