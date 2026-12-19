import SwiftUI

/// Secret field that offers saved passwords from iCloud Keychain / the Passwords app.
/// iOS shows a key button above the keyboard; picking an entry asks for Face ID first.
struct KeychainSecureField: View {
    let title: String
    @Binding var text: String
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        HStack {
            SecureField(title, text: $text)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
            Button { focused = true } label: {
                Image(systemName: "key.icloud").foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Fill from iCloud Keychain")
        }
    }
}

struct KeychainAutoFillHint: View {
    var body: some View {
        Label("Tap the key, then Passwords above the keyboard to fill from iCloud Keychain with Face ID.", systemImage: "key.icloud")
            .font(BFFont.caption).foregroundStyle(.secondary)
    }
}
