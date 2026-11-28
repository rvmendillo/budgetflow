import Foundation

/// A file copied into BudgetFlow's own storage before it is read.
public struct StoredImportFile: Sendable {
    public let url: URL
    public let storedFileName: String
    public let originalFileName: String
    public let sha256: String
    public let byteCount: Int
    public let data: Data
}

public enum ImportArchiveError: Error, LocalizedError, Sendable {
    case unreadable(String)
    case tooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): return "BudgetFlow could not read that file: \(reason)"
        case .tooLarge(let bytes): return "That file is too large to import (\(bytes / 1_048_576) MB). Export a smaller date range."
        }
    }
}

/// Keeps a private local copy of every imported file (like other apps' "Copy to…" imports), so the
/// original can move, be deleted, or live on a cloud provider without breaking the import or its history.
public final class ImportArchive: @unchecked Sendable {
    public static let maxBytes = 64 * 1_048_576

    public let directory: URL
    private let fileManager: FileManager

    public init(directory: URL, fileManager: FileManager = .default) throws {
        self.directory = directory
        self.fileManager = fileManager
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Copies bytes that were already read (e.g. via a file coordinator) into the archive.
    public func store(data: Data, originalFileName: String, now: Date = Date()) throws -> StoredImportFile {
        guard data.count <= ImportArchive.maxBytes else { throw ImportArchiveError.tooLarge(data.count) }
        guard !data.isEmpty else { throw ImportArchiveError.unreadable("the file is empty") }
        let sha = SHA256Digest.hex(data)
        let name = ImportArchive.storedName(original: originalFileName, sha256: sha, now: now)
        let url = directory.appendingPathComponent(name)
        if !fileManager.fileExists(atPath: url.path) {
            try data.write(to: url, options: [.atomic])
        }
        return StoredImportFile(url: url, storedFileName: name, originalFileName: originalFileName,
                                sha256: sha, byteCount: data.count, data: data)
    }

    /// Reads `source` and stores a copy. Callers on iOS wrap this in security-scoped access and
    /// `NSFileCoordinator` so files from iCloud Drive or other providers are downloaded first.
    public func store(contentsOf source: URL, now: Date = Date()) throws -> StoredImportFile {
        let data: Data
        do {
            data = try Data(contentsOf: source, options: [.mappedIfSafe])
        } catch {
            throw ImportArchiveError.unreadable(error.localizedDescription)
        }
        return try store(data: data, originalFileName: source.lastPathComponent, now: now)
    }

    public func url(forStoredFileName name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    public func exists(_ receipt: ImportReceipt) -> Bool {
        fileManager.fileExists(atPath: url(forStoredFileName: receipt.storedFileName).path)
    }

    public func delete(storedFileName: String) throws {
        let u = url(forStoredFileName: storedFileName)
        if fileManager.fileExists(atPath: u.path) { try fileManager.removeItem(at: u) }
    }

    public func storedFiles() -> [URL] {
        ((try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func storedName(original: String, sha256: String, now: Date) -> String {
        var base = (original as NSString).deletingPathExtension
        let ext = (original as NSString).pathExtension.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        base = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        if base.isEmpty { base = "import" }
        if base.count > 60 { base = String(base.prefix(60)) }
        let stamp = ImportArchive.stampFormatter.string(from: now)
        return "\(stamp)-\(sha256.prefix(10))-\(base).\(ext.isEmpty ? "csv" : ext)"
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()
}

/// Ties the pieces together: copy → parse → merge → receipt.
public enum ImportPipeline {
    public struct Outcome: Sendable {
        public let receipt: ImportReceipt
        public let summary: MergeSummary
        public let result: WalletImportResult
    }

    /// Parses an already-archived file without touching the ledger (for previews).
    public static func preview(_ file: StoredImportFile, options: WalletImportOptions) throws -> WalletImportResult {
        try WalletCSVImporter.importFile(data: file.data, options: options)
    }

    public static func commit(_ file: StoredImportFile, result: WalletImportResult, into snapshot: inout LedgerSnapshot,
                              now: Date = Date()) -> Outcome {
        let importID = "imp-" + String(file.sha256.prefix(12)) + "-" + String(Int(now.timeIntervalSince1970))
        let summary = LedgerMerger.mergeImport(result, into: &snapshot, importID: importID,
                                               source: result.formatName == "Wallet by BudgetBakers" ? .walletCSV : .genericCSV)
        var warnings = result.warnings
        if !summary.newAccounts.isEmpty {
            warnings.append("New accounts: \(summary.newAccounts.joined(separator: ", ")). Reconcile their balances in Accounts.")
        }
        let receipt = ImportReceipt(id: importID, originalFileName: file.originalFileName, storedFileName: file.storedFileName,
                                    sha256: file.sha256, byteCount: file.byteCount, importedAt: now,
                                    formatName: result.formatName, delimiter: String(result.delimiter),
                                    rowCount: result.rowCount, inserted: summary.inserted, updated: summary.updated,
                                    removed: summary.removed, unchanged: summary.unchanged, skipped: result.skipped.count,
                                    warnings: warnings, firstRecord: result.firstDate, lastRecord: result.lastDate)
        snapshot.imports.insert(receipt, at: 0)
        return Outcome(receipt: receipt, summary: summary, result: result)
    }
}
