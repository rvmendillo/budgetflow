import WidgetKit
import SwiftUI
import Charts
import BudgetFlowCore

/// The landscape dashboard, scaled to home-screen widget sizes.
struct DashboardEntry: TimelineEntry {
    let date: Date
    let digest: DashboardDigest?
    let currency: String
    let updated: Date?
}

struct DashboardProvider: TimelineProvider {
    func placeholder(in context: Context) -> DashboardEntry {
        DashboardEntry(date: Date(), digest: Self.sample, currency: "PHP", updated: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (DashboardEntry) -> Void) {
        completion(context.isPreview && WidgetStore.load()?.dashboard == nil ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DashboardEntry>) -> Void) {
        // The app pushes new data on every change; refresh hourly as a fallback.
        completion(Timeline(entries: [entry()], policy: .after(Date().addingTimeInterval(3600))))
    }

    private func entry() -> DashboardEntry {
        WidgetStore.markWidgetRan()
        let p = WidgetStore.load()
        return DashboardEntry(date: Date(), digest: p?.dashboard, currency: p?.currency ?? "PHP", updated: p?.updated)
    }

    /// Gallery preview only.
    static let sample = DashboardDigest(
        netWorth: 482_300, liquid: 214_800, score: 72, grade: "Good", income30: 61_000, expense30: 43_200,
        savingsRate: 0.29, spendingChange: -0.06,
        forecast: (0..<40).map { i in
            let v = 470_000 + Double(i) * 900
            return .init(day: i, value: v, low: i < 13 ? nil : v - Double(i - 13) * 700, high: i < 13 ? nil : v + Double(i - 13) * 700, ahead: i >= 13)
        },
        forecastEnd: 506_000, forecastLow: 487_000, forecastHigh: 525_000, forecastDays: 60,
        categories: [.init(name: "Food", value: 12_400), .init(name: "Bills", value: 9_800), .init(name: "Transport", value: 4_100)],
        months: [], upcoming: [.init(day: 0, name: "Electricity", amount: -3_200), .init(day: 2, name: "Salary", amount: 30_500)],
        liquidAfterUpcoming: 242_100,
        budgets: [.init(name: "Food", spent: 12_400, limit: 15_000, over: false), .init(name: "Fun", spent: 5_600, limit: 5_000, over: true)],
        insights: [], paySplit: "Next pay: ₱21,000 pesos · ₱9,000 USDT")
}

struct DashboardWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DashboardEntry

    var body: some View {
        Group {
            if let d = entry.digest {
                switch family {
                case .systemSmall: small(d)
                case .systemMedium: medium(d)
                default: large(d)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ElementBrandRow()
                    Text(WidgetStore.isAvailable ? "Open BudgetFlow once to load your dashboard." : "Can't reach BudgetFlow's data with this signature.")
                        .font(BFFont.caption).foregroundStyle(.secondary)
                }
            }
        }
        .containerBackground(for: .widget) { Color(.secondarySystemGroupedBackground) }
        .widgetURL(URL(string: "budgetflow://home"))
    }

    private var code: String { entry.currency }
    private func m(_ v: Double) -> String { ElementFormat.short(v, code: code) }
    private func signed(_ v: Double) -> String { (v >= 0 ? "+" : "") + m(v) }
    private func pct(_ v: Double?) -> String { v.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—" }

    private func scoreTint(_ s: Int) -> Color { s >= 70 ? ElementPalette.income : s >= 45 ? .orange : ElementPalette.expense }

    // MARK: Sizes

    private func small(_ d: DashboardDigest) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ElementBrandRow()
            Text("Net worth").font(BFFont.caption2).foregroundStyle(.secondary)
            Text(m(d.netWorth)).font(BFFont.number(22)).lineLimit(1).minimumScaleFactor(0.6)
            Text("Health \(d.score)/100").font(BFFont.caption2.weight(.medium)).foregroundStyle(scoreTint(d.score))
            ForecastLine(points: d.forecast, mini: true).frame(maxHeight: .infinity)
        }
    }

    private func medium(_ d: DashboardDigest) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { ElementBrandRow(); Spacer(); updated }
            tiles(d)
        }
    }

    private func large(_ d: DashboardDigest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { ElementBrandRow(); Spacer(); updated }
            tiles(d)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Balance & forecast").font(BFFont.caption.weight(.semibold))
                    Spacer()
                    if let e = d.forecastEnd {
                        Text("In \(d.forecastDays) d: \(m(e))" + (d.forecastLow.flatMap { lo in d.forecastHigh.map { " (\(m(lo))–\(m($0)))" } } ?? "")).font(BFFont.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                ForecastLine(points: d.forecast, mini: false)
            }
            .frame(maxHeight: .infinity)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Budgets").font(BFFont.caption.weight(.semibold))
                    if d.budgets.isEmpty { Text("No budgets yet.").font(BFFont.caption2).foregroundStyle(.secondary) }
                    ForEach(Array(d.budgets.prefix(3).enumerated()), id: \.offset) { _, b in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack {
                                Text(b.name).lineLimit(1)
                                Spacer()
                                Text("\(m(b.spent))/\(m(b.limit))").monospacedDigit()
                            }
                            .font(BFFont.caption2)
                            ProgressView(value: min(1, b.spent / max(1, b.limit)))
                                .tint(b.over ? ElementPalette.expense : ElementPalette.teal)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Next 30 days").font(BFFont.caption.weight(.semibold))
                    if d.upcoming.isEmpty { Text("Nothing scheduled.").font(BFFont.caption2).foregroundStyle(.secondary) }
                    ForEach(Array(d.upcoming.prefix(3).enumerated()), id: \.offset) { _, u in
                        HStack {
                            Text(u.name).lineLimit(1)
                            Spacer()
                            Text(signed(u.amount)).monospacedDigit()
                                .foregroundStyle(u.amount >= 0 ? ElementPalette.income : ElementPalette.expense)
                        }
                        .font(BFFont.caption2)
                    }
                    Divider()
                    HStack {
                        Text("Liquid after").font(BFFont.caption2.weight(.medium))
                        Spacer()
                        Text(m(d.liquidAfterUpcoming)).font(BFFont.caption2.weight(.semibold)).monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let s = d.paySplit {
                Text(s).font(BFFont.caption2).foregroundStyle(ElementPalette.deepTeal).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }

    private func tiles(_ d: DashboardDigest) -> some View {
        let trend = d.spendingChange.map { "Spending " + ($0 >= 0 ? "+" : "") + pct($0) } ?? " "
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                DashTile(title: "Net worth", value: m(d.netWorth), detail: "Liquid " + m(d.liquid))
                DashTile(title: "Health", value: "\(d.score)/100", detail: d.grade, tint: scoreTint(d.score))
            }
            GridRow {
                DashTile(title: "Last 30 days", value: signed(d.net30), detail: "In \(m(d.income30)) · out \(m(d.expense30))")
                DashTile(title: "Savings rate", value: pct(d.savingsRate), detail: trend)
            }
        }
    }

    @ViewBuilder private var updated: some View {
        if let u = entry.updated {
            Text(u, style: .relative).font(BFFont.caption2).foregroundStyle(.tertiary)
        }
    }
}

private struct DashTile: View {
    let title: String
    let value: String
    let detail: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(BFFont.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(BFFont.headline.monospacedDigit()).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).font(BFFont.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color(.systemBackground).opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Recorded balance (grey) then the forecast (teal, dashed) with its likely range.
private struct ForecastLine: View {
    let points: [DashboardDigest.Point]
    let mini: Bool

    var body: some View {
        if points.isEmpty {
            Text("Forecast appears after the app runs it.").font(BFFont.caption2).foregroundStyle(.secondary)
        } else {
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    if p.ahead, let lo = p.low, let hi = p.high {
                        AreaMark(x: .value("Day", p.day), yStart: .value("Low", lo), yEnd: .value("High", hi))
                            .foregroundStyle(ElementPalette.teal.opacity(0.18))
                    }
                }
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    LineMark(x: .value("Day", p.day), y: .value("Balance", p.value), series: .value("S", p.ahead ? "Forecast" : "Recorded"))
                        .foregroundStyle(p.ahead ? ElementPalette.teal : Color.gray)
                        .lineStyle(StrokeStyle(lineWidth: mini ? 1.5 : 2, dash: p.ahead ? [4, 3] : []))
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(mini ? .hidden : .automatic)
            .chartYScale(domain: .automatic(includesZero: false))
        }
    }
}

struct BudgetFlowDashboardWidget: Widget {
    static let kind = "BudgetFlowDashboard"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: DashboardProvider()) { entry in
            DashboardWidgetView(entry: entry)
        }
        .configurationDisplayName("Dashboard")
        .description("Your landscape dashboard on the Home Screen: net worth, health, last 30 days, savings, forecast, budgets and what's next.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
