import Foundation
import Security
import LocalAuthentication

/// How API keys and tokens are kept in the Keychain.
enum KeychainMode: String, CaseIterable, Identifiable {
    /// This iPhone only, readable after the first unlock (the original behavior).
    case deviceOnly
    /// This iPhone only, and every read needs Face ID / Touch ID or the passcode.
    case faceID
    /// Synced through iCloud Keychain to your other devices signed in with the same Apple ID.
    case iCloud

    var id: String { rawValue }
    var title: String {
        switch self {
        case .deviceOnly: return "This iPhone"
        case .faceID: return "This iPhone + Face ID"
        case .iCloud: return "iCloud Keychain"
        }
    }
}

/// Keychain wrapper for tokens and API keys (never stored in the JSON ledger).
///
/// Items protected with Face ID can't sync, and synced items can't require Face ID, so the
/// user picks one mode and every stored secret is rewritten when it changes.
enum Keychain {
    private static let service = "com.example.BudgetFlow.server"
    private static let modeKey = "keychain.mode"
    /// Every account BudgetFlow stores, so a mode change can migrate them all.
    static let knownAccounts = ["wallet-mcp-token", "binance-api-key", "binance-api-secret", "server-token"]

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]
    private static var authContext: LAContext?

    static var mode: KeychainMode {
        KeychainMode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .deviceOnly
    }

    // MARK: - Public API

    static func set(_ value: String, for account: String) {
        write(value, for: account, mode: mode)
        lock.locked { cache[account] = value }
    }

    static func get(_ account: String) -> String? {
        if let v = lock.locked({ cache[account] }) { return v }
        let v = read(account, context: lock.locked { authContext })
        if let v { lock.locked { cache[account] = v } }
        return v
    }

    static func delete(_ account: String) {
        SecItemDelete(baseQuery(account, anySync: true) as CFDictionary)
        lock.locked { cache[account] = nil }
    }

    /// Called by the app lock after a successful Face ID / passcode check: reuses that
    /// authentication to read protected items without a second prompt.
    static func adopt(_ context: LAContext) {
        context.touchIDAuthenticationAllowableReuseDuration = LATouchIDAuthenticationMaximumAllowableReuseDuration
        lock.locked { authContext = context }
        preload(context: context)
    }

    /// Forget decrypted values (app locked or backgrounded in Face ID mode).
    static func forget() {
        guard mode == .faceID else { return }
        lock.locked { cache.removeAll(); authContext = nil }
    }

    /// In Face ID mode, makes sure secrets are readable, asking once if needed.
    @discardableResult
    static func ensureUnlocked(reason: String = "Use your saved keys") async -> Bool {
        guard mode == .faceID else { return true }
        if lock.locked({ authContext != nil }) { return true }
        let needsAuth = knownAccounts.contains { exists($0) }
        guard needsAuth else { return true }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "Use Passcode"
        do {
            guard try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return false }
            adopt(ctx)
            return true
        } catch {
            return false
        }
    }

    /// Rewrites every stored secret under the new mode. Asks for Face ID first if leaving Face ID mode.
    static func migrate(to newMode: KeychainMode) async -> Bool {
        let old = mode
        guard old != newMode else { return true }
        if old == .faceID, !(await ensureUnlocked(reason: "Move your saved keys")) { return false }
        var values: [String: String] = [:]
        for account in knownAccounts { if let v = get(account) { values[account] = v } }
        for (account, value) in values {
            SecItemDelete(baseQuery(account, anySync: true) as CFDictionary)
            guard write(value, for: account, mode: newMode) else {
                // Put it back the old way rather than lose it.
                write(value, for: account, mode: old)
                return false
            }
        }
        UserDefaults.standard.set(newMode.rawValue, forKey: modeKey)
        return true
    }

    static var iCloudKeychainLikelyAvailable: Bool { FileManager.default.ubiquityIdentityToken != nil }

    // MARK: - Internals

    private static func baseQuery(_ account: String, anySync: Bool) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if anySync { q[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny }
        return q
    }

    @discardableResult
    private static func write(_ value: String, for account: String, mode: KeychainMode) -> Bool {
        SecItemDelete(baseQuery(account, anySync: true) as CFDictionary)
        var add = baseQuery(account, anySync: false)
        add[kSecValueData as String] = Data(value.utf8)
        switch mode {
        case .deviceOnly:
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        case .iCloud:
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            add[kSecAttrSynchronizable as String] = kCFBooleanTrue
        case .faceID:
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                               .userPresence, &error) else {
                return write(value, for: account, mode: .deviceOnly)
            }
            add[kSecAttrAccessControl as String] = access
        }
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess && mode == .faceID {
            // No passcode set: fall back so the key isn't lost.
            return write(value, for: account, mode: .deviceOnly)
        }
        return status == errSecSuccess
    }

    private static func read(_ account: String, context: LAContext?) -> String? {
        var q = baseQuery(account, anySync: true)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if let context {
            q[kSecUseAuthenticationContext as String] = context
        } else {
            // Never pop a Face ID sheet from a computed property; protected items read as nil until unlocked.
            let quiet = LAContext()
            quiet.interactionNotAllowed = true
            q[kSecUseAuthenticationContext as String] = quiet
        }
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// True if an item exists, without decrypting it (no prompt).
    private static func exists(_ account: String) -> Bool {
        var q = baseQuery(account, anySync: true)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let quiet = LAContext()
        quiet.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = quiet
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    private static func preload(context: LAContext) {
        for account in knownAccounts {
            if let v = read(account, context: context) { lock.locked { cache[account] = v } }
        }
    }
}

extension NSLock {
    fileprivate func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
