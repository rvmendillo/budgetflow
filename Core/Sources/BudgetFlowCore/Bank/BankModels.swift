import Foundation

/// A bank/card/e-wallet connection held by the BudgetFlow companion server.
/// The app stores only this metadata; provider credentials, tokens and API keys stay on the server.
public struct BankLink: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var provider: String
    public var institutionName: String
    public var status: String
    public var createdAt: Date
    public var lastSyncAt: Date?
    public var lastError: String?
    /// Provider account id → ledger account id.
    public var accountMap: [String: String]

    public init(id: String, provider: String, institutionName: String, status: String, createdAt: Date,
                lastSyncAt: Date? = nil, lastError: String? = nil, accountMap: [String: String] = [:]) {
        self.id = id
        self.provider = provider
        self.institutionName = institutionName
        self.status = status
        self.createdAt = createdAt
        self.lastSyncAt = lastSyncAt
        self.lastError = lastError
        self.accountMap = accountMap
    }
}

// MARK: - Companion server wire format (see server/README.md)

public struct ServerProviderInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var environment: String
    public var countries: [String]
    public var supportsCards: Bool
}

public struct ServerHealth: Codable, Sendable {
    public var ok: Bool
    public var version: String
    public var providers: [ServerProviderInfo]
}

public struct ServerInstitution: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var country: String?
    public var kinds: [String]?
}

public struct CreateLinkRequest: Codable, Sendable {
    public var provider: String
    public var institutionID: String?
    public var appRedirect: String
    public var fromDate: String?

    public init(provider: String, institutionID: String?, appRedirect: String, fromDate: String?) {
        self.provider = provider
        self.institutionID = institutionID
        self.appRedirect = appRedirect
        self.fromDate = fromDate
    }
}

public struct CreateLinkResponse: Codable, Sendable {
    public var linkID: String
    public var authURL: String
    public var expiresAt: String?
}

public struct LinkStatusResponse: Codable, Sendable {
    public var linkID: String
    public var provider: String
    public var institutionName: String?
    public var status: String
    public var error: String?
}

public struct SyncedAccount: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// bank | savings | card | ewallet | loan | investment | other
    public var kind: String
    public var currency: String
    /// Signed decimal string. Card/loan debt is negative.
    public var balance: String?
    public var availableBalance: String?
    public var balanceAsOf: String?
    public var mask: String?

    public var accountKind: AccountKind {
        switch kind.lowercased() {
        case "savings": return .savings
        case "card", "credit", "credit_card", "creditcard": return .creditCard
        case "ewallet", "e-wallet", "wallet": return .eWallet
        case "loan", "mortgage": return .loan
        case "investment": return .investment
        case "crypto": return .crypto
        case "bank", "checking", "current", "payroll": return .bank
        default: return .other
        }
    }
}

public struct SyncedTransaction: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var accountID: String
    /// ISO 8601 instant or YYYY-MM-DD.
    public var date: String
    /// Signed decimal string (+ money in, − money out) in `currency`.
    public var amount: String
    public var currency: String
    public var description: String
    public var merchant: String?
    public var category: String?
    public var pending: Bool
    public var balanceAfter: String?
}

public struct SyncResponse: Codable, Sendable {
    public var linkID: String
    public var status: String
    public var institutionName: String?
    public var accounts: [SyncedAccount]
    public var transactions: [SyncedTransaction]
    public var syncedAt: String
    public var warnings: [String]?
}
