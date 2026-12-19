import SwiftUI
import BudgetFlowCore

struct PlanView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var editingBudget: Budget?
    @State private var editingGoal: SavingsGoal?
    @State private var editingPlanned: PlannedPayment?
    @State private var confirmBudget: String?
    @State private var confirmPlanned: String?

    var body: some View {
        List {
            Section {
                ForEach(store.budgetStatuses()) { s in
                    Button { editingBudget = s.budget } label: { BudgetRow(status: s) }.buttonStyle(.plain)
                }
                .onDelete { idx in
                    let ids = idx.map { store.snapshot.budgets[$0].id }
                    for id in ids {
                        if store.snapshot.budgets.first(where: { $0.id == id })?.walletID != nil && store.walletCan("budgets.delete") { confirmBudget = id }
                        else { store.deleteBudget(id) }
                    }
                }
                Button { editingBudget = Budget(name: "", limit: 0) } label: { Label("Add budget", systemImage: "plus") }
            } header: {
                Text("Budgets")
            } footer: {
                let suggestions = PlanningEngine.suggestedBudgets(snapshot: store.snapshot, today: store.clock.today()).prefix(3)
                if !suggestions.isEmpty {
                    Text("Typical month (median of the last 6): " + suggestions.map { "\($0.group) \(Fmt.money($0.monthly, code: store.currency))" }.joined(separator: " · "))
                }
            }
            Section("Savings goals") {
                ForEach(store.snapshot.goals) { g in
                    Button { editingGoal = g } label: { GoalRow(goal: g) }.buttonStyle(.plain)
                }
                .onDelete { idx in idx.map { store.snapshot.goals[$0].id }.forEach(store.deleteGoal) }
                Button { editingGoal = SavingsGoal(name: "", target: 0) } label: { Label("Add goal", systemImage: "plus") }
            }
            Section {
                ForEach(store.snapshot.plannedPayments) { p in
                    Button { editingPlanned = p } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                HStack(spacing: 4) {
                                    Text(p.name).font(BFFont.subheadline)
                                    if p.walletID != nil { Pill(text: "Wallet", color: Brand.teal) }
                                }
                                Text("\(p.recurrence.title) from \(p.start.iso)").font(BFFont.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Fmt.signedMoney(p.amount.doubleValue, code: store.currency))
                                .foregroundStyle(p.amount > 0 ? Brand.income : Brand.expense)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { idx in
                    for id in idx.map({ store.snapshot.plannedPayments[$0].id }) {
                        if store.snapshot.plannedPayments.first(where: { $0.id == id })?.walletID != nil && store.walletCan("standingOrders.delete") { confirmPlanned = id }
                        else { store.deletePlanned(id) }
                    }
                }
                Button {
                    editingPlanned = PlannedPayment(name: "", amount: 0, start: store.clock.civil(for: Date()).adding(days: 1))
                } label: { Label("Add planned payment", systemImage: "plus") }
            } header: {
                Text("Planned payments")
            } footer: {
                Text("Known future bills or income. The forecast schedules them on their exact dates and replaces any matching detected recurring flow. Items marked Wallet are refreshed from Wallet on every sync; change them in the Wallet app.")
            }
        }
        .navigationTitle("Plan")
        .sheet(item: $editingBudget) { b in BudgetEditor(budget: b) }
        .sheet(item: $editingGoal) { g in GoalEditor(goal: g) }
        .sheet(item: $editingPlanned) { p in PlannedEditor(payment: p) }
        .confirmationDialog("Delete this budget in Wallet too? This can't be undone.",
                            isPresented: Binding(get: { confirmBudget != nil }, set: { if !$0 { confirmBudget = nil } }), titleVisibility: .visible) {
            Button("Delete in Wallet", role: .destructive) { if let id = confirmBudget { store.deleteBudget(id) }; confirmBudget = nil }
        }
        .confirmationDialog("Delete this planned payment in Wallet too? This can't be undone.",
                            isPresented: Binding(get: { confirmPlanned != nil }, set: { if !$0 { confirmPlanned = nil } }), titleVisibility: .visible) {
            Button("Delete in Wallet", role: .destructive) { if let id = confirmPlanned { store.deletePlanned(id) }; confirmPlanned = nil }
        }
    }
}

struct BudgetRow: View {
    @EnvironmentObject private var store: FinanceStore
    let status: BudgetStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(status.budget.name).font(BFFont.subheadline.weight(.medium))
                if status.budget.walletID != nil { Pill(text: "Wallet", color: Brand.teal) }
                Spacer()
                Text("\(Fmt.money(status.spent, code: store.currency)) / \(Fmt.money(status.limit, code: store.currency))").font(BFFont.subheadline)
            }
            ProgressView(value: min(1, status.usage)).tint(status.projectedUsage > 1 ? Brand.expense : Brand.teal)
            HStack {
                Text("Day \(status.elapsedDays) of \(status.totalDays)")
                Spacer()
                Text("Projected \(Fmt.money(status.projected, code: store.currency))")
                    .foregroundStyle(status.projectedUsage > 1 ? Brand.expense : .secondary)
            }
            .font(BFFont.caption).foregroundStyle(.secondary)
            if let w = status.budget.walletSpent {
                Text("Wallet app shows \(Fmt.money(w.doubleValue, code: store.currency)) spent this period.").font(BFFont.caption2).foregroundStyle(.secondary)
            }
            if let allowance = status.dailyAllowance {
                Text("You can spend \(Fmt.money(allowance, code: store.currency)) a day for the rest of the period.").font(BFFont.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct GoalRow: View {
    @EnvironmentObject private var store: FinanceStore
    let goal: SavingsGoal

    var body: some View {
        let projection = store.forecast?.goals.first { $0.goalID == goal.id }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(goal.name).font(BFFont.subheadline.weight(.medium))
                if goal.walletID != nil { Pill(text: goal.walletState == "reached" ? "Reached" : "Wallet", color: Brand.teal) }
                Spacer()
                Text(Fmt.money(goal.target.doubleValue, code: store.currency))
            }
            if let p = projection {
                ProgressView(value: max(0, min(1, p.current / max(1, p.target)))).tint(Brand.teal)
                Text(p.expectedDay.map { $0 <= (store.forecast?.origin ?? 0) ? "Reached" : "Expected \(Fmt.day($0))" } ?? "Not reached within the forecast horizon")
                    .font(BFFont.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct BudgetEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State var budget: Budget
    @State private var limitText = ""
    @State private var inWallet = true

    private var walletCategories: [String] { (store.snapshot.settings.walletCategoryIDs ?? [:]).keys.sorted() }
    private var creatingInWallet: Bool { budget.walletID == nil && inWallet && store.walletCan("budgets.create") && !walletCategories.isEmpty
        && !store.snapshot.budgets.contains { $0.id == budget.id } }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $budget.name)
                TextField("Limit", text: $limitText).keyboardType(.decimalPad)
                if budget.walletID != nil {
                    Text(store.canEditWalletBudgets
                         ? "This budget lives in Wallet. Saving sends the new name and limit to Wallet (period and categories are changed in the Wallet app)."
                         : "This budget lives in Wallet and your token can only read it. Enable budgets.update at web.budgetbakers.com/settings/mcp-server to edit it here.")
                        .font(BFFont.footnote).foregroundStyle(.secondary)
                } else {
                if store.walletCan("budgets.create") && !store.snapshot.budgets.contains(where: { $0.id == budget.id }) {
                    Toggle("Create in Wallet", isOn: $inWallet)
                }
                Picker("Period", selection: $budget.period) {
                    ForEach(BudgetPeriod.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if budget.period == .monthly && !creatingInWallet {
                    Stepper("Cycle starts on day \(budget.cycleStartDay)", value: $budget.cycleStartDay, in: 1...28)
                }
                if creatingInWallet {
                    Section("Wallet categories (none = all spending)") {
                        ForEach(walletCategories, id: \.self) { c in
                            Toggle(c, isOn: Binding(get: { budget.categories.contains(c) }, set: { on in
                                if on { budget.categories.append(c) } else { budget.categories.removeAll { $0 == c } }
                            }))
                        }
                    }
                } else {
                Section("Categories (none = all spending)") {
                    ForEach(CategoryTaxonomy.groups.map(\.group).filter { $0 != CategoryTaxonomy.incomeGroup && $0 != CategoryTaxonomy.transferGroup }, id: \.self) { g in
                        Toggle(g, isOn: Binding(get: { budget.categories.contains(g) }, set: { on in
                            if on { budget.categories.append(g) } else { budget.categories.removeAll { $0 == g } }
                        }))
                    }
                }
                }
                }
                if store.snapshot.budgets.contains(where: { $0.id == budget.id }) {
                    DeleteSection(title: "Delete budget",
                                  message: budget.walletID != nil && store.walletCan("budgets.delete") ? "Delete this budget in Wallet too? This can't be undone." : "Delete this budget?") {
                        store.deleteBudget(budget.id); dismiss()
                    }
                }
            }
            .navigationTitle(budget.name.isEmpty ? "New budget" : budget.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if budget.limit > 0 { limitText = NSDecimalNumber(decimal: budget.limit).stringValue } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        budget.limit = ValueParsers.parseDecimal(limitText)?.magnitudeValue ?? 0
                        if budget.name.isEmpty { budget.name = budget.categories.first ?? "All spending" }
                        if budget.walletID != nil {
                            let b = budget
                            Task { await store.saveWalletBudget(b) }
                        } else if creatingInWallet {
                            let b = budget
                            Task { await store.createWalletBudget(b) }
                        } else {
                            store.upsertBudget(budget)
                        }
                        dismiss()
                    }
                    .disabled((ValueParsers.parseDecimal(limitText) ?? 0) <= 0 || (budget.walletID != nil && !store.canEditWalletBudgets))
                }
            }
        }
    }
}

struct GoalEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State var goal: SavingsGoal
    @State private var targetText = ""
    @State private var hasDate = false
    @State private var date = Date().addingTimeInterval(86_400 * 180)

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $goal.name)
                TextField("Target amount", text: $targetText).keyboardType(.decimalPad)
                Toggle("Target date", isOn: $hasDate)
                if hasDate { DatePicker("By", selection: $date, displayedComponents: .date) }
                Section("Counts toward the goal (none = forecast accounts)") {
                    ForEach(store.snapshot.accounts.filter { !$0.isArchived }) { a in
                        Toggle(a.name, isOn: Binding(get: { goal.accountIDs.contains(a.id) }, set: { on in
                            if on { goal.accountIDs.append(a.id) } else { goal.accountIDs.removeAll { $0 == a.id } }
                        }))
                    }
                }
                if store.snapshot.goals.contains(where: { $0.id == goal.id }) {
                    DeleteSection(title: goal.walletID != nil ? "Hide goal" : "Delete goal",
                                  message: goal.walletID != nil ? "Wallet's API can't delete goals, so it reappears on the next sync. Hide it until then?" : "Delete this goal?",
                                  footer: goal.walletID != nil ? "Delete Wallet goals in the Wallet app." : nil) {
                        store.deleteGoal(goal.id); dismiss()
                    }
                }
            }
            .navigationTitle(goal.name.isEmpty ? "New goal" : goal.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if goal.target > 0 { targetText = NSDecimalNumber(decimal: goal.target).stringValue }
                if let d = goal.targetDate { hasDate = true; date = store.clock.noon(d.dayNumber) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        goal.target = ValueParsers.parseDecimal(targetText)?.magnitudeValue ?? 0
                        goal.targetDate = hasDate ? store.clock.civil(for: date) : nil
                        if goal.name.isEmpty { goal.name = "Savings goal" }
                        store.upsertGoal(goal)
                        dismiss()
                    }
                    .disabled((ValueParsers.parseDecimal(targetText) ?? 0) <= 0)
                }
            }
        }
    }
}

struct PlannedEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State var payment: PlannedPayment
    @State private var amountText = ""
    @State private var isIncome = false
    @State private var start = Date()
    @State private var recurrenceTag = 2
    @State private var interval = 1

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $payment.name)
                Picker("Type", selection: $isIncome) { Text("Bill / expense").tag(false); Text("Income").tag(true) }
                    .pickerStyle(.segmented)
                TextField("Amount", text: $amountText).keyboardType(.decimalPad)
                Picker("Category", selection: $payment.category) {
                    ForEach(CategoryCatalog.all, id: \.self) { Text($0).tag($0) }
                }
                DatePicker("First date", selection: $start, displayedComponents: .date)
                Picker("Repeats", selection: $recurrenceTag) {
                    Text("Once").tag(0); Text("Weekly").tag(1); Text("Monthly").tag(2); Text("Yearly").tag(3)
                }
                if recurrenceTag == 1 || recurrenceTag == 2 {
                    Stepper("Every \(interval) \(recurrenceTag == 1 ? "week(s)" : "month(s)")", value: $interval, in: 1...12)
                }
                Toggle("Active", isOn: $payment.isActive)
                if store.snapshot.plannedPayments.contains(where: { $0.id == payment.id }) {
                    DeleteSection(title: "Delete planned payment",
                                  message: payment.walletID != nil && store.walletCan("standingOrders.delete") ? "Delete this planned payment in Wallet too? This can't be undone." : "Delete this planned payment?") {
                        store.deletePlanned(payment.id); dismiss()
                    }
                }
            }
            .navigationTitle(payment.name.isEmpty ? "Planned payment" : payment.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if payment.amount != 0 { amountText = NSDecimalNumber(decimal: payment.amount.magnitudeValue).stringValue; isIncome = payment.amount > 0 }
                start = store.clock.noon(payment.start.dayNumber)
                switch payment.recurrence {
                case .once: recurrenceTag = 0
                case .weekly(let n): recurrenceTag = 1; interval = n
                case .monthly(let n): recurrenceTag = 2; interval = n
                case .yearly: recurrenceTag = 3
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let v = ValueParsers.parseDecimal(amountText)?.magnitudeValue ?? 0
                        payment.amount = isIncome ? v : -v
                        payment.start = store.clock.civil(for: start)
                        switch recurrenceTag {
                        case 0: payment.recurrence = .once
                        case 1: payment.recurrence = .weekly(interval: interval)
                        case 3: payment.recurrence = .yearly
                        default: payment.recurrence = .monthly(interval: interval)
                        }
                        if payment.name.isEmpty { payment.name = payment.category }
                        store.upsertPlanned(payment)
                        dismiss()
                    }
                    .disabled((ValueParsers.parseDecimal(amountText) ?? 0) == 0)
                }
            }
        }
    }
}
