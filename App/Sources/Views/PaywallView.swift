import SwiftUI
import BudgetFlowCore

/// Shows `content` when the feature is unlocked; otherwise a short pitch with an Unlock button.
struct ProGate<Content: View>: View {
    @EnvironmentObject private var license: LicenseStore
    let feature: ProFeature
    @ViewBuilder var content: Content

    var body: some View {
        if license.allows(feature) {
            content
        } else {
            ContentUnavailableView {
                Label(feature.title, systemImage: "lock.fill")
            } description: {
                Text("Part of \(feature.requires == .api ? "an API plan" : "BudgetFlow Pro").")
            } actions: {
                Button("See plans") { license.paywall = feature }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("unlockButton")
            }
        }
    }
}

/// Small lock shown next to a locked feature in lists.
struct LockBadge: View {
    @EnvironmentObject private var license: LicenseStore
    let feature: ProFeature?
    var body: some View {
        if let feature, !license.allows(feature) {
            Image(systemName: "lock.fill").font(BFFont.caption).foregroundStyle(.secondary).accessibilityLabel("Locked")
        }
    }
}

struct PaywallView: View {
    @EnvironmentObject private var license: LicenseStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    var feature: ProFeature?
    @State private var email = ""
    @State private var key = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        BrandMark(size: 48)
                        Text("BudgetFlow Pro").font(BFFont.title2.bold())
                        if let feature { Text("\(feature.title) is a Pro feature.").foregroundStyle(.secondary) }
                    }
                    .listRowBackground(Color.clear)
                }
                Section("Included") {
                    ForEach(ProFeature.allCases, id: \.self) { f in
                        Label(f.title, systemImage: license.allows(f) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(license.allows(f) ? Brand.income : .primary)
                    }
                }
                Section {
                    if license.plans.isEmpty {
                        HStack { ProgressView(); Text("Loading plans…").foregroundStyle(.secondary) }
                    }
                    ForEach(license.plans) { p in
                        Button {
                            Task { if let u = await license.checkoutURL(plan: p.id, email: email) { openURL(u) } }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(p.name).font(BFFont.headline)
                                    Text(p.entitlements.contains("api") ? "Developer API · \(Int(p.monthly_quota ?? 0)) calls/month" : "All Pro features")
                                        .font(BFFont.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.forward.app").foregroundStyle(Brand.teal)
                            }
                        }
                        .disabled(license.busy)
                    }
                    TextField("Email for the receipt (optional)", text: $email)
                        .textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                } header: {
                    Text("Plans")
                } footer: {
                    Text("Checkout opens in Safari. After paying, tap “Open BudgetFlow to activate”.")
                }
                Section("Already bought?") {
                    TextField("Paste license key", text: $key, axis: .vertical).lineLimit(1...3).font(BFFont.footnote.monospaced())
                    Button("Activate") { if license.apply(key) { dismiss() } }.disabled(key.isEmpty)
                }
                if let m = license.message { Section { Text(m).font(BFFont.footnote) } }
            }
            .navigationTitle("Upgrade")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .onAppear { license.message = nil; if license.plans.isEmpty { license.loadPlans() } }
        }
    }
}

/// More › Account & license.
struct LicenseView: View {
    @EnvironmentObject private var license: LicenseStore
    @Environment(\.openURL) private var openURL
    @State private var confirmSignOut = false

    var body: some View {
        List {
            if !license.sellingEnabled {
                Section {
                    Label("Personal build: every feature is unlocked.", systemImage: "checkmark.seal.fill").foregroundStyle(Brand.income)
                } footer: {
                    Text("Paid licensing turns on when this build has a store key (see docs/selling.md).")
                }
            } else {
                Section("Status") {
                    switch license.status {
                    case .none: Text("Free plan")
                    case .invalid: Text("License not valid").foregroundStyle(Brand.expense)
                    case .active(let p): LabeledContent(planName(p.plan), value: "Renews by \(Date(timeIntervalSince1970: TimeInterval(p.exp)).formatted(date: .abbreviated, time: .omitted))")
                    case .grace(let p, let days): LabeledContent(planName(p.plan), value: "Grace · \(days) days left").foregroundStyle(Brand.warning)
                    case .expired(let p): LabeledContent(planName(p.plan), value: "Expired").foregroundStyle(Brand.expense)
                    }
                    if let e = license.status.payload?.email { LabeledContent("Email", value: e) }
                }
                Section {
                    Button("See plans") { license.paywall = .mlForecast }
                    if license.token != nil {
                        Button("Refresh license") { license.refresh() }
                        Button("Manage subscription") { Task { if let u = await license.portalURL() { openURL(u) } } }
                        Button("Remove license from this device", role: .destructive) { confirmSignOut = true }
                    }
                }
                if let m = license.message { Section { Text(m).font(BFFont.footnote) } }
            }
        }
        .navigationTitle("Account & license")
        .confirmationDialog("Remove the license from this device? You can paste it again later.", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { license.signOut() }
        }
    }

    private func planName(_ id: String) -> String {
        license.plans.first(where: { $0.id == id })?.name ?? id.replacingOccurrences(of: "_", with: " ").capitalized
    }
}
