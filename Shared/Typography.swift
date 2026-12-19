import SwiftUI

/// BudgetFlow type scale: Montserrat, light for large text, heavier for small text so it stays readable.
/// Every token scales with Dynamic Type. If the font files are missing, SwiftUI falls back to the system font.
enum BFFont {
    static let family = "Montserrat"

    static func make(_ size: CGFloat, _ weight: Font.Weight, relativeTo style: Font.TextStyle) -> Font {
        Font.custom(family, size: size, relativeTo: style).weight(weight)
    }

    static let largeTitle = make(32, .light, relativeTo: .largeTitle)
    static let title = make(26, .light, relativeTo: .title)
    static let title2 = make(22, .light, relativeTo: .title2)
    static let title3 = make(19, .regular, relativeTo: .title3)
    static let headline = make(16, .medium, relativeTo: .headline)
    static let body = make(16, .light, relativeTo: .body)
    static let callout = make(15, .light, relativeTo: .callout)
    static let subheadline = make(14, .regular, relativeTo: .subheadline)
    static let footnote = make(13, .regular, relativeTo: .footnote)
    static let caption = make(12, .regular, relativeTo: .caption)
    static let caption2 = make(11, .regular, relativeTo: .caption2)

    /// Big money figures.
    static func number(_ size: CGFloat = 34) -> Font { make(size, .light, relativeTo: .largeTitle).monospacedDigit() }
    /// Small-caps section labels.
    static let label = make(11, .semibold, relativeTo: .caption2)

    static func uiFont(_ size: CGFloat, _ name: String) -> UIFont { UIFont(name: name, size: size) ?? .systemFont(ofSize: size) }
}
