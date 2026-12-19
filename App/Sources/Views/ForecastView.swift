import SwiftUI
import Charts
import BudgetFlowCore

struct ForecastView: View {
    @EnvironmentObject private var store: FinanceStore
    @EnvironmentObject private var license: LicenseStore
    enum Kind: String, CaseIterable { case cash = "Cash", crypto = "Crypto" }
    @AppStorage("forecastKind") private var kind: Kind = .cash
    @State private var showDetails = false
    @State private var showNotes = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if store.cryptoAccountID != nil {
                    Picker("Forecast", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                }
                if kind == .crypto && store.cryptoAccountID != nil {
                    ProGate(feature: .cryptoForecast) { CryptoForecastContent() }
                } else {
                    cash
                }
            }
            .padding()
        }
        .background(Brand.canvas)
    }

    @ViewBuilder private var cash: some View {
        ForecastControls()
        if let f = store.forecast {
            ForecastSummary(forecast: f)
            if let end = f.end {
                Text(sentence(f, end))
                    .font(BFFont.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForecastChartCard(forecast: f)
            if !license.allows(.mlForecast) {
                Button { license.paywall = .mlForecast } label: {
                    Label("Add 5 machine-learning models with Pro", systemImage: "lock.fill").font(BFFont.footnote)
                }
            }
            BFCard {
                DisclosureGroup(isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: 16) {
                        ScenarioCard()
                        SavingsProjectionCard(forecast: f)
                        if !f.goals.isEmpty { GoalsForecastCard(forecast: f) }
                        if !f.interest.isEmpty { InterestCard(forecast: f) }
                    }
                    .padding(.top, 8)
                } label: {
                    SectionTitle(title: "Scenarios, savings, goals & interest", systemImage: "slider.horizontal.3")
                }
            }
            NavigationLink {
                CalculationView(forecast: f)
            } label: {
                BFCard {
                    HStack {
                        SectionTitle(title: "How this was calculated", systemImage: "function")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    Text("\(f.models.count) models · \(f.calibration.folds) backtests · \(f.monteCarlo.paths) simulated paths")
                        .font(BFFont.footnote).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("calculationLink")
            if !f.warnings.isEmpty {
                DisclosureGroup(isExpanded: $showNotes) {
                    ForEach(f.warnings, id: \.self) { w in
                        Text(w).font(BFFont.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
                    }
                } label: {
                    Label("\(f.warnings.count) note\(f.warnings.count == 1 ? "" : "s") about this forecast", systemImage: "exclamationmark.triangle")
                        .font(BFFont.footnote).foregroundStyle(Brand.warning)
                }
            }
        } else if store.hasData {
            BFCard { HStack { ProgressView(); Text("Running models, backtests and simulations…").font(BFFont.callout) } }
        } else {
            ContentUnavailableView("No forecast yet", systemImage: "chart.line.uptrend.xyaxis",
                                   description: Text("Import records to project your future balance."))
        }
    }

    private func sentence(_ f: ForecastResult, _ end: ForecastPoint) -> String {
        let change = end.center - f.startBalance
        let dir = change >= 0 ? "grow by \(Fmt.money(change, code: store.currency))" : "shrink by \(Fmt.money(-change, code: store.currency))"
        var s = "In \(store.horizonDays) days your money will most likely \(dir), landing between \(Fmt.money(end.lower, code: store.currency)) and \(Fmt.money(end.upper, code: store.currency))."
        if f.monteCarlo.probabilityBelowZero >= 0.05 { s += " There's a \(Fmt.percent(f.monteCarlo.probabilityBelowZero)) chance of going below zero." }
        return s
    }
}

/// Plan tab: budgets/goals/bills and the forecast, side by side.
struct PlanHubView: View {
    enum Page: String, CaseIterable { case plan = "Budgets & goals", forecast = "Forecast" }
    @AppStorage("planPage") private var page: Page = .plan

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .plan: PlanView()
                case .forecast: ForecastView()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Section", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(.bar)
                    .accessibilityIdentifier("planPicker")
            }
            .navigationTitle(page == .plan ? "Plan" : "Forecast")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct ForecastControls: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Horizon", selection: $store.horizonDays) {
                Text("30 d").tag(30)
                Text("90 d").tag(90)
                Text("6 mo").tag(182)
                Text("1 yr").tag(365)
            }
            .pickerStyle(.segmented)
            HStack {
                Menu {
                    Picker("Accounts", selection: Binding(get: { scopeTag(store.snapshot.settings.forecastScope) }, set: { store.setScope(scope($0)) })) {
                        Text("Net worth").tag(0)
                        Text("Everyday").tag(1)
                        Text("Liquid cash").tag(2)
                    }
                } label: {
                    Label(scopeName, systemImage: "building.columns").font(BFFont.subheadline)
                }
                Text(scopeHelp).font(BFFont.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if store.forecastRunning { ProgressView().controlSize(.small) }
            }
        }
    }

    private var scopeName: String {
        switch store.snapshot.settings.forecastScope {
        case .netWorth, .custom: return "Net worth"
        case .everyday: return "Everyday"
        case .liquid: return "Liquid cash"
        }
    }

    private var scopeHelp: String {
        switch store.snapshot.settings.forecastScope {
        case .netWorth: return "All accounts; transfers between them cancel out."
        case .everyday: return "Everything except investments and crypto."
        case .liquid: return "Cash, bank, e-wallet and savings only."
        case .custom: return "Selected accounts."
        }
    }

    private func scopeTag(_ s: ForecastScope) -> Int {
        switch s {
        case .netWorth, .custom: return 0
        case .everyday: return 1
        case .liquid: return 2
        }
    }

    private func scope(_ tag: Int) -> ForecastScope {
        switch tag {
        case 1: return .everyday
        case 2: return .liquid
        default: return .netWorth
        }
    }
}

struct ForecastSummary: View {
    @EnvironmentObject private var store: FinanceStore
    let forecast: ForecastResult

    var body: some View {
        let f = forecast
        VStack(alignment: .leading, spacing: 8) {
            Text("EXPECTED ON \(Fmt.day(f.end?.day ?? f.origin).uppercased())").font(BFFont.caption.weight(.bold)).foregroundStyle(.white.opacity(0.7))
            Text(Fmt.money(f.end?.center ?? f.startBalance, code: store.currency))
                .font(BFFont.number(34)).foregroundStyle(.white)
                .accessibilityIdentifier("forecastCenter")
                .explainable(NumberGlossary.explain("forecast", value: f.end?.center ?? f.startBalance,
                    display: Fmt.money(f.end?.center ?? f.startBalance, code: store.currency),
                    how: "Start from \(Fmt.money(f.startBalance, code: store.currency)) today. Add expected income \(Fmt.money(f.expectedIncome, code: store.currency)), subtract expected spending \(Fmt.money(f.expectedExpense, code: store.currency)) and planned payments. Several methods are tested on your past data and the best ones are combined.",
                    status: (f.end?.center ?? 0) >= f.startBalance ? "Your cash is expected to grow." : "Your cash is expected to shrink."))
            Text("\(Fmt.signedMoney((f.end?.center ?? 0) - f.startBalance, code: store.currency)) from \(Fmt.money(f.startBalance, code: store.currency)) today")
                .font(BFFont.subheadline).foregroundStyle(.white.opacity(0.9))
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text("\(Int(f.request.bandCoverage * 100))% range").font(BFFont.caption).foregroundStyle(.white.opacity(0.7))
                    Text("\(Fmt.compact(f.end?.lower ?? 0, code: store.currency)) – \(Fmt.compact(f.end?.upper ?? 0, code: store.currency))")
                        .font(BFFont.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
                .explainable(NumberGlossary.explain("forecastRange", value: (f.end?.upper ?? 0) - (f.end?.lower ?? 0),
                    display: "\(Fmt.compact(f.end?.lower ?? 0, code: store.currency)) – \(Fmt.compact(f.end?.upper ?? 0, code: store.currency))",
                    how: "We simulated \(f.monteCarlo.paths) possible futures from your own past days. \(Int(f.request.bandCoverage * 100))% of them ended inside this range.",
                    status: "The range is \(Fmt.money((f.end?.upper ?? 0) - (f.end?.lower ?? 0), code: store.currency)) wide."))
                VStack(alignment: .leading) {
                    Text("Lowest point").font(BFFont.caption).foregroundStyle(.white.opacity(0.7))
                    Text(f.lowest.map { "\(Fmt.compact($0.center, code: store.currency)) · \(Fmt.shortDay($0.day))" } ?? "—")
                        .font(BFFont.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
                .explainable(NumberGlossary.explain("lowest", value: f.lowest?.center ?? 0,
                    display: f.lowest.map { Fmt.money($0.center, code: store.currency) } ?? "—",
                    how: "The lowest point of the expected path\(f.lowest.map { ", on \(Fmt.day($0.day))" } ?? ""). It is usually just before income arrives.",
                    status: (f.lowest?.center ?? 0) < 0 ? "Below zero. Move money or delay a bill before then." : "Stays above zero."))
                VStack(alignment: .leading) {
                    Text("Risk of ≤ 0").font(BFFont.caption).foregroundStyle(.white.opacity(0.7))
                    Text(Fmt.percent(f.monteCarlo.probabilityBelowZero, decimals: 1)).font(BFFont.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
                .explainable(NumberGlossary.explain("belowZero", value: f.monteCarlo.probabilityBelowZero,
                    display: Fmt.percent(f.monteCarlo.probabilityBelowZero, decimals: 1),
                    how: "Out of \(f.monteCarlo.paths) simulated futures, the share where your balance fell to zero or below.",
                    status: f.monteCarlo.probabilityBelowZero < 0.05 ? "Low risk." : "Above the 5% comfort level."))
            }
            if let cross = f.firstLowerBelowZero {
                Label("Lower scenario crosses zero on \(Fmt.day(cross.day))", systemImage: "exclamationmark.triangle.fill")
                    .font(BFFont.caption).foregroundStyle(.white)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct ForecastChartCard: View {
    @EnvironmentObject private var store: FinanceStore
    let forecast: ForecastResult
    @State private var selected: Date?

    var body: some View {
        let f = forecast
        let history = Array(f.history.suffix(120))
        let step = max(1, f.points.count / 120)
        let points = f.points.enumerated().filter { $0.offset % step == 0 || $0.offset == f.points.count - 1 }.map(\.element)
        BFCard {
            SectionTitle(title: "Balance path", systemImage: "chart.xyaxis.line")
            Chart {
                ForEach(points) { p in
                    AreaMark(x: .value("Day", p.day.chartDate), yStart: .value("Low", p.lower), yEnd: .value("High", p.upper))
                        .foregroundStyle(Brand.teal.opacity(0.18))
                        .interpolationMethod(.monotone)
                }
                ForEach(history) { h in
                    LineMark(x: .value("Day", h.day.chartDate), y: .value("Balance", h.balance), series: .value("Series", "Recorded"))
                        .foregroundStyle(Color.gray)
                }
                ForEach(points) { p in
                    LineMark(x: .value("Day", p.day.chartDate), y: .value("Balance", p.center), series: .value("Series", "Forecast"))
                        .foregroundStyle(Brand.teal)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                }
                RuleMark(x: .value("Today", f.origin.chartDate))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                RuleMark(y: .value("Zero", 0)).foregroundStyle(Brand.expense.opacity(0.4))
                if let sel = selectedPoint {
                    RuleMark(x: .value("Selected", sel.day.chartDate)).foregroundStyle(Brand.indigo.opacity(0.6))
                    PointMark(x: .value("Selected", sel.day.chartDate), y: .value("Balance", sel.center)).foregroundStyle(Brand.indigo)
                }
            }
            .chartXSelection(value: $selected)
            .simpleMoneyAxis(code: store.currency)
            .simpleDateAxis(days: history.count + points.count)
            .frame(height: 260)
            if let sel = selectedPoint {
                HStack {
                    Text(Fmt.day(sel.day)).font(BFFont.footnote.weight(.semibold))
                    Spacer()
                    Text("\(Fmt.money(sel.center, code: store.currency)) (\(Fmt.compact(sel.lower, code: store.currency)) – \(Fmt.compact(sel.upper, code: store.currency)))")
                        .font(BFFont.footnote)
                }
                if abs(sel.scheduled) > 0.5 {
                    Text("Scheduled that day: \(Fmt.signedMoney(sel.scheduled, code: store.currency))").font(BFFont.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Gray: recorded balance. Teal: consensus forecast with its calibrated range. Drag to inspect a day.")
                    .font(BFFont.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var selectedPoint: ForecastPoint? {
        guard let selected else { return nil }
        let day = DayClock(timeZone: .current).dayNumber(for: selected)
        return forecast.points.first { $0.day == day }
    }
}

struct ScenarioCard: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var extraText = ""

    var body: some View {
        BFCard {
            SectionTitle(title: "Change future spending", systemImage: "slider.horizontal.3")
            HStack {
                Text("Spending")
                Spacer()
                Text(String(format: "%+.0f%%", store.scenario.spendingChange * 100)).font(BFFont.headline.monospacedDigit())
            }
            Slider(value: $store.scenario.spendingChange, in: -0.5...0.5, step: 0.05)
            HStack {
                Text("Extra monthly net cash flow")
                Spacer()
                TextField("0", text: $extraText)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 120)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { applyExtra() }
            }
            Toggle("Include planned payments", isOn: $store.scenario.includePlannedPayments)
            HStack {
                Button("Apply") { applyExtra() }.buttonStyle(.bordered)
                Button("Reset") {
                    extraText = ""
                    store.scenario = ForecastScenario()
                }
                .buttonStyle(.bordered)
                .disabled(store.scenario.isNeutral)
            }
            Text("Spending changes apply to recurring bills and everyday spending. Extra monthly cash flow is spread over every day: positive adds income, negative adds an obligation.")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
        .onAppear { extraText = store.scenario.extraMonthlyNet == 0 ? "" : Fmt.number(store.scenario.extraMonthlyNet) }
    }

    private func applyExtra() {
        let v = ValueParsers.parseDecimal(extraText)?.doubleValue ?? 0
        if v != store.scenario.extraMonthlyNet { store.scenario.extraMonthlyNet = v }
    }
}

struct SavingsProjectionCard: View {
    @EnvironmentObject private var store: FinanceStore
    let forecast: ForecastResult

    var body: some View {
        let history = (store.report?.savingsRate.suffix(90) ?? []).filter { $0.rolling30 != nil }
        let future = forecast.savingsRate.filter { $0.rolling30 != nil }
        BFCard {
            SectionTitle(title: "Savings rate ahead", systemImage: "leaf.arrow.triangle.circlepath")
            Chart {
                ForEach(history) { p in
                    LineMark(x: .value("Day", p.day.chartDate), y: .value("Rate", max(-1, min(1, p.rolling30 ?? 0))), series: .value("S", "Recorded"))
                        .foregroundStyle(Color.gray)
                }
                ForEach(future) { p in
                    LineMark(x: .value("Day", p.day.chartDate), y: .value("Rate", max(-1, min(1, p.rolling30 ?? 0))), series: .value("S", "Expected"))
                        .foregroundStyle(Brand.teal)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
                RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.gray.opacity(0.3))
            }
            .chartYAxis { AxisMarks(format: Fmt.percentAxis) }
            .frame(height: 150)
            HStack {
                LabeledContent("Expected income", value: Fmt.money(forecast.expectedIncome, code: store.currency))
            }
            LabeledContent("Expected spending", value: Fmt.money(forecast.expectedExpense, code: store.currency))
            if let p10 = forecast.monteCarlo.savingsRateP10, let p50 = forecast.monteCarlo.savingsRateP50, let p90 = forecast.monteCarlo.savingsRateP90 {
                LabeledContent("Savings rate over horizon", value: "\(Fmt.percent(p50)) (\(Fmt.percent(p10)) – \(Fmt.percent(p90)))")
            }
            Text("Each future day's rate uses the last 30 days of spending against pay spread over its month, mixing recorded days with expected income (paydays, interest) and spending.")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
        .font(BFFont.subheadline)
    }
}

struct GoalsForecastCard: View {
    @EnvironmentObject private var store: FinanceStore
    let forecast: ForecastResult

    var body: some View {
        BFCard {
            SectionTitle(title: "Money milestones", systemImage: "flag.checkered")
            ForEach(forecast.goals) { g in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(g.name).font(BFFont.subheadline.weight(.medium))
                        Spacer()
                        Text(Fmt.money(g.target, code: store.currency)).font(BFFont.subheadline)
                    }
                    ProgressView(value: max(0, min(1, g.current / max(1, g.target)))).tint(Brand.teal)
                    if let d = g.expectedDay {
                        Text(d <= forecast.origin ? "Already reached." : "Expected \(Fmt.day(d))" + (g.conservativeDay.map { " · conservative \(Fmt.day($0))" } ?? ""))
                            .font(BFFont.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Target is not reached within this horizon under the baseline.").font(BFFont.caption).foregroundStyle(.secondary)
                    }
                    if let p = g.probabilityByTargetDate { Text("Chance by target date: \(Fmt.percent(p))").font(BFFont.caption) }
                    if let extra = g.requiredExtraPerMonth { Text("Needs about \(Fmt.money(extra, code: store.currency)) more per month").font(BFFont.caption).foregroundStyle(Brand.warning) }
                }
            }
        }
    }
}

struct InterestCard: View {
    @EnvironmentObject private var store: FinanceStore
    let forecast: ForecastResult

    var body: some View {
        BFCard {
            SectionTitle(title: "Interest earned (rate per day)", systemImage: "percent")
            ForEach(forecast.interest) { p in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(p.accountName).font(BFFont.subheadline.weight(.medium))
                        Spacer()
                        Text("+\(Fmt.moneyCents(p.totalNet, code: store.currency))").font(BFFont.subheadline.weight(.semibold)).foregroundStyle(Brand.income)
                    }
                    Text("Gross \(Fmt.moneyCents(p.totalGross, code: store.currency)) − tax \(Fmt.moneyCents(p.totalTax, code: store.currency)) · net yield \(Fmt.percent(p.effectiveNetAPY, decimals: 2))")
                        .font(BFFont.caption).foregroundStyle(.secondary)
                    Chart(p.schedule.enumerated().filter { $0.offset % max(1, p.schedule.count / 90) == 0 }.map(\.element), id: \.day) { d in
                        LineMark(x: .value("Day", d.day.chartDate), y: .value("Rate", d.annualRatePercent))
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(Brand.indigo)
                    }
                    .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let r = v.as(Double.self) { Text("\(Fmt.number(r, decimals: 1))%") } } } }
                    .frame(height: 90)
                }
            }
            Text("Interest accrues daily on the projected balance at the rate in force that day (caps and rate changes included), net of withholding tax.")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}
