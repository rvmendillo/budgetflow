import SwiftUI
import Charts
import BudgetFlowCore

/// Shared between the app (Home, editor preview) and the home-screen widgets.
enum ElementFormat {
    static func value(_ v: Double?, unit: ElementUnit, code: String, compact: Bool = false) -> String {
        guard let v, v.isFinite else { return "—" }
        switch unit {
        case .percent: return v.formatted(.percent.precision(.fractionLength(0)))
        case .count: return v.formatted(.number.precision(.fractionLength(0)))
        case .days: return v.formatted(.number.precision(.fractionLength(0))) + " d"
        case .money:
            if compact || abs(v) >= 1_000_000 { return short(v, code: code) }
            return v.formatted(.currency(code: code).precision(.fractionLength(0)))
        }
    }

    static func short(_ v: Double, code: String) -> String {
        let f = NumberFormatter(); f.numberStyle = .currency; f.currencyCode = code
        let symbol = f.currencySymbol ?? code
        let sign = v < 0 ? "−" : ""
        let a = abs(v)
        func n(_ x: Double, _ d: Int) -> String { x.formatted(.number.precision(.fractionLength(d))) }
        switch a {
        case 1_000_000_000...: return "\(sign)\(symbol)\(n(a / 1e9, 2))B"
        case 1_000_000...: return "\(sign)\(symbol)\(n(a / 1e6, 2))M"
        case 10_000...: return "\(sign)\(symbol)\(n(a / 1e3, 0))K"
        case 1000...: return "\(sign)\(symbol)\(n(a / 1e3, 1))K"
        default: return "\(sign)\(symbol)\(n(a, 0))"
        }
    }

    static func change(_ c: Double?) -> String? {
        guard let c, c.isFinite else { return nil }
        return (c >= 0 ? "▲ " : "▼ ") + abs(c).formatted(.percent.precision(.fractionLength(0)))
    }
}

extension DashboardElement {
    var tint: Color { Self.color(hex: colorHex) }

    static func color(hex: String?) -> Color {
        guard let hex else { return Color(red: 25 / 255, green: 195 / 255, blue: 177 / 255) }
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return .teal }
        return Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    /// Spending going up is bad; everything else going up is good.
    var higherIsBetter: Bool {
        switch source {
        case .metric(let m): return ![.debt, .spending30, .spendingThisMonth, .spendingChange, .subscriptionsMonthly].contains(m)
        case .query(let q): return q.measure == .income || q.measure == .net
        }
    }
}

/// The app's brand colors, shared with the widget.
enum ElementPalette {
    static let navy = Color(red: 11 / 255, green: 27 / 255, blue: 58 / 255)
    static let deepTeal = Color(red: 10 / 255, green: 92 / 255, blue: 122 / 255)
    static let teal = Color(red: 25 / 255, green: 195 / 255, blue: 177 / 255)
    static let mint = Color(red: 124 / 255, green: 242 / 255, blue: 201 / 255)
    static let income = Color(red: 31 / 255, green: 170 / 255, blue: 110 / 255)
    static let expense = Color(red: 232 / 255, green: 90 / 255, blue: 79 / 255)
}

/// Small version of the app's logo + name, used in widget headers.
struct ElementBrandRow: View {
    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(LinearGradient(colors: [ElementPalette.navy, ElementPalette.teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 14, height: 14)
                .overlay(Image(systemName: "waveform.path").font(.system(size: 8, weight: .bold)).foregroundStyle(ElementPalette.mint))
            Text("BudgetFlow").font(BFFont.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
    }
}

/// Draws one element. `compact` = small widget / grid tile.
struct ElementView: View {
    let element: DashboardElement
    let result: ElementResult
    let currency: String
    var compact = false
    var maxPoints = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(element.title).font(BFFont.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                if let c = ElementFormat.change(result.change) {
                    let good = (result.change ?? 0) >= 0 ? element.higherIsBetter : !element.higherIsBetter
                    Text(c).font(BFFont.caption2.weight(.semibold)).foregroundStyle(good ? ElementPalette.income : ElementPalette.expense)
                }
            }
            switch element.style {
            case .number: number
            case .ring: ring
            case .bars: header; bars
            case .line: header; line
            case .list: header; list
            }
        }
    }

    private var header: some View {
        Text(ElementFormat.value(result.value, unit: result.unit, code: currency, compact: true))
            .font(BFFont.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
    }

    private var number: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ElementFormat.value(result.value, unit: result.unit, code: currency, compact: compact))
                .font((compact ? Font.title2 : .title).bold().monospacedDigit())
                .foregroundStyle(element.tint)
                .lineLimit(1).minimumScaleFactor(0.5)
            if !result.caption.isEmpty {
                Text(result.caption).font(BFFont.caption2).foregroundStyle(.secondary).lineLimit(compact ? 2 : 1)
            }
            if let p = result.progress(target: element.target) {
                ProgressView(value: p).tint(element.tint)
            }
            Spacer(minLength: 0)
        }
    }

    private var ring: some View {
        let p = result.progress(target: element.target ?? 1) ?? 0
        return HStack(spacing: 12) {
            ZStack {
                Circle().stroke(element.tint.opacity(0.2), lineWidth: 8)
                Circle().trim(from: 0, to: p).stroke(element.tint, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
                Text(ElementFormat.value(result.value, unit: result.unit, code: currency, compact: true))
                    .font(BFFont.caption.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5).padding(6)
            }
            .frame(width: compact ? 70 : 80, height: compact ? 70 : 80)
            if !compact {
                VStack(alignment: .leading, spacing: 2) {
                    if let t = element.target { Text("Target " + ElementFormat.value(t, unit: result.unit, code: currency)).font(BFFont.caption) }
                    Text(result.caption).font(BFFont.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var shown: [ElementPoint] { isTimeSeries ? result.points : Array(result.points.prefix(maxPoints)) }
    private var isTimeSeries: Bool {
        if case .query(let q) = element.source { return q.groupBy.isTime }
        return false
    }

    @ViewBuilder private var bars: some View {
        if result.points.isEmpty { empty } else if isTimeSeries {
            Chart(shown) { p in
                BarMark(x: .value("When", p.label), y: .value("Value", p.value))
                    .foregroundStyle(p.value >= 0 ? element.tint : ElementPalette.expense)
                    .cornerRadius(2)
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisValueLabel() } }
            .chartYAxis(.hidden)
        } else {
            let top = shown.map { abs($0.value) }.max() ?? 1
            VStack(alignment: .leading, spacing: compact ? 3 : 5) {
                ForEach(shown) { p in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(p.label).lineLimit(1)
                            Spacer()
                            Text(ElementFormat.value(p.value, unit: result.unit, code: currency, compact: true)).monospacedDigit()
                        }
                        .font(BFFont.caption2)
                        GeometryReader { g in
                            Capsule().fill(element.tint).frame(width: max(2, g.size.width * abs(p.value) / max(top, 1)))
                        }
                        .frame(height: 4)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private var line: some View {
        if result.points.isEmpty { empty } else {
            Chart(Array(result.points.enumerated()), id: \.offset) { i, p in
                AreaMark(x: .value("i", i), y: .value("Value", p.value))
                    .foregroundStyle(LinearGradient(colors: [element.tint.opacity(0.35), element.tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("i", i), y: .value("Value", p.value)).foregroundStyle(element.tint)
                if let t = element.target {
                    RuleMark(y: .value("Target", t)).foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            if !compact, let f = result.points.first, let l = result.points.last {
                HStack { Text(f.label); Spacer(); Text(l.label) }.font(BFFont.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var list: some View {
        if result.points.isEmpty { empty } else {
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                ForEach(Array(shown.enumerated()), id: \.offset) { i, p in
                    HStack {
                        Text("\(i + 1)").font(BFFont.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
                        Text(p.label).lineLimit(1)
                        Spacer()
                        Text(ElementFormat.value(p.value, unit: result.unit, code: currency, compact: true)).monospacedDigit()
                    }
                    .font(BFFont.caption)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var empty: some View {
        Text("No records match.").font(BFFont.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
