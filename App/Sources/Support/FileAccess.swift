import Foundation
import UniformTypeIdentifiers

/// Reads files handed to BudgetFlow from outside its sandbox the way well-behaved iOS apps do:
/// security-scoped access when the URL needs it, `NSFileCoordinator` so iCloud Drive / provider files are
/// downloaded and not read mid-write, then the bytes are copied into BudgetFlow's own storage.
enum FileAccess {
    enum Failure: LocalizedError {
        case noPermission
        case coordination(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .noPermission: return "BudgetFlow was not given permission to read that file. Choose it again, or use Share → Copy to BudgetFlow."
            case .coordination(let reason): return "The file could not be read: \(reason)"
            case .empty: return "The file is empty."
            }
        }
    }

    /// Reads all bytes of `url`, wherever it lives.
    static func readData(at url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var readError: Error?
        var data: Data?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readURL in
            do { data = try Data(contentsOf: readURL) } catch { readError = error }
        }
        if let coordinationError {
            if coordinationError.domain == NSCocoaErrorDomain && coordinationError.code == NSFileReadNoPermissionError { throw Failure.noPermission }
            throw Failure.coordination(coordinationError.localizedDescription)
        }
        if let readError {
            let ns = readError as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { throw Failure.noPermission }
            throw Failure.coordination(readError.localizedDescription)
        }
        guard let data, !data.isEmpty else { throw Failure.empty }
        return data
    }

    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var applicationSupportDirectory: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("BudgetFlow", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// "On My iPhone › BudgetFlow › Drop CSV here" in the Files app.
    static var dropFolder: URL {
        let url = documentsDirectory.appendingPathComponent("Drop CSV here", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Visible copies of every import ("On My iPhone › BudgetFlow › Imported copies").
    static var visibleCopiesFolder: URL {
        let url = documentsDirectory.appendingPathComponent("Imported copies", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// CSV/TXT files waiting in the drop folder or in Documents/Inbox (where iOS puts "Copy to" files).
    static func pendingDroppedFiles() -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for dir in [dropFolder, documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)] {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for u in items where ["csv", "txt", "tsv"].contains(u.pathExtension.lowercased()) { out.append(u) }
        }
        return out.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Whether a URL points inside BudgetFlow's own container (no security scope needed, safe to delete after import).
    static func isInsideSandbox(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.resolvingSymlinksInPath().path
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(home) || path.hasPrefix(tmp)
    }

    static let importTypes: [UTType] = {
        var types: [UTType] = [.commaSeparatedText, .plainText, .text, .tabSeparatedText, .delimitedText]
        if let csv = UTType(filenameExtension: "csv") { types.append(csv) }
        types.append(.data)
        return types
    }()
}
