import Foundation
import Security
import LocalAuthentication

/// Where API keys and tokens are kept. Chosen automatically: the strongest the device and
/// signing support, falling back only when that fails.
enum KeychainMode: String, CaseIterable, Identifiable {
    /// Synced through iCloud Keychain; BudgetFlow asks for Face ID / passcode before using them.
    case iCloud
    /// This iPhone only; the Keychain itself requires Face ID / passcode for every read.
    case faceID
    /// This iPhone only, no passcode set on the device.
    case deviceOnly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .iCloud: return "iCloud Keychain + Face ID"
        case .faceID: return "This iPhone + Face ID"
        case .deviceOnly: return "This iPhone"
        }
    }
}

/// Keychain wrapper for tokens and API keys (never stored in the JSON ledger).
///
/// The Keychain can't sync an item that requires biometrics, so synced items are gated by the
/// app instead: nothing is read until Face ID or the passcode succeeds.
enum Keychain {
    private static let service = "com.example.BudgetFlow.server"
    private static let modeKey = "keychain.mode"
    /// Every account BudgetFlow stores, so a mode change can migrate them all.
    static let knownAccounts = ["wallet-mcp-token", "binance-api-key", "binance-api-secret", "server-token"]

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]
    private static var authContext: LAContext?
    /// Set after the app password login: synced items (gated by the app, not the Keychain) become readable.
    private static var passwordUnlocked = false

    /// Where keys are actually stored now.
    static var mode: KeychainMode {
        KeychainMode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .deviceOnly
    }
    private static func record(_ m: KeychainMode) { UserDefaults.standard.set(m.rawValue, forKey: modeKey) }

    /// The strongest mode this device supports.
    static var preferred: KeychainMode {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? .iCloud : .deviceOnly
    }

    /// Why the current mode isn't the preferred one, if it isn't.
    static var fallbackReason: String?

    // MARK: - Public API

    static func set(_ value: String, for account: String) {
        record(write(value, for: account, mode: preferred))
        lock.locked { cache[account] = value }
    }

    static func get(_ account: String) -> String? {
        if let v = lock.locked({ cache[account] }) { return v }
        let ctx = lock.locked { authContext }
        // Synced items are gated by the app: nothing until Face ID / passcode succeeds.
        if mode == .faceID && ctx == nil { return nil }
        if mode == .iCloud && ctx == nil && !lock.locked({ passwordUnlocked }) { return nil }
        let v = read(account, context: ctx)
        if let v { lock.locked { cache[account] = v } }
        return v
    }

    static func delete(_ account: String) {
        SecItemDelete(baseQuery(account, anySync: true) as CFDictionary)
        lock.locked { cache[account] = nil }
    }

    /// Called after a successful Face ID / passcode check: reuses it to read keys without a
    /// second prompt, and moves keys to the preferred mode if they aren't there yet.
    static func adopt(_ context: LAContext) {
        context.touchIDAuthenticationAllowableReuseDuration = LATouchIDAuthenticationMaximumAllowableReuseDuration
        lock.locked { authContext = context }
        for account in knownAccounts {
            if let v = read(account, context: context) { lock.locked { cache[account] = v } }
        }
        upgradeIfNeeded()
    }

    static func unlockedByPassword() { lock.locked { passwordUnlocked = true } }

    /// Forget decrypted values when the app locks.
    static func forget() {
        guard mode != .deviceOnly else { return }
        lock.locked { cache.removeAll(); authContext = nil; passwordUnlocked = false; epoch += 1; inFlight = nil }
    }

    /// The one Face ID / passcode check in flight, shared by every caller so the user is asked once.
    private static var inFlight: Task<(Bool, Error?), Never>?
    /// True while the app lock screen is up: key reads wait for it instead of asking on their own.
    private static var appLockHolds = false
    /// Bumped by forget(): a check that finishes after the app relocked must not unlock the keys.
    private static var epoch = 0

    static func setAppLockHolds(_ on: Bool) { lock.locked { appLockHolds = on } }

    /// Runs one Face ID / passcode check, or joins the one already running. Adopts the context on success.
    static func authenticate(reason: String) async -> (Bool, Error?) {
        let task: Task<(Bool, Error?), Never>? = lock.locked {
            if authContext != nil { return nil }
            if let t = inFlight { return t }
            let started = epoch
            let t = Task<(Bool, Error?), Never> {
                let ctx = LAContext()
                ctx.localizedFallbackTitle = "Use Passcode"
                do {
                    let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                    guard ok else { return (false, nil) }
                    guard lock.locked({ epoch == started }) else { return (false, nil) }
                    adopt(ctx)
                    return (true, nil)
                } catch {
                    return (false, error)
                }
            }
            inFlight = t
            return t
        }
        guard let task else { return (true, nil) }
        let result = await task.value
        lock.locked { if inFlight == task { inFlight = nil } }
        return result
    }

    /// Makes sure keys are readable, asking for Face ID / passcode once if needed.
    /// While the app lock is showing, it never asks by itself: the lock's check unlocks the keys too.
    @discardableResult
    static func ensureUnlocked(reason: String = "Use your saved keys") async -> Bool {
        if let t = lock.locked({ inFlight }) { _ = await t.value }
        if lock.locked({ authContext != nil }) { return true }
        if mode == .iCloud && lock.locked({ passwordUnlocked }) { return true }
        let stored = knownAccounts.contains { exists($0) }
        if !stored || (mode == .deviceOnly && preferred == .deviceOnly) { return true }
        if lock.locked({ appLockHolds }) { return false }
        return await authenticate(reason: reason).0
    }

    /// Labels for every key the user can view and export.
    @MainActor static var exportable: [(account: String, label: String)] { [
        (FinanceStore.binanceKeyAccount, "Binance API key"),
        (FinanceStore.binanceSecretAccount, "Binance API secret"),
        (FinanceStore.walletTokenAccount, "Wallet token"),
        (BankClient.tokenAccount, "BudgetFlow server token"),
        (LicenseStore.keychainAccount, "BudgetFlow license"),
    ] }

    /// Always asks for Face ID / passcode (even if keys are already unlocked), then returns
    /// every saved key. Nothing is cached beyond what the normal unlock already keeps.
    /// Throws the LAError on failure; returns nil if the app locked while the prompt was up.
    @MainActor static func revealAll(reason: String) async throws -> [(label: String, value: String)]? {
        let started = lock.locked { epoch }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "Use Passcode"
        guard try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return nil }
        guard lock.locked({ epoch == started && !appLockHolds }) else { return nil }
        var out: [(label: String, value: String)] = []
        for (account, label) in exportable {
            let v = lock.locked({ cache[account] }) ?? read(account, context: ctx)
            if let v, !v.isEmpty { out.append((label, v)) }
        }
        return out
    }

    /// Rewrites stored keys in the preferred mode (needs the cache filled, i.e. after unlock).
    private static func upgradeIfNeeded() {
        let target = preferred
        guard mode != target else { return }
        let values = lock.locked { cache }
        var achieved = target
        for account in knownAccounts {
            guard let v = values[account] else { continue }
            let m = write(v, for: account, mode: target)
            if m != target { achieved = m }
        }
        record(achieved)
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

    /// Stores in `mode`, falling back iCloud → Face ID → plain only when the stronger one fails.
    /// Returns where it ended up.
    private static func write(_ value: String, for account: String, mode: KeychainMode) -> KeychainMode {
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
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                               .userPresence, nil) else {
                fallbackReason = "Face ID protection isn't available."
                return write(value, for: account, mode: .deviceOnly)
            }
            add[kSecAttrAccessControl as String] = access
        }
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess {
            if mode == preferred { fallbackReason = nil }
            return mode
        }
        switch mode {
        case .iCloud:
            fallbackReason = status == errSecMissingEntitlement
                ? "This signature doesn't allow iCloud Keychain, so keys stay on this iPhone."
                : "iCloud Keychain refused the key (\(status)), so it stays on this iPhone."
            return write(value, for: account, mode: .faceID)
        case .faceID:
            fallbackReason = "No passcode is set, so keys aren't protected by Face ID."
            return write(value, for: account, mode: .deviceOnly)
        case .deviceOnly:
            return .deviceOnly
        }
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

}

extension NSLock {
    fileprivate func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
