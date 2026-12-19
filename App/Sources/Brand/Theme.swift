import SwiftUI

/// BudgetFlow brand: deep navy field, mint→teal "flow" ribbon, indigo secondary ribbon, a bright forecast point.
enum Brand {
    static let navy = Color(red: 11 / 255, green: 27 / 255, blue: 58 / 255)
    static let deepTeal = Color(red: 10 / 255, green: 92 / 255, blue: 122 / 255)
    static let teal = Color(red: 25 / 255, green: 195 / 255, blue: 177 / 255)
    static let mint = Color(red: 124 / 255, green: 242 / 255, blue: 201 / 255)
    static let indigo = Color(red: 122 / 255, green: 122 / 255, blue: 255 / 255)
    static let income = Color(red: 31 / 255, green: 170 / 255, blue: 110 / 255)
    static let expense = Color(red: 232 / 255, green: 90 / 255, blue: 79 / 255)
    static let warning = Color(red: 240 / 255, green: 160 / 255, blue: 40 / 255)

    static let tagline = "Money, in motion."
    static let subtitle = "See the rhythm behind your money."

    /// Hero surface: a quiet navy field (a whisper of teal) instead of a loud gradient.
    static var heroGradient: LinearGradient {
        LinearGradient(colors: [navy, Color(red: 14 / 255, green: 38 / 255, blue: 72 / 255)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func dynamic(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    /// Page background: near-white / deep ink.
    static let canvas = dynamic(rgb(0xF7F9FB), rgb(0x0B1220))
    /// Card surface: white / raised ink.
    static let surface = dynamic(.white, rgb(0x111A2B))
    /// 1pt card border.
    static let hairline = dynamic(rgb(0xE3E8EF), rgb(0x1F2A3D))

    static var ribbonGradient: LinearGradient {
        LinearGradient(colors: [mint, teal], startPoint: .leading, endPoint: .trailing)
    }
}

/// The BudgetFlow mark drawn as vectors so it stays crisp at any size.
struct BrandMark: View {
    var size: CGFloat = 40
    var showsBackground = true

    var body: some View {
        ZStack {
            if showsBackground {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Brand.heroGradient)
            }
            Canvas { context, canvasSize in
                let u = canvasSize.width / 1024
                var low = Path()
                low.move(to: CGPoint(x: 150 * u, y: 760 * u))
                low.addCurve(to: CGPoint(x: 860 * u, y: 470 * u), control1: CGPoint(x: 360 * u, y: 820 * u), control2: CGPoint(x: 520 * u, y: 520 * u))
                context.stroke(low, with: .color(Brand.indigo.opacity(0.8)), style: StrokeStyle(lineWidth: 38 * u, lineCap: .round))
                var main = Path()
                main.move(to: CGPoint(x: 150 * u, y: 690 * u))
                main.addCurve(to: CGPoint(x: 800 * u, y: 300 * u), control1: CGPoint(x: 420 * u, y: 700 * u), control2: CGPoint(x: 470 * u, y: 330 * u))
                context.stroke(main, with: .linearGradient(Gradient(colors: [Brand.mint, Brand.teal]),
                                                           startPoint: CGPoint(x: 150 * u, y: 690 * u), endPoint: CGPoint(x: 800 * u, y: 300 * u)),
                               style: StrokeStyle(lineWidth: 82 * u, lineCap: .round))
                let halo = CGRect(x: (815 - 92) * u, y: (296 - 92) * u, width: 184 * u, height: 184 * u)
                context.fill(Path(ellipseIn: halo), with: .color(.white.opacity(0.25)))
                let dot = CGRect(x: (815 - 58) * u, y: (296 - 58) * u, width: 116 * u, height: 116 * u)
                context.fill(Path(ellipseIn: dot), with: .color(.white))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// App header used on the main screens.
struct BrandHeader: View {
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            BrandMark(size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text("BudgetFlow")
                    .font(BFFont.title2)
                    .foregroundStyle(.primary)
                Text(subtitle ?? Brand.tagline)
                    .font(BFFont.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Rounded card container.
struct BFCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 1))
            .shadow(color: Brand.navy.opacity(0.04), radius: 8, y: 2)
    }
}

/// Small figure tile: caps label, light number, optional change chip.
struct StatTile: View {
    let label: String
    let value: String
    var delta: Double? = nil
    var goodWhenUp = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(BFFont.label).tracking(0.8).foregroundStyle(.secondary)
            Text(value).font(BFFont.number(22)).lineLimit(1).minimumScaleFactor(0.6)
            if let delta { DeltaChip(delta: delta, goodWhenUp: goodWhenUp) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// "+4.2%" chip coloured by whether the move is good.
struct DeltaChip: View {
    let delta: Double
    var goodWhenUp = true

    var body: some View {
        let good = (delta >= 0) == goodWhenUp
        Label(String(format: "%@%.1f%%", delta >= 0 ? "+" : "", delta * 100), systemImage: delta >= 0 ? "arrow.up.right" : "arrow.down.right")
            .font(BFFont.caption2)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background((good ? Brand.income : Brand.expense).opacity(0.1), in: Capsule())
            .foregroundStyle(good ? Brand.income : Brand.expense)
    }
}

struct SectionTitle: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage).fontWeight(.light).foregroundStyle(Brand.teal) }
            Text(title).font(BFFont.headline)
        }
    }
}

struct Pill: View {
    let text: String
    var color: Color = Brand.teal

    var body: some View {
        Text(text)
            .font(BFFont.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
