import SwiftUI
import BudgetFlowCore

/// Every destination in the app, in one place. Drives the grouped More list and its search,
/// so nothing is buried: a screen that lives in a tab is still one search away.
struct Feature: Identifiable {
    enum Section: String, CaseIterable {
        case money = "Money", planning = "Planning", sync = "Sync & import", organize = "Organize",
             widgets = "Widgets & automation", developer = "Developer", app = "App"
    }

    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let section: Section
    var keywords: [String] = []
    var lock: ProFeature? = nil
    /// Also reachable from a tab; hidden in the More list but found by search.
    var inTab: Bool = false
    let destination: () -> AnyView

    func matches(_ q: String) -> Bool {
        let q = q.lowercased()
        return ([title, subtitle] + keywords).contains { $0.lowercased().contains(q) }
    }
}

enum FeatureCatalog {
    static let all: [Feature] = [
        Feature(id: "accounts", title: "Accounts & balances", subtitle: "Set real balances, interest and credit limits", icon: "building.columns", section: .money,
                keywords: ["bank", "balance", "interest", "card"]) { AnyView(AccountsView()) },
        Feature(id: "crypto", title: "Crypto (Binance)", subtitle: "Holdings, prices and Binance sync", icon: "bitcoinsign.circle", section: .money,
                keywords: ["binance", "bitcoin", "usdt", "coins"]) { AnyView(CryptoView()) },
        Feature(id: "cryptoForecast", title: "Crypto forecast", subtitle: "Range for your coins and net worth", icon: "chart.line.uptrend.xyaxis", section: .money,
                keywords: ["binance", "volatility", "bitcoin"], lock: .cryptoForecast, inTab: true) { AnyView(ProGate(feature: .cryptoForecast) { CryptoForecastView() }) },
        Feature(id: "review", title: "Financial review", subtitle: "Health score, 50/30/20 and next 30 days", icon: "heart.text.square", section: .money,
                keywords: ["health", "score", "50/30/20"], inTab: true) { AnyView(ReviewView()) },
        Feature(id: "breakdown", title: "Needs, wants, payees & labels", subtitle: "Where spending goes by type", icon: "chart.pie", section: .money,
                keywords: ["needs", "wants", "payee", "label"], inTab: true) { AnyView(BreakdownView()) },
        Feature(id: "plan", title: "Budgets, goals & planned payments", subtitle: "Limits, savings goals and known bills", icon: "target", section: .planning,
                keywords: ["budget", "goal", "bill", "planned"], inTab: true) { AnyView(PlanView()) },
        Feature(id: "debts", title: "Debts", subtitle: "Money you owe or are owed", icon: "person.2", section: .planning,
                keywords: ["loan", "owe", "lend"]) { AnyView(DebtsView()) },
        Feature(id: "shopping", title: "Shopping lists", subtitle: "Lists with prices", icon: "cart", section: .planning,
                keywords: ["grocery", "list"]) { AnyView(ShoppingListsView()) },
        Feature(id: "walletLive", title: "Wallet live sync", subtitle: "Two-way sync with Wallet by BudgetBakers", icon: "arrow.triangle.2.circlepath", section: .sync,
                keywords: ["budgetbakers", "token", "sync"], lock: .walletLive) { AnyView(ProGate(feature: .walletLive) { WalletLiveView() }) },
        Feature(id: "connections", title: "Bank & card connections", subtitle: "Through your companion server", icon: "link", section: .sync,
                keywords: ["bank", "brankas", "finverse", "salt edge"]) { AnyView(ConnectionsView()) },
        Feature(id: "import", title: "Import & local copies", subtitle: "CSV files and their private copies", icon: "square.and.arrow.down.on.square", section: .sync,
                keywords: ["csv", "export", "file"]) { AnyView(ImportCenterView()) },
        Feature(id: "labels", title: "Labels", subtitle: "Colors and filters", icon: "tag", section: .organize,
                keywords: ["tag"]) { AnyView(LabelsView()) },
        Feature(id: "rules", title: "Automatic rules", subtitle: "Auto-categorize new records", icon: "wand.and.stars", section: .organize,
                keywords: ["rule", "category", "auto"]) { AnyView(RulesView()) },
        Feature(id: "widgets", title: "Widgets & automations", subtitle: "Home-screen widget, Shortcuts, Pyto, Pythonista, SuperWidget, local API", icon: "square.grid.2x2", section: .widgets,
                keywords: ["widget", "shortcuts", "pyto", "pythonista", "superwidget", "api", "wifi"], lock: .widgets) { AnyView(ProGate(feature: .widgets) { WidgetsAutomationView() }) },
        Feature(id: "developer", title: "Developer API", subtitle: "Keys for the hosted REST API", icon: "chevron.left.forwardslash.chevron.right", section: .developer,
                keywords: ["api", "key", "rest", "openapi"], lock: .developerAPI) { AnyView(DeveloperAPIView()) },
        Feature(id: "license", title: "Account & license", subtitle: "Plan, renewal and subscription", icon: "person.crop.circle.badge.checkmark", section: .app,
                keywords: ["pro", "subscription", "upgrade", "buy", "license"]) { AnyView(LicenseView()) },
        Feature(id: "settings", title: "Settings & backup", subtitle: "Currency, time zone, app lock, backups", icon: "gearshape", section: .app,
                keywords: ["currency", "lock", "face id", "backup", "restore", "reset"]) { AnyView(SettingsView()) },
        Feature(id: "about", title: "About BudgetFlow", subtitle: "Version and what's inside", icon: "info.circle", section: .app) { AnyView(AboutView()) },
    ]
}
