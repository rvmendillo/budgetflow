import SwiftUI
import Charts
import BudgetFlowCore

struct HomeView: View {
    @EnvironmentObject private var store: FinanceStore
    var selectTab: (AppTab) -> Void
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    BrandHeader(subtitle: subtitle)
                    if store.hasData {
                        NetWorthCard()
                        AccountStrip()
                        HomeDashboard()
                        if let report = store.report {
                            ReviewTeaser(report: report)
                            MonthCard(report: report)
                        }
                        ForecastTeaser(open: { selectTab(.forecast) })
                        BudgetsTeaser()
                        RecentRecords(open: { selectTab(.records) })
                    } else {
                        EmptyLedgerCard(importAction: { showPicker = true }, sampleAction: { store.loadSampleData() })
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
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
                metric("Card & loan debt", (r?.debt ?? 0) > 0.005 ? -(r?.debt ?? 0) : 0)
                if let days = r?.runway.days {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Runway").font(.caption).foregroundStyle(.white.opacity(0.7))
                        Text("\(Int(days)) days").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    }
                }
            }
            if store.snapshot.accounts.contains(where: needsBalance) {
                Label("Some balances come from records only — set real balances in More › Accounts.", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .topTrailing) { BrandMark(size: 34, showsBackground: false).padding(14).opacity(0.9) }
    }

    private func needsBalance(_ a: FinanceAccount) -> Bool {
        !a.isArchived && !a.kind.isLiability && a.reconciliation == nil && (store.balances[a.id] ?? 0) < -0.005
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
            ForEach(store.snapshot.transactions.prefix(6)) { t in
                TransactionRow(transaction: t)
                if t.id != store.snapshot.transactions.prefix(6).last?.id { Divider() }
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
