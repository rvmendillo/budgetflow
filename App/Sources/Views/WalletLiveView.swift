import SwiftUI
import BudgetFlowCore

struct WalletLiveView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var token = ""

    var body: some View {
        List {
            Section {
                SecureField(store.walletToken == nil ? "Wallet MCP token" : "Token saved — paste to replace", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save token") { store.saveWalletToken(token); token = "" }
                    .disabled(token.isEmpty)
                if store.walletToken != nil {
                    Button(role: .destructive) { store.saveWalletToken("") } label: { Text("Remove token") }
                }
            } header: {
                Text("Wallet by BudgetBakers")
            } footer: {
                Text("Create a read-only token at web.budgetbakers.com/settings/mcp-server. It is stored in this iPhone's Keychain and sent only to mcp.wallet.budgetbakers.com.")
            }
            if store.pendingWalletDeleteCount > 0 {
                Section {
                    Label("\(store.pendingWalletDeleteCount) delete\(store.pendingWalletDeleteCount == 1 ? "" : "s") waiting to reach Wallet", systemImage: "clock.arrow.circlepath")
                    Button("Retry now") { Task { await store.flushWalletDeletes() } }
                } footer: {
                    Text("Deleted items stay hidden here and are sent to Wallet on the next sync.")
                }
            }
            Section {
                Button {
                    Task { await store.syncWallet() }
                } label: {
                    HStack {
                        Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if store.walletSyncing { ProgressView() }
                    }
                }
                .disabled(store.walletSyncing || store.walletToken == nil)
                if let p = store.walletProgress { Text(p).font(.footnote).foregroundStyle(.secondary) }
                if let last = store.walletLastSync {
                    LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if let e = store.snapshot.bankLinks.first(where: { $0.id == WalletLiveMerger.linkID })?.lastError {
                    Text(e).font(.footnote).foregroundStyle(Brand.expense)
                }
            } footer: {
                Text("Syncs accounts, live balances and every record (amounts in your base currency). Records imported from Wallet CSVs are replaced, so nothing doubles. Runs automatically when you open the app, at most every 15 minutes.")
            }
        }
        .navigationTitle("Wallet live sync")
    }
}
