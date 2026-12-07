import SwiftUI
import UniformTypeIdentifiers
import BudgetFlowCore

struct MoreView: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        NavigationStack {
            List {
                Section {
                    BrandHeader(subtitle: Brand.subtitle).listRowBackground(Color.clear)
                }
                Section {
                    NavigationLink { WalletLiveView() } label: { Label("Wallet live sync", systemImage: "arrow.triangle.2.circlepath") }
                    NavigationLink { CryptoView() } label: { Label("Crypto (Binance)", systemImage: "bitcoinsign.circle") }
                    NavigationLink { ReviewView() } label: { Label("Financial review", systemImage: "heart.text.square") }
                    NavigationLink { BreakdownView() } label: { Label("Needs, wants, payees & labels", systemImage: "chart.pie") }
                    NavigationLink { DebtsView() } label: { Label("Debts", systemImage: "person.2") }
                    NavigationLink { ShoppingListsView() } label: { Label("Shopping lists", systemImage: "cart") }
                    NavigationLink { LabelsView() } label: { Label("Labels", systemImage: "tag") }
                    NavigationLink { RulesView() } label: { Label("Automatic rules", systemImage: "wand.and.stars") }
                    NavigationLink { ImportCenterView() } label: { Label("Import & local copies", systemImage: "square.and.arrow.down.on.square") }
                        .accessibilityIdentifier("moreImport")
                    NavigationLink { AccountsView() } label: { Label("Accounts & balances", systemImage: "building.columns") }
                    NavigationLink { PlanView() } label: { Label("Budgets, goals & planned payments", systemImage: "target") }
                    NavigationLink { ConnectionsView() } label: { Label("Bank & card connections", systemImage: "link") }
                }
                Section {
                    NavigationLink { SettingsView() } label: { Label("Settings & backup", systemImage: "gearshape") }
                    NavigationLink { AboutView() } label: { Label("About BudgetFlow", systemImage: "info.circle") }
                }
            }
            .navigationTitle("More")
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: FinanceStore
    @EnvironmentObject private var lock: AppLock
    @State private var currency = ""
    @State private var confirmReset = false
    @State private var restorePicker = false
    @State private var backupURL: URL?

    private let zones = ["Asia/Manila", "Asia/Hong_Kong", "Asia/Taipei", "Asia/Singapore", "Asia/Tokyo", "Europe/London", "America/New_York", "America/Los_Angeles", "UTC"]

    var body: some View {
        Form {
            Section("Analysis") {
                HStack {
                    TextField("Analysis currency", text: $currency).textInputAutocapitalization(.characters)
                    Button("Save") { store.updateSettings { $0.referenceCurrency = currency.uppercased() } }
                        .disabled(currency.count != 3 || currency.uppercased() == store.currency)
                }
                Picker("Time zone", selection: Binding(get: { store.snapshot.settings.timeZoneID ?? "" }, set: { v in store.updateSettings { $0.timeZoneID = v.isEmpty ? nil : v } })) {
                    Text("Device (\(TimeZone.current.identifier))").tag("")
                    ForEach(zones, id: \.self) { Text($0).tag($0) }
                }
                Picker("Forecast lookback", selection: Binding(get: { store.snapshot.settings.lookbackDays }, set: { v in store.updateSettings { $0.lookbackDays = v } })) {
                    Text("6 months").tag(182)
                    Text("1 year").tag(365)
                    Text("2 years").tag(730)
                }
                Text("Wallet exports amounts in a reference currency (ref_currency_amount); BudgetFlow analyzes everything in it. Days are counted in the selected time zone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            AppLockSettings(lock: lock)
            Section("Backup") {
                Button("Create backup file") {
                    do { backupURL = try store.backupFileURL() } catch { store.banner = Banner(kind: .error, message: error.localizedDescription) }
                }
                if let backupURL {
                    ShareLink(item: backupURL) { Label("Share backup", systemImage: "square.and.arrow.up") }
                }
                Button("Restore from backup…") { restorePicker = true }
                Text("Ledger data stays on this device. Backups contain your records; store them somewhere private.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Remove all BudgetFlow data", role: .destructive) { confirmReset = true }
            }
        }
        .navigationTitle("Settings")
        .onAppear { currency = store.currency }
        .confirmationDialog("Remove all records, accounts, plans and connections from this device?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Remove everything", role: .destructive) { store.resetAll() }
        }
        .sheet(isPresented: $restorePicker) {
            CopyDocumentPicker(contentTypes: [.json, .data], onPick: { url in
                restorePicker = false
                store.restoreBackup(from: url)
            }, onCancel: { restorePicker = false })
            .ignoresSafeArea()
        }
    }
}

struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                BrandMark(size: 96)
                Text("BudgetFlow").font(.largeTitle.weight(.bold))
                Text(Brand.tagline).font(.title3).foregroundStyle(.secondary)
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                    .font(.footnote).foregroundStyle(.secondary)
                BFCard {
                    Text("What's inside").font(.headline)
                    Text("• Wallet by BudgetBakers CSV import with a private local copy of every file\n• Daily savings rate, recurring income & bills, unusual spending\n• Eight forecasting models scored on your own history, combined by an iterated robust consensus\n• Monte Carlo simulation run until it converges, with calibrated ranges\n• Interest with rates that change by day, caps and withholding tax\n• Wallet live sync: accounts, records, budgets, goals, planned payments, labels and category natures\n• Needs / wants, payee and label breakdowns; add records straight into Wallet\n• Debts, shopping lists, automatic rules and label filters\n• Financial review: health score with its formulas, 50/30/20 split, next 30 days and recurring bills\n• Optional bank, card and e-wallet sync through your own companion server")
                        .font(.callout)
                }
                Text("BudgetFlow is an independent app and is not affiliated with BudgetBakers or any bank. Forecasts are estimates, not financial advice.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
