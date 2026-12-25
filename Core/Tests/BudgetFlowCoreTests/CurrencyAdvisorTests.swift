import XCTest
@testable import BudgetFlowCore

final class CurrencyAdvisorTests: XCTestCase {
    let tz = TimeZone(identifier: "Asia/Manila")!
    lazy var clock = DayClock(timeZone: tz)
    let today = CivilDate(year: 2026, month: 11, day: 20).dayNumber

    /// Semi-monthly ₱30,000 pay, ~₱800/day spending, ₱400k opening cash (so bills are already covered).
    func ledger(opening: Double = 400_000, daily: Double = 800, stable: Double = 0) -> (LedgerSnapshot, InsightReport, FinancialReview) {
        var l = MoneyReportTests.Ledger(clock: clock, today: today)
        l.snap.accounts[0].openingBalance = Decimal(opening)
        var rng = MoneyReportTests.SplitMix(s: 9)
        l.baseline(salary: 30_000, daily: daily, rng: &rng)
        if stable > 0 {
            l.snap.accounts.append(FinanceAccount(id: "bn", name: "Binance", kind: .crypto, currency: "PHP"))
            l.snap.settings.cryptoAccountID = "bn"
            l.snap.settings.cryptoHoldings = [CryptoHolding(asset: "USDT", quantity: stable / 58, fromExchange: true)]
            l.snap.settings.cryptoUSDTRate = 58
            l.snap.settings.liquidCryptoAssets = ["USDT"]
        }
        let now = clock.noon(today)
        let r = AnalyticsEngine.report(snapshot: l.snap, scope: .netWorth, now: now)
        return (l.snap, r, ReviewEngine.review(snapshot: l.snap, report: r, budgets: [], today: today, now: now))
    }

    /// USD/PHP path with a daily drift and small noise.
    func fx(drift: Double, days: Int = 200, start: Double = 56, seed: UInt64 = 3) -> [Double] {
        var rng = MoneyReportTests.SplitMix(s: seed)
        var p = start, out: [Double] = []
        for _ in 0..<days { p *= exp(drift + 0.002 * (rng.next() - 0.5)); out.append(p) }
        return out
    }

    /// 90 days of tone around −1, last 7 days shifted.
    func tone(shift: Double) -> [Double] {
        var rng = MoneyReportTests.SplitMix(s: 5)
        return (0..<90).map { i in -1 + 0.4 * (rng.next() - 0.5) + (i >= 83 ? shift : 0) }
    }

    func inputs(drift: Double, shift: Double, premium: Double = 0.002) -> FXInputs {
        let p = fx(drift: drift)
        return FXInputs(usdPHP: p, newsTone: tone(shift: shift), headlines: [Headline(title: "Peso slips", source: "X", link: "", date: nil)],
                        usdtPHP: p.last! * (1 + premium), usdcInUSDT: 1.0)
    }

    func advise(_ x: FXInputs, opening: Double = 400_000, daily: Double = 800, stable: Double = 0) -> CurrencyAdvice {
        let (s, r, v) = ledger(opening: opening, daily: daily, stable: stable)
        return CurrencyAdvisor.advise(x, snapshot: s, report: r, review: v)!
    }

    func testWeakPesoBadNewsLeansDollar() {
        let a = advise(inputs(drift: 0.0004, shift: -1.5))
        XCTAssertGreaterThan(a.share, 0.2)
        XCTAssertGreaterThan(a.stableAmount, 0)
        XCTAssertNotEqual(a.confidence, .low)
        XCTAssertEqual(a.phpAmount + a.stableAmount, a.income, accuracy: 0.01)
        XCTAssertTrue(a.findings.contains { $0.id == "fx.trend" && $0.title.contains("weaker") })
    }

    func testStrongPesoGoodNewsStaysPeso() {
        let a = advise(inputs(drift: -0.0004, shift: 1.5))
        XCTAssertLessThanOrEqual(a.share, 0.1)
        XCTAssertTrue(a.verdict.contains("pesos"))
    }

    func testBillsFirst() {
        let a = advise(inputs(drift: 0.0005, shift: -2), opening: 0, daily: 2_000)
        XCTAssertEqual(a.stableAmount, 0)
        XCTAssertEqual(a.phpAmount, a.income, accuracy: 0.01)
    }

    func testCaps() {
        let x = inputs(drift: 0.002, shift: -3)
        let a = advise(x)
        XCTAssertLessThanOrEqual(a.stableAmount, 0.5 * a.income + 0.01)
        let (s, r, v) = ledger(stable: 300_000)
        let b = CurrencyAdvisor.advise(x, snapshot: s, report: r, review: v)!
        let held = AnalyticsEngine.liquidCryptoDetail(s).value
        XCTAssertGreaterThan(held, 0)
        XCTAssertLessThanOrEqual(held + b.stableAmount, 0.4 * (r.liquid + b.income) + 0.01)
    }

    func testHighPremiumBlocksTilt() {
        let a = advise(inputs(drift: 0.0002, shift: -1, premium: 0.05))
        XCTAssertEqual(a.tilt, 0)
        XCTAssertEqual(a.stableAmount, 0, "no buy when switching costs more than the expected gain")
        XCTAssertTrue(a.findings.contains { $0.id == "fx.cost" })
    }

    func testCoinPick() {
        var x = inputs(drift: 0, shift: 0)
        XCTAssertEqual(advise(x).coin, .usdc, "tie goes to USDC")
        x.apyUSDT = 6; x.apyUSDC = 4
        XCTAssertEqual(advise(x).coin, .usdt)
        x.apyUSDT = 4; x.apyUSDC = 4; x.usdcInUSDT = 0.97
        let d = advise(x)
        XCTAssertEqual(d.coin, .usdt, "depegged USDC loses")
        XCTAssertTrue(d.findings.first { $0.id == "fx.coin" }!.plain.contains("not holding"))
    }

    func testMissingSources() {
        let p = fx(drift: 0.0003)
        let a = advise(FXInputs(usdPHP: p, missing: ["news mood", "headlines"]))
        XCTAssertNotEqual(a.confidence, .high)
        XCTAssertTrue(a.findings.contains { $0.id == "fx.missing" })
        let none = advise(FXInputs(missing: ["exchange rates"]))
        XCTAssertEqual(none.confidence, .low)
        XCTAssertEqual(none.tilt, 0)
    }

    func testReportSectionAndPlainLanguage() {
        let (s, r, v) = ledger()
        let a = CurrencyAdvisor.advise(inputs(drift: 0.0004, shift: -1.5), snapshot: s, report: r, review: v)!
        let rep = MoneyReportEngine.build(snapshot: s, report: r, review: v, budgets: [], forecast: nil, today: today, currency: a)
        XCTAssertTrue(rep.sections.contains { $0.id == "currency" })
        XCTAssertTrue(rep.actions.contains { $0.id == "act.fx" } || a.stableAmount == 0)
        let banned = ["coefficient", "volatility", "z-score", "regression", "stochastic"]
        for f in a.findings {
            let sentences = max(1, f.plain.split(whereSeparator: { ".!?".contains($0) }).count)
            XCTAssertLessThanOrEqual(Double(f.plain.split(separator: " ").count) / Double(sentences), 20, f.id)
            for b in banned { XCTAssertFalse((f.plain + f.because).lowercased().contains(b), "\(b) in \(f.id)") }
        }
        for n in a.signals + a.findings.flatMap(\.numbers) {
            XCTAssertFalse(n.meaning.isEmpty); XCTAssertFalse(n.howCalculated.isEmpty)
            XCTAssertFalse(n.goodRange.isEmpty); XCTAssertFalse(n.yourStatus.isEmpty)
        }
    }

    func testParsers() throws {
        let fr = #"{"amount":1.0,"base":"USD","start_date":"2026-01-02","rates":{"2026-01-05":{"PHP":58.2},"2026-01-02":{"PHP":58.0}}}"#
        XCTAssertEqual(try FXNewsClient.parseFrankfurter(Data(fr.utf8)), [58.0, 58.2])
        let gd = #"{"query_details":{},"timeline":[{"series":"Average Tone","data":[{"date":"20260101T000000Z","value":-1.5},{"date":"20260102T000000Z","value":0.25}]}]}"#
        XCTAssertEqual(try FXNewsClient.parseGDELTTone(Data(gd.utf8)), [-1.5, 0.25])
        let rss = """
        <rss><channel><title>x</title>
        <item><title>Peso hits record low vs dollar &amp; more - Inquirer</title><link>https://ex.com/a</link>
        <pubDate>Mon, 21 Dec 2026 08:00:00 GMT</pubDate><source url="https://inq">Inquirer</source></item>
        <item><title><![CDATA[BSP holds rates]]></title><link>https://ex.com/b</link></item>
        </channel></rss>
        """
        let h = FXNewsClient.parseRSS(Data(rss.utf8))
        XCTAssertEqual(h.count, 2)
        XCTAssertEqual(h[0].title, "Peso hits record low vs dollar & more")
        XCTAssertEqual(h[0].source, "Inquirer")
        XCTAssertNotNil(h[0].date)
        XCTAssertEqual(h[1].title, "BSP holds rates")
        XCTAssertEqual(FXNewsClient.parseEarnAPY(["rows": [["latestAnnualPercentageRate": "0.052"]]]) ?? 0, 5.2, accuracy: 1e-9)
        XCTAssertThrowsError(try FXNewsClient.parseFrankfurter(Data("{}".utf8)))
    }

    func testDisclaimerAndNonPeso() {
        let a = advise(inputs(drift: 0.0004, shift: -1.5))
        XCTAssertTrue(a.findings.first { $0.id == "fx.plan" }!.because.contains(CurrencyAdvice.disclaimer))
        var (s, r, v) = ledger()
        s.settings.referenceCurrency = "USD"
        XCTAssertNil(CurrencyAdvisor.advise(inputs(drift: 0, shift: 0), snapshot: s, report: r, review: v))
    }

    func testShortHistoryIsLowConfidence() {
        let p = Array(fx(drift: 0.0005).suffix(80))
        let a = advise(FXInputs(usdPHP: p, newsTone: tone(shift: -2), usdtPHP: p.last!, usdcInUSDT: 1))
        XCTAssertEqual(a.confidence, .low, "under 90 days of rates")
    }

    func testSampleWalletGetsAdvice() throws {
        let last = CivilDate(year: 2026, month: 11, day: 27)
        let imp = try WalletCSVImporter.importText(SampleWallet.csv(endingOn: last, timeZone: tz), options: WalletImportOptions(timeZone: tz))
        var snap = LedgerSnapshot()
        snap.settings.timeZoneID = "Asia/Manila"
        _ = LedgerMerger.mergeImport(imp, into: &snap, importID: "sample")
        SampleWallet.applySampleOpeningBalances(&snap)
        let now = clock.noon(last.dayNumber)
        let r = AnalyticsEngine.report(snapshot: snap, scope: .netWorth, now: now)
        let v = ReviewEngine.review(snapshot: snap, report: r, budgets: [], today: last.dayNumber, now: now)
        let rates = (0..<200).map { 56 * exp(0.0004 * Double($0)) }
        let tone = (0..<90).map { $0 >= 83 ? -2.5 : -1.0 + 0.1 * sin(Double($0)) }
        let x = FXInputs(usdPHP: rates, newsTone: tone, usdtPHP: rates.last! * 1.002, usdcInUSDT: 1)
        XCTAssertNotNil(CurrencyAdvisor.advise(x, snapshot: snap, report: r, review: v), "UI fixture must produce a card")
    }

    // MARK: 0.33 factors and styles

    func styled(_ style: String, _ x: FXInputs, edit: (inout LedgerSnapshot) -> Void = { _ in }) -> CurrencyAdvice {
        var (s, _, _) = ledger()
        s.settings.currencyRiskStyle = style
        edit(&s)
        let now = clock.noon(today)
        let r = AnalyticsEngine.report(snapshot: s, scope: .netWorth, now: now)
        let v = ReviewEngine.review(snapshot: s, report: r, budgets: [], today: today, now: now)
        return CurrencyAdvisor.advise(x, snapshot: s, report: r, review: v)!
    }

    func leftover(_ a: CurrencyAdvice) -> Double {
        a.steps.first { $0.id == "split" }.map { $0.php + $0.stable } ?? 0
    }

    func testStylesChangeTheLean() {
        let x = inputs(drift: 0.0005, shift: -2)
        let agg = styled("aggressive", x), care = styled("careful", x), bal = styled("balanced", x)
        XCTAssertGreaterThanOrEqual(agg.share, 0.5, "aggressive leans hard with a weak peso")
        XCTAssertLessThanOrEqual(care.share, 0.3)
        XCTAssertGreaterThan(agg.stableAmount, bal.stableAmount)
        XCTAssertGreaterThan(bal.stableAmount, care.stableAmount)
        XCTAssertGreaterThanOrEqual(agg.stableAmount, 0.5 * leftover(agg) - 10, "REQ-02: amount, not only share")
        XCTAssertLessThanOrEqual(care.stableAmount, 0.3 * leftover(care) + 1)
        // Careful stays within 30% even with dollar spending on top.
        let careUSD = styled("careful", x) { s in
            for k in 0..<3 {
                s.transactions.append(LedgerTransaction(id: "u\(k)", accountID: "bank", date: self.clock.noon(self.today - 10 - 30 * k), amount: -500,
                                                        currency: "USD", refAmount: -30_000, category: "Software", source: .manual))
            }
        }
        let lb = careUSD.steps.filter { ["usd", "split"].contains($0.id) }.reduce(0) { $0 + $1.php + $1.stable }
        XCTAssertLessThanOrEqual(careUSD.stableAmount, 0.3 * lb + 1)
    }

    func testInflationAndRateGap() {
        var hi = inputs(drift: 0.0001, shift: 0); hi.inflationPH = 6; hi.inflationUS = 2
        var eq = hi; eq.inflationPH = 3; eq.inflationUS = 2
        XCTAssertGreaterThan(styled("balanced", hi).share, styled("balanced", eq).share)
        let lowYield = styled("balanced", eq) { $0.settings.policyRatePH = 3; $0.settings.policyRateUS = 5 }
        let highYield = styled("balanced", eq) { $0.settings.policyRatePH = 7; $0.settings.policyRateUS = 3 }
        XCTAssertGreaterThan(lowYield.share, highYield.share)
        XCTAssertTrue(highYield.factors.contains { $0.id == "rates" && $0.direction == -1 })
    }

    func testSeason() {
        var firm = inputs(drift: 0.0002, shift: 0); firm.seasonalMove = -0.02; firm.seasonalSwing = 0.01
        var weak = firm; weak.seasonalMove = 0.02
        XCTAssertLessThan(styled("balanced", firm).share, styled("balanced", weak).share)
    }

    func testSwingsShrinkNotFlip() {
        var calm = fx(drift: 0.0005, days: 400)
        var rng = MoneyReportTests.SplitMix(s: 11)
        let n = calm.count
        for i in (n - 30)..<n { calm[i] *= exp(0.02 * (rng.next() - 0.5)) }
        let choppy = FXInputs(usdPHP: calm, newsTone: tone(shift: -2), usdtPHP: calm.last! * 1.001, usdcInUSDT: 1)
        let a = styled("balanced", choppy)
        let calmA = styled("balanced", FXInputs(usdPHP: fx(drift: 0.0005, days: 400), newsTone: tone(shift: -2), usdtPHP: calm.last! * 1.001, usdcInUSDT: 1))
        XCTAssertGreaterThan(a.stableAmount, 0, "direction kept")
        XCTAssertLessThan(a.stableAmount, calmA.stableAmount + 1)
        XCTAssertGreaterThan(a.signals.first { $0.id == "swings" }?.value ?? 0, 1.3)
        XCTAssertGreaterThanOrEqual(a.tilt, 0, "direction unchanged")
        XCTAssertTrue(a.steps.first { $0.id == "split" }?.note.contains("swinging") ?? false)
    }

    func testDollarSpendingHedgedFirst() {
        let x = inputs(drift: 0, shift: 0)
        let a = styled("balanced", x) { s in
            for k in 0..<3 {
                s.transactions.append(LedgerTransaction(id: "usd\(k)", accountID: "bank", date: self.clock.noon(self.today - 10 - 30 * k), amount: -50,
                                                        currency: "USD", refAmount: -3_000, category: "Software", source: .manual))
            }
        }
        XCTAssertEqual(a.steps.first { $0.id == "usd" }?.stable ?? 0, 3_000, accuracy: 1)
        XCTAssertGreaterThanOrEqual(a.stableAmount, 3_000)
    }

    func testShortHorizonCostlyRoundTripNoBuy() {
        let x = inputs(drift: 0.0002, shift: -1, premium: 0.01)
        let a = advise(x, opening: 0, daily: 1_950)
        XCTAssertEqual(a.stableAmount, 0)
        XCTAssertTrue(a.factors.contains { $0.id == "horizon" && $0.direction == -1 })
    }

    func testStepsAddUp() {
        for style in ["careful", "balanced", "aggressive"] {
            for drift in [-0.0004, 0.0, 0.0006] {
                let a = styled(style, inputs(drift: drift, shift: drift > 0 ? -2 : 1))
                let php = a.steps.reduce(0) { $0 + $1.php }, st = a.steps.reduce(0) { $0 + $1.stable }
                XCTAssertEqual(php + st, a.income, accuracy: 0.5, "\(style) \(drift)")
                XCTAssertEqual(st, a.stableAmount, accuracy: 0.5, "\(style) \(drift)")
            }
        }
    }

    func testWorldBankAndSeasonParsers() throws {
        let wb = #"[{"page":1},[{"countryiso3code":"PHL","date":"2025","value":1.66},{"countryiso3code":"USA","date":"2025","value":2.9},{"countryiso3code":"PHL","date":"2024","value":3.2}]]"#
        let v = try FXNewsClient.parseWorldBank(Data(wb.utf8))
        XCTAssertEqual(v["PHL"] ?? 0, 1.66, accuracy: 1e-9)
        XCTAssertEqual(v["USA"] ?? 0, 2.9, accuracy: 1e-9)
        XCTAssertThrowsError(try FXNewsClient.parseWorldBank(Data("{}".utf8)))
        // 11 years of daily rates where the dollar always rises 1% over each 30-day stretch from Dec 25.
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        let now = f.date(from: "2026-12-25")!
        var dated: [(String, Double)] = []
        for d in stride(from: -4_100, through: 0, by: 1) {
            let day = now.addingTimeInterval(Double(d) * 86_400)
            dated.append((f.string(from: day), 50 * exp(0.01 / 30 * Double(d))))
        }
        let s = try XCTUnwrap(FXNewsClient.seasonal(dated, now: now))
        XCTAssertEqual(s.move, 0.01, accuracy: 0.001)
    }

    func testNoIncomeNoAdvice() {
        let l = MoneyReportTests.Ledger(clock: clock, today: today)
        let now = clock.noon(today)
        let r = AnalyticsEngine.report(snapshot: l.snap, scope: .netWorth, now: now)
        XCTAssertNil(CurrencyAdvisor.advise(inputs(drift: 0, shift: 0), snapshot: l.snap, report: r, review: nil))
    }
}
