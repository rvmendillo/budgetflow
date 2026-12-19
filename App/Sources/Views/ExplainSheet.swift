import SwiftUI
import BudgetFlowCore

/// Tap any figure to see what it means, how it was worked out with your numbers, and what's good.
struct ExplainSheet: View {
    let number: ExplainedNumber
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(number.label.uppercased()).font(BFFont.label).tracking(1.2).foregroundStyle(.secondary)
                        Text(number.display).font(BFFont.number(40)).foregroundStyle(Brand.navy)
                        Rectangle().fill(Brand.ribbonGradient).frame(width: 44, height: 2)
                    }
                    block("What it means", "text.book.closed", number.meaning)
                    block("How we worked it out", "function", number.howCalculated)
                    block("What's good", "checkmark.circle", number.goodRange)
                    block("Where you stand", "location", number.yourStatus)
                }
                .padding(20)
            }
            .background(Brand.canvas)
            .navigationTitle("About this number")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .accessibilityIdentifier("explainSheet")
        }
        .presentationDetents([.medium, .large])
    }

    private func block(_ title: String, _ symbol: String, _ text: String) -> some View {
        BFCard {
            Label(title, systemImage: symbol).font(BFFont.headline).foregroundStyle(Brand.deepTeal)
            Text(text).font(BFFont.body).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Explainable: ViewModifier {
    let number: ExplainedNumber
    @State private var showing = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { showing = true }
            .accessibilityHint("Explains this number")
            .sheet(isPresented: $showing) { ExplainSheet(number: number) }
    }
}

extension View {
    /// Makes a figure tappable; the sheet explains it in plain words.
    func explainable(_ number: ExplainedNumber) -> some View { modifier(Explainable(number: number)) }
}
