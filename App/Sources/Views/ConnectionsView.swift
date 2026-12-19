import SwiftUI
import AuthenticationServices
import BudgetFlowCore

struct ConnectionsView: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var serverURL = ""
    @State private var token = ""
    @State private var health: ServerHealth?
    @State private var working: String?
    @State private var error: String?
    @State private var chooser: ServerProviderInfo?
    @State private var removing: BankLink?

    var body: some View {
        List {
            Section {
                TextField("https://your-server.example", text: $serverURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                KeychainSecureField(Keychain.get(BankClient.tokenAccount) == nil ? "Server token" : "Server token (saved)", text: $token)
                KeychainAutoFillHint()
                Button("Save connector settings") { saveAndTest() }
                    .disabled(serverURL.isEmpty)
                if let health {
                    Label("Connected · server \(health.version)", systemImage: "checkmark.circle.fill").foregroundStyle(Brand.income)
                }
            } header: {
                Text("BudgetFlow server")
            } footer: {
                Text("Bank API credentials belong on your companion server (see server/README.md), never in the iOS app. Credentials and OTPs are entered in the bank-provider flow and are not stored inside BudgetFlow.")
            }
            if let health {
                Section("Connect a bank, card or e-wallet") {
                    if health.providers.isEmpty { Text("No providers are configured on the server.").foregroundStyle(.secondary) }
                    ForEach(health.providers) { p in
                        Button { chooser = p } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(p.name).font(BFFont.subheadline.weight(.medium))
                                    Text("\(p.countries.joined(separator: ", ")) · \(p.environment)\(p.supportsCards ? " · cards" : "")").font(BFFont.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Brand.teal)
                            }
                        }
                        .disabled(working != nil)
                    }
                }
            }
            Section("Connections") {
                if store.snapshot.bankLinks.isEmpty { Text("No bank connection yet.").foregroundStyle(.secondary) }
                ForEach(store.snapshot.bankLinks) { link in
                    LinkRow(link: link, sync: { Task { await sync(link) } }, reconnect: { Task { await reconnect(link) } }, remove: { removing = link })
                }
            }
            if let working {
                Section { HStack { ProgressView(); Text(working) } }
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Brand.expense).font(BFFont.footnote) }
            }
        }
        .navigationTitle("Bank & card connections")
        .onAppear {
            serverURL = store.serverURL
            if !serverURL.isEmpty && Keychain.get(BankClient.tokenAccount) != nil { Task { await testHealth() } }
        }
        .sheet(item: $chooser) { provider in
            InstitutionPicker(provider: provider) { institution in
                chooser = nil
                Task { await connect(provider: provider, institutionID: institution?.id) }
            }
        }
        .confirmationDialog("Remove this connection?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { link in
            Button("Remove, keep synced records") { Task { await remove(link, deleteRecords: false) } }
            Button("Remove and delete synced records", role: .destructive) { Task { await remove(link, deleteRecords: true) } }
        }
    }

    @MainActor
    private func saveAndTest() {
        store.saveServer(url: serverURL, token: token.isEmpty ? nil : token)
        token = ""
        Task { await testHealth() }
    }

    @MainActor
    private func testHealth() async {
        error = nil
        do { health = try await store.bankClient().health() } catch { self.error = error.localizedDescription; health = nil }
    }

    @MainActor
    private func authenticate(_ url: URL) async throws -> (String, Bool, String?) {
        let callback = try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: BankClient.callbackScheme,
                                                                       preferredBrowserSession: .ephemeral)
        guard let parsed = BankClient.parseCallback(callback) else { throw BankClient.Failure.invalidResponse }
        return (parsed.linkID, parsed.ok, parsed.message)
    }

    @MainActor
    private func connect(provider: ServerProviderInfo, institutionID: String?) async {
        error = nil
        working = "Opening \(provider.name)…"
        defer { working = nil }
        do {
            let client = try store.bankClient()
            let from = store.clock.civil(for: Date()).adding(days: -365).iso
            let created = try await client.createLink(provider: provider.id, institutionID: institutionID, fromDate: from)
            guard let url = URL(string: created.authURL) else { throw BankClient.Failure.invalidResponse }
            let (linkID, ok, message) = try await authenticate(url)
            guard ok else { throw BankClient.Failure.http(400, message ?? "The bank login was not completed.") }
            working = "Retrieving accounts and transactions…"
            try await syncWithRetry(client: client, linkID: linkID, provider: provider.id)
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            error = "Connection cancelled."
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func syncWithRetry(client: BankClient, linkID: String, provider: String) async throws {
        for attempt in 0..<8 {
            let response = try await client.sync(linkID: linkID)
            if response.status != "pending" || attempt == 7 {
                let s = store.applySync(response, provider: provider)
                store.banner = Banner(kind: .success, message: "Synced \(response.institutionName ?? "bank"): \(s.inserted) new, \(s.updated) updated, \(s.duplicatesSkipped) matched existing, \(s.balancesUpdated) live balances.")
                if let w = response.warnings?.first { error = w }
                return
            }
            working = "The bank is still preparing data… (\(attempt + 1))"
            try await Task.sleep(nanoseconds: 4_000_000_000)
        }
    }

    @MainActor
    private func sync(_ link: BankLink) async {
        error = nil
        working = "Syncing \(link.institutionName)…"
        defer { working = nil }
        do { try await syncWithRetry(client: try store.bankClient(), linkID: link.id, provider: link.provider) } catch {
            self.error = error.localizedDescription
            store.recordLinkError(linkID: link.id, message: error.localizedDescription)
        }
    }

    @MainActor
    private func reconnect(_ link: BankLink) async {
        error = nil
        working = "Reconnecting \(link.institutionName)…"
        defer { working = nil }
        do {
            let client = try store.bankClient()
            let r = try await client.refresh(linkID: link.id)
            guard let url = URL(string: r.authURL) else { throw BankClient.Failure.invalidResponse }
            let (_, ok, message) = try await authenticate(url)
            guard ok else { throw BankClient.Failure.http(400, message ?? "Reconnect was not completed.") }
            try await syncWithRetry(client: client, linkID: link.id, provider: link.provider)
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            error = "Reconnect cancelled."
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func remove(_ link: BankLink, deleteRecords: Bool) async {
        do { try await store.bankClient().remove(linkID: link.id) } catch { self.error = "Removed here; the server said: \(error.localizedDescription)" }
        store.removeLink(link.id, deleteRecords: deleteRecords)
        removing = nil
    }
}

struct LinkRow: View {
    @EnvironmentObject private var store: FinanceStore
    let link: BankLink
    var sync: () -> Void
    var reconnect: () -> Void
    var remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(link.institutionName).font(BFFont.subheadline.weight(.semibold))
                Pill(text: link.provider)
                Spacer()
                Text(link.status).font(BFFont.caption).foregroundStyle(.secondary)
            }
            Text(link.lastSyncAt.map { "Last sync \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Not synced yet").font(BFFont.caption).foregroundStyle(.secondary)
            if let e = link.lastError { Text(e).font(BFFont.caption).foregroundStyle(Brand.expense) }
            ForEach(link.accountMap.sorted { $0.key < $1.key }, id: \.key) { providerID, ledgerID in
                Picker(selection: Binding(get: { ledgerID }, set: { store.remap(linkID: link.id, providerAccountID: providerID, to: $0) })) {
                    ForEach(store.snapshot.accounts) { a in Text(a.name).tag(a.id) }
                } label: {
                    Text("Bank account ••\(String(providerID.suffix(4)))").font(BFFont.caption)
                }
                .font(BFFont.caption)
            }
            HStack {
                Button("Sync now", action: sync).buttonStyle(.bordered)
                Button("Reconnect", action: reconnect).buttonStyle(.bordered)
                Spacer()
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }.buttonStyle(.bordered)
            }
            .font(BFFont.caption)
        }
        .padding(.vertical, 4)
    }
}

struct InstitutionPicker: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    let provider: ServerProviderInfo
    var choose: (ServerInstitution?) -> Void
    @State private var items: [ServerInstitution] = []
    @State private var search = ""
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Choose on \(provider.name)'s page") { choose(nil) }
                }
                if loading { ProgressView() }
                if let error { Text(error).font(BFFont.footnote).foregroundStyle(Brand.expense) }
                ForEach(items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { i in
                    Button { choose(i) } label: {
                        HStack {
                            Text(i.name)
                            Spacer()
                            if let c = i.country { Text(c).font(BFFont.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .searchable(text: $search)
            .navigationTitle(provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task {
                do { items = try await store.bankClient().institutions(provider: provider.id) } catch { self.error = error.localizedDescription }
                loading = false
            }
        }
    }
}
