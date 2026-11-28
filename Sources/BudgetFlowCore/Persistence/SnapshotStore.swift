import Foundation

public enum SnapshotStoreError: Error, LocalizedError, Sendable {
    case unreadable(String)
    case newerSchema(Int)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): return "Could not read your ledger: \(reason)"
        case .newerSchema(let v): return "This ledger was saved by a newer BudgetFlow (schema \(v)). Update the app to open it."
        }
    }
}

/// JSON persistence for the ledger with atomic writes and a rolling backup of the previous save.
public final class SnapshotStore: @unchecked Sendable {
    public let url: URL
    public var backupURL: URL { url.appendingPathExtension("bak") }
    private let fileManager: FileManager

    public init(directory: URL, fileName: String = "ledger-v2.json", fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        self.url = directory.appendingPathComponent(fileName)
        self.fileManager = fileManager
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }

    public static func encode(_ snapshot: LedgerSnapshot) throws -> Data {
        try encoder().encode(snapshot)
    }

    public static func decode(_ data: Data) throws -> LedgerSnapshot {
        struct Header: Decodable { let schemaVersion: Int }
        let header = try decoder().decode(Header.self, from: data)
        if header.schemaVersion > LedgerSnapshot.currentSchemaVersion { throw SnapshotStoreError.newerSchema(header.schemaVersion) }
        return try decoder().decode(LedgerSnapshot.self, from: data)
    }

    /// Loads the ledger; falls back to the backup if the main file is damaged. Missing file → empty ledger.
    public func load() throws -> LedgerSnapshot {
        guard fileManager.fileExists(atPath: url.path) else { return LedgerSnapshot() }
        do {
            return try SnapshotStore.decode(Data(contentsOf: url))
        } catch let e as SnapshotStoreError {
            throw e
        } catch {
            if fileManager.fileExists(atPath: backupURL.path), let backup = try? SnapshotStore.decode(Data(contentsOf: backupURL)) {
                return backup
            }
            throw SnapshotStoreError.unreadable(error.localizedDescription)
        }
    }

    public func save(_ snapshot: LedgerSnapshot) throws {
        let data = try SnapshotStore.encode(snapshot)
        if fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: backupURL)
            try? fileManager.copyItem(at: url, to: backupURL)
        }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }
}
