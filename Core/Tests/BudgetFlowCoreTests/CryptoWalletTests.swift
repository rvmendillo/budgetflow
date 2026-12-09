import XCTest
@testable import BudgetFlowCore

final class CryptoWalletTests: XCTestCase {
    func testWalletTotalsReplaceSpotTotal() {
        let rows: [[String: Any]] = [
            ["walletName": "Spot", "balance": "100.5", "activate": true],
            ["walletName": "Funding", "balance": "20", "activate": true],
            ["walletName": "Earn", "balance": "0", "activate": true],
            ["balance": "9"],
        ]
        let w = BinanceClient.parseWalletBalances(rows)
        XCTAssertEqual(w, ["Spot": 100.5, "Funding": 20])
        let spot = BinanceClient.value([CryptoHolding(asset: "BTC", quantity: 1, fromExchange: true)], prices: ["BTC": 100], usdtRate: 58)
        let v = BinanceClient.withWallets(spot, walletsUSDT: w, manualValue: 10)
        XCTAssertEqual(v.total, 120.5 * 58 + 10, accuracy: 1e-6)
        XCTAssertEqual(v.wallets.first?.asset, "Spot")
        XCTAssertEqual(BinanceClient.withWallets(spot, walletsUSDT: [:], manualValue: 10).total, spot.total)
    }
}

final class LiquidCryptoTests: XCTestCase {
    func testStablecoinsCountAsLiquid() {
        var snap = LedgerSnapshot()
        snap.settings.referenceCurrency = "PHP"
        snap.accounts = [FinanceAccount(id: "bn", name: "Binance", kind: .crypto, currency: "PHP")]
        let holdings = [CryptoHolding(asset: "USDT", quantity: 100), CryptoHolding(asset: "USDC", quantity: 50), CryptoHolding(asset: "BTC", quantity: 0.01)]
        let valuation = BinanceClient.value(holdings, prices: ["USDT": 1, "USDC": 1, "BTC": 90_000], usdtRate: 58)
        BinanceClient.apply(valuation, holdings: holdings, accountID: "bn", into: &snap)
        XCTAssertEqual(AnalyticsEngine.liquidCrypto(snap), 150 * 58, accuracy: 1)
        XCTAssertEqual(AnalyticsEngine.report(snapshot: snap).liquid, 150 * 58, accuracy: 1)

        snap.settings.liquidCryptoAssets = ["USDT"]
        XCTAssertEqual(AnalyticsEngine.liquidCrypto(snap), 100 * 58, accuracy: 1)

        // A Wallet sync zeroing the account balance must not drop the stablecoins.
        snap.accounts[0].reconciliation = Reconciliation(balance: 0, asOf: Date(), source: .bank)
        XCTAssertEqual(AnalyticsEngine.liquidCrypto(snap), 100 * 58, accuracy: 1)

        // Never more than the exchange's own total.
        snap.settings.cryptoValueTotal = 1000
        XCTAssertEqual(AnalyticsEngine.liquidCrypto(snap), 1000, accuracy: 1e-9)

        snap.settings.cryptoHoldings = [CryptoHolding(asset: "BTC", quantity: 1)]
        XCTAssertNotNil(AnalyticsEngine.liquidCryptoDetail(snap).reason)
    }
}

final class BinanceAllWalletsTests: XCTestCase {
    func testFundingAndEarnMerge() {
        let funding = BinanceClient.parseFunding([["asset": "USDT", "free": "20", "locked": "0", "freeze": "5", "withdrawing": "0"]])
        let flex = BinanceClient.parseEarn(["rows": [["asset": "USDC", "totalAmount": "30.5"]], "total": 1], amountKey: "totalAmount")
        let locked = BinanceClient.parseEarn(["rows": [["asset": "USDT", "amount": "10"]]], amountKey: "amount")
        let spot = [CryptoHolding(asset: "USDT", quantity: 1, fromExchange: true), CryptoHolding(asset: "LDUSDC", quantity: 30.5, fromExchange: true),
                    CryptoHolding(asset: "LDO", quantity: 2, fromExchange: true)]
        let merged = Dictionary(uniqueKeysWithValues: BinanceClient.mergeHoldings(spot: spot, extra: funding + flex + locked, earnRead: true).map { ($0.asset, $0.quantity) })
        XCTAssertEqual(merged["USDT"], 36)
        XCTAssertEqual(merged["USDC"], 30.5, "LD share dropped, Earn position counted once")
        XCTAssertEqual(merged["LDO"], 2, "Lido is a real coin")
        let fallback = Dictionary(uniqueKeysWithValues: BinanceClient.mergeHoldings(spot: spot, extra: funding, earnRead: false).map { ($0.asset, $0.quantity) })
        XCTAssertEqual(fallback["USDC"], 30.5, "without Earn access the LD share stands in")
    }
}
