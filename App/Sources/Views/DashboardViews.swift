import SwiftUI
import UIKit
import BudgetFlowCore

// MARK: - Home grid

/// The user's chosen elements on Home: small ones two per row, charts and lists full width.
struct HomeDashboard: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var customizing = false
    @State private var editing: DashboardElement?

    var body: some View {
        let items = store.dashboardLayout
        let extras = store.metricExtras()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(title: "Dashboard")
                Spacer()
                Button { customizing = true } label: { Label("Customize", systemImage: "slider.horizontal.3").font(BFFont.subheadline) }
                    .accessibilityIdentifier("customizeDashboard")
            }
            if items.isEmpty {
                BFCard {
                    Text("Nothing on your dashboard. Tap Customize to add elements or build your own.")
                        .font(BFFont.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(rows(items), id: \.first!.id) { row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(row) { e in
                        BFCard(padding: 12) {
                            ElementView(element: e, result: ElementEngine.evaluate(e, snapshot: store.snapshot, report: store.report, extras: extras),
                                        currency: store.currency, compact: row.count > 1)
                                .frame(height: height(e, compact: row.count > 1))
                        }
                        .contextMenu {
                            Button("Edit", systemImage: "pencil") { editing = e }
                            Button("Remove from Home", systemImage: "minus.circle", role: .destructive) {
                                store.setLayout(items.map(\.id).filter { $0 != e.id })
                            }
                        }
                        .onTapGesture { editing = e }
                    }
                }
            }
        }
        .sheet(isPresented: $customizing) { CustomizeDashboardView() }
        .sheet(item: $editing) { e in NavigationStack { ElementEditor(original: e) } }
    }

    private func isSmall(_ e: DashboardElement) -> Bool { e.style == .number || e.style == .ring }

    private func rows(_ items: [DashboardElement]) -> [[DashboardElement]] {
        var out: [[DashboardElement]] = []
        var pending: DashboardElement?
        for e in items {
            if isSmall(e) {
                if let p = pending { out.append([p, e]); pending = nil } else { pending = e }
            } else {
                out.append([e])
            }
        }
        if let p = pending { out.append([p]) }
        return out
    }

    private func height(_ e: DashboardElement, compact: Bool) -> CGFloat {
        switch e.style {
        case .number: return compact ? 86 : 70
        case .ring: return compact ? 100 : 90
        case .bars, .list: return 40 + CGFloat(min(e.limit + 1, 8)) * 24
        case .line: return 150
        }
    }
}


/// Everything that sends dashboard data outside the app: widget, Wi-Fi API, server feed, SuperWidget, Pyto, Pythonista.
struct WidgetsAutomationView: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        List {
            Section {
                LabeledContent("Data link", value: WidgetStore.route)
                LabeledContent("Widget last ran", value: WidgetStore.lastWidgetRun.map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                Button("Send data to widgets now") { store.publishWidgets() }
            } header: {
                Text("Home-screen widget")
            } footer: {
                Text(WidgetStore.lastWidgetRun == nil ? "Add a widget: long-press the Home Screen › + › BudgetFlow. If BudgetFlow isn't in the list, iOS rejected the widget for this signing profile." : "The widget is running and reads your dashboard.")
            }
            WiFiAPISection()
            RemoteWidgetSection()
            SuperWidgetSection()
            OtherWidgetAppsSection()
            if !WidgetStore.isAvailable {
                Section {
                    Text("Home-screen widgets need an App Group. Sign with a profile that includes one (Feather keeps the profile's groups) so the widget can read your dashboard.")
                        .font(BFFont.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Widgets & automations")
    }
}

// MARK: - Customize

struct CustomizeDashboardView: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var editing: DashboardElement?

    var body: some View {
        let onHome = store.dashboardLayout
        let ids = Set(onHome.map(\.id))
        NavigationStack {
            List {
                Section {
                    ForEach(onHome) { e in
                        row(e).onTapGesture { editing = e }
                    }
                    .onMove { from, to in
                        var list = onHome.map(\.id); list.move(fromOffsets: from, toOffset: to); store.setLayout(list)
                    }
                    .onDelete { idx in
                        var list = onHome.map(\.id); list.remove(atOffsets: idx); store.setLayout(list)
                    }
                } header: {
                    Text("On Home")
                } footer: {
                    Text("Drag to reorder, swipe to remove. Every element is also available as a home-screen widget.")
                }

                Section("Your elements") {
                    Button { creating = true } label: { Label("Create element", systemImage: "plus.square.on.square") }
                        .accessibilityIdentifier("createElement")
                    ForEach(store.snapshot.settings.dashboardElements ?? []) { e in
                        HStack {
                            row(e).onTapGesture { editing = e }
                            if !ids.contains(e.id) { addButton(e, onHome) }
                        }
                    }
                }

                Section("Ready-made") {
                    ForEach(ElementEngine.builtIns.filter { !ids.contains($0.id) }) { e in
                        HStack { row(e); addButton(e, onHome) }
                    }
                }

                Section {
                    NavigationLink { ProGate(feature: .widgets) { WidgetsAutomationView() } } label: {
                        Label("Widgets & automations", systemImage: "square.grid.2x2")
                    }
                } footer: {
                    Text("Home-screen widget, Shortcuts, Pyto, Pythonista, SuperWidget and the local API.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") { store.setLayout(ElementEngine.defaultLayout) }
                }
            }
            .sheet(isPresented: $creating) { NavigationStack { ElementEditor(original: nil) } }
            .sheet(item: $editing) { e in NavigationStack { ElementEditor(original: e) } }
        }
    }

    private func row(_ e: DashboardElement) -> some View {
        HStack(spacing: 10) {
            Image(systemName: elementIcon(e.style)).foregroundStyle(e.tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title)
                Text(elementSubtitle(e)).font(BFFont.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func addButton(_ e: DashboardElement, _ onHome: [DashboardElement]) -> some View {
        Button { store.setLayout(onHome.map(\.id) + [e.id]) } label: {
            Image(systemName: "plus.circle.fill").foregroundStyle(.green).font(BFFont.title3)
        }
        .buttonStyle(.borderless)
    }
}

func elementIcon(_ s: DashboardElement.Style) -> String {
    switch s {
    case .number: return "number"
    case .bars: return "chart.bar.fill"
    case .line: return "chart.xyaxis.line"
    case .ring: return "circle.dashed.inset.filled"
    case .list: return "list.number"
    }
}

func elementSubtitle(_ e: DashboardElement) -> String {
    switch e.source {
    case .metric(let m): return m.title
    case .query(let q):
        var s = "\(q.measure.title) · \(q.period.title)"
        if q.groupBy != .none { s += " · by \(q.groupBy.title.lowercased())" }
        return s
    }
}

// MARK: - Editor

/// Visual builder: pick data, filters and look; the preview at the top updates live.
struct ElementEditor: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.dismiss) private var dismiss
    let original: DashboardElement?
    @State private var e: DashboardElement
    @State private var addToHome = true
    @State private var confirmDelete = false

    static let palette = ["#19C3B1", "#7A7AFF", "#1FAA6E", "#E85A4F", "#F0A028", "#0A5C7A", "#E056A0", "#8E8E93"]

    init(original: DashboardElement?) {
        self.original = original
        var start = original ?? DashboardElement(title: "New element", source: .query(Query()), style: .number)
        if start.isBuiltIn {
            // Built-ins are templates: editing makes your own copy.
            start.id = UUID().uuidString
            start.title += " (copy)"
        }
        _e = State(initialValue: start)
    }

    private var isQuery: Bool { if case .query = e.source { return true } else { return false } }
    private var query: Binding<Query> {
        Binding(get: { if case .query(let q) = e.source { return q } else { return Query() } },
                set: { e.source = .query($0) })
    }
    private var metric: Binding<Metric> {
        Binding(get: { if case .metric(let m) = e.source { return m } else { return .netWorth } },
                set: { e.source = .metric($0) })
    }

    var body: some View {
        Form {
            Section {
                ElementView(element: e, result: store.evaluate(e), currency: store.currency)
                    .frame(height: previewHeight)
                    .padding(.vertical, 4)
            } header: {
                Text("Preview")
            }

            Section("Element") {
                TextField("Title", text: $e.title)
                Picker("Data", selection: Binding(get: { isQuery }, set: { q in
                    e.source = q ? .query(Query()) : .metric(.netWorth)
                })) {
                    Text("Records").tag(true)
                    Text("Ready-made value").tag(false)
                }
                .pickerStyle(.segmented)
            }

            if isQuery {
                Section("Calculate") {
                    Picker("Measure", selection: query.measure) { ForEach(Query.Measure.allCases) { Text($0.title).tag($0) } }
                    Picker("Period", selection: query.period) { ForEach(Query.Period.allCases) { Text($0.title).tag($0) } }
                    Picker("Split by", selection: query.groupBy) { ForEach(Query.Grouping.allCases) { Text($0.title).tag($0) } }
                }
                Section {
                    NavigationLink {
                        MultiPick(title: "Categories", options: categoryOptions, selection: query.categories)
                    } label: { LabeledContent("Categories", value: summary(query.wrappedValue.categories)) }
                    NavigationLink {
                        MultiPick(title: "Accounts", options: store.snapshot.accounts.filter { !$0.isArchived }.map { ($0.id, $0.name) },
                                  selection: query.accounts)
                    } label: {
                        let names = Dictionary(store.snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                        LabeledContent("Accounts", value: summary(query.wrappedValue.accounts.compactMap { names[$0] }))
                    }
                    NavigationLink {
                        MultiPick(title: "Labels", options: store.allLabels.map { ($0, $0) }, selection: query.labels)
                    } label: { LabeledContent("Labels", value: summary(query.wrappedValue.labels)) }
                    TextField("Payee contains", text: query.payeeContains)
                    TextField("Note contains", text: query.noteContains)
                    HStack {
                        TextField("Min amount", value: query.minAmount, format: .number).keyboardType(.decimalPad)
                        Divider()
                        TextField("Max amount", value: query.maxAmount, format: .number).keyboardType(.decimalPad)
                    }
                } header: {
                    Text("Filters")
                } footer: {
                    Text("Leave a filter empty to include everything. Transfers between your accounts are never counted.")
                }
            } else {
                Section("Value") {
                    Picker("Value", selection: metric) { ForEach(Metric.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.navigationLink)
                }
            }

            Section("Look") {
                Picker("Show as", selection: $e.style) {
                    ForEach(DashboardElement.Style.allCases) { Label($0.title, systemImage: elementIcon($0)).tag($0) }
                }
                HStack {
                    ForEach(Self.palette, id: \.self) { hex in
                        Circle().fill(DashboardElement.color(hex: hex)).frame(width: 26, height: 26)
                            .overlay(Circle().stroke(Color.primary, lineWidth: (e.colorHex ?? Self.palette[0]) == hex ? 2 : 0).padding(-3))
                            .onTapGesture { e.colorHex = hex }
                    }
                }
                .padding(.vertical, 2)
                TextField(e.style == .ring ? "Target (100%)" : "Target (optional)", value: $e.target, format: .number)
                    .keyboardType(.decimalPad)
                Toggle("Compare with previous period", isOn: $e.comparePrevious)
                if e.style == .bars || e.style == .list || e.style == .line {
                    Stepper("Show \(e.limit) \(isTime ? "points" : "items")", value: $e.limit, in: 3...(isTime ? 60 : 12))
                }
            }

            if original == nil || original?.isBuiltIn == true {
                Section { Toggle("Add to Home", isOn: $addToHome) }
            }

            if let o = original, !o.isBuiltIn {
                Section {
                    Button("Delete element", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(original == nil ? "New element" : (original!.isBuiltIn ? "Customize copy" : "Edit element"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    store.saveElement(e, addToHome: addToHome && (original == nil || original!.isBuiltIn))
                    dismiss()
                }
                .disabled(e.title.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("saveElement")
            }
        }
        .confirmationDialog("Delete \(e.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { store.deleteElement(e.id); dismiss() }
        } message: {
            Text("It's removed from Home and from any widgets showing it.")
        }
    }

    private var isTime: Bool { if case .query(let q) = e.source { return q.groupBy.isTime } else { return false } }

    private var previewHeight: CGFloat {
        switch e.style {
        case .number: return 80
        case .ring: return 90
        case .line: return 150
        case .bars, .list: return 40 + CGFloat(min(e.limit + 1, 8)) * 24
        }
    }

    private var categoryOptions: [(String, String)] {
        let names = Set(store.snapshot.transactions.filter { $0.flowClass == .expense || $0.flowClass == .income }.map(\.parentCategory))
        return names.sorted().map { ($0, $0) }
    }

    private func summary(_ items: [String]) -> String {
        switch items.count {
        case 0: return "All"
        case 1: return items[0]
        default: return "\(items.count) selected"
        }
    }
}

private struct MultiPick: View {
    let title: String
    let options: [(String, String)]
    @Binding var selection: [String]
    @State private var search = ""

    var body: some View {
        List {
            if !selection.isEmpty {
                Button("Clear (include all)") { selection = [] }
            }
            ForEach(options.filter { search.isEmpty || $0.1.localizedCaseInsensitiveContains(search) }, id: \.0) { id, name in
                Button {
                    if let i = selection.firstIndex(of: id) { selection.remove(at: i) } else { selection.append(id) }
                } label: {
                    HStack {
                        Text(name).foregroundStyle(.primary)
                        Spacer()
                        if selection.contains(id) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle(title)
    }
}

/// Pyto / Pythonista read budgetflow.json from a folder; SuperWidget uses the Shortcuts actions.
struct OtherWidgetAppsSection: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.openURL) private var openURL
    @State private var picking = false
    @State private var folder = Integrations.folderURL
    @State private var message: String?

    @ViewBuilder
    private func oneTap(_ app: String, install: URL?, refresh: URL?, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Install in \(app)") {
                    store.publishWidgets()
                    if let install { openURL(install) { ok in if !ok { message = "\(app) isn't installed or didn't accept the link." } } }
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Button("Update data") {
                    store.publishWidgets()
                    if let refresh { openURL(refresh) }
                }
                .buttonStyle(.bordered)
            }
            Text(hint).font(BFFont.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    var body: some View {
        Section {
            oneTap("Pythonista", install: Integrations.pythonistaInstallURL(Integrations.loadLocal()), refresh: Integrations.pythonistaRefreshURL,
                   hint: "Opens Pythonista with the installer — tap ▶︎ Run once. Then Settings › Widget › budgetflow_pythonista_widget.py.")
            oneTap("Pyto", install: Integrations.pytoInstallURL(Integrations.loadLocal()), refresh: Integrations.pytoRefreshURL,
                   hint: "Installs the script in Pyto. Then add a Pyto \"Run Script\" widget and pick budgetflow_pyto_widget.py.")
        } header: {
            Text("One-tap install")
        } footer: {
            Text("Widgets also refresh themselves from BudgetFlow's built-in API whenever BudgetFlow is open or was just used. \"Update data\" pushes the latest values right away.")
        }
        Section {
            Button(folder == nil ? "Choose Pyto or Pythonista folder" : "Change folder") { picking = true }
            if let folder {
                LabeledContent("Writing to", value: folder.lastPathComponent)
                Button("Install widget scripts in this folder") {
                    store.publishWidgets()
                    let names = Integrations.installScripts(in: folder)
                    message = names.isEmpty ? "Couldn't write to that folder." : "Saved " + names.joined(separator: ", ")
                }
                Button("Stop exporting", role: .destructive) { Integrations.setFolder(nil); self.folder = nil }
            }
            if let message { Text(message).font(BFFont.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Automatic updates via Files (optional)")
        } footer: {
            Text("""
            Pyto / Pythonista: pick the app's folder in Files (iCloud Drive › Pyto or Pythonista 3). BudgetFlow keeps budgetflow.json there up to date and can add a ready-made widget script. In Pyto add a "Run Script" widget; in Pythonista pick the script under Settings › Widget.
            Shortcuts: every element is already a shortcut (e.g. "Net worth from BudgetFlow") in the Shortcuts app — pick it as the data source in SuperWidget or any widget app.
            Built-in API: http://127.0.0.1:8765/value/<element title> (also /dashboard, /elements) while BudgetFlow is open or just left. budgetflow_api.py does the same from Pyto or a computer.
            Values refresh whenever BudgetFlow opens or syncs.
            """)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                Integrations.setFolder(url)
                folder = Integrations.folderURL
                store.publishWidgets()
                message = "budgetflow.json saved."
            }
        }
    }
}

/// SuperWidget reads BudgetFlow through the per-element shortcuts; nothing to export.
struct SuperWidgetSection: View {
    @EnvironmentObject private var store: FinanceStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Button {
                store.publishWidgets()
                openURL(URL(string: "superwidget://")!) { opened in
                    if !opened { openURL(URL(string: "https://apps.apple.com/app/id6444294132")!) }
                }
            } label: { Label("Open SuperWidget", systemImage: "square.grid.2x2.fill") }
            VStack(alignment: .leading, spacing: 6) {
                step(1, "In SuperWidget create a widget and choose Shortcuts as the data source.")
                step(2, "Pick \"<element> from BudgetFlow\" for a single value, or \"<element> details from BudgetFlow\" to map title, value, change and color.")
                step(3, "Long-press the Home Screen › + › SuperWidget and choose your widget.")
            }
            .font(BFFont.footnote)
            .padding(.vertical, 2)
        } header: {
            Text("SuperWidget")
        } footer: {
            Text("Elements available now: \((store.snapshot.settings.dashboardElements ?? []).count + ElementEngine.builtIns.count). Values refresh whenever BudgetFlow opens or syncs.")
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(BFFont.caption.bold()).frame(width: 18, height: 18).background(Circle().fill(ElementPalette.teal.opacity(0.2)))
            Text(text).foregroundStyle(.secondary)
        }
    }
}

/// Public, read-only URL on the companion server — works while BudgetFlow is closed and from any device.
struct RemoteWidgetSection: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var copied = false

    var body: some View {
        Section {
            Toggle("Publish to my BudgetFlow server", isOn: Binding(get: { store.remoteWidgetEnabled }, set: { store.remoteWidgetEnabled = $0 }))
                .disabled(store.serverURL.isEmpty)
            if store.remoteWidgetEnabled, let url = store.remoteWidgetURL {
                Text(url + "/value/Net%20worth").font(BFFont.caption.monospaced()).textSelection(.enabled)
                Button(copied ? "Copied" : "Copy URL") {
                    UIPasteboard.general.string = url + "/value/Net%20worth"
                    copied = true
                }
                Button("New URL (old one stops working)") { Task { await store.rotateRemoteWidgetKey() } }
            }
            if let e = store.remoteWidgetError { Text(e).font(BFFont.caption).foregroundStyle(.red) }
        } header: {
            Text("Endpoint outside the app")
        } footer: {
            Text(store.serverURL.isEmpty
                 ? "Needs your BudgetFlow companion server (More › Connections). The server is always on, so widget apps can read your numbers while BudgetFlow is closed."
                 : "Endpoints: /dashboard, /elements, /value/<element title>. Anyone with this URL can read these numbers (not change anything) — share it only with your widget apps. Updated every time BudgetFlow refreshes.")
        }
    }
}

/// Shares the built-in API on the Wi-Fi address so other devices on the same network can read it.
struct WiFiAPISection: View {
    @State private var on = LocalAPIServer.lanEnabled
    @State private var base = LocalAPIServer.lanBaseURL
    @State private var copied: String?

    var body: some View {
        Section {
            Toggle("Share on Wi-Fi", isOn: Binding(get: { on }, set: { v in
                LocalAPIServer.lanEnabled = v; on = v; base = LocalAPIServer.lanBaseURL
            }))
            if on {
                if let name = LocalAPIServer.lanNameURL {
                    urlRow("Stable name", name + "/value/Net%20worth/text")
                }
                if let base {
                    urlRow("IP address", base + "/value/Net%20worth/text")
                    Button("New key (old URL stops working)") {
                        LocalAPIServer.rotateKey(); self.base = LocalAPIServer.lanBaseURL; copied = nil
                    }
                } else {
                    Text("Not connected to Wi-Fi.").font(BFFont.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Wi-Fi endpoint")
        } footer: {
            Text("""
            The .local name keeps working when the IP changes (Macs, iPhones and most apps resolve it). Other devices on the same Wi-Fi can read your numbers here (plain HTTP, read-only, key in the URL). Answers while BudgetFlow is open or just left.
            Add a key to skip parsing: /value/<title>/text → "₱467,307", /value/<title>/value → 467307, /value/<title>/change, /elements/<title>/points/0/value, /dashboard/updated.
            """)
        }
        .onAppear { base = LocalAPIServer.lanBaseURL }
    }

    private func urlRow(_ label: String, _ url: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(BFFont.caption.weight(.semibold))
            Text(url).font(BFFont.caption.monospaced()).textSelection(.enabled)
            Button(copied == url ? "Copied" : "Copy") { UIPasteboard.general.string = url; copied = url }
                .font(BFFont.caption).buttonStyle(.bordered)
        }
    }
}
