import SwiftUI
import BudgetFlowCore

/// Shown after a file has been copied into BudgetFlow and parsed, before anything changes in the ledger.
struct ImportPreviewView: View {
    @EnvironmentObject private var store: FinanceStore
    let pending: PendingImport
    @State private var repairFX = false

    var body: some View {
        let r = pending.result
        let accounts = Dictionary(grouping: r.records, by: \.accountName).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
        let income = r.records.filter { $0.amount > 0 && !$0.isTransfer }.reduce(0.0) { $0 + $1.refAmount.doubleValue }
        let spending = r.records.filter { $0.amount < 0 && !$0.isTransfer }.reduce(0.0) { $0 - $1.refAmount.doubleValue }
        NavigationStack {
            List {
                Section {
                    Label("Local copy ready", systemImage: "checkmark.seal.fill").foregroundStyle(Brand.income)
                    LabeledContent("File", value: pending.file.originalFileName)
                    LabeledContent("Saved as", value: pending.file.storedFileName).font(BFFont.caption)
                    LabeledContent("Size", value: Fmt.bytes.string(fromByteCount: Int64(pending.file.byteCount)))
                    if let previous = store.snapshot.imports.first(where: { $0.sha256 == pending.file.sha256 }) {
                        Label("Same file imported \(previous.importedAt.formatted(date: .abbreviated, time: .shortened)); importing again changes nothing.",
                              systemImage: "info.circle").font(BFFont.footnote)
                    }
                } header: { Text("Copying and reading") }
                Section("Detected") {
                    LabeledContent("Format", value: r.formatName)
                    LabeledContent("Delimiter · encoding", value: "\(r.delimiter == "\t" ? "tab" : String(r.delimiter)) · \(r.encoding)")
                    LabeledContent("Rows", value: "\(r.rowCount)")
                    LabeledContent("Valid records", value: "\(r.records.count)")
                    if let first = r.firstDate, let last = r.lastDate {
                        LabeledContent("Dates", value: "\(first.formatted(date: .abbreviated, time: .omitted)) – \(last.formatted(date: .abbreviated, time: .omitted))")
                    }
                    LabeledContent("Reference currency", value: r.referenceCurrency)
                    LabeledContent("Income (excl. transfers)", value: Fmt.money(income, code: r.referenceCurrency))
                    LabeledContent("Spending (excl. transfers)", value: Fmt.money(spending, code: r.referenceCurrency))
                }
                Section("Accounts (\(accounts.count))") {
                    ForEach(accounts, id: \.0) { name, count in
                        LabeledContent(name, value: "\(count) records")
                    }
                }
                if !r.warnings.isEmpty || !r.skipped.isEmpty {
                    Section("Warnings") {
                        ForEach(r.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(BFFont.footnote) }
                        ForEach(Array(r.skipped.prefix(20).enumerated()), id: \.offset) { _, s in
                            Text("Line \(s.line): \(s.reason)").font(BFFont.caption).foregroundStyle(.secondary)
                        }
                        if r.records.contains(where: \.fxWarning) {
                            Toggle("Fix unusual exchange rates with the typical rate", isOn: $repairFX)
                        }
                    }
                }
                Section {
                    Text("Existing records are matched before adding new ones: re-importing a newer export adds new records, applies edits, and removes records you deleted in Wallet within the export's date range. Transfers between your accounts are excluded from income and spending.")
                        .font(BFFont.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Update your ledger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { store.cancelImport() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { store.confirmImport(fxRepair: repairFX ? .useMedianRate : .keep) }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("confirmImport")
                }
            }
        }
    }
}

struct ImportCenterView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var showPicker = false

    var body: some View {
        List {
            Section {
                Button { showPicker = true } label: { Label("Import Wallet CSV", systemImage: "square.and.arrow.down") }
                    .accessibilityIdentifier("importCSV")
                Button { store.scanDropFolder() } label: { Label("Check “Drop CSV here” folder", systemImage: "tray.and.arrow.down") }
                if !store.hasData {
                    Button { store.loadSampleData() } label: { Label("Load sample data", systemImage: "sparkles") }
                }
            } footer: {
                Text("Choose a file to save a local copy and preview its records. You can also use Files › Share › BudgetFlow, AirDrop, or drop CSVs into Files › On My iPhone › BudgetFlow › Drop CSV here. Wallet by BudgetBakers: web.budgetwallet.com › Records › Export (CSV) or the app's export.")
            }
            Section("Imported files") {
                if store.snapshot.imports.isEmpty {
                    Text("No imported files yet").foregroundStyle(.secondary)
                }
                ForEach(store.snapshot.imports) { r in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.originalFileName).font(BFFont.subheadline.weight(.medium)).lineLimit(1)
                        Text("\(r.importedAt.formatted(date: .abbreviated, time: .shortened)) · \(r.formatName)").font(BFFont.caption).foregroundStyle(.secondary)
                        Text("\(r.rowCount) rows: \(r.inserted) new, \(r.updated) updated, \(r.removed) removed, \(r.unchanged) unchanged, \(r.skipped) skipped")
                            .font(BFFont.caption)
                        ForEach(r.warnings, id: \.self) { Text($0).font(BFFont.caption2).foregroundStyle(Brand.warning) }
                        if let url = store.localCopyURL(for: r) {
                            ShareLink(item: url) { Label("Share local copy", systemImage: "square.and.arrow.up") }.font(BFFont.caption)
                        } else {
                            Text("Local copy missing").font(BFFont.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Import")
        .sheet(isPresented: $showPicker) {
            CopyDocumentPicker(onPick: { url in
                showPicker = false
                store.beginImport(from: url, cleanUpSource: true)
            }, onCancel: { showPicker = false })
            .ignoresSafeArea()
        }
    }
}
