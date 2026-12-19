import SwiftUI
import Charts
import BudgetFlowCore

struct InsightsView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var categoryWindow = 0

    var body: some View {
        ScrollView {
            if let r = store.report, store.hasData {
                VStack(alignment: .leading, spacing: 16) {
                    CashFlowCard(report: r)
                    SavingsRateCard(report: r)
                    CategoryCard(slices: categoryWindow == 0 ? r.categoriesLast30 : r.categoriesThisMonth, window: $categoryWindow)
                    RecurringCard(streams: r.recurring)
                    UnusualCard(items: r.largeExpenses)
                    WeekdayCard(values: r.weekdayExpense)
                    HealthCard(report: r)
                }
                .padding()
            } else {
                ContentUnavailableView("No insights yet", systemImage: "chart.pie", description: Text("Import records to see where your money flows."))
                    .padding(.top, 80)
            }
        }
        .background(Brand.canvas)
    }
}

/// Insights tab: one place for every analysis screen.
struct InsightsHubView: View {
    enum Page: String, CaseIterable { case report = "Report", overview = "Overview", review = "Review", breakdown = "Breakdown" }
    @AppStorage("insightsPage") private var page: Page = .report

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .report: MoneyReportView()
                case .overview: InsightsView()
                case .review: ReviewView()
                case .breakdown: BreakdownView()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Section", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(.bar)
                    .accessibilityIdentifier("insightsPicker")
            }
            .navigationTitle("Insights")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct CashFlowCard: View {
    @EnvironmentObject private var store: FinanceStore
    let report: InsightReport

    struct Bar: Identifiable { let id: String; let month: Date; let kind: String; let value: Double }

    var body: some View {
        let months = Array(report.months.suffix(6))
        let bars = months.flatMap { m -> [Bar] in
            let d = m.month.dayNumber.chartDate
            return [Bar(id: m.id + "i", month: d, kind: "Income", value: m.income),
                    Bar(id: m.id + "e", month: d, kind: "Spending", value: m.expense)]
        }
        BFCard {
            SectionTitle(title: "Where your money flows", systemImage: "arrow.left.arrow.right")
            Chart {
                ForEach(bars) { b in
                    BarMark(x: .value("Month", b.month, unit: .month), y: .value("Amount", b.value))
                        .foregroundStyle(by: .value("Kind", b.kind))
                        .position(by: .value("Kind", b.kind))
                }
            }
            .chartForegroundStyleScale(["Income": Brand.income, "Spending": Brand.expense])
            .chartLegend(position: .top, alignment: .leading)
            .simpleMoneyAxis(code: store.currency)
            .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated)) } }
            .frame(height: 180)
            if let m = months.last {
                Text("\(m.month.dayNumber.chartDate.formatted(.dateTime.month(.wide))): \(m.net >= 0 ? "saved" : "overspent") \(Fmt.money(abs(m.net), code: store.currency))")
                    .font(BFFont.subheadline.weight(.medium)).foregroundStyle(m.net >= 0 ? Brand.income : Brand.expense)
            }
            Text("Last 6 months; the latest may be partial. Transfers are excluded.")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}

struct SavingsRateCard: View {
    let report: InsightReport

    var body: some View {
        let points = report.savingsRate.suffix(180)
        BFCard {
            SectionTitle(title: "Savings rate, day by day", systemImage: "leaf")
            Chart {
                ForEach(points.filter { $0.rolling30 != nil }) { p in
                    LineMark(x: .value("Day", p.day.chartDate), y: .value("Rate", clamp(p.rolling30)), series: .value("Window", "30-day"))
                        .foregroundStyle(by: .value("Window", "30-day"))
                }
                RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.gray.opacity(0.4))
            }
            .chartForegroundStyleScale(["30-day": Brand.teal])
            .chartLegend(.hidden)
            .simplePercentAxis()
            .simpleDateAxis(days: points.count)
            .frame(height: 190)
            HStack {
                metric("30-day", points.last?.rolling30)
                metric("90-day", points.last?.rolling90)
                metric("Momentum", points.last?.ewma)
            }
            Text("Savings rate = (income − spending) ÷ income, recomputed every day. Each payday is spread over the 30 days after it arrives, so the rate doesn't jump just because a window happens to hold one payday or three. Momentum weights recent days more (half-life 30 days).")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }

    private func clamp(_ v: Double?) -> Double { max(-1, min(1, v ?? 0)) }

    private func metric(_ title: String, _ v: Double?) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(BFFont.caption).foregroundStyle(.secondary)
            Text(Fmt.percent(v)).font(BFFont.headline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CategoryCard: View {
    @EnvironmentObject private var store: FinanceStore
    let slices: [CategorySlice]
    @Binding var window: Int

    var body: some View {
        BFCard {
            HStack {
                SectionTitle(title: "Spending by category", systemImage: "chart.pie")
                Spacer()
                Picker("Window", selection: $window) {
                    Text("30 days").tag(0)
                    Text("This month").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
            }
            if slices.isEmpty {
                Text("No expenses in the latest recorded window.").font(BFFont.callout).foregroundStyle(.secondary)
            } else {
                ForEach(slices) { s in
                    DisclosureGroup {
                        ForEach(s.leaves) { leaf in
                            HStack {
                                Text(leaf.name).font(BFFont.footnote)
                                Spacer()
                                Text("\(leaf.count)×").font(BFFont.caption).foregroundStyle(.secondary)
                                Text(Fmt.money(leaf.total, code: store.currency)).font(BFFont.footnote)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(s.group).font(BFFont.subheadline.weight(.medium))
                                Spacer()
                                Text(Fmt.money(s.total, code: store.currency)).font(BFFont.subheadline.weight(.semibold))
                            }
                            ProgressView(value: s.share).tint(Brand.teal)
                            HStack {
                                Text(Fmt.percent(s.share, decimals: 1)).font(BFFont.caption2).foregroundStyle(.secondary)
                                Spacer()
                                if let c = s.change {
                                    Text(String(format: "%+.0f%% from previous period", c * 100)).font(BFFont.caption2)
                                        .foregroundStyle(c > 0 ? Brand.expense : Brand.income)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct RecurringCard: View {
    @EnvironmentObject private var store: FinanceStore
    let streams: [RecurringStream]

    var body: some View {
        BFCard {
            SectionTitle(title: "Detected recurring flows", systemImage: "repeat")
            if streams.isEmpty {
                Text("No stable recurring candidates detected.").font(BFFont.callout).foregroundStyle(.secondary)
            }
            ForEach(streams) { s in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(s.title).font(BFFont.subheadline.weight(.medium))
                        if !s.isActive { Pill(text: "Lapsed", color: .secondary) }
                        Spacer()
                        Text(Fmt.signedMoney(s.signedTypical, code: store.currency))
                            .font(BFFont.subheadline.weight(.semibold))
                            .foregroundStyle(s.direction > 0 ? Brand.income : Brand.expense)
                    }
                    Text("\(s.cadence.title) · seen in \(Fmt.percent(s.hitRate)) of cycles · \(s.occurrenceDays.count) times")
                        .font(BFFont.caption).foregroundStyle(.secondary)
                    if s.isActive, let next = s.nextOccurrences(after: store.clock.today(), through: store.clock.today() + 62).first {
                        Text("Next inferred date: \(Fmt.day(next))" + (s.weekendShift == .previousBusinessDay ? " (moves to Friday when it falls on a weekend)" : ""))
                            .font(BFFont.caption).foregroundStyle(.secondary)
                    }
                    if !s.annualPeaks.isEmpty {
                        Text("Yearly peak: " + s.annualPeaks.sorted { $0.key < $1.key }.map { "\(Calendar.current.monthSymbols[$0.key - 1]) ≈ \(Fmt.money($0.value, code: store.currency))" }.joined(separator: ", "))
                            .font(BFFont.caption).foregroundStyle(Brand.teal)
                    }
                }
                Divider()
            }
            Text("Candidates inferred from repeated amounts and timing; verify them against your bills and salary.")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}

struct UnusualCard: View {
    @EnvironmentObject private var store: FinanceStore
    let items: [LargeExpense]

    var body: some View {
        BFCard {
            SectionTitle(title: "Unusually large expenses", systemImage: "exclamationmark.triangle")
            if items.isEmpty {
                Text("No large-expense signals in the last 90 days.").font(BFFont.callout).foregroundStyle(.secondary)
            }
            ForEach(items.prefix(8)) { e in
                HStack {
                    VStack(alignment: .leading) {
                        Text(e.category).font(BFFont.subheadline)
                        Text("\(Fmt.day(e.day)) · typical \(Fmt.money(e.typical, code: store.currency)) · z = \(Fmt.number(e.modifiedZ, decimals: 1))")
                            .font(BFFont.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Fmt.money(e.amount, code: store.currency)).font(BFFont.subheadline.weight(.semibold))
                }
            }
            Text("Compared with your typical expense size in the same category over the last year (modified z-score > 3.5 and at least 3× the median). These may be planned purchases.")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}

struct WeekdayCard: View {
    @EnvironmentObject private var store: FinanceStore
    let values: [Double]

    struct Item: Identifiable { let id: Int; let name: String; let value: Double }

    var body: some View {
        let names = Calendar.current.shortWeekdaySymbols
        let items = values.enumerated().map { Item(id: $0.offset, name: names[$0.offset], value: $0.element) }
        BFCard {
            SectionTitle(title: "Spending rhythm by weekday", systemImage: "calendar.day.timeline.left")
            Chart(items) { i in
                BarMark(x: .value("Day", i.name), y: .value("Average", i.value))
                    .foregroundStyle(Brand.teal.gradient)
            }
            .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(d, code: store.currency)) } } } }
            .frame(height: 150)
            Text("Average spending per weekday over the last 180 days.").font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}

struct HealthCard: View {
    @EnvironmentObject private var store: FinanceStore
    let report: InsightReport

    var body: some View {
        BFCard {
            SectionTitle(title: "Stability", systemImage: "waveform.path.ecg")
            LabeledContent("Cash covers spending for", value: report.runway.days.map { "\(Int($0)) days" } ?? "—")
            LabeledContent("Average daily spending (90 d)", value: Fmt.money(report.runway.averageDailyExpense, code: store.currency))
            LabeledContent("Income variability (CV, 12 mo)", value: Fmt.percent(report.incomeVariability))
            LabeledContent("Income from recurring sources", value: Fmt.percent(report.recurringIncomeShare))
            LabeledContent("Covered learning history", value: "\(report.coveredDays) days with records")
            Text("Coverage ignores future income; investment accounts are excluded from liquid cash.")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
        .font(BFFont.subheadline)
    }
}
