import Foundation
import CryptoKit
import BudgetFlowCore

struct CryptoKitVerifier: LicenseVerifier {
    let keys: [String: String]
    func isValid(signature: Data, message: Data, keyID: String) -> Bool {
        guard let b64 = keys[keyID], let raw = Data(base64Encoded: b64),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: message)
    }
}

struct StorePlan: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let entitlements: [String]
    let monthly_quota: Double?
    let requests_per_minute: Int?
}

struct APIKeyInfo: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let scopes: [String]
    let prefix: String
    let created_at: Int
    let last_used: Int?
    let revoked: Bool
}

struct AccountInfo: Decodable {
    struct Usage: Decodable { let month: String; let calls: Int; let quota: Int? }
    let email: String
    let plan: String
    let status: String
    let active: Bool
    let usage: Usage
}

/// Holds the license token (Keychain), its verified status, and talks to the seller's server.
@MainActor
final class LicenseStore: ObservableObject {
    static let shared = LicenseStore()
    static let changed = Notification.Name("BudgetFlowLicenseChanged")
    nonisolated static let keychainAccount = "budgetflow.license"

    @Published private(set) var status: LicenseStatus = .none
    @Published var plans: [StorePlan] = []
    @Published var keys: [APIKeyInfo] = []
    @Published var account: AccountInfo?
    @Published var busy = false
    @Published var message: String?
    @Published var paywall: ProFeature?

    let verifier = CryptoKitVerifier(keys: LicenseKeys.publicKeys)
    var token: String? { Keychain.get(Self.keychainAccount) }

    init() { reload() }

    /// Personal builds (no seller key) are fully unlocked.
    var sellingEnabled: Bool { LicenseKeys.sellingEnabled }
    func allows(_ f: ProFeature) -> Bool { !sellingEnabled || status.allows(f) }

    /// Synchronous check for non-UI code (forecast model choice, server start).
    nonisolated static func allowsNow(_ f: ProFeature) -> Bool {
        guard LicenseKeys.sellingEnabled else { return true }
        return License.status(token: Keychain.get(keychainAccount), verifier: CryptoKitVerifier(keys: LicenseKeys.publicKeys)).allows(f)
    }

    func reload() {
        status = License.status(token: token, verifier: verifier)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Stores a token only if it verifies.
    @discardableResult
    func apply(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch License.status(token: t, verifier: verifier) {
        case .active, .grace:
            Keychain.set(t, for: Self.keychainAccount)
            reload()
            message = "License activated."
            return true
        case .expired:
            message = "This license has expired. Renew your subscription, then tap Refresh."
        default:
            message = "That license key isn't valid for this app."
        }
        return false
    }

    func signOut() {
        Keychain.delete(Self.keychainAccount)
        keys = []; account = nil
        reload()
    }

    /// budgetflow://license?token=…
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "budgetflow", url.host == "license",
              let t = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value else { return false }
        apply(t)
        return true
    }

    // MARK: - Server

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, auth: Bool = true) async throws -> Data {
        guard let base = LicenseKeys.storeURL else { throw StoreError("This build has no store configured.") }
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 30
        if auth, let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
            throw StoreError(msg ?? "Server returned HTTP \(code).")
        }
        return data
    }

    struct StoreError: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            do { try await work() } catch { message = error.localizedDescription }
            busy = false
        }
    }

    func loadPlans() {
        run {
            struct R: Decodable { let plans: [StorePlan] }
            self.plans = try JSONDecoder().decode(R.self, from: try await self.request("v1/billing/plans", auth: false)).plans
        }
    }

    /// Returns the Stripe Checkout URL to open in Safari.
    func checkoutURL(plan: String, email: String?) async -> URL? {
        busy = true
        defer { busy = false }
        do {
            var body: [String: Any] = ["plan": plan]
            if let email, !email.isEmpty { body["email"] = email }
            let obj = try JSONSerialization.jsonObject(with: try await request("v1/billing/checkout", method: "POST", body: body, auth: false)) as? [String: Any]
            return (obj?["url"] as? String).flatMap(URL.init(string:))
        } catch { message = error.localizedDescription; return nil }
    }

    func portalURL() async -> URL? {
        do {
            let obj = try JSONSerialization.jsonObject(with: try await request("v1/billing/portal", method: "POST")) as? [String: Any]
            return (obj?["url"] as? String).flatMap(URL.init(string:))
        } catch { message = error.localizedDescription; return nil }
    }

    func refresh(silent: Bool = false) {
        guard token != nil, LicenseKeys.storeURL != nil else { return }
        Task {
            do {
                let obj = try JSONSerialization.jsonObject(with: try await request("v1/license/refresh", method: "POST")) as? [String: Any]
                if let t = obj?["license"] as? String { Keychain.set(t, for: Self.keychainAccount); reload(); if !silent { message = "License refreshed." } }
            } catch { if !silent { message = error.localizedDescription } }
        }
    }

    func refreshIfNeeded() { if License.needsRefresh(status) { refresh(silent: true) } }

    func loadAccount() {
        run {
            self.account = try JSONDecoder().decode(AccountInfo.self, from: try await self.request("v1/me"))
            struct K: Decodable { let keys: [APIKeyInfo] }
            self.keys = try JSONDecoder().decode(K.self, from: try await self.request("v1/keys")).keys
        }
    }

    /// Returns the full key (shown once).
    func createKey(name: String, scopes: [String]) async -> String? {
        do {
            let obj = try JSONSerialization.jsonObject(with: try await request("v1/keys", method: "POST", body: ["name": name, "scopes": scopes])) as? [String: Any]
            loadAccount()
            return obj?["key"] as? String
        } catch { message = error.localizedDescription; return nil }
    }

    func revoke(_ id: String) {
        run {
            _ = try await self.request("v1/keys/\(id)", method: "DELETE")
            self.loadAccount()
        }
    }
}
