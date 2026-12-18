import AppIntents
import Foundation
import GateLinkKit

/// Represents a saved VPN account in the iOS Shortcuts app.
struct AccountEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "VPN Account")
    static let defaultQuery = AccountEntityQuery()

    var id: UUID
    var issuer: String
    var username: String

    var displayRepresentation: DisplayRepresentation {
        if username.isEmpty {
            return DisplayRepresentation(title: "\(issuer)")
        }
        return DisplayRepresentation(title: "\(issuer)", subtitle: "\(username)")
    }

    init(account: Account) {
        self.id = account.id
        self.issuer = account.issuer
        self.username = account.username.isEmpty ? account.label : account.username
    }
}

struct AccountEntityQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [AccountEntity] {
        await MainActor.run {
            let wanted = Set(identifiers)
            return PhoneModel.shared.vault.accounts
                .filter { wanted.contains($0.id) }
                .map(AccountEntity.init)
        }
    }

    func suggestedEntities() async throws -> [AccountEntity] {
        await MainActor.run {
            PhoneModel.shared.vault.accounts.map(AccountEntity.init)
        }
    }
}

/// Unlocks GateLink with Face ID and copies `<password><fresh 6-digit code>` to a
/// 30-second local clipboard. When chained before `Open App: GlobalProtect` in
/// Shortcuts, iOS jumps straight into GlobalProtect right after Face ID succeeds.
struct CopyVPNLoginIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy VPN Login"
    static let description = IntentDescription(
        "Unlocks GateLink with Face ID and copies your VPN password plus a fresh 6-digit code to the clipboard for 30 seconds. Add 'Open App: GlobalProtect' right after this action in Shortcuts."
    )
    static let openAppWhenRun = true

    @Parameter(
        title: "Account",
        description: "Leave empty to use the currently selected account in GateLink."
    )
    var account: AccountEntity?

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = PhoneModel.shared
        let target = try resolveTarget(for: account, in: model)
        guard await model.copyLogin(for: target) != nil else {
            throw GateLinkError(model.message ?? "VPN login was not copied.")
        }
        return .result()
    }
}

/// Unlocks GateLink with Face ID and copies only the 6-digit TOTP code.
struct CopyOTPCodeIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy 2FA Code Only"
    static let description = IntentDescription(
        "Unlocks GateLink with Face ID and copies only the current 6-digit code to the clipboard for 30 seconds."
    )
    static let openAppWhenRun = true

    @Parameter(
        title: "Account",
        description: "Leave empty to use the currently selected account in GateLink."
    )
    var account: AccountEntity?

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = PhoneModel.shared
        let target = try resolveTarget(for: account, in: model)
        guard await model.copyCode(for: target) != nil else {
            throw GateLinkError(model.message ?? "2FA code was not copied.")
        }
        return .result()
    }
}

@MainActor
private func resolveTarget(for entity: AccountEntity?, in model: PhoneModel) throws -> Account? {
    guard let entity else { return nil }
    guard let found = model.vault.accounts.first(where: { $0.id == entity.id }) else {
        throw GateLinkError("The selected VPN account no longer exists in GateLink.")
    }
    return found
}

struct GateLinkShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CopyVPNLoginIntent(),
            phrases: [
                "Copy VPN login with \(.applicationName)",
                "Prepare GlobalProtect login in \(.applicationName)",
            ],
            shortTitle: "Copy VPN Login",
            systemImageName: "key.fill"
        )
        AppShortcut(
            intent: CopyOTPCodeIntent(),
            phrases: [
                "Copy VPN code with \(.applicationName)",
            ],
            shortTitle: "Copy 2FA Code",
            systemImageName: "number.square.fill"
        )
    }
}
