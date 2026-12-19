import SwiftUI
import Charts

/// Shared chart styling: few ticks, short labels, faint grid — so a chart reads at a glance.
extension View {
    /// Money y-axis: about 4 ticks, labels like ₱12K, light gridlines.
    func simpleMoneyAxis(code: String) -> some View {
        chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(d, code: code)).font(BFFont.caption2) } }
            }
        }
    }

    /// Percent y-axis with the same restraint.
    func simplePercentAxis() -> some View {
        chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int((d * 100).rounded()))%").font(BFFont.caption2) } }
            }
        }
    }

    /// Date x-axis: about 4 labels, month names (or "Mar 5" for short spans), no vertical grid.
    func simpleDateAxis(days: Int) -> some View {
        chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisTick()
                if days > 120 { AxisValueLabel(format: .dateTime.month(.abbreviated)) }
                else { AxisValueLabel(format: .dateTime.month(.abbreviated).day()) }
            }
        }
    }
}

/// Ranked horizontal bars: name, bar sized to the largest, value. Top `limit` plus "Other".
/// Easier to compare than a donut — lengths on a common baseline instead of angles.
struct RankedBars: View {
    struct Item: Identifiable {
        var id: String { name }
        var name: String
        var value: Double
    }
    let items: [Item]
    var limit = 5
    var color: Color = Brand.teal
    let format: (Double) -> String

    var body: some View {
        let sorted = items.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let top = Array(sorted.prefix(limit))
        let rest = sorted.dropFirst(limit).reduce(0) { $0 + $1.value }
        let rows = top + (rest > 0 ? [Item(name: "Other", value: rest)] : [])
        let total = sorted.reduce(0) { $0 + $1.value }
        let maxV = rows.map(\.value).max() ?? 1
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { r in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(r.name).font(BFFont.subheadline).lineLimit(1)
                        Spacer()
                        Text(format(r.value)).font(BFFont.subheadline.monospacedDigit())
                        Text(total > 0 ? "\(Int((r.value / total * 100).rounded()))%" : "")
                            .font(BFFont.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                    }
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(r.name == "Other" ? Color.secondary.opacity(0.4) : color)
                            .frame(width: max(4, g.size.width * r.value / maxV))
                    }
                    .frame(height: 6)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
