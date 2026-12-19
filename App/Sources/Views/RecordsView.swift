import SwiftUI
import BudgetFlowCore

enum RecordFilter: String, CaseIterable, Identifiable {
    case all = "All", income = "Income", expense = "Spending", transfers = "Transfers"
    var id: String { rawValue }
}

struct RecordsView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var search = ""
    @State private var filter: RecordFilter = .all
    @State private var accountID: String? = nil
    @State private var label: String? = nil
    @State private var editing: LedgerTransaction?
    @State private var adding = false
    @State private var limit = 300
    @State private var pendingDelete: Set<String>?

    var body: some View {
        NavigationStack {
            let rows = filtered
            List {
                Section {
                    Picker("Type", selection: $filter) {
                        ForEach(RecordFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Account", selection: $accountID) {
                        Text("All accounts").tag(String?.none)
                        ForEach(store.snapshot.accounts) { a in Text(a.name).tag(Optional(a.id)) }
                    }
                    if !store.allLabels.isEmpty {
                        Picker("Label", selection: $label) {
                            Text("Any label").tag(String?.none)
                            ForEach(store.allLabels, id: \.self) { l in Text("#" + l).tag(Optional(l)) }
                        }
                    }
                    let total = rows.reduce(0.0) { $0 + $1.refValue }
                    LabeledContent("\(rows.count) records", value: Fmt.signedMoney(total, code: store.currency))
                        .font(BFFont.footnote)
                }
                ForEach(groupedByDay(Array(rows.prefix(limit))), id: \.day) { group in
                    Section(Fmt.day(group.day, style: .dateTime.weekday(.wide).month(.abbreviated).day().year())) {
                        ForEach(group.items) { t in
                            Button { editing = t } label: { TransactionRow(transaction: t) }
                                .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            let items = offsets.map { group.items[$0] }
                            let ids = Set(items.map(\.id))
                            if store.walletCan("records.delete") && items.contains(where: { FinanceStore.walletRecordID($0) != nil }) {
                                pendingDelete = ids
                            } else {
                                store.deleteTransactions(ids: ids)
                            }
                        }
                    }
                }
                if rows.count > limit {
                    Button("Show more") { limit += 300 }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Records")
            .searchable(text: $search, prompt: "Search merchants, notes, categories")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Image(systemName: "plus") }
                        .disabled(store.snapshot.accounts.isEmpty)
                        .accessibilityLabel("Add record")
                }
            }
            .overlay {
                if store.snapshot.transactions.isEmpty {
                    ContentUnavailableView("No records yet", systemImage: "tray", description: Text("Import a Wallet CSV or connect a bank in More."))
                } else if rows.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .sheet(item: $editing) { t in RecordEditorView(transaction: t) }
            .sheet(isPresented: $adding) { NewRecordView() }
            .confirmationDialog("Delete from Wallet too? This can't be undone, and a transfer's other side is deleted with it.",
                                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete in Wallet", role: .destructive) {
                    if let ids = pendingDelete { store.deleteTransactions(ids: ids) }
                    pendingDelete = nil
                }
            }
        }
    }

    private var filtered: [LedgerTransaction] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return store.snapshot.transactions.filter { t in
            if let accountID, t.accountID != accountID { return false }
            if let label, !t.labels.contains(label) { return false }
            switch filter {
            case .all: break
            case .income: if t.flowClass != .income { return false }
            case .expense: if t.flowClass != .expense { return false }
            case .transfers: if !t.isTransfer { return false }
            }
            if !q.isEmpty {
                let account = store.snapshot.account(id: t.accountID)?.name.lowercased() ?? ""
                return t.searchText.contains(q) || account.contains(q)
            }
            return true
        }
    }

    struct DayGroup { let day: Int; let items: [LedgerTransaction] }

    private func groupedByDay(_ txns: [LedgerTransaction]) -> [DayGroup] {
        let clock = store.clock
        var groups: [DayGroup] = []
        for t in txns {
            let d = clock.dayNumber(for: t.date)
            if let last = groups.last, last.day == d {
                groups[groups.count - 1] = DayGroup(day: d, items: last.items + [t])
            } else {
                groups.append(DayGroup(day: d, items: [t]))
            }
        }
        return groups
    }
}

struct TransactionRow: View {
    @EnvironmentObject private var store: FinanceStore
    let transaction: LedgerTransaction

    var body: some View {
        let t = transaction
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color(t).opacity(0.15))
                    .frame(width: 36, height: 36)
                Image(systemName: symbol(t)).foregroundStyle(color(t))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(t.payee.isEmpty ? t.category : t.payee).font(BFFont.subheadline.weight(.medium)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(store.snapshot.account(id: t.accountID)?.name ?? "")
                    if !t.note.isEmpty { Text("· \(t.note)").lineLimit(1) }
                }
                .font(BFFont.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.signedMoney(t.nativeValue, code: t.currency) )
                    .font(BFFont.subheadline.weight(.semibold))
                    .foregroundStyle(t.flowClass == .income ? Brand.income : (t.isTransfer ? .secondary : .primary))
                if t.isPending { Pill(text: "Pending", color: Brand.warning) }
                else if t.flowClass == .externalTransfer { Text("Transfer").font(BFFont.caption2).foregroundStyle(.secondary) }
                else if t.fxWarning { Text("Check rate").font(BFFont.caption2).foregroundStyle(Brand.warning) }
            }
        }
        .contentShape(Rectangle())
    }

    private func color(_ t: LedgerTransaction) -> Color {
        switch t.flowClass {
        case .income: return Brand.income
        case .expense: return Brand.expense
        default: return Brand.indigo
        }
    }

    private func symbol(_ t: LedgerTransaction) -> String {
        if t.isTransfer { return "arrow.left.arrow.right" }
        switch t.parentCategory {
        case "Food & Drinks": return "fork.knife"
        case "Shopping": return "bag.fill"
        case "Housing": return "house.fill"
        case "Transportation": return "tram.fill"
        case "Vehicle": return "car.fill"
        case "Life & Entertainment": return "sparkles"
        case "Communication, PC": return "wifi"
        case "Financial expenses": return "percent"
        case "Investments": return "chart.line.uptrend.xyaxis"
        case "Income": return "arrow.down.circle.fill"
        default: return "circle.grid.2x2.fill"
        }
    }
}

/// All known leaf categories grouped for pickers.
enum CategoryCatalog {
    static var all: [String] {
        CategoryTaxonomy.groups.flatMap { [$0.group] + $0.leaves }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }
}

struct RecordEditorView: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State var transaction: LedgerTransaction

    var body: some View {
        NavigationStack {
            Form {
                Section("Record") {
                    LabeledContent("Amount", value: Fmt.signedMoney(transaction.nativeValue, code: transaction.currency))
                    if transaction.currency != store.currency {
                        LabeledContent("In \(store.currency)", value: Fmt.signedMoney(transaction.refValue, code: store.currency))
                    }
                    LabeledContent("Account", value: store.snapshot.account(id: transaction.accountID)?.name ?? "")
                    LabeledContent("Date", value: transaction.date.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Source", value: sourceName)
                }
                Section("Details") {
                    Picker("Category", selection: $transaction.category) {
                        ForEach(categories, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Note", text: $transaction.note, axis: .vertical)
                    TextField("Payee", text: $transaction.payee)
                    if isWallet {
                        DatePicker("Date", selection: $transaction.date)
                        TextField("Amount", text: $amountText).keyboardType(.numbersAndPunctuation)
                    } else {
                        Toggle("Transfer between my accounts", isOn: $transaction.isTransfer)
                    }
                }
                if !store.allLabels.isEmpty {
                    Section("Labels") {
                        ForEach(store.allLabels, id: \.self) { l in
                            Toggle("#" + l, isOn: Binding(get: { transaction.labels.contains(l) }, set: { on in
                                if on { transaction.labels.append(l) } else { transaction.labels.removeAll { $0 == l } }
                            }))
                        }
                    }
                }
                if isWallet {
                    Section {
                        Text(store.walletCan("records.update") ? "Changes are saved to Wallet too." : "This record comes from Wallet; edits here are replaced on the next sync.")
                            .font(BFFont.footnote).foregroundStyle(.secondary)
                    }
                }
                if transaction.source == .walletCSV {
                    Section {
                        Text("Edits are kept until you import a newer Wallet export; the export's values win for category, note and payee.")
                            .font(BFFont.footnote).foregroundStyle(.secondary)
                    }
                }
                DeleteSection(title: "Delete record",
                              message: isWallet && store.walletCan("records.delete") ? "Delete this record in Wallet too? A transfer's other side is deleted with it. This can't be undone." : "Delete this record?") {
                    store.deleteTransactions(ids: [transaction.id]); dismiss()
                }
            }
            .onAppear { amountText = NSDecimalNumber(decimal: transaction.amount).stringValue }
            .navigationTitle("Edit record")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if isWallet, let v = ValueParsers.parseDecimal(amountText), v != transaction.amount {
                            let ratio = transaction.amount == 0 ? 1 : transaction.refAmount / transaction.amount
                            transaction.amount = v
                            transaction.refAmount = (v * ratio).rounded(scale: 2)
                        }
                        store.updateTransaction(transaction)
                        dismiss()
                    }
                }
            }
        }
    }

    @State private var amountText = ""

    private var isWallet: Bool { FinanceStore.walletRecordID(transaction) != nil }

    private var categories: [String] {
        let wallet = (store.snapshot.settings.walletCategoryIDs ?? [:]).keys.sorted()
        var c = wallet.isEmpty ? CategoryCatalog.all : wallet
        if !c.contains(transaction.category) { c.insert(transaction.category, at: 0) }
        return c
    }

    private var sourceName: String {
        switch transaction.source {
        case .walletCSV: return "Wallet CSV import"
        case .genericCSV: return "CSV import"
        case .bank: return isWallet ? "Wallet live sync" : "Bank sync"
        case .manual: return "Added in BudgetFlow"
        }
    }
}

struct NewRecordView: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State private var accountID = ""
    @State private var isIncome = false
    @State private var amountText = ""
    @State private var category = "Food & Drinks"
    @State private var note = ""
    @State private var payee = ""
    @State private var date = Date()
    @State private var toWallet = true

    private var categories: [String] {
        let wallet = (store.snapshot.settings.walletCategoryIDs ?? [:]).keys.sorted()
        return wallet.isEmpty ? CategoryCatalog.all : wallet
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $isIncome) {
                    Text("Expense").tag(false)
                    Text("Income").tag(true)
                }
                .pickerStyle(.segmented)
                TextField("Amount", text: $amountText).keyboardType(.decimalPad)
                Picker("Account", selection: $accountID) {
                    ForEach(store.snapshot.accounts.filter { !$0.isArchived }) { Text($0.name).tag($0.id) }
                }
                Picker("Category", selection: $category) {
                    ForEach(categories, id: \.self) { Text($0).tag($0) }
                }
                DatePicker("Date", selection: $date)
                TextField("Payee", text: $payee)
                TextField("Note", text: $note)
                if store.canSendToWallet(accountID: accountID) {
                    Toggle("Also save in Wallet", isOn: $toWallet)
                }
            }
            .navigationTitle("New record")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if accountID.isEmpty { accountID = store.snapshot.accounts.first { !$0.isArchived }?.id ?? "" }
                if !categories.contains(category) { category = categories.first { $0.lowercased().contains("groceries") } ?? categories.first ?? "Others" }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        guard let v = ValueParsers.parseDecimal(amountText), v != 0 else { return }
                        let amount = isIncome ? v.magnitudeValue : -v.magnitudeValue
                        if toWallet && store.canSendToWallet(accountID: accountID) {
                            let (a, d, c, n, p) = (accountID, date, category, note, payee)
                            Task { await store.addWalletRecord(accountID: a, date: d, amount: amount, category: c, note: n, payee: p) }
                        } else {
                            store.addManualTransaction(accountID: accountID, date: date, amount: amount, category: category, note: note, payee: payee)
                        }
                        dismiss()
                    }
                    .disabled(ValueParsers.parseDecimal(amountText) == nil || accountID.isEmpty)
                }
            }
        }
    }
}
