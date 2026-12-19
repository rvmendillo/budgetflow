import Foundation

/// Public engine API used by the server binary `bfengine` (and usable in-process).
/// Input and output are plain JSON objects with snake_case keys, documented in server/openapi.json.
public enum EngineAPI {
    public struct Failure: Error, Sendable {
        public var code: String
        public var message: String
        public init(_ code: String, _ message: String) { self.code = code; self.message = message }
    }

    public static let maxTransactions = 100_000

    /// Handles one request object and returns the response object. Never throws for bad input: returns `{error:{code,message}}`.
    public static func handle(_ request: [String: Any], now: Date = Date()) -> [String: Any] {
        do {
            switch request["op"] as? String {
            case "forecast": return try forecast(request, now: now)
            case "analytics": return try analytics(request, now: now)
            case "crypto_forecast": return try cryptoForecast(request)
            default: throw Failure("bad_op", "op must be forecast, analytics or crypto_forecast.")
            }
        } catch let f as Failure {
            return ["error": ["code": f.code, "message": f.message]]
        } catch {
            return ["error": ["code": "engine_error", "message": "\(error)"]]
        }
    }

    // MARK: - Input

    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d.isFinite ? d : nil }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    /// Builds a ledger from `{currency, time_zone, accounts[], transactions[]}`.
    public static func snapshot(_ r: [String: Any]) throws -> LedgerSnapshot {
        var settings = LedgerSettings()
        if let c = r["currency"] as? String {
            guard c.count == 3 else { throw Failure("bad_currency", "currency must be a 3-letter code.") }
            settings.referenceCurrency = c.uppercased()
        }
        if let tz = r["time_zone"] as? String {
            guard TimeZone(identifier: tz) != nil else { throw Failure("bad_time_zone", "Unknown time_zone \(tz).") }
            settings.timeZoneID = tz
        } else {
            settings.timeZoneID = "UTC"
        }
        let currency = settings.referenceCurrency
        let clock = DayClock(timeZone: settings.timeZone)
        guard let rawTx = r["transactions"] as? [[String: Any]], !rawTx.isEmpty else {
            throw Failure("no_transactions", "transactions must be a non-empty array.")
        }
        guard rawTx.count <= maxTransactions else { throw Failure("too_many", "At most \(maxTransactions) transactions per request.") }

        var accounts: [String: FinanceAccount] = [:]
        var stated: [String: Double] = [:]
        for (i, a) in ((r["accounts"] as? [[String: Any]]) ?? []).enumerated() {
            guard let id = a["id"] as? String, !id.isEmpty else { throw Failure("bad_account", "accounts[\(i)].id is required.") }
            let kindRaw = (a["kind"] as? String) ?? "bank"
            let kind = AccountKind(rawValue: kindRaw == "e_wallet" ? "eWallet" : (kindRaw == "credit_card" ? "creditCard" : kindRaw)) ?? .bank
            accounts[id] = FinanceAccount(id: id, name: (a["name"] as? String) ?? id, kind: kind, currency: currency)
            if let b = number(a["balance"]) { stated[id] = b }
        }
        var txns: [LedgerTransaction] = []
        txns.reserveCapacity(rawTx.count)
        var sums: [String: Double] = [:]
        for (i, t) in rawTx.enumerated() {
            guard let ds = t["date"] as? String, let d = CivilDate(iso: String(ds.prefix(10))) else {
                throw Failure("bad_date", "transactions[\(i)].date must be YYYY-MM-DD.")
            }
            guard let amount = number(t["amount"]) else { throw Failure("bad_amount", "transactions[\(i)].amount must be a number.") }
            let acct = (t["account"] as? String) ?? "main"
            if accounts[acct] == nil { accounts[acct] = FinanceAccount(id: acct, name: acct, kind: .bank, currency: currency) }
            let dec = Decimal(string: String(format: "%.4f", amount)) ?? 0
            sums[acct, default: 0] += amount
            txns.append(LedgerTransaction(id: (t["id"] as? String) ?? "tx\(i)", accountID: acct, date: clock.noon(d.dayNumber), amount: dec,
                                          currency: currency, refAmount: dec,
                                          category: (t["category"] as? String) ?? (amount >= 0 ? "Income" : "Others"),
                                          note: (t["note"] as? String) ?? "", payee: (t["payee"] as? String) ?? "",
                                          isTransfer: (t["transfer"] as? Bool) ?? false, source: .manual))
        }
        // A stated (current) balance sets the opening balance so records end at it.
        for (id, b) in stated { accounts[id]?.openingBalance = Decimal(string: String(format: "%.4f", b - (sums[id] ?? 0))) ?? 0 }
        return LedgerSnapshot(accounts: accounts.values.sorted { $0.id < $1.id }, transactions: txns.sorted { $0.date < $1.date }, settings: settings)
    }

    static func scope(_ v: Any?) throws -> ForecastScope {
        switch (v as? String) ?? "net_worth" {
        case "net_worth": return .netWorth
        case "everyday": return .everyday
        case "liquid": return .liquid
        default: throw Failure("bad_scope", "scope must be net_worth, everyday or liquid.")
        }
    }

    static func iso(_ day: Int) -> String { CivilDate(dayNumber: day).iso }

    // MARK: - Ops

    static func forecast(_ r: [String: Any], now: Date) throws -> [String: Any] {
        let snap = try snapshot(r)
        let horizon = Int(number(r["horizon_days"]) ?? 90)
        guard (7...730).contains(horizon) else { throw Failure("bad_horizon", "horizon_days must be 7…730.") }
        let lookback = Int(number(r["lookback_days"]) ?? 365)
        guard (60...1460).contains(lookback) else { throw Failure("bad_lookback", "lookback_days must be 60…1460.") }
        let req = ForecastRequest(scope: try scope(r["scope"]), horizonDays: horizon, lookbackDays: lookback)
        guard let f = ForecastEngine.run(snapshot: snap, request: req, now: now) else {
            throw Failure("not_enough_data", "Not enough history in scope to forecast.")
        }
        return [
            "origin": iso(f.origin),
            "start_balance": f.startBalance,
            "end": f.end.map { ["date": iso($0.day), "expected": $0.center, "low": $0.lower, "high": $0.upper, "probability_below_zero": $0.probabilityBelowZero] } as Any,
            "points": f.points.map { ["date": iso($0.day), "expected": $0.center, "low": $0.lower, "high": $0.upper] },
            "models": f.models.map { (m: ModelReport) -> [String: Any] in
                ["id": m.id, "name": m.name, "family": m.family, "weight": m.finalWeight,
                 "backtest_mae": m.mae.isFinite ? m.mae as Any : NSNull(), "horizon_total": m.horizonTotal] },
            "consensus": ["converged": f.consensus.converged, "iterations": max(0, f.consensus.iterations.count - 1),
                          "agreement": f.consensus.agreement, "total": f.consensus.finalConsensus],
            "warnings": f.warnings,
        ]
    }

    static func analytics(_ r: [String: Any], now: Date) throws -> [String: Any] {
        let snap = try snapshot(r)
        let rep = AnalyticsEngine.report(snapshot: snap, now: now)
        return [
            "first_day": iso(rep.firstDay), "last_day": iso(rep.lastDay),
            "net_worth": rep.netWorth, "liquid": rep.liquid, "debt": rep.debt,
            "last_30_days": ["income": rep.last30Income, "expense": rep.last30Expense,
                             "savings_rate": rep.last30SavingsRate as Any, "spending_change": rep.spendingChange as Any],
            "runway_days": rep.runway.days as Any,
            "months": rep.months.map { ["month": $0.month.monthKey, "income": $0.income, "expense": $0.expense, "net": $0.net] },
            "categories_last_30": rep.categoriesLast30.map { ["category": $0.group, "total": $0.total, "share": $0.share] },
            "recurring": rep.recurring.map { ["title": $0.title, "category": $0.category, "direction": $0.direction > 0 ? "income" : "expense",
                                              "cadence": "\($0.cadence)", "typical_amount": $0.typicalAmount] },
        ]
    }

    static func cryptoForecast(_ r: [String: Any]) throws -> [String: Any] {
        guard let raw = r["holdings"] as? [[String: Any]], !raw.isEmpty else { throw Failure("no_holdings", "holdings must be a non-empty array.") }
        let holdings = try raw.enumerated().map { i, h -> CryptoHolding in
            guard let a = h["asset"] as? String, let q = number(h["quantity"]), q >= 0 else { throw Failure("bad_holding", "holdings[\(i)] needs asset and quantity ≥ 0.") }
            return CryptoHolding(asset: a, quantity: q)
        }
        var closes: [String: [Double]] = [:]
        for (k, v) in (r["closes"] as? [String: Any]) ?? [:] { closes[k.uppercased()] = (v as? [Any])?.compactMap(number) }
        let horizon = Int(number(r["horizon_days"]) ?? 90)
        guard (1...730).contains(horizon) else { throw Failure("bad_horizon", "horizon_days must be 1…730.") }
        let trend: CryptoTrend = (r["trend"] as? String) == "historical" ? .historical : .none
        let res = CryptoForecast.run(holdings: holdings, usdtRate: number(r["usdt_rate"]) ?? 1, closes: closes, horizon: horizon, trend: trend)
        return [
            "today": res.today, "trend": trend.rawValue, "probability_of_loss": res.probabilityOfLoss, "paths": res.paths,
            "points": res.points.map { ["day": $0.day, "p10": $0.p10, "p50": $0.p50, "p90": $0.p90] },
            "coins": res.coins.map { c in ["asset": c.asset, "quantity": c.quantity, "value": c.value,
                                           "return_30d": c.return30 as Any, "return_90d": c.return90 as Any, "return_1y": c.return365 as Any,
                                           "volatility": c.volatility as Any, "max_drawdown": c.maxDrawdown as Any, "month_var_95": c.monthVaR95 as Any] },
            "warnings": res.warnings,
        ]
    }

    /// JSON-safe copy: Optional.none → NSNull, non-finite numbers → NSNull.
    public static func sanitize(_ v: Any) -> Any {
        let m = Mirror(reflecting: v)
        if m.displayStyle == .optional { return m.children.first.map { sanitize($0.value) } ?? NSNull() }
        if let d = v as? Double { return d.isFinite ? d : NSNull() }
        if let dict = v as? [String: Any] { return dict.mapValues(sanitize) }
        if let arr = v as? [Any] { return arr.map(sanitize) }
        return v
    }

    public static func run(json: Data, now: Date = Date()) -> Data {
        let obj: [String: Any]
        if let parsed = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] {
            obj = handle(parsed, now: now)
        } else {
            obj = ["error": ["code": "bad_json", "message": "Request must be a JSON object."]]
        }
        return (try? JSONSerialization.data(withJSONObject: sanitize(obj), options: [.sortedKeys])) ?? Data("{\"error\":{\"code\":\"encode\"}}".utf8)
    }
}
