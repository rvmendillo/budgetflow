import SwiftUI
import Charts
import BudgetFlowCore

/// Shows every step of the forecast: data, decomposition, each model's formula/parameters/backtests,
/// the weights, the consensus iterations converging, the Monte Carlo batches converging, band calibration,
/// interest accrual and the recurring schedule.
struct CalculationView: View {
    @EnvironmentObject private var store: FinanceStore
    let forecast: ForecastResult

    var body: some View {
        List {
            Section {
                Text("BudgetFlow runs several independent forecasting methods, scores each one on how well it would have predicted your own past, combines them with weights earned in those backtests, and keeps re-weighting until the models' consensus stops moving. A Monte Carlo simulation, run until its statistics converge, supplies the range, which is then calibrated against the backtests.")
                    .font(BFFont.footnote)
            }
            Section("Steps") {
                ForEach(forecast.steps) { step in
                    StepView(step: step)
                }
            }
            ForEach(Array(Dictionary(grouping: forecast.models, by: \.family).sorted { $0.key < $1.key }), id: \.key) { family, models in
                Section("\(family) (\(models.count)) · \(Fmt.percent(models.map(\.finalWeight).reduce(0, +), decimals: 0))") {
                    ForEach(models) { m in
                        NavigationLink { ModelDetailView(model: m) } label: { ModelRowView(model: m) }
                    }
                }
            }
            Section("Consensus convergence") {
                ConsensusChart(report: forecast.consensus, models: forecast.models)
            }
            Section("Monte Carlo convergence") {
                MonteCarloChart(report: forecast.monteCarlo)
                HistogramChart(report: forecast.monteCarlo)
            }
            Section("Band calibration") {
                LabeledContent("Backtest folds", value: "\(forecast.calibration.folds)")
                LabeledContent("Raw Monte Carlo coverage", value: Fmt.percent(forecast.calibration.rawCoverage))
                LabeledContent("Scale factor κ", value: Fmt.number(forecast.calibration.scale, decimals: 3))
                LabeledContent("Calibrated coverage", value: Fmt.percent(forecast.calibration.calibratedCoverage))
                Text("Coverage is measured on past periods the models did not see. With few folds it is a rough check, not a guarantee.")
                    .font(BFFont.caption2).foregroundStyle(.secondary)
            }
            if !forecast.streams.isEmpty {
                Section("Recurring schedule used") {
                    ForEach(forecast.streams) { s in
                        LabeledContent("\(s.title) · \(s.cadence.title)", value: Fmt.signedMoney(s.signedTypical, code: store.currency))
                            .font(BFFont.footnote)
                    }
                }
            }
            if !forecast.interest.isEmpty {
                Section("Interest schedule (first 31 days)") {
                    ForEach(forecast.interest) { p in
                        Text(p.accountName).font(BFFont.subheadline.weight(.semibold))
                        ForEach(p.schedule.prefix(31), id: \.day) { d in
                            HStack {
                                Text(Fmt.shortDay(d.day)).frame(width: 64, alignment: .leading)
                                Text("\(Fmt.number(d.annualRatePercent, decimals: 2))%").frame(width: 60, alignment: .leading)
                                Text(Fmt.compact(d.balance, code: store.currency))
                                Spacer()
                                Text(Fmt.moneyCents(d.net, code: store.currency))
                            }
                            .font(BFFont.caption.monospacedDigit())
                        }
                    }
                }
            }
        }
        .navigationTitle("Calculation")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct StepView: View {
    @EnvironmentObject private var store: FinanceStore
    let step: CalcStep
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(step.formula).font(BFFont.caption.monospaced()).foregroundStyle(Brand.teal).padding(.vertical, 2)
            ForEach(Array(step.values.enumerated()), id: \.offset) { _, v in
                LabeledContent(v.label, value: Fmt.calcValue(v, code: store.currency)).font(BFFont.caption)
            }
            if !step.note.isEmpty { Text(step.note).font(BFFont.caption2).foregroundStyle(.secondary) }
        } label: {
            Text(step.title).font(BFFont.subheadline.weight(.medium))
        }
    }
}

struct ModelRowView: View {
    @EnvironmentObject private var store: FinanceStore
    let model: ModelReport

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.name).font(BFFont.subheadline.weight(.medium))
                Spacer()
                Text(Fmt.percent(model.finalWeight, decimals: 1)).font(BFFont.subheadline.monospacedDigit()).foregroundStyle(Brand.teal)
            }
            ProgressView(value: model.finalWeight).tint(Brand.teal)
            HStack(spacing: 10) {
                Text("MAE \(model.mae.isFinite ? Fmt.compact(model.mae, code: store.currency) : "—")")
                Text("skill \(model.skill.map { Fmt.percent($0) } ?? "—")")
                Spacer()
                Text("Σ \(Fmt.compact(model.horizonTotal, code: store.currency))")
            }
            .font(BFFont.caption).foregroundStyle(.secondary)
        }
    }
}

struct ModelDetailView: View {
    @EnvironmentObject private var store: FinanceStore
    let model: ModelReport

    struct FoldPoint: Identifiable { let id: String; let origin: Int; let kind: String; let value: Double }

    var body: some View {
        List {
            Section("Method") {
                Text(model.family).font(BFFont.footnote).foregroundStyle(.secondary)
                Text(model.formula).font(BFFont.callout.monospaced())
            }
            Section("Parameters at today's origin") {
                ForEach(Array(model.parameters.enumerated()), id: \.offset) { _, p in
                    LabeledContent(p.label, value: Fmt.calcValue(p, code: store.currency)).font(BFFont.footnote)
                }
            }
            Section("Backtest score") {
                LabeledContent("Mean absolute error", value: model.mae.isFinite ? Fmt.money(model.mae, code: store.currency) : "—")
                LabeledContent("RMSE at horizon end", value: model.rmse.isFinite ? Fmt.money(model.rmse, code: store.currency) : "—")
                LabeledContent("Bias (mean error)", value: model.bias.isFinite ? Fmt.signedMoney(model.bias, code: store.currency) : "—")
                LabeledContent("Skill vs 90-day average", value: model.skill.map { Fmt.percent($0) } ?? "—")
                LabeledContent("Prior weight w₀", value: Fmt.percent(model.priorWeight, decimals: 1))
                LabeledContent("Final weight w", value: Fmt.percent(model.finalWeight, decimals: 1))
            }
            if !model.folds.isEmpty {
                Section("Each backtest: predicted vs actual cumulative net") {
                    let pts = model.folds.flatMap { fold -> [FoldPoint] in
                        [FoldPoint(id: "\(fold.origin)a", origin: fold.origin, kind: "Actual", value: fold.actual.last ?? 0),
                         FoldPoint(id: "\(fold.origin)p", origin: fold.origin, kind: "Predicted", value: fold.predicted.last ?? 0)]
                    }
                    Chart(pts) { p in
                        PointMark(x: .value("Origin", p.origin.chartDate), y: .value("Net", p.value))
                            .foregroundStyle(by: .value("Kind", p.kind))
                    }
                    .chartForegroundStyleScale(["Actual": Color.secondary, "Predicted": Brand.teal])
                    .frame(height: 180)
                    ForEach(model.folds, id: \.origin) { fold in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("From \(Fmt.day(fold.origin)) · score \(Fmt.money(fold.score, code: store.currency))").font(BFFont.caption.weight(.semibold))
                            ForEach(Array(fold.checkpoints.enumerated()), id: \.offset) { i, h in
                                Text("day \(h): predicted \(Fmt.money(fold.predicted[i], code: store.currency)), actual \(Fmt.money(fold.actual[i], code: store.currency))")
                                    .font(BFFont.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(model.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ConsensusChart: View {
    @EnvironmentObject private var store: FinanceStore
    let report: ConsensusReport
    let models: [ModelReport]

    struct WPoint: Identifiable { let id: String; let iteration: Int; let model: String; let weight: Double }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart(report.iterations, id: \.iteration) { it in
                LineMark(x: .value("Iteration", it.iteration), y: .value("Consensus", it.consensus))
                    .foregroundStyle(Brand.teal)
                PointMark(x: .value("Iteration", it.iteration), y: .value("Consensus", it.consensus))
                    .foregroundStyle(Brand.teal)
            }
            .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(d, code: store.currency)) } } } }
            .frame(height: 150)
            let wpoints = report.iterations.flatMap { it in
                it.weights.enumerated().compactMap { i, w -> WPoint? in
                    i < models.count ? WPoint(id: "\(it.iteration)-\(i)", iteration: it.iteration, model: models[i].name, weight: w) : nil
                }
            }
            Chart(wpoints) { p in
                LineMark(x: .value("Iteration", p.iteration), y: .value("Weight", p.weight))
                    .foregroundStyle(by: .value("Model", p.model))
            }
            .chartYAxis { AxisMarks(format: Fmt.percentAxis) }
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 200)
            Text("Iteration 0 starts at the weighted median of the models' horizon totals. Each pass down-weights models far from the consensus (Tukey biweight, scale \(Fmt.money(report.scale, code: store.currency))) until nothing changes. \(report.converged ? "Converged." : "Stopped at the iteration cap.")")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}

struct MonteCarloChart: View {
    @EnvironmentObject private var store: FinanceStore
    let report: MonteCarloReport

    struct S: Identifiable { let id: String; let paths: Int; let stat: String; let value: Double }

    var body: some View {
        let series = report.batches.flatMap { b in
            [S(id: "\(b.paths)-10", paths: b.paths, stat: "P10", value: b.p10), S(id: "\(b.paths)-50", paths: b.paths, stat: "P50", value: b.p50),
             S(id: "\(b.paths)-90", paths: b.paths, stat: "P90", value: b.p90), S(id: "\(b.paths)-m", paths: b.paths, stat: "Mean", value: b.mean)]
        }
        VStack(alignment: .leading, spacing: 8) {
            Chart(series) { s in
                LineMark(x: .value("Paths", s.paths), y: .value("End balance", s.value))
                    .foregroundStyle(by: .value("Statistic", s.stat))
            }
            .chartForegroundStyleScale(["P10": Brand.expense, "P50": Brand.teal, "P90": Brand.income, "Mean": Brand.indigo])
            .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(d, code: store.currency)) } } } }
            .frame(height: 180)
            Text("\(report.paths) paths in \(report.batches.count) batches; stopped when every statistic moved less than \(Fmt.percent(report.tolerance, decimals: 1)) of the P10–P90 width three batches in a row. Last change: \(Fmt.percent(report.batches.last?.relativeChange, decimals: 2)).")
                .font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}

struct HistogramChart: View {
    @EnvironmentObject private var store: FinanceStore
    let report: MonteCarloReport

    struct B: Identifiable { let id: Int; let edge: Double; let count: Int }

    var body: some View {
        let bins = report.histogramEdges.enumerated().map { B(id: $0.offset, edge: $0.element, count: report.histogramCounts[$0.offset]) }
        VStack(alignment: .leading, spacing: 6) {
            Chart(bins) { b in
                BarMark(x: .value("End balance", b.edge), y: .value("Paths", b.count))
                    .foregroundStyle(Brand.teal.gradient)
            }
            .chartXAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(d, code: store.currency)) } } } }
            .frame(height: 140)
            Text("Distribution of simulated end balances (1st–99th percentile).").font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}
