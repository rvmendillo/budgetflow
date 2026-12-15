import SwiftUI
import Charts
import BudgetFlowCore

struct ForecastView: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForecastControls()
                    if store.cryptoAccountID != nil {
                        NavigationLink { CryptoForecastView() } label: {
                            BFCard {
                                HStack {
                                    SectionTitle(title: "Crypto forecast", systemImage: "bitcoinsign.circle")
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                Text("Binance price movement, and net worth with crypto.").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    if let f = store.forecast {
                        ForecastSummary(forecast: f)
                        ForecastChartCard(forecast: f)
                        ScenarioCard()
                        SavingsProjectionCard(forecast: f)
                        if !f.goals.isEmpty { GoalsForecastCard(forecast: f) }
                        if !f.interest.isEmpty { InterestCard(forecast: f) }
                        NavigationLink {
                            CalculationView(forecast: f)
                        } label: {
                            BFCard {
                                HStack {
                                    SectionTitle(title: "How this was calculated", systemImage: "function")
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                Text("\(f.models.count) models · \(f.calibration.folds) backtests · consensus in \(max(0, f.consensus.iterations.count - 1)) iterations · \(f.monteCarlo.paths) simulated paths")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("calculationLink")
                        ForEach(f.warnings, id: \.self) { w in
                            Label(w, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Brand.warning)
                        }
                    } else if store.hasData {
                        BFCard { HStack { ProgressView(); Text("Running models, backtests and simulations…").font(.callout) } }
                    } else {
                        ContentUnavailableView("No forecast yet", systemImage: "chart.line.uptrend.xyaxis",
                                               description: Text("Import records to project your future balance."))
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Forecast")
        }
    }
}

struct ForecastControls: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Horizon", selection: $store.horizonDays) {
                Text("30 d").tag(30)
                Text("90 d").tag(90)
                Text("6 mo").tag(182)
                Text("1 yr").tag(365)
            }
            .pickerStyle(.segmented)
            Picker("Accounts", selection: Binding(get: { scopeTag(store.snapshot.settings.forecastScope) }, set: { store.setScope(scope($0)) })) {
                Text("Net worth").tag(0)
                Text("Everyday").tag(1)
                Text("Liquid cash").tag(2)
            }
            .pickerStyle(.segmented)
            HStack {
                Text(scopeHelp).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if store.forecastRunning { ProgressView().controlSize(.small) }
            }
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
            Text("EXPECTED ON \(Fmt.day(f.end?.day ?? f.origin).uppercased())").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.7))
            Text(Fmt.money(f.end?.center ?? f.startBalance, code: store.currency))
                .font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(.white)
                .accessibilityIdentifier("forecastCenter")
            Text("\(Fmt.signedMoney((f.end?.center ?? 0) - f.startBalance, code: store.currency)) from \(Fmt.money(f.startBalance, code: store.currency)) today")
                .font(.subheadline).foregroundStyle(.white.opacity(0.9))
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text("\(Int(f.request.bandCoverage * 100))% range").font(.caption).foregroundStyle(.white.opacity(0.7))
                    Text("\(Fmt.compact(f.end?.lower ?? 0, code: store.currency)) – \(Fmt.compact(f.end?.upper ?? 0, code: store.currency))")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading) {
                    Text("Lowest point").font(.caption).foregroundStyle(.white.opacity(0.7))
                    Text(f.lowest.map { "\(Fmt.compact($0.center, code: store.currency)) · \(Fmt.shortDay($0.day))" } ?? "—")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading) {
                    Text("Risk of ≤ 0").font(.caption).foregroundStyle(.white.opacity(0.7))
                    Text(Fmt.percent(f.monteCarlo.probabilityBelowZero, decimals: 1)).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                }
            }
            if let cross = f.firstLowerBelowZero {
                Label("Lower scenario crosses zero on \(Fmt.day(cross.day))", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.white)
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
                    Text(Fmt.day(sel.day)).font(.footnote.weight(.semibold))
                    Spacer()
                    Text("\(Fmt.money(sel.center, code: store.currency)) (\(Fmt.compact(sel.lower, code: store.currency)) – \(Fmt.compact(sel.upper, code: store.currency)))")
                        .font(.footnote)
                }
                if abs(sel.scheduled) > 0.5 {
                    Text("Scheduled that day: \(Fmt.signedMoney(sel.scheduled, code: store.currency))").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Gray: recorded balance. Teal: consensus forecast with its calibrated range. Drag to inspect a day.")
                    .font(.caption2).foregroundStyle(.secondary)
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
                Text(String(format: "%+.0f%%", store.scenario.spendingChange * 100)).font(.headline.monospacedDigit())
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
                .font(.caption2).foregroundStyle(.secondary)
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
                .font(.caption2).foregroundStyle(.secondary)
        }
        .font(.subheadline)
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
                        Text(g.name).font(.subheadline.weight(.medium))
                        Spacer()
                        Text(Fmt.money(g.target, code: store.currency)).font(.subheadline)
                    }
                    ProgressView(value: max(0, min(1, g.current / max(1, g.target)))).tint(Brand.teal)
                    if let d = g.expectedDay {
                        Text(d <= forecast.origin ? "Already reached." : "Expected \(Fmt.day(d))" + (g.conservativeDay.map { " · conservative \(Fmt.day($0))" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Target is not reached within this horizon under the baseline.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let p = g.probabilityByTargetDate { Text("Chance by target date: \(Fmt.percent(p))").font(.caption) }
                    if let extra = g.requiredExtraPerMonth { Text("Needs about \(Fmt.money(extra, code: store.currency)) more per month").font(.caption).foregroundStyle(Brand.warning) }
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
                        Text(p.accountName).font(.subheadline.weight(.medium))
                        Spacer()
                        Text("+\(Fmt.moneyCents(p.totalNet, code: store.currency))").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.income)
                    }
                    Text("Gross \(Fmt.moneyCents(p.totalGross, code: store.currency)) − tax \(Fmt.moneyCents(p.totalTax, code: store.currency)) · net yield \(Fmt.percent(p.effectiveNetAPY, decimals: 2))")
                        .font(.caption).foregroundStyle(.secondary)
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
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
