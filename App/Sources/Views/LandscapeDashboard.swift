import SwiftUI
import Charts
import BudgetFlowCore

/// Shown when the phone is turned sideways: everything important on one wide screen.
struct LandscapeDashboard: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                if let report = store.report {
                    let review = ReviewEngine.review(snapshot: store.snapshot, report: report, budgets: store.budgetStatuses(), today: store.clock.today())
                    let tileWidth = (geo.size.width - 16 * 2 - 12 * 3) / 4
                    VStack(spacing: 12) {
                        HStack(spacing: 12) {
                            Tile(title: "Net worth", value: Fmt.money(report.netWorth, code: store.currency),
                                 detail: "Liquid \(Fmt.money(report.liquid, code: store.currency))")
                                .frame(width: tileWidth)
                            Tile(title: "Health", value: "\(Int(review.score.rounded()))/100", detail: review.grade,
                                 tint: review.score >= 70 ? Brand.income : review.score >= 45 ? Brand.warning : Brand.expense)
                                .frame(width: tileWidth)
                            Tile(title: "Last 30 days", value: Fmt.signedMoney(report.last30Income - report.last30Expense, code: store.currency),
                                 detail: "In \(Fmt.money(report.last30Income, code: store.currency)) · out \(Fmt.money(report.last30Expense, code: store.currency))")
                                .frame(width: tileWidth)
                            Tile(title: "Savings rate", value: Fmt.percent(report.last30SavingsRate),
                                 detail: report.spendingChange.map { "Spending \($0 >= 0 ? "+" : "")\(Fmt.percent($0)) vs prior 30" } ?? " ")
                                .frame(width: tileWidth)
                        }
                        HStack(alignment: .top, spacing: 12) {
                            Panel(title: "Balance & forecast") { forecastChart }
                                .frame(width: (geo.size.width - 44) * 0.6)
                            Panel(title: "Spending this month") { categoryChart(report) }
                        }
                        .frame(height: 230)
                        HStack(alignment: .top, spacing: 12) {
                            Panel(title: "Income vs spending, by month") { monthlyChart(report) }
                                .frame(width: (geo.size.width - 44) * 0.6)
                            Panel(title: "Next 30 days") { upcoming(review) }
                        }
                        .frame(height: 210)
                        HStack(alignment: .top, spacing: 12) {
                            Panel(title: "Budgets") { budgets }
                            Panel(title: "What stands out") { insights(review) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                } else {
                    ProgressView("Analyzing…").frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Panels

    @ViewBuilder private var forecastChart: some View {
        if let f = store.forecast {
            let history = f.history.suffix(120)
            Chart {
                ForEach(f.points) { p in
                    AreaMark(x: .value("Day", p.day.chartDate), yStart: .value("Low", p.lower), yEnd: .value("High", p.upper))
                        .foregroundStyle(Brand.teal.opacity(0.18))
                }
                ForEach(Array(history)) { h in
                    LineMark(x: .value("Day", h.day.chartDate), y: .value("Balance", h.balance), series: .value("S", "Recorded"))
                        .foregroundStyle(Brand.indigo)
                }
                ForEach(f.points) { p in
                    LineMark(x: .value("Day", p.day.chartDate), y: .value("Balance", p.center), series: .value("S", "Forecast"))
                        .foregroundStyle(Brand.teal)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
                RuleMark(x: .value("Today", f.origin.chartDate)).foregroundStyle(.secondary.opacity(0.5))
            }
            .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(d)) } } } }
            if let end = f.end {
                Text("In \(f.points.count) days: \(Fmt.money(end.center, code: store.currency)) (range \(Fmt.money(end.lower, code: store.currency)) – \(Fmt.money(end.upper, code: store.currency)))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            VStack { Spacer(); ProgressView("Running forecast…"); Spacer() }.frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func categoryChart(_ report: InsightReport) -> some View {
        let slices = Array(report.categoriesThisMonth.prefix(6))
        if slices.isEmpty {
            Text("No spending yet this month.").font(.caption).foregroundStyle(.secondary)
        } else {
            HStack {
                Chart(slices) { s in
                    SectorMark(angle: .value("Spent", s.total), innerRadius: .ratio(0.6), angularInset: 1)
                        .foregroundStyle(by: .value("Group", s.group))
                }
                .chartLegend(.hidden)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(slices) { s in
                        HStack {
                            Text(s.group).lineLimit(1)
                            Spacer()
                            Text(Fmt.compact(s.total)).monospacedDigit()
                        }
                        .font(.caption2)
                    }
                }
                .frame(maxWidth: 150)
            }
        }
    }

    private func monthlyChart(_ report: InsightReport) -> some View {
        let months = Array(report.months.suffix(12))
        return Chart {
            ForEach(months) { m in
                BarMark(x: .value("Month", m.month.dayNumber.chartDate, unit: .month), y: .value("Amount", m.income))
                    .foregroundStyle(by: .value("Type", "Income"))
                    .position(by: .value("Type", "Income"))
                BarMark(x: .value("Month", m.month.dayNumber.chartDate, unit: .month), y: .value("Amount", m.expense))
                    .foregroundStyle(by: .value("Type", "Spending"))
                    .position(by: .value("Type", "Spending"))
            }
        }
        .chartForegroundStyleScale(["Income": Brand.income, "Spending": Brand.expense])
        .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(d)) } } } }
        .chartXAxis { AxisMarks(values: .stride(by: .month, count: 2)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated)) } }
        .chartLegend(position: .top, alignment: .trailing)
    }

    @ViewBuilder private func upcoming(_ r: FinancialReview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if r.upcoming.isEmpty { Text("Nothing scheduled.").font(.caption).foregroundStyle(.secondary) }
            ForEach(r.upcoming.prefix(6)) { u in
                HStack {
                    Text(Fmt.day(u.day, style: .dateTime.month(.abbreviated).day())).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                    Text(u.name).lineLimit(1)
                    Spacer()
                    Text(Fmt.signedMoney(u.amount, code: store.currency)).monospacedDigit()
                        .foregroundStyle(u.amount >= 0 ? Brand.income : Brand.expense)
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Text("Liquid afterwards").font(.caption.weight(.medium))
                Spacer()
                Text(Fmt.money(r.liquidAfterUpcoming, code: store.currency)).font(.caption.weight(.semibold)).monospacedDigit()
            }
        }
    }

    @ViewBuilder private var budgets: some View {
        let statuses = store.budgetStatuses().filter { $0.limit > 0 }
        VStack(alignment: .leading, spacing: 6) {
            if statuses.isEmpty { Text("No budgets yet.").font(.caption).foregroundStyle(.secondary) }
            ForEach(statuses.prefix(5)) { s in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(s.budget.name).lineLimit(1)
                        Spacer()
                        Text("\(Fmt.compact(s.spent)) / \(Fmt.compact(s.limit))").monospacedDigit()
                    }
                    .font(.caption)
                    ProgressView(value: min(1, s.spent / max(1, s.limit))).tint(s.projected > s.limit ? Brand.expense : Brand.teal)
                }
            }
        }
    }

    @ViewBuilder private func insights(_ r: FinancialReview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if r.insights.isEmpty { Text("Nothing unusual.").font(.caption).foregroundStyle(.secondary) }
            ForEach(r.insights.prefix(4)) { i in
                HStack(alignment: .top, spacing: 6) {
                    Circle().fill(color(i.severity)).frame(width: 7, height: 7).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(i.title).font(.caption.weight(.medium))
                        Text(i.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    private func color(_ s: Insight.Severity) -> Color {
        switch s {
        case .good: return Brand.income
        case .info: return Brand.teal
        case .warning: return Brand.warning
        case .alert: return Brand.expense
        }
    }
}

private struct Tile: View {
    let title: String
    let value: String
    let detail: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit()).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
