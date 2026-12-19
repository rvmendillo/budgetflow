import SwiftUI
import BudgetFlowCore

/// Create and revoke API keys for the hosted BudgetFlow API.
struct DeveloperAPIView: View {
    @EnvironmentObject private var license: LicenseStore
    @Environment(\.openURL) private var openURL
    @State private var name = "My app"
    @State private var scopes: Set<String> = ["forecast", "analytics", "crypto"]
    @State private var newKey: String?
    @State private var revoking: APIKeyInfo?

    var body: some View {
        ProGate(feature: .developerAPI) {
            List {
                if LicenseKeys.storeURL == nil {
                    Section {
                        Text("This build has no store server configured, so hosted API keys aren't available. Your companion server's admin token works as an owner key (see docs/api.md).")
                            .font(BFFont.footnote)
                    }
                } else {
                    if let a = license.account {
                        Section("Usage · \(a.usage.month)") {
                            LabeledContent("Calls", value: a.usage.quota.map { "\(a.usage.calls) of \($0)" } ?? "\(a.usage.calls)")
                            if let q = a.usage.quota { ProgressView(value: Double(a.usage.calls), total: Double(max(1, q))).tint(Brand.teal) }
                        }
                    }
                    if let k = newKey {
                        Section {
                            Text(k).font(BFFont.footnote.monospaced()).textSelection(.enabled)
                            Button("Copy key") { UIPasteboard.general.string = k }
                        } header: { Text("New key") } footer: { Text("Copy it now. It won't be shown again.") }
                    }
                    Section("Create a key") {
                        TextField("Name", text: $name)
                        ForEach(["forecast", "analytics", "crypto"], id: \.self) { s in
                            Toggle(s.capitalized, isOn: Binding(get: { scopes.contains(s) }, set: { if $0 { scopes.insert(s) } else { scopes.remove(s) } }))
                        }
                        Button("Create key") { Task { newKey = await license.createKey(name: name, scopes: scopes.sorted()) } }
                            .disabled(scopes.isEmpty || name.isEmpty || license.busy)
                    }
                    Section("Keys") {
                        if license.keys.isEmpty { Text("No keys yet.").foregroundStyle(.secondary) }
                        ForEach(license.keys.filter { !$0.revoked }) { k in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(k.name).font(BFFont.subheadline.weight(.semibold))
                                Text("\(k.prefix) · \(k.scopes.joined(separator: ", "))").font(BFFont.caption.monospaced()).foregroundStyle(.secondary)
                                Text(k.last_used.map { "Last used \(Date(timeIntervalSince1970: TimeInterval($0)).formatted(.relative(presentation: .named)))" } ?? "Never used")
                                    .font(BFFont.caption2).foregroundStyle(.secondary)
                            }
                            .swipeActions { Button("Revoke", role: .destructive) { revoking = k } }
                        }
                    }
                    Section {
                        if let base = LicenseKeys.storeURL {
                            LabeledContent("Base URL", value: base.absoluteString).font(BFFont.footnote)
                            Button("Open API docs") { openURL(base.appendingPathComponent("docs")) }
                        }
                    }
                    if let m = license.message { Section { Text(m).font(BFFont.footnote) } }
                }
            }
            .refreshable { license.loadAccount() }
            .onAppear { if LicenseKeys.storeURL != nil { license.loadAccount() } }
            .confirmationDialog("Revoke this key? Apps using it stop working immediately.",
                                isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
                Button("Revoke", role: .destructive) { if let k = revoking { license.revoke(k.id) }; revoking = nil }
            }
        }
        .navigationTitle("Developer API")
    }
}
