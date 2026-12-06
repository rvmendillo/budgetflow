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

    static func checkResults(_ res: [String: Any], _ what: String) throws {
        if let failed = (res["results"] as? [[String: Any]])?.first(where: { ($0["success"] as? Bool) == false }) {
            let e = failed["error"]
            throw WalletLiveError.rpc((e as? [String: Any])?["message"] as? String ?? (e as? String) ?? "\(what) failed")
        }
    }

    /// Edits a Wallet record (needs records.update). Only the fields passed are changed.
    public func patchRecord(_ patch: WalletRecordPatch) async throws {
        try WalletLiveClient.checkResults(try await call("patch_records", ["records": [patch.json], "returnData": false]), "record update")
    }

    /// Removes one label from many records (20 per call).
    public func removeLabel(_ labelID: String, fromRecords ids: [String]) async throws {
        for start in stride(from: 0, to: ids.count, by: 20) {
            let items = ids[start..<min(start + 20, ids.count)].map { ["id": $0, "labelIds": ["remove": [labelID]]] as [String: Any] }
            try WalletLiveClient.checkResults(try await call("patch_records", ["records": items, "returnData": false]), "label removal")
        }
    }

    /// Deletes many documents, 20 per call.
    public func deleteAll(_ documentType: String, ids: [String]) async throws {
        for start in stride(from: 0, to: ids.count, by: 20) {
            try await delete(documentType, ids: Array(ids[start..<min(start + 20, ids.count)]))
        }
    }

    /// Deletes documents permanently (records, budgets, standing-orders, labels…).
    public func delete(_ documentType: String, ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        try WalletLiveClient.checkResults(try await call("delete_documents", ["documentType": documentType, "ids": Array(ids.prefix(20))]), "delete")
    }

    /// Creates a recurring Wallet budget; returns its id.
    public func createBudget(name: String, currency: String, period: BudgetPeriod, limit: Double,
                             categoryIds: [String], accountIds: [String]) async throws -> String? {
        let type: String
        switch period {
        case .weekly: type = "BUDGET_INTERVAL_WEEK"
        case .monthly: type = "BUDGET_INTERVAL_MONTH"
        case .yearly: type = "BUDGET_INTERVAL_YEAR"
        }
        var args: [String: Any] = ["name": String(name.prefix(80)), "currencyCode": currency, "type": type, "limit": limit]
        if !categoryIds.isEmpty { args["categoryIds"] = Array(categoryIds.prefix(50)) }
        if !accountIds.isEmpty { args["accountIds"] = Array(accountIds.prefix(50)) }
        let res = try await call("create_budget", args)
        try WalletLiveClient.checkResults(res, "budget create")
        return (res["results"] as? [[String: Any]])?.first?["id"] as? String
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
        let pendingLabels = s.settings.pendingDeleteIDs("labels")
        let labels = x.labels.filter { !pendingLabels.contains($0.id) }
        if !labels.isEmpty {
            s.settings.walletLabelIDs = Dictionary(labels.map { ($0.name, $0.id) }, uniquingKeysWith: { a, _ in a })
            s.settings.labelColors = Dictionary(labels.compactMap { l in l.color.map { (l.name, $0) } }, uniquingKeysWith: { a, _ in a })
        }
        let accountMap = s.bankLinks.first { $0.id == WalletLiveMerger.linkID }?.accountMap ?? [:]

        if x.profile.can("budgets.read") {
            s.budgets.removeAll { $0.walletID != nil }
            let pending = s.settings.pendingDeleteIDs("budgets")
            for b in x.budgets where b.closed != true && !pending.contains(b.id) {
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
            let hidden = Set(s.settings.hiddenWalletGoals ?? [])
            for g in x.goals where !hidden.contains(g.id) {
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
            let pendingOrders = s.settings.pendingDeleteIDs("standing-orders")
            for o in x.standingOrders where !pendingOrders.contains(o.id) {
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


public struct WalletRecordPatch: Sendable {
    public var id: String
    public var amount: Double?
    public var date: Date?
    public var categoryId: String?
    public var note: String?
    public var counterParty: String?
    public var labelIds: [String]?

    public init(id: String, amount: Double? = nil, date: Date? = nil, categoryId: String? = nil, note: String? = nil,
                counterParty: String? = nil, labelIds: [String]? = nil) {
        self.id = id
        self.amount = amount
        self.date = date
        self.categoryId = categoryId
        self.note = note
        self.counterParty = counterParty
        self.labelIds = labelIds
    }

    /// Empty strings clear the field rather than sending "" (Wallet treats $clear as the way to erase).
    public var json: [String: Any] {
        var o: [String: Any] = ["id": id]
        var clear: [String] = []
        if let amount { o["amount"] = amount }
        if let date { o["recordDate"] = ISO8601DateFormatter().string(from: date) }
        if let categoryId { o["categoryId"] = categoryId }
        if let note { if note.isEmpty { clear.append("note") } else { o["note"] = String(note.prefix(255)) } }
        if let counterParty { if counterParty.isEmpty { clear.append("counterParty") } else { o["counterParty"] = String(counterParty.prefix(255)) } }
        if let labelIds { if labelIds.isEmpty { clear.append("labelIds") } else { o["labelIds"] = labelIds } }
        if !clear.isEmpty { o["$clear"] = clear }
        return o
    }

    public var isEmpty: Bool { amount == nil && date == nil && categoryId == nil && note == nil && counterParty == nil && labelIds == nil }

    /// The fields that differ between the ledger's copy and the edited record, mapped to Wallet ids.
    public static func diff(from old: LedgerTransaction, to new: LedgerTransaction, walletID: String,
                            categoryIDs: [String: String], labelIDs: [String: String]) -> WalletRecordPatch {
        var p = WalletRecordPatch(id: walletID)
        if new.amount != old.amount { p.amount = new.amount.doubleValue }
        if new.date != old.date { p.date = new.date }
        if new.category != old.category, let c = categoryIDs[new.category] { p.categoryId = c }
        if new.note != old.note { p.note = new.note }
        if new.payee != old.payee { p.counterParty = new.payee }
        if Set(new.labels) != Set(old.labels) { p.labelIds = new.labels.compactMap { labelIDs[$0] } }
        return p
    }
}
