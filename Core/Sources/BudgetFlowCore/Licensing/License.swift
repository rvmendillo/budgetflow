import Foundation

/// Paid features. Free: import, records, insights, budgets, statistical forecast.
public enum Entitlement: String, Codable, CaseIterable, Sendable {
    /// BudgetFlow Pro: ML forecast models, crypto forecast, widgets & automations, local API, Wallet live sync.
    case pro
    /// Developer API keys on the hosted server.
    case api
    /// The seller's own copy: everything unlocked.
    case owner
}

/// A feature the app may lock behind an entitlement.
public enum ProFeature: String, CaseIterable, Sendable {
    case mlForecast, cryptoForecast, widgets, localAPI, walletLive, developerAPI

    public var title: String {
        switch self {
        case .mlForecast: return "Machine-learning forecast"
        case .cryptoForecast: return "Crypto forecast"
        case .widgets: return "Widgets & automations"
        case .localAPI: return "Local API"
        case .walletLive: return "Wallet live sync"
        case .developerAPI: return "Developer API"
        }
    }

    public var requires: Entitlement { self == .developerAPI ? .api : .pro }
}

/// The signed claims inside a license token (`base64url(payload).base64url(Ed25519 signature)`).
public struct LicensePayload: Codable, Hashable, Sendable {
    public var v: Int
    public var sub: String
    public var email: String
    public var plan: String
    public var ent: [String]
    public var iat: Int
    public var exp: Int
    public var kid: String

    public var entitlements: Set<Entitlement> { Set(ent.compactMap(Entitlement.init(rawValue:))) }
}

/// Checks an Ed25519 signature. The app implements it with CryptoKit; tests use a fake.
public protocol LicenseVerifier: Sendable {
    func isValid(signature: Data, message: Data, keyID: String) -> Bool
}

public enum LicenseStatus: Equatable, Sendable {
    case none
    case invalid
    case active(LicensePayload)
    /// Past `exp` but within the grace period: features stay on while the app refreshes.
    case grace(LicensePayload, daysLeft: Int)
    case expired(LicensePayload)

    public var payload: LicensePayload? {
        switch self {
        case .active(let p), .grace(let p, _), .expired(let p): return p
        default: return nil
        }
    }

    public var entitlements: Set<Entitlement> {
        switch self {
        case .active(let p), .grace(let p, _): return p.entitlements
        default: return []
        }
    }

    public func allows(_ feature: ProFeature) -> Bool {
        let e = entitlements
        return e.contains(.owner) || e.contains(feature.requires)
    }
}

public enum License {
    public static let graceSeconds = 7 * 86_400
    /// Refresh when less than this remains.
    public static let refreshBeforeSeconds = 10 * 86_400

    static func base64URL(_ s: Substring) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }

    /// Splits and decodes a token; nil when malformed (signature not checked).
    public static func parse(_ token: String) -> (payload: LicensePayload, message: Data, signature: Data)? {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 2, let msg = base64URL(parts[0]), let sig = base64URL(parts[1]),
              let p = try? JSONDecoder().decode(LicensePayload.self, from: msg) else { return nil }
        return (p, msg, sig)
    }

    public static func status(token: String?, verifier: LicenseVerifier, now: Date = Date()) -> LicenseStatus {
        guard let token, !token.isEmpty else { return .none }
        guard let parsed = parse(token), parsed.payload.v == 1,
              verifier.isValid(signature: parsed.signature, message: parsed.message, keyID: parsed.payload.kid) else { return .invalid }
        let p = parsed.payload
        let t = Int(now.timeIntervalSince1970)
        if t <= p.exp { return .active(p) }
        if t <= p.exp + graceSeconds { return .grace(p, daysLeft: max(0, (p.exp + graceSeconds - t) / 86_400)) }
        return .expired(p)
    }

    public static func needsRefresh(_ status: LicenseStatus, now: Date = Date()) -> Bool {
        guard let p = status.payload else { return false }
        if case .expired = status { return true }
        return p.exp - Int(now.timeIntervalSince1970) < refreshBeforeSeconds
    }
}
