import Foundation

/// How to split the next income between pesos and a dollar stablecoin, and which stablecoin.
public struct CurrencyAdvice: Sendable {
    public enum Coin: String, Sendable { case usdt = "USDT", usdc = "USDC" }

    public var verdict: String
    public var income: Double
    public var phpAmount: Double
    public var stableAmount: Double
    public var coin: Coin
    /// Stablecoin share of the money left after bills (0…0.5).
    public var share: Double
    /// −1 (favour pesos) … +1 (favour dollars).
    public var tilt: Double
    public var confidence: MoneyReport.Confidence
    public var signals: [ExplainedNumber]
    public var findings: [MoneyReport.Finding]
    public var headlines: [Headline]
    public var missing: [String]
    public var asOf: Date
    public var expectedMonthlyProtection: Double
    public static let disclaimer = "Guidance only, not financial advice."
}

public enum CurrencyAdvisor {
    struct Signals {
        var trendZ: Double?
        var momentumZ: Double?
        var newsZ: Double?
        var drift90: Double?
        var change90: Double?
        var vol: Double?
        var premium: Double?
    }

    static func signals(_ x: FXInputs) -> Signals {
        var s = Signals()
        let c = x.usdPHP.filter { $0 > 0 }
        if c.count >= 90 {
            let l = c.suffix(91).map { Foundation.log($0) }
            let r = zip(l.dropFirst(), l).map { $0 - $1 }
            let sd = max(Stats.standardDeviation(r), 1e-5)
            // Least-squares slope per day over the last 90 days.
            let n = Double(l.count), xs = (0..<l.count).map(Double.init)
            let mx = Stats.mean(xs), my = Stats.mean(Array(l))
            let slope = zip(xs, l).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / max(xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }, 1)
            s.drift90 = slope * 90
            s.trendZ = max(-3, min(3, slope * 90 / (sd * (n - 1).squareRoot())))
            s.change90 = c.last! / c[c.count - min(c.count, 91)] - 1
            if c.count >= 31 { s.momentumZ = max(-3, min(3, (Foundation.log(c.last!) - Foundation.log(c[c.count - 31])) / (sd * 30.0.squareRoot()))) }
            s.vol = sd * 252.0.squareRoot()
            if let u = x.usdtPHP, u > 0 { s.premium = u / c.last! - 1 }
        }
        let t = x.newsTone
        if t.count >= 30 {
            // Baseline excludes the recent week so the comparison is not diluted.
            let base = Array(t.dropLast(7).suffix(83)), recent = Array(t.suffix(7))
            let sd = max(Stats.standardDeviation(base), 0.1)
            // Worse news about the peso than usual favours dollars, so the sign is flipped.
            s.newsZ = max(-3, min(3, -(Stats.mean(recent) - Stats.mean(base)) / sd))
        }
        return s
    }

    public static func advise(_ x: FXInputs, snapshot: LedgerSnapshot, report: InsightReport, review: FinancialReview?) -> CurrencyAdvice? {
        // Peso advice only makes sense for peso earners.
        guard snapshot.settings.referenceCurrency.uppercased() == "PHP" else { return nil }
        let sym = PlainFormat.symbol(for: snapshot.settings.referenceCurrency)
        func m(_ v: Double) -> String { PlainFormat.money(v, symbol: sym) }
        func pct(_ v: Double) -> String { PlainFormat.percent(v) }
        func pct1(_ v: Double) -> String { String(format: "%.1f%%", v * 100) }

        // Next income: the biggest regular income, else the usual month.
        let pay = report.recurring.filter { $0.direction > 0 && $0.lastDay > report.lastDay - 75 }
            .max { $0.typicalAmount * 30.44 / $0.cadence.approximateDays < $1.typicalAmount * 30.44 / $1.cadence.approximateDays }
        let income = pay?.typicalAmount ?? (review?.averageMonthlyIncome ?? report.last30Income)
        guard income > 0 else { return nil }
        let monthlyExpense = review?.averageMonthlyExpense ?? report.last30Expense
        let bills30 = review?.upcoming.filter { $0.amount < 0 }.reduce(0) { $0 - $1.amount } ?? 0
        let need30 = max(monthlyExpense, bills30)
        let stableHeld = AnalyticsEngine.liquidCryptoDetail(snapshot).value
        let liquidPHP = max(0, report.liquid - stableHeld)
        let phpFloor = 1.5 * monthlyExpense

        // Signals and tilt.
        let s = signals(x)
        let raw = 0.4 * (s.trendZ ?? 0) + 0.2 * (s.momentumZ ?? 0) + 0.3 * (s.newsZ ?? 0)
        var tilt = max(-1, min(1, raw / 1.5))
        let cost = abs(s.premium ?? 0) + 0.002
        let gain = max(0, s.drift90 ?? 0)
        var costBlocked = false
        if tilt > 0 && cost >= gain { tilt = 0; costBlocked = true }
        let base = cost > 0.01 ? 0.1 : 0.2
        // When switching costs more than it is likely to gain, advise no stablecoin buy at all.
        let share = costBlocked ? 0 : max(0, min(0.5, base + 0.3 * tilt))

        // Allocation: PHP first for the next 30 days and the peso part of the safety fund.
        let shortfall = max(0, need30 + phpFloor - liquidPHP)
        let phpFirst = min(income, shortfall)
        var stable = (income - phpFirst) * share
        stable = min(stable, 0.5 * income, max(0, 0.4 * (report.liquid + income) - stableHeld))
        stable = max(0, (stable / 10).rounded(.down) * 10)
        let php = income - stable

        // Coin pick.
        let premiumPts = 100 * abs(s.premium ?? 0)
        let usdcGap = abs((x.usdcInUSDT ?? 1) - 1)
        let scoreT = (x.apyUSDT ?? 0) - premiumPts
        let scoreC = (x.apyUSDC ?? 0) - premiumPts - 100 * usdcGap
        let coin: CurrencyAdvice.Coin = scoreT > scoreC + 0.25 ? .usdt : .usdc

        // Confidence.
        let sources = [x.usdPHP.count >= 90, x.newsTone.count >= 30, x.usdtPHP != nil, x.usdcInUSDT != nil].filter { $0 }.count
        let agree = (s.trendZ ?? 0) * (s.newsZ ?? 0) > 0
        let confidence: MoneyReport.Confidence = s.trendZ == nil ? .low : (sources >= 3 && agree && abs(raw) > 0.5) ? .high : .medium

        // Explained numbers.
        var signals: [ExplainedNumber] = []
        if let last = x.usdPHP.last {
            signals.append(NumberGlossary.explain("usdphp", value: last, display: String(format: "%@%.2f", sym, last),
                how: "The official rate for 1 US dollar, from the European Central Bank's daily reference rates.",
                status: s.change90.map { "It moved \(pct1($0)) in 90 days." } ?? "Not enough history yet."))
        }
        if let t = s.trendZ {
            signals.append(NumberGlossary.explain("pesoTrend", value: t, display: t > 0.5 ? "Peso weaker" : t < -0.5 ? "Peso stronger" : "Steady",
                how: "The 90-day direction of the dollar's price in pesos, compared with its usual daily wiggle.",
                status: t > 0.5 ? "The dollar has been getting more expensive." : t < -0.5 ? "The dollar has been getting cheaper." : "No clear direction."))
        }
        if let n = s.newsZ {
            signals.append(NumberGlossary.explain("newsMood", value: n, display: n > 0.5 ? "Worse than usual" : n < -0.5 ? "Better than usual" : "Normal",
                how: "The average tone of peso and dollar news in the last 7 days, compared with the last 90 days.",
                status: n > 0.5 ? "News about the peso is gloomier than normal." : n < -0.5 ? "News about the peso is brighter than normal." : "Nothing unusual in the news."))
        }
        if let p = s.premium {
            signals.append(NumberGlossary.explain("switchCost", value: cost, display: pct1(cost),
                how: "USDT costs \(m(x.usdtPHP ?? 0)) against the official \(String(format: "%.2f", x.usdPHP.last ?? 0)). That gap (\(pct1(p))) plus about 0.2% in fees.",
                status: cost > 0.01 ? "Expensive. Converting eats into any gain." : "Cheap enough."))
        }
        signals.append(NumberGlossary.explain("stableShare", value: share, display: pct(share),
            how: "Start at \(pct(base)). Add or remove up to 30 points based on the price trend, recent change and news.",
            status: "Applied to the \(m(income - phpFirst)) left after bills and your peso safety cash."))

        // Findings.
        var findings: [MoneyReport.Finding] = []
        let plan = stable > 0
            ? "Keep \(m(php)) in pesos and put \(m(stable)) into \(coin.rawValue)."
            : "Keep all \(m(income)) in pesos this time."
        let why = costBlocked
            ? "Switching costs more than the dollar is likely to gain. \(CurrencyAdvice.disclaimer)"
            : phpFirst >= income
            ? "Your bills and peso safety cash need the whole amount first."
            : "\(m(phpFirst)) covers your next 30 days and peso safety cash. The rest is split \(pct(1 - share)) pesos, \(pct(share)) dollars. \(CurrencyAdvice.disclaimer)"
        findings.append(.init(id: "fx.plan", tone: .neutral, title: "Your next pay of \(m(income))", plain: plan, because: why,
                              confidence: confidence, numbers: signals.filter { $0.id == "stableShare" }))
        if let ch = s.change90, let t = s.trendZ {
            let first = x.usdPHP[max(0, x.usdPHP.count - 91)], last = x.usdPHP.last!
            findings.append(.init(id: "fx.trend", tone: t > 0.5 ? .watch : .neutral,
                                  title: t > 0.5 ? "The peso has been getting weaker" : t < -0.5 ? "The peso has been getting stronger" : "The peso has been steady",
                                  plain: "One dollar went from \(String(format: "%@%.2f", sym, first)) to \(String(format: "%@%.2f", sym, last)) in 90 days.",
                                  because: "That is a \(pct1(abs(ch))) \(ch >= 0 ? "rise" : "fall") in the dollar's price.",
                                  confidence: .high, numbers: signals.filter { $0.id == "usdphp" || $0.id == "pesoTrend" }))
        }
        if let n = s.newsZ {
            findings.append(.init(id: "fx.news", tone: n > 0.5 ? .watch : .neutral,
                                  title: n > 0.5 ? "Peso news is gloomier than usual" : n < -0.5 ? "Peso news is brighter than usual" : "Peso news is normal",
                                  plain: x.headlines.first.map { "Latest: \"\($0.title)\"." } ?? "We read the tone of recent news about the peso.",
                                  because: "News mood can move the rate, but it is noisy. It counts for less than the price trend.",
                                  confidence: .medium, numbers: signals.filter { $0.id == "newsMood" }))
        }
        if costBlocked {
            findings.append(.init(id: "fx.cost", tone: .watch, title: "Switching costs too much right now",
                                  plain: "Converting would cost \(pct1(cost)). That is more than the dollar is likely to gain.",
                                  because: "We only lean toward dollars when the expected gain beats the cost.",
                                  confidence: .medium, numbers: signals.filter { $0.id == "switchCost" }))
        }
        let coinWhy: String
        let apyT = x.apyUSDT ?? 0, apyC = x.apyUSDC ?? 0
        if coin == .usdt && usdcGap > 0.002 && apyT <= apyC + 0.25 {
            coinWhy = "USDC is not holding its one-dollar value right now, so USDT is safer."
        } else if coin == .usdt {
            coinWhy = "USDT earns more on Binance right now (\(String(format: "%.1f", apyT))% a year against \(String(format: "%.1f", apyC))%)."
        } else if apyC > apyT + 0.25 {
            coinWhy = "USDC earns more on Binance right now (\(String(format: "%.1f", apyC))% a year)."
        } else {
            coinWhy = "Both are close. USDC publishes monthly checks of its reserves. USDT is easier to sell for pesos on Binance P2P."
        }
        findings.append(.init(id: "fx.coin", tone: .neutral, title: "Use \(coin.rawValue)", plain: coinWhy,
                              because: usdcGap > 0.002 ? "USDC is \(pct1(usdcGap)) away from one dollar, which counts against it." : "Both are holding their one-dollar value.",
                              confidence: x.apyUSDT == nil ? .low : .medium,
                              numbers: x.apyUSDT == nil ? [] : [NumberGlossary.explain("stableAPY", value: x.apyUSDT ?? 0,
                                  display: String(format: "USDT %.1f%% · USDC %.1f%%", x.apyUSDT ?? 0, x.apyUSDC ?? 0),
                                  how: "Binance Simple Earn flexible rates, read with your own key.", status: "Rates change daily.")]))
        if !x.missing.isEmpty {
            findings.append(.init(id: "fx.missing", tone: .neutral, title: "Some market data was not available",
                                  plain: "We could not load: \(x.missing.joined(separator: ", ")). The advice is less certain.",
                                  because: "Each source is checked on its own.", confidence: .high, numbers: []))
        }

        let lean = tilt > 0.2 ? "The peso looks weaker, so a little more in dollars makes sense." :
                   tilt < -0.2 ? "The peso looks firm, so pesos are fine." : "No strong signal either way."
        let verdict = (stable > 0 ? "Keep \(m(php)) in pesos and \(m(stable)) in \(coin.rawValue)." : "Keep your next pay in pesos.") + " " + lean
        let protection = stable * max(gain / 3, 0.001)

        return CurrencyAdvice(verdict: verdict, income: income, phpAmount: php, stableAmount: stable, coin: coin, share: share,
                              tilt: tilt, confidence: confidence, signals: signals, findings: findings, headlines: x.headlines,
                              missing: x.missing, asOf: x.fetchedAt, expectedMonthlyProtection: protection)
    }
}
