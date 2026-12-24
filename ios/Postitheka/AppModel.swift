import Foundation
import Observation
import PostithekaInbox
import PostithekaKit

enum Screen { case compose, sent, accounts }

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
    /// What Sent shows: `sentBrand`'s posts, filtered by the server.
    private(set) var posts: [Post] = []
    private(set) var sentBrand: BrandFilter = .all
    /// False from choosing a brand until its posts arrive: an empty list is not yet an answer.
    private(set) var sentLoaded = true
    /// The brands in use, with their defaults (BRAND-002).
    private(set) var brands: [BrandRecord] = []
    private(set) var loadError: String?
    /// Said once, on the sign-in screen the person lands on after deleting their account (AUTH-003).
    private(set) var accountDeleted = false

    let api: API
    private(set) var composer: Composer
    /// When to ask for an App Store rating; a post the server accepted counts.
    let reviewPrompter = ReviewPrompter()
    /// The first run instead of the tabs while there is no account (ONB-001).
    let firstRun = FirstRun()
    /// The tab on screen.
    var tab = Screen.compose
    /// Where the share extension leaves files (IOS-005). Nil in a build not signed for the group.
    private let inbox = SharedInbox()
    private var refreshing = false

    init() {
        let url = baseURL ?? URL(string: "http://invalid")!
        api = API(baseURL: url, tokens: tokens)
        composer = Composer(api: api, converter: ForegroundConverter())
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
        sentBrand = .all
        sentLoaded = true
        brands = []
        composer.brandRecords = []
        inbox?.clear() // shared by this person, not by whoever signs in next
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
        composer.attachments.map(\.id).forEach(composer.remove)
        composer = Composer(api: api, converter: ForegroundConverter())
        accountDeleted = true
        signOut()
        return nil
    }

    /// Attaches what was shared to the app since it was last on screen (IOS-005).
    func takeShared() async {
        guard signedIn, let inbox, !inbox.isEmpty else { return }
        if platforms.isEmpty {
            guard !refreshing else { return } // whoever is loading them calls this next
            await refresh()
        }
        // Without the platforms' rules a video would go up unconverted, so the files wait.
        guard signedIn, !platforms.isEmpty else { return }
        tab = .compose
        await finishingInBackground {
            while let file = inbox.takeNext(to: MediaImport.newURL) {
                let media = await MediaImport.load(shared: file)
                await composer.attach(file: media.file, contentType: media.contentType, size: media.size, video: media.video)
            }
        }
    }

    func refresh() async {
        refreshing = true
        defer { refreshing = false }
        let loaded = await run {
            async let platforms = api.platforms()
            async let accounts = api.accounts()
            let shown = sentBrand
            async let posts = api.posts(under: shown)
            let loaded = try await (platforms, accounts, posts)
            (self.platforms, self.accounts) = (loaded.0, loaded.1)
            if shown == sentBrand { (self.posts, sentLoaded) = (loaded.2, true) }
            composer.accounts = self.accounts
            firstRun.observe(accounts: self.accounts)
            composer.rules = Dictionary(uniqueKeysWithValues: self.platforms.map { ($0.platform, $0.rules) })
        }
        // Without a list the tabs show, as before the first run: it is only ever shown for a list
        // the server returned empty. Not after a 401: that signed out, and the next person waits.
        if !loaded && signedIn { firstRun.observeFailure() }
        if loaded { await refreshBrands() }
    }

    func refreshPosts() async {
        await run {
            let shown = sentBrand
            let loaded = try await api.posts(under: shown)
            // An answer for a brand no longer on screen is not this one's.
            if shown == sentBrand { (posts, sentLoaded) = (loaded, true) }
        }
    }

    /// Shows one brand's posts in Sent, or every one.
    func showSent(_ brand: BrandFilter) async {
        guard brand != sentBrand else { return }
        sentBrand = brand
        posts = []
        sentLoaded = false
        await refreshPosts()
    }

    /// Apart from `refresh`, and quiet: without the records a brand still
    /// filters, and only its default is missing.
    private func refreshBrands() async {
        guard let loaded = try? await api.brands(), signedIn else { return }
        brands = loaded
        composer.brandRecords = loaded
        // The chosen brand can go with the last account and post that carried it.
        if let name = sentBrand.name, !loaded.contains(where: { $0.name == name }) { await showSent(.all) }
    }

    /// Sets what a post's first comment starts as under a brand. Returns what
    /// to tell the user when it was not saved.
    func setDefaultFirstComment(_ brand: BrandRecord, to comment: String) async -> String? {
        do {
            let updated = try await api.setDefaultFirstComment(brandID: brand.id, to: comment)
            if let i = brands.firstIndex(where: { $0.id == updated.id }) { brands[i] = updated }
            composer.brandRecords = brands
            return nil
        } catch {
            if error == .unauthorized { signOut() }
            return error.localizedDescription
        }
    }

    func published(_ post: Post) {
        if sentBrand.files(post) {
            posts.insert(post, at: 0)
        } else {
            // Never hidden from the person who just sent it.
            Task { await showSent(.all) }
        }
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
            await refreshBrands()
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
            await refreshBrands()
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
            // Given up on by the view that asked, such as Sent's polling when nothing is pending
            // any more. The server did nothing wrong, and nobody is waiting for the answer.
            if Task.isCancelled { return false }
            let error = error as? APIError ?? .unreachable
            if error == .unauthorized { signOut() } else { loadError = error.localizedDescription }
            return false
        }
    }
}
