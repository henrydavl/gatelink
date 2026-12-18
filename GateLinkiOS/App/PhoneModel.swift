import Foundation
import GateLinkKit
import Observation
import UIKit
import UniformTypeIdentifiers

/// State and actions for the iOS GateLink app and its Shortcuts intents.
@MainActor
@Observable
final class PhoneModel {
    static let shared = PhoneModel()

    let vault: Vault
    @ObservationIgnored private let preparer: VPNLoginPreparer

    /// Typing another saved account's username selects that account automatically.
    var username = "" {
        didSet {
            if let match = vault.account(forUsername: username, preferring: selectedAccountID),
               match.id != selectedAccountID {
                setSelection(match.id)
            }
        }
    }

    var message: String?
    var messageIsError = false

    private(set) var revealed: TOTP?
    private(set) var selectedAccountID: UUID?
    private(set) var isPreparingLogin = false
    /// Non-nil while waiting for a code that has fewer than 8 seconds left to roll over.
    private(set) var waitingUntil: Date?
    /// Non-nil while `<password><6-digit code>` is live on the auto-expiring local clipboard.
    private(set) var copiedLoginUntil: Date?

    @ObservationIgnored private var relockTicker: Task<Void, Never>?
    @ObservationIgnored private var loginTask: Task<PreparedVPNLogin?, Never>?

    private static let selectedAccountKey = "selectedAccount"
    private static let codeClipboardLifetime: TimeInterval = 30

    init(
        vault: Vault = Vault(),
        preparer: VPNLoginPreparer = VPNLoginPreparer()
    ) {
        self.vault = vault
        self.preparer = preparer
        self.selectedAccountID = UserDefaults.standard.string(forKey: Self.selectedAccountKey).flatMap(UUID.init)

        do {
            try vault.load()
        } catch {
            setError(error.localizedDescription)
        }
        if let account {
            username = account.username
        }
        startTicker()
    }

    // MARK: - Accounts

    var account: Account? {
        vault.accounts.first { $0.id == selectedAccountID } ?? vault.accounts.first
    }

    func select(_ account: Account) {
        setSelection(account.id)
        username = account.username
        clearStatus()
    }

    private func setSelection(_ id: UUID) {
        selectedAccountID = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.selectedAccountKey)
        revealed = nil
    }

    func add(_ draft: AccountDraft) async throws -> Bool {
        guard try await vault.add(draft) else { return false }
        select(draft.account)
        setNotice("Added \(draft.account.issuer).")
        return true
    }

    func deleteCurrentAccount() async {
        guard let account else { return }
        do {
            guard try await vault.delete(account) else { return }
            revealed = nil
            clearClipboard(silent: true)
            if let next = vault.accounts.first {
                select(next)
            } else {
                username = ""
            }
            setNotice("Deleted \(account.issuer).")
        } catch {
            setError(error.localizedDescription)
        }
    }

    func saveUsername() {
        guard var account else { return }
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard account.username != trimmed else { return }
        account.username = trimmed
        do {
            try vault.update(account)
        } catch {
            setError(error.localizedDescription)
        }
    }

    func savePassword(_ password: String) async -> Bool {
        guard let account else { return false }
        let label = account.username.isEmpty ? account.issuer : account.username
        guard await vault.unlock(reason: "Save the VPN password for \(label)") else { return false }
        do {
            try vault.setPassword(password, for: account)
            setNotice("Password saved in Keychain.")
            return true
        } catch {
            setError(error.localizedDescription)
            return false
        }
    }

    // MARK: - 2FA Code

    func toggleReveal() async {
        if revealed != nil {
            revealed = nil
            return
        }
        guard let account else { return }
        do {
            guard let secret = try await vault.secret(for: account, reason: "Show the \(account.issuer) code") else {
                return
            }
            revealed = try secret.makeTOTP(for: account)
            clearStatus()
        } catch {
            setError(error.localizedDescription)
        }
    }

    @discardableResult
    func copyCode(for target: Account? = nil) async -> String? {
        guard let account = target ?? self.account else {
            setError("Add a 2FA account first (+).")
            return nil
        }
        do {
            guard let secret = try await vault.secret(for: account, reason: "Copy the \(account.issuer) code") else {
                return nil
            }
            let code = try secret.makeTOTP(for: account).code()
            let expiresAt = Date().addingTimeInterval(Self.codeClipboardLifetime)
            copyToLocalPasteboard(code, expiresAt: expiresAt)
            copiedLoginUntil = nil
            setNotice("6-digit code copied for 30 seconds.")
            return code
        } catch {
            setError(error.localizedDescription)
            return nil
        }
    }

    func copyUsername() {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setError("Enter your VPN username first.")
            return
        }
        saveUsername()
        copyToLocalPasteboard(trimmed, expiresAt: Date().addingTimeInterval(60))
        copiedLoginUntil = nil
        setNotice("Username copied.")
    }

    // MARK: - VPN Login (Password + Code)

    func cancelLoginPreparation() {
        loginTask?.cancel()
        loginTask = nil
        isPreparingLogin = false
        waitingUntil = nil
    }

    /// Unlocks with Face ID, waits for a fresh code if < 8s remain, and copies
    /// `<password><6-digit code>` to a local-only, 30-second expiring clipboard.
    @discardableResult
    func copyLogin(for target: Account? = nil) async -> PreparedVPNLogin? {
        loginTask?.cancel()
        clearStatus()

        if target == nil {
            saveUsername()
        }
        guard let account = target ?? self.account else {
            setError("Add a 2FA account first (+).")
            return nil
        }
        guard account.hasPassword else {
            setError("Set your VPN password first.")
            return nil
        }

        let task = Task<PreparedVPNLogin?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            isPreparingLogin = true
            waitingUntil = nil
            defer {
                isPreparingLogin = false
                waitingUntil = nil
            }
            do {
                guard let prepared = try await preparer.prepare(
                    for: account,
                    in: vault,
                    forceUnlock: true,
                    onWait: { [weak self] rollover in
                        self?.waitingUntil = rollover
                    }
                ) else {
                    setNotice("Unlock cancelled. Nothing was copied.")
                    return nil
                }
                copyToLocalPasteboard(prepared.combinedSecret, expiresAt: prepared.clipboardExpiresAt)
                copiedLoginUntil = prepared.clipboardExpiresAt
                return prepared
            } catch is CancellationError {
                return nil
            } catch {
                setError(error.localizedDescription)
                return nil
            }
        }

        loginTask = task
        let result = await task.value
        loginTask = nil
        return result
    }

    func clearClipboard(silent: Bool = false) {
        UIPasteboard.general.items = []
        copiedLoginUntil = nil
        if !silent {
            setNotice("Clipboard cleared.")
        }
    }

    // MARK: - Helpers

    var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private func copyToLocalPasteboard(_ text: String, expiresAt: Date) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [
                .localOnly: true,
                .expirationDate: expiresAt,
            ]
        )
    }

    private func clearStatus() {
        message = nil
        messageIsError = false
    }

    private func setNotice(_ text: String) {
        message = text
        messageIsError = false
    }

    private func setError(_ text: String) {
        message = text
        messageIsError = true
    }

    private func startTicker() {
        relockTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                if revealed != nil, !vault.isUnlocked {
                    revealed = nil
                }
                if let until = copiedLoginUntil, Date() >= until {
                    copiedLoginUntil = nil
                }
            }
        }
    }
}
