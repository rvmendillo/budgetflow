import SwiftUI
import UIKit
import UniformTypeIdentifiers
import LocalAuthentication

/// Settings row that shows the API keys saved in the Keychain, after Face ID / passcode.
struct SavedKeysSection: View {
    @State private var keys: [SavedKey]?
    @State private var failed = false
    @State private var checking = false

    var body: some View {
        Section {
            Button {
                checking = true
                Task {
                    defer { checking = false }
                    do {
                        if let all = try await Keychain.revealAll(reason: "Show your saved API keys") {
                            failed = false
                            keys = all.map { SavedKey(label: $0.label, value: $0.value) }
                        }
                    } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel {
                        failed = false
                    } catch { failed = true }
                }
            } label: { Label("Show saved keys", systemImage: "key.fill") }
            .disabled(checking)
            if failed { Text("Face ID or passcode didn't succeed.").font(BFFont.caption).foregroundStyle(Brand.expense) }
        } header: {
            Text("API keys")
        } footer: {
            Text("Your Binance, Wallet and server keys stay in this iPhone's Keychain. Viewing them asks for Face ID or your passcode every time.")
        }
        .sheet(isPresented: Binding(get: { keys != nil }, set: { if !$0 { keys = nil } })) {
            SavedKeysView(keys: keys ?? []) { keys = nil }
        }
    }
}

struct SavedKey: Identifiable {
    let id = UUID()
    let label: String
    let value: String
    var masked: String { value.count >= 12 ? "••••" + value.suffix(4) : "••••••••" }
}

struct SavedKeysView: View {
    let keys: [SavedKey]
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var lock: AppLock
    @State private var revealed: Set<UUID> = []
    @State private var copied: UUID?
    @State private var confirmShare = false
    @State private var hidden = false
    @State private var shareConfirmed = false

    private var shareText: String { keys.map { "\($0.label): \($0.value)" }.joined(separator: "\n") }

    var body: some View {
        NavigationStack {
            List {
                if keys.isEmpty { Text("No keys are saved yet.").foregroundStyle(.secondary) }
                ForEach(keys) { k in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(k.label).font(BFFont.subheadline.weight(.medium))
                        Text(revealed.contains(k.id) ? k.value : k.masked)
                            .font(.system(.footnote, design: .monospaced)).textSelection(.enabled).lineLimit(nil)
                        HStack {
                            Button(revealed.contains(k.id) ? "Hide" : "Reveal") {
                                if revealed.contains(k.id) { revealed.remove(k.id) } else { revealed.insert(k.id) }
                            }
                            Spacer()
                            Button(copied == k.id ? "Copied" : "Copy") { copy(k) }
                        }
                        .buttonStyle(.borderless).font(BFFont.caption)
                    }
                    .padding(.vertical, 4)
                }
                if !keys.isEmpty {
                    Section {
                        if shareConfirmed {
                            ShareLink(item: shareText) { Label("Share all keys now", systemImage: "square.and.arrow.up") }
                        } else {
                            Button { confirmShare = true } label: { Label("Share all keys…", systemImage: "square.and.arrow.up") }
                        }
                    } footer: {
                        Text("Send them only to yourself, for example AirDrop to your Mac or a password manager. Anyone with these keys can read your accounts, and the Binance key can trade if it has that permission.")
                    }
                }
            }
            .blur(radius: hidden ? 20 : 0)
            .navigationTitle("Saved keys")
            .confirmationDialog("Share every saved key in plain text? Anyone who gets this can use your accounts.", isPresented: $confirmShare, titleVisibility: .visible) {
                Button("I understand", role: .destructive) { shareConfirmed = true }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) } }
        }
        .onChange(of: scenePhase) { _, phase in
            hidden = phase != .active
            if phase == .background { close() }
        }
        .onChange(of: lock.isLocked) { _, locked in if locked { close() } }
    }

    private func copy(_ k: SavedKey) {
        UIPasteboard.general.setItems([[UTType.plainText.identifier: k.value]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        copied = k.id
        Task { try? await Task.sleep(for: .seconds(60)); if copied == k.id { copied = nil } }
    }
}
