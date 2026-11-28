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

    static var heroGradient: LinearGradient {
        LinearGradient(colors: [navy, deepTeal], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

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
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle ?? Brand.tagline)
                    .font(.subheadline)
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
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct SectionTitle: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(Brand.teal) }
            Text(title).font(.headline)
        }
    }
}

struct Pill: View {
    let text: String
    var color: Color = Brand.teal

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
