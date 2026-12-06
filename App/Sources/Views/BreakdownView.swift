import SwiftUI
import Charts
import BudgetFlowCore

/// Spending by nature (must / need / want, from Wallet's categories), by payee and by label.
struct BreakdownView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var months = 1
    @State private var mode = 0

    private var range: (Date, Date) {
        let cal = Calendar.current
        let now = Date()
        let startOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? now
        let from = cal.date(byAdding: .month, value: -(months - 1), to: startOfMonth) ?? startOfMonth
        return (from, now.addingTimeInterval(1))
    }

    var body: some View {
        let (from, to) = range
        let ts = store.snapshot.transactions
        let rows: [BreakdownRow] = {
            switch mode {
            case 0: return Breakdowns.byNature(ts, nature: store.snapshot.settings.categoryNature ?? [:], from: from, to: to)
            case 1: return Breakdowns.byPayee(ts, from: from, to: to)
            default: return Breakdowns.byLabel(ts, from: from, to: to)
            }
        }()
        List {
            Section {
                Picker("View", selection: $mode) {
                    Text("Nature").tag(0)
                    Text("Payees").tag(1)
                    Text("Labels").tag(2)
                }
                .pickerStyle(.segmented)
                Picker("Period", selection: $months) {
                    Text("This month").tag(1)
                    Text("3 months").tag(3)
                    Text("6 months").tag(6)
                    Text("12 months").tag(12)
                }
            }
            if rows.isEmpty {
                Section {
                    Text(mode == 0 && (store.snapshot.settings.categoryNature ?? [:]).isEmpty
                         ? "Sync with Wallet to load each category's nature (Must have, Need, Want)."
                         : "Nothing recorded in this period.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                let spent = rows.filter { $0.spent > 0 }
                if !spent.isEmpty {
                    Section {
                        Chart(spent.prefix(8)) { r in
                            SectorMark(angle: .value("Spent", r.spent), innerRadius: .ratio(0.6), angularInset: 1)
                                .foregroundStyle(by: .value("Group", title(r.key)))
                        }
                        .frame(height: 200)
                    }
                }
                Section {
                    ForEach(rows) { r in
                        HStack {
                            if mode == 2, let hex = store.snapshot.settings.labelColors?[r.key] {
                                Circle().fill(Color(hexString: hex)).frame(width: 10, height: 10)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title(r.key)).font(.subheadline)
                                Text("\(r.count) records · \(Fmt.percent(r.share)) of spending").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                if r.spent > 0 { Text(Fmt.money(-r.spent, code: store.currency)).foregroundStyle(Brand.expense) }
                                if r.income > 0 { Text(Fmt.money(r.income, code: store.currency)).font(.caption).foregroundStyle(Brand.income) }
                            }
                            .font(.subheadline.monospacedDigit())
                        }
                    }
                } footer: {
                    Text(footer)
                }
            }
        }
        .navigationTitle("Breakdown")
    }

    private func title(_ key: String) -> String { mode == 0 ? Breakdowns.natureTitle(key) : key }

    private var footer: String {
        switch mode {
        case 0: return "Nature comes from each category in Wallet (Must have, Need, Want). Transfers are left out."
        case 1: return "Payees are merged ignoring case and spaces. Records without a payee are left out."
        default: return "A record with several labels counts toward each of them."
        }
    }
}

extension Color {
    /// "#RRGGBB" → Color; falls back to gray.
    init(hexString: String) {
        let h = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { self = .gray; return }
        self = Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}
