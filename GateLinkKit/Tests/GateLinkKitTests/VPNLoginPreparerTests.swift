import Foundation
import Testing
@testable import GateLinkKit

@MainActor
@Suite struct VPNLoginPreparerTests {
    let clock = TestClock()
    let verifier = CountingVerifier()
    let secrets = MemorySecretStore()
    let store = AccountStore(
        fileURL: FileManager.default.temporaryDirectory.appending(path: "gatelink-prep-\(UUID().uuidString)/accounts.json")
    )

    func makeVault() -> Vault {
        let clock = clock
        return Vault(store: store, secrets: secrets, verifier: verifier, now: { clock.now })
    }

    func makePreparer() -> VPNLoginPreparer {
        let clock = clock
        return VPNLoginPreparer(now: { clock.now }, sleep: { try await clock.sleep($0) })
    }

    func addAccount(in vault: Vault, secret: String = "JBSWY3DPEHPK3PXP", issuer: String = "BRI VPN", username: String = "90184463", password: String? = "hunter2") async throws -> Account {
        let draft = try AccountDraft.fromManualInput(secret, issuer: issuer, username: username)
        try await vault.add(draft)
        if let password {
            try vault.setPassword(password, for: draft.account)
        }
        return try #require(vault.accounts.first { $0.id == draft.account.id })
    }

    @Test func concatenatesSavedPasswordAndCurrentCode() async throws {
        let vault = makeVault()
        let account = try await addAccount(in: vault)
        let preparer = makePreparer()
        let totp = try TOTP(base32Secret: "JBSWY3DPEHPK3PXP")
        let expectedCode = totp.code(at: clock.now)

        let prepared = try #require(try await preparer.prepare(for: account, in: vault))
        #expect(prepared.username == "90184463")
        #expect(prepared.code == expectedCode)
        #expect(prepared.combinedSecret == "hunter2" + expectedCode)
        #expect(prepared.clipboardExpiresAt == clock.now.addingTimeInterval(VPNLoginPreparer.clipboardLifetime))
        // 1 prompt to add the account, 1 forced prompt when preparing the login.
        #expect(verifier.prompts == 2)
    }

    @Test func waitsForRolloverWhenCodeExpiresSoon() async throws {
        let vault = makeVault()
        let account = try await addAccount(in: vault)
        let preparer = makePreparer()
        let totp = try TOTP(base32Secret: "JBSWY3DPEHPK3PXP")

        clock.advance(by: 10) // 5 seconds remaining (< 8s minimum)
        let start = clock.now
        let expectedRollover = totp.nextRollover(after: start)
        var reportedWaitTarget: Date?

        let task = Task {
            try await preparer.prepare(for: account, in: vault) { target in
                reportedWaitTarget = target
            }
        }
        #expect(await drive(clock) { reportedWaitTarget != nil && clock.pendingSleeps == 0 })
        let prepared = try #require(try await task.value)

        #expect(reportedWaitTarget == expectedRollover)
        #expect(prepared.code != totp.code(at: start))
        #expect(prepared.code == totp.code(at: expectedRollover))
        #expect(prepared.combinedSecret == "hunter2" + totp.code(at: expectedRollover))
    }

    @Test func neverReusesTheSameCodeCounterForAnAccount() async throws {
        let vault = makeVault()
        let account = try await addAccount(in: vault)
        let preparer = makePreparer()

        let first = try #require(try await preparer.prepare(for: account, in: vault))

        var waited = false
        let task = Task {
            try await preparer.prepare(for: account, in: vault) { _ in waited = true }
        }
        #expect(await drive(clock) { waited && clock.pendingSleeps == 0 })
        let second = try #require(try await task.value)

        #expect(first.code != second.code)
        #expect(first.combinedSecret != second.combinedSecret)
    }

    @Test func missingPasswordThrowsBeforePrompting() async throws {
        let vault = makeVault()
        let account = try await addAccount(in: vault, password: nil)
        let preparer = makePreparer()
        let promptsBefore = verifier.prompts

        await #expect(throws: GateLinkError.self) {
            try await preparer.prepare(for: account, in: vault)
        }
        #expect(verifier.prompts == promptsBefore)
    }

    @Test func cancelledUnlockReturnsNil() async throws {
        let vault = makeVault()
        let account = try await addAccount(in: vault)
        let preparer = makePreparer()
        verifier.answer = false

        let prepared = try await preparer.prepare(for: account, in: vault)
        #expect(prepared == nil)
    }
}
