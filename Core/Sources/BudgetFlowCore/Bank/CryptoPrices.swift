import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A coin balance to value at live prices.
public struct CryptoHolding: Codable, Hashable, Identifiable, Sendable {
    public var id: String { asset }
    public var asset: String
    public var quantity: Double
    /// true when the quantity came from the Binance API (refreshed each sync); false when typed in by hand.
    public var fromExchange: Bool

    public init(asset: String, quantity: Double, fromExchange: Bool = false) {
        self.asset = asset.uppercased()
        self.quantity = quantity
        self.fromExchange = fromExchange
    }
}

public struct CryptoValuation: Sendable {
    public struct Line: Hashable, Sendable {
        public var asset: String
        public var quantity: Double
        public var priceUSDT: Double
        public var value: Double
    }
    public var lines: [Line]
    public var unpriced: [String]
    public var usdtRate: Double
    public var total: Double
    public var asOf: Date
    /// Value per Binance wallet (Spot, Funding, Earn, Futures…) in the fiat currency, when the key allows reading them.
    public var wallets: [Line] = []
}

public enum HMAC {
    /// HMAC-SHA256 (RFC 2104) on top of the portable SHA-256.
    public static func sha256(key: [UInt8], message: [UInt8]) -> [UInt8] {
        var k = key.count > 64 ? SHA256Digest.hash(Data(key)) : key
        k += [UInt8](repeating: 0, count: 64 - k.count)
        var inner = SHA256Digest()
        inner.update(k.map { $0 ^ 0x36 } + message)
        let innerHash = inner.finalize()
        var outer = SHA256Digest()
        outer.update(k.map { $0 ^ 0x5c } + innerHash)
        return outer.finalize()
    }

    public static func sha256Hex(key: String, message: String) -> String {
        SHA256Digest.hexString(sha256(key: Array(key.utf8), message: Array(message.utf8)))
    }
}

public enum CryptoError: Error, LocalizedError, Sendable {
    case http(Int, String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .http(let c, let m): return "Price service returned HTTP \(c). \(m)"
        case .badResponse(let m): return "Unexpected price data: \(m)"
        }
    }
}

/// Binance spot prices (public) and balances (read-only API key), plus USDT → fiat rate.
public struct BinanceClient: Sendable {
    public static let stablecoins: Set<String> = ["USDT", "USDC", "FDUSD", "BUSD", "TUSD", "DAI"]
    /// api.binance.com is blocked in some regions; data-api.binance.vision serves the same public market data.
    public var priceHosts = ["https://api.binance.com", "https://data-api.binance.vision"]
    public var apiKey: String?
    public var apiSecret: String?

    public init(apiKey: String? = nil, apiSecret: String? = nil) {
        self.apiKey = apiKey
        self.apiSecret = apiSecret
    }

    func get(_ url: URL, headers: [String: String] = [:], method: String = "GET") async throws -> Any {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw CryptoError.http(status, String(data: data.prefix(200), encoding: .utf8) ?? "") }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// USDT prices for each asset (stablecoins = 1). Assets without a USDT market are omitted.
    public func pricesUSDT(_ assets: [String]) async throws -> [String: Double] {
        var out: [String: Double] = [:]
        let wanted = Set(assets.map { $0.uppercased() })
        for s in wanted where BinanceClient.stablecoins.contains(s) { out[s] = 1 }
        let symbols = wanted.subtracting(BinanceClient.stablecoins).sorted().map { "\($0)USDT" }
        guard !symbols.isEmpty else { return out }
        var lastError: Error?
        for host in priceHosts {
            do {
                // Without a symbol filter, unknown symbols cannot fail the whole request.
                let all = try await get(URL(string: "\(host)/api/v3/ticker/price")!)
                guard let rows = all as? [[String: Any]] else { throw CryptoError.badResponse("ticker") }
                let want = Set(symbols)
                for r in rows {
                    guard let sym = r["symbol"] as? String, want.contains(sym), let p = Double(r["price"] as? String ?? "") else { continue }
                    out[String(sym.dropLast(4))] = p
                }
                return out
            } catch { lastError = error }
        }
        throw lastError ?? CryptoError.badResponse("no host")
    }

    /// Daily closing prices in USDT (oldest first) from public klines; no key needed.
    public func dailyCloses(asset: String, days: Int = 365) async throws -> [Double] {
        let sym = "\(asset.uppercased())USDT"
        var lastError: Error?
        for host in priceHosts {
            do {
                let obj = try await get(URL(string: "\(host)/api/v3/klines?symbol=\(sym)&interval=1d&limit=\(min(1000, max(2, days)))")!)
                return BinanceClient.parseKlines(obj)
            } catch { lastError = error }
        }
        throw lastError ?? CryptoError.badResponse("no host")
    }

    /// Close price (index 4) of each kline row.
    public static func parseKlines(_ obj: Any) -> [Double] {
        guard let rows = obj as? [[Any]] else { return [] }
        return rows.compactMap { r in
            guard r.count > 4 else { return nil }
            if let s = r[4] as? String { return Double(s) }
            return r[4] as? Double
        }
    }

    /// Fiat value of 1 USDT (e.g. PHP), from CoinGecko — Binance has no PHP spot market.
    public func usdtRate(fiat: String) async throws -> Double {
        let code = fiat.lowercased()
        if code == "usd" { return 1 }
        let obj = try await get(URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=tether&vs_currencies=\(code)")!)
        guard let rate = ((obj as? [String: Any])?["tether"] as? [String: Any])?[code] as? Double, rate > 0 else {
            throw CryptoError.badResponse("USDT/\(fiat.uppercased())")
        }
        return rate
    }

    /// Spot balances (free + locked) via a read-only API key; dust below 1e-8 is dropped.
    public func spotBalances(now: Date = Date(), keepEarnPrefix: Bool = false) async throws -> [CryptoHolding] {
        guard let key = apiKey, let secret = apiSecret, !key.isEmpty, !secret.isEmpty else { return [] }
        let query = "omitZeroBalances=true&recvWindow=10000&timestamp=\(Int64(now.timeIntervalSince1970 * 1000))"
        let signature = HMAC.sha256Hex(key: secret, message: query)
        let obj = try await get(URL(string: "https://api.binance.com/api/v3/account?\(query)&signature=\(signature)")!, headers: ["X-MBX-APIKEY": key])
        guard let balances = (obj as? [String: Any])?["balances"] as? [[String: Any]] else { throw CryptoError.badResponse("account") }
        return balances.compactMap { b in
            guard let asset = b["asset"] as? String else { return nil }
            let qty = (Double(b["free"] as? String ?? "") ?? 0) + (Double(b["locked"] as? String ?? "") ?? 0)
            // Binance Simple Earn positions show as LD<asset> in spot; count them as the underlying coin.
            let name = !keepEarnPrefix && BinanceClient.isEarnShare(asset) ? String(asset.dropFirst(2)) : asset
            return qty > 1e-8 ? CryptoHolding(asset: name, quantity: qty, fromExchange: true) : nil
        }
    }

    /// Funding, Simple Earn (flexible + locked) and spot, merged per coin. Earn shows in spot as LD<coin>,
    /// so those spot rows are dropped when the Earn positions were read directly.
    public func allBalances(now: Date = Date()) async throws -> [CryptoHolding] {
        let spot = try await spotBalances(now: now, keepEarnPrefix: true)
        var extra: [CryptoHolding] = []
        if let rows = try? await signedGet("/sapi/v1/asset/get-funding-asset", now: now, method: "POST") as? [[String: Any]] {
            extra += BinanceClient.parseFunding(rows)
        }
        var earnRead = false
        if let obj = try? await signedGet("/sapi/v1/simple-earn/flexible/position", params: "size=100", now: now) {
            extra += BinanceClient.parseEarn(obj, amountKey: "totalAmount"); earnRead = true
        }
        if let obj = try? await signedGet("/sapi/v1/simple-earn/locked/position", params: "size=100", now: now) {
            extra += BinanceClient.parseEarn(obj, amountKey: "amount")
        }
        return BinanceClient.mergeHoldings(spot: spot, extra: extra, earnRead: earnRead)
    }

    /// "LDUSDT" = Simple Earn share of USDT. Real coins starting with LD (Lido's LDO) are not.
    public static func isEarnShare(_ asset: String) -> Bool {
        asset.hasPrefix("LD") && asset.count > 3 && !["LDO"].contains(asset)
    }

    public static func parseFunding(_ rows: [[String: Any]]) -> [CryptoHolding] {
        rows.compactMap { r in
            guard let asset = r["asset"] as? String else { return nil }
            let qty = ["free", "locked", "freeze", "withdrawing"].reduce(0.0) { $0 + (Double(r[$1] as? String ?? "") ?? 0) }
            return qty > 1e-8 ? CryptoHolding(asset: asset, quantity: qty, fromExchange: true) : nil
        }
    }

    public static func parseEarn(_ obj: Any, amountKey: String) -> [CryptoHolding] {
        guard let rows = (obj as? [String: Any])?["rows"] as? [[String: Any]] else { return [] }
        return rows.compactMap { r in
            guard let asset = r["asset"] as? String else { return nil }
            let qty = Double(r[amountKey] as? String ?? "") ?? (r[amountKey] as? Double ?? 0)
            return qty > 1e-8 ? CryptoHolding(asset: asset, quantity: qty, fromExchange: true) : nil
        }
    }

    /// Merges per coin. Spot "LD" rows are Earn shares: dropped if Earn was read directly, else renamed to the coin.
    public static func mergeHoldings(spot: [CryptoHolding], extra: [CryptoHolding], earnRead: Bool) -> [CryptoHolding] {
        var merged: [String: Double] = [:]
        for h in spot {
            if isEarnShare(h.asset) {
                if earnRead { continue }
                merged[String(h.asset.dropFirst(2)), default: 0] += h.quantity
            } else {
                merged[h.asset, default: 0] += h.quantity
            }
        }
        for h in extra { merged[h.asset, default: 0] += h.quantity }
        return merged.sorted { $0.key < $1.key }.map { CryptoHolding(asset: $0.key, quantity: $0.value, fromExchange: true) }
    }

    func signedGet(_ path: String, params: String = "", now: Date, method: String = "GET") async throws -> Any {
        guard let key = apiKey, let secret = apiSecret, !key.isEmpty, !secret.isEmpty else { throw CryptoError.badResponse("no API key") }
        let query = (params.isEmpty ? "" : params + "&") + "recvWindow=10000&timestamp=\(Int64(now.timeIntervalSince1970 * 1000))"
        let signature = HMAC.sha256Hex(key: secret, message: query)
        return try await get(URL(string: "https://api.binance.com\(path)?\(query)&signature=\(signature)")!, headers: ["X-MBX-APIKEY": key], method: method)
    }

    /// Value of every Binance wallet in USDT — the same totals the Binance app sums into its estimated balance.
    public func walletBalancesUSDT(now: Date = Date()) async throws -> [String: Double] {
        let obj = try await signedGet("/sapi/v1/asset/wallet/balance", params: "quoteAsset=USDT", now: now)
        guard let rows = obj as? [[String: Any]] else { throw CryptoError.badResponse("wallet balance") }
        return BinanceClient.parseWalletBalances(rows)
    }

    public static func parseWalletBalances(_ rows: [[String: Any]]) -> [String: Double] {
        var out: [String: Double] = [:]
        for r in rows {
            guard let name = r["walletName"] as? String else { continue }
            let v = Double(r["balance"] as? String ?? "") ?? (r["balance"] as? Double ?? 0)
            if v > 0 { out[name, default: 0] += v }
        }
        return out
    }

    /// Replaces the spot-only total with the all-wallet total; manual holdings are added on top.
    public static func withWallets(_ v: CryptoValuation, walletsUSDT: [String: Double], manualValue: Double) -> CryptoValuation {
        guard !walletsUSDT.isEmpty else { return v }
        var out = v
        out.wallets = walletsUSDT.map { CryptoValuation.Line(asset: $0.key, quantity: 0, priceUSDT: 1, value: $0.value * v.usdtRate) }
            .sorted { $0.value > $1.value }
        out.total = out.wallets.reduce(0) { $0 + $1.value } + manualValue
        return out
    }

    /// Writes a valuation into the ledger: the crypto account's balance becomes the market value now.
    public static func apply(_ valuation: CryptoValuation, holdings: [CryptoHolding], accountID: String, into snapshot: inout LedgerSnapshot) {
        snapshot.settings.cryptoAccountID = accountID
        snapshot.settings.cryptoHoldings = holdings
        snapshot.settings.cryptoValuedAt = valuation.asOf
        snapshot.settings.cryptoUSDTRate = valuation.usdtRate
        snapshot.settings.cryptoValueTotal = valuation.total
        guard let i = snapshot.accounts.firstIndex(where: { $0.id == accountID }) else { return }
        let rate = LedgerMerger.referenceRate(for: snapshot.accounts[i], transactions: snapshot.transactions,
                                              referenceCurrency: snapshot.settings.referenceCurrency)
        let native = valuation.total / max(rate, 1e-9)
        snapshot.accounts[i].reconciliation = Reconciliation(balance: Decimal(native).rounded(scale: 2), asOf: valuation.asOf, source: .bank)
    }

    public static func value(_ holdings: [CryptoHolding], prices: [String: Double], usdtRate: Double, now: Date = Date()) -> CryptoValuation {
        var merged: [String: Double] = [:]
        for h in holdings { merged[h.asset, default: 0] += h.quantity }
        var lines: [CryptoValuation.Line] = []
        var unpriced: [String] = []
        for (asset, qty) in merged.sorted(by: { $0.key < $1.key }) {
            guard let p = prices[asset] else { unpriced.append(asset); continue }
            lines.append(.init(asset: asset, quantity: qty, priceUSDT: p, value: qty * p * usdtRate))
        }
        lines.sort { $0.value > $1.value }
        return CryptoValuation(lines: lines, unpriced: unpriced, usdtRate: usdtRate, total: lines.reduce(0) { $0 + $1.value }, asOf: now)
    }
}
