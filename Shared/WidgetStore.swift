import Foundation
import BudgetFlowCore

/// Hands evaluated elements from the app to the widget extension through the shared App Group.
enum WidgetStore {
    static let appGroup = "group.com.example.BudgetFlow"
    static let kind = "BudgetFlowElement"
    private static let fileName = "widget-payload.json"

    static var containerURL: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }
    /// False when the signature has no App Group, so widgets can't receive data.
    static var isAvailable: Bool { containerURL != nil }

    static func save(_ payload: WidgetPayload) {
        guard let dir = containerURL, let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: dir.appendingPathComponent(fileName), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func load() -> WidgetPayload? {
        guard let dir = containerURL, let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(WidgetPayload.self, from: data)
    }
}
