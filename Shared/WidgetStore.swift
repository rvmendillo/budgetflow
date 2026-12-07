import Foundation
import BudgetFlowCore

/// Hands evaluated elements from the app to the widget extension through the shared App Group.
enum WidgetStore {
    static let defaultAppGroup = "group.com.example.BudgetFlow"
    static let kind = "BudgetFlowElement"
    private static let fileName = "widget-payload.json"

    /// The App Group in use. Re-signing tools (Feather, zsign) replace the entitlements with the
    /// signing profile's, whose groups have other names, so both the app and the widget pick the
    /// first group from the embedded profile that the system actually grants.
    static let appGroup: String = {
        for group in [defaultAppGroup] + profileAppGroups()
        where FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil {
            return group
        }
        return defaultAppGroup
    }()

    static var containerURL: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) }

    /// App Groups listed in embedded.mobileprovision (the widget also looks at its host app's), sorted
    /// so the app and the widget agree.
    static func profileAppGroups() -> [String] {
        var bundles = [Bundle.main.bundleURL]
        if Bundle.main.bundleURL.pathExtension == "appex" {
            bundles.append(Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent())
        }
        var groups = Set<String>()
        for b in bundles {
            guard let data = try? Data(contentsOf: b.appendingPathComponent("embedded.mobileprovision")),
                  let start = data.range(of: Data("<?xml".utf8)),
                  let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
                  let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
                  let ent = plist["Entitlements"] as? [String: Any],
                  let list = ent["com.apple.security.application-groups"] as? [String] else { continue }
            groups.formUnion(list.filter { !$0.contains("*") })
        }
        return groups.sorted()
    }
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
