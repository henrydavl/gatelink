import GateLinkKit
import SwiftUI

/// Main iPhone screen: account and live 2FA code, saved VPN credentials,
/// 1-tap `Copy Password + Code` for GlobalProtect, and Shortcut setup.
struct ContentView: View {
    @Bindable var model: PhoneModel
    @State private var addingAccount = false
    @State private var settingPassword = false
    @State private var showingShortcutGuide = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let account = model.account {
                        accountRow(account)
                    } else {
                        emptyState
                    }
                }

                if let account = model.account {
                    credentialsSection(account)
                    actionsSection(account)
                }

                Section {
                    Button {
                        showingShortcutGuide = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("1-Tap GlobalProtect Shortcut")
                                    .foregroundStyle(.primary)
                                Text("Copy login with Face ID and switch straight to GlobalProtect")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "bolt.horizontal.circle.fill")
                        }
                    }
                } footer: {
                    Text("GateLink v\(model.version)")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("GateLink")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Account", systemImage: "plus") {
                        addingAccount = true
                    }
                }
                if model.account != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu("More", systemImage: "ellipsis.circle") {
                            Button("1-Tap Shortcut Setup…", systemImage: "bolt.horizontal.circle") {
                                showingShortcutGuide = true
                            }
                            if model.copiedLoginUntil != nil {
                                Button("Clear Clipboard", systemImage: "xmark.circle") {
                                    model.clearClipboard()
                                }
                            }
                            Divider()
                            Button("Delete Account…", systemImage: "trash", role: .destructive) {
                                confirmDelete = true
                            }
                        }
                    }
                }
            }
            .confirmationDialog(
                "Delete \(model.account?.issuer ?? "account")?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    Task { await model.deleteCurrentAccount() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The 2FA secret and saved VPN password will be removed from this iPhone.")
            }
            .sheet(isPresented: $addingAccount) {
                AddAccountSheet(model: model)
            }
            .sheet(isPresented: $settingPassword) {
                PasswordSheet(model: model)
            }
            .sheet(isPresented: $showingShortcutGuide) {
                ShortcutGuideSheet()
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.largeTitle)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("No 2FA account yet")
                .font(.headline)
            Text("Scan the QR code or paste the secret key your VPN portal gave you.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Add Account…") {
                addingAccount = true
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private func accountRow(_ account: Account) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.issuer)
                        .font(.headline)
                        .lineLimit(1)
                    if model.vault.accounts.count > 1 {
                        accountSwitcher(selected: account)
                    }
                }
                let subtitle = account.username.isEmpty ? account.label : account.username
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button {
                Task { await model.copyCode() }
            } label: {
                CodeView(totp: model.revealed)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy 6-digit code")

            Button {
                Task { await model.toggleReveal() }
            } label: {
                Image(systemName: model.revealed == nil ? "eye" : "eye.slash")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(model.revealed == nil ? "Show code" : "Hide code")
        }
        .padding(.vertical, 4)
    }

    private func accountSwitcher(selected: Account) -> some View {
        Menu {
            ForEach(model.vault.accounts) { item in
                Button {
                    model.select(item)
                } label: {
                    let title = item.issuer + (item.username.isEmpty ? "" : " (\(item.username))")
                    if item.id == selected.id {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(6)
        }
        .accessibilityLabel("Switch Account")
    }

    private func credentialsSection(_ account: Account) -> some View {
        Section("GlobalProtect Credentials") {
            HStack {
                Text("Username")
                    .foregroundStyle(.secondary)
                TextField("VPN username", text: $model.username)
                    .multilineTextAlignment(.trailing)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { model.saveUsername() }
                if !model.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Copy Username", systemImage: "doc.on.doc") {
                        model.copyUsername()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }

            HStack {
                Text("Password")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(account.hasPassword ? "Saved in Keychain" : "Not set")
                    .foregroundStyle(account.hasPassword ? Color.secondary : Color.orange)
                Button(account.hasPassword ? "Change…" : "Set…") {
                    settingPassword = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func actionsSection(_ account: Account) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                primaryButton(account)

                Button {
                    Task { await model.copyCode() }
                } label: {
                    Label("Copy 6-Digit Code Only", systemImage: "number")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(model.isPreparingLogin)

                if let expiresAt = model.copiedLoginUntil {
                    copiedBanner(expiresAt: expiresAt)
                } else if let message = model.message {
                    if model.messageIsError {
                        ErrorCallout(message: message)
                    } else {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    }

    @ViewBuilder
    private func primaryButton(_ account: Account) -> some View {
        if model.isPreparingLogin {
            Button(role: .cancel) {
                model.cancelLoginPreparation()
            } label: {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(spacing: 8) {
                        ProgressView()
                        if let waitingUntil = model.waitingUntil {
                            let seconds = max(1, Int(ceil(waitingUntil.timeIntervalSince(context.date))))
                            Text("Waiting \(seconds)s for fresh code… (Tap to cancel)")
                        } else {
                            Text("Unlocking with Face ID…")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else if !account.hasPassword {
            Button {
                settingPassword = true
            } label: {
                Label("Set VPN Password to Enable Copy…", systemImage: "key.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        } else {
            Button {
                Task { await model.copyLogin() }
            } label: {
                Label("Copy Password + Code", systemImage: "key.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private func copiedBanner(expiresAt: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(ceil(expiresAt.timeIntervalSince(context.date))))
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Password + code copied (\(remaining)s left)")
                        .font(.subheadline.weight(.semibold))
                    Text("Open GlobalProtect, tap Password, and tap Paste.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("Clear") {
                    model.clearClipboard()
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(12)
            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
