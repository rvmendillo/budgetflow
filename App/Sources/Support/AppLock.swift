import SwiftUI
import LocalAuthentication
import CryptoKit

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
    @Published private(set) var isLocked: Bool { didSet { Keychain.setAppLockHolds(isLocked) } }
    /// Runs after each successful unlock (e.g. the syncs that were skipped while locked).
    var onUnlocked: (() -> Void)?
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
        Keychain.setAppLockHolds(on)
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
        guard isLocked, !authenticating else { return }
        if await authenticate(reason: "Unlock BudgetFlow") {
            isLocked = false
            onUnlocked?()
        }
    }

    // MARK: Password login (fillable from iCloud Keychain)

    /// A salted, stretched hash is kept on this device; the password itself is never stored by BudgetFlow.
    var hasPassword: Bool { defaults.data(forKey: "appLock.pwHash") != nil }

    func setPassword(_ password: String?) {
        guard let password, !password.isEmpty else {
            defaults.removeObject(forKey: "appLock.pwHash"); defaults.removeObject(forKey: "appLock.pwSalt")
            objectWillChange.send(); return
        }
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        defaults.set(salt, forKey: "appLock.pwSalt")
        defaults.set(Self.hash(password, salt: salt), forKey: "appLock.pwHash")
        objectWillChange.send()
    }

    /// Unlocks with the app password. Keys protected by Face ID-only storage still ask for Face ID when used.
    func unlock(password: String) -> Bool {
        guard let salt = defaults.data(forKey: "appLock.pwSalt"), let stored = defaults.data(forKey: "appLock.pwHash") else { return false }
        guard Self.hash(password, salt: salt) == stored else { lastError = "Wrong password."; return false }
        lastError = nil
        isLocked = false
        Keychain.unlockedByPassword()
        onUnlocked?()
        return true
    }

    private static func hash(_ password: String, salt: Data) -> Data {
        var digest = Data(SHA256.hash(data: salt + Data(password.utf8)))
        for _ in 0..<50_000 { digest = Data(SHA256.hash(data: digest + salt)) }
        return digest
    }

    func lockNow() { if isEnabled { isLocked = true; Keychain.forget() } }

    /// Biometrics first; the system offers the iPhone passcode if they fail or aren't set up.
    private func authenticate(reason: String) async -> Bool {
        guard !authenticating else { return false }
        authenticating = true
        defer { authenticating = false }
        var error: NSError?
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            lastError = "Set up Face ID, Touch ID or a passcode in Settings to use the app lock."
            return false
        }
        let (ok, err) = await Keychain.authenticate(reason: reason)
        if ok { lastError = nil; return true }
        let code = (err as? LAError)?.code
        lastError = (err == nil || code == .userCancel || code == .appCancel || code == .systemCancel) ? nil : err?.localizedDescription
        return false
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
                    Text("BudgetFlow is locked").font(BFFont.title3.weight(.semibold))
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Label("Unlock with \(lock.methodName)", systemImage: lock.symbolName).frame(minWidth: 220)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    if lock.hasPassword { PasswordLogin(lock: lock) }
                    if let e = lock.lastError {
                        Text(e).font(BFFont.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                    }
                }
            } else {
                BrandMark(size: 72)
            }
        }
    }
}

/// Password sign-in on the lock screen; iOS offers saved passwords from iCloud Keychain after Face ID.
private struct PasswordLogin: View {
    @ObservedObject var lock: AppLock
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack { Rectangle().frame(height: 1).opacity(0.2); Text("or").font(BFFont.caption).foregroundStyle(.secondary); Rectangle().frame(height: 1).opacity(0.2) }
                .frame(width: 220)
            TextField("Username", text: .constant("BudgetFlow"))
                .textContentType(.username).frame(width: 0, height: 0).opacity(0)
            SecureField("App password", text: $password)
                .textContentType(.password)
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(login)
                .padding(10)
                .frame(width: 240)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            Button(action: login) {
                Label("Log in with password", systemImage: "key.icloud").frame(minWidth: 220)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(password.isEmpty)
        }
    }

    private func login() {
        if lock.unlock(password: password) { password = "" }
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
                AppPasswordRow(lock: lock)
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

/// Shows where keys are stored. Chosen automatically; falls back only if the stronger mode isn't supported.
struct KeychainModePicker: View {
    var body: some View {
        LabeledContent {
            Text(Keychain.mode.title)
        } label: {
            Label("Saved keys", systemImage: "key.fill")
        }
        Text(detail).font(BFFont.caption).foregroundStyle(.secondary)
    }

    private var detail: String {
        var text: String
        switch Keychain.mode {
        case .iCloud:
            text = "Wallet token, Binance keys and server token sync through iCloud Keychain (end-to-end encrypted) and are only used after Face ID or your passcode. Keep the same bundle ID and certificate team when re-signing with Feather so other devices can read them."
        case .faceID:
            text = "Keys stay on this iPhone and are decrypted only after Face ID or your passcode."
        case .deviceOnly:
            text = "Keys stay on this iPhone and aren't in backups."
        }
        if let why = Keychain.fallbackReason { text += " " + why }
        return text
    }
}

/// Set or remove the app password used by "Log in with password".
struct AppPasswordRow: View {
    @ObservedObject var lock: AppLock
    @State private var editing = false
    @State private var first = ""
    @State private var second = ""

    var body: some View {
        Button(lock.hasPassword ? "Change app password" : "Add app password") { editing = true }
        if lock.hasPassword {
            Button("Remove app password", role: .destructive) { lock.setPassword(nil) }
        }
        EmptyView().sheet(isPresented: $editing) {
            NavigationStack {
                Form {
                    Section {
                        TextField("Username", text: .constant("BudgetFlow")).textContentType(.username).disabled(true)
                        SecureField("New password", text: $first).textContentType(.newPassword)
                        SecureField("Repeat password", text: $second).textContentType(.newPassword)
                    } footer: {
                        Text("Lets you log in from the lock screen without Face ID. Save it in the Passwords app (as \"BudgetFlow\") so iCloud Keychain can fill it after Face ID on any of your devices.")
                    }
                }
                .navigationTitle("App password")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { lock.setPassword(first); first = ""; second = ""; editing = false }
                            .disabled(first.count < 4 || first != second)
                    }
                }
            }
        }
    }
}
