import SwiftUI
import BudgetFlowCore

/// "Your money report": the plain-language story of your money, with every number explained.
struct MoneyReportView: View {
    @EnvironmentObject private var store: FinanceStore
    @AppStorage("reportPeriod") private var period: MoneyReportEngine.Period = .thisMonth

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Period", selection: $period) {
                    ForEach(MoneyReportEngine.Period.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("reportPeriod")
                if let r = store.moneyReport(period) {
                    VerdictCard(report: r)
                    HStack(spacing: 12) {
                        ForEach(r.headline) { n in
                            BFCard(padding: 12) { StatTile(label: n.label, value: n.display) }.explainable(n).accessibilityIdentifier("headline.\(n.id)")
                        }
                    }
                    if !r.actions.isEmpty { ActionsCard(actions: r.actions) }
                    ForEach(r.sections) { SectionCard(section: $0) }
                    Text("Tap any number to see what it means and how we worked it out.")
                        .font(BFFont.footnote).foregroundStyle(.secondary)
                    ShareLink(item: r.shareText()) {
                        Label("Share report", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    ContentUnavailableView("No report yet", systemImage: "doc.text",
                                           description: Text("Import or sync your records to get a plain-language report."))
                }
            }
            .padding()
        }
        .background(Brand.canvas)
    }
}

extension MoneyReport.Tone {
    var color: Color {
        switch self {
        case .good: return Brand.income
        case .neutral: return Brand.teal
        case .watch: return Brand.warning
        case .alert: return Brand.expense
        }
    }
    var word: String {
        switch self {
        case .good: return "Good"
        case .neutral: return "Info"
        case .watch: return "Watch"
        case .alert: return "Act"
        }
    }
}

private struct VerdictCard: View {
    let report: MoneyReport

    var body: some View {
        BFCard(padding: 20) {
            HStack {
                Text("\(report.periodTitle.uppercased()) · IN SHORT").font(BFFont.label).tracking(1.2).foregroundStyle(.secondary)
                Spacer()
                if let s = report.score {
                    Text("\(Int(s.rounded()))/100").font(BFFont.footnote).foregroundStyle(report.tone.color)
                        .explainable(NumberGlossary.explain("score", value: s, display: "\(Int(s.rounded())) / 100",
                            how: "A weighted mix of savings rate, emergency fund, budgets, debt and income steadiness. See Insights → Review for each part.",
                            status: ReviewEngine.grade(s)))
                }
            }
            Text(report.verdict).font(BFFont.title3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("reportVerdict")
            Rectangle().fill(report.tone.color).frame(width: 44, height: 2)
        }
    }
}

private struct ActionsCard: View {
    let actions: [MoneyReport.Action]

    var body: some View {
        BFCard {
            SectionTitle(title: "Top things to do", systemImage: "checklist")
            ForEach(Array(actions.enumerated()), id: \.element.id) { i, a in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(i + 1)").font(BFFont.headline).foregroundStyle(.white)
                        .frame(width: 26, height: 26).background(Brand.deepTeal, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(a.title).font(BFFont.headline)
                        Text(a.detail).font(BFFont.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if i < actions.count - 1 { Divider() }
            }
        }
    }
}

private struct SectionCard: View {
    let section: MoneyReport.Section
    @State private var open = true

    var body: some View {
        BFCard {
            DisclosureGroup(isExpanded: $open) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(section.findings) { FindingRow(finding: $0) }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: section.symbol).fontWeight(.light).foregroundStyle(Brand.teal)
                    Text(section.title).font(BFFont.headline).foregroundStyle(.primary)
                    Spacer()
                    Circle().fill(section.tone.color).frame(width: 8, height: 8)
                }
            }
            .tint(.secondary)
        }
    }
}

private struct FindingRow: View {
    let finding: MoneyReport.Finding
    @State private var showWhy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(finding.tone.color).frame(width: 7, height: 7)
                Text(finding.title).font(BFFont.headline)
            }
            Text(finding.plain).font(BFFont.body).fixedSize(horizontal: false, vertical: true)
            if !finding.numbers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(finding.numbers) { n in
                            HStack(spacing: 4) {
                                Text(n.label).foregroundStyle(.secondary)
                                Text(n.display)
                                Image(systemName: "info.circle").fontWeight(.light).foregroundStyle(Brand.teal)
                            }
                            .font(BFFont.caption)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .overlay(Capsule().strokeBorder(Brand.hairline))
                            .explainable(n)
                        }
                    }
                }
            }
            Button { withAnimation { showWhy.toggle() } } label: {
                Label(showWhy ? "Hide why" : "Why we say this", systemImage: showWhy ? "chevron.up" : "questionmark.circle")
                    .font(BFFont.caption)
            }
            .buttonStyle(.plain).foregroundStyle(Brand.deepTeal)
            if showWhy {
                VStack(alignment: .leading, spacing: 4) {
                    Text(finding.because)
                    Text(finding.confidence.phrase).foregroundStyle(.secondary)
                }
                .font(BFFont.footnote)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.canvas, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.leading, 2)
    }
}
