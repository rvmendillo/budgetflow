import SwiftUI
import BudgetFlowCore

@main
struct BudgetFlowApp: App {
    @StateObject private var store: FinanceStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uiTesting") {
            // UI tests start from an empty, throw-away ledger.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("uitest-\(UUID().uuidString)", isDirectory: true)
            _store = StateObject(wrappedValue: FinanceStore(directory: dir))
        } else {
            _store = StateObject(wrappedValue: FinanceStore())
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(Brand.teal)
                .onOpenURL { url in store.handleOpenURL(url) }
                .onAppear {
                    if ProcessInfo.processInfo.arguments.contains("-sampleData") && !store.hasData { store.loadSampleData() }
                    store.scanDropFolder()
                    if !ProcessInfo.processInfo.arguments.contains("-uiTesting") { store.autoSyncWallet() }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        store.scanDropFolder()
                        if !ProcessInfo.processInfo.arguments.contains("-uiTesting") { store.autoSyncWallet() }
                    }
                }
        }
    }
}
