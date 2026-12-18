import GateLinkKit
import SwiftUI

/// Saves the VPN password for the selected account in the Keychain behind Face ID.
struct PasswordSheet: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var showsPassword = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Group {
                            if showsPassword {
                                TextField("VPN password", text: $password)
                            } else {
                                SecureField("VPN password", text: $password)
                            }
                        }
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            showsPassword.toggle()
                        } label: {
                            Image(systemName: showsPassword ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showsPassword ? "Hide password" : "Show password")
                    }
                } footer: {
                    if let account = model.account {
                        let detail = account.username.isEmpty ? account.issuer : "\(account.issuer) (\(account.username))"
                        Text("For \(detail). Stored only in this iPhone's Keychain; GateLink appends the live 6-digit code when you copy a VPN login.")
                    }
                }
            }
            .navigationTitle("VPN Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            saving = true
                            if await model.savePassword(password) {
                                dismiss()
                            }
                            saving = false
                        }
                    }
                    .disabled(password.isEmpty || saving || model.account == nil)
                }
            }
        }
        .onDisappear {
            password = ""
            showsPassword = false
        }
    }
}
