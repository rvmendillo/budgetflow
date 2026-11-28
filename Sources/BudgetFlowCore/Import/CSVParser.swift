import Foundation

public enum CSVParseError: Error, Equatable, LocalizedError, Sendable {
    case empty
    case unclosedQuote(line: Int)
    case notText

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "The file is empty."
        case .unclosedQuote(let line):
            return "The CSV has an unclosed quoted field starting on line \(line). Export it again from Wallet."
        case .notText:
            return "The file does not look like text. Choose a CSV export."
        }
    }
}

public struct CSVTable: Sendable {
    public let header: [String]
    public let rows: [[String]]
    /// 1-based line number where each row starts in the source text.
    public let lineNumbers: [Int]
    public let delimiter: Character
    public let encodingName: String
}

/// RFC 4180 CSV reader with the leniency real-world exports need: auto-detected delimiter
/// (; , tab |), BOMs, UTF-8/UTF-16/Windows-1252, CR/LF/CRLF, quoted fields with embedded
/// delimiters, quotes ("") and newlines.
public enum CSVParser {
    public static func decode(_ data: Data) throws -> (text: String, encoding: String) {
        guard !data.isEmpty else { throw CSVParseError.empty }
        let bytes = [UInt8](data)
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            guard let s = String(bytes: bytes[3...], encoding: .utf8) else { throw CSVParseError.notText }
            return (s, "UTF-8 (BOM)")
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            return (decodeUTF16(Array(bytes[2...]), littleEndian: true), "UTF-16LE")
        }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            return (decodeUTF16(Array(bytes[2...]), littleEndian: false), "UTF-16BE")
        }
        // BOM-less UTF-16: lots of NUL bytes in alternating positions.
        if bytes.count >= 4 {
            let sample = bytes.prefix(512)
            var evenZeros = 0, oddZeros = 0
            for (i, b) in sample.enumerated() where b == 0 {
                if i % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
            }
            let half = sample.count / 2
            if oddZeros > half * 6 / 10 && evenZeros < half / 10 {
                return (decodeUTF16(bytes, littleEndian: true), "UTF-16LE")
            }
            if evenZeros > half * 6 / 10 && oddZeros < half / 10 {
                return (decodeUTF16(bytes, littleEndian: false), "UTF-16BE")
            }
        }
        if let s = String(bytes: bytes, encoding: .utf8) {
            return (s, "UTF-8")
        }
        // Reject obvious binaries (NUL bytes) before falling back to a single-byte encoding.
        if bytes.prefix(4096).contains(0) { throw CSVParseError.notText }
        return (decodeWindows1252(bytes), "Windows-1252")
    }

    private static func decodeUTF16(_ bytes: [UInt8], littleEndian: Bool) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var i = 0
        while i + 1 < bytes.count {
            let u = littleEndian ? UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8 : UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1])
            units.append(u)
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static let cp1252High: [UInt32] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178
    ]

    static func decodeWindows1252(_ bytes: [UInt8]) -> String {
        var scalars = String.UnicodeScalarView()
        for b in bytes {
            let value: UInt32 = (0x80...0x9F).contains(b) ? cp1252High[Int(b) - 0x80] : UInt32(b)
            scalars.append(Unicode.Scalar(value) ?? "\u{FFFD}")
        }
        return String(scalars)
    }

    /// Picks the delimiter that yields the most consistent multi-column layout.
    public static func detectDelimiter(_ text: String) -> Character {
        let candidates: [Character] = [";", ",", "\t", "|"]
        let sampleRecords = splitRecordsForSniffing(text, maxRecords: 25)
        guard let headerLine = sampleRecords.first else { return "," }
        var best: (Character, Double) = (",", -1)
        for c in candidates {
            let headerCount = countFields(headerLine, delimiter: c)
            guard headerCount >= 2 else { continue }
            let body = sampleRecords.dropFirst()
            let consistent = body.isEmpty ? 1.0 : Double(body.filter { countFields($0, delimiter: c) == headerCount }.count) / Double(body.count)
            let score = consistent * 1000 + Double(headerCount)
            if score > best.1 { best = (c, score) }
        }
        return best.1 < 0 ? "," : best.0
    }

    /// Splits the first records honoring quotes, for delimiter sniffing only.
    private static func splitRecordsForSniffing(_ text: String, maxRecords: Int) -> [String] {
        var records: [String] = []
        var current = String.UnicodeScalarView()
        var inQuotes = false
        var iterator = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar? = nil
        while records.count < maxRecords {
            guard let ch = pending ?? iterator.next() else { break }
            pending = nil
            if ch == "\"" { inQuotes.toggle(); current.append(ch); continue }
            if !inQuotes && (ch == "\n" || ch == "\r") {
                if ch == "\r", let next = iterator.next(), next != "\n" { pending = next }
                let line = String(current)
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { records.append(line) }
                current = String.UnicodeScalarView()
                continue
            }
            current.append(ch)
        }
        let tail = String(current)
        if records.count < maxRecords, !tail.trimmingCharacters(in: .whitespaces).isEmpty { records.append(tail) }
        return records
    }

    private static func countFields(_ line: String, delimiter: Character) -> Int {
        guard let d = delimiter.unicodeScalars.first else { return 1 }
        var count = 1
        var inQuotes = false
        for ch in line.unicodeScalars {
            if ch == "\"" { inQuotes.toggle() } else if ch == d && !inQuotes { count += 1 }
        }
        return count
    }

    public static func parse(data: Data, delimiter: Character? = nil) throws -> CSVTable {
        let (text, encoding) = try decode(data)
        return try parse(text: text, delimiter: delimiter, encodingName: encoding)
    }

    public static func parse(text rawText: String, delimiter: Character? = nil, encodingName: String = "UTF-8") throws -> CSVTable {
        var text = rawText
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CSVParseError.empty }
        let delim = delimiter ?? detectDelimiter(text)
        guard let d = delim.unicodeScalars.first else { throw CSVParseError.empty }

        var records: [[String]] = []
        var lines: [Int] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var fieldWasQuoted = false
        var line = 1
        var rowStartLine = 1
        var quoteStartLine = 1
        var previousWasCR = false

        func endField() {
            var value = String(field)
            if !fieldWasQuoted { value = value.trimmingCharacters(in: .whitespaces) }
            row.append(value)
            field = String.UnicodeScalarView()
            fieldWasQuoted = false
        }
        func endRow() {
            endField()
            let isBlank = row.count == 1 && row[0].isEmpty
            if !isBlank {
                records.append(row)
                lines.append(rowStartLine)
            }
            row = []
        }

        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let ch = scalars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < scalars.count, scalars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                    i += 1
                    continue
                }
                if ch == "\n" {
                    if !previousWasCR { line += 1 }
                    previousWasCR = false
                } else if ch == "\r" {
                    line += 1
                    previousWasCR = true
                } else {
                    previousWasCR = false
                }
                field.append(ch)
                i += 1
                continue
            }
            switch ch {
            case "\"":
                if field.isEmpty && !fieldWasQuoted {
                    inQuotes = true
                    fieldWasQuoted = true
                    quoteStartLine = line
                } else {
                    // Stray quote inside an unquoted field: keep it literally.
                    field.append(ch)
                }
                previousWasCR = false
            case d:
                endField()
                previousWasCR = false
            case "\r":
                endRow()
                line += 1
                previousWasCR = true
                rowStartLine = line
            case "\n":
                if previousWasCR {
                    previousWasCR = false
                } else {
                    endRow()
                    line += 1
                    rowStartLine = line
                }
            default:
                field.append(ch)
                previousWasCR = false
            }
            i += 1
        }
        if inQuotes { throw CSVParseError.unclosedQuote(line: quoteStartLine) }
        if !field.isEmpty || !row.isEmpty || fieldWasQuoted { endRow() }

        guard let header = records.first else { throw CSVParseError.empty }
        return CSVTable(header: header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
                        rows: Array(records.dropFirst()),
                        lineNumbers: Array(lines.dropFirst()),
                        delimiter: delim,
                        encodingName: encodingName)
    }
}
