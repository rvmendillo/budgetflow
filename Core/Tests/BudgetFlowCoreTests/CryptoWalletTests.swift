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
        let balances = LedgerMerger.referenceBalances(snap)
        XCTAssertEqual(AnalyticsEngine.liquidCrypto(snap, balances: balances), 150 * 58, accuracy: 1)
        XCTAssertEqual(AnalyticsEngine.report(snapshot: snap).liquid, 150 * 58, accuracy: 1)

        snap.settings.liquidCryptoAssets = ["USDT"]
        XCTAssertEqual(AnalyticsEngine.liquidCrypto(snap, balances: balances), 100 * 58, accuracy: 1)

        // Never more than the account is worth.
        XCTAssertEqual(AnalyticsEngine.liquidCrypto(snap, balances: ["bn": 1000]), 1000, accuracy: 1e-9)
    }
}
