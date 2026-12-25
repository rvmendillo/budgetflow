import SwiftUI
import BudgetFlowCore

/// "Where to keep your next pay": PHP vs a dollar stablecoin, with the reasons.
struct CurrencyAdviceCard: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.openURL) private var openURL
    @State private var showDetails = false

    var body: some View {
        if let a = store.currencyAdvice() {
            BFCard {
                HStack {
                    SectionTitle(title: "Where to keep your next pay", systemImage: "dollarsign.arrow.circlepath")
                    Spacer()
                    if store.fxLoading { ProgressView().controlSize(.small) }
                    else {
                        Button { Task { await store.refreshFX(force: true) } } label: { Image(systemName: "arrow.clockwise").fontWeight(.light) }
                            .accessibilityLabel("Refresh market data")
                    }
                }
                Text(a.verdict).font(BFFont.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("currencyVerdict")
                SplitBar(php: a.phpAmount, stable: a.stableAmount)
                HStack {
                    legend(color: Brand.navy, label: "Pesos", value: Fmt.money(a.phpAmount, code: store.currency))
                    Spacer()
                    legend(color: Brand.teal, label: a.coin.rawValue, value: Fmt.money(a.stableAmount, code: store.currency))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(a.signals) { n in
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
                DisclosureGroup(isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("HOW WE SPLIT IT · \(a.style.title.uppercased())").font(BFFont.label).tracking(1).foregroundStyle(.secondary)
                        ForEach(a.steps) { st in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(st.label).font(BFFont.footnote)
                                    Spacer()
                                    if st.php != 0 { Text(Fmt.money(st.php, code: store.currency)).font(BFFont.caption).monospacedDigit().foregroundStyle(Brand.navy) }
                                    if st.stable != 0 { Text("\(Fmt.money(st.stable, code: store.currency)) \(a.coin.rawValue)").font(BFFont.caption).monospacedDigit().foregroundStyle(Brand.deepTeal) }
                                }
                                Text(st.note).font(BFFont.caption2).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        Text("WHAT WE LOOKED AT").font(BFFont.label).tracking(1).foregroundStyle(.secondary).padding(.top, 4)
                        ForEach(a.factors) { f in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: Self.arrow(f.direction)).fontWeight(.light)
                                    .foregroundStyle(f.direction == 1 ? Brand.deepTeal : f.direction == -1 ? Brand.navy : .secondary)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack {
                                        Text(f.name).font(BFFont.footnote)
                                        Spacer()
                                        Text(f.weight > 0 ? "\(Int(f.weight * 100))%" : "adjusts").font(BFFont.caption2).foregroundStyle(.secondary)
                                    }
                                    Text(f.direction == nil ? "No data right now." : f.note).font(BFFont.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("factor.\(f.id)")
                        }
                        ForEach(a.findings) { f in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(f.title).font(BFFont.subheadline.weight(.medium))
                                Text(f.plain).font(BFFont.footnote)
                                Text(f.because).font(BFFont.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !a.headlines.isEmpty {
                            Text("IN THE NEWS").font(BFFont.label).tracking(1).foregroundStyle(.secondary)
                            ForEach(a.headlines.prefix(3)) { h in
                                Button {
                                    if let u = URL(string: h.link), !h.link.isEmpty { openURL(u) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(h.title).font(BFFont.footnote).multilineTextAlignment(.leading)
                                        Text([h.source, h.date.map { Self.ago($0) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(BFFont.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Why").font(BFFont.footnote).foregroundStyle(Brand.deepTeal)
                }
                Text("\(CurrencyAdvice.disclaimer) Updated \(Self.ago(a.asOf)).")
                    .font(BFFont.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// Up arrow leans to dollars, down to pesos.
    static func arrow(_ d: Int?) -> String {
        switch d {
        case 1: return "arrow.up.right"
        case -1: return "arrow.down.right"
        case 0: return "minus"
        default: return "questionmark"
        }
    }

    static func ago(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }

    private func legend(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(BFFont.caption).foregroundStyle(.secondary)
            Text(value).font(BFFont.subheadline.weight(.medium)).monospacedDigit()
        }
    }
}

private struct SplitBar: View {
    let php: Double
    let stable: Double

    var body: some View {
        GeometryReader { g in
            let total = max(php + stable, 1)
            HStack(spacing: 2) {
                Capsule().fill(Brand.navy).frame(width: max(4, g.size.width * php / total))
                if stable > 0 { Capsule().fill(Brand.teal) }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}
