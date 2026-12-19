import SwiftUI
import Charts
import BudgetFlowCore

struct AccountsView: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        let balances = store.balances
        let native = store.nativeBalances
        List {
            ForEach(AccountKind.allCases) { kind in
                let accounts = store.snapshot.accounts.filter { $0.kind == kind }
                if !accounts.isEmpty {
                    Section(kind.displayName) {
                        ForEach(accounts) { a in
                            NavigationLink { AccountEditorView(accountID: a.id) } label: {
                                HStack {
                                    Image(systemName: a.kind.symbolName).foregroundStyle(Brand.teal).frame(width: 26)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(a.name).font(BFFont.subheadline.weight(.medium))
                                        HStack(spacing: 4) {
                                            if a.reconciliation?.source == .bank { Pill(text: "Live", color: Brand.income) }
                                            else if a.reconciliation != nil { Pill(text: "Reconciled", color: Brand.teal) }
                                            else if !a.kind.isLiability && (balances[a.id] ?? 0) < -0.005 { Pill(text: "Set balance", color: Brand.warning) }
                                            if a.interest != nil { Pill(text: "Interest", color: Brand.indigo) }
                                            if a.isArchived { Pill(text: "Hidden", color: .secondary) }
                                        }
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing) {
                                        Text(Fmt.moneyCents((native[a.id] ?? 0).doubleValue, code: a.currency)).font(BFFont.subheadline.monospacedDigit())
                                        if a.currency != store.currency {
                                            Text(Fmt.money(balances[a.id] ?? 0, code: store.currency)).font(BFFont.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Section {
                Text("Balances are derived from recorded history. Wallet exports don't include starting balances, so reconcile accounts to include money held before the export began. Use a negative balance for credit-card debt.")
                    .font(BFFont.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Accounts")
    }
}

struct AccountEditorView: View {
    @EnvironmentObject private var store: FinanceStore
    let accountID: String
    @State private var account: FinanceAccount?
    @State private var balanceText = ""
    @State private var newRateStart = Date()
    @State private var newRateText = ""
    @State private var newCapText = ""
    @State private var newAboveText = ""
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let binding = Binding($account) {
                let a = binding.wrappedValue
                let native = (store.nativeBalances[a.id] ?? 0).doubleValue
                Section("Account") {
                    TextField("Name", text: binding.name)
                    Picker("Type", selection: binding.kind) {
                        ForEach(AccountKind.allCases) { Label($0.displayName, systemImage: $0.symbolName).tag($0) }
                    }
                    LabeledContent("Currency", value: a.currency)
                    Toggle("Hide from totals and forecasts", isOn: binding.isArchived)
                }
                Section {
                    LabeledContent("Current balance", value: Fmt.moneyCents(native, code: a.currency))
                    if let r = a.reconciliation {
                        LabeledContent(r.source == .bank ? "Reported by bank" : "Set by you", value: r.asOf.formatted(date: .abbreviated, time: .shortened))
                        if r.source == .manual && a.bankLinkID != nil {
                            Button("Use the synced balance again") {
                                binding.wrappedValue.reconciliation = nil
                                Task { await store.syncWallet() }
                            }
                            .font(BFFont.footnote)
                        }
                    }
                    HStack {
                        TextField("Actual balance now", text: $balanceText).keyboardType(.numbersAndPunctuation)
                        Button("Set") {
                            if let v = ValueParsers.parseDecimal(balanceText) {
                                store.setBalance(accountID: a.id, balance: v)
                                account = store.snapshot.account(id: accountID)
                                balanceText = ""
                            }
                        }
                        .disabled(ValueParsers.parseDecimal(balanceText) == nil)
                    }
                    if a.reconciliation == nil, let suggestion = LedgerMerger.suggestedOpening(for: a, transactions: store.snapshot.transactions, referenceCurrency: store.currency) {
                        Button("Use smallest opening balance that avoids going negative (\(Fmt.moneyCents(suggestion.doubleValue, code: a.currency)))") {
                            binding.wrappedValue.openingBalance = suggestion
                        }
                        .font(BFFont.footnote)
                    }
                } header: {
                    Text("Reconcile balance")
                } footer: {
                    Text("Enter what your bank or wallet app shows now. BudgetFlow keeps your records and adjusts the starting balance; card debt is negative. A balance you set stays put through Wallet syncs — use it for investment accounts, whose market value Wallet's API doesn't share.")
                }
                InterestEditor(account: binding)
                RealizedRateSection(account: a)
                if let a = account {
                    let count = store.snapshot.transactions.filter { $0.accountID == a.id }.count
                    let wallet = a.bankLinkID == WalletLiveMerger.linkID && store.walletCan("accounts.delete")
                    DeleteSection(title: "Delete account",
                                  message: wallet ? "Delete \(a.name) and its \(count) records in Wallet too? Transfers lose their other side. This can't be undone."
                                                  : "Delete \(a.name) and its \(count) records from BudgetFlow?",
                                  footer: wallet ? "Wallet refuses while a budget, planned payment or rule still uses the account — the error will say so." : nil) {
                        deleting = true
                        store.deleteAccount(a.id, inWallet: wallet)
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(account?.name ?? "Account")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { account = store.snapshot.account(id: accountID) }
        .onDisappear { if let account, !deleting { store.updateAccount(account) } }
    }
}

struct InterestEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Binding var account: FinanceAccount
    @State private var start = Date()
    @State private var rateText = ""
    @State private var capText = ""
    @State private var aboveText = ""

    var body: some View {
        Section {
            Toggle("Earns interest", isOn: Binding(get: { account.interest != nil }, set: { on in
                account.interest = on ? (account.interest ?? InterestConfig(periods: [])) : nil
            }))
            if let cfg = account.interest {
                Picker("Credited", selection: Binding(get: { cfg.crediting }, set: { account.interest?.crediting = $0 })) {
                    Text("Daily").tag(InterestCrediting.daily)
                    Text("Monthly").tag(InterestCrediting.monthly)
                }
                Stepper("Withholding tax \(Fmt.number(cfg.withholdingTaxPercent))%",
                        value: Binding(get: { cfg.withholdingTaxPercent }, set: { account.interest?.withholdingTaxPercent = $0 }), in: 0...50, step: 1)
                ForEach(cfg.periods.sorted { $0.start < $1.start }) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("From \(p.start.iso): \(Fmt.number(p.annualRatePercent, decimals: 2))% p.a.").font(BFFont.subheadline)
                        if let cap = p.capAmount {
                            Text("up to \(Fmt.money(cap, code: account.currency)), then \(Fmt.number(p.rateAboveCapPercent ?? p.annualRatePercent, decimals: 2))%")
                                .font(BFFont.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in
                    let sorted = cfg.periods.sorted { $0.start < $1.start }
                    let ids = Set(idx.map { sorted[$0].id })
                    account.interest?.periods.removeAll { ids.contains($0.id) }
                }
                DatePicker("Rate from", selection: $start, displayedComponents: .date)
                TextField("Annual rate % (e.g. 3.5)", text: $rateText).keyboardType(.decimalPad)
                TextField("Up to balance (optional cap)", text: $capText).keyboardType(.decimalPad)
                TextField("Rate above cap % (optional)", text: $aboveText).keyboardType(.decimalPad)
                Button("Add rate") {
                    guard let rate = ValueParsers.parseDecimal(rateText)?.doubleValue else { return }
                    let period = InterestRatePeriod(start: store.clock.civil(for: start), annualRatePercent: rate,
                                                    capAmount: ValueParsers.parseDecimal(capText)?.doubleValue,
                                                    rateAboveCapPercent: ValueParsers.parseDecimal(aboveText)?.doubleValue)
                    account.interest?.periods.append(period)
                    account.interest?.periods.sort { $0.start < $1.start }
                    rateText = ""; capText = ""; aboveText = ""
                }
                .disabled(ValueParsers.parseDecimal(rateText) == nil)
            }
        } header: {
            Text("Savings interest")
        } footer: {
            Text("Rates can change on any day (promos, boosts, rate cuts): add a row for each change. Interest accrues daily on the projected balance at the rate in force that day, minus withholding tax (20% in the Philippines).")
        }
    }
}

struct RealizedRateSection: View {
    @EnvironmentObject private var store: FinanceStore
    let account: FinanceAccount

    var body: some View {
        let rates = InterestEngine.realizedRates(account: account, transactions: store.snapshot.transactions, clock: store.clock,
                                                 referenceCurrency: store.currency)
        if !rates.isEmpty {
            Section("Interest actually credited") {
                Chart(rates.suffix(120)) { r in
                    PointMark(x: .value("Day", r.day.chartDate), y: .value("Rate", r.annualRatePercent))
                        .foregroundStyle(Brand.indigo)
                }
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text("\(Fmt.number(d, decimals: 1))%") } } } }
                .frame(height: 140)
                let recent = Array(rates.suffix(30))
                LabeledContent("Average implied rate (last \(recent.count) credits)", value: "\(Fmt.number(Stats.mean(recent.map(\.annualRatePercent)), decimals: 2))% p.a.")
                Text("Implied annual rate = credit ÷ previous day's balance × 365\(account.interest != nil ? ", grossed up for withholding tax" : ""). Use it to set the rate schedule above.")
                    .font(BFFont.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
