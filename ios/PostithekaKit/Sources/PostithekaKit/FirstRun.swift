import Foundation
import Observation

/// Whether to show the first run (ONB-001): someone signed in with no connected account sees where
/// a post can go before an empty composer. Derived from the accounts list, which is the server's
/// truth; the only thing kept on the device is that the person chose to skip it. The web has the
/// same rules in `web/src/first-run.ts`.
@MainActor
@Observable
public final class FirstRun {
    /// "Skip for now". Kept per device until sign-out.
    public private(set) var skipped: Bool

    /// Whether this session started with no accounts: nil until the list first arrives, so a slow
    /// or failed load never shows the first run to someone who has accounts. Any account ends it
    /// for the session, so disconnecting the last one later stays in the tabs.
    private var eligible: Bool?
    private var accountCount = 0
    /// The first list after sign-in did not arrive: the tabs show, as before the first run existed.
    private var listFailed = false

    @ObservationIgnored private let defaults: UserDefaults
    private static let skippedKey = "postitheka.firstRun.skipped"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        skipped = defaults.bool(forKey: Self.skippedKey)
    }

    public var isShown: Bool {
        eligible == true && accountCount == 0 && !skipped
    }

    /// The first accounts list after sign-in is still on its way, and could still send this person
    /// to the first run: show a neutral loading state, not tabs the first run would replace a
    /// moment later. Never true after a skip (the tabs come either way) or a failed load.
    public var isPending: Bool {
        eligible == nil && !listFailed && !skipped
    }

    /// The accounts list could not be loaded. Before any list has arrived this falls back to the
    /// tabs; after one has, nothing changes.
    public func observeFailure() {
        if eligible == nil { listFailed = true }
    }

    /// Call with every accounts list the server returns, and after a connect or disconnect.
    public func observe(accounts: [Account]) {
        accountCount = accounts.count
        if !accounts.isEmpty {
            eligible = false
        } else if eligible == nil {
            eligible = true
        }
    }

    public func skip() {
        skipped = true
        defaults.set(true, forKey: Self.skippedKey)
    }

    /// From the composer's empty state: show it again, even after a skip.
    public func reopen() {
        skipped = false
        defaults.removeObject(forKey: Self.skippedKey)
        eligible = true
    }

    /// Sign-out: the next person on this device is not skipped past it.
    public func reset() {
        reopen()
        eligible = nil
        accountCount = 0
        listFailed = false
    }
}
