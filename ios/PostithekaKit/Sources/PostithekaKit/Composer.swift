import Foundation
import Observation

/// One file attached to the post being written.
public struct Attachment: Identifiable, Sendable, Equatable {
    public let id: UUID
    /// The file to upload: the one picked, or what a video was converted to.
    public fileprivate(set) var file: URL
    public fileprivate(set) var contentType: String
    public fileprivate(set) var size: Int64
    public var progress: Double = 0
    public var mediaID: String?
    public var error: String?
    /// Read from a video file before uploading; nil for anything else.
    public fileprivate(set) var video: VideoFacts?
    /// The file as it was picked. A video is always converted from this one, never from a copy
    /// that already lost something.
    public let original: URL
    /// What the original is, when it is a video that could be read.
    fileprivate(set) var source: VideoSource?
    /// Being converted, before its upload starts.
    public fileprivate(set) var isConverting = false

    public init(id: UUID = UUID(), file: URL, contentType: String, size: Int64, video: VideoFacts? = nil) {
        self.id = id
        self.file = file
        self.contentType = contentType
        self.size = size
        self.video = video
        original = file
    }

    /// Converting counts: the upload follows by itself.
    public var isUploading: Bool { mediaID == nil && error == nil }
}

/// A post waiting to be handed to an assisted platform's app. Holds its own
/// copy of the text and files, because the composer is cleared as soon as the
/// post is created.
public struct Handoff: Identifiable, Sendable {
    public let id: String // the target's id
    public let platform: Platform
    public let text: String
    public let files: [URL]
}

/// The composer's state and behaviour, kept out of the views so it can be
/// tested without a simulator. Same flow as the web composer: check every
/// chosen destination while typing, upload as files are attached, publish
/// once every destination would accept the post.
@MainActor
@Observable
public final class Composer {
    public var text = ""
    /// Posted under the post once it is out (POST-002): hashtags and links.
    /// The brand's default (BRAND-002) until the person writes one. A comment
    /// they cleared stays cleared, so the default never comes back into a post
    /// on its own. Same rules as the web app's `commentUnder`.
    public var firstComment: String {
        get { typedComment ?? defaultComment }
        // A text field writes its value back when it gains focus, which is
        // not typing: the default would then follow the person to another brand.
        set { if newValue != firstComment { typedComment = newValue } }
    }
    private var typedComment: String?
    private var defaultComment: String {
        brandRecords.first { $0.name == brand.name }?.default_first_comment ?? ""
    }
    public private(set) var attachments: [Attachment] = []
    public var selected: Set<String> = []
    public var scheduledAt: Date?
    /// What is set for one destination alone: by account id, then option key.
    public var options: [String: [String: String]] = [:]
    /// The assisted platforms (WhatsApp, Reddit) to hand the post to from this
    /// device once it is created.
    public var handTo: Set<Platform> = []
    /// Set after publishing, one for each assisted platform chosen. The share
    /// sheet takes one app at a time, so they are handed over one by one.
    public private(set) var handoffs: [Handoff] = []
    /// The handoff whose share sheet should be open; the view presents it and
    /// calls `finishHandoff`, which brings up the next.
    public var pendingHandoff: Handoff? { handoffs.first }
    public private(set) var serverIssues: [Issue] = []
    public private(set) var error: String?
    public private(set) var busy = false

    public var accounts: [Account] = []
    /// The brands' records, for their defaults.
    public var brandRecords: [BrandRecord] = []
    public var rules: [Platform: Rules] = [:]

    private let api: API
    private let uploader: any Uploader
    private let converter: any VideoConverting
    // What each file is going through, so removing it stops the work.
    private var work: [UUID: Task<Void, Never>] = [:]
    // The Idempotency-Key for the post being published, kept while the post is
    // unchanged: pressing Publish again after a lost response finds the post
    // the first press created instead of publishing it twice.
    private var attempt: (signature: String, key: String)?

    public init(api: API, uploader: any Uploader = BackgroundUploader.shared, converter: any VideoConverting = VideoConverter()) {
        self.api = api
        self.uploader = uploader
        self.converter = converter
    }

    public var draft: Draft {
        Draft(text: text, media: attachments.map { .init(contentType: $0.contentType, size: $0.size, video: $0.video) }, comment: firstComment)
    }

    /// The brand last picked. Read `brand` for the one in effect.
    public var brandChoice: BrandFilter = .all {
        // An emptied field was cleared for the last brand, not for this one.
        didSet { if brandChoice != oldValue, typedComment == "" { typedComment = nil } }
    }
    public var brand: BrandFilter { brandChoice.resolved(for: accounts) }

    /// The accounts on screen: every one, or the chosen brand's.
    public var shown: [Account] { accounts.filter(brand.matches) }

    /// Only what is on screen can be published to. A stamp chosen under one
    /// brand and then hidden by another would send a post somewhere the person
    /// can no longer see.
    ///
    /// Nor can an account whose credentials the platform refused: the server
    /// would reject the post, so it is left out until it is connected again.
    public var chosen: [Account] { shown.filter { selected.contains($0.id) && !$0.needsReconnect } }

    /// What would stop `account`'s platform from taking the post as written.
    public func problems(for account: Account) -> [String] {
        guard let rules = rules[account.platform] else { return [] }
        var draft = draft
        draft.options = options[account.id] ?? [:]
        return PostithekaKit.problems(rules, draft)
    }

    /// Said under a chosen stamp when the post has a first comment that
    /// `account`'s platform cannot take: the post goes there alone.
    public func note(for account: Account) -> String? {
        guard let rules = rules[account.platform], rules.max_comment_length == 0,
              !firstComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return "Takes no first comment; the post goes alone."
    }

    /// What `account`'s platform lets a post set for that destination alone.
    public func fields(for account: Account) -> [PostOption] {
        rules[account.platform]?.options ?? []
    }

    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    public var canPublish: Bool {
        !busy && (!chosen.isEmpty || !handTo.isEmpty) && !isEmpty
            && chosen.allSatisfy { problems(for: $0).isEmpty }
            && !attachments.contains { $0.isUploading || $0.error != nil }
            && !(!handTo.isEmpty && scheduledAt != nil) // a handoff happens now, on this device
    }

    /// Why Publish is disabled, in the order a person would fix it; nil when
    /// it is enabled. The web composer shows the same lines.
    public var waitingFor: String? {
        if busy || canPublish { return nil }
        if attachments.contains(where: \.isConverting) { return "Making the video ready for the platforms. Keep the app open until it uploads." }
        if attachments.contains(where: \.isUploading) { return "Publish unlocks when uploads finish." }
        if attachments.contains(where: { $0.error != nil }) { return "Remove the file that failed to upload." }
        if isEmpty { return "Write something or add a photo or video." }
        if !handTo.isEmpty && scheduledAt != nil { return "A post handed to another app cannot be scheduled." }
        if chosen.isEmpty && handTo.isEmpty { return "Tap a stamp to choose where it goes." }
        return "Fix what a chosen stamp objects to."
    }

    public func toggle(_ account: Account) {
        guard !account.needsReconnect else { return }
        if selected.contains(account.id) { selected.remove(account.id) } else { selected.insert(account.id) }
    }

    /// Attaches a file and uploads it at once, so Publish is quick. A video is first made into
    /// one the platforms take (IOS-004). The composer owns the file from here, and deletes it.
    public func attach(file: URL, contentType: String, size: Int64, video: VideoFacts? = nil) async {
        let item = Attachment(file: file, contentType: contentType, size: size, video: video)
        attachments.append(item)
        if contentType.hasPrefix("video/") {
            let source = await converter.inspect(file)
            patch(item.id) { $0.source = source }
        }
        await start(item.id)
    }

    /// Whether a chosen stamp refuses this video for its weight alone, and a smaller copy would
    /// pass. Stamps are chosen after files are attached, so the first copy could not know.
    public func canFit(_ id: UUID) -> Bool {
        guard let item = attachments.first(where: { $0.id == id }), item.mediaID != nil,
              let limit = VideoPlan.budget(chosenRules, otherBytes: otherBytes(than: id)), item.size > limit
        else { return false }
        guard let made = plan(for: item).target?.maxBytes else { return false }
        return made <= limit
    }

    /// Converts the video again to the chosen stamps' limit and uploads that instead. Asked for,
    /// not done when a stamp is tapped: it can mean sending hundreds of megabytes twice.
    public func fit(_ id: UUID) async {
        guard canFit(id) else { return }
        patch(id) {
            $0.mediaID = nil
            $0.progress = 0
        }
        await start(id)
    }

    public func remove(_ id: UUID) {
        work.removeValue(forKey: id)?.cancel()
        attachments.filter { $0.id == id }.forEach(deleteFiles)
        attachments.removeAll { $0.id == id }
    }

    private var chosenRules: [Rules] { chosen.compactMap { rules[$0.platform] } }

    private func otherBytes(than id: UUID) -> Int64 {
        attachments.reduce(0) { $1.id == id ? $0 : $0 + $1.size }
    }

    private func plan(for item: Attachment) -> VideoPlan {
        guard let source = item.source else { return .keep }
        return VideoPlan(for: source, offered: Array(rules.values), chosen: chosenRules, otherBytes: otherBytes(than: item.id))
    }

    private func start(_ id: UUID) async {
        // Removed while it was being read.
        guard attachments.contains(where: { $0.id == id }) else { return }
        let task = Task {
            do {
                await convert(id)
                try await send(id)
            } catch {
                patch(id) { $0.error = error.localizedDescription }
            }
        }
        work[id] = task
        await task.value
        work[id] = nil
    }

    /// Leaves the attachment with a file the platforms take, if one can be made. If not, the
    /// original goes up as it is, and the stamps that cannot take it say so.
    private func convert(_ id: UUID) async {
        guard let item = attachments.first(where: { $0.id == id }) else { return }
        let plan = plan(for: item)
        guard plan != .keep else { return }
        let output = item.original.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        patch(id) { $0.isConverting = true }
        let made = try? await converter.convert(item.original, by: plan, to: output) { [weak self] fraction in
            Task { @MainActor in self?.patch(id) { if $0.isConverting { $0.progress = fraction } } }
        }
        // Removed meanwhile: `remove` could not know about this file.
        guard attachments.contains(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: output)
            return
        }
        patch(id) {
            $0.isConverting = false
            $0.progress = 0
            guard let made else { return }
            if $0.file != $0.original { try? FileManager.default.removeItem(at: $0.file) }
            $0.file = output
            $0.contentType = made.contentType
            $0.size = made.size
            $0.video = made.facts
        }
    }

    private func send(_ id: UUID) async throws {
        guard let item = attachments.first(where: { $0.id == id }) else { return }
        var renewed = false
        while true {
            let upload = try await reserve(item)
            do {
                try await uploader.upload(file: item.file, to: upload) { [weak self] fraction in
                    Task { @MainActor in self?.patch(id) { $0.progress = fraction } }
                }
                patch(id) {
                    $0.mediaID = upload.media_id
                    $0.progress = 1
                }
                return
            } catch let refused as UploadRefused where refused.status == 403 && !renewed {
                // An address lasts half an hour, and the system may start or restart a
                // background upload later than that. The unused one is swept on the server.
                renewed = true
            }
        }
    }

    /// Asked for twice when the first got no answer: leaving the screen drops the connection, and
    /// an upload reserved for nothing is swept.
    private func reserve(_ item: Attachment) async throws(APIError) -> Upload {
        do {
            return try await api.reserveUpload(contentType: item.contentType, size: item.size, video: item.video)
        } catch .unreachable {
            return try await api.reserveUpload(contentType: item.contentType, size: item.size, video: item.video)
        }
    }

    private func deleteFiles(_ item: Attachment) {
        for file in Set([item.file, item.original]) { try? FileManager.default.removeItem(at: file) }
    }

    /// Publishes, returning the post when it was created. Rejections and
    /// errors are left on the composer for the view to show.
    @discardableResult
    public func publish() async -> Post? {
        guard canPublish else { return nil }
        busy = true
        error = nil
        serverIssues = []
        defer { busy = false }

        let mediaIDs = attachments.compactMap(\.mediaID)
        let accountIDs = chosen.map(\.id)
        // Sorted: the same post must give the same idempotency signature.
        let assisted = handTo.sorted { $0.rawValue < $1.rawValue }
        // Only for where the post goes: the server refuses options for an
        // account that is not a destination.
        let options = options.filter { accountIDs.contains($0.key) }
        let key = idempotencyKey(mediaIDs: mediaIDs, accountIDs: accountIDs + assisted.map(\.rawValue), options: options)
        do {
            switch try await api.publish(
                text: text, firstComment: firstComment, brand: brand.name, mediaIDs: mediaIDs, accountIDs: accountIDs, options: options, assisted: assisted,
                scheduledAt: scheduledAt,
                idempotencyKey: key
            ) {
            case .created(let post):
                attempt = nil
                let files = attachments.map(\.file)
                handoffs = post.targets
                    .filter { handTo.contains($0.platform) && $0.status == .handing_off }
                    .map { Handoff(id: $0.id, platform: $0.platform, text: text, files: files) }
                // The share sheet's app may read them later still; those go when the app next starts.
                if handoffs.isEmpty { attachments.forEach(deleteFiles) }
                handTo = []
                text = ""
                typedComment = nil
                attachments = []
                self.options = [:]
                scheduledAt = nil
                return post
            case .rejected(let issues):
                serverIssues = issues
                return nil
            }
        } catch .unreachable {
            error = "The connection dropped before the server answered. Press Publish again; it will not post twice."
            return nil
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Records how the share sheet ended and returns the updated post. The
    /// handoff is cleared either way: a failure to report leaves the target
    /// waiting on the server, which is shown as such, rather than a sheet that
    /// reopens. The next handoff, if there is one, becomes pending.
    public func finishHandoff(sent: Bool) async -> Post? {
        guard let handoff = pendingHandoff else { return nil }
        handoffs.removeFirst()
        do {
            return try await api.completeHandoff(targetID: handoff.id, sent: sent)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Issues the server raised for one account, or for the post as a whole
    /// when `account` is nil.
    public func issues(for account: Account?) -> [Issue] {
        serverIssues.filter { $0.account_id == account?.id }
    }

    func idempotencyKey(mediaIDs: [String], accountIDs: [String], options: [String: [String: String]] = [:]) -> String {
        // Sorted: a dictionary's order changes between runs, and the same
        // post must give the same signature.
        let set = options.sorted { $0.key < $1.key }
            .flatMap { account, values in values.sorted { $0.key < $1.key }.map { "\(account)\u{1}\($0.key)\u{1}\($0.value)" } }
        let signature = [text, firstComment, brand.name ?? "", mediaIDs.joined(separator: ","), accountIDs.joined(separator: ","),
                         scheduledAt.map { String($0.timeIntervalSince1970) } ?? "", set.joined(separator: "\u{2}")].joined(separator: "\u{0}")
        if let attempt, attempt.signature == signature { return attempt.key }
        let key = UUID().uuidString
        attempt = (signature, key)
        return key
    }

    private func patch(_ id: UUID, _ change: (inout Attachment) -> Void) {
        guard let i = attachments.firstIndex(where: { $0.id == id }) else { return }
        change(&attachments[i])
    }
}
