import WidgetKit
import SwiftUI
import AppIntents
import BudgetFlowCore

// MARK: - Choosing an element

struct ElementEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Dashboard element"
    static var defaultQuery = ElementQuery()
    var id: String
    var title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct ElementQuery: EntityQuery {
    private func all() -> [ElementEntity] {
        let elements = WidgetStore.load()?.elements.map(\.element) ?? ElementEngine.builtIns
        return elements.map { ElementEntity(id: $0.id, title: $0.title) }
    }
    func entities(for identifiers: [String]) async throws -> [ElementEntity] { all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [ElementEntity] { all() }
    func defaultResult() async -> ElementEntity? { all().first }
}

struct SelectElementIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Dashboard element"
    static var description = IntentDescription("Pick any ready-made or custom element from BudgetFlow.")
    @Parameter(title: "Element") var element: ElementEntity?
    init() {}
}

// MARK: - Timeline

struct ElementEntry: TimelineEntry {
    let date: Date
    let snapshot: ElementSnapshot?
    let currency: String
    let updated: Date?
}

struct ElementProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ElementEntry {
        let e = ElementEngine.builtIns[0]
        return ElementEntry(date: Date(), snapshot: ElementSnapshot(element: e, result: ElementResult(value: 123_456, unit: .money, caption: "Liquid")),
                            currency: "PHP", updated: nil)
    }

    func snapshot(for configuration: SelectElementIntent, in context: Context) async -> ElementEntry { entry(configuration) }

    func timeline(for configuration: SelectElementIntent, in context: Context) async -> Timeline<ElementEntry> {
        // The app pushes new data on every change; refresh hourly as a fallback.
        Timeline(entries: [entry(configuration)], policy: .after(Date().addingTimeInterval(3600)))
    }

    private func entry(_ c: SelectElementIntent) -> ElementEntry {
        WidgetStore.markWidgetRan()
        guard let payload = WidgetStore.load() else { return ElementEntry(date: Date(), snapshot: nil, currency: "PHP", updated: nil) }
        let id = c.element?.id ?? "builtin-networth"
        let snap = payload.elements.first { $0.element.id == id } ?? payload.elements.first
        return ElementEntry(date: Date(), snapshot: snap, currency: payload.currency, updated: payload.updated)
    }
}

// MARK: - View

struct ElementWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ElementEntry

    var body: some View {
        Group {
            if let s = entry.snapshot {
                VStack(alignment: .leading, spacing: 4) {
                    if family == .systemMedium || family == .systemLarge { ElementBrandRow() }
                    ElementView(element: s.element, result: s.result, currency: entry.currency,
                                compact: family == .systemSmall, maxPoints: family == .systemLarge ? 10 : (family == .systemMedium ? 4 : 3))
                    if family != .systemSmall, let u = entry.updated {
                        Text("Updated \(u, style: .relative) ago").font(BFFont.caption2).foregroundStyle(.tertiary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("BudgetFlow").font(BFFont.headline)
                    Text(WidgetStore.isAvailable ? "Open BudgetFlow once to load your dashboard." : "Can't reach BudgetFlow's data with this signature.")
                        .font(BFFont.caption).foregroundStyle(.secondary)
                }
            }
        }
        .containerBackground(for: .widget) { Color(.secondarySystemGroupedBackground) }
        .widgetURL(URL(string: "budgetflow://home"))
    }
}

struct BudgetFlowElementWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetStore.kind, intent: SelectElementIntent.self, provider: ElementProvider()) { entry in
            ElementWidgetView(entry: entry)
        }
        .configurationDisplayName("Dashboard element")
        .description("Any BudgetFlow element — net worth, budgets, charts or one you built. Long-press › Edit Widget to choose.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
    }
}

@main
struct BudgetFlowWidgets: WidgetBundle {
    var body: some Widget {
        BudgetFlowDashboardWidget()
        BudgetFlowElementWidget()
    }
}
