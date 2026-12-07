import Foundation
import Network
import UIKit
import BudgetFlowCore

/// Built-in HTTP API on 127.0.0.1:8765, started with the app — same endpoints as budgetflow_api.py,
/// so widget apps on this iPhone can read the dashboard without Python.
/// iOS suspends apps shortly after they leave the screen; the server answers while BudgetFlow runs.
final class LocalAPIServer {
    static let shared = LocalAPIServer()
    static let port: UInt16 = 8765

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "budgetflow.api")
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private(set) var isRunning = false

    // MARK: Wi-Fi sharing

    /// When on, the API also listens on the Wi-Fi address; other devices must put the key in the path.
    static var lanEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "api.lan") }
        set { UserDefaults.standard.set(newValue, forKey: "api.lan"); shared.restart() }
    }

    static var lanKey: String {
        if let k = UserDefaults.standard.string(forKey: "api.lanKey") { return k }
        return rotateKey()
    }

    @discardableResult
    static func rotateKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let k = bytes.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(k, forKey: "api.lanKey")
        return k
    }

    /// e.g. http://192.168.1.23:8765/<key> — nil when not on Wi-Fi.
    static var lanBaseURL: String? {
        guard let ip = wifiIPv4() else { return nil }
        return "http://\(ip):\(port)/\(lanKey)"
    }

    static func wifiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), String(cString: ifa.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    static let serviceName = "BudgetFlow"

    /// The iPhone's mDNS host name (e.g. "Rick-iPhone.local"), stable while the IP changes.
    static var localHostName: String? {
        var buf = [CChar](repeating: 0, count: 256)
        guard gethostname(&buf, buf.count) == 0 else { return nil }
        var name = String(cString: buf)
        guard !name.isEmpty, name != "localhost" else { return nil }
        if !name.hasSuffix(".local") { name += ".local" }
        return name
    }

    /// e.g. http://Rick-iPhone.local:8765/<key>
    static var lanNameURL: String? {
        localHostName.map { "http://\($0):\(port)/\(lanKey)" }
    }

    func restart() { stop(); start() }

    func start() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        if !Self.lanEnabled {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        }
        params.allowLocalEndpointReuse = true
        let listenerOrNil: NWListener? = Self.lanEnabled
            ? try? NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            : try? NWListener(using: params)
        guard let l = listenerOrNil else { return }
        if Self.lanEnabled {
            // Advertise on the network so the URL can use the iPhone's .local name instead of its IP.
            l.service = NWListener.Service(name: Self.serviceName, type: "_http._tcp")
        }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.isRunning = true
            case .failed, .cancelled: self?.isRunning = false; self?.listener = nil
            default: break
            }
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() { listener?.cancel(); listener = nil; isRunning = false }

    /// Ask iOS for the extra background time it allows (about 30 s) so a widget refresh right after leaving still gets an answer.
    @MainActor func enteredBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "BudgetFlow API") { [weak self] in self?.endBackground() }
    }

    @MainActor func endBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: HTTP

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8),
                  let line = request.split(separator: "\r\n").first else { c.cancel(); return }
            let parts = line.split(separator: " ")
            var path = parts.count > 1 ? String(parts[1]) : "/"
            // Other devices (Wi-Fi) must start the path with the key; this iPhone itself may skip it.
            let key = Self.lanKey
            if path.hasPrefix("/" + key) {
                path = String(path.dropFirst(key.count + 1))
                if path.isEmpty { path = "/" }
            } else if !Self.isLoopback(c.endpoint) {
                let deny = Data(#"{"error":"Missing or wrong key"}"#.utf8)
                let head = "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: \(deny.count)\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + deny, completion: .contentProcessed { _ in c.cancel() })
                return
            }
            let (status, body, type) = self.route(method: parts.first.map(String.init) ?? "GET", path: path)
            var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n"
            head += "Content-Length: \(body.count)\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    static func isLoopback(_ e: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = e else { return false }
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || "\(a)".hasPrefix("::ffff:127.")
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }

    /// Returns (status, body, content type). Any path can end with JSON keys to drill in:
    /// /value/Net worth/text → plain "₱467,307"; /elements/Spent this month/points/0/value → plain number.
    func route(method: String, path rawPath: String) -> (String, Data, String) {
        guard method == "GET" else { return error("405 Method Not Allowed", "Only GET") }
        let path = rawPath.split(separator: "?").first.map(String.init) ?? rawPath
        guard let payload = Integrations.loadLocal(), let flat = try? Integrations.flatJSON(payload),
              let root = (try? JSONSerialization.jsonObject(with: flat)) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else {
            return error("503 Service Unavailable", "No data yet - open BudgetFlow once")
        }
        func find(_ key: String) -> [String: Any]? {
            elements.first { ($0["id"] as? String) == key || ($0["title"] as? String)?.lowercased() == key.lowercased() }
        }
        let comps = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        let base: Any
        let rest: ArraySlice<String>
        switch comps.first {
        case nil:
            base = root; rest = []
        case "dashboard":
            base = root; rest = comps.dropFirst()
        case "elements" where comps.count == 1:
            return json(elements.map { ["id": $0["id"] ?? "", "title": $0["title"] ?? "", "text": $0["text"] ?? ""] })
        case "elements":
            guard let e = find(comps[1]) else { return error("404 Not Found", "No element \(comps[1])") }
            base = e; rest = comps.dropFirst(2)
        case "value" where comps.count > 1:
            guard let e = find(comps[1]) else { return error("404 Not Found", "No element \(comps[1])") }
            var v: [String: Any] = ["title": e["title"] ?? "", "text": e["text"] ?? "", "short": e["short"] ?? "", "updated": root["updated"] ?? ""]
            v["value"] = e["value"]; v["change"] = e["change"]; v["changeText"] = e["changeText"]; v["caption"] = e["caption"]
            base = v.compactMapValues { $0 }; rest = comps.dropFirst(2)
        default:
            return error("404 Not Found", "Try /dashboard, /elements, /value/<title>, optionally followed by /<key>")
        }
        var node: Any = base
        for key in rest {
            if let d = node as? [String: Any], let next = d[key] { node = next; continue }
            if let a = node as? [Any], let i = Int(key), a.indices.contains(i) { node = a[i]; continue }
            if let a = node as? [[String: Any]], let hit = a.first(where: { ($0["label"] as? String)?.lowercased() == key.lowercased() }) { node = hit; continue }
            return error("404 Not Found", "No key \(key)")
        }
        switch node {
        case let s as String: return ("200 OK", Data(s.utf8), "text/plain; charset=utf-8")
        case let n as NSNumber:
            let text = CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
            return ("200 OK", Data(text.utf8), "text/plain; charset=utf-8")
        default: return json(node)
        }
    }

    private let jsonType = "application/json; charset=utf-8"
    private func json(_ o: Any) -> (String, Data, String) {
        ("200 OK", (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .fragmentsAllowed])) ?? Data("{}".utf8), jsonType)
    }
    private func error(_ status: String, _ msg: String) -> (String, Data, String) {
        (status, (try? JSONSerialization.data(withJSONObject: ["error": msg])) ?? Data(), jsonType)
    }
}
