import SwiftUI
import BudgetFlowCore

/// A red Delete button at the bottom of an editor, with a confirmation that says exactly what goes.
struct DeleteSection: View {
    let title: String
    let message: String
    var footer: String? = nil
    let action: () -> Void
    @State private var confirm = false

    var body: some View {
        Section {
            Button(role: .destructive) { confirm = true } label: {
                Label(title, systemImage: "trash").frame(maxWidth: .infinity)
            }
        } footer: {
            if let footer { Text(footer) }
        }
        .confirmationDialog(message, isPresented: $confirm, titleVisibility: .visible) {
            Button(title, role: .destructive, action: action)
        }
    }
}

/// Every label in use, with how many records carry it; swipe or tap to delete.
struct LabelsView: View {
    @EnvironmentObject private var store: FinanceStore
    @State private var pending: String?

    var body: some View {
        let counts = Dictionary(grouping: store.snapshot.transactions.flatMap(\.labels), by: { $0 }).mapValues(\.count)
        List {
            Section {
                ForEach(store.allLabels, id: \.self) { l in
                    HStack {
                        Circle().fill(Color(hexString: store.snapshot.settings.labelColors?[l] ?? "#888888")).frame(width: 10, height: 10)
                        Text("#" + l)
                        Spacer()
                        Text("\(counts[l] ?? 0) records").font(BFFont.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions { Button("Delete", role: .destructive) { pending = l } }
                }
            } footer: {
                Text(store.walletCan("labels.delete")
                     ? "Deleting a label removes it from every record, then deletes it in Wallet."
                     : "Deleting a label removes it from BudgetFlow's records only.")
            }
        }
        .overlay { if store.allLabels.isEmpty { ContentUnavailableView("No labels", systemImage: "tag") } }
        .navigationTitle("Labels")
        .confirmationDialog(pending.map { "Delete #\($0) from \(counts[$0] ?? 0) records\(store.walletCan("labels.delete") ? " and from Wallet" : "")? This can't be undone." } ?? "",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
            Button("Delete label", role: .destructive) { if let l = pending { store.deleteLabel(l) }; pending = nil }
        }
    }
}
