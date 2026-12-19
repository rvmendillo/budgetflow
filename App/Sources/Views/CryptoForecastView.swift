import SwiftUI
import Charts
import BudgetFlowCore

/// Forecast driven by Binance price movement: crypto portfolio alone, and net worth with crypto.
struct CryptoForecastView: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
        ScrollView {
            CryptoForecastContent().padding()
        }
        .background(Brand.canvas)
        .navigationTitle("Crypto forecast")
        .refreshable { store.runCryptoForecast(refresh: true) }
    }
}

/// The crypto forecast cards, usable inside another scroll view (Plan › Forecast › Crypto).
struct CryptoForecastContent: View {
    @EnvironmentObject private var store: FinanceStore

    var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                BFCard {
                    Picker("Horizon", selection: $store.horizonDays) {
                        Text("30 d").tag(30); Text("90 d").tag(90); Text("6 mo").tag(182); Text("1 yr").tag(365)
                    }
                    .pickerStyle(.segmented)
                    Picker("Trend", selection: $store.cryptoTrend) {
                        ForEach(CryptoTrend.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(store.cryptoTrend == .none
                         ? "Prices swing as much as they did over the past year, with no built-in rise or fall."
                         : "Each coin keeps its past-year average move (capped at +150% / −60% a year). Past returns rarely repeat.")
                        .font(BFFont.caption).foregroundStyle(.secondary)
                }
                if let r = store.cryptoForecast {
                    BandCard(title: "Binance portfolio", icon: "bitcoinsign.circle", points: r.points, compare: nil,
                             note: "Chance of ending below today: \(Int((r.probabilityOfLoss * 100).rounded()))%")
                    if !store.cryptoCombined.isEmpty {
                        BandCard(title: "Net worth with crypto", icon: "sum", points: store.cryptoCombined, compare: store.cryptoCashMedian,
                                 note: "Gray: everyday money without crypto. Teal: with crypto, 10–90% range.")
                    }
                    CoinStatsCard(result: r)
                    ForEach(r.warnings + [store.cryptoForecastError].compactMap { $0 }, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle").font(BFFont.footnote).foregroundStyle(Brand.warning)
                    }
                    Text("Method: \(r.paths) simulated paths that replay real 5-day stretches of the past year's daily Binance prices, using the same days for every coin so coins move together as they did. Stablecoins stay at 1 USDT.")
                        .font(BFFont.caption2).foregroundStyle(.secondary)
                } else if store.cryptoForecastRunning {
                    BFCard { HStack { ProgressView(); Text("Loading Binance prices and simulating…").font(BFFont.callout) } }
                } else {
                    ContentUnavailableView("No crypto holdings", systemImage: "bitcoinsign.circle",
                                           description: Text("Sync Binance or add coins in Crypto first."))
                }
            }
        .onAppear { store.runCryptoForecast() }
        .onChange(of: store.horizonDays) { _, _ in store.runCryptoForecast() }
    }
}

private struct BandCard: View {
    @EnvironmentObject private var store: FinanceStore
    let title: String
    let icon: String
    let points: [CryptoBandPoint]
    let compare: [CryptoBandPoint]?
    let note: String

    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        let date = { (d: Int) in Calendar.current.date(byAdding: .day, value: d, to: today)! }
        let step = max(1, points.count / 120)
        let pts = points.enumerated().filter { $0.offset % step == 0 || $0.offset == points.count - 1 }.map(\.element)
        BFCard {
            SectionTitle(title: title, systemImage: icon)
            if let first = points.first, let last = points.last {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text("Today").font(BFFont.caption).foregroundStyle(.secondary)
                        Text(Fmt.money(first.p50, code: store.currency)).font(BFFont.headline)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("In \(last.day) days").font(BFFont.caption).foregroundStyle(.secondary)
                        Text(Fmt.money(last.p50, code: store.currency)).font(BFFont.headline)
                        Text("\(Fmt.compact(last.p10, code: store.currency)) – \(Fmt.compact(last.p90, code: store.currency))")
                            .font(BFFont.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Chart {
                ForEach(pts) { p in
                    AreaMark(x: .value("Day", date(p.day)), yStart: .value("Low", p.p10), yEnd: .value("High", p.p90))
                        .foregroundStyle(Brand.teal.opacity(0.18))
                }
                if let compare {
                    ForEach(compare.enumerated().filter { $0.offset % step == 0 }.map(\.element)) { p in
                        LineMark(x: .value("Day", date(p.day)), y: .value("Value", p.p50), series: .value("S", "Cash"))
                            .foregroundStyle(Color.gray)
                    }
                }
                ForEach(pts) { p in
                    LineMark(x: .value("Day", date(p.day)), y: .value("Value", p.p50), series: .value("S", "Median"))
                        .foregroundStyle(Brand.teal)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                }
            }
            .simpleMoneyAxis(code: store.currency)
            .simpleDateAxis(days: points.count)
            .frame(height: 220)
            Text(note).font(BFFont.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct CoinStatsCard: View {
    @EnvironmentObject private var store: FinanceStore
    let result: CryptoForecastResult

    func pct(_ v: Double?) -> String { v.map { String(format: "%+.0f%%", $0 * 100) } ?? "–" }

    var body: some View {
        BFCard {
            SectionTitle(title: "Coins", systemImage: "list.bullet")
            ForEach(result.coins) { c in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(c.asset).font(BFFont.subheadline.weight(.semibold))
                        Text(String(format: "%g", c.quantity)).font(BFFont.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(Fmt.money(c.value, code: store.currency)).font(BFFont.subheadline)
                    }
                    if BinanceClient.stablecoins.contains(c.asset) {
                        Text("Stablecoin: held at 1 USDT").font(BFFont.caption).foregroundStyle(.secondary)
                    } else if c.return30 != nil || c.volatility != nil {
                        Text("30d \(pct(c.return30)) · 90d \(pct(c.return90)) · 1y \(pct(c.return365))")
                            .font(BFFont.caption).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            if let v = c.volatility {
                                chip("Swings", "\(Int((v * 100).rounded()))%/yr").explainable(NumberGlossary.explain("volatility", value: v,
                                    display: "\(Int((v * 100).rounded()))% a year", how: "How much \(c.asset)'s daily price moved, scaled up to a year.",
                                    status: v > 0.8 ? "Very risky." : v > 0.4 ? "Risky, normal for crypto." : "Calm for crypto.", id: "vol.\(c.asset)"))
                            }
                            if let d = c.maxDrawdown {
                                chip("Worst fall", "\(Int((d * 100).rounded()))%").explainable(NumberGlossary.explain("drawdown", value: d,
                                    display: "\(Int((d * 100).rounded()))%", how: "The biggest drop of \(c.asset) from a high to a later low in the price history we have.",
                                    status: "\(c.asset) once lost \(Int((d * 100).rounded()))% from its high.", id: "dd.\(c.asset)"))
                            }
                            if let q = c.monthVaR95 {
                                chip("Bad month", "−\(Int((q * 100).rounded()))%").explainable(NumberGlossary.explain("var", value: q,
                                    display: "−\(Int((q * 100).rounded()))%", how: "We looked at every 30-day stretch of \(c.asset). The worst 5% lost at least this much.",
                                    status: "On your \(Fmt.money(c.value, code: store.currency)), that is about \(Fmt.money(c.value * q, code: store.currency)).", id: "var.\(c.asset)"))
                            }
                        }
                    }
                }
                if c.id != result.coins.last?.id { Divider() }
            }
        }
    }

    private func chip(_ label: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            Text(value)
            Image(systemName: "info.circle").fontWeight(.light).foregroundStyle(Brand.teal)
        }
        .font(BFFont.caption2)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .overlay(Capsule().strokeBorder(Brand.hairline))
    }
}
