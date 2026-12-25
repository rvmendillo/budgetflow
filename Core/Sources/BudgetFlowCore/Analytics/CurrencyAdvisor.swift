import Foundation

/// How much risk the user wants in the pay split.
public enum CurrencyRiskStyle: String, CaseIterable, Sendable {
    case careful, balanced, aggressive

    public init(setting: String?) { self = CurrencyRiskStyle(rawValue: setting ?? "") ?? .balanced }

    public var title: String {
        switch self {
        case .careful: return "Careful"
        case .balanced: return "Balanced"
        case .aggressive: return "Aggressive"
        }
    }
    public var summary: String {
        switch self {
        case .careful: return "Mostly pesos. At most 30% of what's left after bills goes to dollars."
        case .balanced: return "Leans with the signals. Up to 60% of what's left after bills."
        case .aggressive: return "Follows the signals hard. Up to 80% of what's left after bills."
        }
    }
    /// Starting dollar share of the leftover.
    var base: Double { switch self { case .careful: 0.10; case .balanced: 0.20; case .aggressive: 0.30 } }
    /// How far the signals can move the share (± this much).
    var range: Double { switch self { case .careful: 0.20; case .balanced: 0.40; case .aggressive: 0.50 } }
    var maxShare: Double { switch self { case .careful: 0.30; case .balanced: 0.60; case .aggressive: 0.80 } }
    var payCap: Double { switch self { case .aggressive: 0.70; default: 0.50 } }
    var cashCap: Double { switch self { case .aggressive: 0.60; default: 0.40 } }
    /// Months of spending kept in pesos as safety cash.
    var floorMonths: Double { switch self { case .careful: 1.5; case .balanced: 1.0; case .aggressive: 0.5 } }
}

/// How to split the next income between pesos and a dollar stablecoin, and which stablecoin.
public struct CurrencyAdvice: Sendable {
    public enum Coin: String, Sendable { case usdt = "USDT", usdc = "USDC" }

    /// One input to the decision, for the "What we looked at" list.
    public struct Factor: Identifiable, Sendable {
        public var id: String
        public var name: String
        /// +1 favours dollars, −1 favours pesos, 0 neutral; nil when the data was missing.
        public var direction: Int?
        public var weight: Double
        public var note: String
        public var number: ExplainedNumber?
    }

    /// One line of the split: pay → bills → floor → dollar spending → share → cap.
    public struct Step: Identifiable, Sendable {
        public var id: String
        public var label: String
        public var php: Double
        public var stable: Double
        public var note: String
    }

    public var verdict: String
    public var income: Double
    public var phpAmount: Double
    public var stableAmount: Double
    public var coin: Coin
    /// Stablecoin share of the money left after bills.
    public var share: Double
    /// −1 (favour pesos) … +1 (favour dollars).
    public var tilt: Double
    public var style: CurrencyRiskStyle
    public var confidence: MoneyReport.Confidence
    public var signals: [ExplainedNumber]
    public var factors: [Factor]
    public var steps: [Step]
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
        var inflationZ: Double?
        var rateZ: Double?
        var seasonZ: Double?
        var swingRatio: Double?
        var realGap: Double?
        var drift90: Double?
        var change90: Double?
        var premium: Double?
    }

    static let weights: [String: Double] = ["trend": 0.30, "momentum": 0.15, "news": 0.20, "inflation": 0.10, "rates": 0.10, "season": 0.15]

    static func signals(_ x: FXInputs, settings: LedgerSettings) -> Signals {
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
            if let u = x.usdtPHP, u > 0 { s.premium = u / c.last! - 1 }
            // Swings: last 30 days against the median of 30-day windows over the past year.
            let all = c.suffix(366).map { Foundation.log($0) }
            let rets = zip(all.dropFirst(), all).map { $0 - $1 }
            if rets.count >= 120 {
                let recent = Stats.standardDeviation(Array(rets.suffix(30)))
                let windows = stride(from: 0, through: rets.count - 30, by: 10).map { Stats.standardDeviation(Array(rets[$0..<($0 + 30)])) }
                let typical = Stats.median(windows)
                if typical > 0 { s.swingRatio = recent / typical }
            }
        }
        let t = x.newsTone
        if t.count >= 30 {
            // Baseline excludes the recent week so the comparison is not diluted.
            let base = Array(t.dropLast(7).suffix(83)), recent = Array(t.suffix(7))
            let sd = max(Stats.standardDeviation(base), 0.1)
            // Worse news about the peso than usual favours dollars, so the sign is flipped.
            s.newsZ = max(-3, min(3, -(Stats.mean(recent) - Stats.mean(base)) / sd))
        }
        if let ph = x.inflationPH, let us = x.inflationUS {
            // Peso inflation a point above the US is normal; more than that erodes the peso.
            s.inflationZ = max(-2, min(2, (ph - us - 1) / 2))
            if let rp = settings.policyRatePH, let ru = settings.policyRateUS {
                let gap = (rp - ph) - (ru - us)
                s.realGap = gap
                // A higher real return on pesos favours pesos.
                s.rateZ = max(-2, min(2, -gap / 2))
            }
        }
        if let mv = x.seasonalMove, let sw = x.seasonalSwing, sw > 0 { s.seasonZ = max(-2, min(2, mv / sw)) }
        return s
    }

    public static func advise(_ x: FXInputs, snapshot: LedgerSnapshot, report: InsightReport, review: FinancialReview?) -> CurrencyAdvice? {
        // Peso advice only makes sense for peso earners.
        guard snapshot.settings.referenceCurrency.uppercased() == "PHP" else { return nil }
        let style = CurrencyRiskStyle(setting: snapshot.settings.currencyRiskStyle)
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
        let phpFloor = style.floorMonths * monthlyExpense

        // The user's own dollar (or other foreign) spending over the last 90 days, per month.
        let clock = DayClock(timeZone: snapshot.settings.timeZone)
        let ref = snapshot.settings.referenceCurrency.uppercased()
        let firstDay = snapshot.transactions.map { clock.dayNumber(for: $0.date) }.min() ?? report.lastDay
        let historyMonths = max(1, min(3, Double(report.lastDay - firstDay + 1) / 30))
        let usdMonthly = snapshot.transactions.filter { t in
            !t.isTransfer && t.currency.uppercased() != ref && t.refAmount < 0 && clock.dayNumber(for: t.date) > report.lastDay - 90
        }.reduce(0.0) { $0 - NSDecimalNumber(decimal: $1.refAmount).doubleValue } / historyMonths

        // Signals and tilt.
        let s = signals(x, settings: snapshot.settings)
        let parts: [(String, Double?)] = [("trend", s.trendZ), ("momentum", s.momentumZ), ("news", s.newsZ),
                                          ("inflation", s.inflationZ), ("rates", s.rateZ), ("season", s.seasonZ)]
        let raw = parts.reduce(0) { $0 + (weights[$1.0] ?? 0) * ($1.1 ?? 0) }
        var tilt = max(-1, min(1, raw))
        // Round trip: buy at the premium, later sell back at about the same gap, plus fees both ways.
        let roundTrip = 2 * abs(s.premium ?? 0) + 0.004
        let monthsCovered = monthlyExpense > 0 ? liquidPHP / monthlyExpense : 12
        let shortHorizon = monthsCovered < 1
        let cost = roundTrip * (shortHorizon ? 2 : 1)
        let gain = max(0, s.drift90 ?? 0) + max(0, s.seasonZ ?? 0) * (x.seasonalSwing ?? 0)
        var costBlocked = false
        if tilt > 0 && cost >= gain { tilt = 0; costBlocked = true }
        let share = costBlocked ? 0 : max(0, min(style.maxShare, style.base + style.range * tilt))

        // Allocation steps.
        var steps: [CurrencyAdvice.Step] = []
        let billsPart = min(income, max(0, need30 - liquidPHP))
        steps.append(.init(id: "bills", label: "Bills and spending for 30 days", php: billsPart, stable: 0,
                           note: billsPart == 0 ? "Already covered by the pesos you hold." : "Not yet covered by the pesos you hold."))
        let floorPart = min(income - billsPart, max(0, need30 + phpFloor - liquidPHP - billsPart))
        steps.append(.init(id: "floor", label: "Peso safety cash (\(style.floorMonths == 1 ? "1 month" : String(format: "%g months", style.floorMonths)))", php: floorPart, stable: 0,
                           note: floorPart == 0 ? "Already in place." : "Topping it up first."))
        var left = income - billsPart - floorPart
        let leftBefore = left
        // The style's maximum applies to everything that leaves pesos, dollar spending included.
        let styleRoom = style.maxShare * leftBefore
        let hedge = costBlocked ? 0 : min(left, usdMonthly, styleRoom)
        if usdMonthly > 0 {
            steps.append(.init(id: "usd", label: "Your dollar spending", php: 0, stable: hedge,
                               note: hedge > 0 ? "You spend about \(m(usdMonthly)) a month in foreign currency. Holding dollars for it avoids converting twice." : "Skipped because switching costs too much right now."))
        }
        left -= hedge
        // Swings: shrink the size of the signal-driven part, keep the direction. Dollar spending is not cut.
        var swingCut = 1.0
        if let r = s.swingRatio, r > 1.3 { swingCut = max(0.6, 1 / r) }
        let rawSplit = min(left * share, max(0, styleRoom - hedge))
        var split = rawSplit * swingCut
        steps.append(.init(id: "split", label: "Split the rest: \(pct(share)) dollars", php: left - split, stable: split,
                           note: "\(style.title) style starts at \(pct(style.base)) and moves up to \(Int(style.range * 100)) points with the signals." +
                                 (swingCut < 1 ? " The rate is swinging \(String(format: "%.1f", s.swingRatio ?? 1))× more than usual, so we hold back some." : "")))
        var stable = hedge + split
        // Caps, then round down to ₱10.
        let capped = min(stable, style.payCap * income, max(0, style.cashCap * (report.liquid + income) - stableHeld))
        let final = max(0, (capped / 10).rounded(.down) * 10)
        if final < stable {
            let why: String
            if stable - capped < 0.5 { why = "Rounded down to the nearest \(m(10))." }
            else if capped >= style.payCap * income - 0.5 { why = "At most \(pct(style.payCap)) of a pay goes to dollars." }
            else { why = "You already hold \(m(stableHeld)) in stablecoins. Dollars stay at most \(pct(style.cashCap)) of your ready cash." }
            steps.append(.init(id: stable - capped < 0.5 ? "round" : "cap", label: stable - capped < 0.5 ? "Rounding" : "Limit",
                               php: stable - final, stable: final - stable, note: why))
        }
        stable = final
        split = stable - hedge
        let php = income - stable

        // Coin pick.
        let premiumPts = 100 * abs(s.premium ?? 0)
        let usdcGap = abs((x.usdcInUSDT ?? 1) - 1)
        let scoreT = (x.apyUSDT ?? 0) - premiumPts
        let scoreC = (x.apyUSDC ?? 0) - premiumPts - 100 * usdcGap
        let coin: CurrencyAdvice.Coin = scoreT > scoreC + 0.25 ? .usdt : .usdc

        // Confidence.
        let sources = [x.usdPHP.count >= 90, x.newsTone.count >= 30, x.usdtPHP != nil, x.usdcInUSDT != nil,
                       x.inflationPH != nil, x.seasonalMove != nil].filter { $0 }.count
        let agree = (s.trendZ ?? 0) * (s.newsZ ?? 0) > 0
        let confidence: MoneyReport.Confidence = s.trendZ == nil ? .low : (sources >= 4 && agree && abs(raw) > 0.4) ? .high : .medium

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
                how: "The average tone of peso and dollar news in the last 7 days, compared with the weeks before.",
                status: n > 0.5 ? "News about the peso is gloomier than normal." : n < -0.5 ? "News about the peso is brighter than normal." : "Nothing unusual in the news."))
        }
        if let ph = x.inflationPH, let us = x.inflationUS {
            signals.append(NumberGlossary.explain("inflationGap", value: ph - us, display: String(format: "PH %.1f%% · US %.1f%%", ph, us),
                how: "Yearly consumer-price inflation from the World Bank, latest year.",
                status: ph - us > 2 ? "Prices rise faster here, which wears down the peso." : ph - us < 0 ? "Prices rise slower here, which helps the peso." : "A normal gap."))
        }
        if let g = s.realGap {
            signals.append(NumberGlossary.explain("rateGap", value: g, display: String(format: "%+.1f pts", g),
                how: "(BSP rate − PH inflation) − (Fed rate − US inflation), using the rates you entered\(snapshot.settings.policyRatesDate.map { " on \(CivilDate(dayNumber: clock.dayNumber(for: $0)).iso)" } ?? "").",
                status: g > 1 ? "Pesos earn more after inflation. That supports the peso." : g < -1 ? "Dollars earn more after inflation." : "About even."))
        }
        if let z = s.seasonZ, let mv = x.seasonalMove {
            signals.append(NumberGlossary.explain("season", value: mv, display: String(format: "%+.1f%%", mv * 100),
                how: "How much the dollar usually moved against the peso in the next 30 days, averaged over the last 10 years.",
                status: z > 0.5 ? "The peso usually weakens around now." : z < -0.5 ? "The peso usually firms around now, often from year-end remittances." : "No strong pattern for this time of year."))
        }
        if let r = s.swingRatio {
            signals.append(NumberGlossary.explain("swings", value: r, display: String(format: "%.1f× usual", r),
                how: "How much the rate moved day to day in the last 30 days, compared with a normal month this past year.",
                status: r > 1.3 ? "Choppy. We hold back part of the dollar amount." : "Calm enough."))
        }
        if s.premium != nil {
            signals.append(NumberGlossary.explain("switchCost", value: cost, display: pct1(cost),
                how: "Buying USDT costs \(m(x.usdtPHP ?? 0)) against the official \(String(format: "%.2f", x.usdPHP.last ?? 0)). We count that gap twice (buy and later sell) plus about 0.4% in fees\(shortHorizon ? ", doubled because you may need the money soon" : "").",
                status: cost > 0.01 ? "Expensive. Converting eats into any gain." : "Cheap enough."))
        }
        signals.append(NumberGlossary.explain("stableShare", value: share, display: pct(share),
            how: "\(style.title) style: start at \(pct(style.base)), move up to \(Int(style.range * 100)) points with the signals, never above \(pct(style.maxShare)).",
            status: "Applied to the \(m(left)) left after bills, peso safety cash and dollar spending."))

        // Factors list.
        func dir(_ z: Double?) -> Int? { z.map { $0 > 0.3 ? 1 : $0 < -0.3 ? -1 : 0 } }
        func num(_ id: String) -> ExplainedNumber? { signals.first { $0.id == id } }
        var factors: [CurrencyAdvice.Factor] = [
            .init(id: "trend", name: "Price trend (90 days)", direction: dir(s.trendZ), weight: weights["trend"] ?? 0, note: "Is the dollar getting dearer?", number: num("pesoTrend")),
            .init(id: "momentum", name: "Last 30 days", direction: dir(s.momentumZ), weight: weights["momentum"] ?? 0, note: "Recent push in either direction.", number: num("usdphp")),
            .init(id: "news", name: "News mood", direction: dir(s.newsZ), weight: weights["news"] ?? 0, note: "Peso news, worse or better than usual.", number: num("newsMood")),
            .init(id: "inflation", name: "Inflation gap", direction: dir(s.inflationZ), weight: weights["inflation"] ?? 0, note: "Faster price rises wear down a currency.", number: num("inflationGap")),
            .init(id: "rates", name: "Interest after inflation", direction: dir(s.rateZ), weight: weights["rates"] ?? 0,
                  note: s.rateZ == nil ? "Add BSP and Fed rates in settings to use this." : "Where money earns more after inflation.", number: num("rateGap")),
            .init(id: "season", name: "Time of year", direction: dir(s.seasonZ), weight: weights["season"] ?? 0, note: "What usually happens in the next 30 days.", number: num("season")),
        ]
        factors.append(.init(id: "swings", name: "Swings", direction: s.swingRatio == nil ? nil : 0, weight: 0,
                             note: "Changes the size, not the direction.", number: num("swings")))
        factors.append(.init(id: "cost", name: "Cost to switch", direction: s.premium == nil ? nil : (costBlocked ? -1 : 0), weight: 0,
                             note: "Must be beaten by the likely gain.", number: num("switchCost")))
        factors.append(.init(id: "usd", name: "Your dollar spending", direction: usdMonthly > 0 ? 1 : 0, weight: 0,
                             note: usdMonthly > 0 ? "\(m(usdMonthly)) a month, held in dollars first." : "None found.", number: nil))
        factors.append(.init(id: "horizon", name: "When you need it", direction: shortHorizon ? -1 : 0, weight: 0,
                             note: shortHorizon ? "Your peso cash covers under a month, so switching costs count double." : "Your peso cash covers \(PlainFormat.months(monthsCovered)).", number: nil))

        // Findings.
        var findings: [MoneyReport.Finding] = []
        let plan = stable > 0
            ? "Keep \(m(php)) in pesos and put \(m(stable)) into \(coin.rawValue)."
            : "Keep all \(m(income)) in pesos this time."
        let stepText = steps.map { st in
            st.stable > 0 ? "\(st.label): \(m(st.stable)) to dollars" : st.stable < 0 ? "\(st.label): \(m(-st.stable)) back to pesos" : "\(st.label): \(m(st.php)) pesos"
        }.joined(separator: ". ")
        let why = costBlocked
            ? "Switching costs more than the dollar is likely to gain. \(CurrencyAdvice.disclaimer)"
            : "\(stepText). \(CurrencyAdvice.disclaimer)"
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
        let macro = signals.filter { ["inflationGap", "rateGap", "season"].contains($0.id) }
        if !macro.isEmpty {
            let favour = ((s.inflationZ ?? 0) * 0.10 + (s.rateZ ?? 0) * 0.10 + (s.seasonZ ?? 0) * 0.15)
            findings.append(.init(id: "fx.macro", tone: .neutral,
                                  title: favour > 0.05 ? "Bigger picture leans to dollars" : favour < -0.05 ? "Bigger picture leans to pesos" : "Bigger picture is mixed",
                                  plain: macro.map { "\($0.label): \($0.yourStatus)" }.joined(separator: " "),
                                  because: "Inflation, interest and the time of year move slowly, so each counts for a little.",
                                  confidence: .medium, numbers: macro))
        }
        if costBlocked {
            findings.append(.init(id: "fx.cost", tone: .watch, title: "Switching costs too much right now",
                                  plain: "Converting would cost about \(pct1(cost)). That is more than the dollar is likely to gain.",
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

        let lean = tilt > 0.2 ? "Most signals point to a weaker peso, so more goes to dollars." :
                   tilt < -0.2 ? "The peso looks firm, so pesos are fine." : "No strong signal either way."
        let verdict = (stable > 0 ? "Keep \(m(php)) in pesos and \(m(stable)) in \(coin.rawValue)." : "Keep your next pay in pesos.") + " " + lean
        let protection = stable * max(gain / 3, 0.001)

        return CurrencyAdvice(verdict: verdict, income: income, phpAmount: php, stableAmount: stable, coin: coin, share: share,
                              tilt: tilt, style: style, confidence: confidence, signals: signals, factors: factors, steps: steps,
                              findings: findings, headlines: x.headlines, missing: x.missing, asOf: x.fetchedAt,
                              expectedMonthlyProtection: protection)
    }
}
