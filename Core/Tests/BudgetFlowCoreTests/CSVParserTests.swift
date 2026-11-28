import XCTest
@testable import BudgetFlowCore

final class CSVParserTests: XCTestCase {
    func testDetectsDelimiters() throws {
        XCTAssertEqual(CSVParser.detectDelimiter("a;b;c\n1;2;3\n"), ";")
        XCTAssertEqual(CSVParser.detectDelimiter("a,b,c\n1,2,3\n"), ",")
        XCTAssertEqual(CSVParser.detectDelimiter("a\tb\tc\n1\t2\t3\n"), "\t")
        XCTAssertEqual(CSVParser.detectDelimiter("a|b\n1|2\n"), "|")
        // Commas inside a semicolon file must not win.
        XCTAssertEqual(CSVParser.detectDelimiter("account;category;amount\nMaya;\"Restaurant, fast-food\";1\nCash;Rent, house;2\n"), ";")
    }

    func testQuotedFieldsWithDelimitersQuotesAndNewlines() throws {
        let text = "a;b;c\r\n\"x;y\";\"he said \"\"hi\"\"\";\"line1\nline2\"\r\n1;2;3"
        let t = try CSVParser.parse(text: text)
        XCTAssertEqual(t.header, ["a", "b", "c"])
        XCTAssertEqual(t.rows.count, 2)
        XCTAssertEqual(t.rows[0], ["x;y", "he said \"hi\"", "line1\nline2"])
        XCTAssertEqual(t.rows[1], ["1", "2", "3"])
        XCTAssertEqual(t.lineNumbers, [2, 4])
    }

    func testBlankLinesAndOldMacLineEndings() throws {
        let t = try CSVParser.parse(text: "a,b\r1,2\r\r3,4\r", delimiter: ",")
        XCTAssertEqual(t.rows, [["1", "2"], ["3", "4"]])
        XCTAssertEqual(t.lineNumbers, [2, 4])
    }

    func testEmptyTrailingFieldsAreKept() throws {
        let t = try CSVParser.parse(text: "a;b;c\n1;;\n")
        XCTAssertEqual(t.rows, [["1", "", ""]])
    }

    func testUnclosedQuoteReportsLine() {
        XCTAssertThrowsError(try CSVParser.parse(text: "a;b\n1;2\n3;\"oops\n4;5\n")) { error in
            XCTAssertEqual(error as? CSVParseError, .unclosedQuote(line: 3))
        }
    }

    func testEmptyInput() {
        XCTAssertThrowsError(try CSVParser.parse(text: "  \n\n")) { error in
            XCTAssertEqual(error as? CSVParseError, .empty)
        }
        XCTAssertThrowsError(try CSVParser.parse(data: Data())) { error in
            XCTAssertEqual(error as? CSVParseError, .empty)
        }
    }

    func testEncodings() throws {
        let text = "account;note\nCafé;Señor ₱\n"
        // UTF-8 with BOM
        var bom = Data([0xEF, 0xBB, 0xBF]); bom.append(Data(text.utf8))
        XCTAssertEqual(try CSVParser.parse(data: bom).rows, [["Café", "Señor ₱"]])
        // UTF-16LE with BOM
        var le = Data([0xFF, 0xFE])
        for u in text.utf16 { le.append(UInt8(u & 0xff)); le.append(UInt8(u >> 8)) }
        let t16 = try CSVParser.parse(data: le)
        XCTAssertEqual(t16.rows, [["Café", "Señor ₱"]])
        XCTAssertEqual(t16.encodingName, "UTF-16LE")
        // UTF-16BE without BOM
        var be = Data()
        for u in text.utf16 { be.append(UInt8(u >> 8)); be.append(UInt8(u & 0xff)) }
        XCTAssertEqual(try CSVParser.parse(data: be).rows, [["Café", "Señor ₱"]])
        // Windows-1252: é = 0xE9, ñ = 0xF1, € = 0x80
        var cpBytes: [UInt8] = Array("account;note\nCaf".utf8)
        cpBytes.append(0xE9)
        cpBytes.append(contentsOf: Array(";Se".utf8))
        cpBytes.append(0xF1)
        cpBytes.append(contentsOf: Array("or ".utf8))
        cpBytes.append(0x80)
        cpBytes.append(contentsOf: Array("\n".utf8))
        let tcp = try CSVParser.parse(data: Data(cpBytes))
        XCTAssertEqual(tcp.rows, [["Café", "Señor €"]])
        XCTAssertEqual(tcp.encodingName, "Windows-1252")
    }

    func testRejectsBinary() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0xFF, 0xD8])
        XCTAssertThrowsError(try CSVParser.parse(data: png))
    }
}

final class ValueParserTests: XCTestCase {
    let manila = TimeZone(identifier: "Asia/Manila")!

    func testISODates() {
        let d = ValueParsers.parseDate("2026-11-27T10:33:14.516Z", timeZone: manila)
        XCTAssertEqual(d!.timeIntervalSince1970, 1_795_775_594.516, accuracy: 0.0005)
        XCTAssertEqual(ValueParsers.parseDate("2026-11-27T18:33:14+08:00", timeZone: .current)!.timeIntervalSince1970, 1_795_775_594, accuracy: 0.001)
        XCTAssertEqual(ValueParsers.parseDate("2026-11-27T18:33:14+0800", timeZone: .current)!.timeIntervalSince1970, 1_795_775_594, accuracy: 0.001)
        XCTAssertEqual(ValueParsers.parseDate("2026-11-27T05:33:14-05:00", timeZone: .current)!.timeIntervalSince1970, 1_795_775_594, accuracy: 0.001)
        // No zone → interpreted in the given time zone.
        XCTAssertEqual(ValueParsers.parseDate("2026-11-27 18:33:14", timeZone: manila)!.timeIntervalSince1970, 1_795_775_594, accuracy: 0.001)
        XCTAssertEqual(ValueParsers.parseDate("2026-11-27", timeZone: manila)!.timeIntervalSince1970, 1_795_708_800, accuracy: 0.001)
        XCTAssertNil(ValueParsers.parseDate("2026-13-01", timeZone: manila))
        XCTAssertNil(ValueParsers.parseDate("2026-02-30", timeZone: manila))
        XCTAssertNil(ValueParsers.parseDate("yesterday", timeZone: manila))
    }

    func testSlashAndDotDates() {
        let utc = TimeZone(identifier: "UTC")!
        let a = ValueParsers.parseDate("11/27/2026 10:33:14", timeZone: utc, slashOrder: .monthFirst)!
        let b = ValueParsers.parseDate("27/11/2026 10:33:14", timeZone: utc, slashOrder: .dayFirst)!
        let c = ValueParsers.parseDate("27.11.2026 10:33:14", timeZone: utc)!
        let d = ValueParsers.parseDate("11/27/2026 10:33:14 AM", timeZone: utc)!
        XCTAssertEqual(a, b); XCTAssertEqual(b, c); XCTAssertEqual(c, d)
        let pm = ValueParsers.parseDate("11/27/2026 10:33 PM", timeZone: utc)!
        XCTAssertEqual(pm.timeIntervalSince(a), 12 * 3600 - 14, accuracy: 0.001)
        let midnight = ValueParsers.parseDate("11/27/2026 12:00 AM", timeZone: utc)!
        XCTAssertEqual(utc.secondsFromGMT(for: midnight), 0)
        XCTAssertEqual(Calendar(identifier: .gregorian).dateComponents(in: utc, from: midnight).hour, 0)
    }

    func testDecimals() {
        let cases: [(String, String)] = [
            ("858.25", "858.25"), ("-1,234.50", "-1234.5"), ("1.234,50", "1234.5"), ("(45.00)", "-45"),
            ("₱ 1,000", "1000"), ("PHP 12.5", "12.5"), ("12,5", "12.5"), ("1,234,567", "1234567"),
            ("1.234.567", "1234567"), ("+3", "3"), ("45-", "-45"), ("−7.10", "-7.1"), ("0", "0")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(ValueParsers.parseDecimal(input), Decimal(string: expected), input)
        }
        XCTAssertNil(ValueParsers.parseDecimal(""))
        XCTAssertNil(ValueParsers.parseDecimal("abc"))
        XCTAssertNil(ValueParsers.parseDecimal("1-2"))
    }

    func testBools() {
        XCTAssertEqual(ValueParsers.parseBool("true"), true)
        XCTAssertEqual(ValueParsers.parseBool("FALSE"), false)
        XCTAssertEqual(ValueParsers.parseBool(""), false)
        XCTAssertNil(ValueParsers.parseBool("maybe"))
    }
}
