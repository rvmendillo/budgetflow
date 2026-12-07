import SwiftUI
import LocalAuthentication

/// Locks BudgetFlow behind Face ID / Touch ID, falling back to the iPhone passcode.
/// Settings live in UserDefaults (this device only), not in the ledger or backups.
@MainActor
final class AppLock: ObservableObject {
    enum Delay: Int, CaseIterable, Identifiable {
        case immediately = 0, oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .immediately: return "Immediately"
            case .oneMinute: return "After 1 minute"
            case .fiveMinutes: return "After 5 minutes"
            case .fifteenMinutes: return "After 15 minutes"
            }
        }
    }

    @Published var isEnabled: Bool { didSet { defaults.set(isEnabled, forKey: "appLock.enabled"); if !isEnabled { isLocked = false } } }
    @Published var delay: Delay { didSet { defaults.set(delay.rawValue, forKey: "appLock.delay") } }
    @Published private(set) var isLocked: Bool
    /// Hides balances in the app switcher whenever the app isn't active.
    @Published private(set) var isObscured = false
    @Published private(set) var lastError: String?
    private var backgroundedAt: Date?
    private var authenticating = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, disabled: Bool = false) {
        self.defaults = defaults
        let on = !disabled && defaults.bool(forKey: "appLock.enabled")
        isEnabled = on
        delay = Delay(rawValue: defaults.integer(forKey: "appLock.delay")) ?? .immediately
        isLocked = on
    }

    /// "Face ID", "Touch ID", "Optic ID" or "Passcode" — what this device will ask for.
    var methodName: String {
        let ctx = LAContext()
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? "Passcode" : "Unavailable"
        }
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    var symbolName: String {
        switch methodName {
        case "Face ID": return "faceid"
        case "Touch ID": return "touchid"
        case "Optic ID": return "opticid"
        default: return "lock.fill"
        }
    }

    var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    /// Turning the lock on requires a successful check first, so nobody locks themselves out.
    func setEnabled(_ on: Bool) async {
        guard on else { isEnabled = false; return }
        if await authenticate(reason: "Turn on the app lock") { isEnabled = true }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            isObscured = true
            if backgroundedAt == nil { backgroundedAt = Date() }
        case .inactive:
            isObscured = true
        case .active:
            isObscured = false
            if isEnabled, let at = backgroundedAt, Date().timeIntervalSince(at) >= Double(delay.rawValue) { isLocked = true; Keychain.forget() }
            backgroundedAt = nil
            if isLocked { Task { await unlock() } }
        @unknown default:
            break
        }
    }

    func unlock() async {
        guard isLocked else { return }
        if await authenticate(reason: "Unlock BudgetFlow") { isLocked = false }
    }

    func lockNow() { if isEnabled { isLocked = true; Keychain.forget() } }

    /// Biometrics first; the system offers the iPhone passcode if they fail or aren't set up.
    private func authenticate(reason: String) async -> Bool {
        guard !authenticating else { return false }
        authenticating = true
        defer { authenticating = false }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "Use Passcode"
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            lastError = "Set up Face ID, Touch ID or a passcode in Settings to use the app lock."
            return false
        }
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            lastError = nil
            if ok { Keychain.adopt(ctx) }
            return ok
        } catch {
            let code = (error as? LAError)?.code
            lastError = (code == .userCancel || code == .appCancel || code == .systemCancel) ? nil : error.localizedDescription
            return false
        }
    }
}

/// Full-screen cover shown while locked, and a plain cover in the app switcher.
struct LockScreen: View {
    @ObservedObject var lock: AppLock

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            if lock.isLocked {
                VStack(spacing: 18) {
                    BrandMark(size: 72)
                    Text("BudgetFlow is locked").font(.title3.weight(.semibold))
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Label("Unlock with \(lock.methodName)", systemImage: lock.symbolName).frame(minWidth: 220)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    if let e = lock.lastError {
                        Text(e).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                    }
                }
            } else {
                BrandMark(size: 72)
            }
        }
    }
}

/// Settings section for the lock.
struct AppLockSettings: View {
    @ObservedObject var lock: AppLock

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { lock.isEnabled }, set: { on in Task { await lock.setEnabled(on) } })) {
                Label("Require \(lock.methodName)", systemImage: lock.symbolName)
            }
            .disabled(!lock.isAvailable)
            if lock.isEnabled {
                Picker("Lock", selection: $lock.delay) {
                    ForEach(AppLock.Delay.allCases) { Text($0.title).tag($0) }
                }
                Button("Lock now") { lock.lockNow() }
            }
            KeychainModePicker()
        } header: {
            Text("Privacy")
        } footer: {
            Text(lock.isAvailable
                 ? "Asks for \(lock.methodName) when BudgetFlow opens; if it fails, your iPhone passcode works too. Balances are hidden in the app switcher either way."
                 : "Set up Face ID, Touch ID or a passcode in the iPhone's Settings to use the app lock.")
        }
    }
}

/// Where API keys and tokens live: this iPhone, this iPhone behind Face ID, or iCloud Keychain.
struct KeychainModePicker: View {
    @State private var mode = Keychain.mode
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Picker(selection: Binding(get: { mode }, set: { change(to: $0) })) {
            ForEach(KeychainMode.allCases) { Text($0.title).tag($0) }
        } label: {
            Label("Keep keys in", systemImage: "key.fill")
        }
        .disabled(working)
        Text(detail).font(.caption).foregroundStyle(.secondary)
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }

    private var detail: String {
        switch mode {
        case .deviceOnly:
            return "Wallet token, Binance keys and server token stay on this iPhone and aren't in backups."
        case .faceID:
            return "Keys stay on this iPhone and are decrypted only after Face ID or your passcode. Syncs ask once per unlock."
        case .iCloud:
            return "Keys sync through iCloud Keychain (end-to-end encrypted) to your other devices running BudgetFlow. Every device needs the same bundle ID and signing team — keep both the same when re-signing with Feather."
                + (Keychain.iCloudKeychainLikelyAvailable ? "" : " iCloud doesn't look signed in on this iPhone.")
        }
    }

    private func change(to new: KeychainMode) {
        guard new != mode else { return }
        working = true
        Task { @MainActor in
            if await Keychain.migrate(to: new) { mode = new; error = nil }
            else { error = "Couldn't move your keys. They're still stored as before." }
            working = false
        }
    }
}
