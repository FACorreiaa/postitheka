import Foundation
import Observation
import PostithekaKit

/// The signed-in session and what every screen shares: platforms and their
/// rules, connected accounts, and the posts sent so far.
@MainActor
@Observable
final class AppModel {
    /// From the build configuration (`API_BASE_URL`), never typed by the user
    /// and never a secret: the app holds no credentials but its own token.
    let baseURL: URL? = {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "PostithekaAPIBaseURL") as? String,
              !raw.isEmpty
        else { return nil }
        return URL(string: raw)
    }()

    private let tokens: any TokenStore = KeychainTokenStore()
    private(set) var signedIn: Bool
    private(set) var platforms: [PlatformInfo] = []
    private(set) var accounts: [Account] = []
    private(set) var posts: [Post] = []
    private(set) var loadError: String?
    /// Said once, on the sign-in screen the person lands on after deleting their account (AUTH-003).
    private(set) var accountDeleted = false

    let api: API
    private(set) var composer: Composer
    /// When to ask for an App Store rating; a post the server accepted counts.
    let reviewPrompter = ReviewPrompter()
    /// The first run instead of the tabs while there is no account (ONB-001).
    let firstRun = FirstRun()

    init() {
        let url = baseURL ?? URL(string: "http://invalid")!
        api = API(baseURL: url, tokens: tokens)
        composer = Composer(api: api)
        signedIn = tokens.read() != nil
    }

    /// Stores the token and checks it with the server. Returns why it was
    /// refused, if it was.
    func signIn(token: String) async -> String? {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("pk_") else { return "A token starts with pk_." }
        tokens.write(token)
        do {
            _ = try await api.platforms()
            signedIn = true
            accountDeleted = false
            return nil
        } catch {
            tokens.write(nil)
            return error == .unauthorized ? "That token is not valid." : error.localizedDescription
        }
    }

    /// Trades the ID token Apple or Google gave the sign-in button for an API token, and keeps
    /// it. `nonce` is the raw one; the provider was given its hash. Returns why it failed, if it
    /// did.
    func signIn(with provider: ProviderSignIn.Provider, idToken: String, nonce: String) async -> String? {
        guard let baseURL else { return "This build has no server address." }
        do {
            let session = try await ProviderSignIn.exchange(provider, baseURL: baseURL, idToken: idToken, nonce: nonce)
            tokens.write(session.token)
            signedIn = true
            accountDeleted = false
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func signOut() {
        tokens.write(nil)
        signedIn = false
        firstRun.reset()
        platforms = []
        accounts = []
        posts = []
    }

    /// Deletes the person's Postitheka account and everything in it, then signs out. Returns what
    /// went wrong.
    func deleteAccount() async -> String? {
        do {
            try await api.deleteUser()
        } catch {
            return error.localizedDescription
        }
        // A draft is theirs too, and would otherwise wait for whoever signs in next.
        composer = Composer(api: api)
        accountDeleted = true
        signOut()
        return nil
    }

    func refresh() async {
        let loaded = await run {
            async let platforms = api.platforms()
            async let accounts = api.accounts()
            async let posts = api.posts()
            (self.platforms, self.accounts, self.posts) = try await (platforms, accounts, posts)
            composer.accounts = self.accounts
            firstRun.observe(accounts: self.accounts)
            composer.rules = Dictionary(uniqueKeysWithValues: self.platforms.map { ($0.platform, $0.rules) })
        }
        // Without a list the tabs show, as before the first run: it is only ever shown for a list
        // the server returned empty. Not after a 401: that signed out, and the next person waits.
        if !loaded && signedIn { firstRun.observeFailure() }
    }

    func refreshPosts() async {
        await run { posts = try await api.posts() }
    }

    func published(_ post: Post) {
        posts.insert(post, at: 0)
        reviewPrompter.recordSuccess()
        // A local flag, not posts.isEmpty: posts made on the web are in that list too.
        reviewPrompter.recordMilestone(once: "firstPost")
    }

    func replace(_ post: Post) {
        if let i = posts.firstIndex(where: { $0.id == post.id }) { posts[i] = post } else { posts.insert(post, at: 0) }
    }

    /// Cancels a post that has not started sending. Returns what went wrong.
    func cancel(_ post: Post) async -> String? {
        do {
            try await api.cancel(postID: post.id)
            posts.removeAll { $0.id == post.id }
            return nil
        } catch {
            if error == .unauthorized { signOut() }
            return error.localizedDescription
        }
    }

    /// Moves a post that has not started sending. Returns what went wrong.
    func reschedule(_ post: Post, to date: Date) async -> String? {
        do {
            replace(try await api.reschedule(postID: post.id, to: date))
            return nil
        } catch {
            if error == .unauthorized { signOut() }
            return error.localizedDescription
        }
    }

    func connectDiscord(webhookURL: String, name: String) async -> String? {
        do {
            let account = try await api.connectDiscord(webhookURL: webhookURL, displayName: name.isEmpty ? nil : name)
            accounts.append(account)
            composer.accounts = accounts
            firstRun.observe(accounts: accounts)
            return nil
        } catch {
            if error == .unauthorized { signOut() }
            return error.localizedDescription
        }
    }

    /// Connects an account on an OAuth platform. `authenticate` shows the
    /// platform's consent page and returns the URL the server ended on; nil
    /// means the user closed the page, which is not an error to show.
    /// Returns what to tell the user.
    func connect(_ platform: Platform, authenticate: (URL) async throws -> URL?) async -> ConnectOutcome? {
        let consent: URL
        do {
            consent = try await api.startConnect(platform: platform)
        } catch {
            if error == .unauthorized { signOut() }
            return .failed(error.localizedDescription)
        }
        guard let callback = try? await authenticate(consent) else { return nil }
        let outcome = ConnectOutcome(callback: callback)
        if case .connected = outcome { await refresh() }
        return outcome
    }

    /// Sets or clears an account's brand. Returns what to tell the user when
    /// the server refuses it.
    func setBrand(_ account: Account, to brand: String) async -> String? {
        do {
            let updated = try await api.setBrand(accountID: account.id, brand: brand)
            if let i = accounts.firstIndex(where: { $0.id == updated.id }) { accounts[i] = updated }
            composer.accounts = accounts
            return nil
        } catch {
            if error == .unauthorized { signOut() }
            return error.localizedDescription
        }
    }

    func disconnect(_ account: Account) async {
        await run {
            try await api.disconnect(accountID: account.id)
            accounts.removeAll { $0.id == account.id }
            composer.accounts = accounts
            firstRun.observe(accounts: accounts)
            composer.selected.remove(account.id)
        }
    }

    /// True while any target is still on its way, so Sent keeps polling. A first comment follows
    /// its post (POST-002), so a published target can still be in flight.
    var hasPending: Bool {
        posts.contains { $0.targets.contains {
            $0.status == .pending || $0.status == .publishing || $0.comment_status == .pending || $0.comment_status == .posting
        } }
    }

    /// Whether the work succeeded.
    @discardableResult
    private func run(_ work: () async throws -> Void) async -> Bool {
        do {
            try await work()
            loadError = nil
            return true
        } catch {
            let error = error as? APIError ?? .unreachable
            if error == .unauthorized { signOut() } else { loadError = error.localizedDescription }
            return false
        }
    }
}
