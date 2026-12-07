import Foundation
import AppIntents
import BudgetFlowCore

/// Hands the dashboard to other widget apps (Pyto, Pythonista, SuperWidget, Scriptable…):
/// a JSON file in a folder the user picks, and Shortcuts actions.
enum Integrations {
    static let fileName = "budgetflow.json"
    private static let bookmarkKey = "integrations.folderBookmark"

    /// Copy inside BudgetFlow's own container, read by the Shortcuts actions.
    static var localURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("widget-payload.json")
    }

    // MARK: Export folder

    static var folderURL: URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale { setFolder(url) }
        return url
    }

    static func setFolder(_ url: URL?) {
        guard let url else { UserDefaults.standard.removeObject(forKey: bookmarkKey); return }
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        }
    }

    /// Writes the internal copy and, if a folder is chosen, budgetflow.json there.
    static func publish(_ payload: WidgetPayload) {
        if let data = try? JSONEncoder().encode(payload) {
            try? FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: localURL, options: .atomic)
        }
        guard let folder = folderURL, let data = try? flatJSON(payload) else { return }
        write(data, named: fileName, in: folder)
    }

    @discardableResult
    static func write(_ data: Data, named name: String, in folder: URL) -> Bool {
        let ok = folder.startAccessingSecurityScopedResource()
        defer { if ok { folder.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var success = false
        NSFileCoordinator().coordinate(writingItemAt: folder.appendingPathComponent(name), options: .forReplacing, error: &error) { url in
            success = (try? data.write(to: url, options: .atomic)) != nil
        }
        return success
    }

    static func loadLocal() -> WidgetPayload? {
        guard let data = try? Data(contentsOf: localURL) else { return nil }
        return try? JSONDecoder().decode(WidgetPayload.self, from: data)
    }

    // MARK: Simple JSON for scripts

    /// Flat, pre-formatted shape so a widget script only has to print fields.
    static func flatJSON(_ p: WidgetPayload) throws -> Data {
        let iso = ISO8601DateFormatter()
        let elements: [[String: Any]] = p.elements.map { s in
            var d: [String: Any] = [
                "id": s.element.id,
                "title": s.element.title,
                "text": ElementFormat.value(s.result.value, unit: s.result.unit, code: p.currency),
                "short": ElementFormat.value(s.result.value, unit: s.result.unit, code: p.currency, compact: true),
                "caption": s.result.caption,
                "unit": s.result.unit.rawValue,
                "style": s.element.style.rawValue,
                "color": s.element.colorHex ?? "#19C3B1",
                "points": s.result.points.map { ["label": $0.label, "value": $0.value,
                                                 "text": ElementFormat.value($0.value, unit: s.result.unit, code: p.currency, compact: true)] },
            ]
            if let v = s.result.value, v.isFinite { d["value"] = v }
            if let c = s.result.change, c.isFinite { d["change"] = c; d["changeText"] = ElementFormat.change(c) ?? "" }
            if let t = s.element.target { d["target"] = t }
            return d
        }
        let root: [String: Any] = ["app": "BudgetFlow", "version": 1, "currency": p.currency,
                                   "updated": iso.string(from: p.updated), "elements": elements]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: Ready-made scripts

    /// Writes the widget scripts next to budgetflow.json.
    static func installScripts(in folder: URL) -> [String] {
        var written: [String] = []
        for (name, body) in [("budgetflow_pyto_widget.py", pytoScript), ("budgetflow_pythonista_widget.py", pythonistaScript)] {
            if write(Data(body.utf8), named: name, in: folder) { written.append(name) }
        }
        return written
    }

    static let pytoScript = #"""
    # BudgetFlow → Pyto home-screen widget.
    # Put this file in the same folder as budgetflow.json (BudgetFlow writes it there),
    # then add a Pyto "Run Script" widget and choose this script.
    # Change SHOW to the titles you want (empty = first four elements).
    import json, os
    from datetime import timedelta
    import widgets as wd

    SHOW = []

    here = os.path.dirname(os.path.abspath(__file__))
    with open(os.path.join(here, "budgetflow.json")) as f:
        data = json.load(f)

    items = [e for e in data["elements"] if not SHOW or e["title"] in SHOW] or data["elements"]

    def hex_color(h):
        h = h.lstrip("#")
        return wd.Color.rgb(int(h[0:2], 16) / 255, int(h[2:4], 16) / 255, int(h[4:6], 16) / 255)

    GRAY = wd.Color.rgb(142 / 255, 142 / 255, 147 / 255)
    BG = wd.Color.rgb(11 / 255, 27 / 255, 58 / 255)

    widget = wd.Widget()

    def fill(layout, count):
        for e in items[:count]:
            layout.add_row([wd.Text(text=e["title"], font=wd.Font("HelveticaNeue", 11), color=GRAY)])
            layout.add_row([wd.Text(text=e["short"], font=wd.Font("HelveticaNeue-Bold", 18), color=hex_color(e["color"]))])
        layout.add_row([wd.Text(text="Updated " + data["updated"][11:16] + " UTC", font=wd.Font("HelveticaNeue", 9), color=GRAY)])
        layout.set_background_color(BG)

    fill(widget.small_layout, 2)
    fill(widget.medium_layout, 3)
    fill(widget.large_layout, 6)
    wd.schedule_next_reload(timedelta(minutes=30))
    wd.show_widget(widget)
    """#

    static let pythonistaScript = #"""
    # BudgetFlow → Pythonista widget.
    # Put this file in the same folder as budgetflow.json, then in Pythonista:
    # Settings › Widget › choose this script, and add the Pythonista widget.
    # Run it in the app too: it shows the same view full screen.
    import json, os
    import ui, appex

    SHOW = []  # titles to show; empty = first four

    here = os.path.dirname(os.path.abspath(__file__))
    with open(os.path.join(here, "budgetflow.json")) as f:
        data = json.load(f)
    items = [e for e in data["elements"] if not SHOW or e["title"] in SHOW] or data["elements"]
    items = items[:4]

    v = ui.View(frame=(0, 0, 320, 44 * len(items) + 24))
    for i, e in enumerate(items):
        t = ui.Label(frame=(12, 6 + i * 44, 180, 18), text=e["title"], font=("<system>", 12), text_color="#8e8e93")
        val = ui.Label(frame=(12, 22 + i * 44, 296, 22), text=e["short"] + ("  " + e.get("changeText", "") if e.get("changeText") else ""),
                       font=("<system-bold>", 18), text_color=e["color"])
        v.add_subview(t)
        v.add_subview(val)
    stamp = ui.Label(frame=(12, 44 * len(items) + 4, 296, 16), text="Updated " + data["updated"][11:16] + " UTC", font=("<system>", 10), text_color="#8e8e93")
    v.add_subview(stamp)

    if appex.is_widget():
        appex.set_widget_view(v)
    else:
        v.present("sheet")
    """#
}

// MARK: - Shortcuts actions (SuperWidget and any Shortcuts-based widget)

struct BudgetElementEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "BudgetFlow element"
    static var defaultQuery = BudgetElementQuery()
    var id: String
    var title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct BudgetElementQuery: EntityQuery {
    private func all() -> [BudgetElementEntity] {
        (Integrations.loadLocal()?.elements.map(\.element) ?? ElementEngine.builtIns).map { BudgetElementEntity(id: $0.id, title: $0.title) }
    }
    func entities(for identifiers: [String]) async throws -> [BudgetElementEntity] { all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [BudgetElementEntity] { all() }
}

struct GetElementValueIntent: AppIntent {
    static var title: LocalizedStringResource = "Get BudgetFlow Value"
    static var description = IntentDescription("Returns an element's value as text, e.g. \"₱467,307\". Use it in SuperWidget or any Shortcuts widget.")
    static var openAppWhenRun = false

    @Parameter(title: "Element") var element: BudgetElementEntity
    @Parameter(title: "Short format", default: false) var short: Bool

    static var parameterSummary: some ParameterSummary { Summary("Get \(\.$element) from BudgetFlow") { \.$short } }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let p = Integrations.loadLocal(), let s = p.elements.first(where: { $0.element.id == element.id }) else {
            return .result(value: "Open BudgetFlow once")
        }
        return .result(value: ElementFormat.value(s.result.value, unit: s.result.unit, code: p.currency, compact: short))
    }
}

struct GetElementNumberIntent: AppIntent {
    static var title: LocalizedStringResource = "Get BudgetFlow Number"
    static var description = IntentDescription("Returns an element's raw number (no currency symbol).")
    static var openAppWhenRun = false

    @Parameter(title: "Element") var element: BudgetElementEntity

    func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        let v = Integrations.loadLocal()?.elements.first { $0.element.id == element.id }?.result.value ?? 0
        return .result(value: v.isFinite ? v : 0)
    }
}

struct GetDashboardJSONIntent: AppIntent {
    static var title: LocalizedStringResource = "Get BudgetFlow Dashboard"
    static var description = IntentDescription("Returns every element as JSON (title, formatted value, change, chart points).")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let p = Integrations.loadLocal(), let data = try? Integrations.flatJSON(p) else { return .result(value: "{}") }
        return .result(value: String(decoding: data, as: UTF8.self))
    }
}

struct BudgetFlowShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetDashboardJSONIntent(), phrases: ["Get \(.applicationName) dashboard"],
                    shortTitle: "Dashboard JSON", systemImageName: "square.grid.2x2")
    }
}
