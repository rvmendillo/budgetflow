import XCTest
@testable import BudgetFlowCore

final class SHA256Tests: XCTestCase {
    func testKnownVectors() {
        XCTAssertEqual(SHA256Digest.hex(string: ""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256Digest.hex(string: "abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256Digest.hex(string: "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        // 64-byte boundary and multi-block input.
        XCTAssertEqual(SHA256Digest.hex(string: String(repeating: "a", count: 64)),
                       "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb")
        XCTAssertEqual(SHA256Digest.hex(string: String(repeating: "a", count: 1000)),
                       "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    func testDataAndStringAgree() {
        let s = "BudgetFlow ₱ 1,234.56 ñ"
        XCTAssertEqual(SHA256Digest.hex(Data(s.utf8)), SHA256Digest.hex(string: s))
    }
}

final class CivilDateTests: XCTestCase {
    func testRoundTripAndWeekday() {
        for z in stride(from: -800_000, through: 800_000, by: 997) {
            XCTAssertEqual(CivilDate(dayNumber: z).dayNumber, z)
        }
        XCTAssertEqual(CivilDate(year: 1970, month: 1, day: 1).dayNumber, 0)
        XCTAssertEqual(CivilDate(year: 2000, month: 3, day: 1).dayNumber, 11_017)
        XCTAssertEqual(CivilDate(year: 2026, month: 11, day: 28).weekday, 7) // Saturday
        XCTAssertEqual(CivilDate(year: 2026, month: 11, day: 23).weekday, 2) // Monday
        XCTAssertEqual(CivilDate(year: 2024, month: 2, day: 29).adding(days: 1), CivilDate(year: 2024, month: 3, day: 1))
    }

    func testMonthArithmeticClamps() {
        XCTAssertEqual(CivilDate(year: 2024, month: 1, day: 31).adding(months: 1), CivilDate(year: 2024, month: 2, day: 29))
        XCTAssertEqual(CivilDate(year: 2025, month: 1, day: 31).adding(months: 1), CivilDate(year: 2025, month: 2, day: 28))
        XCTAssertEqual(CivilDate(year: 2025, month: 12, day: 15).adding(months: 1), CivilDate(year: 2026, month: 1, day: 15))
        XCTAssertEqual(CivilDate(year: 2025, month: 1, day: 15).adding(months: -1), CivilDate(year: 2024, month: 12, day: 15))
        XCTAssertEqual(CivilDate(year: 2025, month: 3, day: 10).adding(months: -14), CivilDate(year: 2024, month: 1, day: 10))
    }

    func testDayClockUsesTimeZone() {
        let manila = DayClock(timeZone: TimeZone(identifier: "Asia/Manila")!)
        // 2026-11-26T22:10:00Z is already Nov 27 in Manila (+08:00).
        let instant = Date(timeIntervalSince1970: 1_795_731_000)
        XCTAssertEqual(manila.civil(for: instant), CivilDate(year: 2026, month: 11, day: 27))
        let utc = DayClock(timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(utc.civil(for: instant), CivilDate(year: 2026, month: 11, day: 26))
        XCTAssertEqual(manila.dayNumber(for: manila.startOfDay(20_000)), 20_000)
        XCTAssertEqual(manila.dayNumber(for: manila.noon(20_000)), 20_000)
    }

    func testISOParsing() {
        XCTAssertEqual(CivilDate(iso: "2026-02-28"), CivilDate(year: 2026, month: 2, day: 28))
        XCTAssertNil(CivilDate(iso: "2026-02-30"))
        XCTAssertNil(CivilDate(iso: "garbage"))
    }
}

final class StatsTests: XCTestCase {
    func testBasics() {
        let xs: [Double] = [1, 2, 3, 4, 100]
        XCTAssertEqual(Stats.mean(xs), 22, accuracy: 1e-12)
        XCTAssertEqual(Stats.median(xs), 3)
        XCTAssertEqual(Stats.mad(xs), 1)
        XCTAssertEqual(Stats.quantile([1, 2, 3, 4], 0.25), 1.75, accuracy: 1e-12)
        XCTAssertEqual(Stats.variance([2, 4, 4, 4, 5, 5, 7, 9]), 32.0 / 7.0, accuracy: 1e-12)
        XCTAssertEqual(Stats.sum(Array(repeating: 0.1, count: 10)), 1.0, accuracy: 1e-15)
        XCTAssertEqual(Stats.winsorize([0, 1, 2, 3, 1000], lower: 0, upper: 0.75), [0, 1, 2, 3, 3])
    }

    func testLinearFit() {
        let x: [Double] = [0, 1, 2, 3, 4]
        let y = x.map { 2 + 3 * $0 }
        let fit = Stats.linearFit(x: x, y: y)
        XCTAssertEqual(fit.slope, 3, accuracy: 1e-12)
        XCTAssertEqual(fit.intercept, 2, accuracy: 1e-12)
        XCTAssertEqual(fit.rSquared, 1, accuracy: 1e-12)
    }

    func testSeededGeneratorIsDeterministicAndUniform() {
        var a = SeededGenerator(seed: 7), b = SeededGenerator(seed: 7)
        for _ in 0..<100 { XCTAssertEqual(a.next(), b.next()) }
        var g = SeededGenerator(seed: 1)
        let draws = (0..<20_000).map { _ in g.nextUnit() }
        XCTAssertEqual(Stats.mean(draws), 0.5, accuracy: 0.01)
        XCTAssertTrue(draws.allSatisfy { $0 >= 0 && $0 < 1 })
    }

    func testWeightedSampler() {
        var g = SeededGenerator(seed: 3)
        let sampler = WeightedSampler(weights: [1, 0, 3])
        var counts = [0, 0, 0]
        for _ in 0..<40_000 { counts[sampler.sample(&g)] += 1 }
        XCTAssertEqual(counts[1], 0)
        XCTAssertEqual(Double(counts[2]) / Double(counts[0]), 3, accuracy: 0.15)
    }

    func testDecimalHelpers() {
        XCTAssertEqual(Decimal(string: "2.345")!.rounded(scale: 2), Decimal(string: "2.35")!)
        XCTAssertEqual(Decimal(string: "-2.345")!.rounded(scale: 2), Decimal(string: "-2.35")!)
        XCTAssertEqual(Decimal(string: "642.75")!.doubleValue, 642.75)
    }
}
