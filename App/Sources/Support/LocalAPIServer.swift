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

    func start() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else { return }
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
            let path = parts.count > 1 ? String(parts[1]) : "/"
            let (status, body) = self.route(method: parts.first.map(String.init) ?? "GET", path: path)
            var head = "HTTP/1.1 \(status)\r\nContent-Type: application/json; charset=utf-8\r\n"
            head += "Content-Length: \(body.count)\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    func route(method: String, path rawPath: String) -> (String, Data) {
        guard method == "GET" else { return error("405 Method Not Allowed", "Only GET") }
        let path = (rawPath.split(separator: "?").first.map(String.init) ?? rawPath).removingPercentEncoding ?? rawPath
        guard let payload = Integrations.loadLocal(), let flat = try? Integrations.flatJSON(payload),
              let root = (try? JSONSerialization.jsonObject(with: flat)) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else {
            return error("503 Service Unavailable", "No data yet - open BudgetFlow once")
        }
        func find(_ key: String) -> [String: Any]? {
            elements.first { ($0["id"] as? String) == key || ($0["title"] as? String)?.lowercased() == key.lowercased() }
        }
        let comps = path.split(separator: "/").map(String.init)
        switch comps.first {
        case nil, "dashboard": return ok(flat)
        case "elements" where comps.count == 1:
            return json(elements.map { ["id": $0["id"] ?? "", "title": $0["title"] ?? "", "text": $0["text"] ?? ""] })
        case "elements":
            guard let e = find(comps[1]) else { return error("404 Not Found", "No element \(comps[1])") }
            return json(e)
        case "value" where comps.count > 1:
            guard let e = find(comps[1]) else { return error("404 Not Found", "No element \(comps[1])") }
            var v: [String: Any] = ["title": e["title"] ?? "", "text": e["text"] ?? "", "short": e["short"] ?? "", "updated": root["updated"] ?? ""]
            v["value"] = e["value"]; v["change"] = e["change"]
            return json(v.compactMapValues { $0 })
        default: return error("404 Not Found", "Try /dashboard, /elements, /value/<title>")
        }
    }

    private func ok(_ d: Data) -> (String, Data) { ("200 OK", d) }
    private func json(_ o: Any) -> (String, Data) { ("200 OK", (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)) }
    private func error(_ status: String, _ msg: String) -> (String, Data) { (status, (try? JSONSerialization.data(withJSONObject: ["error": msg])) ?? Data()) }
}
