import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Live data from Wallet by BudgetBakers through its MCP server (https://mcp.wallet.budgetbakers.com/).
// The server speaks JSON-RPC 2.0 over HTTP with a Bearer token; tools/call returns `structuredContent`.
// Read-only scopes are enough: get_accounts and get_records.

public struct WalletLiveAccount: Decodable, Sendable {
    public struct Balance: Decodable, Sendable {
        public var currentBalance: Double?
        public var currencyCode: String?
        public var creditLimit: Double?
    }
    public var id: String
    public var name: String
    public var accountType: String?
    public var currencyCode: String?
    public var archived: Bool?
    public var isInvestmentAccount: Bool?
    public var balance: Balance?

    public var kind: AccountKind {
        switch accountType ?? "" {
        case "Cash": return .cash
        case "CurrentAccount": return .bank
        case "SavingAccount": return AccountKind.infer(fromName: name) == .eWallet ? .eWallet : .savings
        case "CreditCard", "Overdraft": return .creditCard
        case "Loan", "Mortgage": return .loan
        case "Investment", "Bonus": return isInvestmentAccount == false ? .other : AccountKind.infer(fromName: name) == .crypto ? .crypto : .investment
        default: return AccountKind.infer(fromName: name)
        }
    }
}

public struct WalletLiveRecord: Decodable, Sendable {
    public struct Money: Decodable, Sendable { public var currencyCode: String?; public var value: Double? }
    public struct Converted: Decodable, Sendable { public var value: Double?; public var currencyCode: String? }
    public struct Category: Decodable, Sendable { public var id: String?; public var name: String? }
    public struct Label: Decodable, Sendable { public var id: String?; public var name: String? }
    public struct Transfer: Decodable, Sendable { public var type: String?; public var transferId: String? }
    public var id: String
    public var accountId: String
    public var amount: Money
    public var convertedAmount: Converted?
    public var recordDate: String
    public var note: String?
    public var counterParty: String?
    public var category: Category?
    public var labels: [Label]?
    public var transfer: Transfer?
    public var recordState: String?
}

public enum WalletLiveError: Error, LocalizedError, Sendable {
    case noToken
    case http(Int, String)
    case rpc(String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .noToken: return "Add your Wallet MCP token in More › Wallet live sync."
        case .http(let c, let m): return c == 401 ? "Wallet rejected the token (HTTP 401). Create a new one at web.budgetbakers.com/settings/mcp-server." : "Wallet returned HTTP \(c). \(m)"
        case .rpc(let m): return "Wallet: \(m)"
        case .badResponse: return "Wallet returned an unexpected response."
        }
    }
}

/// Minimal JSON-RPC client for the Wallet MCP server.
public struct WalletLiveClient: Sendable {
    public static let defaultEndpoint = URL(string: "https://mcp.wallet.budgetbakers.com/")!
    public var endpoint: URL
    public var token: String

    public init(token: String, endpoint: URL = WalletLiveClient.defaultEndpoint) {
        self.token = token
        self.endpoint = endpoint
    }

    func call(_ tool: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        guard !token.isEmpty else { throw WalletLiveError.noToken }
        var req = URLRequest(url: endpoint, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": Int.random(in: 1...1_000_000), "method": "tools/call",
            "params": ["name": tool, "arguments": arguments]
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw WalletLiveError.http(status, String(data: data.prefix(200), encoding: .utf8) ?? "") }
        return try WalletLiveClient.structuredContent(from: data)
    }

    /// Extracts `result.structuredContent` (or the JSON text content) from a JSON-RPC response, plain or SSE.
    public static func structuredContent(from data: Data) throws -> [String: Any] {
        var body = data
        if let text = String(data: data, encoding: .utf8), text.hasPrefix("event:") || text.hasPrefix("data:") {
            let json = text.split(separator: "\n").filter { $0.hasPrefix("data:") }.map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }.last ?? ""
            body = Data(json.utf8)
        }
        guard let obj = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw WalletLiveError.badResponse }
        if let err = obj["error"] as? [String: Any] { throw WalletLiveError.rpc(err["message"] as? String ?? "error") }
        guard let result = obj["result"] as? [String: Any] else { throw WalletLiveError.badResponse }
        if result["isError"] as? Bool == true {
            let msg = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "tool error"
            throw WalletLiveError.rpc(String(msg.prefix(300)))
        }
        if let sc = result["structuredContent"] as? [String: Any] { return sc }
        if let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String,
           let sc = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { return sc }
        throw WalletLiveError.badResponse
    }

    static func decode<T: Decodable>(_ type: T.Type, _ any: Any) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: any))
    }

    public func accounts() async throws -> [WalletLiveAccount] {
        var out: [WalletLiveAccount] = []
        var offset = 0
        while true {
            let page = try await call("get_accounts", ["limit": 20, "offset": offset])
            out += try WalletLiveClient.decode([WalletLiveAccount].self, page["accounts"] ?? [])
            guard let next = page["nextOffset"] as? Int, next > offset else { break }
            offset = next
        }
        return out
    }

    /// Every record (400 per call), amounts also converted to the base currency.
    public func records(progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> [WalletLiveRecord] {
        var out: [WalletLiveRecord] = []
        var offset = 0
        while true {
            let page = try await call("get_records", ["limit": 400, "offset": offset, "convertTo": "base", "sortBy": ["+createdAt"]])
            out += try WalletLiveClient.decode([WalletLiveRecord].self, page["records"] ?? [])
            progress?(out.count, page["total"] as? Int ?? out.count)
            guard let next = page["nextOffset"] as? Int, next > offset else { break }
            offset = next
        }
        return out
    }
}

public struct WalletLiveSummary: Equatable, Sendable {
    public var accounts = 0
    public var records = 0
    public var replacedCSVRecords = 0
    public var removed = 0
    public var removedAccounts = 0
}

public enum WalletLiveMerger {
    public static let linkID = "wallet-live"

    /// Makes the ledger mirror Wallet: accounts are matched by Wallet id (then by name for CSV-created ones),
    /// Wallet's live balances become reconciliations, CSV copies of Wallet records are replaced, and records
    /// deleted in Wallet disappear. Manual and bank-synced records are kept.
    public static func merge(accounts: [WalletLiveAccount], records: [WalletLiveRecord], baseCurrency: String,
                             into snapshot: inout LedgerSnapshot, now: Date = Date()) -> WalletLiveSummary {
        var summary = WalletLiveSummary()
        snapshot.settings.referenceCurrency = baseCurrency
        let pendingAccounts = snapshot.settings.pendingDeleteIDs("accounts")
        let pendingRecords = snapshot.settings.pendingDeleteIDs("records")
        let pendingLabels = snapshot.settings.pendingDeleteIDs("labels")
        let accounts = accounts.filter { !pendingAccounts.contains($0.id) }
        let records = records.filter { !pendingRecords.contains($0.id) && !pendingAccounts.contains($0.accountId) }
        // Accounts deleted in Wallet (or waiting to be): drop them and their Wallet records here too.
        let live = Set(accounts.map(\.id))
        // An empty account list is treated as a glitch, never as "everything was deleted".
        let gone = accounts.isEmpty ? [] : Set(snapshot.accounts.filter { $0.bankLinkID == linkID && !live.contains($0.bankAccountID ?? "") }.map(\.id))
        if !gone.isEmpty {
            summary.removedAccounts = gone.count
            snapshot.transactions.removeAll { gone.contains($0.accountID) && ($0.source == .walletCSV || ($0.source == .bank && $0.importID == linkID)) }
            let stillUsed = Set(snapshot.transactions.map(\.accountID))
            snapshot.accounts.removeAll { gone.contains($0.id) && !stillUsed.contains($0.id) }
            for i in snapshot.accounts.indices where gone.contains(snapshot.accounts[i].id) {
                // Records added by hand keep the account alive, unlinked from Wallet.
                snapshot.accounts[i].bankLinkID = nil
                snapshot.accounts[i].bankAccountID = nil
                snapshot.accounts[i].reconciliation = nil
            }
            for i in snapshot.budgets.indices { snapshot.budgets[i].accountIDs.removeAll { gone.contains($0) } }
            for i in snapshot.plannedPayments.indices where snapshot.plannedPayments[i].accountID.map(gone.contains) == true {
                snapshot.plannedPayments[i].accountID = nil
            }
            if let c = snapshot.settings.cryptoAccountID, gone.contains(c), !snapshot.accounts.contains(where: { $0.id == c }) {
                snapshot.settings.cryptoAccountID = nil
            }
        }
        var idByWallet: [String: String] = [:]
        for wa in accounts {
            let ledgerID: String
            if let i = snapshot.accounts.firstIndex(where: { $0.bankLinkID == linkID && $0.bankAccountID == wa.id }) {
                ledgerID = snapshot.accounts[i].id
            } else if let i = snapshot.accounts.firstIndex(where: { $0.bankLinkID == nil && $0.name.lowercased() == wa.name.lowercased() }) {
                snapshot.accounts[i].bankLinkID = linkID
                snapshot.accounts[i].bankAccountID = wa.id
                ledgerID = snapshot.accounts[i].id
            } else {
                ledgerID = "acct-wallet-" + wa.id
                snapshot.accounts.append(FinanceAccount(id: ledgerID, name: wa.name, kind: wa.kind,
                                                        currency: wa.currencyCode ?? baseCurrency, bankLinkID: linkID, bankAccountID: wa.id))
            }
            if let i = snapshot.accounts.firstIndex(where: { $0.id == ledgerID }) {
                snapshot.accounts[i].name = wa.name
                snapshot.accounts[i].kind = wa.kind
                snapshot.accounts[i].currency = wa.currencyCode ?? snapshot.accounts[i].currency
                snapshot.accounts[i].isArchived = wa.archived ?? false
                if let limit = wa.balance?.creditLimit { snapshot.accounts[i].creditLimit = Decimal(limit) }
                // Keep balances the user set by hand (e.g. Wallet's market value of an investment account) and
                // live crypto valuations; Wallet's API only reports deposits/withdrawals for those.
                let pinned = snapshot.accounts[i].reconciliation?.source == .manual || ledgerID == snapshot.settings.cryptoAccountID
                if let b = wa.balance?.currentBalance, !pinned {
                    snapshot.accounts[i].reconciliation = Reconciliation(balance: Decimal(b).rounded(scale: 2), asOf: now, source: .bank)
                }
            }
            idByWallet[wa.id] = ledgerID
            summary.accounts += 1
        }
        let synced = Set(idByWallet.values)
        let oldLive = Set(snapshot.transactions.filter { $0.source == .bank && $0.importID == linkID }.map(\.id))
        let csv = snapshot.transactions.filter { ($0.source == .walletCSV) && synced.contains($0.accountID) }.count
        // Wallet is now the source of truth for these accounts.
        snapshot.transactions.removeAll { t in synced.contains(t.accountID) && (t.source == .walletCSV || (t.source == .bank && t.importID == linkID)) }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        for r in records {
            guard let accountID = idByWallet[r.accountId], let value = r.amount.value,
                  let date = iso.date(from: r.recordDate) ?? isoPlain.date(from: r.recordDate) else { continue }
            let amount = Decimal(value).rounded(scale: 2)
            let ref = r.convertedAmount?.value.map { Decimal($0).rounded(scale: 2) } ?? amount
            let isTransfer = r.transfer != nil
            snapshot.transactions.append(LedgerTransaction(
                id: "wl-" + r.id, accountID: accountID, date: date, amount: amount,
                currency: r.amount.currencyCode ?? baseCurrency, refAmount: ref,
                category: isTransfer ? "Transfer, withdraw" : (r.category?.name ?? "Others"),
                note: r.note ?? "", payee: r.counterParty ?? "", paymentType: "Wallet",
                labels: (r.labels ?? []).filter { !pendingLabels.contains($0.id ?? "") }.compactMap(\.name), isTransfer: isTransfer,
                transferPairID: r.transfer?.type == "paired" ? r.transfer?.transferId : nil,
                isPending: r.recordState == "uncleared", source: .bank, importID: linkID, externalID: "wallet:\(r.id)"))
            summary.records += 1
        }
        // Convert foreign-currency accounts with Wallet's own rate from the most recent record that carries one.
        for (walletID, ledgerID) in idByWallet {
            guard let i = snapshot.accounts.firstIndex(where: { $0.id == ledgerID }), snapshot.accounts[i].currency != baseCurrency else { continue }
            let latest = records.filter { $0.accountId == walletID && $0.amount.currencyCode == snapshot.accounts[i].currency }
                .compactMap { r -> (String, Double)? in
                    guard let v = r.amount.value, v != 0, let c = r.convertedAmount?.value, c / v > 0 else { return nil }
                    return (r.recordDate, c / v)
                }
                .max { $0.0 < $1.0 }
            if let rate = latest?.1 { snapshot.accounts[i].referenceRateOverride = rate }
        }
        summary.replacedCSVRecords = csv
        let newIDs = Set(records.map { "wl-" + $0.id })
        summary.removed = oldLive.subtracting(newIDs).count
        snapshot.transactions.sort { a, b in a.date == b.date ? a.id < b.id : a.date > b.date }
        var link = snapshot.bankLinks.first { $0.id == linkID }
            ?? BankLink(id: linkID, provider: "wallet", institutionName: "Wallet by BudgetBakers", status: "active", createdAt: now)
        link.lastSyncAt = now
        link.status = "active"
        link.lastError = nil
        link.accountMap = idByWallet
        if let i = snapshot.bankLinks.firstIndex(where: { $0.id == linkID }) { snapshot.bankLinks[i] = link } else { snapshot.bankLinks.append(link) }
        return summary
    }
}
