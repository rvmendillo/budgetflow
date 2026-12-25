import SwiftUI
import BudgetFlowCore

struct CryptoView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var key = ""
    @State private var secret = ""
    @State private var asset = ""
    @State private var qty = ""

    var body: some View {
        List {
            Section {
                KeychainSecureField(store.hasBinanceKey ? "API key saved — paste to replace" : "API key", text: $key)
                KeychainSecureField("Secret key", text: $secret)
                KeychainAutoFillHint()
                Button("Save keys") { store.saveBinanceKeys(key: key, secret: secret); key = ""; secret = "" }
                    .disabled(key.isEmpty || secret.isEmpty)
                if store.hasBinanceKey {
                    Button("Remove keys", role: .destructive) { store.saveBinanceKeys(key: "", secret: "") }
                }
            } header: {
                Text("Binance read-only API key")
            } footer: {
                Text("Use a key with only “Enable Reading”. Stored in this iPhone's Keychain and sent only to api.binance.com. Spot and Simple Earn flexible balances are read.")
            }
            Section {
                NavigationLink { ProGate(feature: .cryptoForecast) { CryptoForecastView() } } label: { Label("Crypto forecast", systemImage: "chart.line.uptrend.xyaxis") }
            }
            if store.currency.uppercased() == "PHP" {
                CurrencyStyleSection()
            }
            Section("Valued into") {
                Picker("Account", selection: Binding(get: { store.cryptoAccountID ?? "" }, set: { id in store.updateSettings { $0.cryptoAccountID = id } })) {
                    ForEach(store.snapshot.accounts) { Text($0.name).tag($0.id) }
                }
            }
            Section {
                Button {
                    Task { await store.syncCrypto() }
                } label: {
                    HStack { Label("Update prices now", systemImage: "arrow.clockwise"); Spacer(); if store.cryptoSyncing { ProgressView() } }
                }
                .disabled(store.cryptoSyncing)
                if let v = store.cryptoValuation {
                    LabeledContent("Total", value: Fmt.money(v.total, code: store.currency))
                    LabeledContent("1 USDT", value: Fmt.moneyCents(v.usdtRate, code: store.currency))
                    ForEach(v.wallets, id: \.asset) { w in
                        LabeledContent("\(w.asset) wallet", value: Fmt.money(w.value, code: store.currency)).font(BFFont.footnote)
                    }
                    if !v.wallets.isEmpty { Text("Spot coins").font(BFFont.caption).foregroundStyle(.secondary) }
                    ForEach(v.lines, id: \.asset) { l in
                        LabeledContent("\(l.asset) \(Fmt.number(l.quantity, decimals: 6))", value: Fmt.money(l.value, code: store.currency))
                            .font(BFFont.footnote)
                    }
                    if !v.unpriced.isEmpty { Text("No USDT price for: \(v.unpriced.joined(separator: ", "))").font(BFFont.caption).foregroundStyle(Brand.warning) }
                } else if let at = store.snapshot.settings.cryptoValuedAt {
                    LabeledContent("Last valued", value: at.formatted(date: .abbreviated, time: .shortened))
                }
            } footer: {
                Text("Prices: Binance USDT markets; USDT→\(store.currency) from CoinGecko. Updates with Wallet sync when the app opens.")
            }
            Section("Coins added by hand") {
                ForEach((store.snapshot.settings.cryptoHoldings ?? []).filter { !$0.fromExchange }) { h in
                    LabeledContent(h.asset, value: Fmt.number(h.quantity, decimals: 8))
                }
                .onDelete { idx in
                    var manual = (store.snapshot.settings.cryptoHoldings ?? []).filter { !$0.fromExchange }
                    manual.remove(atOffsets: idx)
                    store.setManualHoldings(manual)
                }
                HStack {
                    TextField("Coin (e.g. BTC)", text: $asset).textInputAutocapitalization(.characters)
                    TextField("Quantity", text: $qty).keyboardType(.decimalPad)
                    Button("Add") {
                        guard let q = Double(qty.replacingOccurrences(of: ",", with: ".")), !asset.isEmpty else { return }
                        var manual = (store.snapshot.settings.cryptoHoldings ?? []).filter { !$0.fromExchange }
                        manual.append(CryptoHolding(asset: asset, quantity: q))
                        store.setManualHoldings(manual)
                        asset = ""; qty = ""
                    }
                }
            }
        }
        .navigationTitle("Crypto (Binance)")
    }
}

/// Risk style and optional policy rates for "Where to keep your next pay".
struct CurrencyStyleSection: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var ph = ""
    @State private var us = ""

    var body: some View {
        Section {
            Picker("Style", selection: Binding(
                get: { CurrencyRiskStyle(setting: store.snapshot.settings.currencyRiskStyle) },
                set: { v in store.updateCurrencySettings { $0.currencyRiskStyle = v.rawValue } })) {
                ForEach(CurrencyRiskStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("currencyStyle")
            Text(CurrencyRiskStyle(setting: store.snapshot.settings.currencyRiskStyle).summary)
                .font(BFFont.footnote).foregroundStyle(.secondary)
            HStack {
                TextField("BSP rate %", text: $ph).keyboardType(.decimalPad)
                TextField("Fed rate %", text: $us).keyboardType(.decimalPad)
                Button("Save") {
                    let p = Double(ph.replacingOccurrences(of: ",", with: ".")), u = Double(us.replacingOccurrences(of: ",", with: "."))
                    store.updateCurrencySettings { s in
                        s.policyRatePH = p; s.policyRateUS = u; s.policyRatesDate = (p != nil && u != nil) ? Date() : nil
                    }
                }
            }
        } header: {
            Text("Where to keep your next pay")
        } footer: {
            Text("Policy rates are optional. Type the latest BSP and US Fed rates to include interest after inflation. Leave both empty to skip it.")
        }
        .onAppear {
            ph = store.snapshot.settings.policyRatePH.map { String(format: "%g", $0) } ?? ""
            us = store.snapshot.settings.policyRateUS.map { String(format: "%g", $0) } ?? ""
        }
    }
}
