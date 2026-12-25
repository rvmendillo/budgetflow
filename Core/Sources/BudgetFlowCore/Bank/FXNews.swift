import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A news headline about the peso and the dollar.
public struct Headline: Codable, Hashable, Identifiable, Sendable {
    public var id: String { link.isEmpty ? title : link }
    public var title: String
    public var source: String
    public var link: String
    public var date: Date?

    public init(title: String, source: String, link: String, date: Date?) {
        self.title = title; self.source = source; self.link = link; self.date = date
    }
}

/// Everything the currency advisor reads from outside. Each part is optional: a source can fail on its own.
public struct FXInputs: Codable, Sendable {
    /// Official USD→PHP daily rates, oldest first.
    public var usdPHP: [Double]
    /// Daily average news tone (GDELT scale, about −10…+10), oldest first.
    public var newsTone: [Double]
    public var headlines: [Headline]
    /// PHP per 1 USDT (exchange price).
    public var usdtPHP: Double?
    /// USDC price in USDT (1 = on peg).
    public var usdcInUSDT: Double?
    /// Flexible earn rates in percent a year, when the user's Binance key is saved.
    public var apyUSDT: Double?
    public var apyUSDC: Double?
    /// Usual log change of USD/PHP over the next 30 days from today's calendar day (10-year average), and its usual swing.
    public var seasonalMove: Double?
    public var seasonalSwing: Double?
    /// Latest yearly consumer-price inflation in percent.
    public var inflationPH: Double?
    public var inflationUS: Double?
    public var fetchedAt: Date
    /// Sources that failed, in plain names.
    public var missing: [String]

    public init(usdPHP: [Double] = [], newsTone: [Double] = [], headlines: [Headline] = [], usdtPHP: Double? = nil,
                usdcInUSDT: Double? = nil, apyUSDT: Double? = nil, apyUSDC: Double? = nil,
                fetchedAt: Date = Date(), missing: [String] = []) {
        self.usdPHP = usdPHP; self.newsTone = newsTone; self.headlines = headlines; self.usdtPHP = usdtPHP
        self.usdcInUSDT = usdcInUSDT; self.apyUSDT = apyUSDT; self.apyUSDC = apyUSDC; self.fetchedAt = fetchedAt; self.missing = missing
    }
}

/// Free, keyless sources for the peso against the dollar. Requests carry only currency codes and public search words.
public struct FXNewsClient: Sendable {
    public var binance: BinanceClient

    public init(binance: BinanceClient = BinanceClient()) { self.binance = binance }

    static let gdeltQuery = "peso dollar sourcecountry:philippines"
    static let rssQuery = "peso dollar exchange rate"

    func fetch(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("BudgetFlow", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw CryptoError.http(status, "") }
        return data
    }

    public func load(now: Date = Date()) async -> FXInputs {
        var out = FXInputs(fetchedAt: now)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        let tenYears = Date(timeIntervalSince1970: now.timeIntervalSince1970 - 3_660 * 86_400)
        do {
            let d = try await fetch(URL(string: "https://api.frankfurter.dev/v1/\(f.string(from: tenYears))..?from=USD&to=PHP")!)
            let dated = try Self.parseFrankfurterDated(d)
            out.usdPHP = Array(dated.suffix(400).map(\.1))
            if let s = Self.seasonal(dated, now: now) { out.seasonalMove = s.move; out.seasonalSwing = s.swing }
        } catch { out.missing.append("exchange rates") }
        do {
            let d = try await fetch(URL(string: "https://api.worldbank.org/v2/country/PHL;USA/indicator/FP.CPI.TOTL.ZG?format=json&mrnev=1")!)
            let inf = try Self.parseWorldBank(d)
            out.inflationPH = inf["PHL"]; out.inflationUS = inf["USA"]
            if inf.count < 2 { out.missing.append("inflation") }
        } catch { out.missing.append("inflation") }

        var comps = URLComponents(string: "https://api.gdeltproject.org/api/v2/doc/doc")!
        comps.queryItems = [.init(name: "query", value: Self.gdeltQuery), .init(name: "mode", value: "timelinetone"),
                            .init(name: "timespan", value: "90d"), .init(name: "format", value: "json")]
        do { out.newsTone = try Self.parseGDELTTone(try await fetch(comps.url!)) } catch { out.missing.append("news mood") }

        var rss = URLComponents(string: "https://news.google.com/rss/search")!
        rss.queryItems = [.init(name: "q", value: Self.rssQuery), .init(name: "hl", value: "en-PH"),
                          .init(name: "gl", value: "PH"), .init(name: "ceid", value: "PH:en")]
        do { out.headlines = Array(Self.parseRSS(try await fetch(rss.url!)).prefix(5)) } catch { out.missing.append("headlines") }

        do { out.usdtPHP = try await binance.usdtRate(fiat: "PHP") } catch { out.missing.append("USDT price") }
        do {
            let ticker = try await binance.get(URL(string: "https://data-api.binance.vision/api/v3/ticker/price?symbol=USDCUSDT")!)
            out.usdcInUSDT = Double((ticker as? [String: Any])?["price"] as? String ?? "")
        } catch { out.missing.append("USDC price") }
        if binance.apiKey?.isEmpty == false {
            for asset in ["USDT", "USDC"] {
                if let obj = try? await binance.signedGet("/sapi/v1/simple-earn/flexible/list", params: "asset=\(asset)", now: now),
                   let apy = Self.parseEarnAPY(obj) {
                    if asset == "USDT" { out.apyUSDT = apy } else { out.apyUSDC = apy }
                } else {
                    out.missing.append("\(asset) earn rate")
                }
            }
        }
        return out
    }

    // MARK: Parsers (tested on fixtures)

    /// Frankfurter range response: {"rates": {"2026-01-02": {"PHP": 58.1}, …}} → values sorted by date.
    public static func parseFrankfurter(_ data: Data) throws -> [Double] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rates = obj["rates"] as? [String: Any] else { throw CryptoError.badResponse("frankfurter") }
        return rates.keys.sorted().compactMap { ((rates[$0] as? [String: Any])?["PHP"] as? NSNumber)?.doubleValue }
    }

    /// Frankfurter range response as (date, rate) sorted by date.
    public static func parseFrankfurterDated(_ data: Data) throws -> [(String, Double)] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rates = obj["rates"] as? [String: Any] else { throw CryptoError.badResponse("frankfurter") }
        return rates.keys.sorted().compactMap { k in ((rates[k] as? [String: Any])?["PHP"] as? NSNumber).map { (k, $0.doubleValue) } }
    }

    /// For each past year, the log change from today's calendar day to 30 days later; returns the mean and spread.
    public static func seasonal(_ dated: [(String, Double)], now: Date) -> (move: Double, swing: Double)? {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        let points = dated.compactMap { d -> (Date, Double)? in f.date(from: d.0).map { ($0, d.1) } }
        guard points.count > 400 else { return nil }
        func rate(on day: Date) -> Double? { points.last { $0.0 <= day }.map(\.1) }
        var moves: [Double] = []
        let cal = Calendar(identifier: .gregorian)
        for back in 1...10 {
            guard let start = cal.date(byAdding: .year, value: -back, to: now),
                  let end = cal.date(byAdding: .day, value: 30, to: start), end < now,
                  let a = rate(on: start), let b = rate(on: end), a > 0, b > 0, start >= points.first!.0 else { continue }
            moves.append(Foundation.log(b / a))
        }
        guard moves.count >= 4 else { return nil }
        return (Stats.mean(moves), max(Stats.standardDeviation(moves), 0.002))
    }

    /// World Bank indicator JSON: [meta, [{"countryiso3code":"PHL","value":1.6}, …]] → latest value per country.
    public static func parseWorldBank(_ data: Data) throws -> [String: Double] {
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [Any], arr.count > 1,
              let rows = arr[1] as? [[String: Any]] else { throw CryptoError.badResponse("worldbank") }
        var out: [String: Double] = [:]
        for r in rows {
            guard let c = r["countryiso3code"] as? String, out[c] == nil, let v = (r["value"] as? NSNumber)?.doubleValue else { continue }
            out[c] = v
        }
        return out
    }

    /// GDELT timelinetone: {"timeline":[{"data":[{"date":"…","value":-1.2}, …]}]} → values in order.
    public static func parseGDELTTone(_ data: Data) throws -> [Double] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tl = (obj["timeline"] as? [[String: Any]])?.first, let rows = tl["data"] as? [[String: Any]] else {
            throw CryptoError.badResponse("gdelt")
        }
        return rows.compactMap { ($0["value"] as? NSNumber)?.doubleValue }
    }

    /// Simple Earn flexible list: {"rows":[{"latestAnnualPercentageRate":"0.05"}]} → percent.
    public static func parseEarnAPY(_ obj: Any) -> Double? {
        guard let row = ((obj as? [String: Any])?["rows"] as? [[String: Any]])?.first,
              let r = Double(row["latestAnnualPercentageRate"] as? String ?? "") else { return nil }
        return r * 100
    }

    /// Minimal RSS item scanner (no XMLParser, so it runs on Linux too).
    public static func parseRSS(_ data: Data) -> [Headline] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        var out: [Headline] = []
        for item in text.components(separatedBy: "<item>").dropFirst() {
            let body = item.components(separatedBy: "</item>").first ?? item
            func tag(_ name: String) -> String {
                guard let a = body.range(of: "<\(name)"), let open = body[a.upperBound...].range(of: ">"),
                      let close = body[open.upperBound...].range(of: "</\(name)>") else { return "" }
                return decode(String(body[open.upperBound..<close.lowerBound]))
            }
            var title = tag("title")
            let source = tag("source")
            if !source.isEmpty, title.hasSuffix(" - " + source) { title = String(title.dropLast(source.count + 3)) }
            guard !title.isEmpty else { continue }
            out.append(Headline(title: title, source: source, link: tag("link"), date: df.date(from: tag("pubDate"))))
        }
        return out
    }

    static func decode(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("<![CDATA["), t.hasSuffix("]]>") { t = String(t.dropFirst(9).dropLast(3)) }
        for (k, v) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        return t
    }
}
