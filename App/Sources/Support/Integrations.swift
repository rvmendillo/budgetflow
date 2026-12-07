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
        let old = loadLocal()?.elements.map { $0.element.id + $0.element.title }
        if let data = try? JSONEncoder().encode(payload) {
            try? FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: localURL, options: .atomic)
        }
        // New or renamed elements → refresh the per-element shortcuts.
        if old != payload.elements.map({ $0.element.id + $0.element.title }) {
            BudgetFlowShortcuts.updateAppShortcutParameters()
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

    // MARK: One-tap install (URL schemes)

    /// Python that writes the widget script and the current data into the app's Documents folder.
    static func installerCode(script name: String, body: String, payload: WidgetPayload?) -> String {
        let script = Data(body.utf8).base64EncodedString()
        let json = payload.flatMap { try? flatJSON($0) }?.base64EncodedString() ?? ""
        return """
        import base64, os
        d = os.path.expanduser("~/Documents")
        open(os.path.join(d, "\(name)"), "wb").write(base64.b64decode("\(script)"))
        j = "\(json)"
        if j:
            open(os.path.join(d, "budgetflow.json"), "wb").write(base64.b64decode(j))
        print("BudgetFlow widget installed: \(name). Add the widget from the Home Screen.")
        """
    }

    private static func encode(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// Pythonista shows the code and you tap Run (it never runs URL code automatically).
    static func pythonistaInstallURL(_ payload: WidgetPayload?) -> URL? {
        URL(string: "pythonista3://?exec=" + encode(installerCode(script: "budgetflow_pythonista_widget.py", body: pythonistaScript, payload: payload)))
    }

    /// Runs the installed script, which pulls fresh data from BudgetFlow's API while BudgetFlow is still awake.
    static let pythonistaRefreshURL = URL(string: "pythonista3://budgetflow_pythonista_widget?action=run&args=refresh")!

    static func pytoInstallURL(_ payload: WidgetPayload?) -> URL? {
        URL(string: "pyto://x-callback/?code=" + encode(installerCode(script: "budgetflow_pyto_widget.py", body: pytoScript, payload: payload)))
    }

    static var pytoRefreshURL: URL? {
        let code = """
        import json, os, urllib.request
        raw = urllib.request.urlopen("http://127.0.0.1:8765/dashboard", timeout=3).read()
        json.loads(raw)
        open(os.path.expanduser("~/Documents/budgetflow.json"), "wb").write(raw)
        print("BudgetFlow data updated")
        """
        return URL(string: "pyto://x-callback/?code=" + encode(code))
    }

    // MARK: Ready-made scripts

    /// Writes the widget scripts next to budgetflow.json.
    static func installScripts(in folder: URL) -> [String] {
        var written: [String] = []
        for (name, body) in [("budgetflow_pyto_widget.py", pytoScript), ("budgetflow_pythonista_widget.py", pythonistaScript),
                             ("budgetflow_api.py", apiScript)] {
            if write(Data(body.utf8), named: name, in: folder) { written.append(name) }
        }
        return written
    }

    static let pytoScript = #"""
    # BudgetFlow → Pyto home-screen widget, styled like the app.
    # Keep this file next to budgetflow.json (BudgetFlow writes it), then add a Pyto "Run Script" widget.
    # SHOW: titles to show (empty = first elements). THEME: "dark" or "light", like the app's appearance.
    import json, os
    from datetime import timedelta
    import widgets as wd

    SHOW = []
    THEME = "dark"

    import urllib.request
    here = os.path.dirname(os.path.abspath(__file__))
    PATH = os.path.join(here, "budgetflow.json")

    def refresh():
        # BudgetFlow's built-in API answers while the app is open or just left; otherwise keep the last file.
        try:
            with urllib.request.urlopen("http://127.0.0.1:8765/dashboard", timeout=1.5) as r:
                raw = r.read()
            json.loads(raw)
            with open(PATH, "wb") as out:
                out.write(raw)
        except Exception:
            pass

    refresh()
    with open(PATH) as f:
        data = json.load(f)
    items = [e for e in data["elements"] if not SHOW or e["title"] in SHOW] or data["elements"]

    def rgb(r, g, b):
        return wd.Color.rgb(r / 255, g / 255, b / 255)

    def hex_color(h):
        h = h.lstrip("#")
        return rgb(int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))

    DARK = THEME == "dark"
    CARD = rgb(28, 28, 30) if DARK else rgb(255, 255, 255)        # app cards (secondary grouped background)
    LABEL = rgb(255, 255, 255) if DARK else rgb(0, 0, 0)
    SECONDARY = rgb(152, 152, 159) if DARK else rgb(108, 108, 112)
    TEAL = rgb(25, 195, 177)
    INCOME = rgb(31, 170, 110)
    EXPENSE = rgb(232, 90, 79)
    BAD_WHEN_UP = ("Spent", "Spending", "Card", "Subscriptions")

    def f(size, bold=False):
        return wd.Font("HelveticaNeue-Bold" if bold else "HelveticaNeue", size)

    def change_text(e):
        if e.get("changeText") is None:
            return None
        up = e["change"] >= 0
        bad = up == any(e["title"].startswith(w) for w in BAD_WHEN_UP)
        return wd.Text(text=e["changeText"], font=f(10, True), color=EXPENSE if bad else INCOME)

    def bar_text(e):
        # Tiny bar chart drawn with block characters, like the app's bars/line tiles.
        pts = [p["value"] for p in e.get("points", [])][-12:]
        if not pts or e["style"] not in ("bars", "line"):
            return None
        top = max(abs(v) for v in pts) or 1
        blocks = " ▁▂▃▄▅▆▇█"
        return wd.Text(text="".join(blocks[min(8, int(abs(v) / top * 8))] for v in pts), font=f(12), color=hex_color(e["color"]))

    def element(layout, e, big):
        layout.add_row([wd.Text(text=e["title"].upper(), font=f(10, True), color=SECONDARY)])
        row = [wd.Text(text=e["short"] if not big else e["text"], font=f(22 if big else 17, True), color=hex_color(e["color"]))]
        c = change_text(e)
        if c:
            row.append(c)
        layout.add_row(row)
        if e.get("caption"):
            layout.add_row([wd.Text(text=e["caption"], font=f(10), color=SECONDARY)])
        b = bar_text(e)
        if b:
            layout.add_row([b])

    def header(layout):
        layout.add_row([wd.Text(text="◆ BudgetFlow", font=f(11, True), color=TEAL)])

    def footer(layout):
        layout.add_row([wd.Text(text="Updated " + data["updated"][11:16] + " UTC", font=f(9), color=SECONDARY)])

    widget = wd.Widget()

    small = widget.small_layout
    element(small, items[0], True)
    footer(small)
    small.set_background_color(CARD)

    medium = widget.medium_layout
    header(medium)
    for e in items[:2]:
        element(medium, e, False)
    medium.set_background_color(CARD)

    large = widget.large_layout
    header(large)
    for e in items[:5]:
        element(large, e, False)
    footer(large)
    large.set_background_color(CARD)

    wd.schedule_next_reload(timedelta(minutes=30))
    wd.show_widget(widget)
    """#

    static let apiScript = #"""
    # BudgetFlow local API (FastAPI) — serves budgetflow.json to API-based widget apps (e.g. SuperWidget "API").
    # Run in Pyto, or on a computer that syncs this iCloud Drive folder:
    #   pip install fastapi uvicorn
    #   python budgetflow_api.py            -> http://127.0.0.1:8765  (this device only)
    #   BUDGETFLOW_HOST=0.0.0.0 BUDGETFLOW_TOKEN=<long random string> python budgetflow_api.py   (LAN, token required)
    # Endpoints:
    #   GET /dashboard                 whole file
    #   GET /elements                  list of {id, title, text}
    #   GET /elements/{id_or_title}    one element (title match ignores case)
    #   GET /value/{id_or_title}       {"text": "₱467,307", "value": 467307.0, "change": ...}
    import json, os, secrets
    from fastapi import FastAPI, HTTPException, Header
    import uvicorn

    HERE = os.path.dirname(os.path.abspath(__file__))
    PATH = os.environ.get("BUDGETFLOW_JSON", os.path.join(HERE, "budgetflow.json"))
    HOST = os.environ.get("BUDGETFLOW_HOST", "127.0.0.1")
    PORT = int(os.environ.get("BUDGETFLOW_PORT", "8765"))
    TOKEN = os.environ.get("BUDGETFLOW_TOKEN", "")

    if HOST not in ("127.0.0.1", "localhost") and not TOKEN:
        raise SystemExit("Refusing to listen on the network without BUDGETFLOW_TOKEN (your finances would be readable by anyone on the LAN).")

    app = FastAPI(title="BudgetFlow local API")

    def load(authorization):
        if TOKEN and not secrets.compare_digest(authorization or "", "Bearer " + TOKEN):
            raise HTTPException(401, "Missing or wrong bearer token")
        try:
            with open(PATH) as f:
                return json.load(f)
        except FileNotFoundError:
            raise HTTPException(503, "budgetflow.json not found — open BudgetFlow and choose this folder")

    def find(data, key):
        for e in data["elements"]:
            if e["id"] == key or e["title"].lower() == key.lower():
                return e
        raise HTTPException(404, "No element " + key)

    @app.get("/dashboard")
    def dashboard(authorization: str = Header(None)):
        return load(authorization)

    @app.get("/elements")
    def elements(authorization: str = Header(None)):
        return [{"id": e["id"], "title": e["title"], "text": e["text"]} for e in load(authorization)["elements"]]

    @app.get("/elements/{key}")
    def element(key: str, authorization: str = Header(None)):
        return find(load(authorization), key)

    @app.get("/value/{key}")
    def value(key: str, authorization: str = Header(None)):
        data = load(authorization)
        e = find(data, key)
        return {"title": e["title"], "text": e["text"], "short": e["short"], "value": e.get("value"),
                "change": e.get("change"), "updated": data["updated"]}

    if __name__ == "__main__":
        uvicorn.run(app, host=HOST, port=PORT)
    """#

    static let pythonistaScript = #"""
    # BudgetFlow → Pythonista widget, styled like the app (cards, brand colors, mini charts).
    # Keep this file next to budgetflow.json. Pythonista: Settings › Widget › choose this script.
    # Run it in Pythonista to preview full screen.
    import json, os
    import ui, appex

    SHOW = []        # titles to show; empty = first elements
    THEME = "dark"   # "dark" or "light", like the app's appearance

    import urllib.request
    here = os.path.dirname(os.path.abspath(__file__))
    PATH = os.path.join(here, "budgetflow.json")

    def refresh():
        # BudgetFlow's built-in API answers while the app is open or just left; otherwise keep the last file.
        try:
            with urllib.request.urlopen("http://127.0.0.1:8765/dashboard", timeout=1.5) as r:
                raw = r.read()
            json.loads(raw)
            with open(PATH, "wb") as out:
                out.write(raw)
        except Exception:
            pass

    refresh()
    with open(PATH) as f:
        data = json.load(f)
    items = ([e for e in data["elements"] if not SHOW or e["title"] in SHOW] or data["elements"])[:4]

    DARK = THEME == "dark"
    BG = "#000000" if DARK else "#f2f2f7"          # grouped background
    CARD = "#1c1c1e" if DARK else "#ffffff"        # cards
    LABEL = "#ffffff" if DARK else "#000000"
    SECONDARY = "#98989f" if DARK else "#6c6c70"
    TEAL, NAVY, MINT = "#19c3b1", "#0b1b3a", "#7cf2c9"
    INCOME, EXPENSE = "#1faa6e", "#e85a4f"
    BAD_WHEN_UP = ("Spent", "Spending", "Card", "Subscriptions")


    class Spark(ui.View):
        """Mini bar/line chart in the element's color."""
        def __init__(self, values, color, kind, **kw):
            super().__init__(**kw)
            self.values, self.color, self.kind = values, color, kind
            self.background_color = "clear"

        def draw(self):
            v = self.values
            if not v:
                return
            w, h = self.width, self.height
            top = max(abs(x) for x in v) or 1
            ui.set_color(self.color)
            if self.kind == "line":
                p = ui.Path()
                for i, x in enumerate(v):
                    px = i * w / max(1, len(v) - 1)
                    py = h - abs(x) / top * (h - 2) - 1
                    p.move_to(px, py) if i == 0 else p.line_to(px, py)
                p.line_width = 2
                p.stroke()
            else:
                bw = w / len(v)
                for i, x in enumerate(v):
                    bh = max(2, abs(x) / top * h)
                    ui.Path.rounded_rect(i * bw + 1, h - bh, bw - 2, bh, 2).fill()


    def card(e, frame):
        c = ui.View(frame=frame, background_color=CARD, corner_radius=14)
        x, y, w = 12, 10, frame[2] - 24
        c.add_subview(ui.Label(frame=(x, y, w, 14), text=e["title"].upper(), font=("<system-bold>", 10), text_color=SECONDARY))
        c.add_subview(ui.Label(frame=(x, y + 14, w, 26), text=e["text"], font=("<system-bold>", 20), text_color=e["color"]))
        if e.get("changeText"):
            bad = (e["change"] >= 0) == any(e["title"].startswith(t) for t in BAD_WHEN_UP)
            lab = ui.Label(frame=(x, y + 14, w, 26), text=e["changeText"], font=("<system-bold>", 11),
                           text_color=EXPENSE if bad else INCOME, alignment=ui.ALIGN_RIGHT)
            c.add_subview(lab)
        if e.get("caption"):
            c.add_subview(ui.Label(frame=(x, y + 40, w, 14), text=e["caption"], font=("<system>", 10), text_color=SECONDARY))
        pts = [p["value"] for p in e.get("points", [])][-14:]
        if pts and e["style"] in ("bars", "line"):
            c.add_subview(Spark(pts, e["color"], e["style"], frame=(w - 96 + x, y + 2, 96, 22)))
        return c


    W = 340
    rows = len(items)
    v = ui.View(frame=(0, 0, W, 34 + rows * 72 + 18), background_color=BG)

    mark = ui.View(frame=(12, 10, 16, 16), background_color=NAVY, corner_radius=4)
    mark.add_subview(ui.View(frame=(4, 4, 8, 8), background_color=TEAL, corner_radius=2))
    v.add_subview(mark)
    v.add_subview(ui.Label(frame=(34, 8, 200, 20), text="BudgetFlow", font=("<system-bold>", 13), text_color=LABEL))

    for i, e in enumerate(items):
        v.add_subview(card(e, (8, 34 + i * 72, W - 16, 64)))

    v.add_subview(ui.Label(frame=(12, 34 + rows * 72, W - 24, 14), text="Updated " + data["updated"][11:16] + " UTC",
                           font=("<system>", 9), text_color=SECONDARY))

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

/// One element as JSON, shaped for SuperWidget's payload picker (and any JSON-reading widget app).
struct GetElementDetailsIntent: AppIntent {
    static var title: LocalizedStringResource = "Get BudgetFlow Element Details"
    static var description = IntentDescription("Returns one element as JSON: title, text, short, value, change, changeText, caption, color, points. In SuperWidget pick the fields to show.")
    static var openAppWhenRun = false

    @Parameter(title: "Element") var element: BudgetElementEntity

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let p = Integrations.loadLocal(), let flat = try? Integrations.flatJSON(p),
              let root = (try? JSONSerialization.jsonObject(with: flat)) as? [String: Any],
              var e = (root["elements"] as? [[String: Any]])?.first(where: { ($0["id"] as? String) == element.id }) else {
            return .result(value: #"{"text":"Open BudgetFlow once"}"#)
        }
        e["updated"] = root["updated"]
        e["currency"] = root["currency"]
        let data = (try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys])) ?? Data()
        return .result(value: String(decoding: data, as: UTF8.self))
    }
}

/// Ready-made shortcuts: one per element ("Net worth from BudgetFlow"), with no setup in the Shortcuts app.
struct BudgetFlowShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetElementValueIntent(), phrases: [
            "Get \(\.$element) from \(.applicationName)",
            "\(\.$element) in \(.applicationName)",
            "What's my \(\.$element) in \(.applicationName)",
            "Get a value from \(.applicationName)",
        ], shortTitle: "Element value", systemImageName: "number")
        AppShortcut(intent: GetElementNumberIntent(), phrases: ["Get \(\.$element) number from \(.applicationName)", "Get a number from \(.applicationName)"],
                    shortTitle: "Element number", systemImageName: "123.rectangle")
        AppShortcut(intent: GetElementDetailsIntent(), phrases: ["Get \(\.$element) details from \(.applicationName)",
                                                                 "Get element details from \(.applicationName)"],
                    shortTitle: "Element details (SuperWidget)", systemImageName: "rectangle.3.group")
        AppShortcut(intent: GetDashboardJSONIntent(), phrases: ["Get \(.applicationName) dashboard"],
                    shortTitle: "Dashboard JSON", systemImageName: "square.grid.2x2")
    }
}
