import Foundation

/// A figure shown to the user plus everything needed to understand it in plain words.
public struct ExplainedNumber: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var label: String
    public var value: Double
    /// Already formatted for display ("₱12,400", "18%", "2.5 months").
    public var display: String
    /// What it means, in one or two short sentences.
    public var meaning: String
    /// How it was worked out, using the user's own numbers.
    public var howCalculated: String
    /// What a healthy value looks like.
    public var goodRange: String
    /// Where this user stands against that range.
    public var yourStatus: String

    public init(id: String, label: String, value: Double, display: String, meaning: String,
                howCalculated: String, goodRange: String, yourStatus: String) {
        self.id = id; self.label = label; self.value = value; self.display = display
        self.meaning = meaning; self.howCalculated = howCalculated; self.goodRange = goodRange; self.yourStatus = yourStatus
    }
}

/// Plain-language definitions for every standard figure in the app.
public enum NumberGlossary {
    public struct Entry: Sendable {
        public var label: String
        public var meaning: String
        public var goodRange: String
    }

    public static let entries: [String: Entry] = [
        "netWorth": Entry(label: "Net worth",
                          meaning: "Everything you own minus everything you owe. It is your money score at a glance.",
                          goodRange: "Going up over time is what matters most."),
        "liquid": Entry(label: "Ready cash",
                        meaning: "Money you can use today: cash, bank, e-wallets, savings and stablecoins. Not stocks or loans.",
                        goodRange: "At least 3 to 6 months of your spending."),
        "income": Entry(label: "Money in",
                        meaning: "All the money that came in, like salary or sales. Moving money between your own accounts is not counted.",
                        goodRange: "Steady from month to month is best."),
        "spending": Entry(label: "Money out",
                          meaning: "All the money you spent. Moving money between your own accounts is not counted.",
                          goodRange: "Lower than your money in, every month."),
        "saved": Entry(label: "Money kept",
                       meaning: "Money in minus money out. This is what you kept for yourself.",
                       goodRange: "Above zero every month."),
        "savingsRate": Entry(label: "Savings rate",
                             meaning: "Out of every ₱100 you earn, how much you keep.",
                             goodRange: "20% or more is great. 10% is a good start. Below 0% means you spend more than you earn."),
        "emergency": Entry(label: "Emergency fund",
                           meaning: "How many months you could live on your ready cash if your income stopped.",
                           goodRange: "3 months is safe. 6 months is very safe."),
        "runway": Entry(label: "Runway",
                        meaning: "How many days your ready cash lasts at your usual daily spending, with no new income.",
                        goodRange: "90 days or more."),
        "score": Entry(label: "Health score",
                       meaning: "One number from 0 to 100 that sums up savings, safety cash, budgets, debt and how steady your income is.",
                       goodRange: "70 or more is good. 85 or more is excellent."),
        "debtRatio": Entry(label: "Debt load",
                           meaning: "What you owe compared with one year of income.",
                           goodRange: "Below 30% of a year's income."),
        "bills": Entry(label: "Regular bills",
                       meaning: "Payments that repeat, like rent, phone, internet and subscriptions.",
                       goodRange: "Below half of your income."),
        "needs": Entry(label: "Needs",
                       meaning: "Spending you can't easily skip: rent, food at home, bills, transport.",
                       goodRange: "About 50% of income."),
        "wants": Entry(label: "Wants",
                       meaning: "Spending you choose: eating out, shopping, fun.",
                       goodRange: "About 30% of income."),
        "forecast": Entry(label: "Expected balance",
                          meaning: "Where your money is likely to be, based on your past habits and planned payments. It is a guess, not a promise.",
                          goodRange: "Staying above zero, and ideally rising."),
        "forecastRange": Entry(label: "Likely range",
                               meaning: "In 8 out of 10 simulated futures your balance ends inside this range.",
                               goodRange: "A narrow range means your money is predictable."),
        "belowZero": Entry(label: "Chance of running out",
                           meaning: "Out of many simulated futures, how often your balance dropped below zero.",
                           goodRange: "Below 5%."),
        "usdphp": Entry(label: "Dollar price",
                        meaning: "How many pesos one US dollar costs today.",
                        goodRange: "For someone earning pesos, a steady or falling dollar is good."),
        "pesoTrend": Entry(label: "Peso direction",
                           meaning: "Whether the peso has been losing or gaining value against the dollar lately.",
                           goodRange: "Steady is easiest to plan with."),
        "newsMood": Entry(label: "News mood",
                          meaning: "Whether recent news about the peso sounds worse or better than usual.",
                          goodRange: "Normal. News moves fast, so it counts for less than price."),
        "switchCost": Entry(label: "Cost to switch",
                            meaning: "What you lose when you turn pesos into a stablecoin: the price gap plus fees.",
                            goodRange: "Below 1%."),
        "stableShare": Entry(label: "Dollar share",
                             meaning: "The part of your leftover pay we suggest keeping in a dollar stablecoin.",
                             goodRange: "Between 0% and 50%. Bills always stay in pesos."),
        "stableAPY": Entry(label: "Earn rate",
                           meaning: "What Binance pays a year for holding the coin in Simple Earn.",
                           goodRange: "Higher is better, but rates change daily."),
        "inflationGap": Entry(label: "Inflation",
                              meaning: "How fast prices rise each year here and in the US. Faster price rises make a currency worth less over time.",
                              goodRange: "The Philippines is usually 1 to 2 points above the US."),
        "rateGap": Entry(label: "Interest after inflation",
                         meaning: "What savings earn after inflation in pesos, compared with dollars. Money tends to flow to where it earns more.",
                         goodRange: "Above zero supports the peso."),
        "season": Entry(label: "Time of year",
                        meaning: "How the dollar usually moved against the peso at this time of year, over the last 10 years.",
                        goodRange: "A weak pattern. It counts for a little."),
        "swings": Entry(label: "Swings",
                        meaning: "How jumpy the exchange rate is lately compared with a normal month.",
                        goodRange: "Around 1× is normal. Above 1.3× is choppy."),
        "pegGap": Entry(label: "Distance from $1",
                        meaning: "A stablecoin should always be worth one dollar. This shows how far it is from that.",
                        goodRange: "Below 0.2%."),
        "lowest": Entry(label: "Lowest point",
                        meaning: "The day your cash is expected to be at its lowest in the forecast.",
                        goodRange: "Above zero, with some room to spare."),
        "volatility": Entry(label: "Price swings",
                            meaning: "How much a price usually moves up or down in a year. Bigger means riskier.",
                            goodRange: "Crypto is often 50% to 80% a year. Savings accounts are near 0%."),
        "var": Entry(label: "Bad-day loss",
                     meaning: "In 1 month out of 20, the price fell at least this much.",
                     goodRange: "An amount you could lose without stress."),
        "drawdown": Entry(label: "Worst fall",
                          meaning: "The biggest drop from a high point to a later low point.",
                          goodRange: "Smaller is calmer."),
        "subscriptions": Entry(label: "Subscriptions",
                               meaning: "Services that charge you again and again, like streaming or apps.",
                               goodRange: "Only ones you used this month."),
        "uncategorized": Entry(label: "Unsorted spending",
                               meaning: "Spending with no clear category. It makes the report less exact.",
                               goodRange: "Below 5%."),
    ]

    /// Build an explained number from a glossary key. Unknown keys still get a usable explanation.
    public static func explain(_ key: String, value: Double, display: String, how: String, status: String,
                               id: String? = nil, label: String? = nil) -> ExplainedNumber {
        let e = entries[key] ?? Entry(label: label ?? key, meaning: "A figure worked out from your records.", goodRange: "Compare it with past months.")
        return ExplainedNumber(id: id ?? key, label: label ?? e.label, value: value, display: display, meaning: e.meaning,
                               howCalculated: how, goodRange: e.goodRange, yourStatus: status)
    }
}

/// Number formatting shared by the report text (plain, rounded the way people speak).
public enum PlainFormat {
    public static func money(_ x: Double, symbol: String) -> String {
        let a = abs(x)
        let rounded = a >= 10_000 ? (a / 100).rounded() * 100 : a >= 1000 ? (a / 10).rounded() * 10 : a.rounded()
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "en_US")
        return (x < 0 ? "−" : "") + symbol + (f.string(from: NSNumber(value: rounded)) ?? "\(Int(rounded))")
    }

    public static func percent(_ r: Double) -> String { "\(Int((r * 100).rounded()))%" }

    public static func months(_ m: Double) -> String {
        if m < 1 { let w = max(0, Int((m * 30 / 7).rounded())); return w == 1 ? "about 1 week" : "about \(w) weeks" }
        let v = (m * 2).rounded() / 2
        return v == 1 ? "about 1 month" : "about \(v.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(v)) : String(format: "%.1f", v)) months"
    }

    public static func symbol(for currency: String) -> String {
        switch currency.uppercased() {
        case "PHP": return "₱"
        case "USD": return "$"
        case "EUR": return "€"
        case "GBP": return "£"
        case "JPY": return "¥"
        default: return currency.uppercased() + " "
        }
    }
}
