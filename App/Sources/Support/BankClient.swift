import Foundation
import BudgetFlowCore

/// Talks to the BudgetFlow companion server. Bank credentials never pass through the app: the user signs in
/// on the provider's page (opened in a web authentication session) and the server keeps provider tokens.
struct BankClient {
    enum Failure: LocalizedError {
        case notConfigured
        case badURL
        case http(Int, String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Add your BudgetFlow server address and token first."
            case .badURL: return "Invalid server address. Use https://… (or http:// on your local network)."
            case .http(let code, let message): return message.isEmpty ? "The server returned HTTP \(code)." : message
            case .invalidResponse: return "The server returned an unexpected response."
            }
        }
    }

    static let callbackScheme = "budgetflow"
    static let appRedirect = "budgetflow://bank-callback"
    static let tokenAccount = "server-token"

    let baseURL: URL
    let token: String
    var session: URLSession = .shared

    init(baseURLString: String?, token: String?) throws {
        guard let s = baseURLString?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
              let token, !token.isEmpty else { throw Failure.notConfigured }
        guard let url = URL(string: s.hasSuffix("/") ? String(s.dropLast()) : s), let scheme = url.scheme,
              scheme == "https" || scheme == "http", url.host != nil else { throw Failure.badURL }
        self.baseURL = url
        self.token = token
    }

    struct WidgetFeedResponse: Decodable { let url: String }

    /// Publishes the dashboard so widget apps can read it at a keyed URL while the iPhone app is closed.
    func putWidgetFeed(_ json: Data) async throws -> WidgetFeedResponse {
        try JSONDecoder().decode(WidgetFeedResponse.self, from: try await request("/v1/widget", method: "PUT", raw: json))
    }

    func rotateWidgetKey() async throws -> WidgetFeedResponse {
        try JSONDecoder().decode(WidgetFeedResponse.self, from: try await request("/v1/widget/rotate", method: "POST"))
    }

    func deleteWidgetFeed() async throws { _ = try await request("/v1/widget", method: "DELETE") }

    private func request(_ path: String, method: String = "GET", body: Encodable? = nil, raw: Data? = nil) async throws -> Data {
        guard let url = URL(string: baseURL.absoluteString + path) else { throw Failure.badURL }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        } else if let raw {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = raw
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            struct ServerError: Decodable { let error: String?; let message: String? }
            let msg = (try? JSONDecoder().decode(ServerError.self, from: data)).flatMap { $0.message ?? $0.error } ?? ""
            throw Failure.http(http.statusCode, msg)
        }
        return data
    }

    func health() async throws -> ServerHealth {
        try JSONDecoder().decode(ServerHealth.self, from: try await request("/v1/health"))
    }

    func institutions(provider: String) async throws -> [ServerInstitution] {
        try JSONDecoder().decode([ServerInstitution].self, from: try await request("/v1/providers/\(provider)/institutions"))
    }

    func createLink(provider: String, institutionID: String?, fromDate: String?) async throws -> CreateLinkResponse {
        let body = CreateLinkRequest(provider: provider, institutionID: institutionID, appRedirect: BankClient.appRedirect, fromDate: fromDate)
        return try JSONDecoder().decode(CreateLinkResponse.self, from: try await request("/v1/links", method: "POST", body: body))
    }

    func status(linkID: String) async throws -> LinkStatusResponse {
        try JSONDecoder().decode(LinkStatusResponse.self, from: try await request("/v1/links/\(linkID)"))
    }

    func sync(linkID: String) async throws -> SyncResponse {
        try JSONDecoder().decode(SyncResponse.self, from: try await request("/v1/links/\(linkID)/sync", method: "POST", body: [String: String]()))
    }

    func refresh(linkID: String) async throws -> CreateLinkResponse {
        try JSONDecoder().decode(CreateLinkResponse.self,
                                 from: try await request("/v1/links/\(linkID)/refresh", method: "POST", body: ["appRedirect": BankClient.appRedirect]))
    }

    func remove(linkID: String) async throws {
        _ = try await request("/v1/links/\(linkID)", method: "DELETE")
    }

    /// Parses `budgetflow://bank-callback?link=…&status=ok|error&message=…`.
    static func parseCallback(_ url: URL) -> (linkID: String, ok: Bool, message: String?)? {
        guard url.scheme == callbackScheme, url.host == "bank-callback",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let link = items.first(where: { $0.name == "link" })?.value else { return nil }
        let status = items.first { $0.name == "status" }?.value
        return (link, status == "ok", items.first { $0.name == "message" }?.value)
    }
}

private struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
