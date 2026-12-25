import SwiftUI
import BudgetFlowCore

@main
struct BudgetFlowApp: App {
    @StateObject private var store: FinanceStore
    @StateObject private var lock: AppLock
    @StateObject private var license = LicenseStore.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let args = ProcessInfo.processInfo.arguments
        _lock = StateObject(wrappedValue: AppLock(disabled: args.contains("-uiTesting")))
        if args.contains("-uiTesting") {
            // UI tests start from an empty, throw-away ledger.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("uitest-\(UUID().uuidString)", isDirectory: true)
            _store = StateObject(wrappedValue: FinanceStore(directory: dir))
        } else {
            _store = StateObject(wrappedValue: FinanceStore())
            if LicenseStore.allowsNow(.localAPI) { LocalAPIServer.shared.start() }
        }
        Self.styleNavigationBars()
    }

    /// Montserrat Light titles in every navigation bar.
    private static func styleNavigationBars() {
        let nav = UINavigationBar.appearance()
        nav.largeTitleTextAttributes = [.font: BFFont.uiFont(32, "Montserrat-Light")]
        nav.titleTextAttributes = [.font: BFFont.uiFont(17, "Montserrat-Medium")]
        UISegmentedControl.appearance().setTitleTextAttributes([.font: BFFont.uiFont(13, "Montserrat-Medium")], for: .normal)
        UITabBarItem.appearance().setTitleTextAttributes([.font: BFFont.uiFont(10, "Montserrat-Medium")], for: .normal)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(lock)
                .environmentObject(license)
                .overlay { if lock.isLocked || lock.isObscured { LockScreen(lock: lock).transition(.opacity) } }
                .tint(Brand.teal)
                .font(BFFont.body)
                .onOpenURL { url in if !license.handle(url) { store.handleOpenURL(url) } }
                .onAppear {
                    lock.onUnlocked = { [store, license] in
                        // autoSyncWallet also refreshes crypto; otherwise refresh crypto alone.
                        if !ProcessInfo.processInfo.arguments.contains("-uiTesting") && license.allows(.walletLive) { store.autoSyncWallet() }
                        else { Task { await store.syncCrypto(silent: true) } }
                    }
                    // Cold launch: scenePhase may already be active; unlock() ignores a duplicate.
                    if lock.isLocked && scenePhase == .active { Task { await lock.unlock() } }
                    if ProcessInfo.processInfo.arguments.contains("-sampleData") && !store.hasData { store.loadSampleData() }
                    store.scanDropFolder()
                    Task { await store.refreshFX() }
                    if !ProcessInfo.processInfo.arguments.contains("-uiTesting") && license.allows(.walletLive) { store.autoSyncWallet() }
                }
                .onChange(of: scenePhase) { _, phase in
                    lock.scenePhaseChanged(phase)
                    if phase == .background { LocalAPIServer.shared.enteredBackground() }
                    if phase == .active, !ProcessInfo.processInfo.arguments.contains("-uiTesting") {
                        LocalAPIServer.shared.endBackground()
                        if license.allows(.localAPI) { LocalAPIServer.shared.start() }
                        license.refreshIfNeeded()
                    }
                    if phase == .active {
                        store.scanDropFolder()
                        if !ProcessInfo.processInfo.arguments.contains("-uiTesting") && license.allows(.walletLive) { store.autoSyncWallet() }
                    }
                }
        }
    }
}
