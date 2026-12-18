import Foundation

/// A single-use VPN login string (`<password><6-digit code>`) prepared from an account.
public struct PreparedVPNLogin: Equatable, Sendable {
    public var accountID: UUID
    public var issuer: String
    public var username: String
    public var code: String
    /// The VPN password concatenated with `code`, as GlobalProtect expects.
    public var combinedSecret: String
    /// When the TOTP step rolls over to the next code.
    public var codeExpiresAt: Date
    /// Recommended clipboard expiration timestamp.
    public var clipboardExpiresAt: Date

    public init(
        accountID: UUID,
        issuer: String,
        username: String,
        code: String,
        combinedSecret: String,
        codeExpiresAt: Date,
        clipboardExpiresAt: Date
    ) {
        self.accountID = accountID
        self.issuer = issuer
        self.username = username
        self.code = code
        self.combinedSecret = combinedSecret
        self.codeExpiresAt = codeExpiresAt
        self.clipboardExpiresAt = clipboardExpiresAt
    }
}

/// Builds single-use `<password><6-digit code>` strings for iOS paste / autofill.
///
/// Matches the macOS login guarantees:
/// - Prompts for biometric/device-owner presence before reading the password + seed.
/// - Waits for the next TOTP rollover if fewer than ``minimumCodeLife`` seconds remain,
///   so the code does not expire while switching to GlobalProtect.
/// - Never issues the same 30-second TOTP counter twice for the same account.
@MainActor
public final class VPNLoginPreparer {
    public static let minimumCodeLife = 8
    public static let clipboardLifetime: TimeInterval = 30

    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var lastCounters: [UUID: UInt64] = [:]

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// Unlocks `vault` and prepares a fresh `<password><code>` login for `account`.
    /// Returns `nil` when the user cancels the unlock prompt.
    public func prepare(
        for account: Account,
        in vault: Vault,
        forceUnlock: Bool = true,
        onWait: (@MainActor (Date) -> Void)? = nil
    ) async throws -> PreparedVPNLogin? {
        guard account.hasPassword else {
            throw GateLinkError("Set your VPN password first.")
        }
        if forceUnlock {
            vault.lock()
        }
        guard let secret = try await vault.secret(for: account, reason: "Copy the \(account.issuer) VPN login") else {
            return nil
        }
        guard let password = secret.vpnPassword, !password.isEmpty else {
            throw GateLinkError("No VPN password is saved for \(account.issuer). Set it first.")
        }

        let totp = try secret.makeTOTP(for: account)
        try await waitForUsableCode(totp, accountID: account.id, onWait: onWait)
        try Task.checkCancellation()

        let issuedAt = now()
        let counter = totp.counter(at: issuedAt)
        lastCounters[account.id] = counter
        let code = totp.code(at: issuedAt)
        let rollover = totp.nextRollover(after: issuedAt)
        return PreparedVPNLogin(
            accountID: account.id,
            issuer: account.issuer,
            username: account.username,
            code: code,
            combinedSecret: password + code,
            codeExpiresAt: rollover,
            clipboardExpiresAt: issuedAt.addingTimeInterval(Self.clipboardLifetime)
        )
    }

    private func waitForUsableCode(
        _ totp: TOTP,
        accountID: UUID,
        onWait: (@MainActor (Date) -> Void)?
    ) async throws {
        let current = now()
        if totp.secondsRemaining(at: current) < Self.minimumCodeLife || totp.counter(at: current) == lastCounters[accountID] {
            let rollover = totp.nextRollover(after: current)
            onWait?(rollover)
            try await sleep(rollover.timeIntervalSince(current))
        }
    }
}
