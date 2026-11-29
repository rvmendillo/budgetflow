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
