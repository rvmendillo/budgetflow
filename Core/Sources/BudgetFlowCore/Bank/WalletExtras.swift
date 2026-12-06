import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Everything else Wallet's MCP server exposes beyond accounts and records:
// profile (scopes), categories, labels, budgets, goals and planned payments (standing orders),
// plus record creation when the token holds records.create.

public struct WalletProfile: Decodable, Sendable {
    public struct BudgetSettings: Decodable, Sendable { public var firstDayOfMonth: Int? }
    public var grantedScopes: [String]?
    public var baseCurrency: String?
    public var budgetSettings: BudgetSettings?
    public func can(_ scope: String) -> Bool { grantedScopes?.contains(scope) ?? false }
}

public struct WalletCategory: Decodable, Sendable {
    public var id: String
    public var name: String
    public var cardinality: String?
    public var color: String?
}

public struct WalletLabel: Decodable, Sendable {
    public var id: String
    public var name: String
    public var color: String?
    public var archived: Bool?
}

public struct WalletBudget: Decodable, Sendable {
    public struct Period: Decodable, Sendable {
        public var periodStart: String?
        public var periodEnd: String?
        public var effectiveLimit: Double?
        public var spent: Double?
    }
    public struct Spending: Decodable, Sendable { public var current: Period? }
    public var id: String
    public var name: String
    public var limit: Double?
    public var type: String?
    public var closed: Bool?
    public var categoryIds: [String]?
    public var accountIds: [String]?
    public var startDate: String?
    public var endDate: String?
    public var spending: Spending?
}

public struct WalletGoal: Decodable, Sendable {
    public struct Money: Decodable, Sendable { public var currencyCode: String?; public var value: Double? }
    public var id: String
    public var name: String
    public var targetAmount: Money?
    public var initialAmount: Money?
    public var desiredDate: String?
    public var state: String?
}

public struct WalletStandingOrder: Decodable, Sendable {
    public var id: String
    public var name: String?
    public var amount: Double?
    public var type: String?
    public var currencyCode: String?
    public var accountId: String?
    public var categoryId: String?
    public var dueDate: String?
}

public struct WalletExtras: Sendable {
    public var profile: WalletProfile
    public var categories: [WalletCategory]
    public var labels: [WalletLabel]
    public var budgets: [WalletBudget]
    public var goals: [WalletGoal]
    public var standingOrders: [WalletStandingOrder]

    public init(profile: WalletProfile, categories: [WalletCategory] = [], labels: [WalletLabel] = [], budgets: [WalletBudget] = [],
                goals: [WalletGoal] = [], standingOrders: [WalletStandingOrder] = []) {
        self.profile = profile
        self.categories = categories
        self.labels = labels
        self.budgets = budgets
        self.goals = goals
        self.standingOrders = standingOrders
    }
}

public struct WalletNewRecord: Sendable {
    public var accountId: String
    public var amount: Double
    public var date: Date
    public var categoryId: String?
    public var note: String
    public var counterParty: String

    public init(accountId: String, amount: Double, date: Date, categoryId: String?, note: String = "", counterParty: String = "") {
        self.accountId = accountId
        self.amount = amount
        self.date = date
        self.categoryId = categoryId
        self.note = note
        self.counterParty = counterParty
    }

    public var json: [String: Any] {
        let iso = ISO8601DateFormatter()
        var o: [String: Any] = ["accountId": accountId, "amount": amount, "recordDate": iso.string(from: date)]
        if let categoryId { o["categoryId"] = categoryId }
        if !note.isEmpty { o["note"] = String(note.prefix(255)) }
        if !counterParty.isEmpty { o["counterParty"] = String(counterParty.prefix(255)) }
        return o
    }
}

extension WalletLiveClient {
    func pages<T: Decodable>(_ tool: String, key: String, limit: Int, extra: [String: Any] = [:], as: T.Type) async throws -> [T] {
        var out: [T] = []
        var offset = 0
        while true {
            var args = extra
            args["limit"] = limit
            args["offset"] = offset
            let page = try await call(tool, args)
            out += try WalletLiveClient.decode([T].self, page[key] ?? [])
            guard let next = page["nextOffset"] as? Int, next > offset else { break }
            offset = next
        }
        return out
    }

    public func profile() async throws -> WalletProfile {
        try WalletLiveClient.decode(WalletProfile.self, try await call("get_client_profile", [:]))
    }

    /// Everything optional is fetched only when the token can read it; a failure in one part doesn't stop the rest.
    public func extras() async throws -> WalletExtras {
        let p = try await profile()
        var x = WalletExtras(profile: p)
        if p.can("categories.read") { x.categories = (try? await pages("get_categories", key: "categories", limit: 200, as: WalletCategory.self)) ?? [] }
        if p.can("labels.read") { x.labels = (try? await pages("get_labels", key: "labels", limit: 200, as: WalletLabel.self)) ?? [] }
        if p.can("budgets.read") {
            x.budgets = (try? await pages("get_budgets", key: "budgets", limit: 20, extra: ["spending": "current"], as: WalletBudget.self)) ?? []
        }
        if p.can("goals.read") {
            x.goals = (try? await pages("get_entity", key: "results", limit: 200, extra: ["documentType": "goals"], as: WalletGoal.self)) ?? []
        }
        if p.can("standingOrders.read") {
            x.standingOrders = (try? await pages("get_entity", key: "results", limit: 200, extra: ["documentType": "standing-orders"], as: WalletStandingOrder.self)) ?? []
        }
        return x
    }

    /// Renames a Wallet budget and/or sets a new uniform limit (needs budgets.update).
    public func patchBudget(id: String, name: String?, limit: Double?) async throws {
        var b: [String: Any] = ["id": id]
        if let name { b["name"] = String(name.prefix(80)) }
        if let limit { b["resetLimit"] = limit }
        let res = try await call("patch_budgets", ["budgets": [b], "returnData": false])
        if let failed = (res["results"] as? [[String: Any]])?.first(where: { ($0["success"] as? Bool) == false }) {
            throw WalletLiveError.rpc((failed["error"] as? [String: Any])?["message"] as? String ?? "budget not updated")
        }
    }

    /// Creates records in Wallet (needs records.create). Returns the ids Wallet assigned.
    public func createRecords(_ records: [WalletNewRecord]) async throws -> [String] {
        let res = try await call("create_records", ["records": records.map(\.json), "returnData": false])
        let results = res["results"] as? [[String: Any]] ?? []
        if let failed = results.first(where: { ($0["success"] as? Bool) == false }) {
            throw WalletLiveError.rpc((failed["error"] as? [String: Any])?["message"] as? String ?? "record not created")
        }
        return results.compactMap { $0["id"] as? String }
    }
}

public enum WalletExtrasMerger {
    static func civil(_ s: String?, tz: TimeZone) -> CivilDate? {
        guard let s, s.count >= 10 else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if s.count > 10, let d = iso.date(from: s) ?? ISO8601DateFormatter().date(from: s) {
            return DayClock(timeZone: tz).civil(for: d)
        }
        let parts = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return CivilDate(year: parts[0], month: parts[1], day: parts[2])
    }

    /// Mirrors Wallet budgets, goals and planned payments into the ledger (replacing earlier copies), and
    /// stores category natures, label colors and scopes. Items made in BudgetFlow are untouched.
    public static func apply(_ x: WalletExtras, into s: inout LedgerSnapshot) {
        let tz = s.settings.timeZone
        let catName = Dictionary(x.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        s.settings.walletScopes = x.profile.grantedScopes
        if !x.categories.isEmpty {
            var nature: [String: String] = [:]
            var ids: [String: String] = [:]
            for c in x.categories {
                if let n = c.cardinality, n != "none" { nature[c.name] = n }
                if ids[c.name] == nil { ids[c.name] = c.id }
            }
            s.settings.categoryNature = nature
            s.settings.walletCategoryIDs = ids
        }
        if !x.labels.isEmpty {
            s.settings.labelColors = Dictionary(x.labels.compactMap { l in l.color.map { (l.name, $0) } }, uniquingKeysWith: { a, _ in a })
        }
        let accountMap = s.bankLinks.first { $0.id == WalletLiveMerger.linkID }?.accountMap ?? [:]

        if x.profile.can("budgets.read") {
            s.budgets.removeAll { $0.walletID != nil }
            for b in x.budgets where b.closed != true {
                let period: BudgetPeriod
                switch b.type {
                case "BUDGET_INTERVAL_WEEK": period = .weekly
                case "BUDGET_INTERVAL_YEAR": period = .yearly
                default: period = .monthly
                }
                let cur = b.spending?.current
                let limit = cur?.effectiveLimit ?? b.limit ?? 0
                guard limit > 0 else { continue }
                var budget = Budget(id: "wl-b-" + b.id, name: b.name,
                                    categories: (b.categoryIds ?? []).compactMap { catName[$0] },
                                    accountIDs: (b.accountIds ?? []).compactMap { accountMap[$0] },
                                    limit: Decimal(limit).rounded(scale: 2), period: period,
                                    cycleStartDay: x.profile.budgetSettings?.firstDayOfMonth ?? 1)
                budget.walletID = b.id
                budget.walletSpent = cur?.spent.map { Decimal($0).rounded(scale: 2) }
                s.budgets.append(budget)
            }
        }
        if x.profile.can("goals.read") {
            s.goals.removeAll { $0.walletID != nil }
            for g in x.goals {
                guard let target = g.targetAmount?.value, target > 0 else { continue }
                var goal = SavingsGoal(id: "wl-g-" + g.id, name: g.name, target: Decimal(target).rounded(scale: 2),
                                       targetDate: civil(g.desiredDate, tz: tz))
                goal.walletID = g.id
                goal.walletState = g.state
                s.goals.append(goal)
            }
        }
        if x.profile.can("standingOrders.read") {
            s.plannedPayments.removeAll { $0.walletID != nil }
            for o in x.standingOrders {
                guard let amt = o.amount, amt != 0, let due = civil(o.dueDate, tz: tz) else { continue }
                let ledgerAccount = o.accountId.flatMap { accountMap[$0] }
                var rate = 1.0
                if let code = o.currencyCode, code != s.settings.referenceCurrency,
                   let a = ledgerAccount.flatMap({ s.account(id: $0) }) {
                    rate = LedgerMerger.referenceRate(for: a, transactions: s.transactions, referenceCurrency: s.settings.referenceCurrency)
                }
                let signed = (o.type == "income" ? 1 : -1) * abs(amt) * rate
                var p = PlannedPayment(id: "wl-so-" + o.id, name: o.name ?? "Planned payment", amount: Decimal(signed).rounded(scale: 2),
                                       category: o.categoryId.flatMap { catName[$0] } ?? "Others", accountID: ledgerAccount,
                                       start: due, recurrence: .once)
                p.walletID = o.id
                s.plannedPayments.append(p)
            }
            s.plannedPayments.sort { $0.start < $1.start }
        }
    }
}
