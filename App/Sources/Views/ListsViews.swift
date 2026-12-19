import SwiftUI
import BudgetFlowCore

// MARK: - Debts

struct DebtsView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var editing: Debt?
    @State private var showSettled = false

    var body: some View {
        let all = store.snapshot.debtList
        let open = all.filter { !$0.isSettled }
        let owedToMe = open.filter { $0.direction == .lent }.reduce(Decimal(0)) { $0 + $1.remaining }
        let iOwe = open.filter { $0.direction == .borrowed }.reduce(Decimal(0)) { $0 + $1.remaining }
        List {
            Section {
                LabeledContent("Owed to you", value: Fmt.money(owedToMe.doubleValue, code: store.currency)).foregroundStyle(Brand.income)
                LabeledContent("You owe", value: Fmt.money(iOwe.doubleValue, code: store.currency)).foregroundStyle(Brand.expense)
                LabeledContent("Net", value: Fmt.signedMoney((owedToMe - iOwe).doubleValue, code: store.currency)).bold()
            }
            Section("Open") {
                ForEach(open.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }) { d in
                    Button { editing = d } label: { DebtRow(debt: d) }.buttonStyle(.plain)
                }
                .onDelete { idx in
                    let sorted = open.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
                    idx.map { sorted[$0].id }.forEach(store.deleteDebt)
                }
                Button { editing = Debt(person: "", direction: .lent, amount: 0) } label: { Label("Add debt", systemImage: "plus") }
            }
            let settled = all.filter(\.isSettled)
            if !settled.isEmpty {
                Section {
                    DisclosureGroup("Settled (\(settled.count))", isExpanded: $showSettled) {
                        ForEach(settled) { d in Button { editing = d } label: { DebtRow(debt: d) }.buttonStyle(.plain) }
                            .onDelete { idx in idx.map { settled[$0].id }.forEach(store.deleteDebt) }
                    }
                }
            }
        }
        .navigationTitle("Debts")
        .sheet(item: $editing) { d in DebtEditor(debt: d) }
    }
}

struct DebtRow: View {
    @EnvironmentObject private var store: FinanceStore
    let debt: Debt

    var body: some View {
        HStack {
            Image(systemName: debt.direction == .lent ? "arrow.up.right.circle" : "arrow.down.left.circle")
                .foregroundStyle(debt.direction == .lent ? Brand.income : Brand.expense)
            VStack(alignment: .leading, spacing: 2) {
                Text(debt.person).font(BFFont.subheadline.weight(.medium))
                HStack(spacing: 4) {
                    Text(debt.direction == .lent ? "Owes you" : "You owe")
                    if let due = debt.dueDate { Text("· due \(due.formatted(date: .abbreviated, time: .omitted))") }
                    if debt.isOverdue() { Pill(text: "Overdue", color: Brand.warning) }
                }
                .font(BFFont.caption).foregroundStyle(.secondary)
                if debt.amount > 0 && !debt.isSettled {
                    ProgressView(value: min(1, (debt.repaid / debt.amount).doubleValue)).tint(Brand.teal)
                }
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(Fmt.money(debt.remaining.doubleValue, code: store.currency)).font(BFFont.subheadline.monospacedDigit())
                if debt.repaid > 0 { Text("of \(Fmt.money(debt.amount.doubleValue, code: store.currency))").font(BFFont.caption2).foregroundStyle(.secondary) }
            }
        }
    }
}

struct DebtEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State var debt: Debt
    @State private var amountText = ""
    @State private var hasDue = false
    @State private var due = Date().addingTimeInterval(30 * 86_400)
    @State private var payText = ""
    @State private var payDate = Date()

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $debt.direction) {
                    ForEach(DebtDirection.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField("Person", text: $debt.person)
                TextField("Amount", text: $amountText).keyboardType(.decimalPad)
                DatePicker("Date", selection: $debt.date, displayedComponents: .date)
                Toggle("Due date", isOn: $hasDue)
                if hasDue { DatePicker("Due", selection: $due, displayedComponents: .date) }
                TextField("Note", text: $debt.note)
                Section {
                    ForEach(debt.payments.sorted { $0.date > $1.date }) { p in
                        LabeledContent(p.date.formatted(date: .abbreviated, time: .omitted), value: Fmt.moneyCents(p.amount.doubleValue, code: store.currency))
                    }
                    .onDelete { idx in
                        let sorted = debt.payments.sorted { $0.date > $1.date }
                        let ids = Set(idx.map { sorted[$0].id })
                        debt.payments.removeAll { ids.contains($0.id) }
                    }
                    HStack {
                        TextField("Repayment", text: $payText).keyboardType(.decimalPad)
                        DatePicker("", selection: $payDate, displayedComponents: .date).labelsHidden()
                        Button("Add") {
                            if let v = ValueParsers.parseDecimal(payText), v != 0 {
                                debt.payments.append(DebtPayment(date: payDate, amount: v.magnitudeValue))
                                payText = ""
                            }
                        }
                        .disabled(ValueParsers.parseDecimal(payText) == nil)
                    }
                    if let v = ValueParsers.parseDecimal(amountText), v > 0 {
                        Button("Mark fully repaid") {
                            let left = v.magnitudeValue - debt.repaid
                            if left > 0 { debt.payments.append(DebtPayment(date: Date(), amount: left)) }
                        }
                    }
                } header: {
                    Text("Repayments")
                } footer: {
                    Text("Debts are kept on this device — Wallet's API doesn't share them.")
                }
                if store.snapshot.debtList.contains(where: { $0.id == debt.id }) {
                    DeleteSection(title: "Delete debt", message: "Delete this debt and its repayments?") { store.deleteDebt(debt.id); dismiss() }
                }
            }
            .navigationTitle(debt.person.isEmpty ? "New debt" : debt.person)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if debt.amount > 0 { amountText = NSDecimalNumber(decimal: debt.amount).stringValue }
                if let d = debt.dueDate { hasDue = true; due = d }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        debt.amount = ValueParsers.parseDecimal(amountText)?.magnitudeValue ?? 0
                        debt.dueDate = hasDue ? due : nil
                        store.upsertDebt(debt)
                        dismiss()
                    }
                    .disabled(debt.person.trimmingCharacters(in: .whitespaces).isEmpty || (ValueParsers.parseDecimal(amountText) ?? 0) == 0)
                }
            }
        }
    }
}

// MARK: - Shopping lists

struct ShoppingListsView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                ForEach(store.snapshot.shoppingListsAll) { l in
                    NavigationLink { ShoppingListView(listID: l.id) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(l.name).font(BFFont.subheadline.weight(.medium))
                                Text("\(l.items.filter { !$0.isDone }.count) of \(l.items.count) left").font(BFFont.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if l.remaining > 0 { Text(Fmt.money(l.remaining.doubleValue, code: store.currency)).font(BFFont.subheadline.monospacedDigit()) }
                        }
                    }
                }
                .onDelete { idx in idx.map { store.snapshot.shoppingListsAll[$0].id }.forEach(store.deleteShoppingList) }
                HStack {
                    TextField("New list", text: $newName)
                    Button("Add") {
                        store.upsertShoppingList(ShoppingList(name: newName.trimmingCharacters(in: .whitespaces)))
                        newName = ""
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("Add prices to see what a trip will cost; checked items drop out of the remaining total.")
            }
        }
        .navigationTitle("Shopping lists")
    }
}

struct ShoppingListView: View {
    @EnvironmentObject private var store: FinanceStore
    let listID: String
    @State private var name = ""
    @State private var qty = ""
    @State private var price = ""

    var body: some View {
        if let list = store.snapshot.shoppingListsAll.first(where: { $0.id == listID }) {
            List {
                Section {
                    ForEach(list.items) { item in
                        Button {
                            var l = list
                            if let i = l.items.firstIndex(where: { $0.id == item.id }) { l.items[i].isDone.toggle() }
                            store.upsertShoppingList(l)
                        } label: {
                            HStack {
                                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle").foregroundStyle(item.isDone ? Brand.income : .secondary)
                                Text(item.quantity == 1 ? item.name : "\(Fmt.number(item.quantity, decimals: item.quantity.rounded() == item.quantity ? 0 : 2)) × \(item.name)")
                                    .strikethrough(item.isDone)
                                Spacer()
                                if item.price != nil { Text(Fmt.moneyCents(item.total.doubleValue, code: store.currency)).foregroundStyle(.secondary) }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { idx in
                        var l = list
                        l.items.remove(atOffsets: idx)
                        store.upsertShoppingList(l)
                    }
                }
                Section("Add item") {
                    TextField("Item", text: $name)
                    HStack {
                        TextField("Qty", text: $qty).keyboardType(.decimalPad)
                        TextField("Unit price", text: $price).keyboardType(.decimalPad)
                    }
                    Button("Add") {
                        var l = list
                        l.items.append(ShoppingItem(name: name.trimmingCharacters(in: .whitespaces),
                                                    quantity: ValueParsers.parseDecimal(qty)?.magnitudeValue.doubleValue ?? 1,
                                                    price: ValueParsers.parseDecimal(price)?.magnitudeValue))
                        store.upsertShoppingList(l)
                        name = ""; qty = ""; price = ""
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section {
                    LabeledContent("Expected total", value: Fmt.moneyCents(list.expected.doubleValue, code: store.currency))
                    LabeledContent("Still to buy", value: Fmt.moneyCents(list.remaining.doubleValue, code: store.currency))
                    if list.items.contains(where: \.isDone) {
                        Button("Clear checked items") {
                            var l = list
                            l.items.removeAll(where: \.isDone)
                            store.upsertShoppingList(l)
                        }
                    }
                }
            }
            .navigationTitle(list.name)
        }
    }
}

// MARK: - Record rules

struct RulesView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var editing: RecordRule?

    var body: some View {
        List {
            Section {
                ForEach(store.snapshot.ruleList) { r in
                    Button { editing = r } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.field.title) contains “\(r.contains)”").font(BFFont.subheadline)
                                .foregroundStyle(r.isEnabled ? .primary : .secondary)
                            Text(describe(r)).font(BFFont.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { idx in idx.map { store.snapshot.ruleList[$0].id }.forEach(store.deleteRule) }
                .onMove { store.moveRules(from: $0, to: $1) }
                Button { editing = RecordRule(contains: "") } label: { Label("Add rule", systemImage: "plus") }
            } footer: {
                Text("Rules run on every Wallet sync and new record, top to bottom: the first matching category wins and labels add up. They change only BudgetFlow's copy, not Wallet.")
            }
            Section {
                Button("Run rules on all records now") { store.runRules() }
                    .disabled(store.snapshot.ruleList.isEmpty)
            }
        }
        .navigationTitle("Rules")
        .toolbar { EditButton() }
        .sheet(item: $editing) { r in RuleEditor(rule: r) }
    }

    private func describe(_ r: RecordRule) -> String {
        var parts: [String] = []
        if let c = r.setCategory, !c.isEmpty { parts.append("→ \(c)\(r.overrideCategory ? "" : " if uncategorized")") }
        if !r.addLabels.isEmpty { parts.append("+ " + r.addLabels.map { "#\($0)" }.joined(separator: " ")) }
        if let inc = r.incomeOnly { parts.append(inc ? "income only" : "expenses only") }
        if !r.isEnabled { parts.append("off") }
        return parts.joined(separator: " · ")
    }
}

struct RuleEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State var rule: RecordRule
    @State private var labelsText = ""

    private var categories: [String] {
        let wallet = (store.snapshot.settings.walletCategoryIDs ?? [:]).keys.sorted()
        return wallet.isEmpty ? CategoryCatalog.all : wallet
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("When") {
                    Picker("Field", selection: $rule.field) {
                        ForEach(RuleField.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    TextField("contains (not case-sensitive)", text: $rule.contains)
                    Picker("Applies to", selection: $rule.incomeOnly) {
                        Text("Income and expenses").tag(Bool?.none)
                        Text("Expenses only").tag(Optional(false))
                        Text("Income only").tag(Optional(true))
                    }
                    let matches = store.snapshot.transactions.filter { rule.matches($0) }.count
                    Text("Matches \(matches) existing records").font(BFFont.caption).foregroundStyle(.secondary)
                }
                Section("Then") {
                    Picker("Set category", selection: Binding(get: { rule.setCategory ?? "" }, set: { rule.setCategory = $0.isEmpty ? nil : $0 })) {
                        Text("Don't change").tag("")
                        ForEach(categories, id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Replace categories already set", isOn: $rule.overrideCategory)
                    TextField("Add labels (comma-separated)", text: $labelsText)
                    if !store.allLabels.isEmpty {
                        Text("Known labels: " + store.allLabels.joined(separator: ", ")).font(BFFont.caption2).foregroundStyle(.secondary)
                    }
                }
                Toggle("Enabled", isOn: $rule.isEnabled)
                if store.snapshot.ruleList.contains(where: { $0.id == rule.id }) {
                    DeleteSection(title: "Delete rule", message: "Delete this rule? Records it already changed keep their category and labels.") { store.deleteRule(rule.id); dismiss() }
                }
            }
            .navigationTitle("Rule")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { labelsText = rule.addLabels.joined(separator: ", ") }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        rule.addLabels = labelsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        store.upsertRule(rule)
                        store.runRules()
                        dismiss()
                    }
                    .disabled(rule.contains.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
