import Foundation
import Security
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
    static var hasAppGroup: Bool { containerURL != nil }
    /// True when the widget can receive data by either route.
    static var isAvailable: Bool { hasAppGroup || SharedKeychain.group != nil }
    static var route: String {
        if hasAppGroup { return "App Group " + appGroup }
        if let g = SharedKeychain.group { return "Shared keychain " + g }
        return "Not available"
    }

    /// Writes to the App Group when the signature grants one, and always to the shared keychain,
    /// which works with single-app-ID profiles whose App Groups don't apply.
    static func save(_ payload: WidgetPayload) {
        guard let data = try? JSONEncoder().encode(payload) else { return }
        if let dir = containerURL {
            try? data.write(to: dir.appendingPathComponent(fileName), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        SharedKeychain.set(data, for: "widget-payload")
    }

    static func load() -> WidgetPayload? {
        var candidates: [Data] = []
        if let dir = containerURL, let d = try? Data(contentsOf: dir.appendingPathComponent(fileName)) { candidates.append(d) }
        if let d = SharedKeychain.get("widget-payload") { candidates.append(d) }
        return candidates.compactMap { try? JSONDecoder().decode(WidgetPayload.self, from: $0) }.max { $0.updated < $1.updated }
    }

    /// The widget records each run so the app can show whether it's working.
    static func markWidgetRan() { SharedKeychain.set(Data(String(Date().timeIntervalSince1970).utf8), for: "widget-heartbeat") }
    static var lastWidgetRun: Date? {
        guard let d = SharedKeychain.get("widget-heartbeat"), let t = Double(String(decoding: d, as: UTF8.self)) else { return nil }
        return Date(timeIntervalSince1970: t)
    }
}

/// Keychain items shared by the app and its widget through a keychain access group.
/// Profiles grant "TEAMID.*", so any "TEAMID.<name>" group works; the team prefix is read at runtime.
enum SharedKeychain {
    private static let service = "budgetflow.widget"

    static let group: String? = {
        guard let prefix = teamPrefix() else { return nil }
        let g = prefix + ".budgetflow.shared"
        // Probe: the group only works if the signature's keychain-access-groups cover it.
        let probe = Data("ok".utf8)
        return write(probe, account: "probe", group: g) ? g : nil
    }()

    static func set(_ data: Data, for account: String) {
        guard let g = group else { return }
        write(data, account: account, group: g)
    }

    static func get(_ account: String) -> Data? {
        guard let g = group else { return nil }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecAttrAccessGroup as String: g,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
    }

    @discardableResult
    private static func write(_ data: Data, account: String, group: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecAttrAccessGroup as String: group]
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(q.merging(attrs) { $1 } as CFDictionary, nil) }
        return status == errSecSuccess
    }

    /// "TEAMID" taken from the default access group of an item this process creates.
    private static func teamPrefix() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service + ".team",
                                kSecAttrAccount as String: "probe", kSecReturnAttributes as String: true]
        var item: CFTypeRef?
        var status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = Data("x".utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, &item)
        }
        guard status == errSecSuccess, let attrs = item as? [String: Any],
              let g = attrs[kSecAttrAccessGroup as String] as? String, let dot = g.firstIndex(of: ".") else { return nil }
        return String(g[..<dot])
    }
}
