import SwiftUI
import Charts
import BudgetFlowCore

struct HomeView: View {
    @EnvironmentObject private var store: FinanceStore
    var selectTab: (AppTab) -> Void
    @State private var showPicker = false
    @State private var customizingHome = false

    private var sections: Set<String> { Set(store.snapshot.settings.homeSections ?? []) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    BrandHeader(subtitle: subtitle)
                    if store.hasData {
                        NetWorthCard()
                        NeedsAttentionCard()
                        if sections.contains("accounts") { AccountStrip() }
                        HomeDashboard()
                        if let report = store.report {
                            if sections.contains("review") { ReviewTeaser(report: report) }
                            if sections.contains("month") { MonthCard(report: report) }
                        }
                        if sections.contains("forecast") { ForecastTeaser(open: { selectTab(.plan) }) }
                        if sections.contains("budgets") { BudgetsTeaser() }
                        RecentRecords(open: { selectTab(.records) })
                        Button { customizingHome = true } label: {
                            Label("Customize Home", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("customizeHome")
                    } else {
                        EmptyLedgerCard(importAction: { showPicker = true }, sampleAction: { store.loadSampleData() })
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $customizingHome) { HomeSectionsEditor() }
            .sheet(isPresented: $showPicker) {
                CopyDocumentPicker(onPick: { url in
                    showPicker = false
                    store.beginImport(from: url, cleanUpSource: true)
                }, onCancel: { showPicker = false })
                .ignoresSafeArea()
            }
        }
    }

    private var subtitle: String {
        guard let r = store.report, store.hasData else { return Brand.tagline }
        if r.dataAgeDays == 0 { return "Up to date · \(Fmt.day(r.lastDay))" }
        return "Data through \(Fmt.day(r.lastDay)) · \(r.dataAgeDays)d ago"
    }
}

struct EmptyLedgerCard: View {
    var importAction: () -> Void
    var sampleAction: () -> Void

    var body: some View {
        BFCard {
            VStack(alignment: .leading, spacing: 14) {
                Text(Brand.subtitle).font(.title3.weight(.semibold))
                Text("Import your Wallet by BudgetBakers export (Records → Export → CSV) or any bank CSV. BudgetFlow keeps a private local copy of every file and never sends your data anywhere.")
                    .font(.callout).foregroundStyle(.secondary)
                Button(action: importAction) {
                    Label("Import Wallet CSV", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("importButton")
                Button(action: sampleAction) {
                    Label("Explore with sample data", systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("sampleButton")
                Text("You can also share a CSV to BudgetFlow from Files, Mail or Wallet, or drop it in Files › On My iPhone › BudgetFlow › Drop CSV here.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct NetWorthCard: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        let r = store.report
        VStack(alignment: .leading, spacing: 10) {
            Text("YOUR MONEY").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.7))
            Text(Fmt.money(r?.netWorth ?? 0, code: store.currency))
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
                .accessibilityIdentifier("netWorth")
            HStack(spacing: 18) {
                metric("Liquid", r?.liquid ?? 0)
                metric("Last 30 days", (r?.last30Income ?? 0) - (r?.last30Expense ?? 0))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saving").font(.caption).foregroundStyle(.white.opacity(0.7))
                    Text(Fmt.percent(r?.last30SavingsRate)).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .topTrailing) { BrandMark(size: 34, showsBackground: false).padding(14).opacity(0.9) }
    }

    private func metric(_ title: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.white.opacity(0.7))
            Text(Fmt.money(value, code: store.currency)).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        }
    }
}

struct AccountStrip: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        let balances = store.balances
        let native = store.nativeBalances
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(store.snapshot.accounts.filter { !$0.isArchived }) { a in
                    NavigationLink(value: a.id) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: a.kind.symbolName).foregroundStyle(Brand.teal)
                                if a.reconciliation?.source == .bank { Pill(text: "Live", color: Brand.income) }
                            }
                            Text(a.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(Fmt.money((native[a.id] ?? 0).doubleValue, code: a.currency))
                                .font(.callout).foregroundStyle((balances[a.id] ?? 0) < 0 ? Brand.expense : .primary)
                        }
                        .padding(12)
                        .frame(width: 150, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationDestination(for: String.self) { id in AccountEditorView(accountID: id) }
    }
}

struct MonthCard: View {
    @EnvironmentObject private var store: FinanceStore
    let report: InsightReport

    var body: some View {
        BFCard {
            SectionTitle(title: "Latest 30 days", systemImage: "calendar")
            HStack {
                stat("Income", report.last30Income, Brand.income)
                Spacer()
                stat("Spending", report.last30Expense, Brand.expense)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Savings rate").font(.caption).foregroundStyle(.secondary)
                    Text(Fmt.percent(report.last30SavingsRate)).font(.headline)
                }
            }
            if let change = report.spendingChange {
                Text(String(format: "Spending %+.1f%% versus the previous 30 days", change * 100))
                    .font(.footnote).foregroundStyle(change > 0 ? Brand.expense : Brand.income)
            }
            let recent = report.savingsRate.suffix(90).filter { $0.rolling30 != nil }
            if recent.count > 5 {
                Chart(recent) { p in
                    LineMark(x: .value("Day", p.day.chartDate), y: .value("Rate", max(-1, min(1, p.rolling30 ?? 0))))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(Brand.teal)
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.gray.opacity(0.3))
                }
                .chartYAxis { AxisMarks(format: Fmt.percentAxis) }
                .chartXAxis(.hidden)
                .frame(height: 70)
                Text("Savings rate recalculated every day (last 30 days of spending vs. pay spread over its month)").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func stat(_ title: String, _ value: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Fmt.money(value, code: store.currency)).font(.headline).foregroundStyle(color)
        }
    }
}

struct ForecastTeaser: View {
    @EnvironmentObject private var store: FinanceStore
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            BFCard {
                HStack {
                    SectionTitle(title: "Forecast · \(store.horizonDays) days", systemImage: "chart.line.uptrend.xyaxis")
                    Spacer()
                    if store.forecastRunning { ProgressView().controlSize(.small) }
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                if let f = store.forecast, let end = f.end {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Fmt.money(end.center, code: store.currency)).font(.title2.weight(.bold))
                        Text(Fmt.signedMoney(end.center - f.startBalance, code: store.currency))
                            .font(.subheadline).foregroundStyle(end.center >= f.startBalance ? Brand.income : Brand.expense)
                    }
                    Text("Likely range \(Fmt.money(end.lower, code: store.currency)) – \(Fmt.money(end.upper, code: store.currency)) on \(Fmt.day(end.day))")
                        .font(.footnote).foregroundStyle(.secondary)
                    Chart {
                        ForEach(f.points.filter { $0.day % max(1, f.points.count / 60) == 0 || $0.day == end.day }) { p in
                            AreaMark(x: .value("Day", p.day.chartDate), yStart: .value("Low", p.lower), yEnd: .value("High", p.upper))
                                .foregroundStyle(Brand.teal.opacity(0.18))
                            LineMark(x: .value("Day", p.day.chartDate), y: .value("Balance", p.center))
                                .foregroundStyle(Brand.teal)
                        }
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .frame(height: 80)
                } else {
                    Text("Crunching your cash-flow patterns…").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("forecastTeaser")
    }
}

struct BudgetsTeaser: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        let statuses = store.budgetStatuses()
        if !statuses.isEmpty {
            BFCard {
                SectionTitle(title: "Budgets", systemImage: "gauge.with.dots.needle.50percent")
                ForEach(statuses.prefix(3)) { s in
                    BudgetRow(status: s)
                }
            }
        }
    }
}

struct RecentRecords: View {
    @EnvironmentObject private var store: FinanceStore
    var open: () -> Void

    var body: some View {
        BFCard {
            HStack {
                SectionTitle(title: "Recent records", systemImage: "clock")
                Spacer()
                Button("See all", action: open).font(.callout)
            }
            ForEach(store.snapshot.transactions.prefix(3)) { t in
                TransactionRow(transaction: t)
                if t.id != store.snapshot.transactions.prefix(3).last?.id { Divider() }
            }
        }
    }
}


struct ReviewTeaser: View {
    @EnvironmentObject private var store: FinanceStore
    let report: InsightReport

    var body: some View {
        let r = ReviewEngine.review(snapshot: store.snapshot, report: report, budgets: store.budgetStatuses(), today: store.clock.today())
        NavigationLink { ReviewView() } label: {
            BFCard {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Financial health").font(.headline)
                        Text("\(Int(r.score.rounded()))/100 · \(r.grade)").font(.title3.bold())
                            .foregroundStyle(r.score >= 70 ? Brand.income : r.score >= 45 ? Brand.warning : Brand.expense)
                        if let top = r.insights.first {
                            Text(top.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}


/// Up to three things worth acting on now; everything else stays off Home.
struct NeedsAttentionCard: View {
    @EnvironmentObject private var store: FinanceStore

    struct Item: Identifiable { let id: String; let icon: String; let color: Color; let text: String }

    var items: [Item] {
        var out: [Item] = []
        if let r = store.report, r.dataAgeDays > 3 {
            out.append(Item(id: "stale", icon: "clock.badge.exclamationmark", color: Brand.warning, text: "Records end \(r.dataAgeDays) days ago. Import or sync to stay current."))
        }
        if let f = store.forecast, f.monteCarlo.probabilityBelowZero >= 0.1 {
            out.append(Item(id: "risk", icon: "exclamationmark.triangle.fill", color: Brand.expense,
                            text: "\(Fmt.percent(f.monteCarlo.probabilityBelowZero)) chance of dropping below zero within \(store.horizonDays) days."))
        }
        for s in store.budgetStatuses() where s.limit > 0 && s.spent > s.limit {
            out.append(Item(id: "budget-\(s.id)", icon: "gauge.with.dots.needle.100percent", color: Brand.expense,
                            text: "\(s.budget.name) is over budget by \(Fmt.money(s.spent - s.limit, code: store.currency))."))
        }
        let today = store.clock.today()
        if let r = store.report {
            let bills = r.recurring.filter { $0.isActive && $0.direction < 0 }
                .compactMap { s in s.nextOccurrences(after: today - 1, through: today + 7).first.map { (s, $0) } }
                .sorted { $0.1 < $1.1 }
            if let bill = bills.first {
                let (s, day) = bill
                out.append(Item(id: "bill-\(s.id)", icon: "calendar.badge.clock", color: Brand.indigo,
                                text: "\(s.title) (~\(Fmt.money(s.typicalAmount, code: store.currency))) is due \(day == today ? "today" : Fmt.day(day))."))
            }
        }
        let balances = store.balances
        if store.snapshot.accounts.contains(where: { !$0.isArchived && !$0.kind.isLiability && $0.reconciliation == nil && (balances[$0.id] ?? 0) < -0.005 }) {
            out.append(Item(id: "balances", icon: "building.columns", color: Brand.warning, text: "Some balances come from records only. Set real balances in More › Accounts."))
        }
        return Array(out.prefix(3))
    }

    var body: some View {
        let list = items
        BFCard {
            SectionTitle(title: list.isEmpty ? "All clear" : "Needs attention", systemImage: list.isEmpty ? "checkmark.seal" : "bell.badge")
            if list.isEmpty {
                Text("No overspending, upcoming risks or stale data.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(list) { i in
                Label { Text(i.text).font(.subheadline).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: i.icon).foregroundStyle(i.color) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Lets the user put optional cards back on Home.
struct HomeSectionsEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss

    private let options: [(id: String, title: String, icon: String)] = [
        ("accounts", "Account balances", "building.columns"), ("review", "Financial health", "heart.text.square"),
        ("month", "Latest 30 days", "calendar"), ("forecast", "Forecast", "chart.line.uptrend.xyaxis"),
        ("budgets", "Budgets", "gauge.with.dots.needle.50percent"),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(options, id: \.id) { o in
                        Toggle(isOn: Binding(get: { (store.snapshot.settings.homeSections ?? []).contains(o.id) }, set: { on in
                            store.updateSettings { s in
                                var set = s.homeSections ?? []
                                if on { if !set.contains(o.id) { set.append(o.id) } } else { set.removeAll { $0 == o.id } }
                                s.homeSections = set
                            }
                        })) { Label(o.title, systemImage: o.icon) }
                    }
                } footer: {
                    Text("Everything here is also in Insights or Plan. Dashboard elements are customized from the Dashboard header.")
                }
            }
            .navigationTitle("Customize Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
