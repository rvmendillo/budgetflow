import SwiftUI
import BudgetFlowCore

enum AppTab: Hashable {
    case home, records, insights, plan, more
}

struct RootView: View {
    @EnvironmentObject private var store: FinanceStore
    @EnvironmentObject private var license: LicenseStore
    @State private var tab: AppTab = .home
    @AppStorage("planPage") private var planPage: PlanHubView.Page = .plan
    @Environment(\.verticalSizeClass) private var verticalSize

    var body: some View {
        if verticalSize == .compact && store.hasData && store.pendingImport == nil {
            LandscapeDashboard()
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            HomeView(selectTab: { t in
                if t == .plan { planPage = .forecast }
                tab = t
            })
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(AppTab.home)
            RecordsView()
                .tabItem { Label("Records", systemImage: "list.bullet.rectangle") }
                .tag(AppTab.records)
            InsightsHubView()
                .tabItem { Label("Insights", systemImage: "chart.pie.fill") }
                .tag(AppTab.insights)
            PlanHubView()
                .tabItem { Label("Plan", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppTab.plan)
            MoreView()
                .tabItem { Label("More", systemImage: "ellipsis.circle.fill") }
                .tag(AppTab.more)
        }
        .sheet(item: Binding(get: { license.paywall.map { PaywallItem(feature: $0) } }, set: { license.paywall = $0?.feature })) { item in
            PaywallView(feature: item.feature)
        }
        .sheet(item: $store.pendingImport) { pending in
            ImportPreviewView(pending: pending)
                .interactiveDismissDisabled()
        }
        .overlay(alignment: .center) {
            if let message = store.busyMessage {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(message).font(BFFont.callout.weight(.medium))
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .overlay(alignment: .top) {
            if let banner = store.banner {
                BannerView(banner: banner) { store.banner = nil }
                    .padding(.horizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: banner.id) {
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        if store.banner?.id == banner.id { withAnimation { store.banner = nil } }
                    }
            }
        }
        .animation(.spring(duration: 0.35), value: store.banner)
    }
}

struct BannerView: View {
    let banner: Banner
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(banner.message).font(BFFont.callout).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark").font(BFFont.caption.weight(.bold)) }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss notification")
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private var icon: String {
        switch banner.kind {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch banner.kind {
        case .success: return Brand.income
        case .info: return Brand.teal
        case .error: return Brand.expense
        }
    }
}


private struct PaywallItem: Identifiable {
    let feature: ProFeature
    var id: String { feature.rawValue }
}
