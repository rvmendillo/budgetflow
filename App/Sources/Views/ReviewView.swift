import SwiftUI
import Charts
import BudgetFlowCore

/// One-screen synthesis: health score with its math, 50/30/20 split, movers, next 30 days, recurring bills and findings.
struct ReviewView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var expanded: String?

    var body: some View {
        Group {
            if let report = store.report {
                let r = ReviewEngine.review(snapshot: store.snapshot, report: report, budgets: store.budgetStatuses(), today: store.clock.today())
                content(r, report: report)
            } else {
                ProgressView("Analyzing…")
            }
        }
        .navigationTitle("Financial review")
    }

    @ViewBuilder
    private func content(_ r: FinancialReview, report: InsightReport) -> some View {
        let code = store.currency
        List {
            Section {
                HStack(spacing: 16) {
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 10)
                        Circle().trim(from: 0, to: r.score / 100).stroke(color(r.score), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(Int(r.score.rounded()))").font(BFFont.title.bold().monospacedDigit())
                    }
                    .frame(width: 84, height: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.grade).font(BFFont.title3.bold())
                        Text("Weighted from \(r.components.count) measures below. Tap one to see how it's calculated.")
                            .font(BFFont.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Health score") {
                ForEach(r.components) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(c.title).font(BFFont.subheadline.weight(.medium))
                            Spacer()
                            Text(format(c)).font(BFFont.subheadline.monospacedDigit())
                        }
                        ProgressView(value: c.score).tint(color(c.score * 100))
                        if expanded == c.key {
                            Text("Score \(Int((c.score * 100).rounded()))/100 × weight \(Int(c.weight))").font(BFFont.caption.monospacedDigit())
                            Text("Formula: \(c.formula)").font(BFFont.caption).foregroundStyle(.secondary)
                            Text("Scale: \(c.target)").font(BFFont.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { expanded = expanded == c.key ? nil : c.key } }
                }
                if !r.components.isEmpty {
                    let total = r.components.reduce(0) { $0 + $1.weight }
                    Text("Score = Σ(score × weight) ÷ \(Int(total)) × 100. Measures without enough data are left out and the rest re-weighted.")
                        .font(BFFont.caption2).foregroundStyle(.secondary)
                }
            }

            if !r.insights.isEmpty {
                Section("What stands out") {
                    ForEach(r.insights) { i in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: icon(i.severity)).foregroundStyle(tint(i.severity)).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(i.title).font(BFFont.subheadline.weight(.medium))
                                Text(i.detail).font(BFFont.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section {
                LabeledContent("Net worth", value: Fmt.money(report.netWorth, code: code))
                LabeledContent("Liquid money", value: Fmt.money(report.liquid, code: code))
                let lc = AnalyticsEngine.liquidCryptoDetail(store.snapshot)
                if let why = lc.reason {
                    LabeledContent("Stablecoins in emergency fund") { Text(why).font(BFFont.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                } else {
                    LabeledContent("Incl. stablecoins (" + lc.coins.keys.sorted().joined(separator: ", ") + ")", value: Fmt.money(lc.value, code: code))
                }
                LabeledContent("Card & loan balances", value: Fmt.money(-report.debt, code: code))
                if r.debtsNet != 0 { LabeledContent("Personal debts (net)", value: Fmt.signedMoney(r.debtsNet, code: code)) }
                LabeledContent("Avg monthly income", value: Fmt.money(r.averageMonthlyIncome, code: code))
                LabeledContent("Avg monthly spending", value: Fmt.money(r.averageMonthlyExpense, code: code))
            } header: {
                Text("Position")
            } footer: {
                Text("Liquid money includes USDT and USDC on Binance (Spot, Funding and Earn), valued at the last crypto sync. Averages use the last three complete months.")
            }

            if let s = r.split, s.income > 0 {
                Section {
                    let rows: [(String, Double, Double, Color)] = [
                        ("Needs", s.needs, 0.5, Brand.indigo), ("Wants", s.wants, 0.3, Brand.warning),
                        ("Saved", s.saved, 0.2, Brand.income)] + (s.unclassified > 0 ? [("Not classified", s.unclassified, 0, Color.secondary)] : [])
                    ForEach(rows, id: \.0) { row in
                        HStack {
                            Circle().fill(row.3).frame(width: 8, height: 8)
                            Text(row.0)
                            Spacer()
                            Text(Fmt.money(row.1, code: code)).monospacedDigit()
                            Text(Fmt.percent(s.share(row.1))).frame(width: 48, alignment: .trailing).monospacedDigit()
                            if row.2 > 0 { Text("/ \(Fmt.percent(row.2))").font(BFFont.caption).foregroundStyle(.secondary) }
                        }
                        .font(BFFont.subheadline)
                    }
                } header: {
                    Text("Needs · wants · savings")
                } footer: {
                    Text("Monthly average of the last \(s.months) complete months against income, using each category's nature from Wallet. Guideline: 50 / 30 / 20.")
                }
            }

            if !r.movers.isEmpty {
                Section {
                    ForEach(r.movers) { m in
                        HStack {
                            Text(m.group).font(BFFont.subheadline)
                            Spacer()
                            Text(Fmt.money(m.current, code: code)).font(BFFont.subheadline.monospacedDigit())
                            Text(Fmt.signedMoney(m.delta, code: code)).font(BFFont.caption.monospacedDigit())
                                .foregroundStyle(m.delta > 0 ? Brand.expense : Brand.income).frame(width: 90, alignment: .trailing)
                        }
                    }
                } header: {
                    Text("Biggest changes this month")
                } footer: {
                    Text("Spending so far this month vs the same days of last month.")
                }
            }

            Section {
                if r.upcoming.isEmpty {
                    Text("Nothing scheduled or expected.").font(BFFont.footnote).foregroundStyle(.secondary)
                }
                ForEach(r.upcoming) { u in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.name).font(BFFont.subheadline)
                            Text("\(Fmt.day(u.day)) · \(u.source)").font(BFFont.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Fmt.signedMoney(u.amount, code: code)).font(BFFont.subheadline.monospacedDigit())
                            .foregroundStyle(u.amount >= 0 ? Brand.income : Brand.expense)
                    }
                }
                LabeledContent("Net of these", value: Fmt.signedMoney(r.upcomingNet, code: code)).bold()
                LabeledContent("Liquid money afterwards", value: Fmt.money(r.liquidAfterUpcoming, code: code))
            } header: {
                Text("Next 30 days")
            } footer: {
                Text("Planned payments (including Wallet's) plus recurring flows detected in your history that aren't planned already. Everyday spending isn't included — see Forecast for that.")
            }

            if !r.subscriptions.isEmpty {
                Section {
                    ForEach(r.subscriptions.prefix(12)) { s in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(BFFont.subheadline)
                                Text(s.cadence.title).font(BFFont.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Fmt.money(abs(s.monthlyEquivalent), code: code) + "/mo").font(BFFont.subheadline.monospacedDigit())
                        }
                    }
                    LabeledContent("Total per month", value: Fmt.money(r.subscriptionsMonthly, code: code)).bold()
                    LabeledContent("Per year", value: Fmt.money(r.subscriptionsMonthly * 12, code: code))
                } header: {
                    Text("Recurring bills & subscriptions")
                } footer: {
                    Text("Detected from repeating payments with a steady amount and rhythm.")
                }
            }
        }
    }

    private func format(_ c: HealthComponent) -> String {
        switch c.unit {
        case .percent: return Fmt.percent(c.value)
        case .months: return "\(Fmt.number(c.value, decimals: 1)) mo"
        case .ratio: return Fmt.number(c.value, decimals: 2)
        }
    }

    private func color(_ score: Double) -> Color { score >= 70 ? Brand.income : score >= 45 ? Brand.warning : Brand.expense }
    private func icon(_ s: Insight.Severity) -> String {
        switch s {
        case .good: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .alert: return "exclamationmark.octagon.fill"
        }
    }
    private func tint(_ s: Insight.Severity) -> Color {
        switch s {
        case .good: return Brand.income
        case .info: return Brand.teal
        case .warning: return Brand.warning
        case .alert: return Brand.expense
        }
    }
}
