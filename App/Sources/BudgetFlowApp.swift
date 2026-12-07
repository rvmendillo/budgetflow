import SwiftUI
import BudgetFlowCore

@main
struct BudgetFlowApp: App {
    @StateObject private var store: FinanceStore
    @StateObject private var lock: AppLock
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
            LocalAPIServer.shared.start()
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(lock)
                .overlay { if lock.isLocked || lock.isObscured { LockScreen(lock: lock).transition(.opacity) } }
                .tint(Brand.teal)
                .onOpenURL { url in store.handleOpenURL(url) }
                .onAppear {
                    if lock.isLocked { Task { await lock.unlock() } }
                    if ProcessInfo.processInfo.arguments.contains("-sampleData") && !store.hasData { store.loadSampleData() }
                    store.scanDropFolder()
                    if !ProcessInfo.processInfo.arguments.contains("-uiTesting") { store.autoSyncWallet() }
                }
                .onChange(of: scenePhase) { _, phase in
                    lock.scenePhaseChanged(phase)
                    if phase == .background { LocalAPIServer.shared.enteredBackground() }
                    if phase == .active, !ProcessInfo.processInfo.arguments.contains("-uiTesting") {
                        LocalAPIServer.shared.endBackground()
                        LocalAPIServer.shared.start()
                    }
                    if phase == .active {
                        store.scanDropFolder()
                        if !ProcessInfo.processInfo.arguments.contains("-uiTesting") { store.autoSyncWallet() }
                    }
                }
        }
    }
}
